%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_net_erxos).
-moduledoc """
erXos's runtime (docs/design-network-stack.md, "Two places, four seams"), built only into
erXos's images.

The stack runs in the network domain, which serves each client domain its own grant
(start_grant/2), minted by the network service's mint (start_mint/0).
""".

-behaviour(erx_net_runtime).

-include("generated/erx_abi.hrl").

-export([serve/1, start_grant/2, children/1, mint_counts/0]).
-export([start_mint/0, mint_init/1]).

-doc "Nothing to do: each grant admits its own requests (erx_net_grant).".
-spec serve(pos_integer()) -> ok.
serve(MaxRequest) when is_integer(MaxRequest), MaxRequest > 0 ->
    ok.

-doc """
Starts the grant of the domain `Grantee` with the port of the connection to it and the
export table's module (erx_net_grant:start_link/2), linked to the caller, the stack's
grant supervisor.
""".
-spec start_grant({pos_integer(), port(), module()}, map()) ->
          {ok, pid()} | {error, term()}.
start_grant(Grantee, Limits) ->
    erx_net_grant:start_link(Grantee, Limits).

-doc """
The mints of the services the stack provides; the domain holds no grant of its own:

* `net`, the network service's mint (start_mint/0);
* `network_ctl`, the driver-control facet's mint (erx_driver_ctl), through which the
  system domain stops, starts or restarts the link of the network device it granted the
  domain. Its units map the manifest's unit `net` to that link (units/1). A stop leaves
  the link stopped; a start builds its driver, interface and DHCP client again; neither
  touches a grant. The driver, a temporary child of the link, is not the controlled
  object: a stop would remove it for good.
* `network`, the mint of the `network` tree, whose `ctl` root's sessions add and delete
  routes through (erx_network_tree; docs/design-network-stack.md, "Routes root adds").
* one mint of each interface another domain lends this one (erx_ether:start_mint/1),
  named after it: one for each `ether` service the domain's declaration names among
  the names it can lend, `wlan0` (erx_serves:declared/0), the manifest's service row being the one source of the fact
  that the interface exists and is lent (docs/design-wifi.md, "The `ether` interface
  and `wlan0`"). Its link takes DHCP, the default of every interface. A lent interface
  is never one of Interfaces, which are the stack's own: no link of it starts before
  its offer, and the units never name it.
""".
-spec children([map()]) -> [{atom(), {module(), atom(), [term()]}}].
children(Interfaces) ->
    [{net, {?MODULE, start_mint, []}},
     {network_ctl, {erx_driver_ctl, start_mint, [network_ctl, units(Interfaces)]}},
     {network, {erx_network_tree, start_mint, []}}
     | [{Name, {erx_ether, start_mint, [#{name => Name, ip4 => dhcp}]}} || Name <- lent()]].

%% The names of the interfaces lent to this domain: of the names this runtime can lend,
%% those the declaration gives an ether row. The names are the runtime's own, as the
%% storage domain's trees are (erx_storage_data), so no atom is made from the domain's
%% arguments, and no module of erx_net makes one (docs/design-network-stack.md, "Build
%% checks").
-define(LENDABLE, [wlan0]).

lent() ->
    [Name || Name <- ?LENDABLE, lists:member({atom_to_binary(Name), ?ERX_SERVICE_ETHER}, erx_serves:declared())].

%% The unit `net`, the one unit the network domain holds, is the link supervisor of its one
%% interface, a permanent child of `erx_net_interfaces` under the name the transport gave
%% it, as FreeBSD names a driver's units (vtnet0 of erx_virtio_net, genet0 of erx_genet).
%% One link stands for the unit only while the unit holds one network device, as every
%% platform record's does. With none or several, `net` names no link, so every request is
%% refused rather than answered for one device while another runs on (docs/track, the
%% driver-control facets' units tables).
units([#{name := Name}]) -> #{net => {erx_net_interfaces, Name}};
units(_NoneOrSeveral) -> #{}.

-doc """
Starts the network service's mint (docs/design-system.md, "Facets a configured domain
serves"), registered as `erx_net_mint`: it names itself the mint of `net`
(erx_facet:provide/2) and then acts on what erx_net_admit:mint/2 takes from each message,
answering through erx_facet:minted/2:

* a request for a grantee: the grant erx_net:mint_grant/4 starts, ending with this
  domain's connection to the grantee (erx_connections:connection/1) and exported to it
  before the answer, or the refusal; a grantee this domain holds no connection to is
  answered that refusal, `{error, noconnection}`;
* a request naming the system domain as the grantee: `{error, eperm}`, counted, since the
  system domain never holds the grant (docs/design-network-stack.md, "The grant").

Every other message is dropped and counted; mint_counts/0 reads both counts.
""".
-spec start_mint() -> {ok, pid()}.
start_mint() ->
    proc_lib:start_link(?MODULE, mint_init, [self()]).

-doc """
The requests the mint refused for naming the system domain as the grantee (`refused`),
and the messages it dropped (`unknown`).
""".
-spec mint_counts() -> #{refused := non_neg_integer(), unknown := non_neg_integer()}.
mint_counts() ->
    gen_server:call(erx_net_mint, counts, infinity).

-doc false.
mint_init(Parent) ->
    true = register(erx_net_mint, self()),
    ok = erx_facet:provide(net, self()),
    proc_lib:init_ack(Parent, {ok, self()}),
    mint(erx_kernel_records:system_domain(), #{refused => 0, unknown => 0}).

mint(System, Counts) ->
    receive
        Message ->
            case erx_net_admit:mint(System, Message) of
                {ok, Tag, Grantee, Limits} ->
                    _ = erx_facet:minted(Tag, mint_one(Grantee, Limits)),
                    mint(System, Counts);
                {refused, Reason, Tag} ->
                    _ = erx_facet:minted(Tag, {error, Reason}),
                    mint(System, count(refused, Counts));
                {counts, From} ->
                    gen_server:reply(From, Counts),
                    mint(System, Counts);
                unknown ->
                    mint(System, count(unknown, Counts))
            end
    end.

count(Key, Counts) ->
    maps:update_with(Key, fun(N) -> N + 1 end, Counts).

%% The answer to one admitted request: the grant over this domain's connection to the
%% grantee, or the refusal.
mint_one(Grantee, Limits) ->
    case erx_connections:connection(Grantee) of
        {ok, Connection} -> erx_net:mint_grant(Grantee, Connection, Limits, erx_dist);
        {error, _} = Error -> Error
    end.

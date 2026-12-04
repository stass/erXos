%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_ether).
-moduledoc """
The `ether` interface (docs/design-wifi.md, "The `ether` interface and `wlan0`";
abi/services/ether.txt): a domain that drives a network medium lends it to the network
domain, which serves one service of this interface per interface it lends, named after the
interface.

**The lender's side** is erx_ether_lender, in the client application every domain boots:
an offer to the facet the lending domain holds, whose answer names the link's driver, the
reference every message of the link carries, and the credit the driver grants the lender,
in frames. The lender and the driver then exchange plain messages, whose one shape and
decoder are erx_ether_message's.

**The network domain's side** is the mint, start_mint/1, which names itself the mint of one
lent interface's service and starts a facet for each grant to a domain other than the
system domain, ending with the mint and with this domain's connection to the grantee. The
facet passes only an offer whose fields offered/1 admits; it makes the link's reference
and starts the interface's link, a temporary child of `erx_net_interfaces` under the
interface's name, whose driver runs erx_net_ether over the offering process, under the
grant's `max_heap_size` and ending with the facet; a grant without one starts no
facet. An
offer through the facet that started the link which holds the name ends that link and
starts its own, so a link its lender gave up, answered past the lender's deadline, never
holds the name; an offer through another domain's facet while that link lives is
answered `busy`. The link's end, the lender's end among its causes, frees the name for
the next. erx_net_admit takes the mint's requests and the driver's messages out of their
envelopes (mint/3, lent/2).
""".

-behaviour(erx_facet).

-include("generated/erx_abi.hrl").

-export([start_mint/1, offered/1]).
-export([mint_init/2]).
-export([init/1, admit/3]).

-export_type([offered/0]).

-type offered() :: #{lladdr := <<_:48>>, mtu := ?ERX_ETHER_MTU_MIN..?ERX_ETHER_MTU_MAX,
                     credit := 1..?ERX_ETHER_CREDIT_MAX}.

%%% The network domain's side: the mint and its facets

-doc """
Starts the mint of the service that lends `Interface`, named after it, linked to the caller,
and names it the service's mint before it returns. `Interface` is the network domain's
configuration of the name, as erx_net_sup takes an interface, without its transport, which
the offer gives.
""".
-spec start_mint(#{name := atom(), ip4 := dhcp | map(), ingress => map()}) -> {ok, pid()}.
start_mint(#{name := Name} = Interface) when is_atom(Name) ->
    proc_lib:start_link(?MODULE, mint_init, [self(), Interface]).

-doc false.
mint_init(Parent, #{name := Name} = Interface) ->
    ok = erx_facet:provide(Name, self()),
    proc_lib:init_ack(Parent, {ok, self()}),
    mint(erx_kernel_records:system_domain(), Interface).

mint(System, #{name := Name} = Interface) ->
    receive
        Message ->
            case erx_net_admit:mint(System, Name, Message) of
                {ok, Tag, Grantee, Limits} -> _ = erx_facet:minted(Tag, grant(Grantee, Limits, Interface));
                {refused, Reason, Tag} -> _ = erx_facet:minted(Tag, {error, Reason});
                unknown -> ok
            end,
            mint(System, Interface)
    end.

%% The facet for Grantee, over this domain's connection to it.
grant(Grantee, Limits, Interface) ->
    case erx_connections:connection(Grantee) of
        {ok, Connection} ->
            erx_facet:start(?MODULE, Limits#{grantee => Grantee, ends_with => [Connection, self()],
                                              exports => erx_dist, interface => Interface}, #{});
        {error, _} = Error ->
            Error
    end.

%% A grant without max_heap_size starts no facet, so no driver runs unbounded.
-doc false.
init(#{grantee := _, exports := _, interface := _, max_heap_size := _} = Grant) ->
    {ok, (maps:with([grantee, exports, interface, max_heap_size], Grant))#{link => none}}.

-doc false.
admit({offer, Offer}, Lender, S) ->
    case offered(Offer) of
        {ok, Offered} -> start_interface(Offered, Lender, S);
        error -> {refuse, badarg, S}
    end;
admit(_Request, _Lender, S) ->
    {refuse, badarg, S}.

%% Starts the link of an admitted offer under a reference made here, and answers its
%% driver, the link supervisor's child `driver`, which runs under the grant's heap limit
%% and ends with this facet. The link is temporary, so a reference names one driver's
%% life: a link that ended is never started again under it. The link this facet started
%% last, which is its grantee's, is ended by the grantee's next offer, which takes its
%% place; another grantee's link that holds the name makes the offer `busy`.
start_interface(Offered, Lender, #{interface := #{name := Name}, link := Held} = S) ->
    case start_link(Offered, Lender, S) of
        {error, {already_started, Held}} ->
            _ = supervisor:terminate_child(erx_net_interfaces, Name),
            started(start_link(Offered, Lender, S), Offered, S);
        Started ->
            started(Started, Offered, S)
    end.

start_link(Offered, Lender, #{grantee := Grantee, exports := Exports, interface := Interface,
                              max_heap_size := Words}) ->
    Ref = make_ref(),
    Medium = Offered#{medium => Lender, lender => Grantee, exports => Exports, ref => Ref,
                      facet => self(), max_heap_size => Words},
    Link = #{id => maps:get(name, Interface), type => supervisor, restart => temporary,
             start => {erx_net_sup, start_link_sup, [Interface#{transport => {erx_net_ether, Medium}}]}},
    case supervisor:start_child(erx_net_interfaces, Link) of
        {ok, Sup} when is_pid(Sup) -> {ok, Sup, Ref};
        Other -> Other
    end.

started({ok, Sup, Ref}, #{credit := Credit}, S) ->
    case lists:keyfind(driver, 1, children(Sup)) of
        {driver, Driver, worker, _} when is_pid(Driver) ->
            {reply, {ok, #{driver => Driver, ref => Ref, credit => Credit}}, S#{link := Sup}};
        _Ended ->
            {refuse, failed, S}
    end;
started({error, {already_started, _Other}}, _Offered, S) ->
    {refuse, busy, S};
started(_NotStarted, _Offered, S) ->
    {refuse, failed, S}.

%% The children of a link supervisor, none once it has ended: a link whose driver ends in
%% its first moments is answered as started and may be gone by the time it is asked.
children(Sup) ->
    try supervisor:which_children(Sup)
    catch exit:_Ended -> []
    end.

-doc """
The offer as the network domain admits it: a map of exactly `lladdr`, a 6-byte unicast
address other than zero, as `wlan0`'s own address is (docs/design-wifi.md, "The chip",
"The address"); `mtu`, from ether_mtu_min to ether_mtu_max; and `credit`, from 1 to
ether_credit_max frames (abi/services/ether.txt). Anything else is `error`.
""".
-spec offered(term()) -> {ok, offered()} | error.
offered(#{lladdr := <<Group:8, _:40>> = Lladdr, mtu := Mtu, credit := Credit} = Offer)
  when map_size(Offer) =:= 3, Group band 1 =:= 0, Lladdr =/= <<0:48>>,
       is_integer(Mtu), Mtu >= ?ERX_ETHER_MTU_MIN, Mtu =< ?ERX_ETHER_MTU_MAX,
       is_integer(Credit), Credit >= 1, Credit =< ?ERX_ETHER_CREDIT_MAX ->
    {ok, Offer};
offered(_Offer) ->
    error.

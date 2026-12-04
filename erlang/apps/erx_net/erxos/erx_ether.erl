%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_ether).
-moduledoc """
The `ether` interface (docs/design-wifi.md, "The `ether` interface and `wlan0`";
abi/services/ether.txt): a domain that drives a network medium lends it to the network
domain, which serves one service of this interface per interface it lends, named after the
interface.

**The lender's side** is offer/2, a gen_server call to the facet the lending domain holds.
Its answer names the link's driver, the reference every message of the link carries, and
the credit the driver grants the lender, in frames. The lender and the driver then exchange
plain messages, each `{erx_ether, Ref, What, Value}`:

* `frames`, a list of Ethernet frames without their frame check sequence, each a binary,
  both ways, within the credit the receiver granted, one unit per frame;
* `credit`, units returned as the receiver passes frames on, both ways;
* `link`, `up` or `down`, from the lender only: the latest state of its medium.

**The network domain's side** is the mint, start_mint/1, which names itself the mint of one
lent interface's service and starts a facet for each grant to a domain other than the
system domain, ending with the mint and with this domain's connection to the grantee. The
facet passes only an offer whose fields offered/1 admits; it makes the link's reference
and starts the interface's link, a temporary child of `erx_net_interfaces` under the
interface's name, whose driver runs erx_net_ether over the offering process, under the
grant's `max_heap_size` and ending with the facet; a grant without one starts no
facet. A second
offer while that link lives is answered `busy`, and the link's end, the lender's end among
its causes, frees the name for the next. erx_net_admit takes the mint's requests and the
driver's messages out of their envelopes (mint/3, lent/2).

**The decoder**, decode/3, is the driver's check of one message from the lender, a pure
function of the message, the link's reference and its MTU, bounded before it walks a list.
""".

-behaviour(erx_facet).

-include("generated/erx_abi.hrl").
-include("erx_net_eth.hrl").

-export([offer/2]).
-export([start_mint/1, offered/1, decode/3]).
-export([mint_init/2]).
-export([init/1, admit/3]).

-export_type([offered/0, decoded/0]).

-type offered() :: #{lladdr := <<_:48>>, mtu := ?ERX_ETHER_MTU_MIN..?ERX_ETHER_MTU_MAX,
                     credit := 1..?ERX_ETHER_CREDIT_MAX}.
-type decoded() :: {frames, [binary()], Dropped :: [too_long | malformed]}
                 | {credit, 1..?ERX_ETHER_CREDIT_MAX}
                 | {link, up | down}
                 | {drop, stale | malformed}.

%%% The lender's side

-doc """
Offers the medium to the network domain through Facet: the link's driver, the reference
its messages carry and the credit the driver grants, the offer's own; `busy` while a link
of this name lives; `badarg` for an offer offered/1 refuses; `failed` when the link did not
start. The call waits as long as the facet lives, as every call of the stack does, since
a link starts without waiting on any device; a facet that has ended fails the call, and
the caller's domain restarts and is granted a new one.
""".
-spec offer(pid(), offered()) ->
          {ok, #{driver := pid(), ref := reference(), credit := pos_integer()}} | {error, term()}.
offer(Facet, Offer) when is_pid(Facet) ->
    gen_server:call(Facet, {offer, Offer}, infinity).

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
    {ok, maps:with([grantee, exports, interface, max_heap_size], Grant)}.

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
%% life: a link that ended is never started again under it.
start_interface(#{credit := Credit} = Offered, Lender,
                #{grantee := Grantee, exports := Exports, interface := #{name := Name} = Interface,
                  max_heap_size := Words} = S) ->
    Ref = make_ref(),
    Medium = Offered#{medium => Lender, lender => Grantee, exports => Exports, ref => Ref,
                      facet => self(), max_heap_size => Words},
    Link = #{id => Name, type => supervisor, restart => temporary,
             start => {erx_net_sup, start_link_sup, [Interface#{transport => {erx_net_ether, Medium}}]}},
    case supervisor:start_child(erx_net_interfaces, Link) of
        {ok, Sup} when is_pid(Sup) ->
            case lists:keyfind(driver, 1, children(Sup)) of
                {driver, Driver, worker, _} when is_pid(Driver) ->
                    {reply, {ok, #{driver => Driver, ref => Ref, credit => Credit}}, S};
                _Ended ->
                    {refuse, failed, S}
            end;
        {error, {already_started, _}} ->
            {refuse, busy, S};
        _NotStarted ->
            {refuse, failed, S}
    end.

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

%%% The decoder

-doc """
One message of the link Ref, with its envelope taken off, as the driver reads it:

* `{frames, Kept, Dropped}`: of a list of at most ether_credit_max entries, each binary of
  at most the MTU and the Ethernet header, in order, and the reason for each other entry,
  `too_long` or `malformed` for one that is no binary;
* `{credit, N}` for N from 1 to ether_credit_max;
* `{link, up | down}`;
* `{drop, stale}` for a message of the link's shape under another reference, a link that
  ended; `{drop, malformed}` for anything else, a frames list that is longer than its
  bound or improper included.

The credit a message may use, and the credit it may return, are the transport's to check
against what it granted and sent (erx_net_ether).
""".
-spec decode(term(), reference(), pos_integer()) -> decoded().
decode({erx_ether, Ref, What, Value}, Ref, Mtu) ->
    message(What, Value, Mtu);
decode({erx_ether, Other, What, _Value}, _Ref, _Mtu)
  when is_reference(Other), (What =:= frames orelse What =:= credit orelse What =:= link) ->
    {drop, stale};
decode(_Message, _Ref, _Mtu) ->
    {drop, malformed}.

message(frames, Frames, Mtu) ->
    case bounded(Frames, ?ERX_ETHER_CREDIT_MAX) of
        true -> frames(Frames, Mtu + ?ETHER_HDR_LEN, [], []);
        false -> {drop, malformed}
    end;
message(credit, N, _Mtu) when is_integer(N), N >= 1, N =< ?ERX_ETHER_CREDIT_MAX ->
    {credit, N};
message(link, State, _Mtu) when State =:= up; State =:= down ->
    {link, State};
message(_What, _Value, _Mtu) ->
    {drop, malformed}.

%% Whether List is a proper list of at most Max entries, walking no more than Max + 1 cells.
bounded([], _Max) -> true;
bounded([_ | _], 0) -> false;
bounded([_ | Rest], Max) -> bounded(Rest, Max - 1);
bounded(_Improper, _Max) -> false.

frames([], _Most, Kept, Dropped) ->
    {frames, lists:reverse(Kept), lists:reverse(Dropped)};
frames([Frame | Rest], Most, Kept, Dropped) when is_binary(Frame), byte_size(Frame) =< Most ->
    frames(Rest, Most, [Frame | Kept], Dropped);
frames([Frame | Rest], Most, Kept, Dropped) when is_binary(Frame) ->
    frames(Rest, Most, Kept, [too_long | Dropped]);
frames([_NotBinary | Rest], Most, Kept, Dropped) ->
    frames(Rest, Most, Kept, [malformed | Dropped]).

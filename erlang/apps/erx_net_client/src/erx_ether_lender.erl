%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_ether_lender).
-moduledoc """
The lender's side of the `ether` interface (docs/design-wifi.md, "The `ether` interface and
`wlan0`"; abi/services/ether.txt), in the client application every domain boots, so a
domain that drives a medium lends it without loading the network stack, whose side,
the mint, its facets and the driver's decoder, is erx_ether.

An offer is asynchronous: offer/2 sends it and answers the request, answer/2 recognizes
its answer among the lender's messages, and abandon/1 gives it up at the lender's own
deadline, so a network domain whose facet stops answering never holds the lender, which
is also the medium's process (docs/design-recovery.md, "Waiting on an absent peer is a
pause").

Once a link lives, message/2 takes the driver's messages out of their envelope, by the
link's reference, as erx_sdio:interrupt/2 takes the SDIO host's: a frames list bounded by
ether_credit_max before it is walked, or a credit return; link/3 and credit/3 send the
lender's own.
""".

-include("generated/erx_abi.hrl").

-export([offer/2, answer/2, abandon/1]).
-export([message/2, link/3, credit/3]).
-export_type([answer/0, message/0]).

-doc "An offer's answer: the link's driver, reference and credit, or why there is none.".
-type answer() :: {ok, #{driver := pid(), ref := reference(), credit := pos_integer()}}
                | {error, busy | badarg | failed | gone}.
-doc "A message of a live link, of an ended one, or of no link at all.".
-type message() :: {frames, [term()]} | {credit, 1..?ERX_ETHER_CREDIT_MAX}
                 | {drop, stale | malformed} | other.

-doc """
Sends the offer of the medium to the network domain's facet Facet: its unicast address,
its MTU and the credit it grants (erx_ether:offered/1 is the facet's check). The answer
arrives as a message answer/2 recognizes.
""".
-spec offer(pid(), #{lladdr := <<_:48>>, mtu := pos_integer(), credit := pos_integer()}) ->
          gen_server:request_id().
offer(Facet, Offer) when is_pid(Facet) ->
    gen_server:send_request(Facet, {offer, Offer}).

-doc """
The answer of the offer Request if Message is it: the facet's answer, or `gone` for a facet
that ended before it answered; `no_reply` for any other message.
""".
-spec answer(term(), gen_server:request_id()) -> answer() | no_reply.
answer(Message, Request) ->
    case gen_server:check_response(Message, Request) of
        no_reply -> no_reply;
        {reply, Answer} -> Answer;
        {error, {_Down, _Facet}} -> {error, gone}
    end.

-doc """
Gives up the offer Request at the lender's deadline: its answer if it has just arrived,
otherwise `timeout`, after which no answer of it is delivered.
""".
-spec abandon(gen_server:request_id()) -> answer() | timeout.
abandon(Request) ->
    case gen_server:receive_response(Request, 0) of
        timeout -> timeout;
        {reply, Answer} -> Answer;
        {error, {_Down, _Facet}} -> {error, gone}
    end.

-doc """
A message the lender received, out of its envelope, for the link of reference Ref, or
`none` while no link lives: `{frames, List}` of at most ether_credit_max entries, whose
entries the lender checks as it passes them on; `{credit, N}`; `{drop, stale}` for a
link's message under another reference; `{drop, malformed}` for one in the link's
envelope of no message's shape; `other` for anything else.
""".
-spec message(term(), reference() | none) -> message().
message({erx_origin, _Domain, {erx_ether, Ref, What, Value}}, Ref) when is_reference(Ref) ->
    shape(What, Value);
message({erx_origin, _Domain, {erx_ether, Other, _What, _Value}}, _Ref) when is_reference(Other) ->
    {drop, stale};
message({erx_origin, _Domain, {erx_ether, _Other, _What, _Value}}, _Ref) ->
    {drop, malformed};
message(_Message, _Ref) ->
    other.

shape(frames, Frames) ->
    case bounded(Frames, ?ERX_ETHER_CREDIT_MAX) of
        true -> {frames, Frames};
        false -> {drop, malformed}
    end;
shape(credit, N) when is_integer(N), N >= 1, N =< ?ERX_ETHER_CREDIT_MAX ->
    {credit, N};
shape(_What, _Value) ->
    {drop, malformed}.

%% Whether List is a proper list of at most Max entries, found without walking past Max.
bounded([], _Max) -> true;
bounded([_ | _], 0) -> false;
bounded([_ | Rest], Max) -> bounded(Rest, Max - 1);
bounded(_Improper, _Max) -> false.

-doc "Tells the driver Driver of the link Ref the medium's state, the latest only.".
-spec link(pid(), reference(), up | down) -> ok.
link(Driver, Ref, State) when State =:= up; State =:= down ->
    Driver ! {erx_ether, Ref, link, State},
    ok.

-doc "Returns N units of the credit the driver Driver of the link Ref used.".
-spec credit(pid(), reference(), 1..?ERX_ETHER_CREDIT_MAX) -> ok.
credit(Driver, Ref, N) ->
    Driver ! {erx_ether, Ref, credit, N},
    ok.

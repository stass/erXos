%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_ether_message).
-moduledoc """
The messages of a lent link (docs/design-wifi.md, "The `ether` interface and `wlan0`";
abi/services/ether.txt), each `{erx_ether, Ref, What, Value}`, written by send/3 and read
by decode/4 on both sides: the network domain's driver (erx_net_ether) reads the lender's,
and the lender (erx_ether_lender) the driver's. The module owns the shape, so both sides
agree on what a message is, which of them is stale and which malformed.

* `frames`, a list of Ethernet frames without their frame check sequence, each a binary,
  both ways, within the credit the receiver granted, one unit per frame;
* `credit`, units returned as the receiver passes frames on, both ways;
* `link`, `up` or `down`, from the lender only: the latest state of its medium.

Each is in this module's envelope, the link's reference; the domain's envelope,
`{erx_origin, D, Message}`, is each side's to take off before decode/4.
""".

-include("generated/erx_abi.hrl").
-include("erx_net_eth.hrl").

-export([send/3, send_nosuspend/3, decode/4]).
-export_type([offer/0, sender/0, decoded/0]).

-doc "An offer of a medium: its unicast address, its MTU and the credit it grants, in frames.".
-type offer() :: #{lladdr := <<_:48>>, mtu := ?ERX_ETHER_MTU_MIN..?ERX_ETHER_MTU_MAX,
                   credit := 1..?ERX_ETHER_CREDIT_MAX}.
-doc "The side that sent a message: the lender of the medium or the link's driver.".
-type sender() :: lender | driver.
-doc """
A message read: the frames of a list within its bound, kept and dropped by reason, a
credit return, the lender's link state, or the reason the message is dropped whole.
""".
-type decoded() :: {frames, [binary()], Dropped :: [too_long | malformed]}
                 | {credit, 1..?ERX_ETHER_CREDIT_MAX}
                 | {link, up | down}
                 | {drop, stale | malformed}.

-doc "Sends To the message What with Value of the link Ref.".
-spec send(pid(), reference(), {frames, [binary()]} | {credit, 1..?ERX_ETHER_CREDIT_MAX} | {link, up | down}) -> ok.
send(To, Ref, {What, Value}) ->
    To ! {erx_ether, Ref, What, Value},
    ok.

-doc """
send/3's message, sent without suspending the sender: `busy` where the lane to To's
domain refused it, so a process that must never wait on another domain, the lender's,
learns the message did not go.
""".
-spec send_nosuspend(pid(), reference(), {frames, [binary()]} | {credit, 1..?ERX_ETHER_CREDIT_MAX} | {link, up | down}) ->
          ok | busy.
send_nosuspend(To, Ref, {What, Value}) ->
    case erlang:send(To, {erx_ether, Ref, What, Value}, [nosuspend]) of
        ok -> ok;
        nosuspend -> busy
    end.

-doc """
One message Sender sent on the link Ref, of the MTU Mtu, with the domain's envelope taken
off, or `none` for Ref while no link lives:

* `{frames, Kept, Dropped}`: of a list of at most ether_credit_max entries, each binary of
  at most the MTU and the Ethernet header, in order, and the reason for each other entry,
  `too_long` or `malformed` for one that is no binary;
* `{credit, N}` for N from 1 to ether_credit_max;
* `{link, up | down}`, from the lender only;
* `{drop, stale}` for a message Sender sends under another reference, of a link that
  ended; `{drop, malformed}` for anything else, a frames list longer than its bound or
  improper included.

The list is bounded before it is walked. The credit a message may use, and the credit it
may return, are the receiver's to check against what it granted and sent.
""".
-spec decode(term(), reference() | none, pos_integer(), sender()) -> decoded().
decode({erx_ether, Ref, What, Value}, Ref, Mtu, Sender) when is_reference(Ref) ->
    case sends(Sender, What) of
        true -> message(What, Value, Mtu);
        false -> {drop, malformed}
    end;
decode({erx_ether, Other, What, _Value}, _Ref, _Mtu, Sender) when is_reference(Other) ->
    case sends(Sender, What) of
        true -> {drop, stale};
        false -> {drop, malformed}
    end;
decode(_Message, _Ref, _Mtu, _Sender) ->
    {drop, malformed}.

%% The messages each side sends.
sends(_Sender, frames) -> true;
sends(_Sender, credit) -> true;
sends(lender, link) -> true;
sends(_Sender, _What) -> false.

message(frames, Frames, Mtu) ->
    %% erx-seed: ether-frames-bound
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

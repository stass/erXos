%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_net_ether).
-moduledoc """
The transport of a medium another erXos domain lends through the `ether` interface
(docs/design-network-stack.md, "The driver"; docs/design-wifi.md, "The `ether` interface
and `wlan0`"): its medium is the offering process, the lender, in the lending domain, and
the link's messages are erx_ether's.

* **The start.** `init/1` makes the link's reference, exports the driver toward the
  lending domain with send alone, monitors the lender, and tells the facet that started the
  link the driver's pid and the reference, which the facet's answer carries. The link
  information is the offer's: `ethernet`, its address and MTU, `down` until the lender's
  first link message, a `tx_limit` of the lender's credit and `finish` `none`, since
  nothing beyond the frame layer finishes a checksum.
* **Receiving.** Only a message in the lending domain's envelope is the lender's; one
  from any other domain is dropped as `stranger`. erx_ether:decode/3 reads it: a message
  under another reference is dropped as `stale`, so nothing sent to a link that ended acts
  on the one that replaced it, and a malformed one as `malformed`. A frames message holds
  at most the credit the driver granted, the offer's own, else it is dropped whole as
  `over_credit`; its frames go up as one batch, and the units of the whole message return
  to the lender at once, as the driver hands the batch on in the same step.
* **Transmitting.** The driver's frames leave as one frames message per `transmit/2`,
  within the lender's credit: at none left it takes nothing and the lender's next credit
  message is `writable`. A credit message returning more than is outstanding is dropped
  as `over_credit`, so the lender never holds more than it granted. A frame longer than
  the MTU and the Ethernet header is dropped as `too_long`, and a delayed frame, a run or
  a zoned packet, which a `finish` of `none` never meets, as `malformed`.
* **Ending.** The lender's end stops the medium with `far_end`.

The configuration, made by the facet from the admitted offer (erx_ether:offer/1):
`lladdr`, `mtu` and `credit`; `medium`, the lender's pid; `lender`, its domain;
`exports`, the export table's module; and `started`, the facet's pid and its tag.
""".

-behaviour(erx_net_driver).

-export([init/1, event/2, transmit/2]).

-define(ETHER_HDR_LEN, 14).

-record(ether, {medium :: pid(),
                lender :: pos_integer(),
                ref :: reference(),
                mtu :: pos_integer(),
                %% The credit the driver granted the lender: the most frames one message may hold.
                rx_credit :: pos_integer(),
                %% The credit the lender granted and the units of it the driver may still use.
                tx_credit :: pos_integer(),
                tx_free :: non_neg_integer(),
                %% Frames of the current transmit/2, newest first.
                out = [] :: [binary()]}).

-doc false.
init(#{lladdr := Lladdr, mtu := Mtu, credit := Credit, medium := Medium, lender := Lender,
       exports := Exports, started := {Facet, Tag}}) ->
    Ref = make_ref(),
    ok = Exports:export(self(), [send], Lender),
    _ = erlang:monitor(process, Medium),
    Facet ! {Tag, self(), Ref},
    {ok, #{link => ethernet, lladdr => Lladdr, mtu => Mtu, state => down, tx_limit => Credit,
           finish => none},
     #ether{medium = Medium, lender = Lender, ref = Ref, mtu = Mtu, rx_credit = Credit,
            tx_credit = Credit, tx_free = Credit}}.

-doc false.
event({erx_origin, Lender, Message}, #ether{lender = Lender, ref = Ref, mtu = Mtu} = T) ->
    lent(erx_ether:decode(Message, Ref, Mtu), T);
event({erx_origin, _Stranger, _Message}, T) ->
    {[{dropped, stranger}], T};
event({'DOWN', _, process, Medium, _Reason}, #ether{medium = Medium}) ->
    {stop, far_end};
event(_Msg, T) ->
    {[], T}.

lent({frames, Kept, Dropped}, #ether{rx_credit = Credit} = T) ->
    case length(Kept) + length(Dropped) of
        Units when Units > Credit ->
            {[{dropped, over_credit} || _ <- lists:seq(1, Units)], T};
        0 ->
            {[], T};
        Units ->
            ok = send({credit, Units}, T),
            {[{dropped, Reason} || Reason <- Dropped] ++ [{frames, Kept}], T}
    end;
lent({credit, N}, #ether{tx_credit = Credit, tx_free = Free} = T) when Free + N =< Credit ->
    {[writable], T#ether{tx_free = Free + N}};
lent({credit, _N}, T) ->
    {[{dropped, over_credit}], T};
lent({link, State}, T) ->
    {[{link, State}], T};
lent({drop, Reason}, T) ->
    {[{dropped, Reason}], T}.

-doc false.
transmit(Frames, T0) ->
    {Answer, #ether{out = Out} = T} = erx_net_driver:transmit_each(fun one/2, Frames, T0),
    case Out of
        [] -> ok;
        _ -> ok = send({frames, lists:reverse(Out)}, T)
    end,
    {Answer, T#ether{out = []}}.

%% One frame of a transmit/2 into the message it builds, within the lender's credit.
one(_Frame, #ether{tx_free = 0} = T) ->
    {full, T};
one(Frame, #ether{mtu = Mtu, tx_free = Free, out = Out} = T) when is_binary(Frame); is_list(Frame) ->
    case iolist_size(Frame) =< Mtu + ?ETHER_HDR_LEN of
        true -> {ok, T#ether{tx_free = Free - 1, out = [iolist_to_binary(Frame) | Out]}};
        false -> {{drop, too_long}, T}
    end;
one(_DelayedRunOrZoned, T) ->
    {{drop, malformed}, T}.

send({What, Value}, #ether{medium = Medium, ref = Ref}) ->
    Medium ! {erx_ether, Ref, What, Value},
    ok.

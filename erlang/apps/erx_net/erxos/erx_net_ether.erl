%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_net_ether).
-moduledoc """
The transport of a medium another erXos domain lends through the `ether` interface
(docs/design-network-stack.md, "The driver"; docs/design-wifi.md, "The `ether` interface
and `wlan0`"): its medium is the offering process, the lender, in the lending domain, and
the link's messages are erx_ether_message's.

* **The start.** `init/1` exports the driver toward the lending domain with send alone,
  monitors the lender and the facet that started the link, and sets the driver's heap
  limit, the grant's `max_heap_size`, counting the binaries it holds, so a lender that
  sends past its credit has the driver killed rather than queueing without bound
  (docs/design-domains.md, "Processes a facet starts"). The facet made the link's
  reference, and answers it with the driver's pid. The link information is the offer's:
  `ethernet`, its address and MTU, `down` until the lender's first link message, a
  `tx_limit` of the lender's credit and `finish` `none`, since nothing beyond the frame
  layer finishes a checksum.
* **Receiving.** Only a message in the lending domain's envelope is the lender's; one
  from any other domain is dropped as `stranger`; erx_net_admit:lent/2 tells which and
  takes the envelope off. erx_ether_message:decode/4 reads the lender's message: a message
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
* **Ending.** The lender's end stops the medium with `far_end`, the facet's with `facet`;
  past its heap limit the driver is killed.

The configuration, made by the facet from the admitted offer (erx_ether:offered/1):
`lladdr`, `mtu` and `credit`; `medium`, the lender's pid; `lender`, its domain;
`exports`, the export table's module; `ref`, the link's reference; `facet`, the facet's
pid; and `max_heap_size`, the grant's heap limit in words.
""".

-behaviour(erx_net_driver).

-export([init/1, event/2, transmit/2]).

-include("erx_net_eth.hrl").

-record(ether, {medium :: pid(),
                facet :: pid(),
                lender :: pos_integer(),
                ref :: reference(),
                mtu :: pos_integer(),
                %% The credit the driver granted the lender: the most frames one message may hold.
                rx_credit :: pos_integer(),
                %% The credit the lender granted and the units of it the driver may still use.
                tx_credit :: pos_integer(),
                tx_free :: non_neg_integer(),
                %% The frames message the current transmit/2 builds, newest frame first.
                batch = [] :: [binary()]}).

-doc false.
init(#{lladdr := Lladdr, mtu := Mtu, credit := Credit, medium := Medium, lender := Lender,
       exports := Exports, ref := Ref, facet := Facet, max_heap_size := Words}) ->
    _ = process_flag(max_heap_size, #{size => Words, kill => true, error_logger => false,
                                      include_shared_binaries => true}),
    ok = Exports:export(self(), [send], Lender),
    _ = erlang:monitor(process, Medium),
    _ = erlang:monitor(process, Facet),
    {ok, #{link => ethernet, lladdr => Lladdr, mtu => Mtu, state => down, tx_limit => Credit,
           finish => none},
     #ether{medium = Medium, facet = Facet, lender = Lender, ref = Ref, mtu = Mtu,
            rx_credit = Credit, tx_credit = Credit, tx_free = Credit}}.

-doc false.
event(Message, #ether{lender = Lender, ref = Ref, mtu = Mtu} = T) ->
    case erx_net_admit:lent(Lender, Message) of
        {lent, Lent} -> lender_message(erx_ether_message:decode(Lent, Ref, Mtu, lender), T);
        stranger -> {[{dropped, stranger}], T};
        local -> local(Message, T)
    end.

local({'DOWN', _, process, Medium, _Reason}, #ether{medium = Medium}) ->
    {stop, far_end};
local({'DOWN', _, process, Facet, _Reason}, #ether{facet = Facet}) ->
    {stop, facet};
local(_Msg, T) ->
    {[], T}.

%% What one decoded message of the lender does.
lender_message({frames, Kept, Dropped}, #ether{rx_credit = Credit} = T) ->
    case length(Kept) + length(Dropped) of
        Units when Units > Credit ->
            {[{dropped, over_credit} || _ <- lists:seq(1, Units)], T};
        0 ->
            {[], T};
        Units ->
            ok = send({credit, Units}, T),
            {[{dropped, Reason} || Reason <- Dropped] ++ [{frames, Kept}], T}
    end;
lender_message({credit, N}, #ether{tx_credit = Credit, tx_free = Free} = T) when Free + N =< Credit ->
    {[writable], T#ether{tx_free = Free + N}};
lender_message({credit, _N}, T) ->
    {[{dropped, over_credit}], T};
lender_message({link, State}, T) ->
    {[{link, State}], T};
lender_message({drop, Reason}, T) ->
    {[{dropped, Reason}], T}.

-doc false.
transmit(Frames, T0) ->
    {Answer, #ether{batch = Batch} = T} = erx_net_driver:transmit_each(fun one/2, Frames, T0),
    case Batch of
        [] -> ok;
        _ -> ok = send({frames, lists:reverse(Batch)}, T)
    end,
    {Answer, T#ether{batch = []}}.

%% One frame of a transmit/2 into the message it builds, within the lender's credit.
one(_Frame, #ether{tx_free = 0} = T) ->
    {full, T};
one(Frame, #ether{mtu = Mtu, tx_free = Free, batch = Batch} = T) when is_binary(Frame); is_list(Frame) ->
    case iolist_size(Frame) =< Mtu + ?ETHER_HDR_LEN of
        true -> {ok, T#ether{tx_free = Free - 1, batch = [iolist_to_binary(Frame) | Batch]}};
        false -> {{drop, too_long}, T}
    end;
one(_DelayedRunOrZoned, T) ->
    {{drop, malformed}, T}.

send({What, Value}, #ether{medium = Medium, ref = Ref}) ->
    erx_ether_message:send(Medium, Ref, {What, Value}).

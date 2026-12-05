%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_bwfm_lend).
-moduledoc """
The lending of `wlan0` to the network domain (docs/design-wifi.md, "The `ether` interface
and `wlan0`"), the chip process's pure core: next/2 takes one input and answers the
actions the chip process carries out, in order, and the next state. An action that makes
a handle the core needs, a request or a timer, is answered by the chip process with the
input that hands it over (`{asked, Asked, Timer}`, `{paused, Timer}`, `no_facet`,
`refused` for an offer its lane refused, an
abandoned offer's `{answer, Answer}`), in the same step.

Where the lending stands: `idle` until the chip's description gives the address;
`offering` while the chip process looks the facet up and sends the offer; `{asking, Asked,
Timer}` under the offer's deadline, `wifi_offer_ms`; `{pausing, Timer}` while erx_ladder's
pause runs, `none` until the chip process hands its timer over; and `{lent, Driver, Ref}` while a link lives. Each timer is matched by its own
reference, so a timer of a stage that has passed does nothing.

* An offer answered with a link tells its driver the port's state before anything else,
  monitors it, and starts the pause afresh.
* A facet not installed, an offer its lane refused, one refused `busy` or `failed`, one
  whose facet ended
  (`gone`), one answered in no shape of the interface's (`malformed`, counted
  `offer_malformed`), one unanswered by its deadline, and the driver's end are an absent
  peer: the next offer follows the pause, the attach's, `wifi_attach_pause_ms` doubled up
  to `wifi_attach_pause_max_ms`. The first of a run of such waits is logged with its
  reason, but for a facet not yet installed, which is waited for silently, as the attach
  waits for its own; the rest are silent until a link is made.
* An offer refused `badarg` is the chip process's own fault and ends it.
* The driver's messages, read by erx_ether_lender:message/3: while the port is closed the
  frames are dropped and their credit returned at once, each counted
  `ether_port_closed`, and each entry the decoder drops by its reason; with the port open
  the frames go to the bus (`transmit`), their credit returned as they leave for the
  chip (`sent`), and the credit of each entry the decoder drops at once. `wlan0`
  carries IPv4, ARP and IPv6 alone, both ways: a driver's frame of any other ethertype,
  a tagged or a length-field one included, is dropped, counted `ether_type`, and one
  shorter than an Ethernet header `ether_short`, each with its credit returned at once,
  so EAPOL travels only on the station's own key path. A frames message
  past the credit, the grant less the frames still at the bus, is dropped whole, each of its entries counted `ether_over_credit`; a
  stale or malformed message counts one, as the driver counts what it drops.
* The port's closing and the link's end have the bus forget the link's frames still
  queued for the chip (`forget`), so none reaches it with the port closed; the bus
  counts them `ether_port_closed` and answers their credit as `sent`, returned to a link
  that lives.
* The frames the chip sends, but EAPOL's, go to the driver only while the port is open,
  within the credit the driver granted in its answer, in one message a pass; each other
  is counted `port_closed` while the port is closed, `ether_type` while it is open and
  of an ethertype `wlan0` does not carry, spending no credit, and `ether_no_credit`
  while it is open and no credit is left.
  The driver's credit returns raise what is left of it up to its grant, and one past
  the grant is counted `ether_over_credit`.
""".

-include("generated/erx_abi.hrl").

-export([new/1, next/2, asked/1, link_ref/1, dropped/1]).
-export_type([lend/0, input/0, action/0]).

-record(lend, {
    offer_ms :: pos_integer(),
    pause :: erx_ladder:pause(),
    stage = idle :: idle | offering | {pausing, reference() | none}
                  | {asking, erx_ether_lender:asked(), reference()} | {lent, pid(), reference()},
    offer = none :: none | erx_ether_message:offer(),
    port = closed :: closed | open,
    %% The credit the link's driver granted, and how much of it is left to send on.
    granted = 0 :: non_neg_integer(),
    toward = 0 :: non_neg_integer(),
    %% The driver's frames handed to the bus and not yet gone to the chip.
    queued = 0 :: non_neg_integer(),
    %% Whether this run of waits has logged its reason.
    logged = false :: boolean(),
    dropped = erx_wifi_counts:new() :: erx_wifi_counts:counts()
}).

-opaque lend() :: #lend{}.
-type input() :: {chip, <<_:48>>} | no_facet | refused | {asked, erx_ether_lender:asked(), reference()}
               | {paused, reference()} | {timeout, reference()} | {answer, erx_ether_lender:answer() | timeout}
               | {down, pid()} | {port, closed | open} | {message, erx_ether_message:decoded()}
               | {received, [binary(), ...]} | {sent, reference(), pos_integer()}.
-type action() :: {offer, erx_ether_message:offer(), pos_integer()} | {pause, pos_integer()}
                | {abandon, erx_ether_lender:asked()} | {cancel, reference()}
                | {link, pid(), reference(), up | down} | {monitor, pid()}
                | {credit, pid(), reference(), pos_integer()} | {frames, pid(), reference(), [binary(), ...]}
                | {transmit, reference(), [binary(), ...]} | {forget, reference()}
                | {log, io:format(), [term()]} | {stop, {offer, badarg}}.

-doc "A lending not yet started: the pause's first wait and cap and the offer's deadline, in ms.".
-spec new(#{pace := {pos_integer(), pos_integer()}, offer_ms := pos_integer()}) -> lend().
new(#{pace := {First, Cap}, offer_ms := Ms}) ->
    #lend{offer_ms = Ms, pause = erx_ladder:pause(First, Cap)}.

-doc "The offer asked and not yet answered, if any.".
-spec asked(lend()) -> erx_ether_lender:asked() | none.
asked(#lend{stage = {asking, Asked, _Timer}}) -> Asked;
asked(#lend{}) -> none.

-doc "The reference of the link that lives, or `none`.".
-spec link_ref(lend()) -> reference() | none.
link_ref(#lend{stage = {lent, _Driver, Ref}}) -> Ref;
link_ref(#lend{}) -> none.

-doc "What the lending dropped, each reason with its count.".
-spec dropped(lend()) -> erx_wifi_counts:counts().
dropped(#lend{dropped = Dropped}) -> Dropped.

-doc "The actions Input asks for, in order, and the next state.".
-spec next(input(), lend()) -> {[action()], lend()}.
next({chip, Lladdr}, #lend{stage = idle, offer_ms = Ms} = L) ->
    Offer = #{lladdr => Lladdr, mtu => ?ERX_ETHER_MTU_MAX, credit => ?ERX_WIFI_ETHER_CREDIT},
    {[{offer, Offer, Ms}], L#lend{stage = offering, offer = Offer}};
next(no_facet, #lend{stage = offering} = L) ->
    wait(silent, L);
next(refused, #lend{stage = offering} = L) ->
    wait("its lane to the network domain refused the offer", L);
next({asked, Asked, Timer}, #lend{stage = offering} = L) ->
    {[], L#lend{stage = {asking, Asked, Timer}}};
next({paused, Timer}, #lend{stage = {pausing, none}} = L) ->
    {[], L#lend{stage = {pausing, Timer}}};
next({timeout, Timer}, #lend{stage = {pausing, Timer}, offer = Offer, offer_ms = Ms} = L) ->
    {[{offer, Offer, Ms}], L#lend{stage = offering}};
next({timeout, Timer}, #lend{stage = {asking, Asked, Timer}} = L) ->
    {[{abandon, Asked}], L};
next({answer, Answer}, #lend{stage = {asking, _Asked, Timer}} = L) ->
    {Actions, Next} = answered(Answer, L),
    {[{cancel, Timer} | Actions], Next};
next({down, Driver}, #lend{stage = {lent, Driver, Ref}} = L) ->
    {Actions, Waiting} = wait("its link ended", L),
    {[{forget, Ref} | Actions], Waiting};
next({port, Port}, #lend{stage = {lent, Driver, Ref}} = L) ->
    {[{link, Driver, Ref, link_state(Port)} | [{forget, Ref} || Port =:= closed]], L#lend{port = Port}};
next({port, Port}, L) ->
    {[], L#lend{port = Port}};
next({message, Message}, L) ->
    message(Message, L);
next({received, Frames}, L) ->
    received(Frames, L);
next({sent, Ref, N}, #lend{stage = {lent, Driver, Ref}, queued = Queued} = L) ->
    {[{credit, Driver, Ref, N}], L#lend{queued = Queued - N}};
next(_Passed, L) ->
    %% A timer or a driver's end of a stage that has passed.
    {[], L}.

answered({ok, #{driver := Driver, ref := Ref, credit := Credit}}, #lend{port = Port, pause = Pause} = L) ->
    {[{link, Driver, Ref, link_state(Port)}, {monitor, Driver}, {log, "wlan0 lent to the network domain", []}],
     L#lend{stage = {lent, Driver, Ref}, pause = erx_ladder:reset_pause(Pause), logged = false,
            granted = Credit, toward = Credit, queued = 0}};
answered({error, badarg}, L) ->
    {[{log, "the network domain refused wlan0's offer as badarg", []}, {stop, {offer, badarg}}], L};
answered({error, malformed}, L) ->
    wait("the network domain answered its offer in no known shape", count(offer_malformed, 1, L));
answered({error, Absent}, L) ->
    wait(io_lib:format("the network domain answered ~s", [Absent]), L);
answered(timeout, #lend{offer_ms = Ms} = L) ->
    wait(io_lib:format("the network domain did not answer its offer in ~b ms", [Ms]), L).

%% The next offer after erx_ladder's pause, the first of a run of waits logged with Why.
%% A facet not yet installed is waited for silently, as the attach waits for its own.
wait(silent, #lend{pause = Pause} = L) ->
    {Ms, Next} = erx_ladder:take_pause(Pause),
    {[{pause, Ms}], L#lend{stage = {pausing, none}, pause = Next}};
wait(Why, #lend{logged = false} = L) ->
    {Actions, Waiting} = wait(silent, L),
    {[{log, "wlan0 not lent: ~s; offering again after a pause", [Why]} | Actions], Waiting#lend{logged = true}};
wait(_Why, L) ->
    wait(silent, L).

%% A message of the driver, out of its envelopes.
message({frames, Kept, Dropped},
        #lend{stage = {lent, Driver, Ref}, port = Port, granted = Granted, queued = Queued} = L) ->
    case length(Kept) + length(Dropped) of
        0 ->
            {[], L};
        Units when Units > Granted - Queued ->
            {[], count(ether_over_credit, Units, L)};
        Units ->
            Counted = lists:foldl(fun(Why, Acc) -> count(reason(Why), 1, Acc) end, L, Dropped),
            case Port of
                closed ->
                    {[{credit, Driver, Ref, Units}], count(ether_port_closed, length(Kept), Counted)};
                open ->
                    {Sent, Checked} = carried(Kept, Counted),
                    Returned = length(Kept) - length(Sent) + length(Dropped),
                    {[{transmit, Ref, Sent} || Sent =/= []]
                     ++ [{credit, Driver, Ref, Returned} || Returned > 0],
                     Checked#lend{queued = Queued + length(Sent)}}
            end
    end;
message({credit, N}, #lend{stage = {lent, _Driver, _Ref}, granted = Granted, toward = Toward} = L)
  when Toward + N =< Granted ->
    {[], L#lend{toward = Toward + N}};
message({credit, _N}, L) ->
    {[], count(ether_over_credit, 1, L)};
message({drop, Why}, L) ->
    {[], count(reason(Why), 1, L)};
message(_NoLinks, L) ->
    %% Frames with no link, or a `link` message, which the driver never sends.
    {[], count(ether_malformed, 1, L)}.

%% Frames from the chip: to the link's driver while the port is open, those `wlan0`
%% carries, as many as its credit has left and in one message, each other dropped and
%% counted, `port_closed` while the port is closed, by carried/2's reason, and
%% `ether_no_credit` while it is open and no link or credit takes it.
received(Frames, #lend{port = closed} = L) ->
    {[], count(port_closed, length(Frames), L)};
received(Frames, L) ->
    case carried(Frames, L) of
        {[], Checked} ->
            {[], Checked};
        {Carried, #lend{stage = {lent, Driver, Ref}, toward = Toward} = Checked} when Toward > 0 ->
            {Sent, Unsent} = lists:split(min(Toward, length(Carried)), Carried),
            {[{frames, Driver, Ref, Sent}],
             count(ether_no_credit, length(Unsent), Checked#lend{toward = Toward - length(Sent)})};
        {Carried, Checked} ->
            {[], count(ether_no_credit, length(Carried), Checked)}
    end.

%% The frames `wlan0` carries, in their order, and the lending with each other counted:
%% an allow-list of IPv4, ARP and IPv6 by the ethertype after the addresses, so a frame
%% of any other ethertype, EAPOL's and RSN pre-authentication's, one behind any tag
%% (802.1Q, 802.1ad, 0x9100) and a length-field frame, whatever its LLC/SNAP header
%% names, is `ether_type`, and one shorter than an Ethernet header `ether_short`.
carried(Frames, L) ->
    lists:foldr(fun(Frame, {Carried, Acc}) ->
                        case refused(Frame) of
                            none -> {[Frame | Carried], Acc};
                            Why -> {Carried, count(Why, 1, Acc)}
                        end
                end, {[], L}, Frames).

refused(<<_:12/binary, Type:16, _/binary>>)
  when Type =:= ?ERX_WIFI_ETHERTYPE_IPV4; Type =:= ?ERX_WIFI_ETHERTYPE_ARP; Type =:= ?ERX_WIFI_ETHERTYPE_IPV6 ->
    none;
refused(<<_:14/binary, _/binary>>) ->
    ether_type;
refused(_Short) ->
    ether_short.

%% What erx_ether_message drops by, as a count names it.
reason(too_long) -> ether_too_long;
reason(stale) -> ether_stale;
reason(malformed) -> ether_malformed.

count(Key, N, #lend{dropped = Dropped} = L) ->
    L#lend{dropped = erx_wifi_counts:add(Key, N, Dropped)}.

link_state(closed) -> down;
link_state(open) -> up.

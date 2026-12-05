%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% The lending of wlan0, erx_bwfm_lend, the chip process's pure core (docs/design-wifi.md,
%% "The `ether` interface and `wlan0`"): every answer of an offer, the timers by their
%% references, the driver's end and its messages, each a step of the core alone.
-module(erx_bwfm_lend_tests).

-include_lib("eunit/include/eunit.hrl").
-include("generated/erx_abi.hrl").

-define(MAC, <<2, 0, 0, 0, 0, 1>>).
-define(PACE, {100, 400}).
%% A broadcast IPv4 frame: its Ethernet header and one byte.
-define(FRAME, <<16#ff:48, 2, 0, 0, 0, 0, 1, 16#08, 0, 1>>).
-define(OFFER, #{lladdr := ?MAC, mtu := ?ERX_ETHER_MTU_MAX, credit := ?ERX_WIFI_ETHER_CREDIT}).

%% A lending asked its first offer: the actions of the description, and the core under the
%% offer's deadline, its timer Timer.
asking() ->
    {[{offer, ?OFFER, 5000}], Offering} = erx_bwfm_lend:next({chip, ?MAC}, erx_bwfm_lend:new(#{pace => ?PACE, offer_ms => 5000})),
    Timer = make_ref(),
    {[], Asking} = erx_bwfm_lend:next({asked, asked, Timer}, Offering),
    ?assertEqual(asked, erx_bwfm_lend:asked(Asking)),
    {Timer, Asking}.

%% A lending with a link of Driver under Ref.
lent(Driver, Ref) ->
    {Timer, Asking} = asking(),
    {[{cancel, Timer}, {link, Driver, Ref, down}, {monitor, Driver}, {log, _, _}], Lent} =
        erx_bwfm_lend:next({answer, {ok, #{driver => Driver, ref => Ref, credit => ?ERX_WIFI_ETHER_CREDIT}}}, Asking),
    ?assertEqual(Ref, erx_bwfm_lend:link_ref(Lent)),
    Lent.

%% The pause's wait an answer starts, and the core once the pause's timer is handed over.
paused(Actions, L) ->
    {pause, Ms} = lists:last(Actions),
    Timer = make_ref(),
    {[], Paused} = erx_bwfm_lend:next({paused, Timer}, L),
    {Ms, Timer, Paused}.

%% Every refusal but badarg, a facet that ended, an answer of no shape and no answer by the
%% deadline are an absent peer: the next offer follows the pause, made only by the pause's
%% own timer, and the first wait of a run is logged with its reason, the next silent.
an_absent_peer_is_offered_again_after_the_pause_test_() ->
    [{atom_to_list(Why), fun() -> absent(Answer) end}
     || {Why, Answer} <- [{busy, {error, busy}}, {failed, {error, failed}}, {gone, {error, gone}},
                          {malformed, {error, malformed}}, {unanswered, timeout}]].

absent(Answer) ->
    {Timer, Asking} = asking(),
    {[{cancel, Timer}, {log, _, _}, {pause, 100}] = Actions, Answered} = erx_bwfm_lend:next({answer, Answer}, Asking),
    {100, Pause, Paused} = paused(Actions, Answered),
    ?assertEqual(none, erx_bwfm_lend:asked(Paused)),
    ?assertEqual({[], Paused}, erx_bwfm_lend:next({timeout, Timer}, Paused)),
    ?assertEqual({[], Paused}, erx_bwfm_lend:next({timeout, make_ref()}, Paused)),
    {[{offer, ?OFFER, 5000}], Offering} = erx_bwfm_lend:next({timeout, Pause}, Paused),
    {[], Again} = erx_bwfm_lend:next({asked, asked, make_ref()}, Offering),
    {[{cancel, _}, {pause, 200}], _Silent} = erx_bwfm_lend:next({answer, Answer}, Again).

%% A facet not installed is an absent peer too.
no_facet_is_an_absent_peer_test() ->
    {[{offer, _, _}], Offering} = erx_bwfm_lend:next({chip, ?MAC}, erx_bwfm_lend:new(#{pace => ?PACE, offer_ms => 5000})),
    ?assertMatch({[{pause, 100}], _}, erx_bwfm_lend:next(no_facet, Offering)).

%% An offer its lane refused, nothing sent, is an absent peer, logged once.
a_refused_offer_is_an_absent_peer_test() ->
    {[{offer, _, _}], Offering} = erx_bwfm_lend:next({chip, ?MAC}, erx_bwfm_lend:new(#{pace => ?PACE, offer_ms => 5000})),
    ?assertMatch({[{log, _, _}, {pause, 100}], _}, erx_bwfm_lend:next(refused, Offering)).

%% An answer of no shape is counted; a refusal is not.
a_malformed_answer_is_counted_test() ->
    {_Timer, Asking} = asking(),
    {_, Answered} = erx_bwfm_lend:next({answer, {error, malformed}}, Asking),
    ?assertEqual([{offer_malformed, 1}], erx_wifi_counts:to_list(erx_bwfm_lend:dropped(Answered))),
    {_, Busy} = erx_bwfm_lend:next({answer, {error, busy}}, Asking),
    ?assertEqual([], erx_wifi_counts:to_list(erx_bwfm_lend:dropped(Busy))).

%% An offer refused badarg is the chip process's own fault and ends it.
badarg_ends_the_chip_process_test() ->
    {Timer, Asking} = asking(),
    ?assertMatch({[{cancel, Timer}, {log, _, _}, {stop, {offer, badarg}}], _},
                 erx_bwfm_lend:next({answer, {error, badarg}}, Asking)).

%% The deadline gives the offer up; the answer the chip process takes as it does, a late
%% one included, is the core's next input, and the deadline's timer is matched by its own
%% reference only.
the_deadline_gives_the_offer_up_test() ->
    {Timer, Asking} = asking(),
    ?assertEqual({[], Asking}, erx_bwfm_lend:next({timeout, make_ref()}, Asking)),
    ?assertEqual({[{abandon, asked}], Asking}, erx_bwfm_lend:next({timeout, Timer}, Asking)),
    Driver = self(),
    ?assertMatch({[{cancel, Timer}, {link, Driver, _, down} | _], _},
                 erx_bwfm_lend:next({answer, {ok, #{driver => Driver, ref => make_ref(), credit => 64}}}, Asking)).

%% A link answered resets the pause and the log: the driver's end waits the first pause again
%% and logs it; another process's end does nothing.
the_drivers_end_is_an_absent_peer_test() ->
    {Timer, Asking} = asking(),
    {Actions, Answered} = erx_bwfm_lend:next({answer, {error, busy}}, Asking),
    {100, Pause, Paused} = paused(Actions, Answered),
    {[{offer, _, _}], Offering} = erx_bwfm_lend:next({timeout, Pause}, Paused),
    {[], Again} = erx_bwfm_lend:next({asked, asked, Timer}, Offering),
    Driver = spawn(fun() -> ok end),
    {_, Lent} = erx_bwfm_lend:next({answer, {ok, #{driver => Driver, ref => make_ref(), credit => 64}}}, Again),
    ?assertEqual({[], Lent}, erx_bwfm_lend:next({down, self()}, Lent)),
    ?assertMatch({[{forget, _}, {log, _, _}, {pause, 100}], _}, erx_bwfm_lend:next({down, Driver}, Lent)).

%% A link learns the port's state first, whatever it is, and each change after.
a_link_learns_the_ports_state_first_test() ->
    {_Timer, Asking} = asking(),
    {[], Open} = erx_bwfm_lend:next({port, open}, Asking),
    Driver = self(),
    Ref = make_ref(),
    {[_Cancel, {link, Driver, Ref, up} | _], Lent} =
        erx_bwfm_lend:next({answer, {ok, #{driver => Driver, ref => Ref, credit => 64}}}, Open),
    ?assertMatch({[{link, Driver, Ref, down}, {forget, Ref}], _}, erx_bwfm_lend:next({port, closed}, Lent)).

%% The driver's frames are dropped and their credit returned at once, each counted by the
%% port's state or the decoder's reason; frames past the credit return nothing and count
%% each entry; a credit return is over the credit; a stale or malformed message counts one.
the_drivers_messages_are_counted_test() ->
    Driver = self(),
    Ref = make_ref(),
    Lent = lent(Driver, Ref),
    {[{credit, Driver, Ref, 3}], Closed} = erx_bwfm_lend:next({message, {frames, [<<1>>, <<2>>], [too_long]}}, Lent),
    ?assertEqual([{ether_port_closed, 2}, {ether_too_long, 1}], erx_wifi_counts:to_list(erx_bwfm_lend:dropped(Closed))),
    {[], Empty} = erx_bwfm_lend:next({message, {frames, [], []}}, Closed),
    ?assertEqual(erx_bwfm_lend:dropped(Closed), erx_bwfm_lend:dropped(Empty)),
    Past = lists:duplicate(?ERX_WIFI_ETHER_CREDIT + 1, <<1>>),
    {[], Over} = erx_bwfm_lend:next({message, {frames, Past, []}}, Lent),
    ?assertEqual([{ether_over_credit, ?ERX_WIFI_ETHER_CREDIT + 1}], erx_wifi_counts:to_list(erx_bwfm_lend:dropped(Over))),
    {[{credit, Driver, Ref, ?ERX_WIFI_ETHER_CREDIT}], _} =
        erx_bwfm_lend:next({message, {frames, lists:duplicate(?ERX_WIFI_ETHER_CREDIT, <<1>>), []}}, Lent),
    {[], Returned} = erx_bwfm_lend:next({message, {credit, 1}}, Lent),
    ?assertEqual([{ether_over_credit, 1}], erx_wifi_counts:to_list(erx_bwfm_lend:dropped(Returned))),
    {[], Stale} = erx_bwfm_lend:next({message, {drop, stale}}, Lent),
    {[], Malformed} = erx_bwfm_lend:next({message, {drop, malformed}}, Stale),
    ?assertEqual([{ether_malformed, 1}, {ether_stale, 1}], erx_wifi_counts:to_list(erx_bwfm_lend:dropped(Malformed))),
    {[{link, Driver, Ref, up}], Open} = erx_bwfm_lend:next({port, open}, Lent),
    ?assertMatch({[{transmit, Ref, [?FRAME]}, {credit, Driver, Ref, 1}], _},
                 erx_bwfm_lend:next({message, {frames, [?FRAME], [malformed]}}, Open)).

%% With the port open the driver's frames go to the bus, and their credit returns as the
%% bus reports them gone, for the link that sent them only.
the_drivers_frames_go_to_the_chip_while_the_port_is_open_test() ->
    Driver = self(),
    Ref = make_ref(),
    {[{link, Driver, Ref, up}], Open} = erx_bwfm_lend:next({port, open}, lent(Driver, Ref)),
    {[{transmit, Ref, [?FRAME, ?FRAME]}], Queued} = erx_bwfm_lend:next({message, {frames, [?FRAME, ?FRAME], []}}, Open),
    ?assertEqual({[{credit, Driver, Ref, 2}], Open}, erx_bwfm_lend:next({sent, Ref, 2}, Queued)),
    ?assertMatch({[], _}, erx_bwfm_lend:next({message, {frames, lists:duplicate(?ERX_WIFI_ETHER_CREDIT - 1, <<1>>), []}}, Queued)),
    ?assertEqual({[], Open}, erx_bwfm_lend:next({sent, make_ref(), 2}, Open)).

%% The chip's frames reach the driver only while the port is open, in one message, within
%% the credit the driver granted; the rest are counted, and the driver's returns restore
%% the credit up to its grant, one past it counted.
the_chips_frames_reach_the_driver_within_its_credit_test() ->
    Driver = self(),
    Ref = make_ref(),
    Lent = lent(Driver, Ref),
    Frames = lists:duplicate(?ERX_WIFI_ETHER_CREDIT + 2, ?FRAME),
    {[], Closed} = erx_bwfm_lend:next({received, Frames}, Lent),
    ?assertEqual([{port_closed, ?ERX_WIFI_ETHER_CREDIT + 2}], erx_wifi_counts:to_list(erx_bwfm_lend:dropped(Closed))),
    {_, Open} = erx_bwfm_lend:next({port, open}, Lent),
    {[{frames, Driver, Ref, Sent}], Spent} = erx_bwfm_lend:next({received, Frames}, Open),
    ?assertEqual(?ERX_WIFI_ETHER_CREDIT, length(Sent)),
    ?assertEqual([{ether_no_credit, 2}], erx_wifi_counts:to_list(erx_bwfm_lend:dropped(Spent))),
    {[], Returned} = erx_bwfm_lend:next({message, {credit, 1}}, Spent),
    ?assertMatch({[{frames, Driver, Ref, [?FRAME]}], _}, erx_bwfm_lend:next({received, [?FRAME, ?FRAME]}, Returned)),
    {[], Over} = erx_bwfm_lend:next({message, {credit, 1}}, Open),
    ?assertEqual([{ether_over_credit, 1}], erx_wifi_counts:to_list(erx_bwfm_lend:dropped(Over))),
    {[], Unlent} = erx_bwfm_lend:next({received, [?FRAME]}, element(2, erx_bwfm_lend:next({port, open}, element(2, asking())))),
    ?assertEqual([{ether_no_credit, 1}], erx_wifi_counts:to_list(erx_bwfm_lend:dropped(Unlent))).

%% Closing the port, or the link's end, has the bus forget the link's frames still waiting
%% for the chip, whose credit then returns, so none reaches the chip with the port closed
%% and the driver may send its whole grant again once the port reopens.
closing_the_port_forgets_the_links_frames_at_the_bus_test() ->
    Driver = self(),
    Ref = make_ref(),
    {_, Open} = erx_bwfm_lend:next({port, open}, lent(Driver, Ref)),
    Grant = lists:duplicate(?ERX_WIFI_ETHER_CREDIT, ?FRAME),
    {[{transmit, Ref, Grant}], Queued} = erx_bwfm_lend:next({message, {frames, Grant, []}}, Open),
    {[{link, Driver, Ref, down}, {forget, Ref}], Closed} = erx_bwfm_lend:next({port, closed}, Queued),
    {[{credit, Driver, Ref, ?ERX_WIFI_ETHER_CREDIT}], Forgotten} =
        erx_bwfm_lend:next({sent, Ref, ?ERX_WIFI_ETHER_CREDIT}, Closed),
    {_, Reopened} = erx_bwfm_lend:next({port, open}, Forgotten),
    ?assertMatch({[{transmit, Ref, Grant}], _}, erx_bwfm_lend:next({message, {frames, Grant, []}}, Reopened)),
    ?assertMatch({[{forget, Ref}, {log, _, _}, {pause, _}], _}, erx_bwfm_lend:next({down, Driver}, Queued)).

%% wlan0 carries IPv4, ARP and IPv6 alone, both ways: a frame of any other ethertype,
%% EAPOL's and RSN pre-authentication's among them, one behind an 802.1Q, 802.1ad or
%% 0x9100 tag, whatever it tags, and a length-field frame, whatever its LLC/SNAP header
%% names, is refused and counted `ether_type`, the driver's with its credit returned at
%% once and the chip's without spending the driver's credit; one shorter than an
%% Ethernet header is `ether_short`. EAPOL travels only on the station's own path.
wlan0_carries_only_ipv4_arp_and_ipv6_test() ->
    Driver = self(),
    Ref = make_ref(),
    {_, Open} = erx_bwfm_lend:next({port, open}, lent(Driver, Ref)),
    Carried = [frame(16#0800), frame(16#0806), frame(16#86dd)],
    Refused = [frame(16#888e), frame(16#88c7), frame(16#88a8), frame(16#9100),
               <<0:96, 16#8100:16, 5:16, 16#0800:16, 1>>, <<0:96, 16#88a8:16, 5:16, 16#0800:16, 1>>,
               <<0:96, 16#9100:16, 5:16, 16#86dd:16, 1>>, <<0:96, 16#8100:16, 5:16, 16#888e:16, 1>>,
               <<0:96, 9:16, 16#aa, 16#aa, 3, 0:24, 16#888e:16, 1>>, <<0:96, 16#05dc:16, 1>>],
    {Actions, Sent} = erx_bwfm_lend:next({message, {frames, Refused ++ [<<0:104>> | Carried], [too_long]}}, Open),
    ?assertEqual([{transmit, Ref, Carried}, {credit, Driver, Ref, length(Refused) + 2}], Actions),
    ?assertEqual([{ether_short, 1}, {ether_too_long, 1}, {ether_type, length(Refused)}],
                 erx_wifi_counts:to_list(erx_bwfm_lend:dropped(Sent))),
    {[{frames, Driver, Ref, Carried}], Received} = erx_bwfm_lend:next({received, Refused ++ Carried}, Open),
    ?assertEqual([{ether_type, length(Refused)}], erx_wifi_counts:to_list(erx_bwfm_lend:dropped(Received))),
    Credit = lists:duplicate(?ERX_WIFI_ETHER_CREDIT - length(Carried), ?FRAME),
    ?assertMatch({[{frames, Driver, Ref, Credit}], _}, erx_bwfm_lend:next({received, Credit}, Received)).

%% An Ethernet frame of ethertype Type, broadcast, with one byte of payload.
frame(Type) ->
    <<16#ff:48, 2, 0, 0, 0, 0, 1, Type:16, 1>>.


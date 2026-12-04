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
    ?assertMatch({[{log, _, _}, {pause, 100}], _}, erx_bwfm_lend:next({down, Driver}, Lent)).

%% A link learns the port's state first, whatever it is, and each change after.
a_link_learns_the_ports_state_first_test() ->
    {_Timer, Asking} = asking(),
    {[], Open} = erx_bwfm_lend:next({port, open}, Asking),
    Driver = self(),
    Ref = make_ref(),
    {[_Cancel, {link, Driver, Ref, up} | _], Lent} =
        erx_bwfm_lend:next({answer, {ok, #{driver => Driver, ref => Ref, credit => 64}}}, Open),
    ?assertMatch({[{link, Driver, Ref, down}], _}, erx_bwfm_lend:next({port, closed}, Lent)).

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
    {[{credit, Driver, Ref, 1}], Unrouted} = erx_bwfm_lend:next({message, {frames, [<<1>>], []}}, Open),
    ?assertEqual([{ether_unrouted, 1}], erx_wifi_counts:to_list(erx_bwfm_lend:dropped(Unrouted))).

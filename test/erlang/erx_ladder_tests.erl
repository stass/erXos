%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% The cases of erx_ladder (docs/design-recovery.md, "One implementation of
%% climbing" and "Layer 1 properties"): climbing, the window rule and the pause.
-module(erx_ladder_tests).

-include_lib("eunit/include/eunit.hrl").

%% The SD card's ladder of the design: failure 1 cancels, failures 2 and 3 reset the
%% card, failure 4 resets the controller, failure 5 and on end the process.
-define(SD, [{cancel, 1}, {device_reset, 2}, {controller_reset, 1}]).
-define(SD_RUNGS, [cancel, device_reset, device_reset, controller_reset, driver_restart]).

%% --- Climbing ----------------------------------------------------------------------

four_failures_reach_the_fourth_rung_and_a_success_clears_it_test() ->
    Ladder = erx_ladder:new([{cancel, 1}, {protocol_reset, 1}, {device_reset, 1}, {controller_reset, 1}]),
    ?assertEqual(none, erx_ladder:rung(Ladder)),
    {Rungs, Climbed} = climb(5, Ladder),
    ?assertEqual([cancel, protocol_reset, device_reset, controller_reset, driver_restart], Rungs),
    ?assertEqual(driver_restart, erx_ladder:rung(Climbed)),
    Cleared = erx_ladder:succeeded(Climbed),
    ?assertEqual(none, erx_ladder:rung(Cleared)),
    ?assertMatch({cancel, _}, erx_ladder:failed(Cleared)).

sd_ladder_takes_each_rung_for_its_count_test() ->
    {Rungs, _} = climb(7, erx_ladder:new(?SD)),
    ?assertEqual(?SD_RUNGS ++ [driver_restart, driver_restart], Rungs).

an_empty_ladder_restarts_the_driver_at_the_first_failure_test() ->
    ?assertMatch({driver_restart, _}, erx_ladder:failed(erx_ladder:new([]))).

%% Every sequence of failures and successes up to depth 8: after each step the rung is
%% the one the failures since the last success select, so rungs are taken in ladder
%% order and only a success returns the count to zero.
every_sequence_of_eight_climbs_by_the_failures_since_the_last_success_test() ->
    Sequences = lists:foldl(fun(_, Acc) -> [[E | S] || S <- Acc, E <- [failed, succeeded]] end, [[]], lists:seq(1, 8)),
    lists:foreach(fun(Sequence) -> walk(Sequence, erx_ladder:new(?SD), 0) end, Sequences).

walk([], _Ladder, _Failures) ->
    ok;
walk([succeeded | Rest], Ladder, _Failures) ->
    Cleared = erx_ladder:succeeded(Ladder),
    ?assertEqual(none, erx_ladder:rung(Cleared)),
    walk(Rest, Cleared, 0);
walk([failed | Rest], Ladder, Failures) ->
    {Rung, Climbed} = erx_ladder:failed(Ladder),
    Expected = lists:nth(min(Failures + 1, length(?SD_RUNGS)), ?SD_RUNGS),
    ?assertEqual(Expected, Rung),
    ?assertEqual(Expected, erx_ladder:rung(Climbed)),
    walk(Rest, Climbed, Failures + 1).

new_refuses_a_ladder_out_of_order_test() ->
    [?assertError({badarg, Rungs}, erx_ladder:new(Rungs))
     || Rungs <- [[{device_reset, 1}, {cancel, 1}],
                  [{cancel, 1}, {cancel, 1}],
                  [{cancel, 0}],
                  [{cancel, 1}, {driver_restart, 1}],
                  [{reboot, 1}],
                  [cancel],
                  [{cancel, 1}, {device_reset}],
                  [{cancel, 1}, {reboot, 0}],
                  cancel]].

climb(N, Ladder) ->
    lists:mapfoldl(fun(_, L) -> erx_ladder:failed(L) end, Ladder, lists:seq(1, N)).

%% --- The window rule ---------------------------------------------------------------

%% Three starts in 60 s: the fourth is held until the first leaves the window.
the_window_holds_the_fourth_start_until_the_first_leaves_it_test() ->
    {admitted, One} = erx_ladder:admit([], 0, 3, 60000),
    {admitted, Two} = erx_ladder:admit(One, 10000, 3, 60000),
    {admitted, Three} = erx_ladder:admit(Two, 20000, 3, 60000),
    ?assertEqual([0, 10000, 20000], Three),
    ?assertEqual({refused, 60000}, erx_ladder:admit(Three, 30000, 3, 60000)),
    ?assertEqual({refused, 60000}, erx_ladder:admit(Three, 59999, 3, 60000)),
    ?assertEqual({admitted, [10000, 20000, 60000]}, erx_ladder:admit(Three, 60000, 3, 60000)).

the_window_keeps_at_most_max_times_test() ->
    Kept = lists:foldl(fun(Now, Times) ->
                               {admitted, Next} = erx_ladder:admit(Times, Now, 2, 150),
                               ?assert(length(Next) =< 2),
                               Next
                       end, [], lists:seq(0, 2000, 100)),
    ?assertEqual([1900, 2000], Kept).

%% --- The pause ---------------------------------------------------------------------

the_pause_doubles_from_its_first_wait_to_its_cap_and_stays_test() ->
    ?assertEqual([1000, 2000, 4000, 8000, 16000, 30000, 30000, 30000], waits(8, erx_ladder:pause(1000, 30000))),
    ?assertEqual([100, 200, 400, 400], waits(4, erx_ladder:pause(100, 400))),
    ?assertEqual([50, 50, 50], waits(3, erx_ladder:pause(50, 50))).

a_reset_starts_the_pause_again_from_its_first_wait_test() ->
    {_, Paused} = lists:mapfoldl(fun(_, P) -> erx_ladder:take_pause(P) end, erx_ladder:pause(1000, 30000),
                                 lists:seq(1, 3)),
    ?assertMatch({8000, _}, erx_ladder:take_pause(Paused)),
    ?assertEqual([1000, 2000], waits(2, erx_ladder:reset_pause(Paused))).

a_pause_whose_first_wait_passes_its_cap_is_refused_test() ->
    ?assertError({badarg, {2000, 1000}}, erx_ladder:pause(2000, 1000)).

waits(N, Pause) ->
    {Waits, _} = lists:mapfoldl(fun(_, P) -> erx_ladder:take_pause(P) end, Pause, lists:seq(1, N)),
    Waits.

%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_net_clock_tests).
-moduledoc """
The monotonic clock's one timer per caller (src/erx_net_clock.erl, `arm_by/2`): the timer
is never later than the deadline armed last, and moves only when a deadline comes earlier.
A deadline that moves later or is cleared keeps the pending timer, whose one early hint
`hinted/1` drops, after which the next `arm_by/2` starts the timer at the real deadline
(docs/design-network-stack.md, "Deadlines, not timers").
""".

-include_lib("eunit/include/eunit.hrl").

%% `?SOON` leaves a loaded host's scheduler room between two arm_by/2 calls; `?WAIT_MS` is
%% long enough for a timer armed `?SOON` ahead to have fired.
-define(SOON, 200_000).
-define(WAIT_MS, 400).
-define(LATER, 60_000_000).

%% Each case runs in a process of its own, so a timer one leaves behind reaches no other.
clock_test_() ->
    {setup, fun() -> ok = erx_net_clock:select(monotonic) end,
     [{spawn, {"a deadline moved later keeps the earlier timer, which hints once",
               fun later_deadline_keeps_the_earlier_timer/0}},
      {spawn, {"a cleared deadline keeps its timer, which hints once",
               fun cleared_deadline_keeps_its_timer/0}},
      {spawn, {"an earlier deadline sends its hint", fun earlier_deadline_hints/0}},
      {spawn, {"the same deadline keeps its timer", fun same_deadline_keeps_timer/0}}]}.

%% The later deadline keeps the timer at the earlier one, whose hint comes early, finds
%% the timer fired, and lets the next arm_by/2 start the one timer at the real deadline,
%% which does not hint within the wait. The process's exit cancels it.
later_deadline_keeps_the_earlier_timer() ->
    Now = erx_net_clock:now(),
    Armed = erx_net_clock:arm_by(Now + ?SOON, infinity),
    ?assertEqual(Armed, erx_net_clock:arm_by(Now + ?LATER, Armed)),
    ?assertEqual(hint, hint_within(?WAIT_MS)),
    ?assertEqual(infinity, erx_net_clock:hinted(Armed)),
    Rearmed = erx_net_clock:arm_by(Now + ?LATER, infinity),
    ?assertEqual(Now + ?LATER, element(1, Rearmed)),
    ?assertEqual(none, hint_within(?WAIT_MS)).

%% A cleared deadline keeps the timer too: its one hint finds nothing armed, and nothing
%% is started again.
cleared_deadline_keeps_its_timer() ->
    Armed = erx_net_clock:arm_by(erx_net_clock:now() + ?SOON, infinity),
    ?assertEqual(Armed, erx_net_clock:arm_by(infinity, Armed)),
    ?assertEqual(hint, hint_within(?WAIT_MS)),
    ?assertEqual(infinity, erx_net_clock:arm_by(infinity, erx_net_clock:hinted(Armed))),
    ?assertEqual(none, hint_within(?WAIT_MS)).

earlier_deadline_hints() ->
    Now = erx_net_clock:now(),
    Armed = erx_net_clock:arm_by(Now + ?LATER, infinity),
    Earlier = erx_net_clock:arm_by(Now + ?SOON, Armed),
    ?assertEqual(Now + ?SOON, element(1, Earlier)),
    ?assertEqual(hint, hint_within(?WAIT_MS)),
    ?assert(erx_net_clock:now() >= Now + ?SOON),
    ?assertEqual(infinity, erx_net_clock:hinted(Earlier)).

same_deadline_keeps_timer() ->
    Deadline = erx_net_clock:now() + ?LATER,
    Armed = erx_net_clock:arm_by(Deadline, infinity),
    ?assertEqual(Armed, erx_net_clock:arm_by(Deadline, Armed)).

hint_within(Ms) ->
    receive {erx_net_clock, hint} -> hint after Ms -> none end.

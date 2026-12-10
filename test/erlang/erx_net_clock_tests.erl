%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_net_clock_tests).
-moduledoc """
The monotonic clock's one timer per caller (src/erx_net_clock.erl, `arm_by/2`): a hint
reaches the caller only at the deadline armed last, so a deadline that moves later or is
cleared sends none at the old one (docs/design-network-stack.md, "Deadlines, not
timers").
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
     [{spawn, {"a deadline moved later sends no hint at the old one", fun later_deadline_no_hint/0}},
      {spawn, {"a cleared deadline sends no hint", fun cleared_deadline_no_hint/0}},
      {spawn, {"an earlier deadline sends its hint", fun earlier_deadline_hints/0}},
      {spawn, {"the same deadline keeps its timer", fun same_deadline_keeps_timer/0}}]}.

later_deadline_no_hint() ->
    Now = erx_net_clock:now(),
    Armed = erx_net_clock:arm_by(Now + ?SOON, infinity),
    Later = erx_net_clock:arm_by(Now + ?LATER, Armed),
    ?assertMatch({_, _}, Later),
    ?assertEqual(Now + ?LATER, element(1, Later)),
    ?assertEqual(none, hint_within(?WAIT_MS)),
    _ = erx_net_clock:arm_by(infinity, Later),
    flush().

cleared_deadline_no_hint() ->
    Armed = erx_net_clock:arm_by(erx_net_clock:now() + ?SOON, infinity),
    ?assertEqual(infinity, erx_net_clock:arm_by(infinity, Armed)),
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
    ?assertEqual(Armed, erx_net_clock:arm_by(Deadline, Armed)),
    ?assertEqual(infinity, erx_net_clock:arm_by(infinity, Armed)),
    flush().

hint_within(Ms) ->
    receive {erx_net_clock, hint} -> hint after Ms -> none end.

flush() ->
    receive {erx_net_clock, hint} -> flush() after 0 -> ok end.

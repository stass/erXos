%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_cpufreq_tests).
-moduledoc """
The hosted service's rows of docs/design-frequency.md's "Verification" and
"Costs" that need no reading of a sensor: the service and its keeper, as
erx_cpufreq:child_specs/1 gives them, run under a supervisor of this module
on a model driver and a model clock, this module too.

The driver records every call and answers each set as the case scripts it:
at once or after a delay, with or without an applied level, a failure,
`unsupported`, or never. The clock stands still until a case moves it on
with advance/1, which delivers every description, answer and tick that falls
due by then, in time order, each once the service has handled the one
before. So every time a case asserts is exact, and a loaded host changes
nothing a case sees. The one real wait is for the supervisor's restart of a
killed service, polled for with no deadline but eunit's.
""".
-behaviour(erx_cpufreq).
-behaviour(supervisor).

-include_lib("eunit/include/eunit.hrl").

-export([describe/1, set/3, read/1, init/1, now_ms/0, tick_at/1]).

-define(MODEL, erx_cpufreq_model).
-define(ARM, #{name => <<"arm">>, cpus => 16#f, control => 3, levels => [600, 1500], sustained => 1500}).
-define(ARM2, #{name => <<"arm2">>, cpus => 16#f0, control => 4, levels => [600, 1500], sustained => 1500}).
-define(NAME, <<"arm">>).
-define(RETRY_MS, 5000).

%%% The cases.

first_set_is_the_sustained_level_test() ->
    with_service([{0, {ok, 1500}}], 5000, fun() ->
        ?assertEqual([{1500, 1500}], [{Low, High} || {set, _At, Low, High, _} <- calls()]),
        #{applied := Applied, floor := Floor, low := Low, sets := Sets} = record(),
        ?assertEqual({{1500, 1500}, 1500, 1500, 1}, {Applied, Floor, Low, Sets}),
        ?assertEqual(1, length([describe || {describe, _At} <- calls()]))
    end).

%% Costs, "a standing clock": no set, no timer, and nothing asked of the platform.
standing_clock_test() ->
    with_service([{0, {ok, 1500}}], 5000, fun() ->
        ?assertMatch(#{applied := {1500, 1500}}, record()),
        reading(#{applied => {1500, 1500}, delivered => 1500, limited => false}),
        [erx_cpufreq ! {cpufreq_reading, ?NAME} || _ <- lists:seq(1, 1000)],
        #{sets := Sets} = record(),
        ?assertEqual(1, Sets),
        ?assertEqual(1, length([set || {set, _, _, _, _} <- calls()])),
        ?assertMatch(#{timer := none}, sys:get_state(erx_cpufreq))
    end).

%% The platform clamps in its acknowledgement: that is the settled controls, and the
%% readings that agree with it cause nothing.
clamp_is_settled_test() ->
    with_service([{0, {ok, 1200}}], 5000, fun() ->
        ?assertMatch(#{applied := {1200, 1200}}, record()),
        %% Past the wait after the set, so a reading that disagreed with the settled
        %% controls would send a set at once.
        advance(1000),
        reading(#{applied => {1200, 1200}, delivered => 1200, limited => false}),
        [erx_cpufreq ! {cpufreq_reading, ?NAME} || _ <- lists:seq(1, 1000)],
        #{applied := Applied, sets := Sets} = record(),
        ?assertEqual({{1200, 1200}, 1}, {Applied, Sets})
    end).

%% A set its deadline ended waits the retry period, then is sent again.
never_answers_test() ->
    with_service([{0, never}], 50, fun() ->
        advance(50),
        ?assertMatch(#{applied := {timeout, 50}, sets := 1}, record()),
        advance(?RETRY_MS),
        ?assertEqual([0, 50 + ?RETRY_MS], set_times())
    end).

failures_are_retried_a_period_apart_test() ->
    with_service([{0, {error, busy}}, {0, {error, busy}}, {0, {ok, 1500}}], 5000, fun() ->
        advance(2 * ?RETRY_MS),
        ?assertEqual([0, ?RETRY_MS, 2 * ?RETRY_MS], set_times()),
        ?assertMatch(#{applied := {1500, 1500}}, record())
    end).

unsupported_is_final_test() ->
    with_service([{0, unsupported}], 5000, fun() ->
        ?assertMatch(#{applied := unsupported}, record()),
        reading(#{applied => unsupported, delivered => 600, limited => false}),
        [erx_cpufreq ! {cpufreq_reading, ?NAME} || _ <- lists:seq(1, 100)],
        ?assertMatch(#{sets := 1, timer := none}, maps:merge(record(), timer_of()))
    end).

%% The service killed after a set of 100 ms: the restarted one waits nine times that
%% after it ended before it sets the clock again.
restart_owes_the_wait_test() ->
    with_service([{100, {ok, 1500}}], 5000, fun() ->
        advance(100),
        ?assertMatch(#{applied := {1500, 1500}}, record()),
        killed(),
        advance(2000),
        ?assertEqual([0, 100 + 9 * 100], set_times())
    end).

%% Before every clock is described, the record shows each clock unknown and a reading
%% is dropped; the service starts its sets once the description comes.
before_the_description_test() ->
    with_service([{0, {ok, 1500}}], 5000, #{describe_delay => 300}, fun() ->
        Service = whereis(erx_cpufreq),
        ?assertMatch(#{name := ?NAME, cpus := 16#f, applied := unknown, floor := unknown, sets := 0},
                     record()),
        erx_cpufreq ! {cpufreq_reading, ?NAME},
        ?assertMatch(#{applied := unknown}, record()),
        advance(300),
        ?assertMatch(#{applied := {1500, 1500}}, record()),
        ?assertEqual(Service, whereis(erx_cpufreq))
    end).

%% The service's answer is what its collector, erx_cpufreq_records, shows: before the
%% description every attribute but the CPUs and the count of sets is unknown, and once
%% a set is acknowledged every attribute passes the schema and set_duration is the
%% set's time in nanoseconds.
the_answer_is_the_records_test() ->
    with_service([{0, {ok, 1500}}], 5000, #{describe_delay => 300}, fun() ->
        Before = attrs(),
        ?assertEqual([{service, unknown}], lists:usort([V || K := V <- Before, K =/= cpus, K =/= sets])),
        advance(300),
        After = attrs(),
        ?assertEqual([], [K || K := {service, {error, invalid}} <- After]),
        ?assertMatch({service, {ok, Ns}} when is_integer(Ns), maps:get(set_duration, After)),
        ?assertEqual({service, {ok, {1500, 1500}}}, maps:get(applied, After))
    end).

attrs() ->
    {ok, [#{attrs := Attrs}]} = erx_cpufreq_records:records(erx_cpufreq:clocks(infinity)),
    Attrs.

%% A driver's answer the seam does not name is a failure the service survives.
malformed_answer_test() ->
    with_service([{0, {ok}}], 5000, fun() ->
        Service = whereis(erx_cpufreq),
        ?assertMatch(#{applied := {error, malformed}}, record()),
        ?assertEqual(Service, whereis(erx_cpufreq))
    end).

%% An acknowledgement after its set's deadline is dropped: the set stays timed out.
late_acknowledgement_test() ->
    with_service([{200, {ok, 600}}], 50, fun() ->
        advance(50),
        ?assertMatch(#{applied := {timeout, 50}}, record()),
        advance(400),
        ?assertMatch(#{applied := {timeout, 50}, sets := 1}, record())
    end).

%% A set failed, then the service was killed: the restarted one sets the clock no
%% sooner than the failed set's retry time.
restart_keeps_the_retry_time_test() ->
    with_service([{0, {error, busy}}, {0, {ok, 1500}}], 5000, fun() ->
        ?assertMatch(#{applied := {error, busy}}, record()),
        killed(),
        advance(?RETRY_MS),
        ?assertEqual([0, ?RETRY_MS], set_times())
    end).

%% The service killed while its set is unanswered: the restarted one waits out that
%% set's deadline and the retry period after it before it sets the clock again.
restart_with_a_set_in_flight_test() ->
    with_service([{0, never}], 500, fun() ->
        killed(),
        advance(500 + ?RETRY_MS),
        ?assertEqual([0, 500 + ?RETRY_MS], set_times())
    end).

%% Only the process registered as erx_cpufreq takes the keeper's table.
refused_take_test() ->
    with_service([{0, {ok, 1500}}], 5000, fun() ->
        %% The keeper answers in order: once it has answered sys:get_state/2, a refusal
        %% sent before it has arrived, and a take it holds has none.
        Take = gen_server:send_request(erx_cpufreq_keeper, take),
        _ = sys:get_state(erx_cpufreq_keeper, infinity),
        ?assertEqual({reply, {error, refused}}, gen_server:receive_response(Take, 0)),
        ?assertMatch(#{applied := {1500, 1500}}, record())
    end).

%% A call or cast the keeper or the service does not know is refused or dropped and
%% ends neither: the keeper's end ends the machine, and so do the service's crashes
%% past the domain supervisor's restart limit.
stray_request_test() ->
    with_service([{0, {ok, 1500}}], 5000, fun() ->
        Keeper = whereis(erx_cpufreq_keeper),
        gen_server:cast(Keeper, stray),
        ?assertEqual({error, refused},
                     try gen_server:call(Keeper, stray, infinity) catch exit:Why -> {exit, Why} end),
        ?assertEqual(Keeper, whereis(erx_cpufreq_keeper)),
        Service = whereis(erx_cpufreq),
        ?assertEqual({error, refused},
                     try gen_server:call(Service, stray, infinity) catch exit:Ended -> {exit, Ended} end),
        ?assertEqual(Service, whereis(erx_cpufreq)),
        ?assertMatch(#{applied := {1500, 1500}}, record())
    end).

%% Two clocks whose sets share one channel are set one at a time, the second nine times
%% the first set's 20 ms after it ended.
two_clocks_on_one_channel_test() ->
    with_service([{20, {ok, 1500}}], 5000, #{clocks => [?ARM, ?ARM2]}, fun() ->
        advance(1000),
        ?assertEqual([{0, ?NAME}, {20 + 9 * 20, <<"arm2">>}], [{At, Name} || {set, At, _, _, Name} <- calls()]),
        ?assertEqual([{1500, 1500}, {1500, 1500}], applied_of_each())
    end).

applied_of_each() ->
    {ok, Clocks} = erx_cpufreq:clocks(infinity),
    [Applied || #{applied := Applied} <- Clocks].

%% The service killed; returns once its supervisor has started the next one and that
%% one has taken what is due at the clock's time.
killed() ->
    Old = whereis(erx_cpufreq),
    exit(Old, kill),
    restarted(Old),
    advance(0).

%% The restart is the supervisor's, on no clock of the model's: polled for, with no
%% deadline but eunit's.
restarted(Old) ->
    case whereis(erx_cpufreq) of
        New when is_pid(New), New =/= Old -> ok;
        _ -> timer:sleep(1), restarted(Old)
    end.

%%% The model driver.

describe(_Clock) ->
    Ref = make_ref(),
    log({describe, now_ms()}),
    [{deadline, Deadline}] = ets:lookup(?MODEL, deadline),
    [{describe_delay, Delay}] = ets:lookup(?MODEL, describe_delay),
    due(now_ms() + Delay, {cpufreq_described, Ref, #{levels => {list, [600, 1500]}, sustained => 1500,
                                                     chooser => service, channel => model, gap_ms => 0,
                                                     transition_ms => 0, deadline_ms => Deadline}}),
    Ref.

set(#{name := Name}, Low, High) ->
    Ref = make_ref(),
    log({set, now_ms(), Low, High, Name}),
    case next_answer() of
        {_Delay, never} -> ok;
        {Delay, Result} -> due(now_ms() + Delay, {cpufreq_ack, Ref, Result})
    end,
    Ref.

read(_Clock) ->
    [{reading, Reading}] = ets:lookup(?MODEL, reading),
    maps:merge(#{taken => now_ms(), frequency => unsupported, available => unsupported}, Reading).

%%% The model clock.

%% The time the service and the model driver read: still until advance/1 moves it.
now_ms() ->
    [{now, Now}] = ets:lookup(?MODEL, now),
    Now.

%% The service's timer: its tick falls due at At on the model clock.
tick_at(At) ->
    Ref = make_ref(),
    due(At, {timeout, Ref, tick}),
    Ref.

%% Msg falls due to the calling process at At; equal times keep the order they fell due in.
due(At, Msg) ->
    Seq = ets:update_counter(?MODEL, seq, 1),
    true = ets:insert(?MODEL, {{pending, At, Seq}, self(), Msg}).

%% The clock moved Ms on: each message due by then reaches its process in time order,
%% the clock reading its time, once the service has handled everything before it.
advance(Ms) when Ms >= 0 ->
    To = now_ms() + Ms,
    delivered(To),
    true = ets:insert(?MODEL, {now, To}),
    ok.

delivered(To) ->
    _ = sys:get_state(erx_cpufreq, infinity),
    case lists:sort([{At, Seq, Pid, Msg} || {{pending, At, Seq}, Pid, Msg} <- ets:tab2list(?MODEL), At =< To]) of
        [] ->
            ok;
        [{At, Seq, Pid, Msg} | _] ->
            true = ets:delete(?MODEL, {pending, At, Seq}),
            true = ets:insert(?MODEL, {now, max(At, now_ms())}),
            Pid ! Msg,
            delivered(To)
    end.

%%% Helpers.

with_service(Answers, Deadline, Case) ->
    with_service(Answers, Deadline, #{}, Case).

%% Options: the clocks (?ARM alone by default) and how long each description takes.
%% The case starts with the clock at 0 and everything due then delivered.
with_service(Answers, Deadline, Options, Case) ->
    ?MODEL = ets:new(?MODEL, [named_table, public]),
    true = ets:insert(?MODEL, [{answers, Answers}, {deadline, Deadline}, {calls, []}, {now, 0}, {seq, 0},
                               {describe_delay, maps:get(describe_delay, Options, 0)},
                               {reading, #{applied => unknown, delivered => unknown, limited => unknown}}]),
    Args = #{driver => ?MODULE, clocks => maps:get(clocks, Options, [?ARM]),
             time => #{now => fun ?MODULE:now_ms/0, tick_at => fun ?MODULE:tick_at/1}},
    {ok, Sup} = supervisor:start_link(?MODULE, Args),
    unlink(Sup),
    try
        advance(0),
        Case()
    after
        Ref = monitor(process, Sup),
        exit(Sup, shutdown),
        receive {'DOWN', Ref, process, Sup, _} -> ok end,
        ets:delete(?MODEL)
    end.

%% The supervisor's callback: the children as erx_domain_sup has them. Its
%% restart limit is its own, 10 in 5 s where erx_domain_sup's 5 are shared,
%% enough for every case's kills.
init(Args) ->
    {ok, {#{strategy => one_for_one, auto_shutdown => any_significant, intensity => 10, period => 5},
          erx_cpufreq:child_specs(Args)}}.

log(Call) ->
    [{calls, Calls}] = ets:lookup(?MODEL, calls),
    true = ets:insert(?MODEL, {calls, Calls ++ [Call]}).

calls() ->
    [{calls, Calls}] = ets:lookup(?MODEL, calls),
    Calls.

set_times() ->
    [At || {set, At, _, _, _} <- calls()].

%% The scripted answers in order; the last one answers every later set.
next_answer() ->
    case ets:lookup(?MODEL, answers) of
        [{answers, [Last]}] -> Last;
        [{answers, [Next | Rest]}] -> true = ets:insert(?MODEL, {answers, Rest}), Next
    end.

reading(Values) ->
    true = ets:insert(?MODEL, {reading, Values}).

record() ->
    {ok, [Clock]} = erx_cpufreq:clocks(infinity),
    Clock.

timer_of() ->
    #{timer := Timer} = sys:get_state(erx_cpufreq),
    #{timer => Timer}.

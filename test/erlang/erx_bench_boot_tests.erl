%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% EUnit cases of the system set's starter (bench/erx_bench_boot.erl), compiled with TEST,
%% with a stand-in console, a stand-in erx_machine and a stand-in work, each a fun that
%% tells the case what it was given: a named boot writes its naming line, each answered
%% line followed by the naming line and the done form, each in one write that opens and
%% ends with a newline, and asks for a reset as root; a value that is no name writes the
%% refusal, starts no work and resets; a work that never answers meets the plan's
%% deadline; a work that crashes ends in the done form. The work itself waits for the
%% plan's application at its node and reads the kernel log only for a filter the plan
%% names. test/host/erx_bench_boot_test.rb runs them on stock's emulator, with its
%% seeded faults.

-module(erx_bench_boot_tests).
-include_lib("eunit/include/eunit.hrl").

-define(NAME, "0123456789abcdef0123456789abcdef").
-define(NAMING, <<"erx: bench: boot ", ?NAME>>).
-define(WAIT_MS, 5000).

boot(Argument, Work, DeadlineMs) ->
    Case = self(),
    erx_bench_boot:run(#{argument => Argument,
                         write => fun(Bytes) -> Case ! {write, iolist_to_binary(Bytes)}, ok end,
                         machine => fun(End, Principal) -> Case ! {machine, End, Principal}, ok end,
                         plan => fun() -> #{deadline_ms => DeadlineMs} end,
                         work => fun(Plan, Line) -> Case ! work_started, Work(Plan, Line) end}).

%% Every write and the machine's request, in order, until the request.
seen() ->
    receive
        {write, Bytes} -> [{write, Bytes} | seen()];
        work_started -> seen();
        {machine, End, Principal} -> [{machine, End, Principal}]
    after ?WAIT_MS -> [no_machine_request]
    end.

line(Text) -> {write, <<"\n", Text/binary, "\n">>}.

a_named_boot_writes_each_line_whole_and_resets_as_root_test() ->
    Work = fun(_Plan, Line) -> Line(<<"#1 1.000000 debug space 3: erx_blk: started">>), [<<"CLOCK a">>, <<"BENCH b">>] end,
    ok = boot({ok, [[?NAME]]}, Work, 60000),
    ?assertEqual([line(?NAMING), line(<<"#1 1.000000 debug space 3: erx_blk: started">>),
                  line(<<"CLOCK a">>), line(?NAMING), line(<<"BENCH b">>), line(?NAMING),
                  line(<<?NAMING/binary, " done">>), {machine, reset, <<"root">>}], seen()).

a_value_that_is_no_name_starts_no_work_and_resets_test_() ->
    [?_test(begin
                ok = boot(Argument, fun(_, _) -> [] end, 60000),
                ?assertEqual([line(<<"erx: bench: no boot name">>), {machine, reset, <<"root">>}], seen()),
                receive work_started -> ?assert(false) after 0 -> ok end
            end)
     || Argument <- [{ok, [[lists:sublist(?NAME, 31)]]}, {ok, [[string:uppercase(?NAME)]]},
                     {ok, [[?NAME], [?NAME]]}, {ok, [[?NAME, ?NAME]]}, error]].

%% A typed set's start writes the naming line, or the refusal, in one write and asks the
%% machine nothing: the walk ends the boot.
announce(Argument) ->
    Case = self(),
    erx_bench_boot:announce(#{argument => Argument,
                              write => fun(Bytes) -> Case ! {write, iolist_to_binary(Bytes)}, ok end,
                              machine => fun(End, Principal) -> Case ! {machine, End, Principal}, ok end,
                              plan => fun() -> #{deadline_ms => 60000} end,
                              work => fun(_, _) -> Case ! work_started, [] end}).

%% Every message the stand-ins sent within a short wait.
sent() ->
    receive Message -> [Message | sent()] after 200 -> [] end.

announce_writes_the_naming_line_once_and_asks_no_reset_test() ->
    ok = announce({ok, [[?NAME]]}),
    ?assertEqual([line(?NAMING)], sent()).

announce_of_no_name_writes_the_refusal_test() ->
    ok = announce({ok, [[lists:sublist(?NAME, 31)]]}),
    ?assertEqual([line(<<"erx: bench: no boot name">>)], sent()).

a_work_that_never_answers_meets_the_deadline_test() ->
    Work = fun(_, _) -> receive never -> [] end end,
    ok = boot({ok, [[?NAME]]}, Work, 1000),
    ?assertEqual([line(?NAMING), line(<<?NAMING/binary, " deadline">>), {machine, reset, <<"root">>}], seen()).

a_work_that_crashes_ends_in_the_done_form_test() ->
    ok = boot({ok, [[?NAME]]}, fun(_, _) -> exit(crashed) end, 60000),
    ?assertEqual([line(?NAMING), line(<<?NAMING/binary, " done">>), {machine, reset, <<"root">>}], seen()).

%% A boot whose work is the module's own, at this node, with a plan naming Application and
%% no guests, filters or arguments. Past the wait the work calls erx_bench_hist, which
%% this node lacks, so it ends without an answer and the boot writes the done form.
working_boot(Application) ->
    Case = self(),
    erx_bench_boot:run(#{argument => {ok, [[?NAME]]},
                         write => fun(Bytes) -> Case ! {write, iolist_to_binary(Bytes)}, ok end,
                         machine => fun(End, Principal) -> Case ! {machine, End, Principal}, ok end,
                         plan => fun() -> #{node => node(), application => Application, guests => [], arguments => [],
                                            log_filters => [], deadline_ms => 1000} end,
                         work => fun erx_bench_boot:work/2}).

the_work_starts_once_the_node_runs_the_plans_application_test() ->
    ok = working_boot(kernel),
    ?assertEqual([line(?NAMING), line(<<?NAMING/binary, " done">>), {machine, reset, <<"root">>}], seen()).

the_work_waits_for_an_application_the_node_does_not_run_test() ->
    ok = working_boot(erx_bench_boot_absent),
    ?assertEqual([line(?NAMING), line(<<?NAMING/binary, " deadline">>), {machine, reset, <<"root">>}], seen()).

the_log_lines_are_those_that_hold_any_filter_test() ->
    Log = <<"#1 0.1 debug space 3: erx_sd: up\n#2 0.2 debug space 3: erx_blk: SD card\n\n#3 0.3 debug space 3: erx_net: up\n">>,
    ?assertEqual([<<"#1 0.1 debug space 3: erx_sd: up">>, <<"#2 0.2 debug space 3: erx_blk: SD card">>],
                 erx_bench_boot:log_lines([<<"erx_blk: ">>, <<"erx_sd: ">>], fun() -> Log end)).

an_empty_filter_list_reads_no_log_test() ->
    ?assertEqual([], erx_bench_boot:log_lines([], fun() -> error(the_log_was_read) end)).

%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_shell_runner_tests).
-moduledoc """
EUnit cases of the command shell's runner and what it stands on: the
pipe's bounds and ends, the command namespace, the renderer, the
command context and the runner's commands, statuses and globbing. The
module is also a command module of its own, for commands that misbehave
on purpose: `crashy`, `yes` and `hog`.
""".

-include_lib("eunit/include/eunit.hrl").

-erx_command(testcmd).
-erx_usage("testcmd crash | yes | hog | match WORD | pump WORD").

-export([run/2]).

%%% The test command

run([<<"crash">>], _Ctx) -> error(on_purpose);
run([<<"yes">>], Ctx) -> yes(Ctx);
run([<<"marker">>], _Ctx) -> runner_tests_marker ! {marker, self()}, ok;
run([<<"hog">>], _Ctx) -> {error, length(lists:seq(1, 1 bsl 26))};
run([<<"match">>, Word], _Ctx) -> <<"expected">> = Word, ok;
run([<<"pump">>, Word], _Ctx) ->
    %% A linked helper, as a pump is, that ends with the word in its reason.
    _ = spawn_link(fun() -> exit({badmatch, Word}) end),
    receive after infinity -> ok end;
run(_Args, _Ctx) -> {error, usage}.

yes(Ctx) -> erx_cmd:write(Ctx, <<"y\n">>), yes(Ctx).

%%% The pipe

pipe_lines_test() ->
    Pipe = erx_shell_pipe:new(),
    writer(Pipe, [<<"one\ntw">>, <<"o\nlast">>]),
    ?assertEqual({line, <<"one\n">>}, erx_shell_pipe:get(Pipe)),
    ?assertEqual({line, <<"two\n">>}, erx_shell_pipe:get(Pipe)),
    ?assertEqual({line, <<"last">>}, erx_shell_pipe:get(Pipe)),
    ?assertEqual(eof, erx_shell_pipe:get(Pipe)).

%% Bytes written one at a time make one line.
pipe_merges_bytes_test() ->
    Pipe = erx_shell_pipe:new(),
    writer(Pipe, lists:duplicate(300, <<"x">>) ++ [<<"\n">>]),
    ?assertEqual({line, binary:copy(<<"x">>, 300)}, strip(erx_shell_pipe:get(Pipe))),
    ?assertEqual(eof, erx_shell_pipe:get(Pipe)).

pipe_line_too_long_test() ->
    Pipe = erx_shell_pipe:new(),
    writer(Pipe, [binary:copy(<<"x">>, 70000)]),
    ?assertEqual({error, line_too_long}, erx_shell_pipe:get(Pipe)).

%% A writer of 1 MiB to a reader that takes nothing holds at most 64 KiB
%% in flight, and each read takes at most that.
pipe_bounds_bytes_in_flight_test() ->
    Pipe = erx_shell_pipe:new(),
    Self = self(),
    writer(Pipe, [binary:copy(<<"x">>, 1 bsl 20)], fun() -> Self ! all_put end),
    ?assertEqual(nothing, receive all_put -> put_all after 200 -> nothing end),
    {bytes, First} = erx_shell_pipe:get_bytes(Pipe),
    ?assertEqual(65536, byte_size(First)),
    Rest = drain_bytes(Pipe, 0),
    ?assertEqual(put_all, receive all_put -> put_all after 5000 -> nothing end),
    ?assertEqual(1 bsl 20, byte_size(First) + Rest).

drain_bytes(Pipe, Total) ->
    case erx_shell_pipe:get_bytes(Pipe) of
        {bytes, Bytes} when byte_size(Bytes) =< 65536 -> drain_bytes(Pipe, Total + byte_size(Bytes));
        eof -> Total
    end.

pipe_epipe_when_reader_ends_test() ->
    Pipe = erx_shell_pipe:new(),
    Reader = spawn(fun() -> receive stop -> ok end end),
    erx_shell_pipe:attach(Pipe, read, Reader),
    ?assertEqual(ok, erx_shell_pipe:put(Pipe, <<"a\n">>)),
    Ref = monitor(process, Reader),
    Reader ! stop,
    receive {'DOWN', Ref, _, _, _} -> ok end,
    ?assertEqual({error, epipe}, erx_shell_pipe:put(Pipe, <<"b\n">>)).

pipe_here_document_test() ->
    Pipe = erx_shell_pipe:from_binary(<<"a\nb\n">>),
    ?assertEqual([{line, <<"a\n">>}, {line, <<"b\n">>}, eof],
                 [erx_shell_pipe:get(Pipe) || _ <- [1, 2, 3]]).

pipe_from_missing_file_test() ->
    ?assertEqual({error, enoent}, erx_shell_pipe:from_file(<<"/nonexistent/erx/file">>)).

%% A writer that closes its end, without ending, ends the stream once its
%% bytes are read, as a job's relay does at job_eof.
pipe_close_ends_writing_test() ->
    Pipe = erx_shell_pipe:new(),
    erx_shell_pipe:attach(Pipe, write, self()),
    ok = erx_shell_pipe:put(Pipe, <<"last">>),
    ok = erx_shell_pipe:close(Pipe),
    ?assertEqual({bytes, <<"last">>}, erx_shell_pipe:get_bytes(Pipe)),
    ?assertEqual(eof, erx_shell_pipe:get_bytes(Pipe)).

%% A reader that closes its end leaves the writers without one.
pipe_close_ends_reading_test() ->
    Pipe = erx_shell_pipe:new(),
    erx_shell_pipe:attach(Pipe, read, self()),
    ok = erx_shell_pipe:close(Pipe),
    ?assertEqual({error, epipe}, erx_shell_pipe:put(Pipe, <<"a">>)).

%% An asynchronous read waits for bytes and takes at most its maximum; an
%% asynchronous write is answered once its bytes have entered.
pipe_async_requests_test() ->
    Pipe = erx_shell_pipe:new(),
    Get = erx_shell_pipe:get_bytes_async(Pipe, 4),
    ?assertEqual(nothing, receive {Get, _} -> answered after 100 -> nothing end),
    Put = erx_shell_pipe:put_async(Pipe, <<"abcdef">>),
    ?assertEqual(ok, answer(Put)),
    ?assertEqual({bytes, <<"abcd">>}, answer(Get)),
    ?assertEqual({bytes, <<"ef">>}, answer(erx_shell_pipe:get_bytes_async(Pipe, 4))).

%% An asynchronous write that does not fit waits for room without blocking
%% its caller.
pipe_async_put_waits_for_room_test() ->
    Pipe = erx_shell_pipe:new(),
    Put = erx_shell_pipe:put_async(Pipe, binary:copy(<<"x">>, 70000)),
    ?assertEqual(nothing, receive {Put, _} -> answered after 100 -> nothing end),
    {bytes, First} = erx_shell_pipe:get_bytes(Pipe),
    ?assertEqual(65536, byte_size(First)),
    ?assertEqual(ok, answer(Put)).

%% A request to a pipe that is gone is answered by the pipe's 'DOWN'.
pipe_async_gone_test() ->
    Pipe = erx_shell_pipe:new(),
    erx_shell_pipe:stop(Pipe),
    Get = erx_shell_pipe:get_bytes_async(Pipe, 4),
    ?assertEqual(gone, receive {'DOWN', Get, process, _, _} -> gone after 1000 -> nothing end).

%% A write still waiting for room when its writer closes is read whole before
%% the end of the stream, as a relay's last input before job_eof is.
pipe_close_after_waiting_write_test() ->
    Pipe = erx_shell_pipe:new(),
    erx_shell_pipe:attach(Pipe, write, self()),
    Put = erx_shell_pipe:put_async(Pipe, binary:copy(<<"x">>, 70000)),
    ok = erx_shell_pipe:close(Pipe),
    ?assertEqual(70000, drain_bytes(Pipe, 0)),
    ?assertEqual(ok, answer(Put)).

%% A request answered once leaves no 'DOWN' behind when the pipe ends later,
%% for the waiting and the asynchronous forms alike.
pipe_answer_leaves_no_down_test() ->
    Pipe = erx_shell_pipe:new(),
    ok = erx_shell_pipe:put(Pipe, <<"ab">>),
    Get = erx_shell_pipe:get_bytes_async(Pipe, 1),
    ?assertEqual({bytes, <<"a">>}, answer(Get)),
    ?assertEqual({bytes, <<"b">>}, erx_shell_pipe:get_bytes(Pipe)),
    erx_shell_pipe:stop(Pipe),
    ?assertEqual(none, receive {'DOWN', _, process, Pipe, _} -> down after 200 -> none end).

answer(Ref) ->
    receive {Ref, Reply} -> Reply after 1000 -> nothing end.

writer(Pipe, Items) -> writer(Pipe, Items, fun() -> ok end).

writer(Pipe, Items, Done) ->
    Pid = spawn(fun() -> receive go -> ok end,
                         [ok = erx_shell_pipe:put(Pipe, Item) || Item <- Items],
                         Done()
                end),
    erx_shell_pipe:attach(Pipe, write, Pid),
    Pid ! go.

strip({line, Line}) -> {line, string:trim(Line, trailing, "\n")}.

%%% The namespace

attributes(Command, Usage) -> [{erx_command, [Command]}, {erx_usage, Usage}].

namespace_entries_and_conflicts_test() ->
    {Table, Problems} = erx_shell_namespace:build(
                          [{m_echo, attributes(echo, "echo"), [{run, 2}]},
                           {m_one, attributes(dup, "dup"), [{run, 2}]},
                           {m_two, attributes(dup, "dup"), [{run, 2}]},
                           {m_cd, attributes(cd, "cd"), [{run, 2}]},
                           {m_plain, [{vsn, [1]}], []}]),
    ?assertEqual([], Problems),
    ?assertMatch({erlang, #{module := m_echo, usage := <<"echo">>, needs := []}},
                 erx_shell_namespace:lookup(<<"echo">>, Table)),
    ?assertEqual({conflict, [m_one, m_two]}, erx_shell_namespace:lookup(<<"dup">>, Table)),
    ?assertEqual({found, <<"dup: unresolved, declared by m_one and m_two">>},
                 erx_shell_namespace:whatis(<<"dup">>, Table)),
    ?assertEqual({builtin, cd}, erx_shell_namespace:lookup(<<"cd">>, Table)),
    ?assertEqual(not_found, erx_shell_namespace:lookup(<<"./echo">>, Table)),
    ?assertEqual(not_found, erx_shell_namespace:whatis(<<"nosuch">>, Table)).

namespace_refuses_malformed_metadata_test() ->
    {Table, Problems} = erx_shell_namespace:build(
                          [{m_nousage, [{erx_command, [a]}], [{run, 2}]},
                           {m_norun, attributes(b, "b"), [{run, 1}]},
                           {m_needs, attributes(c, "c") ++ [{erx_needs, ["x"]}], [{run, 2}]}]),
    ?assertEqual([{m_nousage, malformed_metadata}, {m_norun, no_run},
                  {m_needs, malformed_metadata}], Problems),
    ?assertEqual(#{<<"cd">> => {builtin, cd}, <<"jobs">> => {builtin, jobs},
                   <<"fg">> => {builtin, fg}, <<"bg">> => {builtin, bg},
                   <<"kill">> => {builtin, kill}, <<"within">> => {builtin, within}}, Table).

%%% The renderer and the context

render_statuses_test() ->
    ?assertEqual([<<"7">>, <<"[partial]">>, <<"[unknown]">>, <<"[unsupported]">>,
                  <<"[timeout 500]">>, <<"[error]">>],
                 [erx_render:value({runtime, V})
                  || V <- [{ok, 7}, {partial, 1}, unknown, unsupported, {timeout, 500}, {error, x}]]).

cmd_path_test() ->
    ?assertEqual(<<"/a/c">>, erx_cmd:path(<<"/a/b">>, <<"../c">>)),
    ?assertEqual(<<"/">>, erx_cmd:path(<<"/a">>, <<"../../..">>)),
    ?assertEqual(<<"/x/y">>, erx_cmd:path(<<"/a">>, <<"/x/./y/">>)).

cmd_getopt_test() ->
    ?assertEqual({ok, "rf", [<<"a">>]}, erx_cmd:getopt([<<"-r">>, <<"-f">>, <<"a">>], "rf")),
    ?assertEqual({ok, "", [<<"-x">>]}, erx_cmd:getopt([<<"--">>, <<"-x">>], "rf")),
    ?assertEqual({error, usage}, erx_cmd:getopt([<<"-x">>], "rf")),
    ?assertEqual({ok, [$n, {$k, <<"2">>}, {$k, <<"3,3">>}], [<<"f">>]},
                 erx_cmd:getopt([<<"-nk2">>, <<"-k">>, <<"3,3">>, <<"f">>], "nk:")),
    ?assertEqual({error, usage}, erx_cmd:getopt([<<"-k">>], "nk:")).

%%% The runner

%% Facets is the session's facets, or the reader the runner calls for them at each command.
runner_state(Facets, Err) when is_map(Facets) ->
    runner_state(fun() -> Facets end, Err);
runner_state(Facets, Err) ->
    {Table, []} = erx_shell_namespace:build(
                    [{Module, Module:module_info(attributes), Module:module_info(exports)}
                     || Module <- [?MODULE, erx_cmd_ps, erx_cmd_echo, erx_cmd_true, erx_cmd_cp, erx_cmd_mv, erx_cmd_rm, erx_cmd_rmdir]]
                    ++ [{needy, attributes(needy, "needy") ++ [{erx_needs, [inspect]}], [{run, 2}]}]),
    erx_shell_runner:state(#{cwd => <<"/">>, fds => #{0 => null, 1 => null, 2 => Err},
                           table => Table, facets => Facets}).

run_status(Argv, State) ->
    {Status, _} = (erx_shell_runner:runner())({run, Argv, #{}}, State),
    Status.

%% The runner reads the session's facets for each command, never once at its start, so a
%% facet installed after the shell started serves the next command (erx_shell_runner).
facets_are_read_at_each_command_test() ->
    Key = {?MODULE, facets},
    persistent_term:put(Key, #{}),
    State = runner_state(fun() -> persistent_term:get(Key) end, null),
    try
        ?assertEqual(<<"no_facet">>, run_status([<<"needy">>], State)),
        persistent_term:put(Key, #{inspect => self()}),
        ?assertNotEqual(<<"no_facet">>, run_status([<<"needy">>], State))
    after
        persistent_term:erase(Key)
    end.

runner_statuses_test() ->
    Pipe = erx_shell_pipe:new(),
    erx_shell_pipe:attach(Pipe, read, self()),
    State = runner_state(#{}, {pipe, Pipe}),
    ?assertEqual(<<"no_facet">>, run_status([<<"needy">>], State)),
    ?assertEqual(<<"not found">>, run_status([<<"nosuch">>], State)),
    ?assertEqual(<<"usage">>, run_status([<<"testcmd">>], State)),
    ?assertEqual(<<"crashed">>, run_status([<<"testcmd">>, <<"crash">>], State)),
    ?assertEqual([{line, <<"needy: no_facet\n">>}, {line, <<"nosuch: not found\n">>},
                  {line, <<"usage: testcmd crash | yes | hog | match WORD | pump WORD\n">>},
                  {line, <<"testcmd: crashed\n">>}],
                 [erx_shell_pipe:get(Pipe) || _ <- [1, 2, 3, 4]]).

%% A command that fails a match on a variable's value, or whose linked helper, as a
%% pump is, ends with that value in its reason, ends `crashed`, and neither its status
%% nor its diagnostic names the value: a crash's reason carries the shell's variables
%% (erx_shell_runner:spawn_evaluator/3).
a_crash_names_no_value_test_() ->
    [{Source, ?_assertEqual({<<"crashed">>, {line, <<"testcmd: crashed\n">>}}, crash_seen(Source))}
     || Source <- [<<"testcmd match $secret">>, <<"testcmd pump $secret">>]].

crash_seen(Source) ->
    Pipe = erx_shell_pipe:new(),
    erx_shell_pipe:attach(Pipe, read, self()),
    Shell = erx_shell_eval:new(#{<<"secret">> => [<<"hidden-value">>]}, erx_shell_runner:runner(),
                               runner_state(#{}, {pipe, Pipe})),
    {ok, Ran} = erx_shell_eval:run_source(Source, Shell),
    {erx_shell_eval:status(Ran), erx_shell_pipe:get(Pipe)}.

%% A command past its heap limit is killed and the shell goes on.
runner_heap_limit_test_() ->
    {timeout, 60, fun() ->
        ?assertEqual(<<"killed">>, run_status([<<"testcmd">>, <<"hog">>], runner_state(#{}, null)))
    end}.

%% A writer whose reader ended stops with `broken pipe`, whatever it writes.
runner_pipeline_epipe_test() ->
    {ok, Shell} = run_source(<<"testcmd yes | true">>),
    ?assertEqual(<<"broken pipe|">>, erx_shell_eval:status(Shell)).

runner_glob_test() ->
    Dir = scratch_dir(),
    [ok = file:write_file(filename:join(Dir, Name), <<>>) || Name <- ["a1", "a2", "b1", ".a3"]],
    Cwd = list_to_binary(Dir),
    ?assertEqual([<<"a1">>, <<"a2">>], erx_shell_runner:glob([{src, <<"a*">>}], Cwd)),
    ?assertEqual([<<".a3">>], erx_shell_runner:glob([{src, <<".a*">>}], Cwd)),
    ?assertEqual([], erx_shell_runner:glob([{lit, <<"a">>}, {src, <<"9*">>}], Cwd)),
    Absolute = [<<Cwd/binary, "/b1">>],
    ?assertEqual(Absolute, erx_shell_runner:glob([{lit, Cwd}, {src, <<"/b*">>}], <<"/">>)).

run_source(Source) ->
    Shell = erx_shell_eval:new(#{}, erx_shell_runner:runner(), runner_state(#{}, null)),
    erx_shell_eval:run_source(Source, Shell).

scratch_dir() ->
    erx_test_dir:new().

%% A copy onto itself is refused, and the file keeps its bytes.
runner_cp_onto_itself_test() ->
    Dir = list_to_binary(scratch_dir()),
    {ok, Shell} = run_source(<<"echo x > ", Dir/binary, "/f; cp ", Dir/binary, "/f ", Dir/binary>>),
    ?assertEqual(<<"identical">>, erx_shell_eval:status(Shell)),
    ?assertEqual({ok, <<"x\n">>}, file:read_file(filename:join(Dir, "f"))).

%% rm refuses an operand whose last component is `.` or `..`.
runner_rm_dot_test() ->
    Dir = list_to_binary(scratch_dir()),
    {ok, Shell} = run_source(<<"rm -r ", Dir/binary, "/.">>),
    ?assertEqual(<<"invalid argument">>, erx_shell_eval:status(Shell)),
    ?assert(filelib:is_dir(Dir)).

%% rmdir removes an empty directory and leaves one that is not empty, reporting
%% it as FreeBSD's rmdir(1) does; with no operand it is a usage error.
runner_rmdir_test() ->
    Dir = list_to_binary(scratch_dir()),
    ok = filelib:ensure_path(filename:join([Dir, "full", "empty"])),
    ok = file:write_file(filename:join([Dir, "full", "f"]), <<"x">>),
    {ok, Removed} = run_source(<<"rmdir ", Dir/binary, "/full/empty">>),
    ?assertEqual(<<>>, erx_shell_eval:status(Removed)),
    ?assertNot(filelib:is_dir(filename:join([Dir, "full", "empty"]))),
    {ok, Full} = run_source(<<"rmdir ", Dir/binary, "/full">>),
    ?assertEqual(<<"directory not empty">>, erx_shell_eval:status(Full)),
    ?assert(filelib:is_dir(filename:join(Dir, "full"))),
{ok, Dot} = run_source(<<"cd ", Dir/binary, "/full/; rmdir -p ./sub/.. .">>),
?assertEqual(<<"invalid argument">>, erx_shell_eval:status(Dot)),
?assert(filelib:is_dir(filename:join(Dir, "full"))),
{ok, Bare} = run_source(<<"rmdir">>),
    ?assertEqual(<<"usage">>, erx_shell_eval:status(Bare)).

%% rmdir -p removes the operand and then each parent it names, up to its first
%% component, and -v prints each as it goes; a parent that is not empty stops
%% it with that parent's failure.
runner_rmdir_parents_test() ->
    Dir = list_to_binary(scratch_dir()),
    ok = filelib:ensure_path(filename:join([Dir, "a", "b", "c"])),
    {ok, Shell} = run_source(<<"cd ", Dir/binary, "; rmdir -pv a/b//c/ > out">>),
    ?assertEqual(<<>>, erx_shell_eval:status(Shell)),
    ?assertEqual({ok, <<"a/b//c/\na/b\na\n">>}, file:read_file(filename:join(Dir, "out"))),
    ?assertNot(filelib:is_dir(filename:join(Dir, "a"))),
    ok = filelib:ensure_path(filename:join([Dir, "k", "d"])),
    ok = file:write_file(filename:join([Dir, "k", "f"]), <<"x">>),
    {ok, Stopped} = run_source(<<"cd ", Dir/binary, "; rmdir -p k/d">>),
    ?assertEqual(<<"directory not empty">>, erx_shell_eval:status(Stopped)),
    ?assertNot(filelib:is_dir(filename:join([Dir, "k", "d"]))),
    ?assert(filelib:is_dir(filename:join(Dir, "k"))).

%% A state with no job control, as a script's, has the job builtins refuse,
%% each with its diagnostic, and kill reports a malformed job by name,
%% escaped.
runner_no_job_control_test() ->
    Me = self(),
    State = runner_state(#{}, {tty, fun(Bytes) -> Me ! {err, iolist_to_binary(Bytes)}, ok end}),
    ?assertEqual([<<"no job control">>, <<"no job control">>, <<"no job control">>,
                  <<"no job control">>],
                 [run_status(Argv, State) || Argv <- [[<<"jobs">>], [<<"fg">>], [<<"bg">>, <<"%1">>],
                                                      [<<"kill">>, <<"%1">>]]]),
    ?assertEqual(<<"jobs: no job control\nfg: no job control\nbg: no job control\n"
                   "kill: no job control\n">>, drain(<<>>)),
    {Status, _Out, Err} = erx_shell:builtin(<<"kill">>, [<<"%\e[2J">>], {self(), apart}),
    ?assertEqual(<<"%<U+001B>[2J: no such job">>, Status),
    ?assertEqual(nomatch, binary:match(iolist_to_binary(Err), <<"\e">>)).

%% In a session that holds none of the facets of the system domain's
%% services, each command that reaches one fails with `no_facet` and its
%% name before it starts, its arguments unread: ifconfig never reaches the
%% network stack, which a session's release does not ship and which is not
%% loaded here, so it would crash with `undef`, and ping and host, run
%% without the operand they need, never come to their usage line. ps lists
%% the session's own table, and dmesg reads only what its namespace's /proc
%% holds, so neither needs a facet.
session_commands_without_facets_test() ->
    Me = self(),
    Err = {tty, fun(Bytes) -> Me ! {err, iolist_to_binary(Bytes)}, ok end},
    Modules = [erx_cmd_ifconfig, erx_cmd_ping, erx_cmd_host, erx_cmd_ps, erx_cmd_dmesg],
    {Table, []} = erx_shell_namespace:build(
                    [{Module, Module:module_info(attributes), Module:module_info(exports)} || Module <- Modules]),
    Session = erx_shell_runner:state(#{cwd => <<"/">>, fds => #{0 => null, 1 => null, 2 => Err},
                                       table => Table, facets => fun() -> #{} end}),
    Needy = [[<<"ifconfig">>], [<<"ping">>], [<<"host">>]],
    ?assertEqual([<<"no_facet">>, <<"no_facet">>, <<"no_facet">>], [run_status(Argv, Session) || Argv <- Needy]),
    ?assertEqual(<<"ifconfig: no_facet\nping: no_facet\nhost: no_facet\n">>, drain(<<>>)),
    ?assertEqual(<<>>, run_status([<<"ps">>], Session)),
    ?assertNotEqual(<<"no_facet">>, run_status([<<"dmesg">>], Session)),
    _ = drain(<<>>).

%% The system domain is handed no facet, and no `net`, which it may not hold
%% (docs/design-system.md, property 15); its shell holds `local` for each service
%% the domain serves (docs/design-shell.md, "Interfaces"), so it refuses exactly
%% the commands that need `net`, ntpctl among them since a command's needs are
%% its every form's (docs/design-time.md, "The command"), and btpair, which needs the
%% Bluetooth control tree, `bluetooth`, granted to a session template, not to the system
%% domain (docs/design-bluetooth.md, "Who is granted it"), and wlankey, which needs the key
%% holder's administrator facet, `wpa_admin`, granted to root's session template alone
%% (docs/design-wifi.md, "Credentials"), and route, which needs `net` for `get`; route's
%% network tree, granted to root's session template alone (docs/design-network-stack.md,
%% "The control path"), it declares with -erx_needs_some, which the shell does not check;
%% no command needs any other facet it lacks.
system_facets_refuse_only_the_network_and_bluetooth_commands_test() ->
    Dir = filename:dirname(code:which(erx_cmd)),
    Modules = [list_to_atom(filename:basename(File, ".beam")) || File <- filelib:wildcard("erx_cmd_*.beam", Dir)],
    {Table, []} = erx_shell_namespace:build(
                    [{Module, Module:module_info(attributes), Module:module_info(exports)} || Module <- Modules]),
    ?assert(lists:member(erx_cmd_ifconfig, Modules)),
    System = erx_shell_runner:facets(true, [inspect, log, machine, start], #{}),
    Missing = [{Name, Need} || {erlang, #{name := Name, needs := Needs}} <- maps:values(Table),
                               Need <- Needs, not is_map_key(Need, System)],
    ?assertEqual([{<<"btpair">>, bluetooth}, {<<"host">>, net}, {<<"ifconfig">>, net}, {<<"netstat">>, net},
                  {<<"ntpctl">>, net}, {<<"ping">>, net}, {<<"route">>, net},
                  {<<"wlankey">>, wpa_admin}],
                 lists:usort(Missing)).

drain(Acc) ->
    receive
        {err, Bytes} -> drain(<<Acc/binary, Bytes/binary>>)
    after 0 ->
        Acc
    end.

%% A background block whose request the shell refuses, as when Ctrl-Z has
%% just stopped the line that sent it, runs in place in the line's job
%% instead of failing the line.
runner_background_refused_runs_in_place_test() ->
    true = register(runner_tests_marker, self()),
    Shell = spawn_link(fun() ->
                               receive
                                   {erx_shell, From, Ref, {background, _Run}} ->
                                       From ! {Ref, {error, <<"no job control">>}}
                               end
                       end),
    State = (runner_state(#{}, null))#{job_control => {Shell, line}},
    Sh = erx_shell_eval:new(#{}, erx_shell_runner:runner(), State),
    {ok, _} = erx_shell_eval:run_source(<<"{ testcmd marker } &">>, Sh),
    receive {marker, Pid} -> ?assert(is_pid(Pid)) after 5000 -> error(not_run) end,
    true = unregister(runner_tests_marker).

%% A background block leaves no message in the evaluator's mailbox.
runner_background_leaves_no_message_test() ->
    {ok, _} = run_source(<<"{true} &">>),
    timer:sleep(100),
    ?assertEqual({messages, []}, process_info(self(), messages)).

%% The system domain's session holds `local` for each service the domain serves, beside
%% the facets it holds; any other session holds its domain's facets alone.
runner_facets_test_() ->
    Caps = #{net => facet},
    [?_assertEqual(#{start => local, machine => local, net => facet},
                   erx_shell_runner:facets(true, [start, machine], Caps)),
     ?_assertEqual(Caps, erx_shell_runner:facets(false, [start, machine], Caps)),
     %% A facet the domain holds is kept over the service's `local`.
     ?_assertEqual(#{machine => facet}, erx_shell_runner:facets(true, [machine], #{machine => facet}))].

%% A name the namespace does not hold names a program in /bin, and a path
%% only as /bin/NAME, where a command server runs; elsewhere none does.
program_names_test() ->
    ?assertEqual(not_found, erx_shell_program:find(<<"exit42">>)),
    Server = spawn(fun() -> receive stop -> ok end end),
    true = register(erx_command_srv, Server),
    try
        ?assertEqual({ok, <<"bin/exit42">>}, erx_shell_program:find(<<"exit42">>)),
        ?assertEqual({ok, <<"bin/exit42">>}, erx_shell_program:find(<<"/bin/exit42">>)),
        [?assertEqual(not_found, erx_shell_program:find(Name))
         || Name <- [<<"/tmp/exit42">>, <<"bin/exit42">>, <<"/bin/">>, <<"/bin/a/b">>, <<"..">>,
                     <<"/bin/..">>, <<".">>, <<>>]]
    after
        Server ! stop
    end.

%%% within (docs/design-shell.md, "Starting programs")

%% within's refusals, each before anything starts: no `--`, no command, a
%% flag other than -f, an unknown right, a right (which no program can hold
%% yet), a path the session's namespace does not hold or that is not a
%% directory, and a command that is not a program: an Erlang command, which
%% would need a command domain of its own, and a builtin.
within_refusals_test() ->
    Me = self(),
    Dir = list_to_binary(erx_test_dir:new()),
    ok = file:write_file(<<Dir/binary, "/file">>, <<>>),
    State = (runner_state(#{}, {tty, fun(Bytes) -> Me ! {err, iolist_to_binary(Bytes)}, ok end}))#{cwd := Dir},
    Usage = <<"usage: within [-f right] ... [path ...] -- command [arg ...]\n">>,
    %% A path holding ESC with a CSI sequence and the right-to-left override,
    %% which reach standard error only through the line escape.
    Odd = <<"x", 27, "[2J", 16#e2, 16#80, 16#ae, "y">>,
    Cases = [{[<<"/">>, <<"exit42">>], <<"usage">>, <<"within: ", Usage/binary>>},
             {[<<"/">>, <<"--">>], <<"usage">>, <<"within: ", Usage/binary>>},
             {[<<"-x">>, <<"--">>, <<"exit42">>], <<"usage">>, <<"within: ", Usage/binary>>},
             {[<<"-f">>, <<"--">>, <<"exit42">>], <<"usage">>, <<"within: ", Usage/binary>>},
             {[<<"-f">>, <<"root">>, <<"--">>, <<"exit42">>], <<"usage">>,
              <<"within: unknown right: root\nwithin: ", Usage/binary>>},
             {[<<"-f">>, <<"inspect">>, <<"--">>, <<"exit42">>], <<"not supported">>,
              <<"within: -f inspect: rights are not supported yet\n">>},
             {[<<"-fsignal">>, <<"/">>, <<"--">>, <<"exit42">>], <<"not supported">>,
              <<"within: -f signal: rights are not supported yet\n">>},
             {[<<"no-such">>, <<"--">>, <<"exit42">>], <<"no such file or directory">>,
              <<"within: ", Dir/binary, "/no-such: no such file or directory\n">>},
             {[Odd, <<"--">>, <<"exit42">>], <<"no such file or directory">>,
              <<(erx_text:escape_line([<<"within: ">>, Dir, $/, Odd, <<": no such file or directory">>]))/binary, $\n>>},
             {[<<"file">>, <<"--">>, <<"exit42">>], <<"not a directory">>,
              <<"within: ", Dir/binary, "/file: not a directory\n">>},
             {[<<"/">>, <<"--">>, <<"echo">>, <<"hi">>], <<"not supported">>,
              <<"within: echo: Erlang commands are not supported yet\n">>},
             {[<<"/">>, <<"--">>, <<"cd">>], <<"not supported">>,
              <<"within: cd: not a program\n">>}],
    [begin
         ?assertEqual({Args, Status}, {Args, run_status([<<"within">> | Args], State)}),
         ?assertEqual({Args, Err}, {Args, drain(<<>>)})
     end || {Args, Status, Err} <- Cases],
    %% The escaped line holds none of Odd's controls raw.
    ?assertEqual(<<"no such file or directory">>, run_status([<<"within">>, Odd, <<"--">>, <<"exit42">>], State)),
    ?assertEqual(nomatch, binary:match(drain(<<>>), [<<27>>, <<16#e2, 16#80, 16#ae>>])).

%% A program within paths starts with exactly those paths, each made
%% absolute against the working directory and read-only, and nothing else;
%% within no path it starts with none, and without within with the
%% session's whole namespace and, with its `/bin`, the right to start
%% commands, which a program within paths lacks, since within's read-only
%% grants run nothing (docs/design-programs.md, "What a program can
%% start"). The stand-in command server hands out a
%% handler that tells the test the start spec it was sent and refuses it.
%% Every path named lies in the test's own directory, never one such as
%% /tmp that may hold that directory, which would drop the other paths.
within_start_spec_test() ->
    Dir = list_to_binary(erx_test_dir:new()),
    Other = <<Dir/binary, "/other">>,
    ok = file:make_dir(<<Dir/binary, "/sub">>),
    ok = file:make_dir(Other),
    State = (runner_state(#{}, null))#{cwd := Dir, fds := #{}},
    Me = self(),
    Server = spawn(fun() -> stand_in_command_srv(Me) end),
    true = register(erx_command_srv, Server),
    try
        Spec = fun(Argv) ->
                       ?assertEqual(<<"permission denied">>, run_status(Argv, State)),
                       receive {start_spec, S} -> maps:with([image, argv, within, spawn], S)
                       after 5000 -> error(no_start)
                       end
               end,
        ?assertEqual(#{image => <<"bin/exit42">>, argv => [<<"exit42">>, <<"a">>],
                       within => [{Other, ro}, {<<Dir/binary, "/sub">>, ro}], spawn => false},
                     Spec([<<"within">>, <<Other/binary, "/">>, <<"sub">>, Other, <<"--">>, <<"exit42">>, <<"a">>])),
        %% A path below another named one adds nothing and is left out.
        ?assertEqual(#{image => <<"bin/exit42">>, argv => [<<"exit42">>], within => [{Dir, ro}], spawn => false},
                     Spec([<<"within">>, <<"sub">>, Dir, <<"--">>, <<"exit42">>])),
        ?assertEqual(#{image => <<"bin/exit42">>, argv => [<<"/bin/exit42">>], within => [], spawn => false},
                     Spec([<<"within">>, <<"--">>, <<"/bin/exit42">>])),
        ?assertEqual(#{image => <<"bin/exit42">>, argv => [<<"exit42">>], within => all, spawn => true},
                     Spec([<<"exit42">>]))
    after
        Watch = monitor(process, Server),
        Server ! stop,
        receive {'DOWN', Watch, process, Server, _} -> ok end
    end.

%% A command server that answers each handler request with a handler that
%% sends the test the spec of its start and refuses it with eacces.
stand_in_command_srv(Test) ->
    receive
        {'$gen_call', {Starter, _} = From, {handler, _, Key}} ->
            Handler = spawn(fun() ->
                                    receive {start, Key, Spec} ->
                                            Test ! {start_spec, Spec},
                                            Starter ! {erx_prog_started, self(), {error, eacces}}
                                    end
                            end),
            gen_server:reply(From, {ok, Handler, 7}),
            stand_in_command_srv(Test);
        stop ->
            ok
    end.

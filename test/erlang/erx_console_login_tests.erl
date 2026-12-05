%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% The system console's login (docs/design-live.md, "The console"): a login session
%% that did not report ready within the machine's boot timeout, as on a machine merely
%% slower than its manifest allows for, is started again within the restart intensity
%% of a start row's default (abi/manifest.txt, start_restarts_default within
%% start_period_default_s), so a later start that comes up is the login's session, and
%% past it the line stays with the system shell after one line saying why. A stand-in
%% registered as erx_domain_srv answers each start of a session from a list, timeout
%% once the list is spent, as the domain service answers a session it stopped at its
%% boot timeout, and tells the test of each.
%%
%% The line from boot (docs/design-root-session.md, "The console line from boot"): a
%% console that logs its line's principal in starts no shell before root's session takes
%% the line, shows `starting root's session`, drops what is typed meanwhile and says so
%% once, and starts the system domain's command shell only from the menu's `s` or as the
%% rescue when the login's session cannot start. erx_console_boot makes those decisions,
%% tested here over every state.
-module(erx_console_login_tests).
-include_lib("eunit/include/eunit.hrl").
-include("generated/erx_abi.hrl").

-export([shell/0, shell/1]).

login_test_() ->
    {foreach, fun setup/0, fun cleanup/1,
     [fun a_login_that_timed_out_comes_up_on_a_later_start/1,
      fun a_timed_out_login_starts_again_within_the_intensity/1,
      fun no_shell_runs_before_roots_session_takes_the_line/1,
      fun input_before_roots_session_is_dropped_and_said_once/1,
      fun the_menus_s_starts_the_system_shell/1,
      fun a_login_that_cannot_start_gives_the_line_to_the_rescue_shell/1,
      fun a_login_without_the_system_shell_facet_gets_no_rescue/1]}.

%% Every state of the line from boot, and what each event does in it.
boot_line_test() ->
    Shell = {?MODULE, shell, []},
    ?assertEqual({Shell, open}, erx_console_boot:start(Shell, false)),
    ?assertEqual({none, open}, erx_console_boot:start(none, true)),
    ?assertEqual({none, {held, quiet}}, erx_console_boot:start(Shell, true)),
    ?assertEqual({read, open}, erx_console_boot:typed(open)),
    ?assertEqual({drop_and_tell, {held, told}}, erx_console_boot:typed({held, quiet})),
    ?assertEqual({drop, {held, told}}, erx_console_boot:typed({held, told})),
    ?assertEqual({none, open}, erx_console_boot:system_shell(open)),
    [?assertEqual({start, open}, erx_console_boot:system_shell({held, Told})) || Told <- [quiet, told]],
    ?assertEqual(open, erx_console_boot:taken(open)),
    [?assertEqual({held, quiet}, erx_console_boot:taken({held, Told})) || Told <- [quiet, told]],
    ?assertEqual(shell, erx_console_boot:rescue(1, [2, 1])),
    [?assertEqual(none, erx_console_boot:rescue(P, [2])) || P <- [1, unknown]],
    ?assertEqual(none, erx_console_boot:rescue(1, [])).

%% The login's session comes up but its tty has not named itself, so it has not taken
%% the line: no shell has started, and the line says what it waits for.
no_shell_runs_before_roots_session_takes_the_line(_Domain) ->
    ?_test(begin
               ok = start_held(answering),
               ?assertEqual({start_session, 1}, next_start()),
               ?assert(written(<<"starting root's session\r\n">>)),
               ?assertEqual(none, shell_started()),
               ?assertEqual({ok, 7}, erx_console:login_session())
           end).

%% Bytes typed while the line is held reach no group: the driver is answered for each,
%% the line says once that they are dropped, and no shell has started.
input_before_roots_session_is_dropped_and_said_once(_Domain) ->
    ?_test(begin
               ok = start_held(answering),
               erx_console ! {erx_console_input, <<"halt().\r">>},
               ?assertEqual(taken, driver_answered()),
               erx_console ! {erx_console_input, <<"ls\r">>},
               ?assertEqual(taken, driver_answered()),
               ?assertEqual(1, times_written(<<"input before root's session is dropped\r\n">>)),
               ?assertEqual(none, shell_started())
           end).

%% Ctrl-G opens the menu while the line is held, and its `s` starts the system shell.
the_menus_s_starts_the_system_shell(_Domain) ->
    ?_test(begin
               ok = start_held(answering),
               erx_console ! {erx_console_input, <<7>>},
               ?assert(written(<<"erx_console: Ctrl-G menu">>)),
               ?assertEqual(none, shell_started()),
               erx_console ! {erx_console_input, <<"s">>},
               ?assertEqual(started, shell_started())
           end).

%% A login whose session cannot start says why and gives the line to the system
%% domain's command shell, the rescue shell.
a_login_that_cannot_start_gives_the_line_to_the_rescue_shell(_Domain) ->
    ?_test(begin
               ok = start_held(refuse),
               ?assertEqual({start_session, 1}, next_start()),
               ?assert(written(<<"erx_console: the login session did not start: no_budget">>)),
               ?assertEqual(started, shell_started())
           end).

%% A login whose principal is not a system-shell principal, so it does not hold the
%% system-shell facet: its session cannot start, the line says why and no shell starts
%% (docs/design-root-session.md, RS4).
a_login_without_the_system_shell_facet_gets_no_rescue(_Domain) ->
    ?_test(begin
               ok = start_held(refuse, []),
               ?assertEqual({start_session, 1}, next_start()),
               ?assert(written(<<"erx_console: the login session did not start: no_budget">>)),
               ?assertEqual(none, shell_started())
           end).

setup() ->
    Domain = spawn(fun() -> receive after infinity -> ok end end),
    true = register(erx_domain_srv, spawn(fun() -> service([{ok, {erx_domain, 7, 'root_1@erxos', Domain}}]) end)),
    Domain.

cleanup(Domain) ->
    %% Each awaited, so the next case's setup finds the names free.
    [begin
         Ref = monitor(process, Pid),
         unlink(Pid),
         exit(Pid, kill),
         receive {'DOWN', Ref, process, Pid, _} -> ok end
     end || Pid <- [whereis(erx_console), whereis(erx_domain_srv), Domain], is_pid(Pid)],
    flush().

%% The first start times out, the second comes up: the login's session is the second's.
a_login_that_timed_out_comes_up_on_a_later_start(_Domain) ->
    ?_test(begin
               ok = start_console(timeout_first),
               ?assertEqual([{start_session, 1}, {start_session, 1}], [next_start(), next_start()]),
               ?assertEqual(none, next_start()),
               ?assertEqual({ok, 7}, erx_console:login_session())
           end).

%% Every start times out: the first start and each restart the intensity allows, then
%% none, and the line says why.
a_timed_out_login_starts_again_within_the_intensity(_Domain) ->
    ?_test(begin
               ok = start_console(always_timeout),
               [?assertEqual({start_session, 1}, next_start()) || _ <- lists:seq(0, ?ERX_START_RESTARTS_DEFAULT)],
               ?assertEqual(none, next_start()),
               ?assert(written(<<"erx_console: the login session did not start: timeout">>)),
               ?assertEqual(none, erx_console:login_session())
           end).

%% The console logs its line's principal in, the stand-in answering as Mode says and
%% telling the calling test of each start.
start_console(Mode) ->
    process_flag(trap_exit, true),
    erx_domain_srv ! {mode, Mode, self()},
    {ok, _Console} = erx_console:start_link(#{role => system, name => erx_console, menu => false,
                                              principal => 1, owner => fun(_Pid) -> 0 end,
                                              driver => driver(self()),
                                              line_owners => fun() -> {ok, []} end,
                                              first_shell => {?MODULE, shell, []}}),
    erx_console:login().

%% A console that logs its line's principal in at boot, as the system console does, with
%% the menu on a person's terminal, whose first shell tells the test when it starts. Its
%% principal, 1, is a system-shell principal unless ShellPrincipals says otherwise.
start_held(Mode) ->
    start_held(Mode, [1]).

start_held(Mode, ShellPrincipals) ->
    process_flag(trap_exit, true),
    erx_domain_srv ! {mode, Mode, self()},
    {ok, _Console} = erx_console:start_link(#{role => system, name => erx_console, menu => true, login => true,
                                              principal => 1, owner => fun(_Pid) -> 0 end,
                                              shell_principals => fun() -> ShellPrincipals end,
                                              driver => driver(self(), true),
                                              line_owners => fun() -> {ok, []} end,
                                              first_shell => {?MODULE, shell, [self()]}}),
    erx_console:login().

%% The stand-in domain service: in timeout_first, the first start of a session answers
%% timeout and the next each answer of Answers in turn; in always_timeout, every start
%% answers timeout. Once Answers is spent, every start answers timeout.
service(Answers) ->
    receive {mode, Mode, Test} -> serve(Test, Mode, Answers) end.

serve(Test, Mode, Answers) ->
    receive
        {'$gen_call', From, {start_session, Principal, #{console := _}}} ->
            Test ! {start_session, Principal},
            {Answer, Next, Rest} = case {Mode, Answers} of
                                       {timeout_first, _} -> {{error, timeout}, answering, Answers};
                                       {answering, [First | More]} -> {First, answering, More};
                                       {refuse, _} -> {{error, no_budget}, refuse, Answers};
                                       {_, _} -> {{error, timeout}, Mode, Answers}
                                   end,
            gen_server:reply(From, Answer),
            serve(Test, Next, Rest);
        {'$gen_call', From, _Request} ->
            gen_server:reply(From, {error, unknown_call}),
            serve(Test, Mode, Answers)
    end.

next_start() ->
    receive {start_session, _} = Start -> Start after 2000 -> none end.

%% Whether the console wrote Text to its line by now.
written(Text) ->
    receive
        {written, Bytes} ->
            binary:match(Bytes, Text) =/= nomatch orelse written(Text)
    after 2000 ->
        false
    end.

%% How many times the console wrote Text to its line within a second.
times_written(Text) ->
    receive
        {written, Bytes} -> length(binary:matches(Bytes, Text)) + times_written(Text)
    after 1000 ->
        0
    end.

%% Whether the first shell has started within a second.
shell_started() ->
    receive shell_started -> started after 1000 -> none end.

%% Whether the driver was answered for its input message.
driver_answered() ->
    receive driver_taken -> taken after 2000 -> none end.

flush() ->
    receive _ -> flush() after 0 -> ok end.

shell() ->
    spawn_link(fun() -> receive after infinity -> ok end end).

shell(Test) ->
    Test ! shell_started,
    shell().

driver(Test) ->
    driver(Test, false).

%% A driver that hands the test what the console writes and each answer to its input, on
%% a person's terminal if Terminal.
driver(Test, Terminal) ->
    fun(Console) ->
            Pid = spawn_link(fun Loop() ->
                                     receive
                                         {erx_console_output, From, Bytes} ->
                                             Test ! {written, iolist_to_binary(Bytes)},
                                             Console ! {erx_console_written, From},
                                             Loop();
                                         erx_console_taken ->
                                             Test ! driver_taken,
                                             Loop()
                                     end
                             end),
            {ok, Pid, Terminal}
    end.

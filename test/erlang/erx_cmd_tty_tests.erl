%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% A command's terminal calls, erx_cmd:tty/2, watch/1, read/2 and read/1 on a
%% standard input that is the session's terminal (docs/design-shell.md,
%% "Interfaces"), against a real terminal relay. The test process plays the
%% master, the console and the shell; a job's tag is the group leader its
%% command's process gets, as the shell's are.
%%
%% The secret cases read a line with echo off, as wlankey reads a
%% passphrase (docs/design-wifi.md, "Giving a secret"), and end the command
%% each way a command ends: it returns, it fails, it is killed while it
%% waits, and the session's interrupt character ends it. Each case checks
%% that the master never saw the typed text and that the next job gets the
%% terminal with echo on: the terminal's one holder takes its termios with
%% it, and the console's hand-over makes the cooked setting again from what
%% the job left (erx_tty_modes:adopt/2), so whichever way the job ends the
%% next one reads with echo. Each case checks too that nothing typed unseen
%% is left for the console's line editor: a job that leaves the terminal
%% with echo off takes its input with it, so a kill mid-line drops the half
%% typed; the `secret` cases leave echo off to check that hand-over alone.
%% The `restored` cases set echo back as readpassphrase(3) does, with
%% TCSAFLUSH in a `try ... after`, so a return or a crash before the
%% newline drops the half typed too. The flush cases check `tcflush`'s three
%% queues and `tcsetattr` with TCSAFLUSH on input and output both.
-module(erx_cmd_tty_tests).
-include_lib("eunit/include/eunit.hrl").

-define(RELAY, erx_session_relay).
-define(WAIT_MS, 1000).
-define(SECRET, <<"hunter2 passphrase">>).

%%% Helpers

%% A relay of a tty whose console and master are the test process, not
%% linked to it.
with_relay(Fun) ->
    Trapping = process_flag(trap_exit, true),
    Started = ?RELAY:start_link(self(), self(), #{}),
    process_flag(trap_exit, Trapping),
    {ok, Relay} = Started,
    unlink(Relay),
    receive {'EXIT', Relay, _} -> ok after 0 -> ok end,
    {tty_open, Relay} = next(),
    try
        Fun(Relay)
    after
        exit(Relay, kill),
        flush()
    end.

flush() ->
    receive _ -> flush() after 0 -> ok end.

next() ->
    receive Message -> Message after ?WAIT_MS -> error(nothing_received) end.

type(Relay, Bytes) ->
    N = case get({typed, Relay}) of undefined -> 0; Typed -> Typed end,
    put({typed, Relay}, N + 1),
    Relay ! {tty_input, N, Bytes}.

%% A process that stands for a shell's group, or a job's leader, until it
%% is killed.
idle() -> spawn(fun() -> receive stop -> ok end end).

%% The shell gives the job tagged Tag the terminal cooked. The shell here
%% has acted on no signal, which parks only reads, never a termios.
foreground(Relay, Tag, Group) ->
    {ok, _, _} = ?RELAY:foreground(Relay, Tag, cooked, {Group, 0}).

%% The shell takes the terminal back for the console.
console(Relay, Group) ->
    {ok, _, _} = ?RELAY:foreground(Relay, console, {Group, 0}).

%% A command's process in the job tagged Leader, whose standard input is
%% the relay's terminal: it runs Body with its context and tells the test
%% what Body returned.
command(Relay, Leader, Body) ->
    in_job(#{name => <<"secret">>, stdin => {terminal, Relay}}, Leader, Body).

%% A command's process in the job tagged Leader with the context Ctx.
in_job(Ctx, Leader, Body) ->
    Test = self(),
    Pid = spawn(fun() ->
                        receive go -> ok end,
                        Result = try Body(Ctx) catch Class:Reason -> {Class, Reason} end,
                        Test ! {self(), Result}
                end),
    true = group_leader(Leader, Pid),
    Pid ! go,
    Pid.

%% wlankey's read: echo off, which it tells Test, then one line, which it
%% tells Test too, with nothing restored, so each exit path is left to the
%% terminal's hand-over; then it returns or fails as Then says.
secret(Test, Then) ->
    fun(Ctx) ->
            {ok, #{lflag := Local} = Termios} = erx_cmd:tty(Ctx, tcgetattr),
            ok = erx_cmd:tty(Ctx, {tcsetattr, Termios#{lflag := Local -- [echo]}}),
            Test ! {self(), echo_off},
            Line = erx_cmd:read_line(Ctx),
            Test ! {self(), {read, Line}},
            case Then of
                returns -> Line;
                fails -> error(after_the_read)
            end
    end.

%% wlankey's read as readpassphrase(3) makes it: echo off with TCSAFLUSH,
%% and back with TCSAFLUSH however the read ends. The command waits for
%% `finish`, which the test sends once it has typed half a secret, and then
%% returns or fails as Then says, before any newline.
restored(Test, Then) ->
    fun(Ctx) ->
            {ok, #{lflag := Local} = Termios} = erx_cmd:tty(Ctx, tcgetattr),
            ok = erx_cmd:tty(Ctx, {tcsaflush, Termios#{lflag := Local -- [echo]}}),
            try
                Test ! {self(), echo_off},
                receive finish -> ok end,
                case Then of
                    returns -> finished;
                    fails -> error(before_the_newline)
                end
            after
                ok = erx_cmd:tty(Ctx, {tcsaflush, Termios})
            end
    end.

%% The relay has taken every message sent to it so far.
taken(Relay) ->
    _ = sys:get_state(Relay),
    ok.

%% The console, holding the terminal, finds nothing to read.
nothing_for_console(Relay) ->
    {ok, Console} = ?RELAY:open_reader(Relay, console),
    ok = ?RELAY:watch(Console, {read, 4096}),
    receive
        {ready, Console, _, N} -> error({left_for_the_console, ?RELAY:read(Console, 4096, N)})
    after 200 ->
        ok = ?RELAY:close(Console)
    end.

%% Every byte the master has been sent so far, each output taken.
output(Relay) ->
    receive
        {tty_output, N, Bytes} ->
            Relay ! {tty_taken, N},
            <<Bytes/binary, (output(Relay))/binary>>;
        _Other ->
            output(Relay)
    after 100 ->
            <<>>
    end.

echo_on(Termios) -> lists:member(echo, maps:get(lflag, Termios)).

%% Typed bytes wait in the tty for its reader, so a case types whenever it
%% likes. Runs a secret read in a job, ends it with End, gives the terminal back to
%% the console and then to the next job, and checks what the master saw and
%% the next job's echo.
secret_case(Body, End) ->
    with_relay(fun(Relay) ->
        Group = idle(),
        Leader = idle(),
        foreground(Relay, Leader, Group),
        Cmd = command(Relay, Leader, Body),
        receive {Cmd, echo_off} -> ok after ?WAIT_MS -> error(echo_never_off) end,
        End(Relay, Cmd, Leader),
        console(Relay, Group),
        nothing_for_console(Relay),
        Seen = output(Relay),
        ?assertEqual(nomatch, binary:match(Seen, <<"hunter2">>)),
        Next = idle(),
        foreground(Relay, Next, Group),
        {ok, Open} = ?RELAY:open_reader(Relay, Next),
        {ok, Termios} = ?RELAY:tty(Open, tcgetattr),
        ?assert(echo_on(Termios)),
        [exit(P, kill) || P <- [Group, Leader, Next, Cmd]]
    end).

%% The command's own end, once it has read the line: what it read is the
%% line typed.
answered(Relay, Cmd) ->
    type(Relay, <<?SECRET/binary, "\r">>),
    receive {Cmd, {read, Line}} -> ?assertEqual(<<?SECRET/binary, "\n">>, Line)
    after ?WAIT_MS -> error(no_line)
    end.

%% The command's process has ended with Result.
ended(Cmd, Result) ->
    receive {Cmd, Ended} -> ?assertEqual(Result, Ended) after ?WAIT_MS -> error(no_end) end.

killed(Cmd) ->
    Ref = monitor(process, Cmd),
    exit(Cmd, kill),
    receive {'DOWN', Ref, process, Cmd, _} -> ok end.

%%% Cases

%% A command that returns once it has read the line.
a_secret_read_that_returns_test() ->
    secret_case(secret(self(), returns), fun(Relay, Cmd, _Leader) ->
                                 answered(Relay, Cmd),
                                 ended(Cmd, <<?SECRET/binary, "\n">>)
                         end).

%% A command that fails after the read: its process ends with an error.
a_secret_read_that_fails_test() ->
    secret_case(secret(self(), fails), fun(Relay, Cmd, _Leader) ->
                               answered(Relay, Cmd),
                               ended(Cmd, {error, after_the_read})
                end).

%% A command killed while it waits for the line, half of it typed.
a_secret_read_killed_test() ->
    secret_case(secret(self(), returns), fun(Relay, Cmd, _Leader) ->
                        type(Relay, <<"hunter2">>),
                        killed(Cmd)
                end).

%% The session's interrupt character while the command waits: the relay
%% tells the shell, which ends the job.
a_secret_read_interrupted_test() ->
    secret_case(secret(self(), returns), fun(Relay, Cmd, Leader) ->
                        type(Relay, <<"hunter2", 3>>),
                        receive {erx_tty_event, Leader, interrupt} -> ok
                        after ?WAIT_MS -> error(no_interrupt)
                        end,
                        killed(Cmd)
                end).

%% The console takes the terminal from a job whose secret read still waits,
%% half of it typed: the hand-over drops it.
a_secret_read_left_waiting_test() ->
    secret_case(secret(self(), returns), fun(Relay, _Cmd, _Leader) ->
                        type(Relay, <<"hunter2">>),
                        taken(Relay)
                end).

%% A secret read killed with half of it typed, and the line's next command
%% reading the terminal in the same job, with no hand-over between: the
%% reader's end drops what it left.
a_killed_secret_read_leaves_nothing_for_its_line_test() ->
    with_relay(fun(Relay) ->
        Group = idle(),
        Leader = idle(),
        foreground(Relay, Leader, Group),
        Cmd = command(Relay, Leader, secret(self(), returns)),
        receive {Cmd, echo_off} -> ok after ?WAIT_MS -> error(echo_never_off) end,
        type(Relay, <<"hunter2">>),
        taken(Relay),
        killed(Cmd),
        taken(Relay),
        Next = command(Relay, Leader, fun erx_cmd:read_line/1),
        type(Relay, <<"x\r">>),
        ended(Next, <<"x\n">>),
        [exit(P, kill) || P <- [Group, Leader]]
    end).

%% A command that sets echo back with TCSAFLUSH and returns with half a
%% secret typed.
a_restored_read_that_returns_before_its_newline_test() ->
    secret_case(restored(self(), returns), fun(Relay, Cmd, _Leader) ->
                        type(Relay, <<"hunter2">>),
                        taken(Relay),
                        Cmd ! finish,
                        ended(Cmd, finished)
                end).

%% The same, failing with half a secret typed.
a_restored_read_that_fails_before_its_newline_test() ->
    secret_case(restored(self(), fails), fun(Relay, Cmd, _Leader) ->
                        type(Relay, <<"hunter2">>),
                        taken(Relay),
                        Cmd ! finish,
                        ended(Cmd, {error, before_the_newline})
                end).

%% Held input "abc", typed with no newline, and held output: "first" goes to
%% the master and waits there untaken, so "second" stays in the relay. A
%% command makes Request and reads a line, "x" typed after it. The line
%% and what the master saw show what the request dropped.
flush_case(Request) ->
    with_relay(fun(Relay) ->
        Group = idle(),
        Leader = idle(),
        foreground(Relay, Leader, Group),
        {ok, Writer} = ?RELAY:open_writer(Relay, Leader),
        {ok, 5} = ?RELAY:write(Writer, <<"first">>),
        {ok, 6} = ?RELAY:write(Writer, <<"second">>),
        type(Relay, <<"abc">>),
        taken(Relay),
        Test = self(),
        Cmd = command(Relay, Leader,
                      fun(Ctx) ->
                              Made = case Request of
                                         tcsaflush ->
                                             {ok, Termios} = erx_cmd:tty(Ctx, tcgetattr),
                                             erx_cmd:tty(Ctx, {tcsaflush, Termios});
                                         _ ->
                                             erx_cmd:tty(Ctx, Request)
                                     end,
                              Test ! {self(), Made},
                              erx_cmd:read_line(Ctx)
                      end),
        receive {Cmd, Made} -> ?assertEqual(ok, Made) after ?WAIT_MS -> error(no_flush) end,
        type(Relay, <<"x\r">>),
        Line = receive {Cmd, Got} -> Got after ?WAIT_MS -> error(no_line) end,
        Seen = output(Relay),
        [exit(P, kill) || P <- [Group, Leader]],
        {Line, binary:match(Seen, <<"second">>) =/= nomatch}
    end).

tcflush_of_input_test() ->
    ?assertEqual({<<"x\n">>, true}, flush_case({tcflush, tciflush})).

tcflush_of_output_test() ->
    ?assertEqual({<<"abcx\n">>, false}, flush_case({tcflush, tcoflush})).

tcflush_of_both_test() ->
    ?assertEqual({<<"x\n">>, false}, flush_case({tcflush, tcioflush})).

%% TCSAFLUSH drops held input and sends held output on.
tcsetattr_with_tcsaflush_test() ->
    ?assertEqual({<<"x\n">>, true}, flush_case(tcsaflush)).

%% A line read with echo on is echoed, so the secret cases' check sees
%% what echo would show.
an_echoed_read_test() ->
    with_relay(fun(Relay) ->
        Group = idle(),
        Leader = idle(),
        foreground(Relay, Leader, Group),
        Cmd = command(Relay, Leader, fun erx_cmd:read/1),
        type(Relay, <<"shown\r">>),
        receive {Cmd, Line} -> ?assertEqual(<<"shown\n">>, Line) after ?WAIT_MS -> error(no_line) end,
        ?assertNotEqual(nomatch, binary:match(output(Relay), <<"shown">>)),
        [exit(P, kill) || P <- [Group, Leader]]
    end).

%% Ctrl-D at the start of a line is the end of the terminal's input.
an_end_of_file_test() ->
    with_relay(fun(Relay) ->
        Group = idle(),
        Leader = idle(),
        foreground(Relay, Leader, Group),
        Cmd = command(Relay, Leader, fun erx_cmd:read/1),
        type(Relay, <<4>>),
        receive {Cmd, Read} -> ?assertEqual(eof, Read) after ?WAIT_MS -> error(no_eof) end,
        [exit(P, kill) || P <- [Group, Leader]]
    end).

%% watch/1 and read/2: the report arrives in the command's own receive and
%% read/2 makes one read on it; a size is the master's.
a_watched_read_test() ->
    with_relay(fun(Relay) ->
        Group = idle(),
        Leader = idle(),
        foreground(Relay, Leader, Group),
        Cmd = command(Relay, Leader,
                      fun(Ctx) ->
                              {ok, Open} = erx_cmd:watch(Ctx),
                              receive {ready, Open, _, _} = Report -> erx_cmd:read(Ctx, Report) end
                      end),
        type(Relay, <<"key\r">>),
        receive {Cmd, Read} -> ?assertEqual(<<"key\n">>, Read) after ?WAIT_MS -> error(no_read) end,
        [exit(P, kill) || P <- [Group, Leader]]
    end).

%% A standard input that is not the terminal has none of its calls, though
%% the context names the session's terminal: a command reaches that only
%% by opening it (open_tty/1), never by a fall back.
not_a_terminal_test() ->
    [?assertEqual({error, enotty}, erx_cmd:tty(Ctx#{stdin => Stdin}, tcgetattr))
     || Stdin <- [null, closed, {pipe, self()}], Ctx <- [#{}, #{tty => self()}]],
    ?assertEqual({error, enotty}, erx_cmd:watch(#{stdin => null, tty => self()})),
    ?assert(erx_cmd:isatty(#{stdin => {terminal, self()}}, stdin)).

%% Where the session has no terminal to give, as in a script run as a
%% program, a command domain or the system shell, there is none to open.
no_terminal_to_open_test() ->
    ?assertEqual({error, enxio}, erx_cmd:open_tty(#{stdin => {pipe, self()}})).

%% `ls | less`: a command whose standard input is a pipe opens the
%% session's terminal and takes a key from it, as a program opens /dev/tty;
%% the context it was given keeps its pipe.
an_opened_terminal_test() ->
    with_relay(fun(Relay) ->
        Group = idle(),
        Leader = idle(),
        foreground(Relay, Leader, Group),
        Pipe = {pipe, self()},
        Cmd = in_job(#{name => <<"less">>, stdin => Pipe, tty => Relay}, Leader,
                     fun(Ctx) ->
                             {ok, Tty} = erx_cmd:open_tty(Ctx),
                             true = erx_cmd:isatty(Tty, stdin),
                             {ok, Cooked} = erx_cmd:tty(Tty, tcgetattr),
                             #{lflag := Local, cc := Chars} = Cooked,
                             ok = erx_cmd:tty(Tty, {tcsetattr, Cooked#{lflag := Local -- [icanon, echo],
                                                                       cc := Chars#{vmin := 1, vtime := 0}}}),
                             {ok, Open} = erx_cmd:watch(Tty),
                             receive {ready, Open, _, _} = Report -> erx_cmd:read(Tty, Report) end
                     end),
        type(Relay, <<"q">>),
        receive {Cmd, Read} -> ?assertEqual(<<"q">>, Read) after ?WAIT_MS -> error(no_key) end,
        [exit(P, kill) || P <- [Group, Leader]]
    end).

%% `ls | less &`: the open is the job's, so a background job's first
%% tcsetattr through it stops the job (the test stands for the shell that
%% stop/1 asks), and is made once the job holds the terminal.
a_background_open_stops_test() ->
    with_relay(fun(Relay) ->
        Group = idle(),
        Leader = idle(),
        console(Relay, Group),
        Cmd = in_job(#{name => <<"less">>, stdin => null, tty => Relay, job_control => self()}, Leader,
                     fun(Ctx) ->
                             {ok, Tty} = erx_cmd:open_tty(Ctx),
                             {ok, #{lflag := Local} = Cooked} = erx_cmd:tty(Tty, tcgetattr),
                             ok = erx_cmd:tty(Tty, {tcsetattr, Cooked#{lflag := Local -- [echo]}}),
                             {ok, #{lflag := Set}} = erx_cmd:tty(Tty, tcgetattr),
                             lists:member(echo, Set)
                     end),
        {From, Ref} = receive {erx_shell, F, R, {stop}} -> {F, R} after ?WAIT_MS -> error(not_stopped) end,
        ?assertEqual(Cmd, From),
        foreground(Relay, Leader, Group),
        From ! {Ref, ok},
        receive {Cmd, Echo} -> ?assertEqual(false, Echo) after ?WAIT_MS -> error(not_set) end,
        [exit(P, kill) || P <- [Group, Leader]]
    end).

%% `less < file`: less's standard input is not the terminal, so it opens
%% the session's terminal, draws the file through its own output and quits
%% at `q` typed there.
less_pages_through_an_opened_terminal_test() ->
    with_relay(fun(Relay) ->
        Group = idle(),
        Leader = idle(),
        foreground(Relay, Leader, Group),
        {ok, Cwd} = file:get_cwd(),
        ok = file:write_file(filename:join(Cwd, "less-input"), <<"paged line\n">>),
        Test = self(),
        Out = {tty, fun(Bytes) -> Test ! {drawn, iolist_to_binary(Bytes)}, ok end},
        Cmd = in_job(#{name => <<"less">>, cwd => list_to_binary(Cwd), env => #{}, facets => #{},
                       stdin => null, stdout => Out, stderr => Out, tty => Relay}, Leader,
                     fun(Ctx) -> erx_cmd_less:run([<<"less-input">>], Ctx) end),
        receive {drawn, <<"\e[H\e[2J", _/binary>> = Screen} ->
                ?assertNotEqual(nomatch, binary:match(Screen, <<"paged line">>))
        after ?WAIT_MS -> error(not_drawn) end,
        type(Relay, <<"q">>),
        receive {Cmd, Result} -> ?assertEqual(ok, Result) after ?WAIT_MS -> error(not_quit) end,
        [exit(P, kill) || P <- [Group, Leader]]
    end).

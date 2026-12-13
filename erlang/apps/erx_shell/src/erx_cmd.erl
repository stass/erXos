%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_cmd).
-moduledoc """
The behaviour of an Erlang command and the context it acts through
(docs/design-shell.md, "Commands", "Pipelines" and "Interfaces").

A command is a module of the shell's release that declares its name and
its metadata as attributes and implements run/2:

```erlang
-module(erx_cmd_ps).
-behaviour(erx_cmd).
-erx_command(ps).
-erx_usage("ps [-mr] [-o keyword[,keyword...]]").
run(Args, Ctx) -> ok | {error, usage} | {error, Reason}.
```

`-erx_command` names it in the command namespace (erx_shell_namespace),
`-erx_usage` is the line a usage error prints, `-erx_needs`, when
present, the facets the shell checks before it runs the command,
`-erx_needs_some` the trees of interface `svc` it can run without and
reaches only through erx_svc_client, which the shell does not check
and whose absence the operations that reach them report as
`not_serving`, and
`-erx_needs_apps` the library applications, of those a release may
leave out, whose absence the shell refuses it for. run/2
gets its arguments as binaries and the context; it returns `ok`,
`{error, usage}`, whose usage line the shell prints, `{error, {reported,
Reason}}` once it has printed its own diagnostics, or `{error, Reason}`,
which the shell prints as `name: reason`. Either error's reason, as
format_error/1 writes it, is the command's status. A crash is an error
whose reason goes to standard error.

The context holds the command's name, its environment (the shell's
variables), its working directory, its three standard streams and its
facets. Every path a command takes from its arguments goes through
path/2, against the context's working directory, since the shell's
working directory is the session's and not the runtime's. Facets are
reached only through facet/2.

Every stream carries bytes, whatever is at the other end: a command
writes its output with write/2 and reads with read/1, the bytes in
flight, or read_line/1, one line of at most 64 KiB; nothing it writes is
framed or rendered on the way. Standard error holds only diagnostics: a
command, and the shell on a command's behalf, writes there one line at a
time through diagnostic/2 or report/3, and each line passes the line
escape (erx_text:escape_line/1), since it may show a name a file server,
a peer or another domain chose (docs/design-shell.md, "Names a source
chose"). Where FreeBSD's command of the same name
looks at whether its output is a terminal, as `ls` does, it asks
isatty/2, and the terminal's width and height, columns/1 and rows/1.
When standard input is the session's terminal, read/1 reads it through
the terminal relay, and tty/2, watch/1 and read/2 read and set its
`termios`, ask its size and take its keys inside a command's own
`receive`. A command whose standard input is something else, as `less` at
the end of `ls | less`, opens the session's terminal with open_tty/1, as a
program opens /dev/tty, and makes those calls on the context it
returns; the terminal's one holder takes its `termios` with it, so a
setting a job made, echo turned off among it, ends with the job unless
the command sets it back itself, as it must in a `try ... after` for the
rest of its line. A
write that cannot be done, such as one to a pipe whose reader has ended,
and a line over 64 KiB, end the command at once with that error as its
status, as `SIGPIPE` ends a program.

Events reach a command's process as messages, as signals reach a program,
and only once it has asked for them with catch_events/1: `{erx_cmd, winch}`
is a change of the terminal's size, which goes to the foreground job alone,
and `{erx_cmd, info}` is `Ctrl-T`'s info request, which the shell does not
send yet. Neither carries data: requested/1 takes those that wait, and the
receiver asks for what it needs. A command stops its own job with stop/1,
as a program that reads `Ctrl-Z` as a key raises `SIGTSTP`.
""".

-export([write/2, diagnostic/2, report/3, read/1, read_line/1, isatty/2, columns/1, rows/1,
         facet/2, path/2, cwd/1, env/2, getopt/2, format_error/1]).
-export([catch_events/1, requested/1, asked_for/2, stop/1]).
-export([open_tty/1, tty/2, watch/1, read/2]).

-export_type([ctx/0, stream/0, event/0]).

-callback run(Args :: [binary()], Ctx :: ctx()) ->
    ok | {error, usage} | {error, {reported, term()}} | {error, term()}.

%% A stream is a file's io device, the terminal's write function, the
%% terminal as standard input, named by the terminal relay that serves it
%% (erx_session_relay), a pipe to or from a neighbouring Erlang stage, or
%% nothing (/dev/null); `closed` is a descriptor the line closed.
-type stream() :: {dev, file:io_device()} | {tty, fun((iodata()) -> ok)}
                | {terminal, pid()} | {pipe, pid()} | null | closed.

-type ctx() :: #{name := binary(),
                 cwd := binary(),
                 env := #{binary() => [binary()]},
                 stdin := stream(),
                 stdout := stream(),
                 stderr := stream(),
                 facets := #{atom() => term()},
%% The interactive shell's job table, which stop/1 asks.
job_control => erx_shell:job_control(),
                 %% The session's terminal, the relay that serves it, at an interactive
                 %% shell only: open_tty/1 opens it, and nothing else reads it.
                 tty => pid(),
                 %% The terminal's run_shell, at an interactive shell only.
                 run_shell => fun((erx_console:shell()) -> ok | {error, term()}),
                 %% The size the session's terminal holds, {Rows, Columns}, at an
                 %% interactive shell only: no stream is asked for it, and the terminal's
                 %% answer is bounded, so a command does not wait on a terminal.
                 size => fun(() -> {pos_integer(), pos_integer()} | unknown)}.

%% An event a process may ask for: `Ctrl-T`'s info request, or a change of
%% the terminal's size.
-type event() :: info | winch.

%% The key of the calling process's dictionary that names the events it asked
%% for, which the shell reads with process_info/2 when it delivers one.
-define(EVENTS_KEY, '$erx_events').
%% The key of the calling process's dictionary that holds its open of the
%% terminal, with the relay that made it.
-define(OPEN_KEY, '$erx_terminal').
%% What a read of the terminal asks for: the relay's most.
-define(TTY_READ, 4096).
%% The most a line read from the terminal holds, its newline included, as a
%% pipe's line (erx_shell_pipe).
-define(MAX_LINE, 65536).

-doc "Writes bytes to standard output.".
-spec write(#{stdout := stream(), _ => _}, iodata()) -> ok.
write(#{stdout := Out}, Bytes) ->
    put_bytes(Out, iolist_to_binary(Bytes)).

-doc """
Writes the diagnostic line `Line`, characters whose list integers are code
points, to standard error: its text through the
line escape (erx_text:escape_line/1), which shows every control, tab and
newline among them, as a token, then a newline. With report/3 it is the
only way to standard error, so no name a source chose reaches the
terminal raw, whichever part of the line holds it.
""".
-spec diagnostic(ctx(), unicode:chardata()) -> ok.
diagnostic(#{stderr := Err}, Line) ->
    put_bytes(Err, <<(erx_text:escape_line(Line))/binary, $\n>>).

-doc """
Writes `name: subject: reason` to standard error as diagnostic/2 does, the
reason as format_error/1 writes it.
""".
-spec report(ctx(), unicode:chardata(), term()) -> ok.
report(#{name := Name} = Ctx, Subject, Reason) ->
    diagnostic(Ctx, [Name, <<": ">>, Subject, <<": ">>, format_error(Reason)]).

-doc """
The next bytes of standard input, as many as are in flight and at most
64 KiB, or `eof`. From the terminal it is one read of at most 4 KiB on
the first ready report: a line when the terminal is cooked, where
`Ctrl-D` at the start of a line is `eof`, and `<<>>` when it is raw and
a timed read ended with nothing.
""".
-spec read(ctx()) -> binary() | eof.
read(#{stdin := {pipe, Pipe}}) ->
    case erx_shell_pipe:get_bytes(Pipe) of
        {bytes, Bytes} -> Bytes;
        eof -> eof
    end;
read(#{stdin := {terminal, Relay}} = Ctx) ->
    {ok, Open} = watch(Ctx),
    Gone = monitor(process, Relay),
    receive
        %% The relay ended with its terminal: no byte comes again, as after
        %% a hangup.
        {'DOWN', Gone, process, Relay, _} -> eof;
        {ready, Open, [{read, ?TTY_READ}], N} ->
            demonitor(Gone, [flush]),
            case read_ready(Open, N) of
                %% Another reader of the job took the bytes, or a signal came
                %% since the report: wait for the next report.
                eagain -> read(Ctx);
                Read -> Read
            end
    end;
read(#{stdin := Other}) ->
    no_input(Other).

-doc """
The next line of standard input, with its newline unless it is the last
and has none, or `eof`. A line over 64 KiB, newline included, ends the
command with `line too long`.
""".
-spec read_line(ctx()) -> binary() | eof.
read_line(#{stdin := {pipe, Pipe}}) ->
    case erx_shell_pipe:get(Pipe) of
        {line, Line} -> Line;
        eof -> eof;
        {error, line_too_long} -> fail(line_too_long)
    end;
read_line(#{stdin := {terminal, _}} = Ctx) ->
    terminal_line(Ctx, <<>>);
read_line(#{stdin := Other}) ->
    no_input(Other).

%% A line of the terminal, taken read by read: a cooked terminal's read
%% ends at the line's end, so the line is the reads up to the one that ends
%% in a newline, or up to `eof`, within the 64 KiB a line may hold.
terminal_line(Ctx, Got) ->
    case read(Ctx) of
        eof when Got =:= <<>> -> eof;
        eof -> Got;
        Bytes when byte_size(Got) + byte_size(Bytes) > ?MAX_LINE -> fail(line_too_long);
        Bytes ->
            Line = <<Got/binary, Bytes/binary>>,
            case binary:last(<<0, Line/binary>>) of
                $\n -> Line;
                _ -> terminal_line(Ctx, Line)
            end
    end.

%% Every input the shell hands a command that is not the terminal is a pipe
%% (erx_shell_pipe), and nothing else is read.
no_input(null) -> eof;
no_input(closed) -> fail(ebadf);
no_input(_Stream) -> fail(enotsup).

-doc "Whether a standard stream is the session's terminal.".
-spec isatty(ctx(), stdin | stdout | stderr) -> boolean().
isatty(Ctx, Stream) when Stream =:= stdin; Stream =:= stdout; Stream =:= stderr ->
    case maps:get(Stream, Ctx) of
        {tty, _} -> true;
        {terminal, _} -> true;
        _ -> false
    end.

-doc """
The terminal's width in columns: `COLUMNS` when it is a positive number,
as FreeBSD's `ls` and `ps` take it first, else the width the terminal
holds, else `unknown`, for which each command keeps FreeBSD's default.
""".
-spec columns(ctx()) -> pos_integer() | unknown.
columns(Ctx) ->
    terminal_size(Ctx, <<"COLUMNS">>, columns).

-doc """
The terminal's height in lines: `LINES` when it is a positive number, as
FreeBSD's termcap takes it first, else the height the terminal holds,
else `unknown`.
""".
-spec rows(ctx()) -> pos_integer() | unknown.
rows(Ctx) ->
    terminal_size(Ctx, <<"LINES">>, rows).

terminal_size(Ctx, Variable, Reported) ->
    case env(Ctx, Variable) of
        [Text] when byte_size(Text) =< 9 ->
            case string:to_integer(Text) of
                {Size, <<>>} when Size > 0 -> Size;
                _ -> reported(Ctx, Reported)
            end;
        _ ->
            reported(Ctx, Reported)
    end.

%% The size the session's terminal holds (the context's size, which the terminal gives
%% an interactive shell), when a standard stream is the terminal: neither a stream nor
%% the group leader is asked, so a leader that never answers holds nothing up. A context
%% without it, a test terminal's or a command domain's, has none.
reported(Ctx, Side) ->
    Tty = lists:any(fun(Stream) -> isatty(Ctx, Stream) end, [stdin, stdout, stderr]),
    case Ctx of
        #{size := Size} when Tty ->
            case {Size(), Side} of
                {{Rows, _Columns}, rows} -> Rows;
                {{_Rows, Columns}, columns} -> Columns;
                {unknown, _} -> unknown
            end;
        _ ->
            unknown
    end.

-doc """
Asks for Events, and for no others, for the calling process alone: a
process it spawns asks for its own. The list replaces the one asked for
before, and `[]` asks for none.
""".
-spec catch_events([event()]) -> ok.
catch_events(Events) when is_list(Events) ->
    true = lists:all(fun(Event) -> Event =:= info orelse Event =:= winch end, Events),
    _ = put(?EVENTS_KEY, lists:usort(Events)),
    ok.

-doc """
Takes every `{erx_cmd, Event}` that waits for the calling process, without
waiting, and says whether there was one, so a burst of events reads as one,
as a pending signal does.
""".
-spec requested(event()) -> boolean().
requested(Event) when Event =:= info; Event =:= winch ->
    requested(Event, false).

requested(Event, Seen) ->
    receive
        {erx_cmd, Event} -> requested(Event, true)
    after 0 -> Seen
    end.

-doc """
Whether Pid has asked for Event, for the shell that delivers it. A process
that has ended has not.
""".
-spec asked_for(pid(), event()) -> boolean().
asked_for(Pid, Event) ->
    case process_info(Pid, {dictionary, ?EVENTS_KEY}) of
        {{dictionary, ?EVENTS_KEY}, Events} when is_list(Events) -> lists:member(Event, Events);
        _ -> false
    end.

-doc """
Stops the command's own job, as a program raises `SIGTSTP`, and returns
once the job is continued by `fg` or `bg` (docs/design-shell.md, "Job
control"). With no job table to ask, as in a script, it fails with
`enotsup`.
""".
-spec stop(ctx()) -> ok | {error, enotsup}.
stop(#{job_control := Shell}) -> erx_shell:stop_own(Shell);
stop(#{}) -> {error, enotsup}.

-doc """
The command's context with an open of the session's terminal as its
standard input, every other entry kept, as a program opens /dev/tty: a
command whose standard input is a pipe or a file takes keys through the
context this returns (docs/design-shell.md, "Interfaces"). The open is the
job's, made at its first terminal call as standard input's is, so a
background job's read through it waits for `fg` and its `tcsetattr` stops
the job. Where the session has no terminal to give, in a script run as a
program, an SSH job, a command domain and the system shell, it is `enxio`.
""".
-spec open_tty(ctx()) -> {ok, ctx()} | {error, enxio}.
open_tty(#{tty := Relay} = Ctx) -> {ok, Ctx#{stdin := {terminal, Relay}}};
open_tty(#{}) -> {error, enxio}.

-doc """
`tcgetattr`, `{tcsetattr, Termios}`, `{tcsaflush, Termios}` (`tcsetattr`
with TCSAFLUSH: the input held is dropped, then `Termios` is set),
`{tcflush, Queue}` or `winsize` on the terminal that is standard input (docs/design-shell.md, "Interfaces"), as a program's
handler asks them for a program: the terminal's `termios`, which
`erx_tty:set/2` checks whole when it is set, or the size the master last
reported. A command that reads with echo off sets and restores with
`tcsaflush`, as FreeBSD's readpassphrase(3) does, so nothing typed
unseen outlives its read. A `tcsetattr`, `tcsaflush` or `tcflush` from a job that does not hold the terminal stops
the job with stop/1, as `SIGTTOU` stops a background process group, and
is made once `fg` brings the job back. Any other standard input, and
every call where the terminal is the console's own, answers `enotty`.
""".
-spec tty(ctx(), tcgetattr | {tcsetattr, erx_tty:termios()} | {tcsaflush, erx_tty:termios()}
               | {tcflush, tciflush | tcoflush | tcioflush} | winsize) ->
          {ok, erx_tty:termios()} | ok | {ok, {pos_integer(), pos_integer()}}
          | {error, enotty | einval}.
tty(Ctx, Request) ->
    case terminal(Ctx) of
        {ok, Open} -> tty_request(Ctx, Open, Request);
        none -> {error, enotty}
    end.

tty_request(Ctx, Open, Request) ->
    case erx_session_relay:tty(Open, Request) of
        {background, _Orphaned} ->
            case stop(Ctx) of
                ok -> tty_request(Ctx, Open, Request);
                {error, enotsup} -> fail(enotsup)
            end;
        Answer ->
            Answer
    end.

-doc """
Arms one ready report of the terminal that is standard input and returns
at once with its open, `Open`. The report, `{ready, Open, [{read, 4096}],
N}`, arrives as a message the caller's own `receive` matches, among its
other events, and goes whole to read/2.
""".
-spec watch(ctx()) -> {ok, erx_session_relay:open()} | {error, enotty}.
watch(Ctx) ->
    case terminal(Ctx) of
        {ok, Open} ->
            ok = erx_session_relay:watch(Open, {read, ?TTY_READ}),
            {ok, Open};
        none ->
            {error, enotty}
    end.

-doc """
One read of the terminal on the ready report watch/1 armed, which never
waits: the bytes, `eof`, or `<<>>` when another reader of the job took
the bytes, a signal came since the report, or a timed read ended with
nothing. The caller arms the next report with watch/1.
""".
-spec read(ctx(), {ready, erx_session_relay:open(), [{read, 4096}], integer()}) -> binary() | eof.
read(Ctx, {ready, Open, [{read, ?TTY_READ}], N}) ->
    case terminal(Ctx) of
        {ok, Open} ->
            case read_ready(Open, N) of
                eagain -> <<>>;
                Read -> Read
            end;
        _NotThisOpen ->
            fail(ebadf)
    end.

%% The calling process's open of the terminal that is standard input, made
%% for reading at its first terminal call under its job's tag, the group
%% leader the job's processes share, and kept in its dictionary; the relay
%% closes it when the process ends. `none` for any other standard input.
terminal(#{stdin := {terminal, Relay}}) ->
    case get(?OPEN_KEY) of
        {Relay, Open} ->
            {ok, Open};
        _None ->
            {ok, Open} = erx_session_relay:open_reader(Relay, group_leader()),
            put(?OPEN_KEY, {Relay, Open}),
            {ok, Open}
    end;
terminal(#{}) ->
    none.

%% The one read on a report numbered N, after a scheduler pick, so a
%% process that a signal has ended exits before it takes a byte
%% (docs/design-shell.md, "The terminal relay's protocol"). The bytes are the
%% caller's alone: no answer reaches an error term.
read_ready(Open, N) ->
    erlang:yield(),
    case erx_session_relay:read(Open, ?TTY_READ, N) of
        {ok, Bytes} -> Bytes;
        eof -> eof;
        eagain -> eagain;
        {error, Reason} -> fail(Reason)
    end.

-doc "The facet of that name in the context, or `{error, no_facet}`.".
-spec facet(ctx(), atom()) -> {ok, term()} | {error, no_facet}.
facet(#{facets := Facets}, Name) ->
    case maps:find(Name, Facets) of
        {ok, Facet} -> {ok, Facet};
        error -> {error, no_facet}
    end.

-doc """
An argument's path made absolute against the working directory, with `.`
and `..` taken away by their names, as the namespace resolves them.
""".
-spec path(ctx() | binary(), binary()) -> binary().
path(#{cwd := Cwd}, Arg) -> path(Cwd, Arg);
path(Cwd, <<"/", _/binary>> = Arg) when is_binary(Cwd) -> normal(Arg);
path(Cwd, Arg) when is_binary(Cwd) -> normal(<<Cwd/binary, "/", Arg/binary>>).

normal(Path) ->
    Names = lists:foldl(fun(<<>>, Acc) -> Acc;
                           (<<".">>, Acc) -> Acc;
                           (<<"..">>, [_ | Acc]) -> Acc;
                           (<<"..">>, []) -> [];
                           (Name, Acc) -> [Name | Acc]
                        end, [], binary:split(Path, <<"/">>, [global])),
    iolist_to_binary([[$/, Name] || Name <- lists:reverse(Names)] ++ [<<"/">> || Names =:= []]).

-doc "The working directory.".
-spec cwd(ctx()) -> binary().
cwd(#{cwd := Cwd}) -> Cwd.

-doc "A variable of the environment, `[]` when it is not set.".
-spec env(ctx(), binary()) -> [binary()].
env(#{env := Env}, Name) -> maps:get(Name, Env, []).

-doc """
Splits leading flags off the arguments, as getopt(3) does: each `-xyz`
gives its letters, which must be among Allowed; a letter followed by `:`
in Allowed takes an argument, the rest of its word or else the next
word, and is answered as `{Letter, Argument}`; `--` ends the flags; `-`
alone is an argument. Answers the flags in order and the arguments after
them.
""".
-spec getopt([binary()], string()) ->
          {ok, [char() | {char(), binary()}], [binary()]} | {error, usage}.
getopt(Args, Allowed) -> getopt(Args, Allowed, []).

getopt([<<"--">> | Rest], _Allowed, Flags) ->
    {ok, lists:reverse(Flags), Rest};
getopt([<<"-", Letters/binary>> | Rest], Allowed, Flags) when Letters =/= <<>> ->
    letters(Letters, Rest, Allowed, Flags);
getopt(Rest, _Allowed, Flags) ->
    {ok, lists:reverse(Flags), Rest}.

letters(<<>>, Rest, Allowed, Flags) ->
    getopt(Rest, Allowed, Flags);
letters(<<C, More/binary>>, Rest, Allowed, Flags) ->
    case lists:dropwhile(fun(A) -> A =/= C end, Allowed) of
        [C, $: | _] when More =/= <<>> -> getopt(Rest, Allowed, [{C, More} | Flags]);
        [C, $: | _] when Rest =/= [] -> getopt(tl(Rest), Allowed, [{C, hd(Rest)} | Flags]);
        [C, $: | _] -> {error, usage};
        [C | _] when C =/= $: -> letters(More, Rest, Allowed, [C | Flags]);
        _ -> {error, usage}
    end.

-doc "An error's text, as a command's status and in its diagnostics.".
-spec format_error(term()) -> binary().
format_error(line_too_long) -> <<"line too long">>;
format_error(eilseq) -> <<"illegal byte sequence">>;
format_error(no_facet) -> <<"no_facet">>;
format_error(Reason) when is_binary(Reason) -> Reason;
format_error(Reason) when is_atom(Reason) ->
    case file:format_error(Reason) of
        "unknown POSIX error" ++ _ -> atom_to_binary(Reason);
        Text -> unicode:characters_to_binary(Text)
    end;
format_error(Reason) ->
    unicode:characters_to_binary(io_lib:format("~0tp", [Reason])).

%%% Writes

put_bytes(_Stream, <<>>) -> ok;
put_bytes({pipe, Pipe}, Bytes) -> written(erx_shell_pipe:put(Pipe, Bytes));
put_bytes({dev, Device}, Bytes) -> written(file:write(Device, Bytes));
put_bytes({tty, Write}, Bytes) -> written(Write(Bytes));
put_bytes({terminal, _Relay}, _Bytes) -> fail(ebadf);
put_bytes(null, _Bytes) -> ok;
put_bytes(closed, _Bytes) -> fail(ebadf).

written(ok) -> ok;
written({error, Reason}) -> fail(Reason).

%% Ends the command with Reason as its status; the shell's runner catches
%% it around run/2.
fail(Reason) -> throw({erx_cmd_stop, Reason}).

%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_prog_handler).
-moduledoc """
A program's handler (docs/design-programs.md, "The handler"): the Erlang
process that starts one native program with the descriptors its starter
names, owns the program's port, alone sends to the program, forwards the
program's notices to the pipe server, and tells the starter how the
program ended. erx_prog_handler_core decides everything; this process
performs each action in order and turns what happens outside it back
into events.

A session process starts a program with start/1 and gets the handler's
pid and a monitor of it. The spec is erx_program:start/1's, but for its descriptors, which
the starter names as it holds them (docs/design-pipes.md, "Inherited
ends"):

* `{N, {pipe, End}}`, a pipe end the starter holds, made with
  erx_pipe_srv. The handler asks the pipe server for an end of the same
  kind for the program, with the starter as the end's holder, and hands
  it to the program as descriptor `N`. The starter keeps its own end and
  closes it once start/1 returns, as a UNIX parent closes after a fork.
* `{N, {buffer, Peer, Bytes}}`, a window's buffer of `Bytes` in the pixel
  area of the display domain `Peer`. The handler allocates the range and
  lends it to the program, which finds it mapped as descriptor `N`
  (docs/design-display.md, "The pixel area"). The range belongs to the
  handler, so it rejoins the free list only after the program's mapping
  is gone. start/1 answers the range's offset, which the starter names in
  the window's presents.

The spec names no `pid`, `ppid` or `pgid`: start/1 asks the command
server (erx_command_srv) for the program's handler, and the server
assigns the program's process id, records it in the caller's job with
1, the server, as its parent and its job's group, and spawns the handler
outside every job (docs/design-programs.md, "The command server"). The
handler takes the three values from the server's table and waits for
its start, which start/1 sends with a key only it holds once it monitors
the handler; it exits if the caller ends first. Until the runtime's job tags exist, the caller's
job is its group leader, as the shell's jobs are (docs/track, "a job's
processes are found by group leader").

The spec's `window => Display`, in place of a buffer, starts the program
with a window of its own on the display whose grant this domain names
`Display`: the handler opens the window as its holder, starts a draw
connection on it and gives the program a `/dev` of its own, an
erx_session_export tree that serves the connection's `draw` and `ctl` and
relays the window's `kbd`, `mouse`, `wctl`, `label` and the display's
`clipboard` (docs/design-files.md, "A program's window"). All three end
when the handler does. erx_session_export:start_window/1 makes them, so
this module, which the display domain's release ships, names none of the
window library's modules; its one client name is the pixel allocator's,
erx_pixels, G9's one exception (docs/design-display.md, G9).

A program started with neither a window nor a buffer gets the same window at
its first open of `/dev/draw` (docs/design-programs.md, "The handler";
erx_prog_handler_core): on the display its `display` variable names, or the
session's only display (erx_session_export:displays/0). No display refuses the
open with `enodev` and the program runs on; a window that fails once its
opening began ends the handler `{shutdown, {window, Errno}}`, and the program
with it.

start/1 waits 30 seconds for the handler's answer; start/2, the tests'
seam, takes the wait in milliseconds. Past it, the start kills the
handler and answers `{error, timeout}`: a handler stuck in a call to the
pixel allocator or the pipe server would hold the range, the lease, the
holder entry and the hand-offs until that call answers, and its end
gives each of them back through its owner, as each owner sees the exit.
A kill takes effect only between the handler's calls of a driver or a
NIF, so the answer can come that much later.

start/1 answers a monitor of the handler with it, made before the handler
could end, and the monitor's `'DOWN'` is the starter's one report of the
program's end (docs/design-programs.md, "The handler"). Once the program
has ended the handler exits `{shutdown, {program_exit, Status}}`, `Status`
read by erx_prog:status/1: `{exited, N}` or `{signaled, Signal}`;
`shutdown` marks that end as an ordinary one, as OTP reads an exit reason. Any other reason
is the handler's own end, and the program ended with it: a crash closes
the program's port, which kills the program, and a port the driver closes
with no status, when a record of the program's end may be lost, ends the
handler `program_lost`, since it read no status. stop/1 stops the
program, which then ends signaled `sigkill`; the starter's exit stops it
too, so no program outlives the session process that started it.

The handler monitors the pipe server and, when it goes, sends the program
`pipe_server_lost` (docs/design-pipes.md, "The pipe server").

The handler serves the program's file requests over its starter's
namespace, the runtime's mounts (prim_file:erx_mounts/0) as they stand at
the start, narrowed by the spec's `within`: absent, the whole table; or
a list of `{Path, Rights}`, each an absolute path the program reaches
with `Rights`, `ro` or the starter's own there, and nothing else
(docs/design-files.md, "Narrowing for a program"). A relative path
resolves from the spec's `cwd`. Each open is an open-file description,
an erx_file_description process the handler is linked with, and the bytes of a
read or a write cross the program's data area through the program
driver (erx_program:data_read/3 and data_write/3).
""".

-export([start/1, start/2, stop/1, serve/1, executable/1]).

%% How long start/1 waits for the handler's answer.
-define(START_MS, 30000).

-record(h, {core :: erx_prog_handler_core:core(),
            starter :: pid(),
            spec :: map(),
            port :: port() | undefined,
            %% The monitor of the port, whose close ends the handler.
            closed :: reference() | undefined,
            %% The starter, until it has start/1's answer.
            reply :: pid() | undefined,
            %% The holder of the ends the starter hands on: the starter itself,
            %% a session process, or the program whose handler it is.
            holder :: {process, pid()} | {program, pos_integer()},
            pipes :: reference() | undefined,
            %% The path call's process kept for the next path call, while it
            %% waits on none (docs/design-programs.md, "The handler").
            path_caller = none :: pid() | none}).

-doc """
Starts the program `Spec` names, as described above, with the caller as
its starter: `{ok, Handler, Monitor, Offsets}`, `Monitor` the caller's
monitor of the handler, whose `'DOWN'` reports the program's end, and
`Offsets` each buffer's `{N, Offset}`; or `{error, Errno}`, with no
monitor left: `einval` for a spec the program's start refuses, one that
names a `pid`, `ppid`, `pgid`, `table` or `holder`, which only a
program's handler gives its child's start, a `uid`, which the handler
takes from the session's identity alone, or a descriptor of another form,
`enotsup` in a domain that runs no command server, `eagain` once the
server has given every process id, `ebadf` for a pipe end the caller
does not hold, `emfile`
beyond a pipe's read ends, `enfile` at the session's pipes quota,
`enodev` for a buffer in a domain where no pixel allocator runs,
`einval` for a buffer in an area the domain does not share with `Peer`,
`einval` for a window beside a buffer or for a table with no room for the
window's `/dev`, `eacces` for a window whose program's table holds an entry
at `/dev` itself that cannot write, `enodev` for a window in a domain without the display
client or with no grant of the display, the display's or the connection's
errno for a window they refuse, `eio` for a `/dev` tree that does not start,
`enomem` (for a pipe server that is gone too), `eio` when the handler
crashed, `e2big` for strings past the startup message's bound, for an
image that is an absolute path (an executable file) `enoent` for no file
there, `eacces` for anything but a file on an `rx` entry or for a path
through a symbolic link, the resolution's own error for a path it cannot
read, and `enotsup` for a file it names, which no start yet runs
(erx_prog_handler_core:resolve_image/3), the
start's own refusal (erx_program:start/1), or `timeout` when the handler
has not answered within 30 seconds.
Nothing the start reserved survives an error.
""".
-spec start(map()) -> {ok, pid(), reference(), [{0..1023, non_neg_integer()}]} | {error, atom()}.
start(Spec) ->
    start(Spec, ?START_MS).

-doc "start/1 with a wait of `Timeout` milliseconds for the handler's answer.".
-spec start(map(), timeout()) -> {ok, pid(), reference(), [{0..1023, non_neg_integer()}]} | {error, atom()}.
start(Spec, Timeout) when is_map(Spec), not is_map_key(pid, Spec), not is_map_key(ppid, Spec),
                          not is_map_key(pgid, Spec), not is_map_key(table, Spec),
                          not is_map_key(holder, Spec), not is_map_key(uid, Spec),
                          Timeout =:= infinity orelse is_integer(Timeout) andalso Timeout >= 0 ->
    %% An open handed on names a description that only a program's handler
    %% holds and shares with its child (erx_prog_handler_core:starter_fd/0),
    %% and a core open a label that only a program's handler reads, from its
    %% program's port.
    case [Fd || {_, Descriptor} = Fd <- maps:get(fds, Spec, []), starter_only(Descriptor)] of
        [] ->
            Key = make_ref(),
            case erx_command_srv:handler({process, group_leader()}, Key) of
                {ok, Handler, _Pid} -> started(Handler, Key, Spec, Timeout);
                {error, _} = Refused -> Refused
            end;
        [_ | _] ->
            {error, einval}
    end;
start(_Spec, _Timeout) ->
    {error, einval}.

%% A descriptor only a program's handler names in its child's start: an open of
%% its own, or a core open of its program's image, with or without the label.
starter_only({open, {_, _, _}}) -> true;
starter_only({core_share, _}) -> true;
starter_only({core_share, _, _}) -> true;
starter_only(_) -> false.

%% The handler's answer to the start, which is sent only once the handler
%% is monitored. The handler does nothing but wait for its start until it
%% has it, so the monitor holds from before the handler can end, and its
%% 'DOWN', the program's end, always comes.
started(Handler, Key, Spec, Timeout) ->
    Watch = monitor(process, Handler),
    Handler ! {start, Key, Spec},
    receive
        {erx_prog_started, Handler, {ok, Offsets}} ->
            {ok, Handler, Watch, Offsets};
        {erx_prog_started, Handler, {error, _} = Refused} ->
            demonitor(Watch, [flush]),
            Refused;
        {'DOWN', Watch, process, Handler, _} ->
            %% The handler crashed, a fault of the session's own code; its
            %% hand-offs, lease and holder entry went with it.
            {error, eio}
    after Timeout ->
        %% Killed, the handler frees nothing itself: what it reserved goes
        %% back to each owner, once, at its exit. Every message it sent
        %% arrives before its 'DOWN', so an answer that crossed the kill is
        %% taken out of the mailbox here.
        exit(Handler, kill),
        receive {'DOWN', Watch, process, Handler, _} -> ok end,
        receive {erx_prog_started, Handler, _} -> ok after 0 -> ok end,
        {error, timeout}
    end.

-doc """
Whether a file whose mode, as its server gives it, is `Mode` has an
execute bit, any of the three: the file's half of the rule start/1's
image check and `access(2)` follow; the other half is the entry the file
is found through, which must allow execution. A mode the server does not
give, `undefined`, has none. The predicate is erx_file_remote's,
preloaded for prim_file; this is its face in the SDK.
""".
-spec executable(non_neg_integer() | undefined) -> boolean().
executable(Mode) ->
    erx_file_remote:executable(Mode).

-doc """
Stops the program the handler serves, when its starter calls it; its end
follows as the `'DOWN'` of the starter's monitor. A call by any other
process does nothing.
""".
-spec stop(pid()) -> ok.
stop(Handler) when is_pid(Handler) ->
    Handler ! {erx_prog_stop, self()},
    ok.

-doc """
A program's handler as the command server spawns it, from the server's
`Init` (erx_command_core:init()): it waits for `{start, Key, Spec}`,
`Key` the reference Init names, which only the starter that asked for
the handler holds, so no other process can start it, and builds the
program from `Spec` with the process id, parent and group of `Init`; it
exits if the starter ends first.
""".
-spec serve(erx_command_core:init()) -> ok.
serve(#{starter := Starter, key := Key} = Init) ->
    Watch = monitor(process, Starter),
    receive
        {start, Key, Spec} when is_map(Spec) ->
            %% What the handler alone gives the start, over anything the spec names.
            Given = maps:merge(maps:with([pid, ppid, pgid], Init), uid()),
            init(Starter, maps:merge(Spec, Given));
        {'DOWN', Watch, process, Starter, _} ->
            ok
    end.

%% The session principal's number as the startup message's uid, which the
%% program's getuid, geteuid, getgid and getegid answer (docs/design-programs.md,
%% "Users and files"). Only a session starts programs: a domain that is not one
%% has no uid, and its program's start, missing it, is refused, never made as 0.
uid() ->
    case erx_identity:session() of
        {ok, #{number := Number}} -> #{uid => Number};
        none -> #{}
    end.

%% serve/1's monitor of the starter stays, and the loop reads its 'DOWN'
%% as a stop.
init(Starter, #{pid := Pid} = Spec) ->
    %% A program's child takes its starter's narrowed table, whole; a session
    %% process's program the runtime's mounts.
    Files = (maps:merge(maps:with([window, image, spawn], Spec), display_variable(Spec)))#{
              table => maps:get(table, Spec, erx_file_description:table()),
              within => maps:get(within, Spec, all),
              cwd => maps:get(cwd, Spec, undefined),
              slots => erx_program:slots(Spec)},
    case erx_prog_handler_core:new(Pid, maps:get(fds, Spec, []), Files) of
        {ok, Core, Actions} ->
            H = #h{core = Core, starter = Starter,
                   spec = maps:without([fds, within, window, table, holder], Spec),
                   reply = Starter, pipes = watch_pipes(),
                   holder = maps:get(holder, Spec, {process, Starter})},
            loop(perform(Actions, H));
        {error, _} = Refused ->
            Starter ! {erx_prog_started, self(), Refused},
            ok
    end.

%% Once the core has ended, the handler exits with the core's reason, which it
%% first logs when it is neither `normal` nor the program's exit: the starter then
%% tells no status, and the log says why. A carried record it still holds is
%% answered EIO by the file core at the handler's end, however it ends
%% (docs/design-file-requests.md, "Waiting").
loop(#h{core = Core, port = Port, closed = Closed, starter = Starter, spec = #{pid := Pid}, pipes = Pipes} = H) ->
    case erx_prog_handler_core:phase(Core) of
        {ended, Reason} ->
            ok = log_end(Pid, Reason),
            exit(Reason);
        _ ->
            Event = next_event(Port, Closed, Starter, Pid, Pipes),
            loop(watched(Event, event(Event, H)))
    end.

%% The next message for the handler, as the core's event.
next_event(Port, Closed, Starter, Pid, Pipes) ->
    receive
        {erx_channel, Port, Frame} -> {frame, Frame};
        {erx_channel_room, Port} -> room;
        {Port, {exit_status, Status}} -> {exit_status, Status};
        %% After the port's exit status, which it sends first, if any.
        {'DOWN', Closed, port, Port, _} -> port_closed;
        {pipe_report, Pid, Report} -> {report, Report};
        {erx_prog_stop, Starter} -> stop;
        {'DOWN', _, process, Starter, _} -> stop;
        {'DOWN', Pipes, process, _, _} -> pipes_lost;
        %% A child's end, which its handler's exit tells, and its handler's
        %% answer to its start; the core knows the handlers of the program's
        %% children and no other.
        {'DOWN', _, process, Child, Reason} -> {child_down, Child, Reason};
        {erx_prog_started, Child, Answer} -> {child_started, Child, Answer};
        %% The command server's or a parent's handler's, for a kill, and the
        %% session's, 1, for the program's job.
        {erx_signal, Signal, Sender} -> {signal, Signal, Sender};
        {erx_job, {signal, Signal}} -> {signal, Signal, 1};
        {erx_file_opened, Slot, Result} -> {file_opened, Slot, Result};
        {erx_file_done, Slot, Result} -> {file_done, Slot, Result};
        {erx_file_record, Port, Entry, Generation, Bytes} -> {file_record, {Entry, Generation}, Bytes};
        {erx_path_done, Caller, Slot, Result} -> {path_done, Caller, {file_done, Slot, Result}};
        %% Nothing else is for the handler; it must not pile up.
        _Other -> ignored
    end.

%% After the pipe server's loss, a monitor of its restart, if it is up.
watched(pipes_lost, H) -> H#h{pipes = watch_pipes()};
watched(_Event, H) -> H.

%% One event's step and its actions; a path call's answer first frees its
%% process.
event({path_done, Caller, Done}, H) ->
    event(Done, kept(Caller, H));
event(Event, #h{core = Core} = H) ->
    {Core1, Actions} = erx_prog_handler_core:step(Core, Event),
    perform(Actions, H#h{core = Core1}).

%% Performs the actions in order; an action whose result the core needs
%% steps the core with it at once, and the actions that step gives run
%% before the rest.
perform([], H) ->
    H;
perform([Action | Rest], H) ->
    case act(Action, H) of
        {event, Event, H1} -> perform(Rest, event(Event, H1));
        H1 -> perform(Rest, H1)
    end.

%% The place each of Bases holds in the core, read through Port: {ok, #{Base => Place}},
%% or the first refusal.
places(Port, Bases) ->
    lists:foldl(fun(Base, {ok, Read}) ->
                        case erx_program:place(Port, Base) of
                            {ok, Place} -> {ok, Read#{Base => Place}};
                            {error, _} = Refused -> Refused
                        end;
                   (_Base, Refused) -> Refused
                end, {ok, #{}}, Bases).

act({resolve, Program, Image}, H) ->
    {event, {resolved, image(Image, erx_facets:program_table(Program))}, H};
act(holder, #h{spec = #{pid := Pid}} = H) ->
    {event, {holder, erx_pipe_nif:program_holder(Pid)}, H};
act({inherit, End}, #h{holder = Holder, spec = #{pid := Pid}} = H) ->
    Result = try erx_pipe_srv:forward(inherit(Holder, End, Pid))
             catch exit:_ -> {error, enomem}
             end,
    case Result of
        {ok, {pipe_hand, _, _} = Hand} -> {event, {reserved, Hand}, H};
        {error, Errno} when is_atom(Errno) -> {event, {refused, Errno}, H}
    end;
act({lend, Peer, Bytes}, H) ->
    {event, lend(Peer, Bytes), H};
act({window, Display}, H) ->
    {event, window(Display), H};
act({first_window, Named}, H) ->
    {event, {first_window, first_window(Named)}, H};
act({start, Fds}, #h{core = C, spec = Spec} = H) ->
    %% A spec of the wrong shape is the starter's, refused as einval.
    Started = try erx_program:start(maps:merge(Spec#{fds => Fds}, erx_prog_handler_core:file_start(C, export())))
              catch error:badarg -> {error, einval}
              end,
    case Started of
        {error, Errno} -> {event, {refused, Errno}, H};
        Port -> {event, started, H#h{port = Port, closed = erlang:monitor(port, Port)}}
    end;
act({answer, Answer}, #h{reply = To} = H) ->
    To ! {erx_prog_started, self(), Answer},
    H#h{reply = undefined};
%% An open the handler resolved onto /tmp, installed in the program's own table of the
%% core; a port that has closed answers ebadf, as the program's end does every open.
act({open_core, Slot, Case, Point, Below, Flags, Mode}, #h{port = Port} = H) ->
    Answer = driver(Port, fun() -> erx_program:open_core(Port, Point, Below, Flags, Mode) end, {error, ebadf}),
    {event, {core_opened, Slot, Case, Answer}, H};
%% The program's working directory, which the core alone keeps, read for a path
%% that starts there; and a chdir's place set there before the chdir answers. A
%% port that has closed answers ebadf, as the program's end does every call.
act({place, Slot, Bases}, #h{port = Port} = H) ->
    {event, {placed, Slot, driver(Port, fun() -> places(Port, Bases) end, {error, ebadf})}, H};
act({set_cwd, Slot, Place, Text}, #h{port = Port} = H) ->
    Answer = driver(Port, fun() -> erx_program:set_cwd(Port, Place) end, {error, ebadf}),
    {event, {cwd_set, Slot, Text, Answer}, H};
%% The window's table joined with the session's export as it holds it now, the
%% program's whole table from here on. A table the driver refuses leaves the image
%% on its old one: the program's next resolution over it reaches no window's /dev,
%% which the handler still serves through the open it relays.
act({table, Table, Dev}, #h{port = Port} = H) ->
    Whole = erx_prog_handler_core:joined(Table, Dev, export()),
    _ = driver(Port, fun() -> erx_program:replace_table(Port, Whole) end, {error, einval}),
    H;
act({hand_drop, Number}, H) ->
    ok = erx_pipe_nif:hand_drop(Number),
    H;
act({unlend, Lease}, H) ->
    ok = erx_pixels:unlend(Lease),
    H;
act(holder_drop, #h{spec = #{pid := Pid}} = H) ->
    ok = erx_pipe_nif:holder_drop(Pid),
    H;
act({send, Frame}, #h{port = Port} = H) ->
    {event, {sent, driver(Port, fun() -> erx_program:send(Port, Frame) end, {error, einval})}, H};
act({install, Hand}, #h{port = Port} = H) ->
    case driver(Port, fun() -> erx_program:install(Port, Hand) end, {error, edead}) of
        {ok, Filled} -> {event, {installed, Filled}, H};
        {error, Errno} -> {event, {install_refused, Errno}, H}
    end;
act({make_pipe, Flags}, #h{spec = #{pid := Pid}} = H) ->
    %% A pipe server that is gone makes nothing, as when its objects cannot be made.
    Made = try erx_pipe_srv:forward({pipe, {program, Pid}, Flags})
           catch exit:_ -> {error, enomem}
           end,
    {event, {pipe_made, Made}, H};
act({install_end, Hand}, #h{port = Port} = H) ->
    case driver(Port, fun() -> erx_program:install(Port, Hand) end, {error, edead}) of
        {ok, Filled} -> {event, {end_installed, Filled}, H};
        {error, Errno} -> {event, {end_refused, Errno}, H}
    end;
act({forward, Notice}, H) ->
    %% A pipe server that is gone has forgotten the end; the handler's
    %% monitor tells the program.
    _ = try erx_pipe_srv:forward(Notice) catch exit:_ -> lost end,
    H;
act({spawn_resolve, Path, Program}, H) ->
    {event, {spawn_resolved, spawn_image(image(Path, walked(Program)))}, H};
act(reserve_child, #h{spec = #{pid := Pid}} = H) ->
    %% The key only this handler holds, which the child's handler takes its
    %% start with (erx_prog_handler:serve/1).
    Key = make_ref(),
    Reserved = case erx_command_srv:handler({program, Pid}, Key) of
                   {ok, Handler, Child} -> {ok, Handler, Child, Key};
                   {error, _} = Refused -> Refused
               end,
    {event, {child_reserved, Reserved}, H};
act({share, Description, Handler}, H) ->
    ok = erx_file_description:share(Description, Handler),
    H;
act({start_child, Handler, Key, Spec}, #h{port = Port} = H) ->
    %% Monitored before its start, so its end, the child's, always comes.
    _ = monitor(process, Handler),
    Handler ! {start, Key, labelled(Spec, Port)},
    H;
act({signal_child, Child, Signal, Sender}, H) ->
    %% The child's handler carries the kill out, as the command server's.
    Child ! {erx_signal, Signal, Sender},
    H;
act({end_program, Status}, #h{port = Port} = H) ->
    %% A program already ending refuses the stop; its exit status follows.
    _ = driver(Port, fun() -> erx_program:stop(Port, anchor, Status) end, {error, einval}),
    H;
act({open, Slot, Path, Flags, Mode, Program, Cwd}, H) ->
    _ = erx_file_description:open(Slot, Path, Flags, Mode, walked(Program), Cwd),
    H;
act({read, Description, Slot, Count}, H) ->
    ok = erx_file_description:read(Description, Slot, Count),
    H;
act({readdir, Description, Slot, Count}, H) ->
    ok = erx_file_description:readdir(Description, Slot, Count),
    H;
act({pread, Description, Slot, Offset, Count}, H) ->
    ok = erx_file_description:pread(Description, Slot, Offset, Count),
    H;
act({write, Description, Slot, Data, Count}, H) ->
    taken(H, Slot, Data, Count, fun(Bytes) -> erx_file_description:write(Description, Slot, Bytes) end);
act({pwrite, Description, Slot, Data, Offset, Count}, H) ->
    taken(H, Slot, Data, Count, fun(Bytes) -> erx_file_description:pwrite(Description, Slot, Offset, Bytes) end);
act({seek, Description, Slot, Offset, Whence}, H) ->
    ok = erx_file_description:seek(Description, Slot, Offset, Whence),
    H;
act({getattr, Description, Slot}, H) ->
    ok = erx_file_description:getattr(Description, Slot),
    H;
%% A carried record's reply goes to the file core by its tag, through no port, so it is
%% taken whether or not the program still runs: after the program's end the core
%% finishes the record with nothing written. Only the handler the record was handed
%% to answers it; the core drops a stale tag, a reply its record refuses, or one
%% from any other process, which changes nothing.
act({file_record_reply, Tag, Op, Reply}, H) ->
    _ = erx_file:reply(Tag, {Op, Reply}),
    H;
act({open_call, Description, Slot, Op}, H) ->
    ok = erx_file_description:open_call(Description, Slot, Op),
    H;
act({copy_in, Slot, Data, Bytes}, #h{port = Port} = H) ->
    Copied = driver(Port, fun() -> erx_program:data_write(Port, Data, Bytes) end, {error, edead}),
    {event, {file_copied, Slot, Copied}, H};
act({clunk, Description, Slot}, H) ->
    ok = erx_file_description:clunk(Description, Slot),
    H;
%% Every path call goes to a path call's process (path_call/5).
act({path_call, Slot, Call, Program, Cwd}, H) ->
    path_call(Slot, Call, walked(Program), Cwd, H).

path_call(Slot, Call, Table, Cwd, #h{path_caller = Kept} = H) ->
    Caller = case Kept of
                 none -> erx_file_description:path_caller();
                 Kept -> Kept
             end,
    ok = erx_file_description:path_call(Caller, Slot, Call, Table, Cwd),
    H#h{path_caller = none}.

%% A path call's process that has answered is kept for the next path call,
%% unless one is kept already, when it ends: one process takes a program's
%% path calls in turn, and a path call that finds it waiting on a server
%% takes one of its own, so none queues behind another (P3).
kept(Caller, #h{path_caller = none} = H) ->
    H#h{path_caller = Caller};
kept(Caller, H) ->
    ok = erx_file_description:path_caller_end(Caller),
    H.

%% A child's start with each core open the program hands on, {core_share, Number},
%% made {core_share, Label, Number}: Label the program's image's in the session's
%% file core, read from its own port and never from the request, so the child's
%% share names an open of this program's image and of no other. A port that has
%% closed gives no label, 0, which the child's start refuses einval; the program
%% has ended and its spawn's reply is lost.
labelled(#{fds := Fds} = Spec, Port) ->
    case [Fd || {_, {core_share, _}} = Fd <- Fds] of
        [] ->
            Spec;
        [_ | _] ->
            Label = case driver(Port, fun() -> erx_program:file_label(Port) end, {error, einval}) of
                        {ok, L} -> L;
                        {error, _} -> 0
                    end,
            Spec#{fds := [labelled_fd(Fd, Label) || Fd <- Fds]}
    end;
labelled(Spec, _Port) ->
    Spec.

labelled_fd({N, {core_share, Number}}, Label) -> {N, {core_share, Label, Number}};
labelled_fd(Fd, _Label) -> Fd.

%% A write's bytes, Count of them taken from data slot Data before the write
%% is queued by Write; a failed take answers the request's slot.
taken(#h{port = Port} = H, Slot, Data, Count, Write) ->
    case driver(Port, fun() -> erx_program:data_read(Port, Data, Count) end, {error, edead}) of
        {ok, Bytes} ->
            ok = Write(Bytes),
            H;
        {error, Errno} ->
            {event, {file_done, Slot, {error, Errno}}, H}
    end.

%% The image an absolute Path names through Table: a start's through the program's
%% table, each facet's mount read as the grant the registry holds now, as an open
%% reads it, with no display's facet (erx_facets:program_table/1); a spawn's through
%% the table an open of the spawning program walks (walked/1), so the session's /bin
%% stands at /bin.
image(Path, Table) ->
    Callbacks = #{walk => fun prim_file:erx_walk/2, info => fun prim_file:erx_walked_info/2},
    erx_prog_handler_core:resolve_image(Path, Table, Callbacks).

%% The pipe server's inherit of End for program Pid from Holder: a session
%% process names its end as it holds it, and a program its end's pipe and end
%% numbers as its table holds them (docs/design-pipes.md, "Inherited ends").
inherit({process, _} = Holder, End, Pid) -> {inherit, Holder, End, {program, Pid}};
inherit({program, _} = Holder, {Pipe, End}, Pid) -> {inherit, Holder, Pipe, End, {program, Pid}}.

%% What a spawn's resolved path names (docs/design-programs.md, "What a program
%% can start"): a name of the session's /bin, which its export tells apart
%% (erx_session_export:bin_image/2), or else an executable file; a refusal is
%% the resolution's own. A domain without the session's application has no /bin
%% of its own; only the undef of erx_session_export where it is not loaded says so.
spawn_image({ok, #{provider := Provider} = Entry, Names}) ->
    Bin = try erx_session_export:bin_image(Provider, Names)
          catch error:undef:Stack -> absent(erx_session_export, Stack, none)
          end,
    case Bin of
        none -> {file, Entry, Names};
        Image -> Image
    end;
spawn_image({error, _} = Refused) ->
    Refused.

%% A call of the program driver on the program's port, or Ended, the driver's
%% answer for a program that has ended, once the port is closed. The driver
%% sends the exit status and closes the port in one step, so a send, install
%% or stop taken from the mailbox ahead of that status meets a closed port,
%% where port_control/3 raises badarg; the status, already queued, or the
%% port's close then ends the handler. A badarg on an open port is the handler's bug and stays one.
driver(Port, Call, Ended) ->
    try
        Call()
    catch
        error:badarg:Stack ->
            case erlang:port_info(Port) of
                undefined -> Ended;
                _ -> erlang:raise(error, badarg, Stack)
            end
    end.

%% A window's buffer of Bytes in Peer's area, allocated and lent with the
%% handler as the range's owner and the lease's holder (docs/design-display.md,
%% "The pixel area"). The allocator is the display client's, in erx_win: in a
%% domain whose release lacks it, or where it is not running (alloc/2's none),
%% or with no area to Peer, the buffer is refused with enodev, as the domain has
%% no display to lend from. Of undefs, only that of erx_pixels where it is not
%% loaded means the same; any other undef is a fault of the code, raised again. A lend
%% refused after the alloc leaves the range allocated; the refusal ends the
%% handler, and the allocator frees an exited owner's ranges.
lend(Peer, Bytes) ->
    try erx_pixels:alloc(Peer, Bytes) of
        {ok, Offset} ->
            case erx_pixels:lend(Peer, Offset) of
                {ok, Lease, Pages} -> {reserved, {mem, Lease, Pages, Offset}};
                {error, Errno} -> {refused, Errno}
            end;
        {error, none} -> {refused, enodev};
        {error, Errno} -> {refused, Errno}
    catch
        error:undef:Stack -> absent(erx_pixels, Stack, {refused, enodev})
    end.

log_end(_Pid, normal) ->
    ok;
log_end(_Pid, {shutdown, {program_exit, _Status}}) ->
    ok;
log_end(Pid, Reason) ->
    logger:notice("erx_prog_handler: program ~b ended with no status: ~0P", [Pid, Reason, 8]).

%% The program's own /dev tree on a window of its own on Display, with the handler
%% as the one owner of the window, its draw connection and the tree
%% (erx_session_export:start_window/1). A domain without the session's application,
%% the display domain among them, or without the display client (start_window/1's
%% enodev) refuses with enodev. Only the undef of erx_session_export where it is not
%% loaded says so; any other undef is a fault of the code, raised again.
window(Display) ->
    try erx_session_export:start_window(Display) of
        {ok, DevGrant} -> {windowed, DevGrant};
        {error, Errno} -> {refused, Errno}
    catch
        error:undef:Stack -> absent(erx_session_export, Stack, {refused, enodev})
    end.

%% The window of a program's first open of /dev/draw, on the display Named
%% chooses among those the session holds (erx_prog_handler_core:display/2): enodev
%% for none, decided before anything opens, else the window's /dev tree as
%% window/1 opens it, or its refusal, which comes once the opening has begun.
first_window(Named) ->
    case erx_prog_handler_core:display(Named, displays()) of
        {ok, Display} ->
            case window(Display) of
                {windowed, DevGrant} -> {ok, DevGrant};
                {refused, Errno} -> {failed, Errno}
            end;
        {error, enodev} = Refused ->
            Refused
    end.

%% The table an open or a path call of the program walks: its own as the registry
%% stands now, with no display's facet (erx_facets:program_table/1), joined with the
%% session's export as the session holds it now (erx_prog_handler_core:joined/3), so
%% a facet re-granted or an export restarted serves the next resolution.
walked({program, Program, Dev}) ->
    erx_prog_handler_core:joined(erx_facets:program_table(Program), Dev, export()).

%% The handles of the session's grants of its shared export, the rw grant's for /dev and /etc
%% (erx_session_export:shared/0) and the rx grant's for /bin (bin_grant/0), each none in a
%% domain without the session's application. Only the undef of erx_session_export
%% where it is not loaded says so.
export() ->
    try #{dev => erx_session_export:shared(), bin => erx_session_export:bin_grant()}
    catch
        error:undef:Stack -> absent(erx_session_export, Stack, #{dev => none, bin => none})
    end.

%% The displays the session holds (erx_session_export:displays/0), none in a domain
%% without the session's application. Only the undef of erx_session_export where it
%% is not loaded says so; any other undef is a fault of the code, raised again.
displays() ->
    try erx_session_export:displays()
    catch
        error:undef:Stack -> absent(erx_session_export, Stack, [])
    end.

%% Returns Answer when the undef raised with Stack is a call of Module where Module
%% is not loaded, as in a domain whose code path lacks it; otherwise raises the undef
%% again, since any other undef is a fault of the code.
absent(Module, [{Module, _, _, _} | _] = Stack, Answer) ->
    case erlang:module_loaded(Module) of
        false -> Answer;
        true -> erlang:raise(error, undef, Stack)
    end;
absent(_Module, Stack, _Answer) ->
    erlang:raise(error, undef, Stack).

%% The program's display variable, as its spec's environment names it, if it does;
%% an empty one names none.
display_variable(#{env := Env}) when is_list(Env) ->
    case [Value || <<"display=", Value/binary>> <- Env, Value =/= <<>>] of
        [Value | _] -> #{display => Value};
        [] -> #{}
    end;
display_variable(_Spec) ->
    #{}.

%% A monitor of the pipe server, or none while it is between restarts.
watch_pipes() ->
    case whereis(erx_pipe_srv) of
        undefined -> undefined;
        Server -> monitor(process, Server)
    end.

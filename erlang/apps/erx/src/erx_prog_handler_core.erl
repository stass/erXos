%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_prog_handler_core).
-moduledoc """
The decisions of a program's handler (docs/design-programs.md, "The
handler"): one pure state machine, step/2, from an event to the next
state and the actions erx_prog_handler performs, in order.

A handler lives through four phases:

* **resolving**, step 4 of "Starting a program", for a start whose image
  is an absolute path, an executable file: the image is resolved through
  the starter's namespace (resolve_image/3) before the holder entry or
  any descriptor is reserved, so a refusal has nothing to undo, though
  the command server has already given the program its id and job row
  (docs/track). A file it resolves is refused
  `enotsup`, since the filler that opens it, the code object and the loader
  `erx_exec` are not built (docs/track). A release image, `bin/NAME`, starts
  reserving at once.
* **reserving**, steps 5 and 6: the program's holder entry, then each
  descriptor the starter named, one at a time in the order given (a
  pipe end as an `inherit` with the starter as the end's holder, a
  window's buffer as an allocation and a lease the handler holds), then,
  for a spec that names a window, the window, its draw connection and the program's own `/dev` tree as one `window`
  action, whose grant the core puts at `/dev` in the program's table
  (docs/design-files.md, "A program's window"), then the start itself.
  What the `window` action made needs no undo: it ends with the
  handler. Any refusal undoes everything
  reserved, without knowing how far the start went: every hand-off is
  dropped and the lease given back, both of which do nothing to what the
  start took (docs/design-pipes.md, "Hand-offs", Giving back), and the
  holder entry is let go, so the pipe server reads the program's gone.
* **running**: the handler alone sends to the program. Reports from the
  pipe server, and those that arrived while the program was being built,
  queue in arrival order behind the startup message; the head of the
  queue is sent, or for a hand-off installed first and then sent with the
  values the install gave. A send the driver answers `busy` stays at the
  head, owed, until the program frees room, so nothing newer passes it.
  The program's notices go to the pipe server as events naming the
  program. Its requests are answered on their own reply slots, each
  reply queued like a report, so it reaches the program after every
  frame queued before it (Requests, below).
* **ended**, `{ended, Reason}`, with the reason the handler exits with,
  so a handler that reaches the end cannot stay: `normal` for a refused
  start, once the refusal is answered; `{shutdown, {program_exit,
  Status}}` once the program's exit status reached the handler, `Status`
  as erx_prog:status/1 reads it, the reason its starter reads in the
  `'DOWN'` of its monitor; or `program_lost` for a port closed with no
  status, which tells no status the handler did not read.

A stop, asked by the starter or forced by its exit, stops the program's
anchor with `ERX_EXIT_SIGNAL + SIGKILL`, a stop by its session, and the
handler then waits for the exit status like any other end. So a session
process's programs never outlive it, as a program's children never
outlive their parent (docs/design-programs.md, "A program's end").

Every frame from the program passes the program protocol's grammar
(erx_prog_grammar:check_from_program/1) before anything reads it. The
driver delivers only records that decode, within the program's credit,
so at most one request is outstanding on each slot, but it does not judge
their form: a frame the grammar refuses stops the program with
`ERX_EXIT_SIGNAL + SIGSYS`, as the driver stops one for a malformed
record, and the handler carries on until the program's end.

**Requests** (docs/design-programs.md, "The program protocol"). A
`{kill, Target, Signal}` and a `{probe, Target}` reach the processes the
handler's policy lets the program reach: its own children, itself, and
the processes its `signal` right names. Its program holds no `signal`
right, so a program reaches itself and the children its record holds,
and every other target is `esrch`, whether or not it exists, so a kill
or a probe tells the program nothing of processes beyond its reach. A
probe of a target it reaches is `ok`. A kill with a stop or continue
signal, which belong to the session's job control, is `eperm`, but for
`sigtstp` the program sends itself. Otherwise a kill of itself with
`sigkill` stops the program as a stop does, and with any other signal
queues its `{signal, Signal, Pid}` report ahead of the `ok`, so the
program takes the signal before its kill returns. A kill of a running
child has the child's handler carry the signal out (`{signal_child,
Handler, Signal, Pid}`), and a kill of a child that has ended but not
been waited for answers `ok` and does nothing, as POSIX says of such a
process.

**A spawn** (docs/design-programs.md, "Starting a program"). Step 3
checks the request alone: the program's right to start commands, its
start's `spawn` (`eperm`), its children quota, a quarter of the
programs quota (`eagain`), and its descriptors (`ebadf` for an open it
does not hold, an end or open named twice, or a dup of none; `enotsup` for
a socketpair's ends, which a start does not carry yet). Step 4 resolves the path through the program's namespace
(`{spawn_resolve, Path, Program}`): a program of the boot image goes on,
an Erlang command is `enoexec`, since a program starts none, and an
executable file is `enotsup` until the filler reads it. Step 5 asks the
command server for the child's handler (`reserve_child`), enters the
child in the record, starting, and sends that handler the child's start
(`{start_child, Handler, Key, Spec}`), after it has each open's
description count that handler as the holder of one more open
(`{share, Description, Handler}`), all within the event of the
request, so the record holds the child before any other event. The
reply, `{ok, Pid}` or the start's refusal, follows the child's handler's
answer (`{child_started, Handler, Answer}`), so it precedes every report
about the child, and the child's handler, which monitors its starter,
undoes its own reservations on a refusal. A kill reaches a child while
it starts: its handler builds the program within the event of its start,
so the kill waits in its mailbox and meets the running program.

**The child record** (docs/design-programs.md, "The program record"). Each
child the program started is in the record from its reservation,
add_child/4, until the program has waited for its end: its handler, its
count of state changes and whether it has ended. The record holds at most
the principal's `children` quota of children alive or not yet waited for,
which add_child/4 is given, and a spawn past it is `eagain`. A child's
end, `{child_down, Handler, Reason}`, its handler's exit, counts one
more state change and queues `{exit, N, Pid, Status}` to the
program, `Status` the one erx_prog:status/1 gave the handler's
`{shutdown, {program_exit, Status}}`, or `{signaled, sigkill}` for any
other end of the handler, as a stop by the session reads. A `{waited, Pid, N}` naming the ended child's latest count takes
the child out of the record and its quota; one naming any other count,
a child that runs, or a process that is no child changes nothing. Each is
answered `ok`, so a program cannot lift its quota by naming a child that
runs, and a stale `waited` takes nothing. The event executor's `waited`
for a child `liberx` reaps itself is the same request ("Automatic
reaping").

**Signals for the program.** `{signal, Signal, Sender}` comes from the
command server for a kill, from the session for the program's job, or
from the parent's handler for the parent's kill. A `sigkill` stops the
program. A `sigstop` does nothing here: the session's job control
carries it out by pausing the job. Any other signal is queued as the
`{signal, Signal, Sender}` report, checked once against the grammar,
since its name and sender come from beyond the handler; one the grammar
refuses is dropped, so a session bug cannot end the program with
`SIGSYS`.

**Files** (docs/design-programs.md, "Descriptors and files"). The core
holds the program's namespace, narrowed from its starter's
(docs/design-files.md, "Narrowing for a program"), its open table, from each open to the open-file description that serves
it, and its pending file requests by reply slot. A request is relayed as
an action and its answer comes back as an event, so the handler goes on
taking the program's other frames, a kill included, while a file request
waits. An `lopen` or `lcreate` with a flag bit outside 9P2000.L's open
flags, or the access mode 3, is `einval`, and so is an `lcreate` with
`O_EXCL` and `O_DIRECTORY`; one past `ERX_PROG_FDS_MAX` opens, those
pending included, is `emfile`; otherwise it is resolved and opened over
the narrowed namespace alone, and its answer is a new open. An `lcreate`
with `O_DIRECTORY` creates nothing: it is resolved as an `lopen`, as
FreeBSD's `vn_open_cred` looks up `O_CREAT | O_DIRECTORY`.
A `read`, `pread`, `write`, `pwrite`, `seek`, `fsync`, `ftruncate`, `fchmod`,
`futimens` or `clunk` of an open not in
the table is `ebadf`, and a data slot past the program's slots is `einval`.
A `readdir` is a read of the directory's listing at the description's
position (erx_prog_listing), its packed entries copied as a read's bytes; a
`Count` below one entry of the largest shape is `einval`, so a page answered
empty is the directory's end.
A `pread` or `pwrite` names its own offset and a `seek` moves the
description's, which the description does through file:position/2. A
read's answer longer than the request's count is `eio` and is never copied; otherwise its
bytes are copied into the slot, and the copy's answer is the reply's. A `clunk` takes the open
out of the table at once, and its description closes after the requests
it holds. An `fsync`, an `ftruncate`, an `fchmod` or a `futimens` is relayed to the open's
description and answered with its answer. A path call, `mkdir`, `unlinkat`,
`renameat`, `stat`, `access`, `chmod`, `truncate`, `utimens` or `readlink`, holds no open: it is resolved
over the narrowed namespace from the working directory, as an open is, and answered
with the server's answer, a `stat` with the attributes the file's server gave and no
other (stat/1), `eoverflow` when one lies past what the protocol carries. A program's
`fstat` is a getattr record its image's file gate carries (file_record). An error
the protocol has no name for is `eio`.
Every path request names where its path starts: `cwd`, the working
directory, `{core, Index, Generation}`, a directory's open in the session's file
core, whose place the core holds and the port control `place` reads, or `{dir, Open}`,
a directory's open of the handler, whose place the open's answer gave, an open of a directory taking its kind from what it reached and not
from `O_DIRECTORY`. The path is resolved from that place over the program's
own table, never the table the directory was opened over, so a directory a
starter handed on reaches nothing its child's table does not
(design-file-requests.md, "Descriptions"). It retraces the place by
name rather than walking from the directory's node
(docs/track/files, programs_dir_open_resolves_by_name); an open not in
the table is `ebadf`, and a file's `enotdir`. A `readlink` answers the link's
text, `eio` for one the protocol cannot carry.

A `{pipe, Flags}` makes a pipe whose two ends the program holds
(docs/design-pipes.md, "Making a pipe"): the pipe server makes it, with
`Flags` as the program gave them, and answers each end as a hand-off; the
handler has the driver install the read end's, then the write end's, and
replies `{ok, Read, Write}` with the values the installs gave. A refusal
undoes what came before it: the pipe server's refusal is the reply, and an
install the driver refuses drops the hand-off not yet installed and tells
the pipe server that both ends are closed, so their objects close and the
quota is free again; the copies of an end installed before the refusal,
which the program is never told of, stay in its table until it ends
(docs/track). The reply is the pipe server's `enfile` (its quota, a count
limit) or `eio` (a refusal no budget or limit explains) as given, and
`enomem` for every other refusal: a full capability table refuses the
driver's pass, which stops the program, so `emfile` comes only from
`liberx`'s own descriptor table.

**A window at the first open of `/dev/draw`** (docs/design-programs.md,
"The handler"). A program started with neither a window nor a buffer gets
a window when it opens `/dev/draw` and its table resolves that open to the
shared `/dev`, which holds no `draw`. The open's path, read from the
working directory, is `/dev/draw` with no `..`, and on the way to `draw`
the table holds either no entry at or below `/dev`, or a facet at exactly
`/dev`, such as root's device catalogue. A facet serves no window, and
the window's `/dev` replaces it.

Any other entry at `/dev` takes the open, as it takes every name the
export does not serve: a windowed parent's own `/dev`, a grant mounted by
its handle, the release slice.

A table a window start would refuse refuses the open and keeps nothing
(refusal/2): `EINVAL` for an entry at or below one of the window's names
or no room for its `/dev` entry, and `EACCES` for a facet entry at `/dev`
that is not `rw`. Otherwise the action
`{first_window, Named}`, `Named` the program's `display` variable or
`none`, has the effect side choose the display (display/2) and open the
window as for `window => Display`. Its
answer comes back within the same step, so every frame the program sent
meanwhile waits in the handler's mailbox and then meets the new tree. A
display the session does not hold answers the open `ENODEV` and keeps
nothing, and a later open tries again. A window opened puts the program's
own `/dev` in its table and relays the open there; it is the one window,
since the table then resolves `/dev/draw` to that tree. A failure once the
opening began ends the handler `{shutdown, {window, Errno}}`, and the
program with it, so the window, its buffer, the connection and the tree go
back through their owner's end.

**The session's export at `/dev`** (docs/design-files.md, "Where the export
and a grant meet"). An open or a path call carries the program's table and
where the names of its `/dev` come from (program/0): the session's shared
export, `shared`, until the program's window is open, and its own `/dev`,
`own`, which window_dev/2 put in its table, from then on. The effect side
joins the table with the export as the session holds it at that resolution
(joined/3), so a restarted export serves the next open.

Every other event the core does not expect in its phase leaves the state
as it was and does nothing: the handler's mailbox is reached only by
session code and the program's own driver.
""".

-include("generated/erx_abi.hrl").
-include_lib("kernel/include/file.hrl").

%% The least Count a readdir takes: one packed entry of the largest shape.
-define(LISTING_PAGE_MIN, (?ERX_P9_DIRENT_FIXED + ?ERX_NAME_MAX)).

-export([new/3, step/2, add_child/4, phase/1, exported/0, exported/1, resolve_image/3, display/2, joined/3,
         file_start/2]).
-export_type([core/0, event/0, action/0, starter_fd/0, files/0, program/0, dev/0, export/0]).

%% A descriptor as the starter names it: a pipe end the starter holds, or a
%% window's buffer of Bytes in the area of the display domain Peer, which
%% the handler allocates and lends to the program (docs/design-display.md,
%% "The pixel area": a buffer mapped into a program belongs to its handler).
%% A program starter's descriptor may also be an open it hands on, which names
%% its description and what the open is (open/0), and which the program gets
%% as an open of its own on that description; another descriptor of the start,
%% `{dup, M}`; or none, `null`, which the start passes on as they are.
-type starter_fd() :: {0..1023, {pipe, term()} | {buffer, pos_integer(), pos_integer()}
                               | {open, open()} | core_share() | plain_fd()}.
-type plain_fd() :: {dup, 0..1023} | null.
%% A core open the starter's image holds, by its image's label and the open's number.
-type core_share() :: {core_share, pos_integer(), pos_integer()}.
%% A descriptor as erx_program:start/1 takes it.
-type program_fd() :: {0..1023, {pipe_hand, pos_integer(), term()} | {mem, pos_integer(), pos_integer()}
                               | {file, 0..65535, access()} | {dir, 0..65535} | core_share()
                               | plain_fd()}.

-type event() :: {resolved, {ok, erx_path:entry(), [erx_path:name()]} | {error, atom()}}
               | {holder, ok | {error, atom()}}
               | {reserved, {pipe_hand, pos_integer(), term()}}
               | {reserved, {mem, Lease :: pos_integer(), Pages :: pos_integer(), Offset :: non_neg_integer()}}
               | {windowed, DevGrant :: erx_fs:grant_handle()}
               | {refused, atom()}
               | started
               | {report, term()}
               | {frame, term()}
               | {sent, ok | busy | {error, atom()}}
               | {installed, term()}
               | {install_refused, atom()}
               | {pipe_made, {ok, hand(), hand()} | {error, atom()}}
               | {end_installed, term()}
               | {end_refused, atom()}
               | room
               | pipes_lost
               | stop
               | {signal, atom(), Sender :: pos_integer()}
               | {child_down, Handler :: pid(), Reason :: term()}
               | {spawn_resolved, spawn_image()}
               | {child_reserved, {ok, Handler :: pid(), pos_integer(), Key :: reference()} | {error, atom()}}
               | {child_started, Handler :: pid(), {ok, list()} | {error, atom()}}
               | {exit_status, integer()}
               | port_closed
               | {file_opened, slot(), {ok, description(), kind()} | {error, atom()}
                                       | {handed, erx_path:place(), [binary()], non_neg_integer(), none | non_neg_integer()}}
               | {core_opened, slot(), file_lopen | file_lcreate, {ok, {core, non_neg_integer(), pos_integer()}} | {error, atom()}}
               | {placed, slot(), {ok, #{read_base() => erx_path:place()}} | {error, atom()}}
               | {cwd_set, slot(), binary(), ok | {error, atom()}}
               | {file_done, slot() | {record, record_tag()}, {ok, binary()} | eof | ok | {error, atom()}}
               | {file_record, record_tag(), binary()}
               | {file_copied, slot(), ok | {error, atom()}}
               | {first_window, {ok, DevGrant :: erx_fs:grant_handle()} | {error, enodev} | {failed, atom()}}
               | ignored.

%% What the starter hands for the program's files: its namespace table
%% (prim_file:erx_mounts/0), the narrowing, `all` for the whole table or each
%% absolute path the program reaches with its rights there, the program's
%% working directory, its data area's slots, for a program with a window,
%% the display it is opened on, the name of the session's grant of it, the
%% program's image as the spec names it, which is resolved through the table when
%% it is an absolute path, and the program's `display` variable, when it has one.
-type files() :: #{table := erx_path:table(), within := all | [{binary(), erx_abi_enums:files_rights()}],
                   cwd := binary(), slots := 1..?ERX_PROG_DATA_SLOTS_MAX, window => atom(),
                   image => term(), display => binary(), spawn => boolean()}.
%% What a spawn's path names (spawn_image/3): a program of the boot image, an
%% Erlang command of /bin, an executable file, or the resolution's refusal.
-type spawn_image() :: {program, binary()} | {command, binary()}
                     | {file, erx_path:entry(), [erx_path:name()]} | {error, atom()}.
-type slot() :: non_neg_integer().
%% A record the image's file gate carried: its entry and generation in the file core.
-type record_tag() :: {non_neg_integer(), non_neg_integer()}.
%% An open-file description, a session process the effect side made.
-type description() :: pid().
%% An open of the program's table: the description it names, and what the
%% open is, as the startup message of a program it is handed on to names it
%% (docs/design-programs.md, "The startup message"): a directory for an open
%% the open reached, at the place it reached, else a file, with the access
%% its mode gives, which a
%% spawn hands on as it is, so a child's access is never wider than its
%% starter's.
-type open() :: {description(), kind(), access()}.
-type kind() :: file | {dir, erx_path:place()}.
%% A start whose place the core keeps: the working directory, or a directory's core open.
-type read_base() :: cwd | {core, non_neg_integer(), pos_integer()}.
-type access() :: read | write | read_write.
%% A pending file request: the reply case it answers, and for a read or a
%% write its count, and for a read the data slot its bytes go to.
%% A read's answer is copied into its data slot (copy), then answered with
%% the count copied (copied); a write's is answered with its count (count).
%% A request whose path starts at the working directory waits for the core's
%% (placing), then goes on as Then says.
-type pending() :: {open_reply, file_lopen | file_lcreate, access()} | file_clunk | local_seek | path_call()
                 | {placing, atom(), [{cwd | {dir, 0..65535} | read_base(), binary()}], fun((core(), [erx_path:place()]) -> {core(), [action()]})}
                 | {record, record_tag(), tuple(), non_neg_integer()}
                 | open_call()
                 | {copy, file_read | file_pread | file_readdir, pos_integer(), slot()}
                 | {copied, file_read | file_pread | file_readdir, non_neg_integer()}
                 | {count, file_write | file_pwrite, pos_integer()}.
-type path_call() :: file_mkdir | file_unlinkat | file_renameat | file_stat | file_access | file_chmod
                   | file_truncate | file_utimens | file_readlink | local_chdir.
-define(PATH_CALL(Case), (Case =:= file_mkdir orelse Case =:= file_unlinkat orelse Case =:= file_renameat
                         orelse Case =:= file_stat orelse Case =:= file_access orelse Case =:= file_chmod
                         orelse Case =:= file_truncate orelse Case =:= file_utimens orelse Case =:= file_readlink
                         orelse Case =:= local_chdir)).
%% A call on an open that its description answers ok or with an error.
-type open_call() :: file_fsync | file_ftruncate | file_fchmod | file_futimens.
-define(OPEN_CALL(Case), (Case =:= file_fsync orelse Case =:= file_ftruncate orelse Case =:= file_fchmod
                         orelse Case =:= file_futimens)).

%% Every action that carries a table a program's path resolves over carries it as
%% erx_facets:program(), which only erx_facets:program_table/1 reads; an open and
%% a path call of the program's own carry it in a program(), with where its /dev
%% names come from. A start's resolve names the table before the image: Dialyzer
%% widens the actions of three elements into one tuple, and the table keeps its
%% opaque type only where no action holds a tuple, as a getattr's record target is.
-type action() :: {resolve, erx_facets:program(), binary()}
                | holder
                | {inherit, term()}
                | {lend, pos_integer(), pos_integer()}
                | {window, atom()}
                | {first_window, none | binary()}
                | {open_core, slot(), file_lopen | file_lcreate, erx_path:place(), [binary()], non_neg_integer(), none | non_neg_integer()}
                | {place, slot(), [read_base()]}
                | {set_cwd, slot(), erx_path:place(), binary()}
                | {start, [program_fd()]}
                | {table, erx_ns:table(), dev()}
                | {answer, {ok, [{0..1023, non_neg_integer()}]} | {error, atom()}}
                | {hand_drop, pos_integer()}
                | {unlend, pos_integer()}
                | holder_drop
                | {send, term()}
                | {install, hand()}
                | {make_pipe, [cloexec | nonblock]}
                | {install_end, hand()}
                | {forward, tuple()}
                | {end_program, non_neg_integer()}
                | {signal_child, Handler :: pid(), atom(), Sender :: pos_integer()}
                | {spawn_resolve, binary(), program()}
                | reserve_child
                | {share, description(), Handler :: pid()}
                | {start_child, Handler :: pid(), Key :: reference(), map()}
                | {open, slot(), binary(), non_neg_integer(), none | non_neg_integer(),
                   program(), erx_path:place()}
                | {read, description(), slot(), pos_integer()}
                | {readdir, description(), slot(), pos_integer()}
                | {pread, description(), slot(), non_neg_integer(), pos_integer()}
                | {write, description(), slot(), slot(), pos_integer()}
                | {pwrite, description(), slot(), slot(), non_neg_integer(), pos_integer()}
                | {seek, description(), slot(), integer(), bof | cur | eof}
                | {getattr, description(), slot() | {record, record_tag()}}
                | {file_record_reply, record_tag(), non_neg_integer(), binary()}
                | {open_call, description(), slot(), erx_file_description:open_call()}
                | {copy_in, slot(), slot(), binary()}
                | {clunk, description(), slot()}
                | {path_call, slot(), erx_file_description:path_call(), program(), erx_path:place()}.

%% Where the names of a program's /dev come from: the session's shared export,
%% which joined/3 joins with the program's table at each resolution, or the
%% program's own /dev, a window's, which stands in its table at /dev.
-type dev() :: shared | own.
-doc "A program's table as an open, a path call or a spawn's resolve carries it, with where its /dev names
come from (joined/3). Tagged, so Dialyzer keeps it apart from the bare erx_facets:program() a start's
resolve carries.".
-type program() :: {program, erx_facets:program(), dev()}.
%% The handles of the session's grants of its shared export (joined/3).
-type export() :: #{dev := erx_fs:grant_handle() | none, bin := erx_fs:grant_handle() | none}.

%% The reason the handler exits with once it has ended.
-type reason() :: normal | program_lost | {shutdown, {program_exit, erx_prog:status()}}
                | {shutdown, {window, atom()}}.

%% What waits to reach the program, oldest first: a frame to send, or a
%% hand-off to install, whose filled report is then sent.
-type outgoing() :: {frame, term()} | {hand, hand()}.
%% A hand-off the pipe server made, for the driver to install.
-type hand() :: {pipe_hand, pos_integer(), term()}.

%% A child of the program in its record: the handler that serves it and
%% carries out a kill of it, its count of state changes, and its end, once
%% its handler's exit told it, until the program waits for it. In the first
%% tier a child's one state change is its end, so the count is 0 or 1 and
%% the status is kept only as the record's; the second tier's stops and
%% continues add to both ("The program record").
-record(child, {handler :: pid(),
                count = 0 :: non_neg_integer(),
                state = running :: {starting, slot()} | running | {ended, erx_prog:status()}}).

-record(core, {pid :: pos_integer(),
               phase = reserving :: resolving | reserving | running | {ended, reason()},
               %% reserving: the starter's descriptors not yet reserved, in order.
               todo = [] :: [starter_fd()],
               %% reserving: the reserved descriptors, newest first, for the start
               %% and for the undo of a refusal.
               made = [] :: [program_fd()],
               %% reserving: each buffer's offset in its area, for the starter.
               offsets = [] :: [{0..1023, non_neg_integer()}],
               %% reserving: the display the program's window is still to be
               %% opened on, or none.
               window = none :: none | {window, atom()},
               %% running: whether an open of /dev/draw opens the program's window,
               %% for one started with neither a window nor a buffer that has none
               %% yet: {first, Named}, Named its display variable or none; or the
               %% open whose window is being opened.
               first = never :: never | {first, none | binary()}
                              | {opening, slot(), file_lopen | file_lcreate, erx_path:place(), binary(), non_neg_integer(),
                                 none | non_neg_integer(), none | binary()},
               queue = queue:new() :: queue:queue(outgoing()),
               %% The head of the queue is out: sent and not yet answered, or
               %% answered busy and owed until the program frees room; or a
               %% frame was lost, and nothing more is sent to the program.
               out = false :: false | sending | owed | lost,
               %% A stop was asked once; a second asks nothing more.
               stopping = false :: boolean(),
               %% Where the names of the program's /dev come from: own once
               %% window_dev/2 put its window's /dev in the table.
               dev = shared :: dev(),
               %% The program's narrowed namespace, and the working directory it
               %% starts in, which the core keeps from the start on (place/1).
               table = [] :: erx_path:table(),
               start_cwd = [] :: erx_path:place(),
               slots = 1 :: 1..?ERX_PROG_DATA_SLOTS_MAX,
               opens = #{} :: #{0..65535 => open()},
               pending = #{} :: #{slot() | {record, record_tag()} => pending()},
               %% running: the pipe a request is making, from the request to
               %% its reply, all within the steps of one event: the request's
               %% slot, the hand-offs still to install, the next first, and the
               %% values the installs gave, newest first.
               piping = none :: none | {0..15, [hand()], [term()]},
               %% running: the child record, each child the program started
               %% and has not yet waited for the end of, by process id.
               children = #{} :: #{pos_integer() => #child{}},
               %% The program's right to start commands, its start's `spawn`.
               spawn = false :: boolean(),
               %% running: the spawn a request is making, from the request to
               %% its child's reservation, all within the steps of one event:
               %% the request's slot and start, and the image once resolved.
               spawning = none :: none | {slot(), map()} | {slot(), map(), binary()}}).
-opaque core() :: #core{}.

-define(IS_FD(N), (is_integer(N) andalso N >= 0 andalso N < ?ERX_PROG_FDS_MAX)).
-define(IS_POS(N), (is_integer(N) andalso N > 0)).
-define(IS_PID(P), (is_integer(P) andalso P >= ?ERX_PROG_PID_MIN andalso P =< ?ERX_PROG_PID_MAX)).
%% A principal's children quota, a quarter of its programs quota
%% (docs/design-programs.md, "Quotas from measurements").
-define(CHILDREN_QUOTA, (?ERX_PROGRAMS_QUOTA div 4)).
-define(IS_HAND(H), (tuple_size(H) =:= 3 andalso element(1, H) =:= pipe_hand andalso ?IS_POS(element(2, H)))).
%% A stop by the session reads as signaled SIGKILL (docs/design-programs.md,
%% "A program's end").
-define(STOP_STATUS, (?ERX_EXIT_SIGNAL + ?ERX_SIGKILL)).
%% A program whose frame the grammar refuses ends signaled SIGSYS
%% (docs/design-programs.md, "Credit").
-define(REFUSED_STATUS, (?ERX_EXIT_SIGNAL + ?ERX_SIGSYS)).
%% 9P2000.L's open flags a program may send (abi/protocols/9p.txt).
-define(OPEN_FLAGS, (?ERX_P9_O_ACCMODE bor ?ERX_P9_O_TRUNC bor ?ERX_P9_O_EXCL bor ?ERX_P9_O_APPEND
                     bor ?ERX_P9_O_SYNC bor ?ERX_P9_O_DIRECTORY bor ?ERX_P9_O_NOFOLLOW)).
-define(EXCL_DIRECTORY, (?ERX_P9_O_EXCL bor ?ERX_P9_O_DIRECTORY)).

-doc """
A handler for program `Pid` that starts it with the starter's
descriptors `Fds` and serves its files as `Files` says, and its first
action, the resolve of an image that is an absolute path or else the
holder; or `{error, einval}` for a `Pid` outside `ERX_PROG_PID_MIN` to `ERX_PROG_PID_MAX`, a descriptor
of another form, a number named twice, more than one buffer, which the
program may have only one of, a working directory that is not an
absolute path of plain names, slots outside 1..`ERX_PROG_DATA_SLOTS_MAX`,
or a narrowing path named twice or not absolute, a program's table with an
entry at or below one of the names of exported/1, a window beside a buffer,
or a window for a table at `ERX_NS_MOUNTS_MAX` entries with none at `/dev`,
which cannot take the window's `/dev`; `{error, enoent}` for a
narrowing path that no entry of the table holds; or `{error, eacces}` for
rights the starter does not hold there, or for a window whose program's
table holds an entry at `/dev` itself that cannot write.
""".
-spec new(term(), term(), files()) -> {ok, core(), [action()]} | {error, einval | enoent | eacces}.
new(Pid, Fds, #{table := Table, within := Within, cwd := Cwd, slots := Slots} = Files)
  when ?IS_PID(Pid), is_list(Fds), is_integer(Slots), Slots >= 1, Slots =< ?ERX_PROG_DATA_SLOTS_MAX,
       not is_map_key(window, Files) orelse is_atom(map_get(window, Files)),
       not is_map_key(display, Files) orelse is_binary(map_get(display, Files)) ->
    %% A display may take any name, none included, so its absence is not an atom.
    Window = case Files of
                 #{window := Display} -> {window, Display};
                 #{} -> none
             end,
    case {valid_fds(Fds) andalso drawn_once(Window, Fds), erx_path:cwd(Cwd),
          start_table(Table, Within, Window)} of
        {false, _, _} -> {error, einval};
        {_, error, _} -> {error, einval};
        {_, _, {error, _} = Refused} -> Refused;
        {true, {ok, Place}, {ok, Narrowed}} ->
            C = #core{pid = Pid, todo = Fds, window = Window, table = Narrowed, start_cwd = Place,
                      slots = Slots, first = first(Window, Fds, Files),
                      spawn = maps:get(spawn, Files, false) =:= true},
            case Files of
                #{image := <<"/", _/binary>> = Image} ->
                    {ok, C#core{phase = resolving}, [{resolve, erx_facets:program(Table), Image}]};
                #{} ->
                    {ok, C, [holder]}
            end
    end;
new(_Pid, _Fds, _Files) ->
    {error, einval}.

-doc """
The running program's record with child `Pid`, whose handler is
`Handler`, entered as its spawn is reserved (docs/design-programs.md,
"The program record"); or `{error, eagain}` when the record already holds
`Quota` children alive or not yet waited for, the principal's `children`
quota ("Starting a program", step 3), or `prog_children_max`, the size of
`liberx`'s child table, if that is less. `Pid` is the command server's, which
never gives a process id twice within a session, so it names neither the
program nor a child the record holds, and `Handler`, a new handler, serves
no other child.
""".
-spec add_child(core(), pos_integer(), pid(), non_neg_integer()) -> {ok, core()} | {error, eagain}.
add_child(#core{phase = running, pid = Own, children = Children} = C, Pid, Handler, Quota)
  when ?IS_PID(Pid), Pid =/= Own, not is_map_key(Pid, Children), is_pid(Handler), is_integer(Quota) ->
    [] = served_by(Children, Handler),
    case room(Children, Quota) of
        true -> {ok, C#core{children = Children#{Pid => #child{handler = Handler}}}};
        false -> {error, eagain}
    end.

-doc """
Resolve, step 4 of "Starting a program", for an executable file: the
absolute `Path` through `Table`, the starter's namespace with each
facet's grant in place and no display's facet (erx_facets:program_table/1),
each provider walked by the
callbacks' `walk`, erx_path's `walk` callback, and the file found read by
their `info`, its `#file_info{}` from the entry's provider. It answers
`{ok, Entry, Names}`: the
entry the file lies on, whose provider is the grant it is read through,
and the file's names from the provider's root, which the filler opens.
A file is what the walk answers `other`, so the filler's open checks
that it is a regular file. It answers `{error, enoent}` for no such file;
`{error, eacces}` for a directory (an entry's top and the empty root
included), for a file whose entry is not `rx` or whose mode has no
execute bit, the image check, read after the attributes, so `info`'s error comes first, as
access(2) gives it (docs/design-programs.md, "File objects";
docs/design-app-model.md, "The execute bit"), and for any symbolic link on
the way, which unfollowed/2 refuses; `info`'s error for a file whose
attributes cannot be read; or the resolution's own error for a
path it cannot read (`enotdir`, `enametoolong`, `einval`, `eio`).
""".
-spec resolve_image(binary(), erx_path:table(),
                    #{walk := fun((erx_path:entry(), [erx_path:name()]) -> erx_path:reply()),
                      info := fun((erx_path:entry(), [erx_path:name()]) -> #file_info{} | {error, atom()})}) ->
          {ok, erx_path:entry(), [erx_path:name()]} | {error, atom()}.
resolve_image(<<"/", _/binary>> = Path, Table, #{walk := Walk, info := Info}) ->
    Callbacks = #{walk => Walk, read_link => fun unfollowed/2},
    Lookup = erx_path:resolve(Path, lookup, #{follow => true, willbedir => false}, Table, [],
                              Callbacks),
    image_at(Lookup, Walk, Info).

%% No symbolic link is followed beneath a mount, the last name's included, so a
%% package's link such as bin/x -> /bin/sh never starts a program outside the
%% package (docs/track). The resolution follows every link it meets, so each one
%% reaches this callback and is refused here alone.
unfollowed(_Entry, _Names) -> {error, eacces}.

%% A lookup's target is walked, as an open walks it: a file there passes the
%% image check; a walk that did not pass every name goes back to the
%% resolution, which answers it, a link through unfollowed/2. An entry's top,
%% no names from the provider's root, is a directory without a walk.
image_at({target, _Entry, [], _Resume}, _Walk, _Info) ->
    {error, eacces};
image_at({target, Entry, Names, Resume}, Walk, Info) ->
    case Walk(Entry, Names) of
        {Kinds, ok} = Reply when length(Kinds) =:= length(Names) ->
            %% The one reading of a walk's kinds that every open makes.
            case erx_file_remote:passed(Kinds, follow) andalso lists:last(Kinds) of
                other -> image_check(Entry, Names, Info);
                directory -> {error, eacces};
                false -> image_at(Resume(Reply), Walk, Info)
            end;
        Reply ->
            image_at(Resume(Reply), Walk, Info)
    end;
image_at({error, _} = Refused, _Walk, _Info) ->
    Refused;
image_at({empty_root, _Place}, _Walk, _Info) ->
    {error, eacces};
image_at({top, _Entry}, _Walk, _Info) ->
    {error, eacces}.

%% The image check (docs/design-app-model.md, "The execute bit"): an entry that
%% allows execution and the file's own execute bit as its server gives the mode,
%% the one rule access(2) asks too (erx_file_remote:runs/2, in prim_file's
%% erx_access/3), so test -x predicts the start; a file whose attributes cannot
%% be read gives that error, as access(2) does.
%% It reads the entry, so it holds only where an entry's rights never exceed its
%% grant's; an rx mount of erx_ns does not yet make that so, and design-files.md
%% (F6) asks for the grant's rx as well (docs/track, "files, the app mount's rights").
image_check(#{rights := Rights} = Entry, Names, Info) ->
    case Info(Entry, Names) of
        #file_info{mode = Mode} ->
            case erx_file_remote:runs(Rights, Mode) of
                true -> {ok, Entry, Names};
                false -> {error, eacces}
            end;
        {error, _} = Refused -> Refused
    end.

-doc """
The names the session's export serves every program at `/dev` and `/etc`
(docs/design-programs.md, "Devices"), which erx_session_export serves and
at or below which no entry of a program's table may stand
(docs/design-files.md, "Narrowing for a program").
""".
-spec exported() -> #{dev := [binary()], etc := [binary()]}.
exported() ->
    #{dev => [<<"null">>, <<"tty">>, <<"urandom">>, <<"zero">>],
      etc => [<<"group">>, <<"passwd">>]}.

-doc """
The names exported/0 gives, for a program started without a window
(`none`), or for one with a window (`{window, Display}`): its own `/dev`
tree serves those devices and its window's names, `clipboard` among them
whether or not the session's grant on the display carries it, so no entry
of its table may stand at or below any of them (docs/design-files.md, "A
program's window").
""".
-spec exported(none | {window, atom()}) -> #{dev := [binary()], etc := [binary()]}.
exported(none) ->
    exported();
exported({window, Display}) when is_atom(Display) ->
    #{dev := Devices} = Names = exported(),
    Names#{dev := Devices ++ [<<"draw">>, <<"ctl">>, <<"kbd">>, <<"mouse">>, <<"wctl">>, <<"label">>,
                              <<"clipboard">>]}.

%% Whether the program may get a window at its first open of /dev/draw: only
%% one started with neither a window nor a buffer.
first(none, Fds, Files) ->
    case [Buffer || {_, {buffer, _, _}} = Buffer <- Fds] of
        [] -> {first, maps:get(display, Files, none)};
        [_ | _] -> never
    end;
first({window, _}, _Fds, _Files) -> never.

-doc """
The display a program's window opens on at its first open of `/dev/draw`
(docs/design-display.md, "Choosing a display"), of `Displays`, the displays
the session holds: the one its `display` variable `Named` names, or, for
`Named` `none`, the session's only display, the one it holds when it holds
exactly one; else `{error, enodev}`. A name is matched against the
displays held, so no name makes an atom.
""".
-spec display(none | binary(), [atom()]) -> {ok, atom()} | {error, enodev}.
display(none, [Display]) -> {ok, Display};
display(none, _Displays) -> {error, enodev};
display(Named, Displays) when is_binary(Named) ->
    case [Display || Display <- Displays, atom_to_binary(Display) =:= Named] of
        [Display | _] -> {ok, Display};
        [] -> {error, enodev}
    end.

%% A window and a buffer are two ways to draw, and a spec names at most one.
drawn_once(none, _Fds) -> true;
drawn_once({window, _}, Fds) -> [Buffer || {_, {buffer, _, _}} = Buffer <- Fds] =:= [].

%% The program's table (docs/design-files.md, "Narrowing for a program"):
%% the narrowed table, unless refusal/2 finds a reason the program cannot be
%% started on it. A display's facet is left out at each resolution of the
%% program's paths (erx_facets:program_table/1), not here, so one installed
%% or re-granted after the program starts stays out too.
start_table(Table, Within, Window) ->
    case narrowed(Table, Within) of
        {ok, Narrowed} ->
            case refusal(Window, Narrowed) of
                none -> {ok, Narrowed};
                Errno -> {error, Errno}
            end;
        {error, _} = Refused ->
            Refused
    end.

%% The first reason, in this order, that a program cannot be started on Table,
%% or none. An entry at or below one of the export's names would hide that
%% name or put a mount beneath a file. A program with a window gets its own
%% /dev in place of every entry at /dev itself once the window is open
%% (window_dev/2), so its table must have room for that entry, and the
%% entries it replaces must let it write, as writes_dev/2 says.
refusal(Window, Table) ->
    Refusals = [{hides_export(Window, Table), einval},
                {not room_for_dev(Window, Table), einval},
                {not writes_dev(Window, Table), eacces}],
    case [Errno || {true, Errno} <- Refusals] of
        [] -> none;
        [Errno | _] -> Errno
    end.

hides_export(Window, Table) ->
    Names = [[atom_to_binary(Dir), Name] || Dir := Names <- exported(Window), Name <- Names],
    Hides = fun(#{point := Point}) -> lists:any(fun(Name) -> lists:prefix(Name, Point) end, Names) end,
    lists:any(Hides, Table).

room_for_dev(none, _Table) -> true;
room_for_dev({window, _}, Table) -> length(without_dev(Table)) < ?ERX_NS_MOUNTS_MAX.

%% Whether a program with a window may write its own /dev, which is rw: every
%% entry window_dev/2 replaces must be rw, since rights only shrink and step 4
%% of "Starting" drops what it replaces (docs/design-files.md, "A program's
%% window"), so a program draws only where its starter let it write /dev.
%% With no entry at /dev itself, /dev is the export's, whose names reach every
%% program whatever its narrowing ("Narrowing for a program"), so the window's
%% /dev widens nothing; an entry above /dev, such as the release slice's
%% read-only root, does not cap it.
writes_dev(none, _Table) -> true;
writes_dev({window, _}, Table) -> lists:all(fun(Rights) -> Rights =:= rw end, dev_rights(Table)).

dev_rights(Table) -> [Rights || #{rights := Rights} <- at([<<"dev">>], Table)].

%% The program's table with its own /dev tree's grant at /dev, on the tree and with
%% the rights its handle carries, in place of every entry at /dev itself
%% (docs/design-files.md, "A program's window", step 4), a grant the session
%% mounts there among them, whose rights capped the window (writes_dev/2).
window_dev(Table, {Owner, No, Tree, Rights}) ->
    without_dev(Table) ++ [#{point => [<<"dev">>], provider => {grant, {Owner, No}, Tree},
                             root => [<<"dev">>], rights => Rights}].

without_dev(Table) -> [Entry || #{point := Point} = Entry <- Table, Point =/= [<<"dev">>]].

%% The entries at exactly Point.
at(Point, Table) -> [Entry || #{point := At} = Entry <- Table, At =:= Point].

-doc """
What the program's file calls start with (erx_program:start/1,
docs/design-file-requests.md, One resolver): its whole table, its narrowed
table joined with `Export`, the session's export as it holds it at the start
(joined/3), and its working directory as plain names.
""".
-spec file_start(core(), export()) -> #{table := erx_ns:table(), place := erx_path:place()}.
file_start(#core{table = Table, dev = Dev, start_cwd = Cwd}, Export) ->
    #{table => joined(Table, Dev, Export), place => Cwd}.

%% C with its window's /dev, the grant DevGrant, in its table (window_dev/2), from
%% which the names of its /dev come from then on.
windowed(#core{table = Table} = C, DevGrant) ->
    C#core{table = window_dev(Table, DevGrant), dev = own}.

-doc """
The table a resolution of a program's path walks (docs/design-files.md,
"Where the export and a grant meet"): `Table`, the program's own as
erx_facets:program_table/1 resolved it at this resolution, joined with
the session's shared export as the session holds it now: `dev`, the handle
of its `rw` grant (erx_session_export:shared/0), and `bin`, of its `rx`
grant (erx_session_export:bin_grant/0), each `none` in a domain without one,
where nothing is joined of it. In a table with an entry at its root and none
at exactly `/bin`, `/bin` is the `rx` grant's `bin` directory, where a spawn
finds the session's programs (erx_session_export:bin_image/2), whatever the
program's `/dev`; an entry there, such as a narrowing's, takes its place, and
a table narrowed to paths that leave out `/` and `/bin` gets none, so the
narrowing decides whether a program has `/bin`. `/dev` and `/etc` are the
`rw` grant's, whatever the program's narrowing: at each of the two with no
entry at exactly that place, the export's directory there; with one, such
as a grant the session mounts there, each of the export's names in it
(exported/0) is an entry of its own at `/dev/NAME` or `/etc/NAME`, which
the resolver, taking the longest mount point, reaches before that entry,
and a listing shows them beside the entry's names, each once
(erx_path:listing/3). `draw` is none of those names: a facet at `/dev`
gives a first open of `/dev/draw` up to the program's window, and any
other entry there takes it (shared_dev/1). A program whose own
`/dev` stands at `/dev`, `own`, joins no `/dev`: its tree serves the
export's devices itself, and its `/etc` is joined as any program's.
""".
-spec joined(erx_path:table(), dev(), export()) -> erx_path:table().
joined(Table, Dev, #{dev := Shared, bin := Bin}) ->
    bin_joined(shared_joined(Table, Dev, Shared), Bin).

%% Each directory of exported/0 the program joins, on the shared grant: at the
%% directory itself where the table has no entry there, else at each of its
%% names, which hides_export/2 keeps every table the program starts on free of.
shared_joined(Table, _Dev, none) ->
    Table;
shared_joined(Table, Dev, {Owner, No, Tree, Rights}) ->
    Table ++ [#{point => Point, provider => {grant, {Owner, No}, Tree}, root => Point,
                rights => shared_rights(Dir, Rights)}
              || {Dir, Names} <- lists:sort(maps:to_list(exported())), joins(Dir, Dev),
                 Point <- shared_points([atom_to_binary(Dir)], Names, Table)].

%% A program whose /dev is its own joins no `dev`: its tree serves the devices.
joins(dev, own) -> false;
joins(_Dir, _Dev) -> true.

%% /etc's files are read-only whatever the grant allows, so no program writes them
%% through the entry, whichever calls the export answers.
shared_rights(etc, Rights) -> erx_path:lesser(ro, Rights);
shared_rights(dev, Rights) -> Rights.

shared_points(Top, Names, Table) ->
    case at(Top, Table) of
        [] -> [Top];
        [_ | _] -> [Top ++ [Name] || Name <- Names]
    end.

bin_joined(Table, none) ->
    Table;
bin_joined(Table, {Owner, No, Tree, Rights}) ->
    case [Point || #{point := Point} <- Table, Point =:= [] orelse Point =:= [<<"bin">>]] of
        [[]] -> Table ++ [#{point => [<<"bin">>], provider => {grant, {Owner, No}, Tree}, root => [<<"bin">>], rights => Rights}];
        _ -> Table
    end.

%% The starter's table narrowed: the whole table, or for each path the starter names
%% an entry at that path, on the provider of the starter's entry that holds
%% it, rooted where the path lies there, with the rights asked, the
%% starter's own there or read-only; and each of the starter's entries
%% below the path, read-only when read-only was asked, so the program sees
%% at every path below it what the starter sees. Nothing above a narrowed
%% path stays, so the paths above it read as the empty root.
narrowed(Table, all) ->
    {ok, Table};
narrowed(Table, Within) when is_list(Within) ->
    Groups = [narrowed_entries(Table, Path) || Path <- Within],
    Entries = lists:append([Group || Group <- Groups, is_list(Group)]),
    Points = [Point || #{point := Point} <- Entries],
    case {[Refused || {error, Refused} <- Groups], length(lists:usort(Points)) =:= length(Points)} of
        {[Refused | _], _} -> {error, Refused};
        {[], false} -> {error, einval};
        {[], true} -> {ok, Entries}
    end;
narrowed(_Table, _Within) ->
    {error, einval}.

narrowed_entries(Table, {Path, Rights}) when ?ERX_IS_FILES_RIGHTS(Rights) ->
    case erx_path:cwd(Path) of
        {ok, Place} -> narrowed_at(deepest_entry(Table, Place), Place, Rights, Table);
        error -> {error, einval}
    end;
narrowed_entries(_Table, _Path) ->
    {error, einval}.

%% The deepest entry whose point Place lies at or under, as a resolution
%% picks it, or none.
deepest_entry(Table, Place) ->
    case [Entry || #{point := Point} = Entry <- Table, lists:prefix(Point, Place)] of
        [] -> none;
        Holding -> lists:last(lists:sort(fun shallower/2, Holding))
    end.

shallower(#{point := A}, #{point := B}) -> length(A) =< length(B).

narrowed_at(none, _Place, _Rights, _Table) ->
    {error, enoent};
narrowed_at(#{point := Point, root := Root, rights := Own} = Entry, Place, Rights, Table)
  when Rights =:= Own; Rights =:= ro ->
    Below = [Mount#{rights := below_rights(Rights, Mount)}
             || #{point := Under} = Mount <- Table, Under =/= Place, lists:prefix(Place, Under)],
    [Entry#{point := Place, root := Root ++ lists:nthtail(length(Point), Place), rights := Rights}
     | Below];
narrowed_at(_Entry, _Place, _Rights, _Table) ->
    {error, eacces}.

below_rights(ro, _Mount) -> ro;
below_rights(_Own, #{rights := Rights}) -> Rights.

-doc "The handler's phase: `resolving`, `reserving`, `running` or `{ended, Reason}`.".
-spec phase(core()) -> resolving | reserving | running | {ended, reason()}.
phase(#core{phase = Phase}) -> Phase.

-doc "The next state and the actions that carry out one event.".
-spec step(core(), event()) -> {core(), [action()]}.
%% Resolving: the image, before anything is reserved, so a refusal has nothing to
%% undo. A resolved file goes to the filler, which is not built.
step(#core{phase = resolving} = C, {resolved, Resolved}) ->
    Errno = case Resolved of
                {ok, _Entry, _Names} -> enotsup;
                {error, Refused} when is_atom(Refused) -> Refused
            end,
    {C#core{phase = {ended, normal}}, [{answer, {error, Errno}}]};
step(#core{phase = reserving} = C, {holder, ok}) ->
    reserve_next(C);
step(#core{phase = reserving} = C, {holder, {error, Errno}}) when is_atom(Errno) ->
    %% No entry was made for this handler, so it has nothing to let go.
    %% eexist: the pid has an entry, another handler speaks for it, and
    %% the starter named a pid that is not its program's.
    {C#core{phase = {ended, normal}}, [{answer, {error, holder_errno(Errno)}}]};
step(#core{phase = reserving, todo = [{N, {pipe, _}} | Todo], made = Made} = C,
     {reserved, {pipe_hand, Number, _Term} = Hand}) when ?IS_POS(Number) ->
    reserve_next(C#core{todo = Todo, made = [{N, Hand} | Made]});
step(#core{phase = reserving, todo = [{N, {buffer, _, _}} | Todo], made = Made, offsets = Offsets} = C,
     {reserved, {mem, Lease, Pages, Offset}}) when ?IS_POS(Lease), ?IS_POS(Pages) ->
    reserve_next(C#core{todo = Todo, made = [{N, {mem, Lease, Pages}} | Made],
                        offsets = [{N, Offset} | Offsets]});
step(#core{phase = reserving, todo = [], window = {window, _}} = C, {windowed, {Owner, No, _, _} = DevGrant})
  when is_pid(Owner), ?IS_POS(No) ->
    reserve_next((windowed(C, DevGrant))#core{window = none});
step(#core{phase = reserving} = C, {refused, Errno}) when is_atom(Errno) ->
    {C#core{phase = {ended, normal}}, undo(C) ++ [{answer, {error, Errno}}]};
step(#core{phase = reserving, todo = []} = C, started) ->
    {C1, Actions} = pump(C#core{phase = running}),
    {C1, [{answer, {ok, lists:reverse(C#core.offsets)}} | Actions]};
%% Reports queue from the first: those that arrive while the program is
%% built wait behind its startup message, which the start wrote.
step(#core{phase = Phase} = C, {report, Report}) when not is_tuple(Phase) ->
    pump(enqueue(C, outgoing(Report)));
step(#core{phase = Phase} = C, pipes_lost) when not is_tuple(Phase) ->
    pump(enqueue(C, {frame, {erx_prog, 1, pipe_server_lost}}));
%% Running: the queue's head, and the program's notices.
step(#core{phase = running, out = sending} = C, {sent, ok}) ->
    pump(drop_head(C));
step(#core{phase = running, out = sending} = C, {sent, busy}) ->
    {C#core{out = owed}, []};
step(#core{phase = running, out = sending} = C, {sent, {error, _}}) ->
    %% A frame the driver refused is lost, and a running program must never
    %% miss a report and read the later ones, so nothing more is sent and the
    %% program is stopped, as a refused install's pass stops it; one already
    %% ending refuses the stop.
    stop(C#core{out = lost, queue = queue:new()}, ?STOP_STATUS);
step(#core{phase = running, out = owed} = C, room) ->
    pump(C#core{out = false});
step(#core{phase = running, out = sending, queue = Q} = C, {installed, Filled}) ->
    %% The values the install gave stand where the hand-off named copies.
    pump(C#core{out = false, queue = queue:in_r({frame, {erx_prog, 1, Filled}}, queue:drop(Q))});
step(#core{phase = running, out = sending, queue = Q} = C, {install_refused, _}) ->
    %% The end the report concerns stays the program's and is lost
    %% (docs/design-pipes.md, "Hand-offs").
    {hand, {pipe_hand, _, Report}} = queue:head(Q),
    {C1, Actions} = pump(drop_head(C)),
    {C1, [{forward, {install_failed, holder(C), element(2, Report), element(3, Report)}} | Actions]};
%% A pipe's making and its two installs, within the event of its request.
step(#core{phase = running, piping = {Slot, [], []}} = C, {pipe_made, {ok, Read, Write}})
  when ?IS_HAND(Read), ?IS_HAND(Write) ->
    install_end(C#core{piping = {Slot, [Read, Write], []}});
step(#core{phase = running, piping = {Slot, [], []}} = C, {pipe_made, {error, Errno}}) when is_atom(Errno) ->
    reply(C#core{piping = none}, pipe, Slot, {error, pipe_errno(Errno)});
step(#core{phase = running, piping = {Slot, [_ | Todo], Done}} = C, {end_installed, Filled}) ->
    install_end(C#core{piping = {Slot, Todo, [Filled | Done]}});
step(#core{phase = running, piping = {Slot, [_ | _] = Hands, Done}} = C, {end_refused, Errno})
  when is_atom(Errno) ->
    %% Every end of the pipe is the program's in the pipe server's records,
    %% whether its install was done, refused or never tried. The refused
    %% hand-off is dropped too: a refusal before the driver's take leaves it
    %% held, and a drop of one taken does nothing.
    Ends = [PipeEnd || {pipe, _, PipeEnd, _} <- lists:reverse(Done)] ++
        [PipeEnd || {pipe_hand, _, {pipe, _, PipeEnd, _}} <- Hands],
    {C1, Sent} = reply(C#core{piping = none}, pipe, Slot, {error, pipe_errno(Errno)}),
    {C1, [{hand_drop, Number} || {pipe_hand, Number, _} <- Hands] ++
         [{forward, {closed, holder(C), Pipe, End}} || {Pipe, End} <- Ends] ++ Sent};
step(#core{phase = running} = C, {frame, Frame}) ->
    case erx_prog_grammar:check_from_program(Frame) of
        ok -> from_program(C, Frame);
        {error, _} -> stop(C, ?REFUSED_STATUS)
    end;
step(#core{phase = running} = C, stop) ->
    stop(C, ?STOP_STATUS);
%% A record the image's file gate carried (docs/design-file-requests.md, "The file
%% gate and the file thread"), its bytes the program's, read in the caller's form;
%% every one is answered, so none holds the program's request slot: a getattr of an
%% open, as fstat sends it, by the open's description; any other record enotsup, and
%% bytes that are none einval.
step(#core{phase = running} = C, {file_record, Tag, Bytes}) ->
    case erx_file_record:decode(caller, Tag, Bytes) of
        {ok, {getattr, Tag, {at, Open, <<>>, follow}} = R} -> record_getattr(C, Tag, R, op_of(Bytes), Open);
        {ok, R} -> {C, [record_reply(Tag, R, op_of(Bytes), {error, enotsup})]};
        {error, einval} -> {C, [record_reply(Tag, none, op_of(Bytes), {error, einval})]}
    end;
%% A signal for the program: the command server's for a kill, the session's
%% for its job, or its parent's handler's. sigkill ends a program whatever
%% it set at run time, so it stops the program as a stop does; sigstop is
%% the session's job control, which pauses the job; any other signal is the
%% program's to take, as its report.
step(#core{phase = running} = C, {signal, sigkill, _Sender}) ->
    stop(C, ?STOP_STATUS);
step(#core{phase = running} = C, {signal, sigstop, _Sender}) ->
    {C, []};
step(#core{phase = running} = C, {signal, Signal, Sender}) ->
    case erx_prog_grammar:build_report({signal, Signal, Sender}) of
        {ok, Frame} -> queued(C, Frame);
        {error, _} -> {C, []}
    end;
step(#core{phase = running} = C, {child_down, Handler, Reason}) ->
    child_down(C, Handler, Reason);
%% A spawn's resolve, reservation and start (docs/design-programs.md,
%% "Starting a program", steps 4 and 5), the first two within the event of
%% its request.
step(#core{phase = running, spawning = {Slot, _Start}} = C, {spawn_resolved, Image}) ->
    spawn_resolved(C, Slot, Image);
step(#core{phase = running, spawning = {Slot, Start, Image}} = C, {child_reserved, Reserved}) ->
    child_reserved(C#core{spawning = none}, Slot, Start, Image, Reserved);
step(#core{phase = running} = C, {child_started, Handler, Answer}) ->
    child_started(C, Handler, Answer);
step(#core{phase = running} = C, {exit_status, Status}) when is_integer(Status) ->
    {C#core{phase = {ended, {shutdown, {program_exit, erx_prog:status(Status)}}}, queue = queue:new()}, []};
step(#core{phase = running} = C, port_closed) ->
    %% The port closed with no status: a record of the end may be lost, and
    %% the starter is told no status the handler did not read.
    {C#core{phase = {ended, program_lost}, queue = queue:new()}, []};
step(#core{phase = running, pending = Pending} = C, {file_opened, Slot, Result}) ->
    case maps:take(Slot, Pending) of
        {{open_reply, Case, Access}, Rest} ->
            opened(C#core{pending = Rest}, Slot, Case, Access, Result);
        _ ->
            {C, []}
    end;
%% The core's answer to an open handed to it: the program's core open, or its refusal.
step(#core{phase = running} = C, {core_opened, Slot, Case, {ok, {core, Index, Generation}}}) ->
    file_reply(C, Case, Slot, {core, Index, Generation});
step(#core{phase = running} = C, {core_opened, Slot, Case, {error, Errno}}) when is_atom(Errno) ->
    file_reply(C, Case, Slot, {error, Errno});
%% The places the core keeps, read for a request whose path starts at one.
step(#core{phase = running, pending = Pending} = C, {placed, Slot, Result}) ->
    case {maps:take(Slot, Pending), Result} of
        {{{placing, Case, Starts, Then}, Rest}, {ok, Read}} when is_map(Read) ->
            at_places(C#core{pending = Rest}, Slot, Case, Starts, Read, Then);
        {{{placing, Case, _Starts, _Then}, Rest}, {error, Errno}} when is_atom(Errno) ->
            file_reply(C#core{pending = Rest}, Case, Slot, {error, Errno});
        _ ->
            {C, []}
    end;
%% The core's answer to a chdir's place set in it: the chdir answers only
%% once the core keeps it, so the program's next call resolves from it.
step(#core{phase = running} = C, {cwd_set, Slot, Text, ok}) ->
    file_reply(C, local_chdir, Slot, {ok, Text});
step(#core{phase = running} = C, {cwd_set, Slot, _Text, {error, Errno}}) when is_atom(Errno) ->
    file_reply(C, local_chdir, Slot, {error, Errno});
step(#core{phase = running, pending = Pending} = C, {file_done, Slot, Result}) ->
    case maps:take(Slot, Pending) of
        {{copy, _, _, _} = Waiting, Rest} -> done(C#core{pending = Rest}, Slot, Waiting, Result);
        {{count, _, _} = Waiting, Rest} -> done(C#core{pending = Rest}, Slot, Waiting, Result);
        {Case, Rest} when Case =:= file_clunk; Case =:= local_seek; ?PATH_CALL(Case);
                  ?OPEN_CALL(Case) ->
            done(C#core{pending = Rest}, Slot, Case, Result);
        {{record, Tag, R, Op}, Rest} -> {C#core{pending = Rest}, [record_done(Tag, R, Op, Result)]};
        _ -> {C, []}
    end;
step(#core{phase = running, pending = Pending} = C, {file_copied, Slot, Result}) ->
    case {maps:take(Slot, Pending), Result} of
        {{{copied, Case, Done}, Rest}, ok} -> file_reply(C#core{pending = Rest}, Case, Slot, {ok, Done});
        {{{copied, Case, _}, Rest}, {error, Errno}} -> file_reply(C#core{pending = Rest}, Case, Slot, {error, Errno});
        _ -> {C, []}
    end;
step(#core{phase = running, first = {opening, Slot, Case, Place, Path, Flags, Mode, Named}} = C,
     {first_window, Result}) ->
    first_window(C#core{first = {first, Named}}, Slot, Case, {Place, Path}, Flags, Mode, Result);
step(C, _Event) ->
    {C, []}.

%% The answer to a first window: an open the effect side refused before anything
%% opened fails and keeps nothing; a window opened puts the program's own /dev in its
%% table and relays the open there, where no later open of /dev/draw meets the shared
%% /dev; a window that failed once its opening began ends the handler.
first_window(C, Slot, Case, _Path, _Flags, _Mode, {error, enodev}) ->
    file_reply(C, Case, Slot, {error, enodev});
first_window(C, Slot, Case, {Place, Path}, Flags, Mode, {ok, {Owner, No, _, _} = DevGrant})
  when is_pid(Owner), ?IS_POS(No) ->
    Windowed = (windowed(C, DevGrant))#core{first = never},
    {Relayed, Actions} = relay_open(Windowed, Slot, Case, Place, Path, Flags, Mode),
    %% The image's file calls resolve over the new table from here on ("One resolver").
    {Relayed, [{table, Windowed#core.table, Windowed#core.dev} | Actions]};
first_window(C, _Slot, _Case, _Path, _Flags, _Mode, {failed, Errno}) when is_atom(Errno) ->
    {C#core{phase = {ended, {shutdown, {window, Errno}}}, queue = queue:new()}, []}.

%% A stop of the program with Status, asked once: the action end_program.
stop(#core{stopping = false} = C, Status) -> {C#core{stopping = true}, [{end_program, Status}]};
stop(C, _Status) -> {C, []}.

%% A frame from the program, which the grammar accepted.
from_program(C, {erx_prog, _, {closed, Pipe, End}}) ->
    {C, [{forward, {closed, holder(C), Pipe, End}}]};
from_program(C, {erx_prog, _, {drained, Pipe, End, Writer}}) ->
    {C, [{forward, {drained, holder(C), Pipe, End, Writer}}]};
from_program(C, {erx_prog, _, Slot, {pipe, Flags}}) ->
    {C#core{piping = {Slot, [], []}}, [{make_pipe, Flags}]};
from_program(C, {erx_prog, _, Slot, {kill, Target, Signal}}) ->
    kill(C, Slot, reach(C, Target), Signal);
from_program(C, {erx_prog, _, Slot, {probe, Target}}) ->
    case reach(C, Target) of
        none -> reply(C, probe, Slot, {error, esrch});
        _Reached -> reply(C, probe, Slot, ok)
    end;
from_program(C, {erx_prog, _, Slot, {file, lopen, Base, Path, Flags}}) ->
    at(C, Slot, file_lopen, [{Base, Path}], fun(C1, [Place]) -> open(C1, Slot, file_lopen, Place, Path, Flags, none) end);
from_program(C, {erx_prog, _, Slot, {file, lcreate, Base, Path, Flags, Mode}}) ->
    at(C, Slot, file_lcreate, [{Base, Path}], fun(C1, [Place]) -> open(C1, Slot, file_lcreate, Place, Path, Flags, Mode) end);
from_program(C, {erx_prog, _, Slot, {file, read, Open, Count, Data}}) ->
    on_open(C, Slot, file_read, Open, Data,
            fun(Desc) -> {{copy, file_read, Count, Data}, {read, Desc, Slot, Count}} end);
from_program(C, {erx_prog, _, Slot, {file, write, Open, Count, Data}}) ->
    on_open(C, Slot, file_write, Open, Data,
            fun(Desc) -> {{count, file_write, Count}, {write, Desc, Slot, Data, Count}} end);
from_program(C, {erx_prog, _, Slot, {file, pread, Open, Offset, Count, Data}}) ->
    on_open(C, Slot, file_pread, Open, Data,
            fun(Desc) -> {{copy, file_pread, Count, Data}, {pread, Desc, Slot, Offset, Count}} end);
from_program(C, {erx_prog, _, Slot, {file, pwrite, Open, Offset, Count, Data}}) ->
    on_open(C, Slot, file_pwrite, Open, Data,
            fun(Desc) -> {{count, file_pwrite, Count}, {pwrite, Desc, Slot, Data, Offset, Count}} end);
from_program(C, {erx_prog, _, Slot, {local, seek, Open, Offset, Whence}}) ->
    on_open(C, Slot, local_seek, Open, fun(Desc) -> {local_seek, {seek, Desc, Slot, Offset, Whence}} end);
from_program(C, {erx_prog, _, Slot, {local, chdir, Base, Path}}) ->
    path_call(C, Slot, local_chdir, Base, {chdir, Path});
from_program(C, {erx_prog, _, Slot, {file, mkdir, Base, Path, Mode}}) ->
    path_call(C, Slot, file_mkdir, Base, {mkdir, Path, Mode});
from_program(C, {erx_prog, _, Slot, {file, unlinkat, Base, Path, Flags}}) ->
    path_call(C, Slot, file_unlinkat, Base, {unlinkat, Path, Flags});
from_program(C, {erx_prog, _, Slot, {file, renameat, FromBase, From, ToBase, To}}) ->
    at(C, Slot, file_renameat, [{FromBase, From}, {ToBase, To}],
       fun(C1, [Place, ToPlace]) -> relay_path_call(C1, Slot, file_renameat, {renameat, From, ToPlace, To}, Place) end);
from_program(C, {erx_prog, _, Slot, {file, readlink, Base, Path}}) ->
    path_call(C, Slot, file_readlink, Base, {readlink, Path});
from_program(C, {erx_prog, _, Slot, {file, stat, Base, Path, Link}}) ->
    path_call(C, Slot, file_stat, Base, {stat, Path, Link});
from_program(C, {erx_prog, _, Slot, {file, access, Base, Path, Amode, Link}}) ->
    path_call(C, Slot, file_access, Base, {access, Path, Amode, Link});
from_program(C, {erx_prog, _, Slot, {file, chmod, Base, Path, Mode, Link}}) ->
    path_call(C, Slot, file_chmod, Base, {chmod, Path, Mode, Link});
from_program(C, {erx_prog, _, Slot, {file, utimens, Base, Path, Atime, Mtime, Link}}) ->
    path_call(C, Slot, file_utimens, Base, {utimens, Path, Atime, Mtime, Link});
from_program(C, {erx_prog, _, Slot, {file, truncate, Base, Path, Size}}) ->
    path_call(C, Slot, file_truncate, Base, {truncate, Path, Size});
from_program(C, {erx_prog, _, Slot, {file, fsync, Open}}) ->
    open_call(C, Slot, file_fsync, Open, fsync);
from_program(C, {erx_prog, _, Slot, {file, ftruncate, Open, Size}}) ->
    open_call(C, Slot, file_ftruncate, Open, {ftruncate, Size});
from_program(C, {erx_prog, _, Slot, {file, fchmod, Open, Mode}}) ->
    open_call(C, Slot, file_fchmod, Open, {fchmod, Mode});
from_program(C, {erx_prog, _, Slot, {file, futimens, Open, Atime, Mtime}}) ->
    open_call(C, Slot, file_futimens, Open, {futimens, Atime, Mtime});
from_program(C, {erx_prog, _, Slot, {spawn, Path, Start}}) ->
    spawn_asked(C, Slot, Path, Start);
from_program(#core{children = Children} = C, {erx_prog, _, Slot, {waited, Pid, N}}) ->
    case Children of
        #{Pid := #child{count = N, state = {ended, _}}} ->
            reply(C#core{children = maps:remove(Pid, Children)}, waited, Slot, ok);
        #{} ->
            reply(C, waited, Slot, ok)
    end;
from_program(C, {erx_prog, _, Slot, {file, readdir, _Open, Count, _Data}}) when Count < ?LISTING_PAGE_MIN ->
    reply(C, file_readdir, Slot, {error, einval});
from_program(C, {erx_prog, _, Slot, {file, readdir, Open, Count, Data}}) ->
    on_open(C, Slot, file_readdir, Open, Data,
            fun(Desc) -> {{copy, file_readdir, Count, Data}, {readdir, Desc, Slot, Count}} end);
from_program(#core{opens = Opens} = C, {erx_prog, _, Slot, {file, clunk, Open}}) ->
    case maps:take(Open, Opens) of
        {{Desc, _Kind, _Access}, Rest} -> relay(C#core{opens = Rest}, Slot, file_clunk, {clunk, Desc, Slot});
        error -> file_reply(C, file_clunk, Slot, {error, ebadf})
    end.

%% An lopen or an lcreate, relayed to be resolved over the program's
%% namespace from Place, where its path starts, or refused; or, for the program's
%% first open of /dev/draw, its window opened first.
open(#core{opens = Opens, pending = Pending, first = First} = C, Slot, Case, Place, Path, Flags, Mode) ->
    %% The opens held and those still pending, each of which may become one:
    %% the relayed ones, and a first open of /dev/draw waiting for its window.
    Taken = map_size(Opens)
        + length([P || {open_reply, _, _} = P <- maps:values(Pending)])
        + length([Waiting || {opening, _, _, _, _, _, _, _} = Waiting <- [First]]),
    if
        Flags band bnot ?OPEN_FLAGS =/= 0; Flags band ?ERX_P9_O_ACCMODE =:= ?ERX_P9_O_ACCMODE;
        Case =:= file_lcreate, Flags band ?EXCL_DIRECTORY =:= ?EXCL_DIRECTORY ->
            file_reply(C, Case, Slot, {error, einval});
        Taken >= ?ERX_PROG_FDS_MAX ->
            file_reply(C, Case, Slot, {error, emfile});
        true ->
            case first_draw(C, Place, Path, Flags) of
                no -> relay_open(C, Slot, Case, Place, Path, Flags, Mode);
                {refused, Errno} -> file_reply(C, Case, Slot, {error, Errno});
                {open, Named} ->
                    {C#core{first = {opening, Slot, Case, Place, Path, Flags, Mode, Named}}, [{first_window, Named}]}
            end
    end.

%% A path call, relayed to be resolved over the program's namespace from where Base
%% says its path starts, as an open is. Every path call names its path second.
path_call(C, Slot, Case, Base, Call) ->
    at(C, Slot, Case, [{Base, element(2, Call)}], fun(C1, [Place]) -> relay_path_call(C1, Slot, Case, Call, Place) end).

relay_path_call(C, Slot, Case, Call, Place) ->
    relay(C, Slot, Case, {path_call, Slot, Call, program(C), Place}).

%% The places where a request's paths start, each path paired with its base
%% (path_base of abi/protocols/prog.txt), handed to Then with the core: / for an
%% absolute path from cwd, which starts there whatever its base; the working
%% directory for a relative one, which the core alone keeps and the handler reads
%% with place first (docs/design-file-requests.md, "The working directory has one
%% keeper, the core"); and for {dir, Open} the place the directory's open reached; or the
%% request answered ebadf for an open the table does not hold and enotdir for a
%% file's. An open keeps its place alone, never the table it was reached over, so
%% a path is resolved over the requesting program's own table, whoever opened the
%% directory.
at(#core{pending = Pending} = C, Slot, Case, Starts, Then) ->
    case lists:usort([Base || Start <- Starts, Base <- core_base(Start)]) of
        [] -> at_places(C, Slot, Case, Starts, #{}, Then);
        Bases -> {C#core{pending = Pending#{Slot => {placing, Case, Starts, Then}}}, [{place, Slot, Bases}]}
    end.

%% The place a path's start reads from the core: the working directory for a relative
%% path from cwd, and a directory's core open, whose description holds its place, for a
%% path from it; none for an absolute path from cwd, or one from a handler's open.
core_base({cwd, <<"/", _/binary>>}) -> [];
core_base({cwd, _Path}) -> [cwd];
core_base({{core, _, _} = Base, _Path}) -> [Base];
core_base({{dir, _}, _Path}) -> [].

%% at/5 once Read holds the place of each base the core keeps.
at_places(C, Slot, Case, Starts, Read, Then) ->
    Places = [base_place(C, Read, Start) || Start <- Starts],
    case [Errno || {error, Errno} <- Places] of
        [] -> Then(C, [Place || {ok, Place} <- Places]);
        [Errno | _] -> file_reply(C, Case, Slot, {error, Errno})
    end.

base_place(_C, _Cwd, {cwd, <<"/", _/binary>>}) ->
    {ok, []};
base_place(_C, #{cwd := Cwd}, {cwd, _Path}) ->
    {ok, Cwd};
base_place(_C, Read, {{core, _, _} = Base, _Path}) ->
    {ok, map_get(Base, Read)};
base_place(#core{opens = Opens}, _Read, {{dir, Open}, _Path}) ->
    case Opens of
        #{Open := {_, {dir, Place}, _}} -> {ok, Place};
        #{Open := _} -> {error, enotdir};
        #{} -> {error, ebadf}
    end.

%% A call on an open, relayed to its description.
open_call(C, Slot, Case, Open, Op) ->
    on_open(C, Slot, Case, Open, fun(Desc) -> {Case, {open_call, Desc, Slot, Op}} end).

relay_open(C, Slot, Case, Place, Path, Flags, Mode) ->
    relay(C, Slot, {open_reply, Case, access(Flags band ?ERX_P9_O_ACCMODE)},
          {open, Slot, Path, Flags, create_mode(Flags, Mode), program(C), Place}).

%% The access an open's mode gives: open/7 refused the access mode 3, so the
%% mode left, 0, is read-only.
access(?ERX_P9_O_WRONLY) -> write;
access(?ERX_P9_O_RDWR) -> read_write;
access(0) -> read.

%% The program's table as an open or a path call carries it (program/0).
program(#core{table = Table, dev = Dev}) -> {program, erx_facets:program(Table), Dev}.

%% Whether an open of Path opens the program's window first: no; {open, Named};
%% or {refused, Errno} for a table a window start refuses (refusal/2). Path
%% names /dev/draw from the working directory, with no `..`, which only the
%% resolver takes, and the table resolves that place to the shared /dev
%% (shared_dev/1). Its last name is `draw` itself and it opens no directory,
%% so the open the window's /dev then serves can be granted.
first_draw(#core{first = {first, Named}, table = Table}, Place, Path, Flags) ->
    Draws = place(Path, Place) =:= [<<"dev">>, <<"draw">>]
        andalso lists:last(binary:split(Path, <<"/">>, [global])) =:= <<"draw">>
        andalso Flags band ?ERX_P9_O_DIRECTORY =:= 0,
    case Draws andalso shared_dev(Table) of
        false ->
            no;
        true ->
            case refusal({window, none}, Table) of
                none -> {open, Named};
                Errno -> {refused, Errno}
            end
    end;
first_draw(_C, _Place, _Path, _Flags) ->
    no.

%% Whether the table lets an open of /dev/draw open the program's window
%% (first_draw/3 checks the rest): it resolves the open to the session's shared /dev, the export's `dev`, which holds no `draw`,
%% or to a facet the session mounts at exactly /dev, such as root's device
%% catalogue, which serves no window (docs/design-programs.md, "The handler").
%% The export's `dev` is no entry of the table: it answers its own names at
%% /dev over whatever the table holds there (docs/design-files.md, "Where the
%% export and a grant meet"). Every other entry at /dev takes `draw` as it
%% takes every name the export does not serve: above all a windowed parent's
%% own /dev, a grant window_dev/2 made, whose `draw` a child shares by path
%% ("A program's children"), so a child that keeps /dev never opens a second
%% window. The window's /dev replaces the facet, as it replaces every entry
%% at exactly /dev (window_dev/2).
shared_dev(Table) ->
    case deepest_entry(Table, [<<"dev">>, <<"draw">>]) of
        none -> true;
        #{point := []} -> true;
        #{point := [<<"dev">>], provider := {facet, _}} -> true;
        #{} -> false
    end.

%% The place Path names from Place, read lexically: each empty or `.` name
%% dropped, and none for a path with a `..`.
place(Path, Place) ->
    Names = [Name || Name <- binary:split(Path, <<"/">>, [global]), Name =/= <<>>, Name =/= <<".">>],
    case {lists:member(<<"..">>, Names), Path} of
        {true, _} -> none;
        {false, <<"/", _/binary>>} -> Names;
        {false, _} -> Place ++ Names
    end.

%% The mode an open creates its file with: none, a lookup, for one with O_DIRECTORY.
create_mode(Flags, _Mode) when Flags band ?ERX_P9_O_DIRECTORY =/= 0 -> none;
create_mode(_Flags, Mode) -> Mode.

%% A read or a write of Open through data slot Data, relayed to the open's
%% description as Relay says, or refused.
on_open(#core{opens = Opens, slots = Slots} = C, Slot, Case, Open, Data, Relay) ->
    case maps:is_key(Open, Opens) of
        true when Data >= Slots -> file_reply(C, Case, Slot, {error, einval});
        _ -> on_open(C, Slot, Case, Open, Relay)
    end.

%% A request on Open, relayed to the open's description as Relay says, or refused.
on_open(#core{opens = Opens} = C, Slot, Case, Open, Relay) ->
    case maps:find(Open, Opens) of
        error ->
            file_reply(C, Case, Slot, {error, ebadf});
        {ok, {Desc, _Kind, _Access}} ->
            {Waiting, Action} = Relay(Desc),
            relay(C, Slot, Waiting, Action)
    end.

%% A request handed on, its slot waiting for the answer.
relay(#core{pending = Pending} = C, Slot, Waiting, Action) ->
    {C#core{pending = Pending#{Slot => Waiting}}, [Action]}.

%% An open's answer: the lowest open number free names the description,
%% with what the open reached, as its description answered it.
opened(#core{opens = Opens} = C, Slot, Case, Access, {ok, Desc, Kind}) ->
    Open = lowest_free(0, Opens),
    file_reply(C#core{opens = Opens#{Open => {Desc, Kind, Access}}}, Case, Slot, {ok, Open});
opened(C, Slot, Case, _Access, {error, Errno}) ->
    file_reply(C, Case, Slot, {error, Errno});
%% An open that landed on a `core` entry and is no directory's: the description
%% opened nothing, and the open goes to the core through the program's port as the
%% program's own, counted with its other opens of the core (docs/design-file-requests.md,
%% The handler's places); the handler keeps no open of it.
opened(C, Slot, Case, _Access, {handed, Point, Below, Flags, Mode}) ->
    {C, [{open_core, Slot, Case, Point, Below, Flags, Mode}]}.

%% The lowest open number from N up that Opens does not hold. open/6 counts
%% every open held or on its way and refuses one at ?ERX_PROG_FDS_MAX, so the
%% scan stops below that bound.
lowest_free(N, Opens) when is_map_key(N, Opens) -> lowest_free(N + 1, Opens);
lowest_free(N, _Opens) -> N.

%% A read's, a write's, a seek's, a getattr's, a clunk's or a path call's answer. A read's bytes are
%% copied into the data slot, and the copy's answer, file_copied, gives the
%% reply that names their count; never more bytes than the request asked
%% for are copied, which no grammar can hold a reply to. A seek's offset
%% past off_t, which the protocol cannot carry, is eio, and a getattr's
%% attribute past its field is eoverflow, as FreeBSD's freebsd11_stat
%% answers an nlink past its old nlink_t: the protocol's grammar holds each
%% field's bound. A chdir's place becomes the working directory only where
%% erx_path:cwd/1 reads it as one, as set_cwd stores it, else einval.
done(C, Slot, {copy, Case, Count, Data}, {ok, Bytes}) when byte_size(Bytes) =< Count ->
    relay(C, Slot, {copied, Case, byte_size(Bytes)}, {copy_in, Slot, Data, Bytes});
done(C, Slot, {copy, Case, _, _}, {ok, _TooMany}) ->
    file_reply(C, Case, Slot, {error, eio});
done(C, Slot, {copy, Case, _, _}, eof) ->
    file_reply(C, Case, Slot, {ok, 0});
done(C, Slot, {count, Case, Count}, ok) ->
    file_reply(C, Case, Slot, {ok, Count});
done(C, Slot, local_seek, {ok, Offset}) when Offset >= 0, Offset =< ?ERX_OFF_MAX ->
    file_reply(C, local_seek, Slot, {ok, Offset});
done(C, Slot, local_seek, {ok, _Past}) ->
    file_reply(C, local_seek, Slot, {error, eio});
done(C, Slot, file_stat, {ok, #file_info{} = Info}) ->
    checked_reply(C, file_stat, Slot, {ok, stat(Info)}, {error, eoverflow});
done(C, Slot, file_readlink, {ok, Text}) ->
    checked_reply(C, file_readlink, Slot, {ok, Text}, {error, eio});
done(C, Slot, local_chdir, {cwd, Text}) ->
    case erx_path:cwd(Text) of
        {ok, Place} -> {C, [{set_cwd, Slot, Place, Text}]};
        error -> file_reply(C, local_chdir, Slot, {error, einval})
    end;
done(C, Slot, Case, ok) when Case =:= file_clunk; ?PATH_CALL(Case), Case =/= file_stat, Case =/= local_chdir,
                                                  Case =/= file_readlink;
                            ?OPEN_CALL(Case) ->
    file_reply(C, Case, Slot, ok);
done(C, Slot, Waiting, {error, Errno}) ->
    file_reply(C, case_of(Waiting), Slot, {error, Errno}).

%% A getattr's attributes: each field of the description's record that
%% holds a value, so a field the server did not give is no key at all.
%% The record holds whole seconds and no nanoseconds, so no time's
%% nanoseconds are given. The file's number, st_ino, is its inode, the qid's
%% path; its tree's, st_dev, the record's major_device; and a device's, st_rdev,
%% its minor_device (design-files.md, Erlang clients).
stat(#file_info{mode = Mode, links = Links, uid = Uid, gid = Gid, size = Size,
                atime = ATime, mtime = MTime, ctime = CTime, inode = Inode,
                major_device = Dev, minor_device = Rdev}) ->
    maps:filter(fun(_, Value) -> is_integer(Value) end,
                #{mode => Mode, nlink => Links, uid => Uid, gid => Gid, size => Size,
                  atime => ATime, mtime => MTime, ctime => CTime,
                  ino => Inode, dev => Dev, rdev => Rdev}).

case_of({copy, Case, _, _}) -> Case;
case_of({count, Case, _}) -> Case;
case_of(Case) -> Case.

%% A file request's reply. Its error comes from a file server or the
%% release, whose names the protocol may lack; one it lacks is eio.
file_reply(C, Case, Slot, {error, Errno}) ->
    checked_reply(C, Case, Slot, {error, Errno}, {error, eio});
file_reply(C, Case, Slot, Value) ->
    reply(C, Case, Slot, Value).

%% A carried getattr of Open, relayed to the open's description, its request
%% waiting under the record's tag, or refused ebadf.
record_getattr(#core{opens = Opens, pending = Pending} = C, Tag, R, Op, Open) ->
    case maps:find(Open, Opens) of
        {ok, {Desc, _Kind, _Access}} ->
            {C#core{pending = Pending#{{record, Tag} => {record, Tag, R, Op}}}, [{getattr, Desc, {record, Tag}}]};
        error ->
            {C, [record_reply(Tag, R, Op, {error, ebadf})]}
    end.

%% A carried record's answer from its description: a getattr's attributes as the
%% record's reply names them, and the tree's device beside them.
record_done(Tag, R, Op, {ok, #file_info{major_device = Dev} = Info}) ->
    record_reply(Tag, R, Op, {ok, attr(Info), field(Dev)});
record_done(Tag, R, Op, {error, Errno}) ->
    record_reply(Tag, R, Op, {error, Errno});
record_done(Tag, R, Op, _Other) ->
    record_reply(Tag, R, Op, {error, eio}).

%% The reply to carried record R, tagged Tag, of operation Op, as the port hands it
%% to the core; R is none for bytes that are no record, whose reply is einval, an
%% error with no record's grammar to hold it to. A reply the record's grammar does
%% not hold, a field past its bound, is eoverflow, as done/4 answers a stat's, and an
%% errno the protocol lacks eio, so no value is ever cut to fit its field.
record_reply(Tag, none, Op, {error, einval} = Refused) ->
    {file_record_reply, Tag, Op, erx_file_record:encode_reply(caller, none, Refused)};
record_reply(Tag, R, Op, Reply) ->
    Held = case erx_file_grammar:decode_reply(caller, R, Reply) of
               {ok, Reply} -> Reply;
               {error, eio} when element(1, Reply) =:= ok -> {error, eoverflow};
               {error, eio} -> {error, eio}
           end,
    {file_record_reply, Tag, Op, erx_file_record:encode_reply(caller, R, Held)}.

%% A carried record's operation, its bytes' first 16 bits: the core carried only a
%% record it decoded, so they are there.
op_of(<<Op:16/little, _/binary>>) -> Op.

%% A getattr's attributes from the description's record: each field that holds a
%% value is marked valid, any other is 0. The file's number is the qid's path, its
%% inode; times are whole seconds, as stat/1 gives them.
attr(#file_info{mode = Mode, links = Links, uid = Uid, gid = Gid, size = Size, atime = ATime, mtime = MTime,
                ctime = CTime, inode = Inode, minor_device = Rdev}) ->
    Fields = [{mode, Mode}, {nlink, Links}, {uid, Uid}, {gid, Gid}, {rdev, Rdev}, {atime, ATime},
              {mtime, MTime}, {ctime, CTime}, {ino, Inode}, {size, Size}],
    #{valid => [Name || {Name, Value} <- Fields, is_integer(Value)],
      mode => field(Mode), uid => field(Uid), gid => field(Gid), nlink => field(Links), rdev => field(Rdev),
      qid => {0, 0, field(Inode)}, size => field(Size), blksize => 0, blocks => 0,
      atime => {field(ATime), 0}, mtime => {field(MTime), 0}, ctime => {field(CTime), 0}, btime => {0, 0},
      gen => 0, data_version => 0}.

field(Value) when is_integer(Value) -> Value;
field(_Absent) -> 0.

%% A kill of Signal on Slot of the target reach/2 found: esrch beyond the
%% program's reach, eperm for a signal of the session's job control, and
%% otherwise the signal carried out.
kill(C, Slot, none, _Signal) ->
    reply(C, kill, Slot, {error, esrch});
kill(C, Slot, Reached, Signal) ->
    case job_control(Reached, Signal) of
        true -> reply(C, kill, Slot, {error, eperm});
        false -> carry_out(C, Slot, Reached, Signal)
    end.

%% Whether the session's job control owns Signal for the target: a signal
%% whose default action in the signal table is stop or continue, but for
%% the sigtstp a program raises for itself.
job_control(self, sigtstp) -> false;
job_control(_Reached, Signal) -> lists:member(erx_abi_signals:default_action(Signal), [stop, continue]).

%% A kill's signal carried out: sigkill stops the program itself, any other
%% signal is its report; a running child's handler carries out its own; a
%% child that has ended but not been waited for takes nothing.
carry_out(C, Slot, self, sigkill) ->
    {C1, Stop} = stop(C, ?STOP_STATUS),
    {C2, Sent} = reply(C1, kill, Slot, ok),
    {C2, Stop ++ Sent};
carry_out(C, Slot, self, Signal) ->
    signal_self(C, Slot, Signal);
carry_out(C, Slot, {child, Handler}, Signal) ->
    {C1, Sent} = reply(C, kill, Slot, ok),
    {C1, [{signal_child, Handler, Signal, C#core.pid} | Sent]};
carry_out(C, Slot, ended, _Signal) ->
    reply(C, kill, Slot, ok).

%% A kill of the program itself: its report, then the reply, so the program
%% takes the signal before its kill returns.
signal_self(#core{pid = Pid} = C, Slot, Signal) ->
    {C1, Report} = queued(C, {erx_prog, 1, {signal, Signal, Pid}}),
    {C2, Sent} = reply(C1, kill, Slot, ok),
    {C2, Report ++ Sent}.

%% The end of the child Handler serves, told by its handler's exit, Reason.
%% A handler the record does not hold is none of the program's, and a child
%% that ended has had its end told. A child still starting, whose handler
%% ended before it answered the start, was never the program's: it leaves the
%% record and the spawn is eio, as a crashed handler's start/1 is. A running
%% child's end is one more state change, reported to the program: the status
%% erx_prog:status/1 gave its handler, or for any other end of its handler
%% (a lost port, a crash, a window that failed) signaled sigkill, as a stop
%% by the session reads, so the child leaves the quota once waited for
%% (docs/design-programs.md, "A program's end").
child_down(#core{children = Children} = C, Handler, Reason) ->
    case [{Pid, Child} || Pid := #child{handler = H} = Child <- Children, H =:= Handler] of
        [{Pid, #child{state = {starting, Slot}}}] ->
            reply(C#core{children = maps:remove(Pid, Children)}, spawn, Slot, {error, eio});
        [{Pid, #child{count = N, state = running} = Child}] ->
            Status = case Reason of
                         {shutdown, {program_exit, Exit}} -> Exit;
                         _ -> {signaled, sigkill}
                     end,
            Ended = C#core{children = Children#{Pid := Child#child{count = N + 1, state = {ended, Status}}}},
            queued(Ended, {erx_prog, 1, {exit, N + 1, Pid, Status}});
        _ ->
            {C, []}
    end.

%% Step 3 of "Starting a program", validate, from the request alone: the
%% program's right to start commands (eperm), its children quota (eagain) and
%% its descriptors (spawn_fds/2, ebadf). The programs quota is the port
%% driver's, whose refusal of a start past it the child's handler answers. A
%% spawn that passes resolves its path, step 4, within the same event.
spawn_asked(#core{spawn = false} = C, Slot, _Path, _Start) ->
    reply(C, spawn, Slot, {error, eperm});
spawn_asked(#core{children = Children, opens = Opens} = C, Slot, Path, #{fds := Fds} = Start) ->
    case room(Children, ?CHILDREN_QUOTA) andalso spawn_fds(Fds, Opens) of
        false ->
            reply(C, spawn, Slot, {error, eagain});
        {ok, ChildFds} ->
            {C#core{spawning = {Slot, Start#{fds := ChildFds}}},
             [{spawn_resolve, Path, program(C)}]};
        {error, Errno} ->
            reply(C, spawn, Slot, {error, Errno})
    end.

%% A spawn's descriptors as the child's start names them, each checked against
%% the requester's table: a pipe end as `{pipe, End}`, which the pipe server
%% refuses ebadf at the reservation unless the requester holds it; a dup and
%% none as they are; an open as its description and what the open is, from
%% the requester's table alone, so the child's open is on the same description
%% with the same access. ebadf for an end or open named twice, which a dup must
%% name instead, for an open the requester does not hold, and for a dup of
%% none, which names no end or open; the grammar refuses a dup of a dup. A
%% socketpair's ends are enotsup: the child's start carries one hand-off per
%% descriptor (docs/track/session, "a spawn's socketpairs").
spawn_fds(Fds, Opens) ->
    Named = [Named || {_, {Kind, _} = Named} <- Fds, Kind =:= pipe orelse Kind =:= open]
        ++ [Core || {_, {core, _, _} = Core} <- Fds],
    Shared = length(lists:usort(Named)) =/= length(Named),
    Bad = [N || {N, {open, Open}} <- Fds, not is_map_key(Open, Opens)]
        ++ [N || {N, {dup, Target}} <- Fds, not names_something(lists:keyfind(Target, 1, Fds))],
    Unsupported = [N || {N, {socketpair, _, _}} <- Fds],
    if
        Shared; Bad =/= [] -> {error, ebadf};
        Unsupported =/= [] -> {error, enotsup};
        true -> {ok, [handed(Fd, Opens) || Fd <- Fds]}
    end.

%% A spawn's descriptor as the child's start names it. A core open is the
%% requester's number in the session's file core, which this handler cannot
%% check: its share at the child's start refuses one the requester's image
%% does not hold, and the requester's label is read from its own port when
%% the start is sent (erx_prog_handler's start_child), never from the request.
handed({N, {open, Open}}, Opens) ->
    {Desc, Kind, Access} = maps:get(Open, Opens),
    {N, {open, {Desc, Kind, Access}}};
handed({N, {core, Index, Generation}}, _Opens) ->
    {N, {core_share, Generation bsl 32 bor Index}};
handed(Fd, _Opens) ->
    Fd.

%% Whether a dup's target names something to share: an end, a socketpair's
%% ends or an open, and not none.
names_something({_, {Kind, _}}) -> Kind =:= pipe orelse Kind =:= open;
names_something({_, {core, _, _}}) -> true;
names_something({_, {socketpair, _, _}}) -> true;
names_something({_, null}) -> false.

%% What the spawn's path names: a program of the boot image is reserved, step
%% 5; an Erlang command is enoexec, since a program starts none; an executable
%% file is enotsup until the filler reads it (docs/track); a refusal is the
%% resolution's own.
spawn_resolved(#core{spawning = {Slot, Start}} = C, Slot, {program, Name}) ->
    {C#core{spawning = {Slot, Start, <<"bin/", Name/binary>>}}, [reserve_child]};
spawn_resolved(C, Slot, Image) ->
    Errno = case Image of
                {command, _} -> enoexec;
                {file, _Entry, _Names} -> enotsup;
                {error, Refused} when is_atom(Refused) -> Refused
            end,
    checked_reply(C#core{spawning = none}, spawn, Slot, {error, Errno}, {error, eio}).

%% The command server's answer to the reservation: the child enters the record,
%% starting, the description of each open it is handed counts its handler as the
%% holder of one more open, and its handler is sent the start; a refusal, eagain
%% once every id is spent, is the reply. The share goes before any later clunk
%% of the requester's, the same sender's, so the requester's close never ends
%% the description under the child; and `liberx` holds a counted reference to
%% each open its spawn names until the reply (docs/design-programs.md, "Signals
%% in liberx"), so no clunk of one comes while the spawn is in flight. add_child/4 takes the child, since spawn_asked/4
%% checked the quota within the same event and the server never gives an id
%% twice.
child_reserved(C, Slot, Start, Image, {ok, Handler, Pid, Key}) ->
    {ok, #core{children = #{Pid := Child} = Children} = C1} = add_child(C, Pid, Handler, ?CHILDREN_QUOTA),
    Starting = C1#core{children = Children#{Pid := Child#child{state = {starting, Slot}}}},
    Shares = [{share, Desc, Handler} || {_, {open, {Desc, _, _}}} <- maps:get(fds, Start)],
    {Starting, Shares ++ [{start_child, Handler, Key, child_spec(C, Start, Image)}]};
child_reserved(C, Slot, _Start, _Image, {error, Errno}) when is_atom(Errno) ->
    checked_reply(C, spawn, Slot, {error, Errno}, {error, eio}).

%% The child's start as its handler builds it (erx_prog_handler:serve/1): the
%% image, the request's start, the requester's narrowed table, whole, and its
%% right to start commands, and the requester as the holder of the ends it
%% hands on (docs/design-pipes.md, "Inherited ends").
child_spec(#core{pid = Pid, table = Table, spawn = Spawn}, Start, Image) ->
    (maps:with([argv, env, cwd, sigmask, sigignore, umask, fds], Start))#{
      image => Image, spawn => Spawn, table => Table, holder => {program, Pid}}.

%% The child's handler's answer to its start: the reply that introduces the
%% child, before any report about it, or the start's refusal, after which the
%% child leaves the record; the handler then ends normal, which changes nothing.
child_started(#core{children = Children} = C, Handler, Answer) ->
    case [{Pid, Slot} || Pid := #child{handler = H, state = {starting, Slot}} <- Children, H =:= Handler] of
        [{Pid, Slot}] ->
            case Answer of
                {ok, _Offsets} ->
                    Running = C#core{children = Children#{Pid := (maps:get(Pid, Children))#child{state = running}}},
                    reply(Running, spawn, Slot, {ok, Pid});
                {error, Errno} ->
                    checked_reply(C#core{children = maps:remove(Pid, Children)}, spawn, Slot,
                                  {error, spawn_errno(Errno)}, {error, eio})
            end;
        [] ->
            {C, []}
    end.

%% A child start's refusal as the spawn's: the port driver's elimit, the
%% session's programs quota, is eagain; every other errno is the start's own.
spawn_errno(elimit) -> eagain;
spawn_errno(Errno) -> Errno.

%% Whether the record takes one more child within Quota, which never passes
%% prog_children_max, the size of liberx's child table: a child past it would end
%% the program with SIGSYS where its spawn is eagain (docs/design-programs.md,
%% "Quotas from measurements").
room(Children, Quota) ->
    map_size(Children) < min(Quota, ?ERX_PROG_CHILDREN_MAX).

%% The child Handler serves, which add_child/4 makes at most one.
served_by(Children, Handler) ->
    [Pid || Pid := #child{handler = H} <- Children, H =:= Handler].

%% The install of a pipe's next hand-off, or once both are installed the
%% reply that names the values they gave, the read end's first. Those come
%% from the session's own pipe server and driver, whose values the grammar
%% would only re-validate, so the reply is made unchecked as the handler's own.
install_end(#core{piping = {_Slot, [Hand | _], _Done}} = C) ->
    {C, [{install_end, Hand}]};
install_end(#core{piping = {Slot, [], Done}} = C) ->
    [Read, Write] = lists:reverse(Done),
    reply(C#core{piping = none}, pipe, Slot, {ok, Read, Write}).

%% The errno of a pipe's refusal: the pipe server's enfile (a quota or a
%% count limit) and eio (a refusal neither memory nor a limit explains) as
%% given, and enomem for the budget's and every other.
pipe_errno(enfile) -> enfile;
pipe_errno(eio) -> eio;
pipe_errno(_Errno) -> enomem.

%% Whom a kill or a probe of Target reaches: the program itself, a child of
%% its record, running or ended, or no one, as the program holds no signal
%% right.
reach(#core{pid = Pid}, Pid) -> self;
reach(#core{children = Children}, Target) ->
    case Children of
        #{Target := #child{handler = Handler, state = {starting, _}}} -> {child, Handler};
        #{Target := #child{handler = Handler, state = running}} -> {child, Handler};
        #{Target := #child{state = {ended, _}}} -> ended;
        #{} -> none
    end.

%% The reply Value to the request of case Request on Slot, queued behind the
%% frames already waiting. Value is the handler's own, a constant or a value
%% it bounded itself, so the frame is made unchecked: the grammar would only
%% re-validate it, and the program checks every frame it receives.
reply(C, Request, Slot, Value) ->
    queued(C, erx_prog_grammar:frame_reply(Request, Slot, Value)).

%% A reply whose Value came from beyond the handler (a file server's errno or
%% attributes), checked once against the grammar; one it refuses is answered
%% with Refused, the handler's own.
checked_reply(C, Request, Slot, Value, Refused) ->
    case erx_prog_grammar:build_reply(Request, Slot, Value) of
        {ok, Frame} -> queued(C, Frame);
        {error, _} -> reply(C, Request, Slot, Refused)
    end.

%% Frame, queued behind the frames already waiting.
queued(C, Frame) ->
    pump(enqueue(C, {frame, Frame})).

%% The next descriptor's reservation, or the start once none is left.
reserve_next(#core{todo = [{_N, {pipe, End}} | _]} = C) ->
    {C, [{inherit, End}]};
reserve_next(#core{todo = [{_N, {buffer, Peer, Bytes}} | _]} = C) ->
    {C, [{lend, Peer, Bytes}]};
%% An open handed on is an open of the program's own on its description, which
%% asks no server anything: the starter's handler had the description count
%% this handler as its holder, and this handler's end drops it.
reserve_next(#core{todo = [{N, {open, {Desc, Kind, Access}}} | Todo], made = Made, opens = Opens} = C) ->
    Open = lowest_free(0, Opens),
    reserve_next(C#core{todo = Todo, made = [{N, startup_open(Open, Kind, Access)} | Made],
                        opens = Opens#{Open => {Desc, Kind, Access}}});
%% A core open its starter's image holds asks no server anything either: the
%% start shares it in the session's file core, right after the image starts.
reserve_next(#core{todo = [{N, {core_share, _From, _Number} = Share} | Todo], made = Made} = C) ->
    reserve_next(C#core{todo = Todo, made = [{N, Share} | Made]});
%% A dup and none reserve nothing; the start passes them on.
reserve_next(#core{todo = [{N, Plain} | Todo], made = Made} = C) when Plain =:= null; element(1, Plain) =:= dup ->
    reserve_next(C#core{todo = Todo, made = [{N, Plain} | Made]});
reserve_next(#core{todo = [], window = {window, Display}} = C) ->
    {C, [{window, Display}]};
reserve_next(#core{todo = [], made = Made} = C) ->
    {C, [{start, lists:reverse(Made)}]}.

%% An open as the startup message names it: a file with its access, a
%% directory with none.
startup_open(Open, file, Access) -> {file, Open, Access};
startup_open(Open, {dir, _Place}, _Access) -> {dir, Open}.

%% Everything a refused start reserved, given back whatever the start took.
undo(#core{made = Newest}) ->
    Made = lists:reverse(Newest),
    [{hand_drop, Number} || {_, {pipe_hand, Number, _}} <- Made] ++
        [{unlend, Lease} || {_, {mem, Lease, _}} <- Made] ++
        [holder_drop].

%% Sends the queue's head when nothing is out.
pump(#core{phase = running, out = false, queue = Q} = C) ->
    case queue:peek(Q) of
        {value, {frame, Frame}} -> {C#core{out = sending}, [{send, Frame}]};
        {value, {hand, Hand}} -> {C#core{out = sending}, [{install, Hand}]};
        empty -> {C, []}
    end;
pump(C) ->
    {C, []}.

enqueue(#core{queue = Q} = C, Out) ->
    C#core{queue = queue:in(Out, Q)}.

drop_head(#core{queue = Q} = C) ->
    C#core{out = false, queue = queue:drop(Q)}.

%% A report that lists copies arrives as the pipe server's hand-off.
outgoing({pipe_hand, Number, _Term} = Hand) when ?IS_POS(Number) -> {hand, Hand};
outgoing(Report) -> {frame, {erx_prog, 1, Report}}.

holder(#core{pid = Pid}) -> {program, Pid}.

holder_errno(eexist) -> einval;
holder_errno(Errno) -> Errno.

%% Each number once, each descriptor of a starter's form, at most one buffer.
valid_fds(Fds) ->
    Numbers = [N || {N, _} <- Fds],
    lists:all(fun valid_fd/1, Fds)
        andalso length(lists:usort(Numbers)) =:= length(Fds)
        andalso length([B || {_, {buffer, _, _}} = B <- Fds]) =< 1.

valid_fd({N, {pipe, _End}}) when ?IS_FD(N) -> true;
valid_fd({N, {buffer, Peer, Bytes}}) when ?IS_FD(N), ?IS_POS(Peer), ?IS_POS(Bytes) -> true;
valid_fd({N, {open, {Desc, Kind, Access}}}) when ?IS_FD(N), is_pid(Desc) ->
    valid_kind(Kind) andalso lists:member(Access, [read, write, read_write]);
valid_fd({N, {core_share, From, Number}}) when ?IS_FD(N), ?IS_POS(From), ?IS_POS(Number) -> true;
valid_fd({N, {dup, M}}) when ?IS_FD(N), ?IS_FD(M) -> true;
valid_fd({N, null}) when ?IS_FD(N) -> true;
valid_fd(_) -> false.

valid_kind(file) -> true;
valid_kind({dir, Place}) -> is_list(Place);
valid_kind(_) -> false.

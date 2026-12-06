%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_media_volume).
-moduledoc """
A volume's process (docs/design-drives.md, "Volumes"): a temporary child of its
medium's supervisor (erx_media_medium), and the volume's mount, which is made when it
starts and ends when it ends. It runs under the memory bound of "Time and memory",
`max_heap_size` of `media_volume_bytes` in words, with `kill` and
`include_shared_binaries`, so a volume whose heap, stack and the binaries it holds
pass the bound at a collection is ended alone. It starts with `fullsweep_after` 0, so
every collection is a major one and the process has no old generation: the bound
then counts no old heap sized to the young one beside it, and no garbage, the runs
a request read and dropped among it, outlives the collection after it.

It reads its volume through the window proxy alone, each sector placed by
erx_media_table:place/3, so no request reaches a sector outside the volume. Before
it answers anything it probes the volume (erx_media_probe:format/3), mounts the
selected format if it serves it, and applies the writable rule (writable/4), so a
call made while it mounts waits for the mount. That decision is reading/2, a
function of the reads it makes, which newfs_msdos also runs over the sectors of a
format's plan (docs/design-newfs-msdos.md, "A plan, and the readers' verdict on
it"); a dirty flag with nothing behind it the process then writes clean before it
mounts the volume (cleaned/3). Its outcome is what `sN_mount` and
`sN_ro_reason` show:

* `rw`;
* `{ro, Reason}`, the writable rule's first condition that does not hold: `format`,
  `{also, Name}`, `flush` (the medium cannot flush), `dirty`, `hard_error`, `mirror`,
  `too_large` or `tree`, the last two the ownership check's (erx_fat:check/3), which
  runs only once every condition before it holds;
* `{none, Reason}`, no files: `format` for a format not served, FAT12 among them,
  `unknown`, `{flush, Reason}` for a flush that answered neither `ok` nor `enotsup`,
  or `{failed, Why}` for a probe whose read failed or a mount the format refused.

A read-only outcome's reason reads as one plain line, ro_reason/1, which the media
tree shows as `sN_ro_reason` and the volume logs once when it mounts, so status and
the log line come from the one outcome the rule gave. The media tree takes
every write in a volume to the volume's changes below, each of which answers
`erofs` unless its mount is `rw`.

**Writing.** A volume mounted `rw` holds a batch of the FAT server's changes
(erx_fat_dir) and writes it through the window proxy alone, in the batch's steps
with a flush after each (docs/design-storage.md, "Durability"): before the first
change after the mount the dirty flag's plan, and then each batch at `fsync`, 5 s
after a change while changes wait, whenever a change answers `full` because the
batch's room (erx_fat_dir:new/2, batch_room/0) does not hold it, after which the change runs again on the empty
batch, and at the volume's finish, its last batches and the clean bit: at
finish/1, or when its process ends without one. Every change reaches the batch
through batched/2, which writes the bytes the change put in clusters
(erx_fat_dir:sent/1) before the change answers; the batch holds the rest of it.
A write or flush that fails ends
the volume, `{shutdown, {failed, Why}}`, so every request after answers `eio` and
the medium mounts read-only as dirty when it next mounts. The changes are calls,
each naming its file or directory by its qid path: create/3 and create/4, mkdir/3, write/4,
truncate/3, setattr/3, remove/3, rmdir/3, rename/5 and fsync/1; a volume mounted
`ro` answers each `erofs`.

**Files by fid** (docs/design-storage.md, "File identity and version"). A node's
identity is the medium's where the medium gives one: the root's, and a directory's,
its first cluster (erx_fat:key/1), so a directory's qid path follows from the medium
and a directory no holder names is still named by its path (directory/2). A file's
key is where its entry lies, which a rename moves, so a file's path is drawn and kept
while it is held. The volume keeps a table of the nodes fids name, each under its qid
path with the set of its holders, and beside it a key from where a file's entry lies
to the path of the file there. A holder is the tree's owner, which holds each node a
callback of its tree answered for a grant until none of the grant's opens names it
and then forgets it (erx_fs, `forget/2`): every named answer, of root/1, walk/3,
create/3 and mkdir/3, adds its caller to the node's holders, and forget/2 takes the
caller away. One owner serves every grant of the tree, so an open's node is held by
the open's handle alone: hold/2 adds a holder of the open's own, its process and a
reference, which only its release/3 at the handle's clunk takes away, so one
grant's forget never lets go a node another grant's open reads. A process's end
takes it and its holds from every node, so no client's opens or walks can leave a
node held after the grant lets it go or the owner ends. The mount holds the
root. A node no holder names leaves the table, so a file walked
again after its last clunk may get a new path, and a listing answers the path the
table has for a file's name or one drawn for it alone; a directory has one path
however often it is walked. A rename moves a file's key and a
removal drops it, so a name made later in the same place is another file with a
path of its own. A removed file or directory stays in the table, out of the key, its
chain kept, until its last holder forgets it; then its chain goes to the next
batch's release, so no cluster a held node had names another node. A removed file
reads, writes and takes setattr through its path as before, publishing no entry; a
removed directory still answers its attributes and its listing, of no names, and a
walk from it, or a change in it, answers `enoent`.
Since a directory's cluster may be named by any entry, a crafted one or one in a
cluster since reused, a walk that finds a held directory at any entry but its own
answers `enoent` (named_at/3), so no two entries lead to one held node. The table is
counted in holds, one holder's on one node, a removed file's among them: at most
table_max/0, as many as fit a quarter of the volume's memory bound, and it evicts
none: a root, walk, create or mkdir that would add a hold to a full table answers
`enfile` and changes nothing, while a holder that already holds the node it names
adds none. A holder's process is watched from its first hold to its last, so neither
the nodes, nor the holders each node records, nor the holders the volume watches
outnumber the holds, however many grants come and go.

The formats served are FAT16 and FAT32, through the FAT server (erx_fat), and EROFS,
through its volume module (erx_media_erofs), which reads the image through the
volume's block source (erx_media_blocks) over the window proxy, holds no table of
nodes and answers every change `erofs`; no format falls back to another. Every byte
of the volume is untrusted, and its label, serial and link texts reach no sink here:
the media tree shows them through the field escape, and a client reads a link's text
as the bytes they are.

Its last request is finish/1 ("Finishing a volume"), the volume's one admission
barrier: the process takes its requests one at a time, so every request sent before
the finish is answered before it. A writable volume then writes what it holds, every
chain a removed file kept released and its last batches with the clean bit
(last_batch/1), and has the window flush; a read-only volume, or one that mounted no
files, has nothing to write. From then the volume is finished: every later request,
a second finish among them, answers `eio` without reaching its format, while
outcome/1 and root_path/1, which only describe the mount, still answer.

Once mounted it serves its files to the media tree (erx_media_tree, "The media tree"):
root/1, walk/3, attr/2, list/2 and page/5 are calls, each naming a node by its FAT
node and its qid path (path/0), and a read is a waiting request whose keeper is this process,
answered as soon as its sectors are read. The calls carry no timer, as "Time and
memory" has it: they end when the volume answers or ends, and a volume that has ended,
or that mounted no files, answers `eio`.

A qid path is the volume's mount number, drawn from the media domain's counter
(new_mounts/0) when the process starts, whether or not it serves files, in its high
24 bits, and in its low 40 the node's number in this mount ("Identity"): the root's
0, a directory's its first cluster plus one, so no cluster a medium names, 0
included, gives the root's number, and a file's drawn in order and never twice above
every directory's, from 2^32 + 1. So no file's path names two files while the media
domain lives, and a medium mounted again is another set of files. A directory's
path names a later directory made in its cluster once the first is removed and no
hold keeps its chain, the price of naming a directory nothing holds, since FAT
keeps no generation; a change in a directory nothing holds acts only on a node a
hold names at the entry it finds (directory/2), so a stale path moves or removes
no other node. root_path/1
answers the root's path for any outcome, which the listing of the drive's
directory shows for `sN`. A mount past the 24 bits' last number is
`{none, {failed, enfile}}` and has no path, and a node past the 40 bits' last
number answers `enfile`.
""".

-behaviour(gen_server).

-export([start_link/2, outcome/1, reading/2, writable/4, ro_reason/1, new_mounts/0, freeze_mounts/0, frozen/0]).
-export([root/1, root_path/1, walk/3, attr/2, list/2, page/5, readlink/2, finish/1]).
-export([create/3, create/4, mkdir/3, write/4, append/3, truncate/3, setattr/3, remove/3, rmdir/3, unlink_node/4, rename/5, fsync/1,
         forget/2, hold/2, open_create/4, release/3]).
-export([format_status/1, table_max/0]).
-export([init/1, handle_continue/2, handle_call/3, handle_cast/2, handle_info/2, terminate/2]).
-export_type([outcome/0, mount/0, path/0, reads/0, hold/0]).

-include("erx_fs_waits.hrl").
-include("generated/erx_abi.hrl").

-define(MOUNT_BITS, 24).
-define(NODE_BITS, 40).
%% The first number drawn for a file, above every directory's, a first cluster of 32 bits
%% plus one ("A qid path").
-define(FIRST_DRAWN, (1 bsl 32 + 1)).
%% Where the media domain's mount counter lies (new_mounts/0), and its two slots: the
%% last number drawn, and whether the media service has frozen (freeze_mounts/0), 1 once
%% it has.
-define(MOUNTS, {?MODULE, mounts}).
-define(LAST_MOUNT, 1).
-define(FROZEN, 2).
-define(MOUNT_SLOTS, 2).
%% The heap words the dearest hold costs, a file's first (docs/design-drives.md, "Time
%% and memory"): its entry, FAT node with the chain position a read leaves in it
%% (fat_read/4) and key, its slots in both maps, its holder's slot, and the watch of a
%% grant that holds nothing else, its slot and monitor reference.
%% (erx_media_volume_write_tests checks the table full against its share.)
-define(HOLD_WORDS, 54).

%% The formats the media domain writes on a drive: FAT alone, the format table's one
%% row that writes and is served here (docs/design-drives.md, "The writable rule").
-define(WRITTEN, [fat]).
%% A batch commits when a change answers `full` (docs/design-storage.md, "A batch's
%% room"), and 5 s after a change while changes wait.
-define(BATCH_DELAY_MS, 5000).
%% The largest file FAT holds: 4 GiB less one byte.
-define(FILE_MAX, 16#ffffffff).

%% `rw_once_clean` is the rule's answer for a FAT volume whose dirty flag has nothing
%% behind it: writable once the volume's process has written the flag clean
%% (cleaned/3), which turns it into `rw` or `{ro, dirty}` before any outcome is shown.
-type mount() :: rw | rw_once_clean
               | {ro, format | {also, erx_media_probe:name()} | flush | dirty | hard_error | mirror
                      | too_large | tree}
               | {none, format | unknown | {flush, atom()} | {failed, term()}}.
-type outcome() :: #{format := erx_media_probe:name() | unknown, mount := mount(),
                     fat => erx_fat_read:fat_type(), label => binary() | none,
                     serial => non_neg_integer() | binary() | none}.
-type path() :: 0..16#ffffffffffffffff.
%% A hold of a node for an open's handle (hold/2): the process it was made for and a
%% reference of its own.
-opaque hold() :: {pid(), reference()}.
%% The reads a volume's decision makes (reading/2): one sector, a run of sectors in
%% one request, the most sectors a run may hold, the mount's one flush, and the
%% volume's block source for an EROFS image, which the volume's process gives and
%% newfs_msdos, whose sectors hold FAT alone, does not.
-type reads() :: #{read := erx_media_probe:read_sector(),
                   read_run := fun((non_neg_integer(), pos_integer()) -> {ok, binary()} | {error, term()}),
                   run_max := pos_integer(),
                   flush := fun(() -> ok | {error, term()}),
                   blocks => erx_erofs:source()}.
%% A node as the media tree holds it: its kind and qid path beside the format's node.
-type named() :: {ok, dir | file | link, path()}.
-type errno() :: enoent | enotdir | eisdir | eio | enfile | erofs | erx_fat_dir:error().

-doc """
Starts the process of Volume, an entry erx_media_table:read/2 answered, over the
window proxy Proxy, linked to the caller, the medium's supervisor.
""".
-spec start_link(pid(), erx_media_table:volume()) -> {ok, pid()}.
start_link(Proxy, #{first := _, length := _} = Volume) when is_pid(Proxy) ->
    gen_server:start_link(?MODULE, {Proxy, Volume}, [{spawn_opt, erx_media_medium:spawn_options()}]).

-doc """
Makes the media domain's mount counter, whose first number is 1, so that no volume's
path has mount number 0, the media tree's own; erx_media_sup makes it once per
incarnation, before any volume starts.
""".
-spec new_mounts() -> ok.
new_mounts() ->
    persistent_term:put(?MOUNTS, atomics:new(?MOUNT_SLOTS, [{signed, false}])).

-doc """
Closes the media domain's mount counter for the rest of its incarnation, the first
step of the media service's freeze (erx_media_drive:freeze/1): every volume that starts
afterwards, under whichever drive process, draws no mount number and serves no files,
its outcome `{none, {failed, erofs}}`, and no raw process starts (frozen/0), so a
medium put in after the freeze takes no write the machine's end would lose. A volume
that drew its number before belongs to a drive process that already ran, which the
freeze then finishes.
""".
-spec freeze_mounts() -> ok.
freeze_mounts() ->
    atomics:put(persistent_term:get(?MOUNTS), ?FROZEN, 1).

-doc """
Whether the media service has frozen (freeze_mounts/0): a drive process asks it before
it starts a raw process, and refuses raw access once it has (erx_media_drive).
""".
-spec frozen() -> boolean().
frozen() ->
    atomics:get(persistent_term:get(?MOUNTS), ?FROZEN) =:= 1.

-doc "The root directory of the volume Pid's files.".
-spec root(pid()) -> named() | {error, errno()}.
root(Pid) -> call(Pid, {root, self()}).

-doc """
The qid path of the volume Pid's root, whatever its outcome: `eio` once it has ended,
`enfile` for a mount past the counter's last number, `erofs` for one after the freeze
(freeze_mounts/0).
""".
-spec root_path(pid()) -> {ok, path()} | {error, eio | enfile | erofs}.
root_path(Pid) -> call(Pid, root_path).

-doc "The entry named Name of directory Dir of the volume Pid.".
-spec walk(pid(), path(), binary()) -> named() | {error, errno()}.
walk(Pid, Dir, Name) -> call(Pid, {walk, Dir, Name, self()}).

-doc "The attributes (erx_fat:attr/1) and qid path of the node at Path.".
-spec attr(pid(), path()) -> {ok, map(), path()} | {error, errno()}.
attr(Pid, Path) -> call(Pid, {attr, Path}).

-doc """
How directory Dir is listed: an EROFS volume answers its entries whole, as its open
reads them, each name, its kind and its qid path; a FAT volume answers `paged`, and
its listing is read a page at a time by page/5 (docs/design-storage.md, "Listing").
""".
-spec list(pid(), path()) -> {ok, paged | [{binary(), dir | file | link, path()}]} | {error, errno()}.
list(Pid, Dir) -> call(Pid, {list, Dir}).

-doc """
A page of FAT directory Dir's listing from slot From: at most min(Max,
`media_list_entries`) names, each with its kind, its qid path and the offset of the
page after it, and the directory's end, End when the caller knows it, found afresh
when it is `unknown` (erx_fat:page/5, erx_fat:dir_end/2).
""".
-spec page(pid(), path(), non_neg_integer(), pos_integer(), non_neg_integer() | unknown) ->
          {ok, [{binary(), dir | file | link, path(), pos_integer()}], non_neg_integer()} | {error, errno()}.
page(Pid, Dir, From, Max, End) -> call(Pid, {page, Dir, From, Max, End}).

-doc "The text of the link at Path, which only an EROFS volume serves.".
-spec readlink(pid(), path()) -> {ok, binary()} | {error, errno()}.
readlink(Pid, Path) -> call(Pid, {readlink, Path}).

-doc """
Finishes the volume Pid: `ok` once every request before it is answered and what a
writable volume holds is written and flushed; the first failure of those writes or
the flush; or `eio` for a volume already finished or ended.
""".
-spec finish(pid()) -> ok | {error, atom()}.
finish(Pid) -> call(Pid, finish).

-doc "A new empty file Name in the directory at Dir: create/4 refusing a name already there.".
-spec create(pid(), path(), binary()) -> named() | {error, errno()}.
create(Pid, Dir, Name) -> create(Pid, Dir, Name, refuse).

-doc """
The file Name in the directory at Dir, as one decision: a new empty file when the name
is free; for a regular file already there, `eexist` when Existing is `refuse`, else
that file, emptied first when Existing is `truncate`; `eisdir` for a directory there,
`eexist` when Existing is `refuse`. Only an answered file is held for the caller, so
no refusal leaves a hold behind.
""".
-spec create(pid(), path(), binary(), refuse | open | truncate) -> named() | {error, errno()}.
create(Pid, Dir, Name, Existing) when Existing =:= refuse; Existing =:= open; Existing =:= truncate ->
    call(Pid, {create, Dir, Name, Existing, self()}).

-doc "A new empty directory Name in the directory at Dir.".
-spec mkdir(pid(), path(), binary()) -> named() | {error, errno()}.
mkdir(Pid, Dir, Name) -> call(Pid, {mkdir, Dir, Name, self()}).

-doc "Bytes written to the file at Path from Offset: the count written.".
-spec write(pid(), path(), non_neg_integer(), binary()) -> {ok, non_neg_integer()} | {error, errno()}.
write(Pid, Path, Offset, Bytes) -> call(Pid, {write, Path, Offset, Bytes}).

-doc "Bytes written at the end of the file at Path: the count written and the offset it was written at.".
-spec append(pid(), path(), binary()) -> {ok, non_neg_integer(), non_neg_integer()} | {error, errno()}.
append(Pid, Path, Bytes) -> call(Pid, {append, Path, Bytes}).

-doc "The file at Path cut or grown to Size bytes.".
-spec truncate(pid(), path(), non_neg_integer()) -> ok | {error, errno()}.
truncate(Pid, Path, Size) -> call(Pid, {truncate, Path, Size}).

-doc "The file at Path given the time `mtime` and the attribute `read_only` Changes holds.".
-spec setattr(pid(), path(), #{mtime => integer(), read_only => boolean()}) -> ok | {error, errno()}.
setattr(Pid, Path, Changes) -> call(Pid, {setattr, Path, Changes}).

-doc "File Name of the directory at Dir removed.".
-spec remove(pid(), path(), binary()) -> ok | {error, errno()}.
remove(Pid, Dir, Name) -> call(Pid, {remove, Dir, Name}).

-doc "Empty directory Name of the directory at Dir removed.".
-spec rmdir(pid(), path(), binary()) -> ok | {error, errno()}.
rmdir(Pid, Dir, Name) -> call(Pid, {rmdir, Dir, Name}).

-doc """
Name of the directory at Dir removed, a file as remove/3 removes it and a directory
as rmdir/3, only while it still names the node at Path; `enoent` otherwise.
""".
-spec unlink_node(pid(), path(), binary(), path()) -> ok | {error, errno()}.
unlink_node(Pid, Dir, Name, Path) -> call(Pid, {unlink_node, Dir, Name, Path}).

-doc "Name From of the directory at FromDir renamed To in the directory at ToDir.".
-spec rename(pid(), path(), binary(), path(), binary()) -> ok | {error, errno()}.
rename(Pid, FromDir, From, ToDir, To) -> call(Pid, {rename, FromDir, From, ToDir, To}).

-doc "Every change the volume holds written to the medium.".
-spec fsync(pid()) -> ok | {error, errno()}.
fsync(Pid) -> call(Pid, fsync).

-doc """
The caller no longer holds the node at Path: no fid of its names it (erx_fs,
`forget/2`). A cast, so it reaches the volume before the caller's later calls; a
path the caller does not hold changes nothing.
""".
-spec forget(pid(), path()) -> ok.
forget(Pid, Path) -> gen_server:cast(Pid, {forget, Path, self()}).

-doc """
A hold of the node at Path of its own, for an open's handle: the calling process and
a reference, so the node stays in the table until release/3 lets this hold go, or
the calling process ends, whatever the caller's other holds of it. One owner serves
every grant of a tree, so the holds of its walks are every grant's, and an open's
node is kept by the open alone. `enoent` for a path the table no longer holds,
`enfile` once the table has no room. The walk's hold of the calling process passes to
the new hold, so an open costs the table no hold beside its walk's; that is right
because the volume's one caller, erx_fs_owner, holds a walk for one record only. An EROFS volume
keeps no table and answers a hold that holds nothing.
""".
-spec hold(pid(), path()) -> {ok, hold()} | {error, errno()}.
hold(Pid, Path) ->
    Hold = new_hold(),
    case call(Pid, {hold, Path, Hold}) of
        ok -> {ok, Hold};
        {error, _} = Refused -> Refused
    end.

-doc """
The file Name in the directory at Dir, as create/4 makes or opens it, held by a hold
of its own for the open's handle, as hold/2 answers one, rather than by the caller:
the hold is taken in the step that makes the file, so no refusal follows a change.
""".
-spec open_create(pid(), path(), binary(), open | truncate | refuse) ->
          {ok, file, path(), hold()} | {error, errno()}.
open_create(Pid, Dir, Name, Existing) when Existing =:= refuse; Existing =:= open; Existing =:= truncate ->
    Hold = new_hold(),
    case call(Pid, {create, Dir, Name, Existing, Hold}) of
        {ok, file, Path} -> {ok, file, Path, Hold};
        {error, _} = Refused -> Refused
    end.

-doc "The hold/2 answered at Path let go, a cast as forget/2 is.".
-spec release(pid(), path(), hold()) -> ok.
release(Pid, Path, Hold) -> gen_server:cast(Pid, {forget, Path, Hold}).

%% A hold of its own for the calling process.
new_hold() -> {self(), make_ref()}.

call(Pid, Request) ->
    try gen_server:call(Pid, Request, infinity) catch exit:_Ended -> {error, eio} end.

-doc "The volume's outcome, once its probe and mount are done.".
-spec outcome(pid()) -> outcome().
outcome(Pid) ->
    gen_server:call(Pid, outcome, infinity).

-doc """
The writable rule (docs/design-drives.md, "The writable rule") for a volume of the
selected format Format, on which the probe also found the written formats Also, and
whose format's own state Own answers (`ok`, a reason, or `{none, Why}` for a
check that could not read the volume): `rw` when every condition holds, else
`{ro, Reason}` for the first that does not, or `{none, {flush, Reason}}` for a flush
that answered anything but `ok` or `enotsup`, which refuses the mount with nothing
written. Flush sends the mount's one flush; it is called only once the first two
conditions hold, and before anything is written; Own only once the flush answered
`ok`.
""".
-spec writable(erx_media_probe:name(), [erx_media_probe:name()], fun(() -> ok | {error, term()}),
               fun(() -> ok | rw_once_clean | atom() | {none, term()})) -> mount().
writable(Format, Also, Flush, Own) ->
    case {lists:member(Format, ?WRITTEN), Also} of
        {false, _} -> {ro, format};
        {true, [Name | _]} -> {ro, {also, Name}};
        {true, []} -> flushed(Flush(), Own)
    end.

flushed(ok, Own) ->
    case Own() of
        ok -> rw;
        rw_once_clean -> rw_once_clean;
        {none, _} = Refused -> Refused;
        Reason -> {ro, Reason}
    end;
flushed({error, enotsup}, _Own) -> {ro, flush};
flushed({error, Reason}, _Own) when is_atom(Reason) -> {none, {flush, Reason}};
flushed(_Malformed, _Own) -> {none, {flush, eio}}.

-doc """
The reason a read-only outcome gives, as one plain line for `sN_ro_reason` and the
mount's log line; `none` for an outcome that is not read-only. A format's name is an
atom of the probe's closed set, never a byte of the medium.
""".
-spec ro_reason(outcome()) -> binary() | none.
ro_reason(#{format := Format, mount := {ro, Reason}}) -> reason(Format, Reason);
ro_reason(#{mount := _NotReadOnly}) -> none.

reason(Format, format) -> <<"erXos does not write ", (atom_to_binary(Format))/binary>>;
reason(_Format, {also, Name}) -> <<"a ", (atom_to_binary(Name))/binary, " signature is also on the volume">>;
reason(_Format, flush) -> <<"the medium cannot flush">>;
reason(_Format, dirty) -> <<"the FAT's dirty flag is set">>;
reason(_Format, hard_error) -> <<"the FAT's hard-error flag is set">>;
reason(_Format, mirror) -> <<"the volume's FATs are not mirrored">>;
reason(_Format, too_large) -> <<"the volume has more clusters than the ownership check holds">>;
reason(_Format, tree) ->
    <<"a cluster is reached twice, a chain reaches a free cluster, or a directory's .. does not name its parent">>.

%% The process ---------------------------------------------------------------------

-doc false.
init({Proxy, Volume}) ->
    %% The medium's supervisor ends the volume with shutdown, which runs its finish
    %% unless finish/1 ran it.
    process_flag(trap_exit, true),
    {ok, #{proxy => Proxy, volume => Volume, finished => false, batch => read_only, dirty => false,
           timer => none, places => #{}, nodes => #{}, holders => #{}, next => ?FIRST_DRAWN, table_max => table_max()},
     {continue, mount}}.

-doc false.
handle_continue(mount, #{proxy := Proxy, volume := #{length := Length} = Volume} = State) ->
    case new_mount() of
        {ok, Mount} ->
            Started = erlang:monotonic_time(millisecond),
            %% The most sectors one window request carries, for the volume's reads
            %% and the batches' writes.
            RunMax = erx_media_medium:run_sectors(erx_media_medium:window(Proxy, info)),
            Mounting = State#{run_max => RunMax},
            %% The block source takes the medium's own read and places each run
            %% itself, so it is never handed read_run, whose runs are placed already.
            Reads = #{read => fun(Sector) -> read_run(Proxy, Volume, Sector, 1) end,
                      read_run => fun(First, Count) -> read_run(Proxy, Volume, First, Count) end,
                      run_max => RunMax,
                      flush => fun() -> erx_media_medium:window(Proxy, flush) end,
                      blocks => erx_media_blocks:source(medium_read(Proxy), Volume, RunMax)},
            {Decided, Files} = reading(Reads, Length),
            Outcome = cleaned(Decided, Files, Mounting),
            log_mount(Volume, Outcome, erlang:monotonic_time(millisecond) - Started),
            {noreply, serving(Files, Mounting#{outcome => Outcome, mount => Mount})};
        {none, Why} ->
            Outcome = #{format => unknown, mount => {none, {failed, Why}}},
            {noreply, State#{outcome => Outcome, mount => {none, Why}, fat => none}}
    end.

-doc false.
handle_call(outcome, _From, #{outcome := Outcome} = State) ->
    {reply, Outcome, State};
handle_call(root_path, _From, #{mount := {none, Why}} = State) ->
    {reply, {error, Why}, State};
handle_call(root_path, _From, #{mount := Mount} = State) ->
    {reply, {ok, Mount bsl ?NODE_BITS}, State};
handle_call(finish, _From, #{finished := false} = State) ->
    {reply, finished(State), State#{finished := true}};
handle_call(Request, _From, State) ->
    case answer_of(Request, State) of
        {Reply, {stop, Why}} -> {stop, Why, Reply, State};
        {Reply, Next} -> {reply, Reply, Next}
    end.

%% A request on the volume's files, a call or a write the volume keeps: its answer
%% and the volume's next state, or {stop, Why} where a write failed, which ends the
%% volume.
answer_of(_Request, #{finished := true} = State) ->
    {{error, eio}, State};
answer_of({hold, _Path, _Hold}, #{erofs := _} = State) ->
    {ok, State};
answer_of(Request, #{erofs := Tree} = State) ->
    {erx_media_erofs:request(Request, Tree), State};
answer_of(_Files, #{fat := none} = State) ->
    {{error, eio}, State};
answer_of(Request, State) ->
    try request(Request, State)
    catch
        throw:{?MODULE, refused, Errno} -> {{error, Errno}, State};
        %% Refused after a part of the change was committed: the state as that part left it.
        throw:{?MODULE, refused_after, Errno, Partial} -> {{error, Errno}, Partial};
        throw:{?MODULE, failed, Why} -> {{error, eio}, {stop, {shutdown, {failed, Why}}}}
    end.

-doc """
The most holds the table holds: a quarter of the volume's memory bound at what a
collection counts for the dearest hold (erx_media_medium:memory_costs/0), which the
volume keeps from its start.
""".
-spec table_max() -> pos_integer().
table_max() ->
    #{bound := Bound, heap_word := Word} = erx_media_medium:memory_costs(),
    floor(Bound / 4 / (?HOLD_WORDS * Word)).

%% The room of the volume's batch: three eighths of its memory bound, each item it
%% holds costed at what a collection counts for it (erx_media_medium:memory_costs/0;
%% docs/design-drives.md, "Time and memory").
batch_room() ->
    #{bound := Bound} = Costs = erx_media_medium:memory_costs(),
    erx_fat_alloc:room(Bound * 3 / 8, Costs).

-doc false.
%% A finished volume changes nothing more, whatever the cast.
handle_cast(_Cast, #{finished := true} = State) ->
    {noreply, State};
handle_cast({forget, Path, Holder}, State) ->
    effect(fun() -> forgotten(Path, Holder, State) end, State);
handle_cast(_Other, State) ->
    {noreply, State}.

%% A read or a write is a request the volume keeps for the media tree as its own work
%% on the medium (`{work, Volume, Request}`), answered once its sectors are read or its
%% change is made, a write as its call would be (answer_of/2) with the offset it wrote at;
%% a flush that follows its answer finds nothing to flush.
-doc false.
handle_info(?ERX_FS_WAIT({_Grant, Alias}, Request), #{finished := false} = State)
  when element(1, Request) =:= write; element(1, Request) =:= append ->
    {Reply, Next} = answer_of(Request, State),
    Alias ! ?ERX_FS_ANSWER(Alias, written(Request, Reply)),
    case Next of
        {stop, Why} -> {stop, Why, State};
        _ -> {noreply, Next}
    end;
handle_info(?ERX_FS_WAIT({_Grant, Alias}, _Request), #{finished := true} = State) ->
    Alias ! ?ERX_FS_ANSWER(Alias, {error, eio}),
    {noreply, State};
handle_info(?ERX_FS_WAIT({_Grant, Alias}, {read, Path, Offset, Count}), #{erofs := Tree} = State) ->
    Alias ! ?ERX_FS_ANSWER(Alias, erx_media_erofs:read(Path, Offset, Count, Tree)),
    {noreply, State};
handle_info(?ERX_FS_WAIT({_Grant, Alias}, {read, Path, Offset, Count}), State) ->
    {Answer, Next} = try fat_read(Path, Offset, Count, State)
                     catch throw:{?MODULE, refused, Errno} -> {{error, Errno}, State} end,
    Alias ! ?ERX_FS_ANSWER(Alias, Answer),
    {noreply, Next};
handle_info({timeout, Timer, commit}, #{timer := Timer, finished := false} = State) ->
    effect(fun() -> committed(State#{timer := none}) end, State);
handle_info({'DOWN', _Ref, process, Holder, _Why}, #{holders := Holders, finished := false} = State)
  when is_map_key(Holder, Holders) ->
    effect(fun() -> holder_ended(Holder, State) end, State);
handle_info(_Other, State) ->
    {noreply, State}.

%% A change no request answers, a commit or a holder let go: a write that fails ends
%% the volume. A finished volume makes none.
effect(Change, State) ->
    try {noreply, Change()}
    catch
        throw:{?MODULE, failed, Why} -> {stop, {shutdown, {failed, Why}}, State};
        %% A release refused after a commit (batched/2): the state the commit left.
        throw:{?MODULE, refused_after, _Errno, Partial} -> {noreply, Partial}
    end.

%% A kept write answers as the media tree's write callback does, with the offset it
%% wrote at; an append's answer already names it.
written({write, _Path, Offset, _Bytes}, {ok, Count}) -> {ok, Count, Offset};
written(_Request, Reply) -> Reply.

%% A volume its medium's supervisor stops, `shutdown`, without finish/1 finishes here
%% (last_batch/1). Any other end writes nothing more: a write that failed, a window
%% request past its deadline, which may still be on its way, so the batch from before
%% it no longer describes the medium, and a discard of the window, whose unflushed
%% changes are lost (docs/design-drives.md, "Time and memory"). A failed volume says
%% why in the log, since its end leaves the drive's status without it.
-doc false.
terminate({shutdown, {failed, Why}}, #{volume := #{number := Number}}) ->
    logger:notice("erx_media: volume s~b ended: its commit failed: ~s", [Number, erx_report:reason_name(Why)]);
terminate(shutdown, #{finished := false, batch := Batch} = State) when Batch =/= read_only ->
    try last_batch(State) catch throw:{?MODULE, _, _} -> ok; throw:{?MODULE, refused_after, _, _} -> ok end;
terminate(_Why, _State) ->
    ok.

%% A report of the volume (erx_report:status/2) shows its outcome and counts, never the
%% batch, the mount's tables or a request's bytes, so it holds no file's contents; a
%% request shows by its kind.
-doc false.
format_status(Status) -> erx_report:status(Status, #{state => fun shown/1, message => fun erx_report:reason_name/1}).

shown(#{batch := Batch, nodes := Nodes, holders := Holders} = State) ->
    (maps:with([volume, outcome, mount, dirty, next], State))#{
        batch_bytes => case Batch of read_only -> read_only; _ -> erx_fat_dir:held(Batch) end,
        nodes => map_size(Nodes), holders => map_size(Holders)};
shown(_Other) ->
    unknown.

%% The requests ------------------------------------------------------------------

request({root, Holder}, #{mount := Mount} = State) ->
    Root = Mount bsl ?NODE_BITS,
    {_Held, Node, _Holders} = entry(Root, State),
    {{ok, dir, Root}, holder_added(Root, Node, Holder, State)};
request({walk, Dir, Name, Holder}, State) ->
    named_node(fat(erx_fat:walk(directory(Dir, State), Name, view(State))), Holder, State);
request({hold, Path, Hold}, State) ->
    {_Held, Node, _Holders} = entry(Path, State),
    {ok, hold_taken(Path, Node, Hold, State)};
request({attr, Path}, State) ->
    {{ok, erx_fat:attr(node(Path, State)), Path}, State};
request({list, Dir}, State) ->
    case kind(node(Dir, State)) of
        dir -> {{ok, paged}, State};
        file -> {{error, enotdir}, State}
    end;
request({page, Dir, From, Max, Known}, State) ->
    Node = node(Dir, State),
    End = case Known of
              unknown -> fat(erx_fat:dir_end(Node, view(State)));
              _ -> Known
          end,
    Page = fat(erx_fat:page(Node, view(State), From, min(Max, ?ERX_MEDIA_LIST_ENTRIES), End)),
    {{ok, Listed}, Next} = listed(Page, [], State),
    {{ok, Listed, End}, Next};
request(_Change, #{batch := read_only} = State) ->
    {{error, erofs}, State};
request(fsync, State) ->
    {ok, committed(State)};
request({create, Dir, Name, Existing, Holder}, State) ->
    Parent = held_directory(Dir, State),
    case {erx_fat:walk(Parent, Name, view(State)), Existing} of
        {{error, not_found}, _} ->
            made(file, fun(B) -> erx_fat_dir:create(B, Parent, Name, now_s()) end, Holder, State);
        {{ok, _Node}, refuse} -> refuse(eexist);
        {{ok, Node}, _} -> opened_existing(Node, Existing, Holder, State);
        {{error, Why}, _} -> refuse(errno(Why))
    end;
request({mkdir, Dir, Name, Holder}, State) ->
    Parent = held_directory(Dir, State),
    made(dir, fun(B) -> erx_fat_dir:mkdir(B, Parent, Name, now_s()) end, Holder, State);
request({write, Path, Offset, Bytes}, State) ->
    Offset + byte_size(Bytes) =< ?FILE_MAX orelse refuse(efbig),
    #{size := Size} = erx_fat:attr(node(Path, State)),
    Grown = grown(Path, Offset, Size, State),
    {{ok, byte_size(Bytes)}, after_growth(Path, {write, Offset, Bytes}, Grown)};
request({append, Path, Bytes}, State) ->
    #{size := Size} = erx_fat:attr(node(Path, State)),
    {{ok, Count}, Next} = request({write, Path, Size, Bytes}, State),
    {{ok, Count, Size}, Next};
request({truncate, Path, Size}, State) ->
    Size =< ?FILE_MAX orelse refuse(efbig),
    #{size := Old} = erx_fat:attr(node(Path, State)),
    Grown = grown(Path, Size, Old, State),
    {ok, after_growth(Path, {truncate, Size}, Grown)};
request({setattr, Path, Changes}, State) ->
    {ok, changed(Path, {setattr, Changes}, State)};
request({remove, Dir, Name}, State) ->
    removed(fun erx_fat_dir:remove/3, held_directory(Dir, State), Name, State);
request({rmdir, Dir, Name}, State) ->
    removed(fun erx_fat_dir:rmdir/3, held_directory(Dir, State), Name, State);
request({unlink_node, Dir, Name, Path}, State) ->
    Parent = directory(Dir, State),
    Found = fat(erx_fat:walk(Parent, Name, view(State))),
    named_at(Found, Path, State),
    case kind(Found) of
        file -> removed(fun erx_fat_dir:remove/3, Parent, Name, State);
        dir -> removed(fun erx_fat_dir:rmdir/3, Parent, Name, State)
    end;
request({rename, FromDir, From, ToDir, To}, #{nodes := Nodes} = State) ->
    {Source, Target} = {directory(FromDir, State), held_directory(ToDir, State)},
    Found = fat(erx_fat:walk(Source, From, view(State))),
    Moving = erx_fat:key(Found),
    %% From a directory no hold names, only a node a hold names at this entry moves.
    is_map_key(FromDir, Nodes) orelse named_at(Found, known_path(Moving, State), State),
    {{Node, Replaced}, Next} = batched(fun(B) -> erx_fat_dir:rename(B, Source, From, Target, To) end, State),
    State1 = case Replaced of none -> Next; _ -> unnamed(Replaced, Next) end,
    {ok, held(moved(Moving, Node, State1))};
request(_Other, State) ->
    {{error, einval}, State}.

%% The name Name in directory Parent taken away by Remove(Batch, Parent, Name).
removed(Remove, Parent, Name, State) ->
    {Node, Next} = batched(fun(B) -> Remove(B, Parent, Name) end, State),
    {ok, held(unnamed(Node, Next))}.

%% A growth to Target past a file's size Size, zeroed a part at a time all the way to
%% Target, each part a change of its own of at most p9_io_max bytes, so that no change
%% sends more zeroes than one request's bytes, and the write or truncate that follows
%% adds no zeroes of its own: no change's clusters pass one request's bytes.
grown(Path, Target, Size, State) when Target > Size ->
    Part = min(Target, Size + ?ERX_P9_IO_MAX),
    grown(Path, Target, Part, after_growth(Path, {truncate, Part}, State));
grown(_Path, _Target, _Size, State) ->
    State.

%% The change Change of the file at Path after a growth's parts, each of which may
%% have committed: a refusal keeps the state the parts left.
after_growth(Path, Change, State) ->
    try changed(Path, Change, State)
    catch throw:{?MODULE, refused, Errno} -> throw({?MODULE, refused_after, Errno, State})
    end.

%% The finish --------------------------------------------------------------------

%% The finish's answer: a writable volume's last batches written, then the window's
%% flush; any other volume wrote nothing, so has nothing to flush. A write that
%% fails answers its reason, and the finished volume writes nothing more.
finished(#{outcome := #{mount := rw}, proxy := Proxy} = State) ->
    try last_batch(State) of
        _Written -> flush_answer(erx_media_medium:window(Proxy, flush))
    catch
        throw:{?MODULE, failed, Why} -> flush_answer({error, Why});
        %% A release refused after a commit: what the commits wrote is flushed, and the
        %% clean bit is not, so the volume stays dirty.
        throw:{?MODULE, refused_after, Errno, _Partial} ->
            _ = flush_answer(erx_media_medium:window(Proxy, flush)),
            {error, Errno}
    end;
finished(#{}) ->
    ok.

%% What a writable volume has not yet written, when it ever wrote: every chain a
%% removed file kept released, its last batches and the clean bit.
last_batch(#{batch := B, dirty := Dirty, nodes := Nodes} = State) ->
    Removed = [Path || Path := {removed, _, _} <- Nodes],
    case Dirty orelse erx_fat_dir:held(B) > 0 orelse Removed =/= [] of
        true -> batches_finished(marked(released_all(State)));
        false -> ok
    end.

flush_answer(ok) -> ok;
flush_answer({error, Reason}) when is_atom(Reason) -> {error, Reason};
flush_answer(_Malformed) -> {error, eio}.

%% The changes -------------------------------------------------------------------

%% The file at Path changed by Change, through its name while one leads to it, else
%% as a removed file, whose changes publish no entry; the table keeps the file as
%% the batch then leaves it.
changed(Path, Change, State) ->
    {Held, File, Holders} = entry(Path, State),
    {Changed, #{nodes := Nodes} = Next} = batched(fun(B) -> file_changed(Held, Change, B, File) end, State),
    held(Next#{nodes := Nodes#{Path := {Held, Changed, Holders}}}).

file_changed(named, {write, Offset, Bytes}, B, File) -> erx_fat_dir:write(B, File, Offset, Bytes, now_s());
file_changed(named, {truncate, Size}, B, File) -> erx_fat_dir:truncate(B, File, Size, now_s());
file_changed(named, {setattr, Changes}, B, File) -> erx_fat_dir:setattr(B, File, Changes);
file_changed(removed, {write, Offset, Bytes}, B, File) -> erx_fat_dir:write_removed(B, File, Offset, Bytes);
file_changed(removed, {truncate, Size}, B, File) -> erx_fat_dir:truncate_removed(B, File, Size);
file_changed(removed, {setattr, Changes}, B, File) -> erx_fat_dir:setattr_removed(B, File, Changes).

%% A new name made by Make(Batch): its node, held by Holder, a file's under a path drawn
%% before the change and a directory's under its cluster's, the room checked before the
%% change, so a table with no room refuses while nothing is written.
made(file, Make, Holder, State) ->
    {Path, Drawn} = fresh(State),
    {Node, Made} = batched(Make, Drawn),
    {{ok, file, Path}, held(placed(Node, Path, Holder, Made))};
made(dir, Make, Holder, State) ->
    room(State),
    {Node, Made} = batched(Make, State),
    Path = known_path(erx_fat:key(Node), Made),
    {{ok, dir, Path}, held(placed(Node, Path, Holder, Made))}.

%% The file lcreate found at its name, held for Holder, and emptied for truncate; a
%% truncate refused drops the hold again from the state it leaves when the create
%% added it, so no refusal keeps a hold it made or takes one Holder had before.
opened_existing(Node, Existing, Holder, State) ->
    kind(Node) =:= file orelse refuse(eisdir),
    {{ok, file, Path} = Reply, Held} = named_node(Node, Holder, State),
    case Existing of
        open -> {Reply, Held};
        truncate -> {Reply, emptied(Path, Holder, held_before(Path, Holder, State), Held)}
    end.

held_before(Path, Holder, #{nodes := Nodes}) ->
    case Nodes of
        #{Path := {_Held, _Node, #{Holder := []}}} -> true;
        #{} -> false
    end.

emptied(Path, Holder, HeldBefore, Held) ->
    try request({truncate, Path, 0}, Held) of
        {ok, Emptied} -> Emptied
    catch
        throw:{?MODULE, refused_after, Errno, Partial} when HeldBefore ->
            throw({?MODULE, refused_after, Errno, Partial});
        throw:{?MODULE, refused_after, Errno, Partial} ->
            throw({?MODULE, refused_after, Errno, forgotten(Path, Holder, Partial)})
    end.

%% Change(Batch) on the volume's batch, the one way a change reaches it: a change
%% that answers `full` runs again on the empty batch its commit leaves, and one even
%% that cannot hold is `eio`. Answers the change's result and the volume holding the
%% batch it answered, once the bytes the change put in clusters are written, with no
%% flush, after the dirty flag (sent/3), so no byte a change writes reaches the medium
%% before the flag, and a change refused before it writes leaves the medium as it was.
%%
%% Every refusal from here on, the change's own included, keeps the state the commit
%% left, which the medium now holds; so whatever a request must look up or check, it
%% does before it gets here, and whatever it does after cannot refuse.
batched(Change, State) ->
    batched(Change, State, first).

batched(Change, State, Try) ->
    Answer = try Change(batch(State))
             catch throw:{?MODULE, refused, Refused} -> throw({?MODULE, refused_after, Refused, State})
             end,
    case {Answer, Try} of
        {{error, full}, first} -> batched(Change, committed(State), again);
        {{error, full}, again} -> throw({?MODULE, refused_after, eio, State});
        {{error, Errno}, _} when is_atom(Errno) -> throw({?MODULE, refused_after, errno(Errno), State});
        {{ok, Result, B}, _} -> sent(Result, B, State);
        {{ok, B}, _} -> sent(ok, B, State)
    end.

sent(Result, B, State) ->
    #{proxy := Proxy, volume := Volume, run_max := RunMax} = Marked = marked(State),
    {Writes, Unsent} = erx_fat_dir:sent(B),
    answered(erx_fat_plan:sent(Writes, RunMax,
                               fun(Sector, Count, Bytes) -> placed_write(Proxy, Volume, Sector, Count, Bytes) end)),
    {Result, Marked#{batch := Unsent}}.

%% Node's name taken away, so no walk leads to it. A file or directory a holder names
%% stays in the table as removed, its chain kept, so its cluster names nothing else
%% while it is held; one no holder names has its chain go to a coming release.
unnamed(Node, #{places := Places, nodes := Nodes} = State) ->
    Key = erx_fat:key(Node),
    Path = known_path(Key, State),
    case Nodes of
        #{Path := {named, _, Holders}} when Path =/= none ->
            State#{places := maps:remove(Key, Places), nodes := Nodes#{Path := {removed, Node, Holders}}};
        #{} ->
            released(Node, State)
    end.

%% The chain of Node, which no name and no fid reaches any more, to a coming release.
released(Node, State) ->
    case erx_fat:first(Node) of
        0 -> State;
        First ->
            {ok, Freed} = batched(fun(B) -> erx_fat_dir:free(B, First) end, State),
            Freed
    end.

%% Holder added to the holders of the node at Path, Node as the volume now reads it:
%% once however often it is named, and a hold more only while the table has room for
%% one (`enfile` once it has none). A process holder is watched from its first hold.
holder_added(Path, Node, Holder, #{nodes := Nodes} = State) ->
    {Held, _Old, Holders} = entry(Path, State),
    is_map_key(Holder, Holders) orelse room(State),
    watched(Holder, State#{nodes := Nodes#{Path := {Held, Node, Holders#{Holder => []}}}}).

%% A hold/2 of the node at Path: the walk's hold of the process it is made for passes
%% to it, so an open costs the table the one hold its walk took (docs/design-drives.md),
%% and a process that holds no walk of the node adds a hold as any holder does.
hold_taken(Path, Node, {Pid, _} = Hold, #{nodes := Nodes} = State) ->
    case entry(Path, State) of
        {Held, _Old, #{Pid := []} = Holders} ->
            State#{nodes := Nodes#{Path := {Held, Node, maps:put(Hold, [], maps:remove(Pid, Holders))}}};
        _ ->
            holder_added(Path, Node, Hold, State)
    end.

%% The room for one hold more, else `enfile`.
room(#{nodes := Nodes, table_max := TableMax}) ->
    Holds = maps:fold(fun(_Path, {_Held, _Node, Holders}, Count) -> Count + map_size(Holders) end, 0, Nodes),
    Holds < TableMax orelse refuse(enfile).

watched(Holder, #{holders := Holders} = State) ->
    case process(Holder) of
        Pid when is_pid(Pid), not is_map_key(Pid, Holders) ->
            State#{holders := Holders#{Pid => erlang:monitor(process, Pid)}};
        _ ->
            State
    end.

%% The process whose end ends Holder's holds: a process holder itself, or the
%% process a hold/2 was made for; none for the mount's own hold.
process(Pid) when is_pid(Pid) -> Pid;
process({Pid, Ref}) when is_pid(Pid), is_reference(Ref) -> Pid;
process(_Holder) -> none.

%% Holder's process no longer watched once none of its holders holds a node.
unwatched(Holder, #{nodes := Nodes, holders := Holders} = State) ->
    Pid = process(Holder),
    Holding = lists:any(fun({_Held, _Node, NodeHolders}) ->
                                lists:any(fun(H) -> process(H) =:= Pid end, maps:keys(NodeHolders))
                        end, maps:values(Nodes)),
    case Holders of
        #{Pid := Ref} when not Holding ->
            erlang:demonitor(Ref, [flush]),
            State#{holders := maps:remove(Pid, Holders)};
        #{} ->
            State
    end.

%% Holder lets the node at Path go: once no holder names it, the node leaves the
%% table, and a removed file's or directory's chain goes to a coming release. A path Holder does
%% not hold changes nothing.
forgotten(Path, Holder, #{places := Places, nodes := Nodes} = State) ->
    case Nodes of
        #{Path := {Held, Node, #{Holder := []} = Holders}} when map_size(Holders) > 1 ->
            unwatched(Holder, State#{nodes := Nodes#{Path := {Held, Node, maps:remove(Holder, Holders)}}});
        #{Path := {named, Node, #{Holder := []}}} ->
            dropped(Path, State#{places := maps:remove(erx_fat:key(Node), Places)});
        #{Path := {removed, Node, #{Holder := []}}} ->
            held(released(Node, dropped(Path, State)));
        #{} ->
            State
    end.

%% The entry at Path out of the table, the one way an entry leaves it, each of its
%% holders no longer watched once it holds no other node.
dropped(Path, #{nodes := Nodes} = State) ->
    {{_Held, _Node, Holders}, Rest} = maps:take(Path, Nodes),
    lists:foldl(fun unwatched/2, State#{nodes := Rest}, maps:keys(Holders)).

%% An ended process lets go of every node it held, as a holder and through its holds.
holder_ended(Pid, #{nodes := Nodes, holders := Holders} = State) ->
    Held = [{Path, Holder} || Path := {_, _, NodeHolders} <- Nodes, Holder <- maps:keys(NodeHolders),
                              process(Holder) =:= Pid],
    lists:foldl(fun({Path, Holder}, Acc) -> forgotten(Path, Holder, Acc) end,
                State#{holders := maps:remove(Pid, Holders)}, Held).

%% Every chain a removed file or directory still keeps, released at the finish.
released_all(#{nodes := Nodes} = State) ->
    maps:fold(fun(_Path, {removed, Node, _Holders}, Acc) -> released(Node, Acc); (_Path, _Named, Acc) -> Acc end,
              State, Nodes).

%% The renamed entry, once keyed Old, now Node at its new place: a file's key moves
%% with its entry, a directory's, its cluster, stays, and a held node takes its new
%% place either way.
moved(Old, Node, #{places := Places, nodes := Nodes} = State) ->
    Path = known_path(Old, State),
    case Nodes of
        #{Path := {named, _, Holders}} when Path =/= none ->
            keyed(Node, Path, State#{places := maps:remove(Old, Places), nodes := Nodes#{Path := {named, Node, Holders}}});
        #{} ->
            State
    end.

%% The batch, once it holds a change: committed 5 s on.
held(#{timer := none} = State) ->
    State#{timer := erlang:start_timer(?BATCH_DELAY_MS, self(), commit)};
held(State) ->
    State.

%% Every change the batch holds written, batch after batch until no chain waits for
%% its release; before the first after the mount, the dirty flag's plan.
committed(#{timer := Timer} = State) ->
    _ = Timer =:= none orelse erlang:cancel_timer(Timer),
    committing(marked(State#{timer := none})).

committing(#{batch := B} = State) ->
    {Plan, B1} = planned(erx_fat_dir:commit(B)),
    applied(Plan, State),
    case erx_fat_dir:held(B1) of
        0 -> State#{batch := B1};
        _ -> committing(State#{batch := B1})
    end.

marked(#{dirty := true} = State) -> State;
marked(#{fat := Fat} = State) ->
    %% A flag that cannot be read, as a stick pulled, ends the volume as a failed write does.
    case erx_fat_alloc:dirty(erx_fat_alloc:new(erx_fat:layout(Fat))) of
        {ok, Plan} -> applied(Plan, State);
        {error, Why} -> failed(Why)
    end,
    State#{dirty := true}.

batches_finished(#{batch := B} = State) ->
    case planned(erx_fat_dir:finish(B)) of
        {Plan, finished} -> applied(Plan, State);
        {Plan, B1} -> applied(Plan, State), batches_finished(State#{batch := B1})
    end.

%% A commit's or finish's plan. A commit that fails ends the volume: an earlier plan
%% of the same commit may have reached the medium, so the batch from before the
%% request no longer describes it, and no later change may build on that batch.
planned({ok, Plan, Next}) -> {Plan, Next};
planned({error, Why}) -> failed(Why).

%% Plan written step by step through the window proxy by the plans' one writer,
%% erx_fat_plan, each step's writes and then a flush, so no write of a step reaches
%% the medium before the steps before it; each write a run of contiguous sectors,
%% at most as many as the window takes in one request.
applied(Plan, #{proxy := Proxy, volume := Volume, run_max := RunMax}) ->
    answered(erx_fat_plan:apply(Plan, RunMax,
                                fun(Sector, Count, Bytes) -> placed_write(Proxy, Volume, Sector, Count, Bytes) end,
                                fun() -> erx_media_medium:window(Proxy, flush) end)).

placed_write(Proxy, Volume, Sector, Count, Bytes) ->
    case erx_media_table:place(Volume, Sector, Count) of
        {ok, Lba} -> answered(erx_media_medium:window(Proxy, {write, Lba, Bytes}));
        {error, Why} -> failed(Why)
    end.

answered(ok) -> ok;
answered({error, Why}) -> failed(Why);
answered(Other) -> failed({unexpected, Other}).

failed(Why) -> throw({?MODULE, failed, Why}).
refuse(Errno) -> throw({?MODULE, refused, Errno}).

now_s() -> erlang:system_time(second).

%% The files --------------------------------------------------------------------

%% The volume's mount number, the next of the media domain's counter, unless the counter
%% is closed (freeze_mounts/0) or past its last number.
new_mount() ->
    Mounts = persistent_term:get(?MOUNTS),
    case atomics:get(Mounts, ?FROZEN) of
        1 -> {none, erofs};
        0 -> numbered(atomics:add_get(Mounts, ?LAST_MOUNT, 1))
    end.

numbered(Mount) when Mount < 1 bsl ?MOUNT_BITS -> {ok, Mount};
numbered(_Past) -> {none, enfile}.

%% The volume's files as its mount left them: an EROFS image's tree, its paths under
%% the mount number, which keeps no table of nodes; or the FAT server's mount with its
%% batch, the root named first. A tree whose root no longer reads serves no files, and
%% its outcome says so.
serving({erofs, Fs}, #{mount := Mount, outcome := Outcome} = State) ->
    case erx_media_erofs:tree(Fs, Mount bsl ?NODE_BITS) of
        {ok, Tree} -> State#{fat => none, erofs => Tree};
        {error, Posix} -> State#{fat => none, outcome := Outcome#{mount := {none, {failed, Posix}}}}
    end;
serving(Fat, #{outcome := Outcome} = State) ->
    Batch = case Outcome of
                #{mount := rw} -> erx_fat_dir:new(Fat, batch_room());
                #{} -> read_only
            end,
    named_root(State#{fat => Fat, batch => Batch}).

%% The root, whose number is 0, held by the mount.
named_root(#{fat := none} = State) -> State;
named_root(#{fat := Fat} = State) -> element(2, named_node(erx_fat:root(Fat), mount, State)).

batch(#{batch := B}) -> B.

%% The volume as reads see it: as the batch leaves it while one is held.
view(#{batch := read_only, fat := Fat}) -> Fat;
view(#{batch := B}) -> erx_fat_dir:view(B).

%% The table's entry at Path: {named | removed, Node, Holders}.
entry(Path, #{nodes := Nodes}) ->
    case Nodes of
        #{Path := Entry} -> Entry;
        #{} -> refuse(enoent)
    end.

%% The node at Path: a named one or a removed file's.
node(Path, State) -> element(2, entry(Path, State)).

%% The directory at Path to walk from: the table's node while a holder names it, so a
%% removed one answers enoent, and otherwise the directory its number names on the
%% medium, its first cluster less one, which every read of its chain checks
%% (erx_fat:directory/1). A path of a file the table does not hold names nothing.
%%
%% A cluster no hold keeps may since be another file's data, so a directory no hold
%% names is only walked: a change in it is the remove or rename of a node the table
%% holds named at the entry the change finds (named_at/3), checked in the same request
%% (unlink_node, a rename's source); every other change takes held_directory/2.
directory(Path, #{mount := Mount, nodes := Nodes}) ->
    Number = Path band (1 bsl ?NODE_BITS - 1),
    case Nodes of
        #{Path := {named, Node, _}} -> Node;
        #{Path := {removed, _, _}} -> refuse(enoent);
        #{} when Path bsr ?NODE_BITS =:= Mount, Number > 0, Number < ?FIRST_DRAWN ->
            erx_fat:directory({dir, Number - 1});
        #{} -> refuse(enoent)
    end.

%% The directory at Path to change in: the table's while a holder names it, else enoent.
held_directory(Path, #{nodes := Nodes}) ->
    case Nodes of
        #{Path := {named, Node, _}} -> Node;
        #{} -> refuse(enoent)
    end.

%% The path the node keyed Key has as far as the medium names it ("A qid path"): the
%% root's number is 0 and a directory's its first cluster plus one; a file's is the
%% table's while it holds the file, `none` while it does not.
known_path(root, #{mount := Mount}) -> Mount bsl ?NODE_BITS;
known_path({dir, Cluster}, #{mount := Mount}) -> (Mount bsl ?NODE_BITS) bor (Cluster + 1);
known_path({file, _, _} = Key, #{places := Places}) -> maps:get(Key, Places, none).

%% Name Found leads to the node the table holds named at Path: Found's key leads to
%% Path, and the node there lies at the entry Found was found at. A directory's key is
%% its cluster, which any entry, a crafted one or one in a cluster since reused, may
%% name; so a walk that finds a held directory anywhere but at its own entry answers
%% enoent, and no name reaches a removed node.
named_at(Found, Path, State) ->
    known_path(erx_fat:key(Found), State) =:= Path orelse refuse(enoent),
    case entry(Path, State) of
        {named, Held, _} -> erx_fat:at(Held) =:= erx_fat:at(Found) orelse refuse(enoent);
        {removed, _, _} -> refuse(enoent)
    end.

%% A read of the file at Path, and the table with the file's node as the read left it,
%% holding the chain position it reached (erx_fat's module documentation, "Chain
%% positions"); a change of the file replaces the node with one holding none.
fat_read(Path, Offset, Count, #{nodes := Nodes} = State) ->
    {Held, Node, Holders} = entry(Path, State),
    case erx_fat:read(Node, Offset, Count, view(State)) of
        {ok, Bytes, Reading} -> {{ok, Bytes}, State#{nodes := Nodes#{Path := {Held, Reading, Holders}}}};
        {error, Why} -> refuse(errno(Why))
    end.

%% Node, as a walk or a create found it, held by Holder: under its known path, kept as
%% the volume now reads it once named_at/3 finds it the table's node there, or else
%% added to the table, a directory under its known path and a file under the next path
%% drawn.
named_node(Node, Holder, #{nodes := Nodes} = State) ->
    case known_path(erx_fat:key(Node), State) of
        none ->
            {Path, Drawn} = fresh(State),
            {{ok, kind(Node), Path}, placed(Node, Path, Holder, Drawn)};
        Path when is_map_key(Path, Nodes) ->
            named_at(Node, Path, State),
            {{ok, kind(Node), Path}, holder_added(Path, Node, Holder, State)};
        Path ->
            room(State),
            {{ok, kind(Node), Path}, placed(Node, Path, Holder, State)}
    end.

%% The path for a node the table does not hold, drawn while the table has room for its
%% hold; `enfile` once it has none.
fresh(State) ->
    room(State),
    drawn(State).

%% Node in the table under Path, its known one or one fresh/1 drew, held by Holder.
placed(Node, Path, Holder, #{nodes := Nodes} = State) ->
    watched(Holder, keyed(Node, Path, State#{nodes := Nodes#{Path => {named, Node, #{Holder => []}}}})).

%% A file's place leading to its path Path; a directory's path is its cluster's.
keyed(Node, Path, #{places := Places} = State) ->
    case erx_fat:key(Node) of
        {file, _, _} = Key -> State#{places := Places#{Key => Path}};
        _Dir -> State
    end.

%% A page's names, each under its known path, or a file's drawn for the listing
%% alone, since no fid names it, with the offset that follows it.
listed([], Acc, State) ->
    {{ok, lists:reverse(Acc)}, State};
listed([{Name, Node, Offset} | Rest], Acc, State) ->
    {Path, Next} = case known_path(erx_fat:key(Node), State) of
                       none -> drawn(State);
                       Known -> {Known, State}
                   end,
    listed(Rest, [{Name, kind(Node), Path, Offset} | Acc], Next).

%% The next of the mount's paths for files, above every directory's number, which are
%% never drawn twice.
drawn(#{mount := Mount, next := Next} = State) when Next < 1 bsl ?NODE_BITS ->
    {(Mount bsl ?NODE_BITS) bor Next, State#{next := Next + 1}};
drawn(_State) ->
    refuse(enfile).

kind(Node) -> maps:get(kind, erx_fat:attr(Node)).

fat({ok, Value}) -> Value;
fat({error, Why}) -> refuse(errno(Why)).

errno(not_found) -> enoent;
errno(not_dir) -> enotdir;
errno(is_dir) -> eisdir;
errno(Errno) when Errno =:= einval; Errno =:= enametoolong; Errno =:= eexist; Errno =:= enoent;
                  Errno =:= enospc; Errno =:= enotempty; Errno =:= enotdir; Errno =:= eisdir;
                  Errno =:= efbig -> Errno;
errno(_Finding) -> eio.

%% The mount --------------------------------------------------------------------

-doc """
The media domain's decision for a volume of Length sectors read through Reads: the
probe's answer (erx_media_probe:format/3), and, when it selects FAT16 or FAT32, the
FAT server's mount (erx_fat:mount/3) under the writable rule (writable/4), with the
volume's flags (erx_fat_alloc:writable/1) and the ownership check
(erx_fat:check/1); when it selects EROFS, the decoder's mount over the reads' block
source (erx_media_erofs:mount/1), read-only by the rule's first condition, its
refusal shown in the decoder's words. It answers the outcome and the mount, the FAT
server's or `{erofs, Fs}`, when the outcome serves files, `none` otherwise. The volume's process calls it over its proxy, and
newfs_msdos over the sectors a format writes, so the mount and the formatter run one
decision. The selected format is the volume's one reading, and the FAT type shown
is the one the mount read, since the medium answers each read afresh.
""".
-spec reading(reads(), non_neg_integer()) -> {outcome(), erx_fat:fat() | {erofs, erx_erofs:fs()} | none}.
reading(#{read := Read} = Reads, Length) ->
    mounted(erx_media_probe:format(Read, Length, ?WRITTEN), Reads, Length).

mounted({error, Why}, _Reads, _Length) ->
    {#{format => unknown, mount => {none, {failed, Why}}}, none};
mounted({ok, #{format := fat, also := Also, fat := Type}},
        #{read := Read, read_run := ReadRun, run_max := RunMax, flush := Flush}, Length)
  when Type =:= 16; Type =:= 32 ->
    case erx_fat:mount(ReadRun, Length, RunMax) of
        {ok, Fat} ->
            #{type := Mounted, label := Label, serial := Serial} = erx_fat:info(Fat),
            Mount = writable(fat, Also, Flush, fun() -> owned(Fat, Read, Length) end),
            {#{format => fat, fat => Mounted, label => Label, serial => Serial, mount => Mount}, served(Mount, Fat)};
        {error, Finding} ->
            {#{format => fat, fat => Type, mount => {none, {failed, Finding}}}, none}
    end;
mounted({ok, #{format := fat, fat := Type}}, _Reads, _Length) ->
    {#{format => fat, fat => Type, mount => {none, format}}, none};
mounted({ok, #{format := erofs, also := Also}}, #{blocks := Blocks, flush := Flush}, _Length) ->
    case erx_media_erofs:mount(Blocks) of
        {ok, Fs, #{label := Label, serial := Serial}} ->
            Mount = writable(erofs, Also, Flush, fun() -> ok end),
            {#{format => erofs, label => Label, serial => Serial, mount => Mount}, {erofs, Fs}};
        {error, Diagnostic} ->
            {#{format => erofs, mount => {none, {failed, Diagnostic}}}, none}
    end;
mounted({ok, #{format := unknown}}, _Reads, _Length) ->
    {#{format => unknown, mount => {none, unknown}}, none};
mounted({ok, #{format := Format}}, _Reads, _Length) ->
    {#{format => Format, mount => {none, format}}, none}.

%% A mount's one log line: a writable mount's names the volume, its label and the
%% milliseconds its mount took, the ownership check's reading of the whole volume
%% among them; a read-only mount's names the rule's reason. The label is the
%% medium's text, which the log service escapes when it renders the line
%% (docs/design-log.md, "Escaping once"). A volume that serves no files logs none.
log_mount(#{number := Number}, #{format := Format, mount := rw} = Outcome, Took) ->
    logger:notice("erx_media: volume s~b (~s) mounted rw~ts in ~b ms",
                  [Number, Format, labelled(maps:get(label, Outcome, none)), Took]);
log_mount(#{number := Number}, #{format := Format} = Outcome, _Took) ->
    case ro_reason(Outcome) of
        none -> ok;
        Reason -> logger:notice("erx_media: volume s~b (~s) mounted read-only: ~s", [Number, Format, Reason])
    end.

labelled(none) -> <<>>;
labelled(Label) -> [<<", label ">>, Label].

%% The writable rule's fourth condition over the volume Read reads, of Length sectors:
%% the volume's flags, then the ownership check, which runs only on a volume the flags
%% admit and reads it whole, its FAT in runs as long as the window takes in one request
%% (erx_media_medium:run_sectors/1). A volume whose dirty flag is the only flag that
%% fails is checked in the first-finding mode instead, which runs the ownership check
%% at its end (docs/design-drives.md, "A dirty flag with nothing behind it"): nothing
%% behind the flag answers `rw_once_clean`; a finding, a bound or a failed read `dirty`.
owned(Fat, Read, Length) ->
    Flags = erx_fat:info(Fat),
    case {erx_fat_alloc:writable(Flags), erx_fat_alloc:writable(Flags#{clean := true})} of
        {ok, ok} -> checked(Fat);
        {{read_only, dirty}, ok} -> behind_the_flag(erx_fat_check:first_finding(Read, Length));
        {{read_only, Reason}, _} -> Reason
    end.

behind_the_flag(ok) -> rw_once_clean;
behind_the_flag(_FindingOrRefusal) -> dirty.

%% The read outcome, with a dirty flag that has nothing behind it written clean by the
%% FAT server's own last steps (erx_fat_alloc:finish/2), `clean_mirrors` and `clean`:
%% entry 1's clean value in the other FATs first and the first FAT last, each written
%% and flushed through the window by the plans' one writer (applied/2). The volume then
%% mounts rw; a read, write or flush that fails leaves it read-only `dirty`, with
%% nothing more written. Any other outcome is the read one.
cleaned(#{mount := rw_once_clean} = Outcome, Fat, State) ->
    try
        case erx_fat_alloc:finish(erx_fat_alloc:new(erx_fat:layout(Fat)), clean) of
            {ok, Plan, finished} -> applied(Plan, State);
            {error, Why} -> failed(Why)
        end,
        Outcome#{mount := rw}
    catch throw:{?MODULE, failed, _Why} -> Outcome#{mount := {ro, dirty}}
    end;
cleaned(Outcome, _Fat, _State) ->
    Outcome.

%% The ownership check's outcome, the volume read as it was mounted.
checked(Fat) ->
    case erx_fat:check(Fat) of
        ok -> ok;
        {read_only, Reason} -> Reason;
        {error, Why} -> {none, {failed, Why}}
    end.

%% A mount the writable rule refused, for a flush that failed, serves no files.
served({none, _Reason}, _Fat) -> none;
served(_Mount, Fat) -> Fat.

%% The medium's own read through the proxy: Count sectors from the medium's sector
%% Lba, unplaced, for the block source, which places each run itself.
medium_read(Proxy) ->
    fun(Lba, Count) -> erx_media_medium:window(Proxy, {read, Lba, Count}) end.

%% Count of the volume's sectors from First, read through the proxy at their place on
%% the medium in one request.
read_run(Proxy, Volume, First, Count) ->
    case erx_media_table:place(Volume, First, Count) of
        {ok, Lba} -> erx_media_medium:window(Proxy, {read, Lba, Count});
        {error, erange} = Refused -> Refused
    end.


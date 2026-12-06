%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_media_tree).
-moduledoc """
The media tree (docs/design-drives.md, "The media tree"): the `erx_fs` callback module
of the service `media`, of the media interface (abi/services/media.txt), which every
session the manifest grants it mounts at `/media`. Its tree's name is `media`. The
namespace marks every entry on a facet of that interface nofollow (erx_facets:table/1),
so no link a medium holds is ever followed through it.

* The root lists `diskN` for each drive `{drive, N}` the registry holds at the
  request, and the empty directory `raw`, the mount point of the drives' raw sectors
  (erx_media_raw_tree), so it exists for a session that holds no `media_raw` grant.
* A walk of `diskN` asks the drive process for its medium (erx_media_drive:medium/1),
  which mounts it, so the listing that follows names every volume: `status`, `ctl`,
  and `sN` for each volume the table serves, whatever its outcome. An MBR's extended
  entry has no volume and shows only in `status`. While the drive's window rule
  refuses the ask after a discard (docs/design-drives.md, "Time and memory"), the
  walk reaches `diskN` paced: `status` alone walks from it, asking nothing, so a
  failed medium still shows `idle failed`; every other walk, and its listing, answer
  `eio`.
* `sN` is volume N's root, reached through its volume process (erx_media_volume),
  which waits for its mount and answers `eio` for a volume that mounted no files. A
  link is served only as a link, which an EROFS volume holds: its attributes are a
  link's, readlink answers its text, the medium's bytes as they are, the grant opens
  nothing at it and no walk passes it. Every
  request on a volume's node goes to the process the node names, so an old open never
  reaches the next medium's files; a read or a write is a request that process keeps
  as its own work on the medium, each wait of which has its deadline, so the tree
  answers it `{work, Volume, Request}` and a slow medium delays only the requests on
  it; every other operation is a call that ends when it answers or ends.
* `status` is status/3's text, made at its open; `ctl` takes `eject`, which finishes
  the drive's medium (erx_media_drive:eject/1), after which the drive's directory
  lists `status` and `ctl` alone and status shows the medium `idle ejected`; anything
  else answers `einval`.

**Changes.** A change inside a volume is the volume's call (erx_media_volume): a
write, an append at the end for a file opened to append, a create (an open that
creates, which without `excl` opens a file already there), mkdir, setattr, unlink and
rename, and fsync, each answered as the volume answers it, so a volume mounted `ro`
answers every one `erofs`, an open for writing among them. setattr takes a file's
size (a truncate), its mtime and its mode, whose write bits say whether FAT's read-only attribute is set; a change of
owner or group answers `eperm`, and an access time is not kept. A change of an entry
of the root or of a drive's directory answers `eacces`, and a rename between two
volumes `exdev`, decided from the two nodes before any volume is asked ("Links and
rights"). Each node a walk or create answers is held for the calling grant until the
grant forgets it (`forget/2`), which the volume's table of held files follows.

A qid's path is the node's volume's mount number in its high 24 bits and its path
within the volume in its low 40 (erx_media_volume:path/0); the root, each `diskN`,
`status` and `ctl` take fixed paths of mount number 0 (qid/1).
""".

-behaviour(erx_fs).

-include("generated/erx_abi.hrl").

%% The name of the tree, which its root names, for its mint (erx_fs_mint).
-export([tree_name/0]).
-export([init/1, root/1, walk/3, forget/2, getattr/2, open/3, hold/2, read/4, readdir/4, readlink/2, statfs/1, clunk/2,
         write/4, make/4, setattr/3, unlink/4, rename/5, fsync/2]).
-export([fat_changes/1]).
-export([status/3]).

-define(TREE, <<"media">>).
%% The access mode of an open that only reads.
-define(READ, 0).

%% A node: the root, a drive's directory, walked with its medium asked or paced, its
%% status or ctl, or a node of volume Pid, its kind and its qid path, by which the volume
%% holds it.
-type node_() :: root | raw | {drive | paced | status | ctl, non_neg_integer()}
               | {volume, pid(), dir | file | link, erx_media_volume:path()}.

%% ---------------------------------------------------------------------------
%% The erx_fs callbacks
%% ---------------------------------------------------------------------------

-doc false.
init(media) ->
    {ok, media}.

-doc "The name of the tree, which its root names, so its mint knows it at its start.".
-spec tree_name() -> binary().
tree_name() -> ?TREE.

-doc false.
root(_Fs) ->
    {ok, ?TREE, root, qid(root)}.

-doc false.
-spec walk(node_(), binary(), media) -> {ok, node_(), erx_fs:qid()} | {error, file:posix()}.
walk(root, <<"raw">>, _Fs) ->
    {ok, raw, qid(raw)};
walk(root, Name, _Fs) ->
    case number(<<"disk">>, Name) of
        {ok, N} -> drive_walk(N, medium(N));
        error -> {error, enoent}
    end;
walk({drive, N}, <<"status">>, _Fs) ->
    {ok, {status, N}, qid({status, N})};
walk({drive, N}, <<"ctl">>, _Fs) ->
    {ok, {ctl, N}, qid({ctl, N})};
walk({drive, N}, Name, _Fs) ->
    case lists:keyfind(Name, 1, volumes(N)) of
        {Name, Pid} -> named(Pid, erx_media_volume:root(Pid));
        false -> {error, enoent}
    end;
walk({paced, N}, <<"status">>, _Fs) ->
    {ok, {status, N}, qid({status, N})};
walk({paced, _N}, _Name, _Fs) ->
    {error, eio};
walk({volume, Pid, dir, Dir}, Name, _Fs) ->
    named(Pid, erx_media_volume:walk(Pid, Dir, Name));
walk(_File, _Name, _Fs) ->
    {error, enotdir}.

%% The drive's directory, once the walk's ask has mounted its medium, if any; paced
%% while the window rule refuses the ask, so its status stays readable.
drive_walk(_N, {error, no_drive}) -> {error, enoent};
drive_walk(N, {error, eio}) -> {ok, {paced, N}, qid({drive, N})};
drive_walk(N, _Medium) -> {ok, {drive, N}, qid({drive, N})}.

named(Pid, {ok, Kind, Path}) -> {ok, {volume, Pid, Kind, Path}, qid(Kind, Path)};
named(_Pid, {error, _} = Refused) -> Refused.

%% No open of the grant holds the node any more: the volume lets it go for the grant.
-doc false.
forget({volume, Pid, _Kind, Path}, _Fs) -> erx_media_volume:forget(Pid, Path);
forget(_TreeNode, _Fs) -> ok.

-doc false.
getattr(root, _Fs) -> erx_fs_node:attr(qid(root), dir, 8#555);
getattr(raw, _Fs) -> erx_fs_node:attr(qid(raw), dir, 8#555);
getattr({drive, N}, _Fs) -> erx_fs_node:attr(qid({drive, N}), dir, 8#555);
getattr({paced, N}, _Fs) -> erx_fs_node:attr(qid({drive, N}), dir, 8#555);
getattr({status, N}, _Fs) -> erx_fs_node:attr(qid({status, N}), file, 8#444);
getattr({ctl, N}, _Fs) -> erx_fs_node:attr(qid({ctl, N}), file, 8#200);
getattr({volume, Pid, _Kind, Node}, _Fs) ->
    case erx_media_volume:attr(Pid, Node) of
        %% An EROFS volume's attributes, whole, as its tree gives them.
        {ok, #{qid := _} = Attr, _Path} ->
            {ok, Attr};
        {ok, #{kind := Kind, size := Size, mtime := Mtime, read_only := ReadOnly}, Path} ->
            {ok, Attr} = erx_fs_node:attr(qid(Kind, Path), Kind, mode(Kind, ReadOnly)),
            {ok, Attr#{size := Size, blocks := (Size + 511) div 512, mtime_sec := Mtime, ctime_sec := Mtime}};
        {error, _} = Refused ->
            Refused
    end.

%% FAT keeps no owner and no modes but its read-only attribute, which takes a file's
%% write bits away.
mode(dir, _ReadOnly) -> 8#755;
mode(file, true) -> 8#444;
mode(file, false) -> 8#644.

-doc false.
open({ctl, N}, _Flags, _Fs) ->
    {ok, {ctl, N}};
open({volume, Pid, file, File}, Flags, _Fs) when Flags band ?ERX_P9_O_ACCMODE =/= ?READ ->
    opened_for_write(Pid, File, Flags);
open({volume, _Pid, dir, _Dir}, Flags, _Fs) when Flags band ?ERX_P9_O_ACCMODE =/= ?READ ->
    {error, eisdir};
open(_TreeNode, Flags, _Fs) when Flags band ?ERX_P9_O_ACCMODE =/= ?READ ->
    {error, eacces};
open(root, _Flags, _Fs) ->
    {ok, erx_fs_node:listing([{qid(raw), ?ERX_P9_DT_DIR, <<"raw">>}
                              | [{qid({drive, N}), ?ERX_P9_DT_DIR, name(<<"disk">>, N)} || N <- drives()]])};
open(raw, _Flags, _Fs) ->
    {ok, erx_fs_node:listing([])};
%% Every volume of the table is listed, by its root's qid, whatever its outcome: one that
%% mounted no files answers `eio` at its walk, and its drive's status shows why. A volume
%% that has ended, or that drew no mount number, has no root's path and is left out.
open({paced, _N}, _Flags, _Fs) ->
    {error, eio};
open({drive, N}, _Flags, _Fs) ->
    Volumes = [{qid(dir, Path), ?ERX_P9_DT_DIR, Name}
               || {Name, Pid} <- volumes(N), {ok, Path} <- [erx_media_volume:root_path(Pid)]],
    {ok, erx_fs_node:listing([{qid({status, N}), ?ERX_P9_DT_REG, <<"status">>},
                              {qid({ctl, N}), ?ERX_P9_DT_REG, <<"ctl">>} | Volumes])};
open({status, N}, _Flags, _Fs) ->
    case shown(N) of
        {ok, #{proxy := Proxy, table := Table}} ->
            {ok, {text, status(info(Proxy), Table, fun outcome/1)}};
        {error, eio} = Ended ->
            Ended;
        {error, _NoMedium} ->
            {ok, {text, status(none, none, fun outcome/1)}}
    end;
%% A FAT directory's open holds its volume, its path and its end, a cell that the
%% handle's first readdir and each at offset 0 fill (readdir/4); an EROFS directory's
%% takes its entries whole.
open({volume, Pid, dir, Dir}, _Flags, _Fs) ->
    case erx_media_volume:list(Pid, Dir) of
        {ok, paged} ->
            held(Pid, Dir, fun(Hold) -> {paged, Pid, Dir, atomics:new(1, [{signed, false}]), Hold} end);
        {ok, Entries} ->
            {ok, erx_fs_node:listing([{qid(Kind, Path), dirent_type(Kind), Name} || {Name, Kind, Path} <- Entries])};
        {error, _} = Refused ->
            Refused
    end;
open({volume, _Pid, link, _Link}, _Flags, _Fs) ->
    {error, eloop};
open({volume, Pid, file, File}, Flags, _Fs) ->
    file_handle(Pid, File, Flags).

%% An open with no access holds its volume's node by a hold of its own; the
%% tree's own nodes need none.
-doc false.
hold({volume, Pid, _Kind, Path}, _Fs) ->
    held(Pid, Path, fun(Hold) -> {held, Pid, Path, Hold} end);
hold(_TreeNode, _Fs) ->
    {ok, none}.

%% A handle of the volume Pid's node at Path, built around a hold of its own
%% (erx_media_volume:hold/2), which keeps the node in the volume's table until
%% the handle's clunk whatever the owner's other grants forget: one owner serves
%% every grant, so a hold kept by the calling process would be every grant's.
held(Pid, Path, Build) ->
    case erx_media_volume:hold(Pid, Path) of
        {ok, Hold} -> {ok, Build(Hold)};
        {error, _} = Refused -> Refused
    end.

%% A file opened for writing, once its volume writes: emptied first for O_TRUNC.
opened_for_write(Pid, File, Flags) ->
    case {writes(Pid), Flags band ?ERX_P9_O_TRUNC} of
        {false, _} -> {error, erofs};
        {true, 0} -> file_handle(Pid, File, Flags);
        {true, _} -> emptied(file_handle(Pid, File, Flags))
    end.

%% An open for O_TRUNC emptied once its hold is taken, so a hold the table has no
%% room for refuses the open before anything changes; a refused truncate lets the
%% hold go.
emptied({ok, {file, Pid, File, #{hold := Hold}}} = Opened) ->
    case erx_media_volume:truncate(Pid, File, 0) of
        ok -> Opened;
        {error, _} = Refused -> erx_media_volume:release(Pid, File, Hold), Refused
    end;
emptied({error, _} = Refused) ->
    Refused.

%% Whether the volume Pid is mounted `rw`, so its changes are written.
writes(Pid) ->
    try erx_media_volume:outcome(Pid) of
        #{mount := rw} -> true;
        #{} -> false
    catch exit:_Ended -> false
    end.

%% An open file: its volume, its path, what the open allows, so a file opened for
%% reading never writes and one opened for writing never reads, and its hold.
file_handle(Pid, File, Flags) ->
    held(Pid, File, fun(Hold) -> access_handle(Pid, File, Flags, Hold) end).

access_handle(Pid, File, Flags, Hold) ->
    Access = Flags band ?ERX_P9_O_ACCMODE,
    {file, Pid, File, #{read => Access =/= ?ERX_P9_O_WRONLY, write => Access =/= ?READ,
                        append => Flags band ?ERX_P9_O_APPEND =/= 0, hold => Hold}}.

dirent_type(dir) -> ?ERX_P9_DT_DIR;
dirent_type(file) -> ?ERX_P9_DT_REG;
dirent_type(link) -> ?ERX_P9_DT_LNK.

-doc false.
read({text, Text}, Offset, Count, _Fs) ->
    {ok, binary:part(Text, min(Offset, byte_size(Text)), min(Count, max(byte_size(Text) - Offset, 0)))};
read({file, Pid, File, #{read := true}}, Offset, Count, _Fs) ->
    {work, Pid, {read, File, Offset, Count}};
read({file, _Pid, _File, #{read := false}}, _Offset, _Count, _Fs) ->
    {error, ebadf};
read({ctl, _N}, _Offset, _Count, _Fs) ->
    {ok, <<>>};
read({entries, _}, _Offset, _Count, _Fs) ->
    {error, eisdir};
read({paged, _Pid, _Dir, _End, _Hold}, _Offset, _Count, _Fs) ->
    {error, eisdir}.

%% A FAT directory is read a page from Offset at a time, by its volume. The handle's
%% cell holds the directory's end plus one, 0 until a page found it: a readdir at
%% offset 0, and the first of the handle at any offset, has the volume find it afresh,
%% so a listing started again sees the directory as it is then (docs/design-storage.md,
%% "Listing").
-doc false.
readdir({paged, Pid, Dir, Cell, _Hold}, Offset, Max, _Fs) ->
    Known = case {Offset, atomics:get(Cell, 1)} of
                {0, _} -> unknown;
                {_, 0} -> unknown;
                {_, Kept} -> Kept - 1
            end,
    case erx_media_volume:page(Pid, Dir, Offset, Max, Known) of
        {ok, Names, End} ->
            ok = atomics:put(Cell, 1, End + 1),
            {ok, [{qid(Kind, Path), Next, dirent_type(Kind), Name} || {Name, Kind, Path, Next} <- Names]};
        {error, _} = Refused ->
            Refused
    end;
readdir(Handle, Offset, Max, _Fs) ->
    erx_fs_node:readdir(Handle, Offset, Max).

%% A link's text as its volume answers it; any other node is no link.
-doc false.
readlink({volume, Pid, link, Path}, _Fs) -> erx_media_volume:readlink(Pid, Path);
readlink(_Node, _Fs) -> {error, einval}.

%% `eject`, compared as bytes, its trailing newline optional ("Commands").
-doc false.
write({ctl, N}, Offset, Command, _Fs) when Command =:= <<"eject">>; Command =:= <<"eject\n">> ->
    case eject(N) of
        ok -> {ok, byte_size(Command), Offset};
        {error, _} = Refused -> Refused
    end;
write({ctl, _N}, _Offset, _Command, _Fs) ->
    {error, einval};
write({file, _Pid, _File, #{write := false}}, _Offset, _Bytes, _Fs) ->
    {error, ebadf};
write({file, Pid, File, #{append := true}}, _Offset, Bytes, _Fs) ->
    {work, Pid, {append, File, Bytes}};
write({file, Pid, File, #{append := false}}, Offset, Bytes, _Fs) ->
    {work, Pid, {write, File, Offset, Bytes}};
write(_TreeHandle, _Offset, _Bytes, _Fs) ->
    {error, eacces}.

%% A create of status or ctl opens it, as prim_file opens every file it writes
%% (erx_fs_node:open_by_create/4), so `echo eject > ctl` reaches ctl's command. A
%% file created in a volume is opened as the create asks; without O_EXCL a regular file
%% already there is opened instead.
-doc false.
make({drive, N}, Name, {file, _Mode, Flags}, Fs) when Name =:= <<"status">>; Name =:= <<"ctl">> ->
    {ok, Node, Qid} = walk({drive, N}, Name, Fs),
    erx_fs_node:open_by_create(Node, Qid, Flags, fun(Opened) -> open(Node, Opened, Fs) end);
make({volume, Pid, dir, Dir}, Name, {file, _Mode, Flags}, _Fs) ->
    case erx_media_volume:open_create(Pid, Dir, Name, existing(Flags)) of
        {ok, file, File, Hold} ->
            {ok, Node, Qid} = named(Pid, {ok, file, File}),
            {ok, Node, Qid, access_handle(Pid, File, Flags, Hold)};
        {error, _} = Refused ->
            Refused
    end;
make({volume, Pid, dir, Dir}, Name, {directory, _Mode, _Owner}, _Fs) ->
    named(Pid, erx_media_volume:mkdir(Pid, Dir, Name));
make({volume, _, _, _}, _Name, _What, _Fs) -> {error, eperm};
make(_TreeNode, _Name, _What, _Fs) -> {error, eacces}.

%% What a create's Flags ask of a file already at the name (erx_media_volume:create/4):
%% refused for O_EXCL, emptied for O_TRUNC on an open for writing, else opened.
existing(Flags) when Flags band ?ERX_P9_O_EXCL =/= 0 -> refuse;
existing(Flags) when Flags band ?ERX_P9_O_TRUNC =/= 0, Flags band ?ERX_P9_O_ACCMODE =/= ?READ -> truncate;
existing(_Flags) -> open.

%% A change of attributes of a volume's node, as fat_changes/1 reads it; a
%% change of the tree's own nodes answers eacces.
-doc false.
setattr({node, {volume, Pid, Kind, Path}}, Changes, _Fs) -> changed_attrs(Pid, Kind, Path, Changes);
%% A size change through an open needs one opened for writing (einval, as
%% FreeBSD's ftruncate answers).
setattr({open, {file, _Pid, _File, #{write := false}}}, #{size := _}, _Fs) ->
    {error, einval};
setattr({open, {file, Pid, File, _Opened}}, Changes, _Fs) ->
    changed_attrs(Pid, file, File, Changes);
setattr(_TreeNodeOrHandle, _Changes, _Fs) -> {error, eacces}.

changed_attrs(Pid, Kind, Path, Changes) ->
    case {fat_changes(Changes), Kind} of
        {{error, _} = Refused, _} -> Refused;
        {{ok, none, Attrs}, _} -> attrs_changed(Pid, Path, Attrs);
        {{ok, _Size, _Attrs}, dir} -> {error, eisdir};
        {{ok, _Size, _Attrs}, link} -> {error, einval};
        {{ok, Size, Attrs}, file} ->
            case erx_media_volume:truncate(Pid, Path, Size) of
                ok -> attrs_changed(Pid, Path, Attrs);
                {error, _} = Refused -> Refused
            end
    end.

attrs_changed(_Pid, _Path, Attrs) when map_size(Attrs) =:= 0 -> ok;
attrs_changed(Pid, Path, Attrs) -> erx_media_volume:setattr(Pid, Path, Attrs).

-doc """
A setattr's changes, as erx_fs's grant decoded them (erx_fs:changes()), as FAT
keeps them: the size to cut or grow a file to, or none, and the volume's
attributes, `mtime` in seconds (the time given, else now) and `read_only` (no
write bit in the mode). A change of owner or group answers `eperm`; an access time
and the rest of a mode are not kept, as FAT has no place for them.
""".
-spec fat_changes(erx_fs:changes()) -> {ok, non_neg_integer() | none, #{mtime => integer(), read_only => boolean()}}
                                       | {error, eperm}.
fat_changes(#{uid := _}) -> {error, eperm};
fat_changes(#{gid := _}) -> {error, eperm};
fat_changes(Changes) ->
    {ok, maps:get(size, Changes, none), maps:fold(fun fat_attr/3, #{}, Changes)}.

fat_attr(mtime, now, Attrs) -> Attrs#{mtime => erlang:system_time(second)};
fat_attr(mtime, Nanoseconds, Attrs) -> Attrs#{mtime => Nanoseconds div 1000000000};
fat_attr(mode, Mode, Attrs) -> Attrs#{read_only => Mode band 8#222 =:= 0};
fat_attr(_SizeOrAtime, _Value, Attrs) -> Attrs.

-doc false.
%% unlinkat's file or directory by name; remove's node only while the name still
%% names that node, decided by the volume in the one call (enoent otherwise).
unlink({volume, Pid, dir, Dir}, Name, file, _Fs) -> erx_media_volume:remove(Pid, Dir, Name);
unlink({volume, Pid, dir, Dir}, Name, directory, _Fs) -> erx_media_volume:rmdir(Pid, Dir, Name);
unlink({volume, Pid, dir, Dir}, Name, {node, {volume, Pid, _Kind, Path}}, _Fs) ->
    erx_media_volume:unlink_node(Pid, Dir, Name, Path);
unlink({volume, _, dir, _}, _Name, {node, _OtherNode}, _Fs) -> {error, enoent};
unlink({volume, _, file, _}, _Name, _Kind, _Fs) -> {error, enotdir};
unlink(_TreeNode, _Name, _Kind, _Fs) -> {error, eacces}.

-doc false.
rename({volume, From, _, _}, _Name, {volume, To, _, _}, _NewName, _Fs) when From =/= To ->
    {error, exdev};
rename({volume, Pid, dir, Dir}, Name, {volume, Pid, dir, NewDir}, NewName, _Fs) ->
    erx_media_volume:rename(Pid, Dir, Name, NewDir, NewName);
rename({volume, _, _, _}, _Name, {volume, _, _, _}, _NewName, _Fs) ->
    {error, enotdir};
rename(_Dir, _Name, _NewDir, _NewName, _Fs) ->
    {error, eacces}.

%% Every change the handle's volume holds written; a handle of the tree's own, or of
%% a directory, has nothing of its own to write.
-doc false.
fsync({file, Pid, _File, _Opened}, _Fs) -> erx_media_volume:fsync(Pid);
fsync(_Handle, _Fs) -> ok.

-doc false.
statfs(_Fs) ->
    erx_fs_node:statfs(?ERX_P9_MAGIC_MEDIA).

%% A handle's clunk lets its node's hold go.
-doc false.
clunk({file, Pid, File, #{hold := Hold}}, _Fs) -> erx_media_volume:release(Pid, File, Hold);
clunk({paged, Pid, Dir, _Cell, Hold}, _Fs) -> erx_media_volume:release(Pid, Dir, Hold);
clunk({held, Pid, Path, Hold}, _Fs) -> erx_media_volume:release(Pid, Path, Hold);
clunk(_Handle, _Fs) -> ok.

%% ---------------------------------------------------------------------------
%% Status
%% ---------------------------------------------------------------------------

outcome(Pid) ->
    try erx_media_volume:outcome(Pid) catch exit:_Ended -> #{format => unknown, mount => {none, {failed, ended}}} end.

%% The window's answer to `info`, or none for a discarded medium, which has no window.
info(none) -> none;
info(Proxy) -> erx_media_medium:info(Proxy).

-doc """
The text of a drive's `status` ("Status"): one attribute a line, `NAME <tab> VALUE`,
each value through the field escape (erx_text:escape_field/1), for the window's answer
to `info` and the table the medium's reader answered, or none for no medium, with
each served volume's outcome from Outcome. The window does not say its transport or
whether it flushes, so both are `unknown`.
""".
-spec status(term(), erx_media_medium:table() | ejected | raw | none, fun((pid()) -> erx_media_volume:outcome())) -> binary().
status(_Info, none, _Outcome) ->
    lines([{medium, none}]);
status(Info, Table, Outcome) ->
    lines([{medium, medium_line(Table)}, {transport, unknown}, {sectors, sectors(Info)}, {flush, unknown}
           | table(Table, Outcome)]).

medium_line(ejected) -> [idle, ejected];
medium_line(raw) -> raw;
medium_line({refused, _Finding}) -> [idle, table];
medium_line({failed, Why}) -> [idle, failed, Why];
medium_line({_Scheme, _Volumes, _Unserved}) -> ready.

sectors({ok, #{sectors := Sectors}}) when is_integer(Sectors) -> Sectors;
sectors(_Info) -> unknown.

table(ejected, _Outcome) ->
    [];
table(raw, _Outcome) ->
    [];
table({refused, Finding}, _Outcome) ->
    [{table, [refused, Finding]}];
table({failed, _Why}, _Outcome) ->
    [];
table({Scheme, Volumes, Unserved}, Outcome) ->
    [{table, Scheme} | lists:append([volume(Volume, Outcome) || Volume <- Volumes])] ++ [{unserved, Unserved}].

volume({#{number := Number}, extended}, _Outcome) ->
    [{field(Number, <<>>), extended}, {field(Number, <<"_mount">>), [none, extended]}];
volume({#{number := Number, length := Length}, raw}, _Outcome) ->
    [{field(Number, <<>>), unknown}, {field(Number, <<"_mount">>), [none, raw]}, {field(Number, <<"_sectors">>), Length}];
volume({#{number := Number, length := Length}, Pid}, Outcome) ->
    #{format := Format, mount := Mount} = Shown = Outcome(Pid),
    Fields = [{<<>>, Format}, {<<"_mount">>, mount(Mount)}]
             ++ [{<<"_ro_reason">>, Reason} || Reason <- [erx_media_volume:ro_reason(Shown)], Reason =/= none]
             ++ [{<<"_sectors">>, Length}]
             ++ [{<<"_", (atom_to_binary(Key))/binary>>, maps:get(Key, Shown)}
                 || Key <- [fat, label, serial], maps:get(Key, Shown, none) =/= none],
    [{field(Number, Suffix), Value} || {Suffix, Value} <- Fields].

%% A read-only mount's reason is its own line, `sN_ro_reason`, from
%% erx_media_volume:ro_reason/1, the line the volume logs at its mount.
mount(rw) -> rw;
mount({ro, _Reason}) -> ro;
mount({none, {Reason, Why}}) -> [none, Reason, Why];
mount({none, Reason}) -> [none, Reason].

field(Number, Suffix) -> <<"s", (integer_to_binary(Number))/binary, Suffix/binary>>.

lines(Attributes) ->
    iolist_to_binary([[key(Name), $\t, erx_text:escape_field(iolist_to_binary(text(Value))), $\n]
                      || {Name, Value} <- Attributes]).

key(Name) when is_atom(Name) -> atom_to_binary(Name);
key(Name) when is_binary(Name) -> Name.

%% A value as its words, space-separated: atoms and numbers as written, a medium's
%% bytes as they are, and any other term as Erlang writes it.
text(Words) when is_list(Words) -> lists:join($\s, [text(Word) || Word <- Words]);
text(Word) when is_atom(Word) -> atom_to_binary(Word);
text(Word) when is_integer(Word) -> integer_to_binary(Word);
text(Word) when is_binary(Word) -> Word;
text(Word) -> io_lib:format("~0p", [Word]).

%% ---------------------------------------------------------------------------
%% Names and qids
%% ---------------------------------------------------------------------------

%% The drives the registry holds, in number order.
drives() ->
    lists:sort([N || {drive, N} <- maps:keys(erx:caps()), is_integer(N), N >= 0]).

%% The served volumes of drive N's medium, mounted by this ask: each `sN` with its pid.
volumes(N) ->
    case medium(N) of
        {ok, #{table := {_Scheme, Volumes, _Unserved}}} ->
            [{name(<<"s">>, Number), Pid} || {#{number := Number}, Pid} <- Volumes, is_pid(Pid)];
        _NoVolumes ->
            []
    end.

name(Prefix, N) -> <<Prefix/binary, (integer_to_binary(N))/binary>>.

%% Drive N's medium as its drive process answers it (erx_media_drive:medium/1), or eio
%% for a drive process that ended during the ask, so its end costs the session one
%% answer and not its grant.
medium(N) ->
    try erx_media_drive:medium(N) catch exit:_Ended -> {error, eio} end.

%% Drive N's medium as it holds it now, asking nothing (erx_media_drive:shown/1), for its
%% status, or eio for a drive process that ended during the call.
shown(N) ->
    try erx_media_drive:shown(N) catch exit:_Ended -> {error, eio} end.

%% Drive N's eject, or eio for a drive process that ended during it.
eject(N) ->
    try erx_media_drive:eject(N) catch exit:_Ended -> {error, eio} end.

%% The number a name of Prefix followed by a decimal number, written as
%% integer_to_binary/1 writes it, names.
number(Prefix, Name) ->
    Size = byte_size(Prefix),
    case Name of
        <<Prefix:Size/binary, Digits/binary>> when Digits =/= <<>> ->
            case lists:all(fun(C) -> C >= $0 andalso C =< $9 end, binary_to_list(Digits)) of
                true -> canonical(binary_to_integer(Digits), Digits);
                false -> error
            end;
        _Other ->
            error
    end.

canonical(N, Digits) ->
    case integer_to_binary(N) of
        Digits -> {ok, N};
        _Padded -> error
    end.

%% The tree's own nodes' qids, of mount number 0: the root's path 0, `raw`'s 4, and
%% drive N's directory, status and ctl 4N + 1, 2 and 3.
-spec qid(root | raw | {drive | status | ctl, non_neg_integer()}) -> erx_fs:qid().
qid(root) -> qid(dir, 0);
qid(raw) -> qid(dir, 4);
qid({drive, N}) -> qid(dir, 4 * N + 1);
qid({status, N}) -> qid(file, 4 * N + 2);
qid({ctl, N}) -> qid(file, 4 * N + 3).

qid(dir, Path) -> {?ERX_P9_QTDIR, 0, Path};
qid(file, Path) -> {0, 0, Path};
qid(link, Path) -> {?ERX_P9_QTSYMLINK, 0, Path}.

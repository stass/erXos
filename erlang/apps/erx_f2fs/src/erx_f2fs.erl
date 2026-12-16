%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_f2fs).
-moduledoc """
The erx_fs callback module of an F2FS volume (docs/design-f2fs.md, "The
interface"): a shared tree, the volume's state, which its owner, the volume
process (erx_f2fs_volume:start/1), keeps; every callback is one step of
erx_f2fs_volume on that state, run in the volume process. A grant's own
value is the reference its walk holds are kept by and its root; a node is an
inode's nid and generation (erx_f2fs_core:node_ref()) and a handle its node,
the access it was opened for and whether it appends (erx_f2fs_request:handle()),
so a node or a handle whose file was freed answers estale. A read-only volume answers every
mutation erofs, a read-write one those it does not offer enotsup; xattr answers enotsup here, as the design
states for every volume. forget and clunk release the hold the grant placed
with the node's walk, or the one the handle's open or hold placed ("Holds").
A step after which the volume ends, eio, ends its owner.

A grant's arguments are the path of the grant's root within the volume
and the subtree rules the storage domain hands it (erx_storage_data:args/1,
docs/design-f2fs.md, "The layout and the mount"): a map from a facet row's `tree` to a
function of the grantee that answers the path a grant roots at, or einval.
subtree/3 applies the map and roots a grant nowhere else, and the rooted
grant carries no rules, so a volume whose arguments carry none, a drive's,
refuses every row's tree. The file system learns nothing of homes or
packages. root/1 walks the root's path from the volume's root, one name at a
time, so the walk refuses `.` and `..` as every walk does, and the grant
holds its root for its life; a root the volume lacks fails the grant's
start, unless the rule answered it to be made, `{make, Path}`, when root/1
makes each directory of it the volume lacks. A machine without a data window
has no volume and so no grant of one: the volume's outcome is `none`
(erx_storage_data).

format/2 writes a new volume to a window before any volume process runs on
it: the storage domain's mount step formats a fresh window with it and then
starts the volume (docs/design-storage.md, "The first boot").
""".
-behaviour(erx_fs).

-export([format/2, tree_name/0]).
-export([init/1, adopt/1, handle_info/2, subtree/3, root/1, walk/3, forget/2, getattr/2, open/3, hold/2, read/4, readdir/4, readlink/2, statfs/1,
         clunk/2, write/4, make/4, setattr/3, unlink/4, rename/5, fsync/2, xattr/3]).

-include("generated/erx_abi.hrl").

%% The volume's one tree, at its root.
-define(TREE, <<"data">>).
-define(SECTORS_PER_BLOCK, ((1 bsl ?ERX_F2FS_LOG_BLOCK_SIZE) div ?ERX_VIRTIO_BLK_SECTOR_SIZE)).

-type node_ref() :: erx_f2fs_request:node_ref().
-type error() :: {error, file:posix()}.
-type handle() :: erx_f2fs_request:handle().
%% A grant's arguments: the path of its root, made where the volume lacks it for
%% {make, Path}, or none, and the tree's subtree rules.
-type args() :: {binary() | {make, binary()} | none, erx_fs_grants:rules()}.
%% A grant of the shared tree: the reference its holds are kept by and its root.
-type grant() :: {reference(), binary() | {make, binary()}}.
%% What every callback takes: the grant and the volume's state.
-type fs() :: {grant(), map()}.

-doc """
Formats Window with a new volume (docs/design-f2fs.md, "Formatting a volume"):
erx_f2fs_format:plan/2's phases for a partition of the window's length whose
first sector on the medium is Options' start, with Options' version, UUID and
time. Before anything is written, a partition whose volume a mount within
Options' allowance, the one the caller mounts it with, would refuse is
refused (erx_f2fs_format:admitted/2), and the window keeps every block.
Each phase's blocks are written in order, contiguous ones as one
request of at most the window's max_sectors, then flushed, and the next
phase starts only once that flush is answered, so the superblock's first
copy, the last write, reaches the medium only after everything it
describes. ok, the plan's refusal, or eio for a window whose info, a write
or a flush failed, which stops the format there.
""".
-spec format(pid(), #{start := non_neg_integer(), allowance := non_neg_integer(), version := pos_integer(),
                      uuid := <<_:128>>, time := non_neg_integer()}) ->
          ok | {error, eio | erx_f2fs_format:failure()}.
format(Window, #{start := Start, allowance := Allowance} = Options) ->
    case erx_blk_window:info(Window) of
        {ok, #{sectors := Sectors, max_sectors := Max}} when is_integer(Max), Max >= ?SECTORS_PER_BLOCK ->
            Geometry = #{start => Start, sectors => Sectors},
            case erx_f2fs_format:admitted(Geometry, Allowance) of
                ok -> planned(erx_f2fs_format:plan(Geometry, maps:without([start, allowance], Options)), Window, Max);
                {error, _} = Refused -> Refused
            end;
        _Failed ->
            {error, eio}
    end.

planned({ok, Phases}, Window, Max) -> phases_written(Phases, Window, Max div ?SECTORS_PER_BLOCK);
planned({error, _} = Refused, _Window, _Max) -> Refused.

phases_written([], _Window, _Max) ->
    ok;
phases_written([Phase | Rest], Window, Max) ->
    case runs_written(lists:keysort(1, Phase), Window, Max) of
        ok -> phases_written(Rest, Window, Max);
        {error, _} -> {error, eio}
    end.

%% Each run of the sorted blocks written as soon as it is built, stopping at
%% the first that fails, then the flush; a medium that cannot flush keeps no
%% order, as the volume's flushes take it. Only the run being written is ever
%% contiguous bytes: the plan's blocks share their zero block, and a phase's
%% runs built whole first would hold every byte it writes at once.
runs_written(Blocks, Window, Max) ->
    case run(Blocks, Max) of
        none ->
            case erx_blk_window:flush(Window) of
                {error, enotsup} -> ok;
                Flushed -> Flushed
            end;
        {First, Bytes, Rest} ->
            case erx_blk_window:write(Window, First * ?SECTORS_PER_BLOCK, Bytes) of
                ok -> runs_written(Rest, Window, Max);
                {error, _} = Failed -> Failed
            end
    end.

%% The first run of sorted blocks, {First, Bytes, Rest}: at most Max
%% contiguous blocks from First as one binary and the blocks after it, or none.
run([], _Max) -> none;
run([{First, Block} | Rest], Max) -> run(First, 1, [Block], Rest, Max).

run(First, Count, Run, [{Next, Block} | Rest], Max) when Next =:= First + Count, Count < Max ->
    run(First, Count + 1, [Block | Run], Rest, Max);
run(First, _Count, Run, Rest, _Max) ->
    {First, iolist_to_binary(lists:reverse(Run)), Rest}.

%% A grant of a tree with no root of its own (root none) is refused by the guard.
-doc false.
-spec init(args()) -> {shared, grant()}.
init({Root, _Rules}) when is_binary(Root) -> {shared, {make_ref(), Root}};
init({{make, Root}, _Rules}) when is_binary(Root) -> {shared, {make_ref(), {make, Root}}}.

-doc false.
-spec adopt(map()) -> map().
adopt(Volume) -> erx_f2fs_volume:adopt(Volume).

-doc false.
-spec handle_info(term(), map()) -> {ok, map()} | {stop, term()}.
handle_info(Message, Volume) -> erx_f2fs_volume:info(Message, Volume).

-doc """
The name of the tree every grant of this module serves, which its root names, so a
files mint knows it before the volume mounts (erx_fs_mint).
""".
-spec tree_name() -> binary().
tree_name() -> ?TREE.

-doc false.
-spec subtree(args(), atom(), erx_fs_grants:grantee()) -> {ok, args()} | {error, einval}.
subtree(Args, Tree, Grantee) -> erx_fs_grants:ruled(Args, Tree, Grantee).

-doc false.
-spec root(fs()) -> {{ok, binary(), node_ref(), erx_fs:qid()} | error(), map()}.
root({{Holder, Root}, Volume}) ->
    case step(root, Holder, Volume) of
        {{ok, Top, Qid}, Volume1} -> rooted(Top, Qid, names(Root), made(Root), Holder, Volume1);
        {{error, _}, _Volume1} = Failed -> Failed
    end.

%% The node the root's names walk to from the volume's root, Dir, which holds
%% nothing; each directory a walk passed is forgotten once the next walk
%% answers. A root to be made makes each directory it lacks.
rooted(Dir, Qid, [], _Make, _Holder, Volume) ->
    {{ok, ?TREE, Dir, Qid}, Volume};
rooted(Dir, _Qid, [Name | Rest], Make, Holder, Volume) ->
    {Walked, Volume1} = case step({walk, Dir, Name}, Holder, Volume) of
                            {{error, enoent}, V} when Make ->
                                step({make, {Dir, Name, {directory, 8#755, self()}}}, Holder, V);
                            Answered ->
                                Answered
                        end,
    Volume2 = released(forget, Holder, Dir, Volume1),
    case Walked of
        {ok, Node, Qid} -> rooted(Node, Qid, Rest, Make, Holder, Volume2);
        {error, _} = Error -> {Error, Volume2}
    end.

names({make, Root}) -> names(Root);
names(Root) -> binary:split(Root, <<"/">>, [global, trim_all]).

made({make, _Root}) -> true;
made(_Root) -> false.

%% One step of the volume for Holder; a step after which the volume ends,
%% eio, ends its owner.
step(Request, Holder, Volume) ->
    case erx_f2fs_volume:step(Request, Holder, Volume) of
        {ended, _Reply, _Volume1} -> exit(eio);
        Answered -> Answered
    end.

%% A grant's request on the volume.
call(Request, {{Holder, _Root}, Volume}) -> step(Request, Holder, Volume).

released(Release, Holder, Term, Volume) ->
    case erx_f2fs_volume:release(Release, Holder, Term, Volume) of
        {ended, _Volume1} -> exit(eio);
        Volume1 -> Volume1
    end.

-doc false.
-spec walk(node_ref(), binary(), fs()) -> {{ok, node_ref(), erx_fs:qid()} | error(), map()}.
walk(Dir, Name, Fs) -> call({walk, Dir, Name}, Fs).
-doc false.
-spec forget(node_ref(), fs()) -> {ok, map()}.
forget(Node, {{Holder, _Root}, Volume}) -> {ok, released(forget, Holder, Node, Volume)}.
-doc false.
-spec getattr(node_ref(), fs()) -> {{ok, erx_fs:attr()} | error(), map()}.
getattr(Node, Fs) -> call({getattr, Node}, Fs).
-doc false.
-spec open(node_ref(), non_neg_integer(), fs()) -> {{ok, handle()} | error(), map()}.
open(Node, Flags, Fs) -> call({open, Node, Flags}, Fs).
-doc false.
-spec hold(node_ref(), fs()) -> {{ok, handle()} | error(), map()}.
hold(Node, Fs) -> call({hold, Node}, Fs).
-doc false.
-spec read(handle(), non_neg_integer(), pos_integer(), fs()) -> {{ok, binary()} | error(), map()}.
read(Handle, Offset, Count, Fs) -> call({read, Handle, Offset, Count}, Fs).
-doc false.
-spec readdir(handle(), non_neg_integer(), pos_integer(), fs()) -> {{ok, [erx_fs:dirent()]} | error(), map()}.
readdir(Handle, Offset, Max, Fs) -> call({readdir, Handle, Offset, Max}, Fs).
-doc false.
-spec readlink(node_ref(), fs()) -> {{ok, binary()} | error(), map()}.
readlink(Node, Fs) -> call({readlink, Node}, Fs).
-doc false.
-spec statfs(fs()) -> {{ok, erx_fs:statfs()} | error(), map()}.
statfs(Fs) -> call(statfs, Fs).
-doc false.
-spec clunk(handle(), fs()) -> {ok, map()}.
clunk(Handle, {{Holder, _Root}, Volume}) -> {ok, released(clunk, Holder, Handle, Volume)}.
-doc false.
-spec write(handle(), non_neg_integer(), binary(), fs()) ->
          {{ok, non_neg_integer(), non_neg_integer()} | error(), map()}.
write(Handle, Offset, Bytes, Fs) -> call({write, {Handle, Offset, Bytes}}, Fs).
-doc false.
-spec make(node_ref(), binary(), erx_fs:what(), fs()) -> {term(), map()}.
make(Dir, Name, What, Fs) -> call({make, {Dir, Name, What}}, Fs).
-doc false.
-spec setattr(term(), erx_fs:changes(), fs()) -> {ok | error(), map()}.
setattr(Target, Changes, Fs) -> call({setattr, {Target, Changes}}, Fs).
-doc false.
-spec unlink(node_ref(), binary(), term(), fs()) -> {ok | error(), map()}.
unlink(Dir, Name, Kind, Fs) -> call({unlink, {Dir, Name, Kind}}, Fs).
-doc false.
-spec rename(node_ref(), binary(), node_ref(), binary(), fs()) -> {ok | error(), map()}.
rename(Dir, Name, NewDir, NewName, Fs) ->
    call({rename, {Dir, Name, NewDir, NewName}}, Fs).
-doc false.
-spec fsync(handle(), fs()) -> {ok | error(), map()}.
fsync(Handle, Fs) -> call({fsync, Handle}, Fs).
-doc false.
-spec xattr(node_ref(), term(), fs()) -> {{error, enotsup}, map()}.
xattr(_Node, _Op, {_Grant, Volume}) -> {{error, enotsup}, Volume}.

%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_f2fs_calls).
-moduledoc """
The volume's own tests' way to its requests: erx_f2fs's callbacks on a volume
process, each one call to it (erx_f2fs_volume:call/2). On the volume's pid each is
the volume's request, whose holds are the calling process's, so a test walks, opens
and forgets as a grant does without an owner's rows, and root/1 is the volume's
root. On `{Volume, Grant}`, a grant's value of erx_f2fs:init/1 that init/1 here
makes from `{Volume, Args}`, each is erx_f2fs's own callback run on the volume's
state in the volume process, through the test build's hook; with subtree/3 and
largest_node/0 this module is then an erx_fs tree of handles, whose owner reaches
the volume as a grant of the shared tree does.
""".
-behaviour(erx_fs).

-export([init/1, subtree/3, largest_node/0, root/1, walk/3, forget/2, getattr/2, open/3, hold/2, read/4,
         readdir/4, readlink/2, statfs/1, clunk/2, write/4, make/4, setattr/3, unlink/4, rename/5, fsync/2,
         xattr/3]).
-export([state/1, replace_state/2]).

init({Volume, Args}) ->
    {shared, Grant} = erx_f2fs:init(Args),
    {ok, {Volume, Grant}}.
subtree({Volume, Args}, Tree, Grantee) ->
    case erx_f2fs:subtree(Args, Tree, Grantee) of
        {ok, Rooted} -> {ok, {Volume, Rooted}};
        {error, _} = Refused -> Refused
    end.
largest_node() -> erx_f2fs:largest_node().

root(Volume) when is_pid(Volume) ->
    case erx_f2fs_volume:call(Volume, root) of
        {ok, Top, Qid} -> {ok, erx_f2fs:tree_name(), Top, Qid};
        {error, _} = Error -> Error
    end;
root(Fs) -> on(Fs, root, []).
walk(Dir, Name, Fs) -> request(Fs, walk, [Dir, Name], {walk, Dir, Name}).
forget(Node, Fs) -> request(Fs, forget, [Node], {release, forget, Node}).
getattr(Node, Fs) -> request(Fs, getattr, [Node], {getattr, Node}).
open(Node, Flags, Fs) -> request(Fs, open, [Node, Flags], {open, Node, Flags}).
hold(Node, Fs) -> request(Fs, hold, [Node], {hold, Node}).
read(Handle, Offset, Count, Fs) -> request(Fs, read, [Handle, Offset, Count], {read, Handle, Offset, Count}).
readdir(Handle, Offset, Max, Fs) -> request(Fs, readdir, [Handle, Offset, Max], {readdir, Handle, Offset, Max}).
readlink(Node, Fs) -> request(Fs, readlink, [Node], {readlink, Node}).
statfs(Fs) -> request(Fs, statfs, [], statfs).
clunk(Handle, Fs) -> request(Fs, clunk, [Handle], {release, clunk, Handle}).
write(Handle, Offset, Bytes, Fs) -> request(Fs, write, [Handle, Offset, Bytes], {write, {Handle, Offset, Bytes}}).
make(Dir, Name, What, Fs) -> request(Fs, make, [Dir, Name, What], {make, {Dir, Name, What}}).
setattr(Target, Changes, Fs) -> request(Fs, setattr, [Target, Changes], {setattr, {Target, Changes}}).
unlink(Dir, Name, Kind, Fs) -> request(Fs, unlink, [Dir, Name, Kind], {unlink, {Dir, Name, Kind}}).
rename(Dir, Name, NewDir, NewName, Fs) ->
    request(Fs, rename, [Dir, Name, NewDir, NewName], {rename, {Dir, Name, NewDir, NewName}}).
fsync(Handle, Fs) -> request(Fs, fsync, [Handle], {fsync, Handle}).
xattr(_Node, _Op, _Fs) -> {error, enotsup}.

request(Volume, _Callback, _Arguments, Request) when is_pid(Volume) -> erx_f2fs_volume:call(Volume, Request);
request(Fs, Callback, Arguments, _Request) -> on(Fs, Callback, Arguments).

on({Volume, Grant}, Callback, Arguments) ->
    erx_f2fs_volume:call(Volume, {apply, fun(State) -> apply(erx_f2fs, Callback, Arguments ++ [{Grant, State}]) end}).

%% The volume's state, as a test reads it, and the state Fun(State) put in its place.
state(Volume) -> erx_f2fs_volume:call(Volume, {apply, fun(State) -> {State, State} end}).
replace_state(Volume, Fun) ->
    erx_f2fs_volume:call(Volume, {apply, fun(State) -> Replaced = Fun(State), {Replaced, Replaced} end}).

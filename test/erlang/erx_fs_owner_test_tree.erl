%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_fs_owner_test_tree).
-moduledoc """
A stand-in tree for erx_fs_owner_tests: the erx_fs callbacks over an ETS table,
so every grant of the owner shares one tree, as an owner's grants do. A node is
an inode number. Each callback counts its calls ({calls, Callback}), and
forget counts each node it forgets ({forgets, Ino}), so a case can see that a
stopped walk ran nothing and that the owner forgets what it walked.

Its unlink of {node, Node} removes what the name names without checking that
it is Node: the stand-in trusts its owner's check, so a case sees whether the
owner made it. A read or a write of a pipe waits, and one of the disk is work
(docs/design-file-requests.md#admission), each with the calling process as
its keeper.
""".

-export([new/0, ino/2, qids/2, calls/2, forgets/2, clunks/2, refuse_holds/1,
         root/1, walk/3, forget/2, getattr/2, open/3, hold/2, read/4, write/4, readdir/4,
         readlink/2, statfs/1, clunk/2, make/4, setattr/3, unlink/4, rename/5, fsync/2]).

-define(QTDIR, 128).
-define(QTSYMLINK, 2).

%% A tree: / holds top, a/b/f, sub/s, the link l to "a", the pipe p and the disk d.
new() ->
    Tab = ets:new(?MODULE, [public, set]),
    ets:insert(Tab, {next, 100}),
    Root = node(Tab, {dir, #{}}),
    A = add(Tab, Root, <<"a">>, {dir, #{}}),
    B = add(Tab, A, <<"b">>, {dir, #{}}),
    add(Tab, B, <<"f">>, {file, <<"deep">>}),
    add(Tab, A, <<"f">>, {file, <<"hello">>}),
    Sub = add(Tab, Root, <<"sub">>, {dir, #{}}),
    add(Tab, Sub, <<"s">>, {file, <<"sub">>}),
    add(Tab, Root, <<"top">>, {file, <<"top">>}),
    add(Tab, Root, <<"l">>, {link, <<"a">>}),
    add(Tab, Root, <<"p">>, pipe),
    add(Tab, Root, <<"d">>, disk),
    {Tab, Root}.

%% The inode a path of names reaches from the root, or none.
ino({Tab, Root}, Names) ->
    lists:foldl(fun(Name, {ok, Dir}) ->
                        case ets:lookup(Tab, Dir) of
                            [{_, {dir, #{Name := Ino}}}] -> {ok, Ino};
                            _ -> none
                        end;
                   (_, none) -> none
                end, {ok, Root}, Names).

calls({Tab, _}, Callback) -> counter(Tab, {calls, Callback}).
forgets({Tab, _}, Ino) -> counter(Tab, {forgets, Ino}).
clunks({Tab, _}, Handle) -> counter(Tab, {clunks, Handle}).

%% From now on every hold/2 answers enfile, as a tree out of holds does.
refuse_holds({Tab, _}) -> ets:insert(Tab, {refuse, hold}).

root({Tab, Root} = Fs) ->
    count(Fs, root),
    {ok, <<"t">>, Root, qid(Tab, Root)}.

walk(Dir, Name, {Tab, _} = Fs) ->
    count(Fs, walk),
    case ets:lookup(Tab, Dir) of
        [{_, {dir, #{Name := Ino}}}] -> {ok, Ino, qid(Tab, Ino)};
        [{_, {dir, _}}] -> {error, enoent};
        _ -> {error, enotdir}
    end.

forget(Ino, {Tab, _} = Fs) ->
    count(Fs, forget),
    ets:update_counter(Tab, {forgets, Ino}, 1, {{forgets, Ino}, 0}),
    ok.

%% A mode's type bits, as a tree's getattr gives them with the permissions: S_IFDIR,
%% S_IFLNK or S_IFREG by the node's qid.
type_bits({?QTDIR, _, _}) -> 8#040000;
type_bits({?QTSYMLINK, _, _}) -> 8#120000;
type_bits(_) -> 8#100000.

%% The qid of each node a path of names reaches from the root, in order.
qids({Tab, _} = Fs, Names) ->
    [begin {ok, Ino} = ino(Fs, lists:sublist(Names, N)), qid(Tab, Ino) end
     || N <- lists:seq(1, length(Names))].

getattr(Ino, {Tab, _} = Fs) ->
    count(Fs, getattr),
    [{_, What}] = ets:lookup(Tab, Ino),
    Size = case What of {file, Data} -> byte_size(Data); _ -> 0 end,
    {ok, #{valid => 16#7ff bor 16#2000, qid => qid(Tab, Ino), mode => type_bits(qid(Tab, Ino)) bor 8#644, uid => 0, gid => 0, nlink => 1,
           rdev => 0, size => Size, blksize => 4096, blocks => 0,
           atime_sec => 1, atime_nsec => 0, mtime_sec => 2, mtime_nsec => 0,
           ctime_sec => 3, ctime_nsec => 0, btime_sec => 0, btime_nsec => 0,
           gen => 0, data_version => Ino * 10}}.

open(Ino, Flags, Fs) ->
    count(Fs, open),
    {ok, {Ino, Flags}}.

read({Ino, _}, Offset, Count, {Tab, _} = Fs) ->
    count(Fs, read),
    case ets:lookup(Tab, Ino) of
        [{_, {file, Data}}] when Offset >= byte_size(Data) -> {ok, <<>>};
        [{_, {file, Data}}] -> {ok, binary:part(Data, Offset, min(Count, byte_size(Data) - Offset))};
        [{_, pipe}] -> {wait, self(), {read, Ino, Count}};
        [{_, disk}] -> {work, self(), {read, Ino, Count}};
        _ -> {error, eisdir}
    end.

write({Ino, _}, Offset, Bytes, {Tab, _} = Fs) ->
    count(Fs, write),
    case ets:lookup(Tab, Ino) of
        [{_, {file, Data}}] ->
            Head = binary:part(<<Data/binary, 0:(max(0, Offset - byte_size(Data)) * 8)>>, 0, Offset),
            ets:insert(Tab, {Ino, {file, <<Head/binary, Bytes/binary>>}}),
            {ok, byte_size(Bytes), Offset};
        [{_, pipe}] ->
            {wait, self(), {write, Ino, Bytes}};
        [{_, disk}] ->
            {work, self(), {write, Ino, Bytes}};
        _ ->
            {error, eisdir}
    end.

readdir({Ino, _}, Offset, Max, {Tab, _} = Fs) ->
    count(Fs, readdir),
    [{_, {dir, Entries}}] = ets:lookup(Tab, Ino),
    Listed = lists:zip(lists:seq(1, map_size(Entries)), lists:sort(maps:to_list(Entries))),
    {ok, [{qid(Tab, Node), Index, 0, Name} || {Index, {Name, Node}} <- Listed, Index > Offset,
                                             Index =< Offset + Max]}.

readlink(Ino, {Tab, _} = Fs) ->
    count(Fs, readlink),
    case ets:lookup(Tab, Ino) of
        [{_, {link, Target}}] -> {ok, Target};
        _ -> {error, einval}
    end.

statfs(Fs) ->
    count(Fs, statfs),
    {ok, #{type => 1, bsize => 4096, blocks => 10, bfree => 5, bavail => 5, files => 10,
           ffree => 5, fsid => 7, namelen => 255}}.

clunk(Handle, {Tab, _} = Fs) ->
    count(Fs, clunk),
    ets:update_counter(Tab, {clunks, Handle}, 1, {{clunks, Handle}, 0}),
    ok.

%% A hold of Ino for an open with no access, clunked as any handle is.
hold(Ino, {Tab, _} = Fs) ->
    count(Fs, hold),
    case ets:member(Tab, refuse) of
        true -> {error, enfile};
        false -> {ok, {held, Ino}}
    end.

make(Dir, Name, What, {Tab, _} = Fs) ->
    count(Fs, make),
    [{_, {dir, Entries}}] = ets:lookup(Tab, Dir),
    case {Entries, What} of
        {#{Name := _}, _} ->
            {error, eexist};
        {#{}, {file, _, Flags}} ->
            Ino = add(Tab, Dir, Name, {file, <<>>}),
            {ok, Ino, qid(Tab, Ino), {Ino, Flags}};
        {#{}, {directory, _, _}} ->
            Ino = add(Tab, Dir, Name, {dir, #{}}),
            {ok, Ino, qid(Tab, Ino)};
        {#{}, {symlink, Target}} ->
            Ino = add(Tab, Dir, Name, {link, Target}),
            {ok, Ino, qid(Tab, Ino)};
        {#{}, {link, Ino}} ->
            ets:insert(Tab, {Dir, {dir, Entries#{Name => Ino}}}),
            {ok, Ino, qid(Tab, Ino)}
    end.

setattr(_, _, Fs) ->
    count(Fs, setattr),
    ok.

unlink(Dir, Name, _Kind, {Tab, _} = Fs) ->
    count(Fs, unlink),
    case ets:lookup(Tab, Dir) of
        [{_, {dir, #{Name := _} = Entries}}] ->
            ets:insert(Tab, {Dir, {dir, maps:remove(Name, Entries)}}),
            ok;
        _ ->
            {error, enoent}
    end.

rename(Dir, Name, ToDir, ToName, {Tab, _} = Fs) ->
    count(Fs, rename),
    case ets:lookup(Tab, Dir) of
        [{_, {dir, #{Name := Ino} = Entries}}] ->
            ets:insert(Tab, {Dir, {dir, maps:remove(Name, Entries)}}),
            [{_, {dir, To}}] = ets:lookup(Tab, ToDir),
            ets:insert(Tab, {ToDir, {dir, To#{ToName => Ino}}}),
            ok;
        _ ->
            {error, enoent}
    end.

fsync(_, Fs) ->
    count(Fs, fsync),
    ok.

node(Tab, What) ->
    Ino = ets:update_counter(Tab, next, 1),
    ets:insert(Tab, {Ino, What}),
    Ino.

add(Tab, Dir, Name, What) ->
    Ino = node(Tab, What),
    [{_, {dir, Entries}}] = ets:lookup(Tab, Dir),
    ets:insert(Tab, {Dir, {dir, Entries#{Name => Ino}}}),
    Ino.

%% A qid whose type, version and path each differ from node to node.
qid(Tab, Ino) ->
    case ets:lookup(Tab, Ino) of
        [{_, {dir, _}}] -> {?QTDIR, Ino rem 3, Ino};
        [{_, {link, _}}] -> {?QTSYMLINK, Ino rem 5, Ino};
        _ -> {0, Ino rem 7, Ino}
    end.

count({Tab, _}, Callback) ->
    ets:update_counter(Tab, {calls, Callback}, 1, {{calls, Callback}, 0}).

counter(Tab, Key) ->
    case ets:lookup(Tab, Key) of
        [{_, Count}] -> Count;
        [] -> 0
    end.

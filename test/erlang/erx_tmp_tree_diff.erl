%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_tmp_tree_diff).
-moduledoc """
The oracle's half of the differential test of /tmp's tree in C
(liberx/erx_tmp_tree.c against erx_ramfs_core, test/host/erx_tmp_tree_test.rb).

`write(Seed, Count, Cases, Expected)` makes Count random sequences of
requests (create, write, read, truncate, rename, unlink, mkdir, rmdir,
readdir, getattr, setattr, links, holds, walks), each on a fresh tree,
runs them through `erx_ramfs_core:step/4` with `check/1` after every step,
and writes the requests to Cases and the replies and each sequence's final
tree to Expected, in the text form test/fixtures/tmp_tree_driver.c reads
and prints. Step K of a case takes stamp K + 1 and the time 1000 * (K + 1);
the root takes stamp 1.

Requests mostly name nodes and handles earlier replies gave, from a small
pool of names, so names collide, directories fill and empty and nodes lose
their last name while open; a few are malformed or name nothing, so the
refusals are compared too.
""".

-export([write/1]).

-define(KINDS, #{file => 1, directory => 2, symlink => 3}).
-define(ACCESS, [{0, none}, {1, read}, {2, write}, {3, read_write}]).
-define(OPTIONS, [{1, trunc}, {2, append}, {4, excl}, {8, directory}]).

-record(gen, {inos = [] :: [pos_integer()],
              handles = [] :: [pos_integer()]}).

write([Seed, Count, CasesPath, ExpectedPath]) ->
    rand:seed(exsss, {list_to_integer(Seed), 7, 11}),
    {ok, Cases} = file:open(CasesPath, [write, raw, binary]),
    {ok, Expected} = file:open(ExpectedPath, [write, raw, binary]),
    lists:foreach(fun(I) -> one_case(I, Cases, Expected) end,
                  lists:seq(1, list_to_integer(Count))),
    ok = file:close(Cases),
    ok = file:close(Expected).

one_case(I, Cases, Expected) ->
    Cap = pick([0, 900, 20000, 200000, 4194304, 4194304]),
    Steps = 30 + rand:uniform(170),
    ok = file:write(Cases, io_lib:format("case ~b ~b ~b~n", [I, Cap, Steps])),
    ok = file:write(Expected, io_lib:format("case ~b~n", [I])),
    Tree0 = erx_ramfs_core:new(Cap, 1, 1000),
    Gen0 = #gen{inos = [1]},
    {Tree, _Gen} = lists:foldl(
                     fun(K, {Tree1, Gen1}) ->
                             {Line, Request} = request(Gen1),
                             Stamp = K + 1,
                             {Reply, Tree2} = erx_ramfs_core:step(Request, Stamp, 1000 * Stamp, Tree1),
                             ok = erx_ramfs_core:check(Tree2),
                             ok = file:write(Cases, [Line, $\n]),
                             ok = file:write(Expected, [reply(Request, Reply), $\n]),
                             {Tree2, learn(Reply, Gen1)}
                     end, {Tree0, Gen0}, lists:seq(1, Steps)),
    ok = file:write(Expected, dump(Tree)).

%% ---------------------------------------------------------------------------
%% Requests: each the line the driver reads and the oracle's term
%% ---------------------------------------------------------------------------

request(Gen) ->
    case pick([walk, walk, walk, forget, getattr, open, open, hold, mkfile, mkfile, mkfile,
               mkdir, mkdir, symlink, link, mknod, read, read, write, write, write, readdir,
               readdir, readlink, setattr_h, setattr_n, unlink, unlink, rmdir, rename, rename,
               fsync, clunk, clunk, statfs]) of
        walk ->
            {D, N} = {ino(Gen), name()},
            {line([walk, D, hex(N)]), {walk, D, N}};
        forget ->
            I = ino(Gen),
            {line([forget, I]), {forget, I}};
        getattr ->
            I = ino(Gen),
            {line([getattr, I]), {getattr, I}};
        open ->
            {I, {A, AC}, {O, OL}} = {ino(Gen), access(), options()},
            {line([open, I, A, O]), {open, I, {AC, OL}}};
        hold ->
            I = ino(Gen),
            {line([hold, I]), {hold, I}};
        mkfile ->
            {D, N, M, {A, AC}, {O, OL}} = {dir(Gen), name(), mode(), access(), options()},
            {line([mkfile, D, hex(N), M, A, O]), {make, D, N, {file, M, {AC, OL}}}};
        mkdir ->
            {D, N, M} = {dir(Gen), name(), mode()},
            {line([mkdir, D, hex(N), M]), {make, D, N, {directory, M}}};
        symlink ->
            {D, N, T} = {dir(Gen), name(), text()},
            {line([symlink, D, hex(N), hex(T)]), {make, D, N, {symlink, T}}};
        link ->
            {D, N, T} = {dir(Gen), name(), ino(Gen)},
            {line([link, D, hex(N), T]), {make, D, N, {link, T}}};
        mknod ->
            {D, N} = {dir(Gen), name()},
            {line([mknod, D, hex(N)]), {make, D, N, {node, 0, 0, 0}}};
        read ->
            H = handle(Gen),
            {Off, Count} = {offset(), pick([0, 1, 100, 4096, 5000, 65536, 70000, -1])},
            {line([read, H, Off, Count]), {read, H, Off, Count}};
        write ->
            H = handle(Gen),
            {Off, S, Len} = {offset(), rand:uniform(250), pick([0, 1, 100, 4096, 4097, 9000, 65536])},
            {line([write, H, Off, S, Len]), {write, H, Off, fill(S, Len)}};
        readdir ->
            H = handle(Gen),
            {Off, Max} = {pick([0, 0, 0, 1, 2, 3, 5, -1]), pick([-1, 0, 1, 2, 3, 20])},
            {line([readdir, H, Off, Max]), {readdir, H, Off, Max}};
        readlink ->
            I = ino(Gen),
            {line([readlink, I]), {readlink, I}};
        setattr_h ->
            H = handle(Gen),
            {Set, Line, Changes} = changes(),
            {line([setattr_h, H, Set | Line]), {setattr, {open, H}, Changes}};
        setattr_n ->
            I = ino(Gen),
            {Set, Line, Changes} = changes(),
            {line([setattr_n, I, Set | Line]), {setattr, {node, I}, Changes}};
        unlink ->
            {D, N} = {dir(Gen), name()},
            {K, KT, Ino} = pick([{0, file, 0}, {0, file, 0}, {2, node, ino(Gen)}]),
            Kind = case KT of node -> {node, Ino}; _ -> KT end,
            {line([unlink, D, hex(N), K, Ino]), {unlink, D, N, Kind}};
        rmdir ->
            {D, N} = {dir(Gen), name()},
            {line([unlink, D, hex(N), 1, 0]), {unlink, D, N, directory}};
        rename ->
            {D, N, ND, NN} = {dir(Gen), name(), dir(Gen), name()},
            {line([rename, D, hex(N), ND, hex(NN)]), {rename, D, N, ND, NN}};
        fsync ->
            H = handle(Gen),
            {line([fsync, H]), {fsync, H}};
        clunk ->
            H = handle(Gen),
            {line([clunk, H]), {clunk, H}};
        statfs ->
            {"statfs", statfs}
    end.

line(Words) ->
    lists:join($\s, [word(W) || W <- Words]).

word(W) when is_atom(W) -> atom_to_list(W);
word(W) when is_integer(W) -> integer_to_list(W);
word(W) -> W.

pick(List) -> lists:nth(rand:uniform(length(List)), List).

%% A node earlier replies named, the later ones likelier, or one that never was.
ino(#gen{inos = Inos}) ->
    case rand:uniform(20) of
        1 -> pick([999999, 0]);
        R when R < 12 -> pick(lists:sublist(Inos, 4));
        _ -> pick(Inos)
    end.

%% A directory: the root more often than any other node.
dir(Gen) ->
    case rand:uniform(3) of
        1 -> 1;
        _ -> ino(Gen)
    end.

%% A handle an earlier reply gave, the later ones likelier, clunked ones
%% included, so a repeated clunk and a use after it come up; or one that
%% names no open, such as a node's inode number.
handle(#gen{handles = []} = Gen) ->
    stray_handle(Gen);
handle(#gen{handles = Handles} = Gen) ->
    case rand:uniform(6) of
        1 -> stray_handle(Gen);
        R when R < 4 -> pick(lists:sublist(Handles, 3));
        _ -> pick(Handles)
    end.

stray_handle(Gen) ->
    case rand:uniform(3) of
        1 -> pick([999999, 0]);
        _ -> ino(Gen)
    end.

bool(true) -> 1;
bool(false) -> 0.

access() -> pick(tl(?ACCESS) ++ tl(?ACCESS) ++ ?ACCESS).

options() ->
    Bits = pick([0, 0, 0, 1, 2, 4, 8, 3, 5]),
    {Bits, [O || {B, O} <- ?OPTIONS, Bits band B =/= 0]}.

mode() -> pick([8#755, 8#755, 8#644, 8#700, 8#600, 8#500, 8#400, 8#300, 8#000, 8#7777, 8#100755]).

name() ->
    case rand:uniform(40) of
        1 -> pick([<<>>, <<".">>, <<"..">>, <<"a/b">>, <<"x", 0>>,
                   binary:copy(<<"n">>, 255), binary:copy(<<"n">>, 256)]);
        _ -> pick([<<"a">>, <<"b">>, <<"c">>, <<"d">>, <<"e">>, <<"long name">>])
    end.

text() ->
    pick([<<"target">>, <<"../x">>, <<"/tmp/a">>, <<>>, <<"a", 0, "b">>,
          binary:copy(<<"t">>, 384), binary:copy(<<"t">>, 385),
          binary:copy(<<"t">>, 4095), binary:copy(<<"t">>, 4096)]).

offset() -> pick([0, 0, 0, 1, 100, 4095, 4096, 5000, 12288, 40000, -1,
                  9223372036854775800, 9223372036854775807]).

changes() ->
    %% A time set to now always names its field, as erx_fs:setattr_changes/1 makes it.
    Set0 = rand:uniform(256) - 1,
    Set = Set0 band bnot ((bnot Set0 band 16#50) bsl 1),
    Mode = mode(),
    {Uid, Gid} = pick([{0, 0}, {0, 0}, {0, 0}, {5, 0}, {0, 5}]),
    Size = pick([0, 1, 100, 4096, 5000, 30000, -1]),
    {Atime, Mtime} = {rand:uniform(100000), rand:uniform(100000)},
    Fields = [{16#01, mode, Mode}, {16#02, uid, Uid}, {16#04, gid, Gid}, {16#08, size, Size},
              {16#10, atime, time(Set, 16#20, Atime)}, {16#40, mtime, time(Set, 16#80, Mtime)}],
    Changes = maps:from_list([{K, V} || {B, K, V} <- Fields, Set band B =/= 0]),
    {Set, [Mode, Uid, Gid, Size, Atime, Mtime], Changes}.

time(Set, NowBit, _Time) when Set band NowBit =/= 0 -> now;
time(_Set, _NowBit, Time) -> Time.

%% A write's bytes, which the driver makes the same way.
fill(Seed, Len) ->
    << <<((Seed * 7 + I * 131 + (I bsr 8)) band 255)>> || I <- lists:seq(0, Len - 1) >>.

learn({ok, Ino, _Qid}, Gen) -> add_ino(Ino, Gen);
learn({ok, Ino, _Qid, Handle}, Gen) -> add_handle(Handle, add_ino(Ino, Gen));
learn({ok, Handle}, Gen) when is_integer(Handle) -> add_handle(Handle, Gen);
learn(_Reply, Gen) -> Gen.

add_ino(Ino, #gen{inos = Inos} = Gen) -> Gen#gen{inos = [Ino | lists:delete(Ino, Inos)]}.

add_handle(H, #gen{handles = Hs} = Gen) -> Gen#gen{handles = [H | Hs]}.

%% ---------------------------------------------------------------------------
%% Replies and trees as the driver prints them
%% ---------------------------------------------------------------------------

reply(_Request, ok) ->
    "ok";
reply(_Request, {error, Posix}) ->
    ["error ", string:uppercase(atom_to_list(Posix))];
reply(_Request, {ok, Ino, {_, _, _} = Qid}) ->
    line([made, Ino | qid(Qid)]);
reply(_Request, {ok, Ino, Qid, Handle}) ->
    line([made, Ino | qid(Qid)] ++ [handle, Handle]);
reply(_Request, {ok, Handle}) when is_integer(Handle) ->
    line([handle, Handle]);
reply(statfs, {ok, #{bsize := B, blocks := Bl, bfree := Bf, bavail := Ba, files := F,
                     ffree := Ff, namelen := N}}) ->
    line([statfs, B, Bl, Bf, Ba, F, Ff, N]);
reply(_Request, {ok, #{kind := K, mode := M, nlink := L, size := S, blocks := Bl,
                       atime := A, mtime := Mt, ctime := C, ino := I, data_version := V}}) ->
    line([attr, maps:get(K, ?KINDS), M, L, S, Bl, A, Mt, C, I, V]);
reply({read, _, _, _}, {ok, Data}) ->
    line([data, byte_size(Data), fnv(Data)]);
reply({readlink, _}, {ok, Text}) ->
    line([text, hex(Text)]);
reply(_Request, {ok, Count, At}) ->
    line([wrote, Count, At]);
reply(_Request, {ok, Entries}) when is_list(Entries) ->
    line([dir, length(Entries)] ++ lists:append([qid(Q) ++ [Seq, hex(N)] || {Q, Seq, N} <- Entries])).

qid({Kind, Version, Ino}) -> [maps:get(Kind, ?KINDS), Version, Ino].

%% The tree, read from erx_ramfs_core's records: the oracle keeps its
%% representation to itself, and only this test looks inside.
dump({tree, Nodes, Root, Walked, Handles, Held, Cap}) ->
    Header = line([tree, Held, Cap, Root, map_size(Nodes)]),
    [Header, $\n | [node_dump(Ino, maps:get(Ino, Nodes), sets:is_element(Ino, Walked))
                    || Ino <- lists:sort(maps:keys(Nodes))]]
        ++ [open_dump(H, maps:get(H, Handles)) || H <- lists:sort(maps:keys(Handles))].

open_dump(Handle, {Ino, Access, Append}) ->
    {A, Access} = lists:keyfind(Access, 2, ?ACCESS),
    [line([open, Handle, Ino, A, bool(Append)]), $\n].

node_dump(Ino, {node, Data, Mode, Links, Opens, Size, Atime, Mtime, Ctime, Version}, Walked) ->
    Kind = maps:get(element(1, Data), ?KINDS),
    [line([node, Ino, Kind, Mode, Links, Opens, Size, Atime, Mtime, Ctime, Version, bool(Walked)]),
     $\n | data_dump(Data)].

data_dump({file, Chunks}) ->
    [[line([chunk, I, fnv(maps:get(I, Chunks))]), $\n] || I <- lists:sort(maps:keys(Chunks))];
data_dump({directory, Parent, Entries, Order, Next}) ->
    P = case Parent of none -> 0; _ -> Parent end,
    [[line([directory, P, Next]), $\n] |
     [[line([entry, Seq, element(1, maps:get(Name, Entries)), hex(Name)]), $\n]
      || {Seq, Name} <- gb_trees:to_list(Order)]];
data_dump({symlink, Text}) ->
    [[line([link, hex(Text)]), $\n]].

hex(<<>>) -> "-";
hex(Bin) -> [io_lib:format("~2.16.0b", [B]) || <<B>> <= Bin].

%% FNV-1a, 64 bits.
fnv(Bin) ->
    fnv(Bin, 16#cbf29ce484222325).

fnv(<<B, Rest/binary>>, H) ->
    fnv(Rest, ((H bxor B) * 16#100000001b3) band 16#ffffffffffffffff);
fnv(<<>>, H) ->
    H.

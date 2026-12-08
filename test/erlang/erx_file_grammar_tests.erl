%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% EUnit cases of erx_file_grammar, the term grammar abi/protocols/file.txt generates:
%% every record of the table decodes, a place walks only plain names within its bounds,
%% a tag names an entry of its pool, writes/1 and changes/1 follow the table's marks,
%% and a reply is held to its record. test/host/erx_file_grammar_test.rb runs them, and
%% the fuzz target takes its valid records from records/0.

-module(erx_file_grammar_tests).
-include_lib("eunit/include/eunit.hrl").
-export([records/0]).

-define(G, erx_file_grammar).
-define(WORK, {work, 0, 1}).
-define(WAIT, {wait, 3, 7}).
-define(PLACE, {grant, 5, [<<"usr">>, <<"lib">>]}).
-define(AT, {open, 9, []}).
-define(NAMES, [<<"usr">>, <<"lib">>]).
-define(QID, {16#80, 3, 99}).

%% One valid record of each operation of the table.
records() ->
    [{open, ?WORK, ?PLACE, read, [], 0},
     {open, ?WORK, ?AT, none, [nofollow], 0},
     {close, ?WORK, 9},
     {read, ?WORK, 9, 0, 65536},
     {read, ?WAIT, 9, 0, 1},
     {write, ?WORK, 9, 100, <<"bytes">>},
     {write, ?WAIT, 9, 0, <<"b">>},
     {getattr, ?WORK, ?AT},
     {setattr, ?WORK, ?PLACE, #{mode => 8#644, atime => {1, 0}}},
     {readdir, ?WORK, 9, 0, 4096},
     {mkdir, ?WORK, ?PLACE, <<"d">>, 8#755, false},
     {unlink, ?WORK, ?PLACE, <<"d">>, true},
     {rename, ?WORK, ?PLACE, <<"a">>, {grant, 5, []}, <<"b">>},
     {link, ?WORK, ?AT, ?PLACE, <<"l">>},
     {symlink, ?WORK, ?PLACE, <<"s">>, <<"../x">>},
     {readlink, ?WORK, ?PLACE},
     {statfs, ?WORK, ?AT},
     {fsync, ?WORK, 9, false},
     {getxattr, ?WORK, ?AT, <<"user.a">>, 255},
     {listxattr, ?WORK, ?AT, 1024},
     {setxattr, ?WORK, ?AT, <<"user.a">>, <<"v">>, either},
     {removexattr, ?WORK, ?AT, <<"user.a">>},
     {lock, ?WORK, 9, wrlck, 0, 0, 42, false},
     {lock, ?WAIT, 9, rdlck, 10, 5, 42, true},
     {getlock, ?WORK, 9, wrlck, 0, 0, 42},
     {remove, ?WORK, 9},
     {rename_open, ?WORK, 9, ?PLACE, <<"g">>},
     {cancel, ?WAIT}].

ok(Record) -> ?G:decode(Record) =:= {ok, Record}.

every_operation_decodes_test() ->
    [?assertEqual({ok, Record}, ?G:decode(Record)) || Record <- records()],
    ?assertEqual(lists:sort(?G:operations()),
                 lists:usort([element(1, Record) || Record <- records()])).

%% A name in a place or a name field: at most name_max bytes.
name_test() ->
    Longest = binary:copy(<<"n">>, 255),
    TooLong = binary:copy(<<"n">>, 256),
    ?assert(?G:is_name(Longest)),
    ?assertNot(?G:is_name(TooLong)),
    ?assert(ok({getattr, ?WORK, {grant, 1, [Longest]}})),
    ?assertNot(ok({getattr, ?WORK, {grant, 1, [TooLong]}})),
    ?assertNot(ok({mkdir, ?WORK, ?PLACE, TooLong, 0, false})).

%% A walk only descends: no "..", ".", empty name, slash, NUL or invalid UTF-8.
dotdot_test() ->
    [begin
         ?assertNot(?G:is_name(Bad)),
         ?assertNot(ok({getattr, ?WORK, {grant, 1, [<<"a">>, Bad]}})),
         ?assertNot(ok({mkdir, ?WORK, ?PLACE, Bad, 0, false}))
     end || Bad <- [<<"..">>, <<".">>, <<>>, <<"a/b">>, <<"a", 0>>, <<16#ff>>, "a", a]],
    ?assert(?G:is_name(<<"...">>)),
    ?assert(?G:is_name(<<"..a">>)).

place_test() ->
    Names = lists:duplicate(16, <<"a">>),
    ?assert(ok({getattr, ?WORK, {grant, 1, Names}})),
    ?assert(ok({getattr, ?WORK, {open, 16#ffffffff, Names}})),
    ?assertNot(ok({getattr, ?WORK, {grant, 1, [<<"a">> | Names]}})),
    ?assertNot(ok({getattr, ?WORK, {open, 16#100000000, []}})),
    ?assertNot(ok({getattr, ?WORK, {grant, -1, []}})),
    ?assertNot(ok({getattr, ?WORK, {grant, 1, [<<"a">> | <<"b">>]}})),
    ?assertNot(ok({getattr, ?WORK, {root, 1, []}})),
    ?assertNot(ok({getattr, ?WORK, 9})),
    ?assertNot(ok({read, ?WORK, ?AT, 0, 1})).

tag_test() ->
    Read = fun(Tag) -> {read, Tag, 9, 0, 1} end,
    ?assert(ok(Read({work, 15, 16#ffffffff}))),
    ?assertNot(ok(Read({work, 16, 0}))),
    ?assertNot(ok(Read({work, -1, 0}))),
    ?assertNot(ok(Read({work, 0, 16#100000000}))),
    ?assertNot(ok(Read({other, 0, 0}))),
    ?assertNot(ok(Read({work, 0}))),
    %% A caller of the owner's own domain tags its record with a reference of its own.
    ?assert(ok(Read(make_ref()))),
    ?assertNot(ok(Read(self()))),
    %% A read or a write, sent again after held, and a lock that asks to wait take a
    %% wait entry; such a lock may take a work one.
    ?assert(ok(Read(?WAIT))),
    ?assert(ok({write, ?WAIT, 9, 0, <<>>})),
    ?assertNot(ok({getattr, ?WAIT, ?AT})),
    ?assertNot(ok({lock, ?WAIT, 9, wrlck, 0, 0, 1, false})),
    ?assert(ok({lock, ?WORK, 9, wrlck, 0, 0, 1, true})),
    ?assertNot(ok({lock, ?WAIT, 9, wrlck, 0, 0, 1, yes})),
    %% A cancel names a waiting record's tag.
    ?assertNot(ok({cancel, ?WORK})),
    ?assertNot(ok({cancel, ?WAIT, 9})).

bounds_test() ->
    ?assertNot(ok({read, ?WORK, 9, 0, 65537})),
    ?assert(ok({read, ?WORK, 9, 16#7fffffffffffffff, 0})),
    ?assertNot(ok({read, ?WORK, 9, 16#8000000000000000, 0})),
    ?assertNot(ok({write, ?WORK, 9, 0, binary:copy(<<0>>, 65537)})),
    ?assertNot(ok({open, ?WORK, ?PLACE, read, [], 8#10000})),
    ?assertNot(ok({open, ?WORK, ?PLACE, all, [], 0})),
    ?assertNot(ok({open, ?WORK, ?PLACE, read, [create | trunc], 0})),
    ?assertNot(ok({open, ?WORK, ?PLACE, read, lists:duplicate(8, create), 0})),
    ?assertNot(ok({symlink, ?WORK, ?PLACE, <<"s">>, <<"a", 0>>})),
    ?assertNot(ok({symlink, ?WORK, ?PLACE, <<"s">>, binary:copy(<<"a">>, 4096)})),
    ?assertNot(ok({setxattr, ?WORK, ?AT, <<>>, <<>>, either})),
    ?assertNot(ok({setattr, ?WORK, ?PLACE, #{mode => 0, colour => blue}})),
    ?assertNot(ok({setattr, ?WORK, ?PLACE, #{size => -1}})),
    ?assert(ok({setattr, ?WORK, ?PLACE, #{mtime => {0, 999999999}}})),
    ?assertNot(ok({setattr, ?WORK, ?PLACE, #{mtime => {0, 1000000000}}})),
    ?assertNot(ok({setattr, ?WORK, ?PLACE, [{mode, 0}]})),
    ?assertNot(ok({close, ?WORK, 9, extra})),
    ?assertEqual({error, einval}, ?G:decode(not_a_record)).

%% Only a lock that asks to wait takes a wait entry first, whatever its tag; a read or a
%% write takes one only once its owner answered it held, so pool/1 sends it to work.
pool_test() ->
    Lock = fun(Tag, Wait) -> {lock, Tag, 9, wrlck, 0, 0, 1, Wait} end,
    ?assertEqual(wait, ?G:pool(Lock(none, true))),
    ?assertEqual(work, ?G:pool(Lock(none, false))),
    ?assertEqual(work, ?G:pool({getlock, none, 9, wrlck, 0, 0, 1})),
    ?assertEqual(work, ?G:pool({read, none, 9, 0, 1})),
    [?assertEqual(ok(setelement(2, Record, ?WAIT)), ?G:pool(Record) =:= wait)
     || Record <- [Lock(?WORK, true), Lock(?WORK, false) | records()],
        not lists:member(element(1, Record), [cancel, read, write])].

writes_test() ->
    Open = fun(Access, Flags) -> {open, ?WORK, ?PLACE, Access, Flags, 0} end,
    ?assertNot(?G:writes(Open(read, [nofollow, directory]))),
    ?assertNot(?G:writes(Open(none, []))),
    ?assert(?G:writes(Open(write, []))),
    ?assert(?G:writes(Open(rdwr, []))),
    ?assert(?G:writes(Open(read, [trunc]))),
    ?assert(?G:writes(Open(read, [create]))),
    ?assertEqual([bytes, size, names], ?G:changes(Open(rdwr, [create, trunc]))),
    ?assertEqual([attrs], ?G:changes({setattr, ?WORK, ?PLACE, #{}})),
    ?assertEqual([attrs, size], ?G:changes({setattr, ?WORK, ?PLACE, #{size => 0}})),
    Writing = [write, setattr, mkdir, unlink, rename, link, symlink, setxattr, removexattr, remove, rename_open],
    [?assertEqual(lists:member(element(1, Record), Writing) orelse element(1, Record) =:= open
                      andalso element(4, Record) =/= read andalso element(4, Record) =/= none,
                  ?G:writes(Record)) || Record <- records()],
    ?assert(?G:writes({write, ?WORK, 9, 0, not_bytes})),
    %% A term that is no record is refused as writing, so a skipped decode/1 fails closed.
    ?assert(?G:writes(junk)).

reply_test() ->
    Read = {read, ?WORK, 9, 0, 4},
    ?assertEqual({ok, {ok, <<"abcd">>}}, ?G:decode_reply(Read, {ok, <<"abcd">>})),
    ?assertEqual({error, eio}, ?G:decode_reply(Read, {ok, <<"abcde">>})),
    Write = {write, ?WORK, 9, 0, <<"ab">>},
    ?assertEqual({ok, {ok, 2, 7}}, ?G:decode_reply(Write, {ok, 2, 7})),
    ?assertEqual({error, eio}, ?G:decode_reply(Write, {ok, 2})),
    ?assertEqual({error, eio}, ?G:decode_reply(Write, {ok, 3, 7})),
    ?assertEqual({ok, {error, eagain}}, ?G:decode_reply(Read, {error, eagain})),
    ?assertEqual({ok, {error, enoent}}, ?G:decode_reply(junk, {error, enoent})),
    ?assertEqual({error, eio}, ?G:decode_reply(Read, {error, not_an_errno})),
    ?assertEqual({error, eio}, ?G:decode_reply(Read, ok)),
    ?assertEqual({error, eio}, ?G:decode_reply(junk, ok)),
    Get = {getxattr, ?WORK, ?AT, <<"user.a">>, 1},
    ?assertEqual({error, eio}, ?G:decode_reply(Get, {ok, <<"ab">>})),
    %% A cancel has no reply of its own: the record it cancels is answered.
    ?assertEqual({error, eio}, ?G:decode_reply({cancel, ?WAIT}, ok)),
    Lock = {getlock, ?WORK, 9, wrlck, 0, 0, 1},
    ?assertEqual({ok, {ok, unlck, 0, 0, 0}}, ?G:decode_reply(Lock, {ok, unlck, 0, 0, 0})),
    ?assertEqual({error, eio}, ?G:decode_reply(Lock, {ok, none, 0, 0, 0})).

%% A walk stops at a link among the place's names, and only a place field's walk does;
%% its qids are those of the names walked and, at a link, the link's.
walked_test() ->
    Rename = {rename, ?WORK, ?PLACE, <<"a">>, {grant, 5, [<<"x">>]}, <<"b">>},
    W = fun(Field, Count, Met, N) -> {walked, Field, Count, Met, lists:duplicate(N, ?QID)} end,
    ?assertEqual({ok, W(place, 1, link, 2)}, ?G:decode_reply(Rename, W(place, 1, link, 2))),
    ?assertEqual({error, eio}, ?G:decode_reply(Rename, W(place, 1, link, 1))),
    ?assertEqual({error, eio}, ?G:decode_reply(Rename, W(place, 2, link, 3))),
    ?assertEqual({ok, W(to, 0, link, 1)}, ?G:decode_reply(Rename, W(to, 0, link, 1))),
    ?assertEqual({error, eio}, ?G:decode_reply(Rename, W(to, 0, link, 0))),
    ?assertEqual({error, eio}, ?G:decode_reply(Rename, W(to, 1, link, 2))),
    ?assertEqual({ok, W(place, 1, enoent, 1)}, ?G:decode_reply(Rename, W(place, 1, enoent, 1))),
    ?assertEqual({error, eio}, ?G:decode_reply(Rename, W(place, 1, enoent, 2))),
    ?assertEqual({error, eio}, ?G:decode_reply(Rename, {walked, place, 1, link, [?QID, {1, 2}]})),
    ?assertEqual({error, eio}, ?G:decode_reply(Rename, {walked, place, 1, link})),
    ?assertEqual({error, eio}, ?G:decode_reply(Rename, W(name, 0, link, 1))),
    ?assertEqual({error, eio}, ?G:decode_reply({getattr, ?WORK, ?AT}, W(place, 0, link, 1))),
    ?assertEqual({error, eio}, ?G:decode_reply({read, ?WORK, 9, 0, 1}, W(place, 0, link, 1))).

%% An open answers a qid for each name it walked, or its start's for none; mkdir and
%% symlink the made node's.
qids_test() ->
    Open = fun(Names) -> {open, ?WORK, {grant, 5, Names}, none, [], 0} end,
    Q = fun(N) -> lists:duplicate(N, ?QID) end,
    ?assertEqual({ok, {ok, 3, Q(1)}}, ?G:decode_reply(Open([]), {ok, 3, Q(1)})),
    ?assertEqual({error, eio}, ?G:decode_reply(Open([]), {ok, 3, []})),
    ?assertEqual({ok, {ok, 3, Q(2)}}, ?G:decode_reply(Open(?NAMES), {ok, 3, Q(2)})),
    ?assertEqual({error, eio}, ?G:decode_reply(Open(?NAMES), {ok, 3, Q(1)})),
    ?assertEqual({error, eio}, ?G:decode_reply(Open(?NAMES), {ok, 3})),
    ?assertEqual({error, eio}, ?G:decode_reply(Open([]), {ok, 3, [{1 bsl 8, 0, 0}]})),
    [begin
         ?assertEqual({ok, {ok, ?QID}}, ?G:decode_reply(Made, {ok, ?QID})),
         ?assertEqual({error, eio}, ?G:decode_reply(Made, ok)),
         ?assertEqual({error, eio}, ?G:decode_reply(Made, {ok, {0, 1 bsl 32, 0}}))
     end || Made <- [{mkdir, ?WORK, ?PLACE, <<"d">>, 8#755, false}, {symlink, ?WORK, ?PLACE, <<"s">>, <<"t">>}]],
    %% A mkdir with hold answers the made directory's open before its qid, and only then.
    Held = {mkdir, ?WORK, ?PLACE, <<"d">>, 8#755, true},
    ?assertEqual({ok, {ok, 3, ?QID}}, ?G:decode_reply(Held, {ok, 3, ?QID})),
    ?assertEqual({error, eio}, ?G:decode_reply(Held, {ok, ?QID})),
    ?assertEqual({error, eio}, ?G:decode_reply(Held, {ok, 1 bsl 32, ?QID})),
    ?assertEqual({error, eio}, ?G:decode_reply({mkdir, ?WORK, ?PLACE, <<"d">>, 8#755, false}, {ok, 3, ?QID})).

%% held answers only a read or a write on a work entry: one on a wait entry is the
%% keeper's, and no other record is ever held.
held_test() ->
    ?assertEqual({ok, held}, ?G:decode_reply({read, ?WORK, 9, 0, 1}, held)),
    ?assertEqual({ok, held}, ?G:decode_reply({write, ?WORK, 9, 0, <<"a">>}, held)),
    ?assertEqual({error, eio}, ?G:decode_reply({read, ?WAIT, 9, 0, 1}, held)),
    ?assertEqual({error, eio}, ?G:decode_reply({read, make_ref(), 9, 0, 1}, held)),
    ?assertEqual({error, eio}, ?G:decode_reply({getattr, ?WORK, ?AT}, held)),
    ?assertEqual({error, eio}, ?G:decode_reply({lock, ?WAIT, 9, rdlck, 0, 0, 1, true}, held)).

attr_test() ->
    Attr = maps:from_list([{Key, 0} || Key <- [valid, mode, uid, gid, nlink, rdev, size,
                                                 blksize, blocks, gen, data_version]]
                          ++ [{qid, ?QID}]
                          ++ [{Key, {0, 999999999}} || Key <- [atime, mtime, ctime, btime]]),
    Getattr = {getattr, ?WORK, ?AT},
    ?assertEqual({ok, {ok, Attr}}, ?G:decode_reply(Getattr, {ok, Attr})),
    ?assertEqual({error, eio}, ?G:decode_reply(Getattr, {ok, maps:remove(gen, Attr)})),
    ?assertEqual({error, eio}, ?G:decode_reply(Getattr, {ok, maps:remove(data_version, Attr)})),
    ?assertEqual({error, eio}, ?G:decode_reply(Getattr, {ok, (maps:remove(qid, Attr))#{ino => 0}})),
    ?assertEqual({error, eio}, ?G:decode_reply(Getattr, {ok, Attr#{extra => 0}})).

%% A u64 field, a getattr reply's size, takes exactly the integers 0 to 2^64 - 1: the
%% edges, the edge of the emulator's small integers, each power of two near them, and
%% random integers of every width up to 70 bits, of either sign; and no other term.
u64_test() ->
    Attr = maps:from_list([{Key, 0} || Key <- [valid, mode, uid, gid, nlink, rdev, size,
                                                 blksize, blocks, gen, data_version]]
                          ++ [{qid, ?QID}]
                          ++ [{Key, {0, 0}} || Key <- [atime, mtime, ctime, btime]]),
    Takes = fun(Size) -> ?G:decode_reply({getattr, ?WORK, ?AT}, {ok, Attr#{size => Size}}) =/= {error, eio} end,
    Edges = [(1 bsl Bits) + Delta || Bits <- [0, 7, 8, 31, 32, 59, 60, 63, 64, 65, 128], Delta <- [-1, 0, 1]],
    Random = [rand:uniform(1 bsl Bits) - 1 || Bits <- lists:seq(1, 70), _ <- lists:seq(1, 20)],
    [?assertEqual({Value, Value >= 0 andalso Value =< 16#ffffffffffffffff}, {Value, Takes(Value)})
     || Magnitude <- [0 | Edges ++ Random], Value <- [Magnitude, -Magnitude]],
    [?assertNot(Takes(Term)) || Term <- [1.0, -0.0, a, <<0>>, [0], {0}]].

%% A readdir reply's entries, packed as 9P2000.L packs them (24 bytes and the name's),
%% take at most the record's count.
readdir_reply_test() ->
    Entry = {1, 1, 8, <<"abcd">>},
    Readdir = fun(Count) -> {readdir, ?WORK, 9, 0, Count} end,
    ?assertEqual({ok, {ok, [Entry, Entry]}}, ?G:decode_reply(Readdir(56), {ok, [Entry, Entry]})),
    ?assertEqual({error, eio}, ?G:decode_reply(Readdir(55), {ok, [Entry, Entry]})),
    ?assertEqual({ok, {ok, []}}, ?G:decode_reply(Readdir(0), {ok, []})),
    Long = {1, 1, 8, binary:copy(<<"n">>, 255)},
    ?assertEqual({error, eio}, ?G:decode_reply(Readdir(1), {ok, lists:duplicate(2621, Long)})).

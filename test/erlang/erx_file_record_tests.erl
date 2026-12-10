%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause
%%
%% The record's binary form in Erlang (docs/design-file-requests.md#the-records-binary-form):
%% erx_file_record, generated from abi/protocols/file.txt, over the records of
%% erx_file_grammar_tests in each form. Every record encodes and decodes back to itself;
%% bytes changed in one place decode to nothing or to a record that encodes back to exactly
%% those bytes; a version, a padding byte, a member of the other form, a length and an
%% operation not the codec's are refused.
-module(erx_file_record_tests).

-include_lib("eunit/include/eunit.hrl").

-export([corpus/0, cases/1, reply_cases/1]).

%% Each record of both forms with the tag its decoder is handed.
corpus() ->
    [{owner, R} || R <- erx_file_grammar_tests:records()] ++
        [{caller, R} || R <- erx_file_grammar_tests:caller_records()].

round_trip_test() ->
    [?assertEqual({Form, {ok, R}}, {Form, erx_file_record:decode(Form, element(2, R), erx_file_record:encode(Form, R))})
     || {Form, R} <- corpus(), element(1, R) =/= cancel orelse Form =:= owner].

%% A byte changed anywhere: refused, or a record whose one encoding is those bytes.
one_encoding_test() ->
    [one_encoding(Form, R, Bytes, At, Bit)
     || {Form, R} <- corpus(),
        Bytes <- [erx_file_record:encode(Form, R)],
        At <- lists:seq(0, byte_size(Bytes) - 1),
        Bit <- [0, 7]],
    ok.

one_encoding(Form, R, Bytes, At, Bit) ->
    <<Before:At/binary, Byte, After/binary>> = Bytes,
    Changed = <<Before/binary, (Byte bxor (1 bsl Bit)), After/binary>>,
    case erx_file_record:decode(Form, element(2, R), Changed) of
        {error, einval} -> ok;
        {ok, Decoded} -> ?assertEqual({R, At, Bit, Changed}, {R, At, Bit, erx_file_record:encode(Form, Decoded)})
    end.

%% open {grant, 7, [<<"a">>], follow} in the owner's form: the head's 48 bytes, then the
%% tail's 3. Byte 8 is the place's case, 9 to 15 the room before the case's fields.
open() ->
    {open, make_ref(), {grant, 7, [<<"a">>], follow}, read, [], 0}.

refusals_test() ->
    R = open(),
    Tag = element(2, R),
    Bytes = erx_file_record:encode(owner, R),
    <<Op:16/little, Version:16/little, Rest/binary>> = Bytes,
    ?assertEqual(51, byte_size(Bytes)),
    ?assertEqual({ok, R}, erx_file_record:decode(owner, Tag, Bytes)),
    %% A version other than the codec's.
    ?assertEqual({error, einval}, erx_file_record:decode(owner, Tag, <<Op:16/little, (Version bxor 1):16/little, Rest/binary>>)),
    %% A padding byte that is not zero.
    <<Head9:9/binary, 0, After/binary>> = Bytes,
    ?assertEqual({error, einval}, erx_file_record:decode(owner, Tag, <<Head9/binary, 1, After/binary>>)),
    %% A byte past the record, and a byte short.
    ?assertEqual({error, einval}, erx_file_record:decode(owner, Tag, <<Bytes/binary, 0>>)),
    ?assertEqual({error, einval}, erx_file_record:decode(owner, Tag, binary:part(Bytes, 0, byte_size(Bytes) - 1))),
    %% No operation 0, and none past the table.
    ?assertEqual({error, einval}, erx_file_record:decode(owner, Tag, <<0:16, Version:16/little, Rest/binary>>)),
    ?assertEqual({error, einval}, erx_file_record:decode(owner, Tag, <<16#ffff:16, Version:16/little, Rest/binary>>)),
    %% A case of the other form: the grant's place in the caller's form.
    ?assertEqual({error, einval}, erx_file_record:decode(caller, make_ref(), Bytes)).

%% A member of the other form is zero in the bytes: mkdir's name in the caller's form.
other_form_test() ->
    Owner = {mkdir, make_ref(), {grant, 1, [], follow}, <<"d">>, 8#755, false},
    Caller = {mkdir, make_ref(), {cwd, <<"d">>, follow}, 8#755, false},
    CallerBytes = erx_file_record:encode(caller, Caller),
    ?assertEqual({ok, Caller}, erx_file_record:decode(caller, element(2, Caller), CallerBytes)),
    ?assertEqual({error, einval}, erx_file_record:decode(owner, make_ref(), CallerBytes)),
    OwnerBytes = erx_file_record:encode(owner, Owner),
    ?assertEqual({error, einval}, erx_file_record:decode(caller, make_ref(), OwnerBytes)),
    %% A named value of the caller's form, here, in an owner's read.
    Read = {read, make_ref(), 9, here, 10},
    ?assertEqual({error, einval}, erx_file_record:decode(owner, make_ref(), erx_file_record:encode(caller, Read))).

replies_test() ->
    R = open(),
    Replies = [{ok, 5, [{0, 1, 2}]}, {error, enoent}, {walked, place, 0, link, [{0, 0, 3}]}],
    [?assertEqual({ok, Reply}, erx_file_record:decode_reply(owner, R, erx_file_record:encode_reply(owner, R, Reply)))
     || Reply <- Replies],
    Read = {read, {work, 0, 1}, 9, 0, 4},
    [?assertEqual({ok, Reply}, erx_file_record:decode_reply(owner, Read, erx_file_record:encode_reply(owner, Read, Reply)))
     || Reply <- [{ok, <<"abc">>}, held]],
    %% Data past the record's count, an errno of none, and a reply with a byte past it.
    ?assertEqual({error, eio}, erx_file_record:decode_reply(owner, Read, erx_file_record:encode_reply(owner, Read, {ok, <<"abcde">>}))),
    ?assertEqual({error, eio}, erx_file_record:decode_reply(owner, Read, <<100000:32/little, 0:32>>)),
    Ok = erx_file_record:encode_reply(owner, Read, {ok, <<"abc">>}),
    ?assertEqual({error, eio}, erx_file_record:decode_reply(owner, Read, <<Ok/binary, 0>>)),
    %% A reply's status word: four zero bytes after the status.
    ?assertEqual({error, eio}, erx_file_record:decode_reply(owner, Read, <<2:32/little, 1:32/little>>)).

%% The differential cases of test/host/erx_file_record_c_test.rb, written to File as lines
%% "FORM HEX EXPECTED": every record of the corpus, each changed by one bit at every byte,
%% and records the encoder writes but no form allows; EXPECTED is error, or the record as
%% ~w prints it with its tag the atom tag and each map as {map, Pairs} in key order.
cases(File) ->
    Long = binary:copy(<<"a">>, 256),
    Rejected = [{owner, {mkdir, tag, {grant, 1, [], follow}, Long, 0, false}},
                {owner, {mkdir, tag, {grant, 1, [Long], follow}, <<"d">>, 0, false}},
                {owner, {mkdir, tag, {grant, 1, [<<"..">>], follow}, <<"d">>, 0, false}},
                {owner, {mkdir, tag, {grant, 1, [<<"a/b">>], follow}, <<"d">>, 0, false}},
                {owner, {mkdir, tag, {grant, 1, [<<"a", 0, "b">>], follow}, <<"d">>, 0, false}},
                {owner, {mkdir, tag, {grant, 1, [<<255>>], follow}, <<"d">>, 0, false}},
                {owner, {mkdir, tag, {grant, 1, [<<>>], follow}, <<"d">>, 0, false}},
                {owner, {mkdir, tag, {grant, 1, lists:duplicate(17, <<"n">>), follow}, <<"d">>, 0, false}},
                {owner, {mkdir, tag, {grant, 1, [], follow}, <<"d">>, 16#1000, false}},
                {caller, {open, tag, {cwd, <<"a", 0>>, follow}, read, [], 0}},
                {caller, {open, tag, {cwd, binary:copy(<<"p">>, 4097), follow}, read, [], 0}},
                {caller, {read, tag, 9, 0, 65537}},
                {caller, {setattr, tag, {cwd, <<"f">>, follow}, #{atime => {5, now}}}},
                {caller, {setattr, tag, {cwd, <<"f">>, follow}, #{mtime => {5, 1000000000}}}},
                {owner, {read, tag, 9, here, 1}},
                {owner, {symlink, tag, {grant, 1, [], follow}, <<"l">>, <<"t", 0>>}}],
    Lines = [line(Form, case element(2, R) of tag -> tag(Form); Tag -> Tag end, B) || {Form, R} <- corpus() ++ Rejected,
                              Bytes <- [erx_file_record:encode(Form, R)],
                              B <- [Bytes | changed(Bytes)]],
    ok = file:write_file(File, Lines).

changed(Bytes) ->
    [<<Before/binary, (Byte bxor (1 bsl Bit)), After/binary>>
     || At <- lists:seq(0, byte_size(Bytes) - 1), Bit <- [0, 1, 7],
        <<Before:At/binary, Byte, After/binary>> <- [Bytes]].

%% The reply cases of test/host/erx_file_record_c_test.rb, written to File as lines
%% "FORM RECORD REPLY EXPECTED", RECORD and REPLY in hex: for every record of the corpus,
%% an errno, wait, held, a sample of its own reply and stopped walks of each place
%% field at every count and at a link or an errno, each changed by one bit at every
%% byte; EXPECTED is error, or the reply as ~w prints it with each map as {map, Pairs}.
reply_cases(File) ->
    Lines = [reply_line(Form, R, B)
             || {Form, R} <- corpus(),
                Reply <- [{error, enoent}, wait, held, sample(Form, R) | walks(Form, R)],
                Bytes <- [erx_file_record:encode_reply(Form, R, Reply)],
                B <- [Bytes, <<100000:32/little, 0:32>>, <<Bytes/binary, 0>> | changed(Bytes)]],
    ok = file:write_file(File, Lines).

%% A reply is taken when it decodes to the record under a tag of either pool: held on
%% a wait entry is the carrier's to refuse, as the pool a tag names is.
reply_line(Form, R, Bytes) ->
    Tags = case Form of owner -> [{work, 0, 1}, {wait, 0, 1}]; caller -> [element(2, R)] end,
    Decoded = [D || T <- Tags, {ok, D} <- [erx_file_record:decode_reply(Form, setelement(2, R, T), Bytes)]],
    Expected = case Decoded of
                   [Reply | _] -> io_lib:format("~w", [sorted_maps(Reply)]);
                   [] -> "error"
               end,
    [atom_to_list(Form), " ", binary:encode_hex(erx_file_record:encode(Form, R)), " ", binary:encode_hex(Bytes), " ",
     Expected, "\n"].

-define(QID, {16#80, 3, 99}).

%% A reply each record's operation answers, in Form.
sample(Form, R) ->
    case element(1, R) of
        open -> {ok, 5, lists:duplicate(qids(Form, element(3, R)), ?QID)};
        read -> {ok, <<"ab">>};
        write -> {ok, 1, 0};
        getattr when Form =:= owner -> {ok, attr()};
        getattr -> {ok, attr(), 7};
        readdir -> {ok, [{?QID, 1, 0, <<"e">>}]};
        mkdir when element(tuple_size(R), R) -> {ok, 3, ?QID};
        mkdir -> {ok, ?QID};
        symlink -> {ok, ?QID};
        readlink -> {ok, <<"t">>};
        statfs -> {ok, maps:from_list([{Key, 1} || Key <- [type, bsize, blocks, bfree, bavail, files, ffree, fsid,
                                                         namelen]])};
        getxattr -> {ok, 1, <<"v">>};
        listxattr -> {ok, 2, <<"a", 0>>};
        getlock -> {ok, unlck, 0, 0, 0};
        seek -> {ok, 5};
        chdir -> {ok, <<"/a">>};
        getfl -> {ok, rdwr, [nonblock]};
        _ -> ok
    end.

qids(owner, {_, _, Names, _}) -> max(1, length(Names));
qids(_, _) -> 1.

attr() ->
    maps:from_list([{valid, []}, {qid, ?QID}
                    | [{Key, 0} || Key <- [mode, uid, gid, nlink, rdev, size, blksize, blocks, gen, data_version]]]
                   ++ [{Key, {0, 0}} || Key <- [atime, mtime, ctime, btime]]).

%% Stopped walks of each place field of an owner's record: at every count to one past
%% its names, at a link or an errno, with the qids a stop holds and one more.
walks(owner, R) ->
    [{walked, Field, Count, Met, lists:duplicate(Qids, ?QID)}
     || {Field, {_, _, Names, _}} <- places(R),
        Count <- lists:seq(0, length(Names) + 1),
        Met <- [link, enoent],
        Qids <- [Count, Count + 1]];
walks(caller, _) ->
    [].

%% The place fields of an owner's record as file.txt names them: place and then to, or
%% rename_open's to alone.
places(R) ->
    Places = [P || P <- tl(tl(tuple_to_list(R))), is_tuple(P), tuple_size(P) =:= 4,
                   lists:member(element(1, P), [grant, open]), is_list(element(3, P))],
    Names = case element(1, R) of rename_open -> [to]; _ -> [place, to] end,
    lists:zip(lists:sublist(Names, length(Places)), Places).

%% Which pool a tag may name is the carrier's rule, which no decoder of bytes sees, so an
%% owner's record is taken when it decodes under a tag of either pool.
line(Form, Tag, Bytes) ->
    Tags = case Form of owner -> [{work, 0, 1}, {wait, 0, 1}]; caller -> [Tag] end,
    Decoded = [D || T <- Tags, {ok, D} <- [erx_file_record:decode(Form, T, Bytes)]],
    Expected = case Decoded ++ [einval] of
                   [Record | _] when is_tuple(Record) -> io_lib:format("~w", [sorted_maps(setelement(2, Record, tag))]);
                   [einval] -> "error"
               end,
    [atom_to_list(Form), " ", binary:encode_hex(Bytes), " ", Expected, "\n"].

%% A tag of the form's shape: a reference from a caller, a work entry from another domain.
tag(caller) -> make_ref();
tag(owner) -> {work, 0, 1}.

%% A map as {map, Pairs}, its pairs in key order, so the C driver prints it the same.
sorted_maps(Map) when is_map(Map) -> {map, lists:sort([{K, sorted_maps(V)} || {K, V} <- maps:to_list(Map)])};
sorted_maps(Tuple) when is_tuple(Tuple) -> list_to_tuple(sorted_maps(tuple_to_list(Tuple)));
sorted_maps(List) when is_list(List) -> [sorted_maps(E) || E <- List];
sorted_maps(Term) -> Term.

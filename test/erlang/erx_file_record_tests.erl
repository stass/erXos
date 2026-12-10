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

-export([corpus/0]).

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

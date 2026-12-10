%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% Arbitrary terms through erx_file_grammar, the one decoder of the file record's terms:
%% random terms, valid records with one field replaced, and random replies to valid
%% records. Whatever arrives, decoding returns and never raises; a record it accepts is
%% the term it was given, and writes/1 and changes/1 agree on it; a reply it accepts is
%% an error with an errno or a term of the record's shape. A name in a place is also
%% classified by reference_name/1, which shares no code with the grammar, and the two
%% must agree. The valid records are erx_file_grammar_tests:records/0. The seed comes
%% from make check-fuzz.

-module(erx_file_grammar_fuzz).
-export([run/1]).

-define(G, erx_file_grammar).
-define(ROUNDS, 20000).
-define(DEPTH, 3).

run([Seed]) ->
    rand:seed(exsss, {11, 2026, list_to_integer(Seed)}),
    Valid = erx_file_grammar_tests:records(),
    lists:foreach(fun(_) ->
                          record_round(random_term(?DEPTH)),
                          record_round(mutated(pick(Valid))),
                          name_round(random_name()),
                          reply_round(pick(Valid), random_reply())
                  end, lists:seq(1, ?ROUNDS)),
    io:format("fuzz: ~p rounds ok~n", [?ROUNDS]).

record_round(Term) ->
    case ?G:decode(owner, Term) of
        {ok, Term} ->
            Changes = ?G:changes(Term),
            true = lists:all(fun(Mark) -> lists:member(Mark, [bytes, size, names, attrs]) end, Changes),
            true = ?G:writes(Term) =:= (Changes =/= []);
        {error, einval} ->
            %% writes/1 refuses it as writing and decode_reply/2 takes no reply but an error to
            %% it; neither raises.
            true = ?G:writes(Term),
            {ok, {error, eio}} = ?G:decode_reply(owner, Term, {error, eio}),
            {error, eio} = ?G:decode_reply(owner, Term, ok);
        Other ->
            error({unexpected_decode, Term, Other})
    end.

name_round(Name) ->
    Record = {getattr, {work, 0, 0}, {grant, 1, [Name], follow}},
    Decoded = element(1, ?G:decode(owner, Record)) =:= ok,
    case Decoded =:= reference_name(Name) andalso Decoded =:= ?G:is_name(Name) of
        true -> ok;
        false -> error({disagrees_with_reference, Name, Decoded})
    end.

%% A plain name: 1 to 255 bytes of UTF-8, neither "." nor "..", with no NUL and no "/".
reference_name(Name) when is_binary(Name) ->
    Size = byte_size(Name),
    Size >= 1 andalso Size =< 255 andalso Name =/= <<".">> andalso Name =/= <<"..">>
        andalso not lists:member(0, binary_to_list(Name))
        andalso not lists:member($/, binary_to_list(Name))
        andalso is_list(unicode:characters_to_list(Name, utf8));
reference_name(_) ->
    false.

reply_round(Record, Reply) ->
    case ?G:decode_reply(owner, Record, Reply) of
        {ok, Reply} ->
            true = within_count(Record, Reply),
            case Reply of
                {error, Errno} -> true = is_atom(Errno);
                ok -> ok;
                held ->
                    {T, _, _} = element(2, Record),
                    true = lists:member(element(1, Record), [read, write]) andalso T =:= work;
                {walked, Field, Count, link, Qids} ->
                    true = is_atom(Field) andalso is_integer(Count) andalso Count >= 0
                        andalso length(Qids) =:= Count + 1;
                _ -> true = is_tuple(Reply) andalso element(1, Reply) =:= ok
            end;
        {error, eio} -> ok;
        Other -> error({unexpected_reply, Record, Reply, Other})
    end.

%% The reference of a reply's size: the bytes of a read and the packed entries of a
%% readdir are at most the record's count, the packing counted here byte by byte.
within_count({read, _, _, _, Count}, {ok, Data}) ->
    byte_size(Data) =< Count;
within_count({readdir, _, _, _, Count}, {ok, Entries}) ->
    lists:sum([13 + 8 + 1 + 2 + byte_size(Name) || {_, _, _, Name} <- Entries]) =< Count;
within_count(_, _) ->
    true.

mutated(Record) ->
    Index = rand:uniform(tuple_size(Record)),
    setelement(Index, Record, random_field()).

random_reply() ->
    case rand:uniform(9) of
        1 -> ok;
        2 -> {error, pick([enoent, eio, eagain, enolck, eintr, nonsense, 2, "eio"])};
        3 -> {ok, random_field()};
        4 -> {walked, pick([place, to, name, open]), rand:uniform(20) - 2, pick([link, mount]),
              lists:duplicate(rand:uniform(4) - 1, pick([{0, 0, 0}, {256, 0, 0}, {1, 2}]))};
        9 -> pick([held, {ok, 0, [{0, 0, 0}]}, {ok, {16#80, 0, 1}}]);
        5 -> {ok, pick([rdlck, wrlck, unlck, none]), random_field(), random_field(), random_field()};
        6 -> {ok, random_bytes(pick([0, 1, 4, 5, 255, 256, 65536]))};
        8 -> {ok, [{1, 1, 8, random_name()} || _ <- lists:seq(1, pick([0, 1, 2, 200]))]};
        7 -> random_term(?DEPTH)
    end.

random_field() ->
    case rand:uniform(10) of
        1 -> pick([0, 1, 15, 16, 4095, 4096, 65535, 65536, 65537, 16#ffffffff, 16#100000000,
                   16#7fffffffffffffff, 16#8000000000000000, -1]);
        2 -> random_name();
        3 -> random_bytes(pick([0, 1, 255, 256, 4095, 4096, 65536, 65537]));
        4 -> {pick([grant, open, root]), pick([0, 1, -1, 16#100000000]),
              [random_name() || _ <- lists:seq(1, pick([0, 1, 16, 17]))], pick([follow, nofollow, other])};
        5 -> {pick([work, wait, other]), pick([0, 15, 16, -1]), pick([0, 16#ffffffff, 16#100000000])};
        6 -> pick([read, write, rdwr, none, rdlck, wrlck, unlck, either, create, true, false]);
        7 -> [pick([create, excl, trunc, append, directory, sync, nofollow, bad]) || _ <- lists:seq(1, rand:uniform(9))];
        8 -> maps:from_list([{pick([mode, uid, gid, size, atime, mtime, colour]), random_field()}
                             || _ <- lists:seq(1, rand:uniform(3))]);
        9 -> {rand:uniform(100), pick([0, 999999999, -1])};
        10 -> random_term(?DEPTH)
    end.

random_name() ->
    case rand:uniform(6) of
        1 -> pick([<<>>, <<".">>, <<"..">>, <<"...">>, <<"a/b">>, <<"a", 0>>, <<16#c0, 16#80>>,
                   <<16#ed, 16#a0, 16#80>>, <<"\x{e9}"/utf8>>, "name", name]);
        2 -> binary:copy(<<"n">>, pick([254, 255, 256, 257]));
        3 -> random_bytes(rand:uniform(8));
        _ -> << <<(pick("abc./\0"))>> || _ <- lists:seq(1, rand:uniform(4)) >>
    end.

random_term(0) ->
    pick([0, -1, 16#10000000000000000, a, <<>>, [], {}, 1.5, make_ref()]);
random_term(Depth) ->
    case rand:uniform(6) of
        1 -> list_to_tuple([random_term(Depth - 1) || _ <- lists:seq(1, rand:uniform(8))]);
        2 -> [random_term(Depth - 1) || _ <- lists:seq(1, rand:uniform(4))];
        3 -> [random_term(Depth - 1) | random_term(Depth - 1)];
        4 -> #{random_term(Depth - 1) => random_term(Depth - 1)};
        5 -> list_to_tuple([pick(?G:operations()), {work, 0, 0} |
                            [random_field() || _ <- lists:seq(1, rand:uniform(6))]]);
        6 -> random_term(0)
    end.

random_bytes(Count) ->
    rand:bytes(Count).

pick(List) ->
    lists:nth(rand:uniform(length(List)), List).

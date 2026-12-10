%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% The fuzz target of how erx_file_remote reads a file record's reply
%% (docs/design-file-requests.md, The file record): an owner's random reply to a
%% record, held to the record by checked/2 and read by resumed/2 as the client takes
%% each reply, against a model; a stopped walk's resumption, past the first chunk of a
%% long path included, must make erx_path read the link of exactly the names up to it
%% (Record replies, below). First passed/2, how the resolver reads a walk's kinds, is
%% checked against its model over every list of up to five kinds under each mode.
%% The seed comes from make check-fuzz.

-module(erx_file_remote_fuzz).
-export([run/1]).

-include("generated/erx_abi.hrl").

-define(RECORDS, 100000).
-define(RECORD_OUTCOMES, [ok, error, eio, resumed, resumed_later]).
%% A record's tag as the client builds it (erx_file_remote's ?TAG).
-define(RECORD_TAG, {work, 0, 0}).
-define(KINDS, [directory, link, other]).

run([Seed]) ->
    rand:seed(exsss, {20, 26, list_to_integer(Seed)}),
    Lists = kinds_lists(5),
    [erlang:error({passed, Kinds, Mode}) || Kinds <- Lists, Mode <- [follow, nofollow, directory],
                                            erx_file_remote:passed(Kinds, Mode) =/= passes(Kinds, Mode)],
    io:format("fuzz: ~b kind lists ok~n", [length(Lists)]),
    record_loop(?RECORDS, #{}),
    io:format("fuzz: ~b record replies ok~n", [?RECORDS]).

pick(List) ->
    lists:nth(rand:uniform(length(List)), List).

%% Passed kinds -----------------------------------------------------------------

%% Every list of up to Max kinds.
kinds_lists(0) -> [[]];
kinds_lists(Max) -> [[]] ++ [[Kind | Rest] || Kind <- ?KINDS, Rest <- kinds_lists(Max - 1)].

%% passed/2 as the resolver reads kinds: every name before the last a directory, and
%% the last anything (nofollow), not a link (follow) or a directory (directory).
passes([], _) -> true;
passes(Kinds, Mode) ->
    lists:all(fun(Kind) -> Kind =:= directory end, lists:droplast(Kinds))
        andalso case {Mode, lists:last(Kinds)} of
                    {nofollow, _} -> true;
                    {follow, Last} -> Last =/= link;
                    {directory, Last} -> Last =:= directory
                end.

%%% Record replies.

%% A record and an owner's random reply to it, through checked/2 and resumed/2 as the
%% client takes every reply: a record on a place reached as the client reaches a path
%% of up to 40 names, ?ERX_FILE_NAMES_MAX names a chunk (place/1), or a read or a write
%% on an open. Neither may raise, and the answer must be the model's; a stopped walk's
%% resumption is then handed to erx_path, which must read the link of exactly the names
%% up to it. Every outcome of ?RECORD_OUTCOMES must be met, a walk stopped past the
%% first chunk included.
record_loop(0, Seen) ->
    case [Outcome || Outcome <- ?RECORD_OUTCOMES, not maps:is_key(Outcome, Seen)] of
        [] -> ok;
        Missing -> erlang:error({record_outcomes_never_met, Missing, Seen})
    end;
record_loop(Left, Seen) ->
    Names = [<<"n", (integer_to_binary(N))/binary>> || N <- lists:seq(1, rand:uniform(40))],
    {Skipped, Place} = place(Names),
    {Record, Reply, Want} = record_reply(Place, Skipped),
    Got = try erx_file_remote:resumed(erx_file_remote:checked(Record, Reply), [Skipped])
          catch Class:Reason -> erlang:error({raised, Record, Reply, Class, Reason})
          end,
    Got =:= Want orelse erlang:error({checked, Record, Reply, Got, Want}),
    element(1, Want) =:= resume andalso resolved(Names, Want),
    Outcome = record_outcome(Want, Skipped),
    record_loop(Left - 1, maps:update_with(Outcome, fun(Count) -> Count + 1 end, 1, Seen)).

%% The place the client sends for a path: its last chunk, from the grant's root when it
%% is the only one, else from the open the chunks before it reached; and how many names
%% those chunks walked.
place(Names) ->
    Skipped = (length(Names) - 1) div ?ERX_FILE_NAMES_MAX * ?ERX_FILE_NAMES_MAX,
    {_, Chunk} = lists:split(Skipped, Names),
    Link = pick([follow, nofollow]),
    {Skipped, case Skipped of 0 -> {grant, 41, Chunk, Link}; _ -> {open, 3, Chunk, Link} end}.

%% A record, a reply to it and what the client must answer for it: the reply itself
%% when it is the record's or an error of abi/errno.txt, a link met at a name of the
%% place as erx_path's resumption, every name before it a directory, and eio for any
%% other reply: a count or a page past what was asked, a walk stopped at no name of the
%% place, a field the record has not, a wrong shape.
record_reply({_, _, Chunk, _} = Place, Skipped) ->
    case rand:uniform(4) of
        1 ->
            Attr = attr(),
            pick([{{getattr, ?RECORD_TAG, Place}, {ok, Attr}, {ok, Attr}},
                  {{getattr, ?RECORD_TAG, Place}, {ok, maps:remove(mode, Attr)}, {error, eio}},
                  walked({getattr, ?RECORD_TAG, Place}, length(Chunk), Skipped),
                  error_reply({getattr, ?RECORD_TAG, Place})]);
        2 ->
            Target = pick([<<"a">>, <<"../b">>, <<"a", 0>>, <<>>]),
            Want = case Target of <<"a", 0>> -> {error, eio}; _ -> {ok, Target} end,
            pick([{{readlink, ?RECORD_TAG, Place}, {ok, Target}, Want},
                  walked({readlink, ?RECORD_TAG, Place}, length(Chunk), Skipped),
                  error_reply({readlink, ?RECORD_TAG, Place})]);
        3 ->
            Count = rand:uniform(8) - 1,
            Data = binary:copy(<<"d">>, rand:uniform(Count + 3) - 1),
            Want = case byte_size(Data) =< Count of true -> {ok, Data}; false -> {error, eio} end,
            pick([{{read, ?RECORD_TAG, 3, 0, Count}, {ok, Data}, Want},
                  {{read, ?RECORD_TAG, 3, 0, Count}, {walked, place, 0, link}, {error, eio}},
                  error_reply({read, ?RECORD_TAG, 3, 0, Count})]);
        4 ->
            Data = binary:copy(<<"d">>, rand:uniform(8) - 1),
            Count = rand:uniform(byte_size(Data) + 3) - 1,
            Want = case Count =< byte_size(Data) of true -> {ok, Count, 0}; false -> {error, eio} end,
            pick([{{write, ?RECORD_TAG, 3, 0, Data}, {ok, Count, 0}, Want},
                  {{write, ?RECORD_TAG, 3, 0, Data}, {ok, -1, 0}, {error, eio}},
                  {{write, ?RECORD_TAG, 3, 0, Data}, {ok, 0}, {error, eio}},
                  error_reply({write, ?RECORD_TAG, 3, 0, Data})])
    end.

%% A walk of the record's place stopped at a link after Count of its Length names, a
%% Count at or past the place's end, or of a field the record has not.
walked(Record, Length, Skipped) ->
    Count = rand:uniform(Length + 2) - 1,
    case {rand:uniform(8), Count < Length} of
        {1, _} -> {Record, {walked, to, Count, link, qids(Count + 1)}, {error, eio}};
        {2, _} -> {Record, {walked, place, Count, other, qids(Count)}, {error, eio}};
        {3, true} -> {Record, {walked, place, Count, link, qids(Count)}, {error, eio}};
        {_, true} -> {Record, {walked, place, Count, link, qids(Count + 1)},
                      {resume, 1, {lists:duplicate(Skipped + Count, directory) ++ [link], ok}}};
        {_, false} -> {Record, {walked, place, Count, link, qids(Count + 1)}, {error, eio}}
    end.

%% The qids of N names walked, as an owner answers them.
qids(N) -> [{128, 0, I} || I <- lists:seq(1, N)].

error_reply(Record) ->
    case pick([enoent, eacces, eio, enosuch, 5, <<"enoent">>]) of
        Errno when is_atom(Errno), Errno =/= enosuch -> {Record, {error, Errno}, {error, Errno}};
        Other -> {Record, {error, Other}, {error, eio}}
    end.

%% A getattr's attributes, every field the owner gives.
attr() ->
    Time = {rand:uniform(1 bsl 32) - 1, rand:uniform(1000000000) - 1},
    #{valid => [mode, nlink, uid, gid, rdev, atime, mtime, ctime, ino, size, blocks], mode => 8#100644, uid => 0, gid => 0, nlink => 1, rdev => 0,
      qid => {0, 0, rand:uniform(1 bsl 20)}, size => rand:uniform(1 bsl 20) - 1, blksize => 4096,
      blocks => 1, atime => Time, mtime => Time, ctime => Time, btime => Time, gen => 0, data_version => 0}.

record_outcome({resume, 1, _}, Skipped) when Skipped > 0 -> resumed_later;
record_outcome({resume, 1, _}, _) -> resumed;
record_outcome({error, eio}, _) -> eio;
record_outcome({error, _}, _) -> error;
record_outcome(_, _) -> ok.

%% erx_path goes on from the resumption: it reads the link of the names up to it, and
%% answers what that read answers.
resolved(Names, {resume, 1, {Kinds, ok}}) ->
    Me = self(),
    Callbacks = #{walk => fun(_, Walked) -> erlang:error({walked, Walked}) end,
                  read_link => fun(_, Read) -> Me ! {read_link, Read}, {error, eacces} end},
    {target, _, Names, Resume} = erx_path:resolve(iolist_to_binary(lists:join(<<"/">>, Names)), lookup,
                                                  #{follow => true, willbedir => false},
                                                  [#{point => [], root => []}], [], Callbacks),
    {error, eacces} = Resume({Kinds, ok}),
    {Link, _} = lists:split(length(Kinds), Names),
    receive
        {read_link, Link} -> true;
        {read_link, Other} -> erlang:error({read_link, Names, Kinds, Other})
    after 0 ->
        erlang:error({no_link_read, Names, Kinds})
    end.

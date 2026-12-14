%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% The SIT in memory, erx_f2fs_sit (docs/design-f2fs.md, "The SIT in
%% memory"), against a flat tuple of the entries as its model: over random
%% churns of puts on tables of sizes around a chunk's edges and of a large
%% card, every read, the size, the walk, the list and the count of entries
%% with no valid block agree with the model's, and the segments the table
%% says changed are the ones put since it was built or last written.
-module(erx_f2fs_sit_tests).

-include_lib("eunit/include/eunit.hrl").

%% Sizes at and around the chunk edges, and a 60 GiB card's segment count.
-define(SIZES, [0, 1, 2, 127, 128, 129, 255, 256, 257, 1000, 30720]).
-define(PUTS, 400).

the_sit_answers_as_a_flat_tuple_over_random_churns_test_() ->
    {timeout, 120, fun() -> [churn(Size, Seed) || Size <- ?SIZES, Seed <- [1, 2, 3]] end}.

churn(Size, Seed) ->
    rand:seed(exsss, {Size, Seed, 17}),
    Entries = [entry(Segno) || Segno <- lists:seq(0, Size - 1)],
    {Sit, Model, Changed} =
        lists:foldl(fun(_, {S, M, C}) when Size =:= 0 -> {S, M, C};
                       (_, {S, M, C}) ->
                            case rand:uniform(50) of
                                1 -> {erx_f2fs_sit:written(S), M, []};
                                _ ->
                                    Segno = rand:uniform(Size) - 1,
                                    Entry = entry(case rand:uniform(2) of
                                                      1 -> 513 * rand:uniform(1000);
                                                      2 -> rand:uniform(1 bsl 20)
                                                  end),
                                    {erx_f2fs_sit:put(Segno, Entry, S), setelement(Segno + 1, M, Entry),
                                     ordsets:add_element(Segno, C)}
                            end
                    end, {erx_f2fs_sit:from_list(Entries), list_to_tuple(Entries), []}, lists:seq(1, ?PUTS)),
    ?assertEqual(Changed, erx_f2fs_sit:changed(Sit)),
    ?assertEqual(tuple_size(Model), erx_f2fs_sit:segments(Sit)),
    ?assertEqual(length([E || #{valid_blocks := 0} = E <- tuple_to_list(Model)]), erx_f2fs_sit:empty(Sit)),
    ?assertEqual(tuple_to_list(Model), erx_f2fs_sit:to_list(Sit)),
    ?assertEqual([element(Segno + 1, Model) || Segno <- lists:seq(0, Size - 1)],
                 [erx_f2fs_sit:get(Segno, Sit) || Segno <- lists:seq(0, Size - 1)]),
    ?assertEqual(lists:enumerate(0, tuple_to_list(Model)),
                 lists:reverse(erx_f2fs_sit:fold(fun(Segno, Entry, Acc) -> [{Segno, Entry} | Acc] end, [], Sit))).

%% A segment past the table is no segment: get and put fail.
a_segment_past_the_table_is_refused_test() ->
    Sit = erx_f2fs_sit:from_list([entry(Segno) || Segno <- lists:seq(0, 199)]),
    ?assertError(badarg, erx_f2fs_sit:get(200, Sit)),
    ?assertError(badarg, erx_f2fs_sit:put(256, entry(0), Sit)).

entry(N) ->
    #{valid_blocks => N rem 513, type => N rem 6, mtime => N, valid_map => <<N:4096>>}.

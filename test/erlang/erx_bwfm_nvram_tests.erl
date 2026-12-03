%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% EUnit cases of erx_bwfm_nvram (docs/design-wifi.md, "The NVRAM") over synthetic
%% NVRAM texts; the pinned file never enters a test.

-module(erx_bwfm_nvram_tests).
-include_lib("eunit/include/eunit.hrl").

-define(N, erx_bwfm_nvram).

%% Worked by hand from bwfm.c:3025-3080: the comment line and the empty line dropped, the
%% carriage return dropped, each line ended by its newline ended by a NUL, the last line,
%% which has none, by the padding; 17 + 26 + 3 = 46 bytes, padded with 2 NULs to 48, 12
%% words; the token 0x000C | 0xFFF3 << 16, little-endian.
golden_conversion_test() ->
    Text = <<"# a comment\nboardtype=0x06e4\r\n\nmacaddr=b8:27:eb:74:f2:6c\nx=1">>,
    Image = <<"boardtype=0x06e4", 0, "macaddr=b8:27:eb:74:f2:6c", 0, "x=1", 0, 0,
              16#0C, 16#00, 16#F3, 16#FF>>,
    ?assertEqual({ok, Image, <<16#B8, 16#27, 16#EB, 16#74, 16#F2, 16#6C>>}, ?N:convert(Text)).

padding_is_one_to_four_nuls_test() ->
    %% "ab" NUL is 3 bytes: one NUL pads it to 4, one word.
    ?assertEqual({ok, <<"ab", 0, 0, 1, 0, 16#FE, 16#FF>>, none}, ?N:convert(<<"ab\n">>)),
    %% "abc" NUL is 4 bytes: four NULs pad it to 8, two words.
    ?assertEqual({ok, <<"abc", 0, 0, 0, 0, 0, 2, 0, 16#FD, 16#FF>>, none}, ?N:convert(<<"abc\n">>)),
    ?assertEqual({ok, <<0, 0, 0, 0, 1, 0, 16#FE, 16#FF>>, none}, ?N:convert(<<>>)).

comment_lines_are_dropped_test() ->
    ?assertEqual(?N:convert(<<"a=1\n">>), ?N:convert(<<"#x=2\n\r#y=3\na=1\n# z\n">>)),
    %% A # after the line's first byte is the value's.
    {ok, Image, none} = ?N:convert(<<"a=#1\n">>),
    ?assertEqual(<<"a=#1", 0>>, binary_part(Image, 0, 5)).

token_counts_words_and_their_complement_test() ->
    Text = iolist_to_binary(lists:duplicate(2000, <<"v=1\n">>)),
    {ok, Image, none} = ?N:convert(Text),
    Words = byte_size(Image) div 4 - 1,
    ?assertEqual(2001, Words),
    <<_:(Words * 4)/binary, Count:16/little, Check:16/little>> = Image,
    ?assertEqual(Words, Count),
    ?assertEqual(16#FFFF, Count bxor Check).

too_large_is_refused_test() ->
    Max = binary:copy(<<"a">>, 16384),
    ?assertMatch({ok, _, none}, ?N:convert(Max)),
    ?assertEqual({error, {nvram, too_large}}, ?N:convert(<<Max/binary, "a">>)).

output_is_at_most_input_plus_8_test() ->
    rand:seed(exsss, {5, 2, 1}),
    lists:foreach(
      fun(_) ->
              Text = << <<(pick("ab=#\r\n\n\n"))>> || _ <- lists:seq(1, rand:uniform(300)) >>,
              case ?N:convert(Text) of
                  {ok, Image, _} ->
                      ?assert(byte_size(Image) =< byte_size(Text) + 8),
                      ?assertEqual(0, byte_size(Image) rem 4);
                  {error, {nvram, macaddr}} -> ok
              end
      end, lists:seq(1, 2000)).

macaddr_forms_test() ->
    ?assertMatch({ok, _, <<16#AB, 16#CD, 16#EF, 1, 2, 3>>}, ?N:convert(<<"macaddr=AB:cd:Ef:01:02:03\n">>)),
    Bad = [<<"macaddr=b8:27:eb:74:f2\n">>, <<"macaddr=b8:27:eb:74:f2:6c:00\n">>,
           <<"macaddr=b8:27:eb:74:f2:6g\n">>, <<"macaddr=b8-27-eb-74-f2-6c\n">>,
           <<"macaddr=+8:27:eb:74:f2:6c\n">>, <<"macaddr= b8:27:eb:74:f2:6c\n">>,
           <<"macaddr=b8:27:eb:74:f2:6c \n">>, <<"macaddr=\n">>],
    [?assertEqual({error, {nvram, macaddr}}, ?N:convert(Text)) || Text <- Bad],
    %% A comment is not a line the firmware reads; a name only beginning macaddr is another.
    ?assertMatch({ok, _, none}, ?N:convert(<<"#macaddr=zz\nmacaddr0=zz\nmacaddr\n">>)).

second_macaddr_is_refused_test() ->
    Two = <<"macaddr=b8:27:eb:74:f2:6c\nmacaddr=b8:27:eb:74:f2:6c\n">>,
    ?assertEqual({error, {nvram, macaddr}}, ?N:convert(Two)).

macaddr_behind_a_nul_is_seen_test() ->
    %% The firmware reads variables between NULs, so a NUL inside a line starts one.
    Hidden = <<"a=1", 0, "macaddr=b8:27:eb:74:f2:6c\nmacaddr=02:00:00:00:00:01\n">>,
    ?assertEqual({error, {nvram, macaddr}}, ?N:convert(Hidden)),
    ?assertMatch({ok, _, <<16#B8, 16#27, 16#EB, 16#74, 16#F2, 16#6C>>},
                 ?N:convert(<<"a=1", 0, "macaddr=b8:27:eb:74:f2:6c\n">>)).

pick(List) -> lists:nth(rand:uniform(length(List)), List).

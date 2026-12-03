%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% fuzz_bwfm_nvram (docs/design-wifi.md, "Untrusted input"): random NVRAM texts through
%% erx_bwfm_nvram, each compared with a reference that converts byte by byte, as OpenBSD's
%% loop does (bwfm.c:3025-3043, 3068-3080), and reads macaddr with a pattern. Texts are
%% lines of variables, comments, empty lines, carriage returns and NULs, with good and bad
%% macaddr lines, now and then thousands of lines long or past the input bound. Every
%% input answers a value; none raises. The seed comes from make check-fuzz.

-module(erx_bwfm_nvram_fuzz).
-export([run/1]).

-define(N, erx_bwfm_nvram).
-define(ROUNDS, 4000).
-define(BOUND, 16384).

run([Seed]) ->
    rand:seed(exsss, {20, 26, list_to_integer(Seed)}),
    Accepted = length([ok || _ <- lists:seq(1, ?ROUNDS), round() =:= accepted]),
    Accepted >= ?ROUNDS div 4 orelse error({too_few_accepted, Accepted}),
    io:format("fuzz nvram: ~p rounds ok, ~p accepted~n", [?ROUNDS, Accepted]),
    io:format("fuzz: ~p rounds ok, 1 targets~n", [?ROUNDS]).

round() ->
    Text = text(),
    Answer = ?N:convert(Text),
    Expected = reference(Text),
    Answer =:= Expected orelse error({nvram, Text, Answer, Expected}),
    case Answer of
        {ok, Image, _} ->
            true = byte_size(Image) =< byte_size(Text) + 8,
            accepted;
        {error, {nvram, _}} ->
            refused
    end.

text() ->
    %% A long text has no macaddr line, since two of them refuse it before its token.
    Lines = case rand:uniform(20) of
                1 -> [[word(), <<"=">>, word(), <<"\n">>] || _ <- lists:seq(1, rand:uniform(2500))];
                _ -> [line() || _ <- lists:seq(1, rand:uniform(40) - 1)]
            end,
    iolist_to_binary(Lines ++ [pick([<<>>, <<"tail=1">>, <<"#tail">>])]).

line() ->
    Body = case rand:uniform(12) of
               1 -> [<<"# ">>, word()];
               2 -> <<>>;
               3 -> <<"\r">>;
               4 -> [<<"macaddr=">>, mac()];
               5 -> [<<"\r#">>, word()];
               6 -> [word(), <<0>>, word()];
               7 -> rand:bytes(rand:uniform(8));
               _ -> [word(), <<"=">>, word()]
           end,
    [Body, pick([<<"\n">>, <<"\n">>, <<"\r\n">>])].

mac() ->
    case rand:uniform(4) of
        1 -> lists:join(<<":">>, [rand:bytes(2) || _ <- lists:seq(1, 6)]);
        2 -> lists:join(<<":">>, [hex2() || _ <- lists:seq(1, rand:uniform(7))]);
        _ -> lists:join(<<":">>, [hex2() || _ <- lists:seq(1, 6)])
    end.

hex2() -> [pick(<<"0123456789abcdefABCDEFg+ ">>) || _ <- [1, 2]].

word() -> [pick(<<"abcz09_=#:">>) || _ <- lists:seq(1, rand:uniform(10))].

%% OpenBSD's loop: a newline ends a line, with a NUL if it kept a byte; a # with nothing
%% kept before it skips to the newline; a carriage return is dropped; every other byte kept.
reference(Text) when byte_size(Text) > ?BOUND -> {error, {nvram, too_large}};
reference(Text) ->
    Body = convert(binary_to_list(Text), 0, false, []),
    Pad = 4 - byte_size(Body) rem 4,
    Count = (byte_size(Body) + Pad) div 4,
    Image = <<Body/binary, 0:(Pad * 8), Count:16/little, (16#FFFF - Count):16/little>>,
    Variables = binary:split(Body, <<0>>, [global]),
    case [V || V <- Variables, binary:longest_common_prefix([V, <<"macaddr=">>]) =:= 8] of
        [] -> {ok, Image, none};
        [<<"macaddr=", Mac/binary>>] -> mac(Image, Mac);
        _ -> {error, {nvram, macaddr}}
    end.

mac(Image, Mac) ->
    Hex = "[0-9a-fA-F]{2}",
    Pattern = "\\A" ++ lists:join(":", lists:duplicate(6, Hex)) ++ "\\z",
    case re:run(Mac, lists:flatten(Pattern), [{capture, none}]) of
        match -> {ok, Image, << <<(binary_to_integer(F, 16))>> || F <- binary:split(Mac, <<":">>, [global]) >>};
        nomatch -> {error, {nvram, macaddr}}
    end.

convert([], _Count, _Skip, Out) -> iolist_to_binary(lists:reverse(Out));
convert([$\n | Rest], Count, _Skip, Out) when Count > 0 -> convert(Rest, 0, false, [0 | Out]);
convert([$\n | Rest], _Count, _Skip, Out) -> convert(Rest, 0, false, Out);
convert([_ | Rest], Count, true, Out) -> convert(Rest, Count, true, Out);
convert([$# | Rest], 0, false, Out) -> convert(Rest, 0, true, Out);
convert([$\r | Rest], Count, false, Out) -> convert(Rest, Count, false, Out);
convert([Byte | Rest], Count, false, Out) -> convert(Rest, Count + 1, false, [Byte | Out]).

pick(Binary) when is_binary(Binary) -> binary:at(Binary, rand:uniform(byte_size(Binary)) - 1);
pick(List) -> lists:nth(rand:uniform(length(List)), List).

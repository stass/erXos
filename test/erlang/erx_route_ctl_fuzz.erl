%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% The fuzz target of the `network` tree's ctl lines, erx_network_tree:parse/2 at offset 0
%% (tools/fuzz/erx_route_ctl.rb; docs/design-network-stack.md, "The control path"): lines
%% a writer of ctl sends, built from a seed line of each command and each refusal of the
%% grammar and then mutated (bytes flipped or inserted, words cut, the line padded past
%% svc_ctl_max). parse/2 returns {ok, _} or {error, einval} and never raises; an accepted
%% line is at most svc_ctl_max bytes; an accepted command's words are the line's words,
%% each address and length written in canonical decimal, and its prefix has no bit set
%% past its length.
-module(erx_route_ctl_fuzz).
-export([run/1]).

-include("generated/erx_abi.hrl").

-define(ROUNDS, 50000).
-define(MIN_ACCEPTED, ?ROUNDS div 20).

run([Seed]) ->
    rand:seed(exsss, {9, 101, list_to_integer(Seed)}),
    Accepted = length([ok || _ <- lists:seq(1, ?ROUNDS), round_of() =:= accepted]),
    case Accepted >= ?MIN_ACCEPTED of
        true -> io:format("fuzz: ~p rounds ok, ~p accepted~n", [?ROUNDS, Accepted]);
        false -> error({too_few_accepted, Accepted})
    end.

round_of() ->
    Line = mutate(line()),
    case guarded(fun() -> erx_network_tree:parse(0, Line) end) of
        {ok, Command} ->
            check(byte_size(Line) =< ?ERX_SVC_CTL_MAX, within_svc_ctl_max, Line),
            check(words(Command) =:= binary:split(Line, [<<" ">>, <<"\t">>, <<"\n">>], [global, trim_all]),
                  canonical_words, Line),
            check(masked(Command), no_host_bits, Line),
            accepted;
        {error, einval} ->
            refused;
        Other ->
            erlang:error({answer, Other, Line})
    end.

%% The words of the line a command is read from, as the canonical writer writes them.
words({add, Dst, Len, Via}) -> [<<"add">>, prefix(Dst, Len), address(Via)];
words({delete, Dst, Len, any}) -> [<<"delete">>, prefix(Dst, Len)];
words({delete, Dst, Len, Via}) -> [<<"delete">>, prefix(Dst, Len), address(Via)].

prefix(Dst, Len) -> <<(address(Dst))/binary, "/", (integer_to_binary(Len))/binary>>.

address({A, B, C, D} = Address) ->
    true = lists:all(fun(N) -> is_integer(N) andalso N >= 0 andalso N =< 255 end, [A, B, C, D]),
    iolist_to_binary(lists:join(<<".">>, [integer_to_binary(N) || N <- tuple_to_list(Address)])).

masked(Command) ->
    {A, B, C, D} = element(2, Command),
    Len = element(3, Command),
    <<Bits:32>> = <<A, B, C, D>>,
    is_integer(Len) andalso Len >= 0 andalso Len =< 32 andalso Bits band ((1 bsl (32 - Len)) - 1) =:= 0.

guarded(Fun) ->
    try Fun() catch Class:Reason -> erlang:error({crash, Class, Reason}) end.

check(true, _Property, _Line) -> ok;
check(false, Property, Line) -> erlang:error({violation, Property, Line}).

%% A seed line of each command and each refusal: the three commands, a host route and the
%% default; and a line with host bits, a length past 32, a leading zero, classful
%% shorthand, a part past 255, a name, an unknown command and random bytes.
line() ->
    pick([<<"add ", (prefix())/binary, " ", (addr())/binary>>,
          <<"add ", (prefix())/binary, " ", (addr())/binary, "\n">>,
          <<"delete ", (prefix())/binary>>,
          <<"delete ", (prefix())/binary, " ", (addr())/binary, "\n">>,
          <<"add 1.1.1.1/32 192.168.9.1">>, <<"delete 0.0.0.0/0">>, <<"\tadd  0.0.0.0/0\t10.0.2.2 ">>,
          <<"add 1.1.1.1/24 192.168.9.1">>, <<"add 1.1.1.1/33 192.168.9.1">>,
          <<"add 01.1.1.1/32 192.168.9.1">>, <<"delete 10.1/16">>, <<"add 1.1.1.1/32 192.168.9.256">>,
          <<"add 1.1.1.1/32 gateway">>, <<"change 1.1.1.1/32 192.168.9.1">>,
          rand:bytes(rand:uniform(24))]).

%% A prefix of a random length with the bits past it clear, or, one time in four, random.
prefix() ->
    Len = rand:uniform(33) - 1,
    Bits = case rand:uniform(4) of
               1 -> rand:uniform(1 bsl 32) - 1;
               _ -> (rand:uniform(1 bsl 32) - 1) band bnot ((1 bsl (32 - Len)) - 1)
           end,
    <<A, B, C, D>> = <<Bits:32>>,
    prefix({A, B, C, D}, Len).

addr() ->
    address(list_to_tuple([rand:uniform(256) - 1 || _ <- lists:seq(1, 4)])).

mutate(Line) ->
    case rand:uniform(8) of
        1 -> flip(Line);
        2 -> insert(Line, pick([<<" ">>, <<"\t">>, <<"\n">>, <<0>>, <<".">>, <<"/">>, <<"0">>, <<"9">>, <<16#9b>>]));
        3 -> binary:part(Line, 0, rand:uniform(byte_size(Line) + 1) - 1);
        4 -> <<Line/binary, (binary:copy(<<" ">>, ?ERX_SVC_CTL_MAX - byte_size(Line) + rand:uniform(3) - 2))/binary>>;
        _ -> Line
    end.

flip(<<>>) -> <<>>;
flip(Line) ->
    At = rand:uniform(byte_size(Line)) - 1,
    <<Before:At/binary, Byte, After/binary>> = Line,
    <<Before/binary, (Byte bxor (1 bsl (rand:uniform(8) - 1))), After/binary>>.

insert(Line, Bytes) ->
    At = rand:uniform(byte_size(Line) + 1) - 1,
    <<Before:At/binary, After/binary>> = Line,
    <<Before/binary, Bytes/binary, After/binary>>.

pick(List) -> lists:nth(rand:uniform(length(List)), List).

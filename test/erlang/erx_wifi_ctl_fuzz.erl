%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% The fuzz target of the `wifi` tree's ctl lines, erx_wifi_fs:parse/1
%% (tools/fuzz/erx_wifi_ctl.rb; docs/design-wifi.md, "Untrusted input", fuzz_wifi_ctl):
%% lines a writer of ctl sends, built from the table's commands and then mutated (bytes
%% flipped or inserted, cases changed, words cut, the line padded past svc_ctl_max).
%% parse/1 returns {ok, _} or {error, einval | enotsup} and never raises; an accepted
%% line is at most svc_ctl_max bytes and holds no control byte but a tab and one
%% trailing newline; and an accepted country is two letters A to Z that the line holds.
-module(erx_wifi_ctl_fuzz).
-export([run/1]).

-include("generated/erx_abi.hrl").

-define(ROUNDS, 50000).
-define(MIN_ACCEPTED, ?ROUNDS div 20).

run([Seed]) ->
    rand:seed(exsss, {80, 211, list_to_integer(Seed)}),
    Accepted = length([ok || _ <- lists:seq(1, ?ROUNDS), round_of() =:= accepted]),
    case Accepted >= ?MIN_ACCEPTED of
        true -> io:format("fuzz: ~p rounds ok, ~p accepted~n", [?ROUNDS, Accepted]);
        false -> error({too_few_accepted, Accepted})
    end.

round_of() ->
    Line = mutate(line()),
    case guarded(fun() -> erx_wifi_fs:parse(Line) end) of
        {ok, Command} ->
            check(byte_size(Line) =< ?ERX_SVC_CTL_MAX, within_svc_ctl_max, Line),
            check(no_controls(Line), no_control_bytes, Line),
            check(command(Command, Line), command_shape, Line),
            accepted;
        {error, Error} when Error =:= einval; Error =:= enotsup ->
            refused;
        Other ->
            erlang:error({answer, Other, Line})
    end.

command(scan, _Line) -> true;
command({country, <<A, B>> = Country}, Line) ->
    lists:all(fun(C) -> C >= $A andalso C =< $Z end, [A, B]) andalso binary:match(Line, Country) =/= nomatch;
command(_Command, _Line) -> false.

no_controls(Line) ->
    Body = case Line of
               <<Rest:(byte_size(Line) - 1)/binary, $\n>> -> Rest;
               _ -> Line
           end,
    lists:all(fun(C) -> C =:= $\t orelse (C >= 32 andalso C =/= 127) end, binary_to_list(Body)).

guarded(Fun) ->
    try Fun() catch Class:Reason -> erlang:error({crash, Class, Reason}) end.

check(true, _Property, _Line) -> ok;
check(false, Property, Line) -> erlang:error({violation, Property, Line}).

line() ->
    pick([<<"scan">>, <<"scan\n">>, <<"country ", (upper())/binary, (upper())/binary>>,
          <<"country ", (upper())/binary, (upper())/binary, "\n">>, <<"ssid home">>, <<"leave">>,
          <<"names">>, <<"reconfigure">>, <<"\tcountry  ", (upper())/binary, (upper())/binary, " ">>,
          rand:bytes(rand:uniform(12))]).

upper() -> <<($A + rand:uniform(26) - 1)>>.

mutate(Line) ->
    case rand:uniform(8) of
        1 -> flip(Line);
        2 -> insert(Line, pick([<<" ">>, <<"\t">>, <<"\n">>, <<0>>, <<127>>, <<"a">>, <<"Z">>, <<"1">>, <<16#9b>>]));
        3 -> << <<(lower(C))>> || <<C>> <= Line >>;
        4 -> binary:part(Line, 0, rand:uniform(byte_size(Line) + 1) - 1);
        5 -> <<Line/binary, (binary:copy(<<" ">>, ?ERX_SVC_CTL_MAX - byte_size(Line) + rand:uniform(3) - 2))/binary>>;
        _ -> Line
    end.

lower(C) when C >= $A, C =< $Z -> C + 32;
lower(C) -> C.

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

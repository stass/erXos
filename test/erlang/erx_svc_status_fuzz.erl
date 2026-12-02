%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% The fuzz target of erx_svc_status:parse/1, the reader of a service tree's
%% `status` (docs/design-app-trees.md, "A status line", Verification), run with a
%% seed from make check-fuzz. Inputs are random bytes weighted towards those that
%% steer the format and the field escape, mutations of rendered statuses, and
%% inputs about svc_status_max long, so the cut is reached.
%%
%% The oracle: parse/1 never raises; every value it accepts is accepted by
%% erx_text:unescape_field/1 and holds no byte the line escape changes, so a
%% display shows it as it is (AT7); every name it accepts is an identifier, once;
%% `partial` comes last and only for input longer than svc_status_max; and a
%% status render/1 wrote parses back to its own attributes.
-module(erx_svc_status_fuzz).
-export([run/1]).

-include("generated/erx_abi.hrl").

-define(INPUTS, 20000).
-define(MAX_INPUT, 256).
-define(STEERING, [0, 9, 10, 27, $\\, $x, $t, $n, $A, $F, $0, $9, $a, $z, $_, $-, 16#7F, 16#9B, 16#C2, 16#E2, 16#FF]).

run([Seed]) ->
    rand:seed(exsss, {20, 26, list_to_integer(Seed)}),
    lists:foreach(fun(_) -> check(input()) end, lists:seq(1, ?INPUTS)),
    lists:foreach(fun(_) -> round_trip(attributes()) end, lists:seq(1, ?INPUTS div 10)),
    io:format("fuzz: ~p inputs ok~n", [?INPUTS]).

input() ->
    case rand:uniform(4) of
        1 -> << <<(byte())>> || _ <- lists:seq(1, rand:uniform(?MAX_INPUT) - 1) >>;
        2 -> mutate(rendered());
        3 -> mutate(<<"a\tb\nkey\tx\\ty\\x1B\nk-1\t\\\\\n">>);
        4 -> long(rendered())
    end.

byte() ->
    case rand:uniform(2) of
        1 -> lists:nth(rand:uniform(length(?STEERING)), ?STEERING);
        2 -> rand:uniform(256) - 1
    end.

rendered() ->
    {ok, Text} = erx_svc_status:render(attributes()),
    Text.

attributes() ->
    Names = lists:usort([name() || _ <- lists:seq(1, rand:uniform(5) - 1)]),
    [{Name, << <<(byte())>> || _ <- lists:seq(1, rand:uniform(12) - 1) >>} || Name <- Names].

name() ->
    Alphabet = "abcdefghijklmnopqrstuvwxyz0123456789",
    list_to_binary([lists:nth(rand:uniform(36), Alphabet)
                    | [lists:nth(rand:uniform(38), Alphabet ++ "_-") || _ <- lists:seq(1, rand:uniform(8) - 1)]]).

mutate(Bytes) when byte_size(Bytes) =:= 0 ->
    <<(byte())>>;
mutate(Bytes) ->
    At = rand:uniform(byte_size(Bytes)) - 1,
    <<Before:At/binary, _, After/binary>> = Bytes,
    case rand:uniform(3) of
        1 -> <<Before/binary, (byte()), After/binary>>;
        2 -> <<Before/binary, After/binary>>;
        3 -> <<Before/binary, (byte()), (byte()), After/binary>>
    end.

%% Text near svc_status_max long, cut at a random byte around it.
long(Text) ->
    Copies = binary:copy(<<Text/binary, "k\tv\n">>, ?ERX_SVC_STATUS_MAX div (byte_size(Text) + 4) + 2),
    binary:part(Copies, 0, min(byte_size(Copies), ?ERX_SVC_STATUS_MAX - 8 + rand:uniform(16))).

check(Input) ->
    Lines = try erx_svc_status:parse(Input)
            catch Class:Reason -> fail(parse_raised, Input, {Class, Reason})
            end,
    Cut = byte_size(Input) > ?ERX_SVC_STATUS_MAX,
    {Body, Partial} = case lists:reverse(Lines) of
                          [partial | Rest] -> {lists:reverse(Rest), true};
                          _ -> {Lines, false}
                      end,
    Partial =:= Cut orelse fail(partial_wrong, Input, Lines),
    lists:member(partial, Body) andalso fail(partial_not_last, Input, Lines),
    Named = [Name || {Name, _} <- Body],
    length(lists:usort(Named)) =:= length(Named) orelse fail(name_repeated, Input, Lines),
    lists:foreach(fun({Name, Value}) -> accepted(Name, Value, Input);
                     (invalid) -> ok
                  end, Body).

accepted(Name, Value, Input) ->
    {ok, Rendered} = case erx_svc_status:render([{Name, <<>>}]) of
                         {ok, _} = Ok -> Ok;
                         {error, _} -> fail(name_not_identifier, Input, Name)
                     end,
    true = is_binary(Rendered),
    case erx_text:unescape_field(Value) of
        {ok, _} -> ok;
        {error, _} -> fail(unsafe_value, Input, Value)
    end,
    erx_text:escape_line(Value) =:= Value orelse fail(unsafe_value, Input, Value),
    binary:match(Value, [<<"\t">>, <<"\n">>]) =:= nomatch orelse fail(unsafe_value, Input, Value).

round_trip(Attributes) ->
    {ok, Text} = erx_svc_status:render(Attributes),
    Parsed = [{Name, element(2, erx_text:unescape_field(Escaped))} || {Name, Escaped} <- erx_svc_status:parse(Text)],
    Parsed =:= Attributes orelse fail(round_trip, Text, Parsed).

fail(What, Input, Detail) ->
    io:format("fuzz: ~p on ~p: ~p~n", [What, Input, Detail]),
    halt(1).

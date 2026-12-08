%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% fuzz_bwfm_bcdc (docs/design-wifi.md, "Untrusted input"): random control replies to a
%% request in flight, random data headers and random text and word-list answers through
%% erx_bwfm_bcdc, each compared with a reference that reads the fields by their byte
%% offsets and bits (bwfmreg.h:314-342). Replies are built mostly near the one the request
%% waits for: its id or another, a body within its length or past it, a flags word with a
%% random bit. Every input answers a value; none raises. The seed comes from make
%% check-fuzz.

-module(erx_bwfm_bcdc_fuzz).
-export([run/1]).

-define(B, erx_bwfm_bcdc).
-define(ROUNDS, 6000).
-define(KNOWN_FLAGS, 16#FFFFF003).

run([Seed]) ->
    rand:seed(exsss, {20, 26, list_to_integer(Seed)}),
    Targets = [{reply, fun reply_round/0, ?ROUNDS div 10}, {data, fun data_round/0, ?ROUNDS div 10},
               {text, fun text_round/0, ?ROUNDS div 10}],
    lists:foreach(fun({Name, Round, Floor}) ->
                          Accepted = length([ok || _ <- lists:seq(1, ?ROUNDS), Round() =:= accepted]),
                          Accepted >= Floor orelse error({too_few_accepted, Name, Accepted}),
                          io:format("fuzz ~p: ~p rounds ok, ~p accepted~n", [Name, ?ROUNDS, Accepted])
                  end, Targets),
    io:format("fuzz: ~p rounds ok, ~p targets~n", [?ROUNDS * length(Targets), length(Targets)]).

reply_round() ->
    %% A request in flight with a random id, reached by answering the ones before it.
    Control = advance(?B:new(), rand:uniform(3) - 1),
    Allowed = rand:uniform(64) - 1,
    {ok, <<_:8/binary, RequestFlags:32/little, _/binary>>, Pending} =
        ?B:request(pick([get, set]), rand:uniform(300), rand:bytes(Allowed), tag, Control),
    Id = pick([RequestFlags bsr 16, RequestFlags bsr 16, rand:uniform(65536) - 1]),
    Flags = Id bsl 16 bor pick([0, 0, 1, 2, 3, 1 bsl (rand:uniform(12) - 1), rand:uniform(16) bsl 12]),
    Body = rand:bytes(max(0, Allowed + pick([0, -1, 1, -5]))),
    Bytes = cut(<<(rand:uniform(300)):32/little, (byte_size(Body)):32/little, Flags:32/little,
                  (rand:uniform(1 bsl 32) - 1):32/little, Body/binary>>),
    {Answer, After} = ?B:reply(Bytes, Pending),
    Expected = reply_reference(Bytes, RequestFlags bsr 16, Allowed),
    Answer =:= Expected orelse error({reply, Bytes, Answer, Expected}),
    case Answer of
        {reply, _} ->
            none =:= ?B:pending(After) orelse error({still_in_flight, Bytes}),
            accepted;
        {drop, _Reason} ->
            none =/= ?B:pending(After) orelse error({not_in_flight, Bytes}),
            refused
    end.

advance(Control, 0) ->
    Control;
advance(Control, N) ->
    {ok, <<_:8/binary, Flags:32/little, _/binary>>, Pending} = ?B:request(get, 1, <<>>, tag, Control),
    {{reply, _}, Idle} = ?B:reply(<<0:64, (Flags band 16#FFFF0000):32/little, 0:32>>, Pending),
    advance(Idle, N - 1).

reply_reference(Bytes, _Id, _Allowed) when byte_size(Bytes) < 16 ->
    {drop, bcdc_short};
reply_reference(<<_:8/binary, Flags:32/little, _/binary>>, _Id, _Allowed) when Flags band bnot ?KNOWN_FLAGS =/= 0 ->
    {drop, bcdc_flags};
reply_reference(<<_:8/binary, Flags:32/little, _/binary>>, Id, _Allowed) when Flags bsr 16 =/= Id ->
    {drop, bcdc_id};
reply_reference(<<_:16/binary, Body/binary>>, _Id, Allowed) when byte_size(Body) > Allowed ->
    {drop, bcdc_length};
reply_reference(<<_:8/binary, Flags:32/little, Status:32/little-signed, Body/binary>>, _Id, _Allowed) ->
    case Flags band 1 of
        0 -> {reply, {ok, Body}};
        1 -> {reply, {error, Status}}
    end.

data_round() ->
    Bytes = cut(<<(pick([16#20, 16#24, 16#28, rand:uniform(256) - 1])), (pick([0, 7, rand:uniform(256) - 1])),
                  (pick([0, 0, rand:uniform(256) - 1])), (pick([0, 1, 2, rand:uniform(256) - 1])),
                  (rand:bytes(rand:uniform(40) - 1))/binary>>),
    Answer = ?B:data(Bytes),
    Expected = data_reference(Bytes),
    Answer =:= Expected orelse error({data, Bytes, Answer, Expected}),
    case Answer of {ok, _} -> accepted; _ -> refused end.

data_reference(Bytes) when byte_size(Bytes) < 4 -> {drop, bcdc_short};
data_reference(<<Flags, Priority, Flags2, _/binary>>) when Flags band 3 =/= 0; Priority band 16#F8 =/= 0;
                                                            Flags2 band 16#F0 =/= 0 ->
    {drop, bcdc_flags};
%% The interface is the low 4 bits of the second flags; the chip process makes only wlan0,
%% interface 0, and brcmfmac too drops a frame of an interface it has not made
%% (FreeBSD 15.1.0 brcmfmac bcdc.c:57-58, 299-303).
data_reference(<<_:2/binary, Flags2, _/binary>>) when Flags2 band 16#0F =/= 0 -> {drop, bcdc_interface};
data_reference(<<_:3/binary, Words, Rest/binary>>) when Words * 4 > byte_size(Rest) -> {drop, bcdc_data_offset};
data_reference(<<_:3/binary, Words, _:Words/binary-unit:32, Frame/binary>>) -> {ok, Frame}.

text_round() ->
    Bytes = << <<(pick([$a, $b, $\s, 0, 1, 255]))>> || _ <- lists:seq(1, rand:uniform(20) - 1) >>,
    Text = ?B:text(Bytes),
    case binary:split(Bytes, <<0>>) of
        [_NoZero] ->
            Text =:= {error, unterminated} orelse error({text, Bytes}),
            refused;
        [Before, _] ->
            Text =:= {ok, Before} orelse error({text, Bytes, Text}),
            accepted
    end.

%% Mostly whole; else the end cut.
cut(Bytes) ->
    case rand:uniform(8) of
        1 -> binary_part(Bytes, 0, rand:uniform(byte_size(Bytes) + 1) - 1);
        _ -> Bytes
    end.

pick(List) -> lists:nth(rand:uniform(length(List)), List).

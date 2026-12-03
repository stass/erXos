%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% fuzz_bwfm_sdpcm (docs/design-wifi.md, "Untrusted input"): random reads of function 2
%% through erx_bwfm_sdpcm, header-first and read-ahead frames, glom descriptors and
%% superframes, each compared with a reference that reads the fields by their byte
%% offsets (if_bwfm_sdio.h:151-178) and applies the design's checks in its order; and the
%% transmit window after each accepted frame against the distance modulo 256. Inputs are
%% built from random fields, mostly near a valid frame, then mutated, so both the checks
%% and what lies behind them are reached. Every input answers a value; none raises. The
%% seed comes from make check-fuzz.

-module(erx_bwfm_sdpcm_fuzz).
-export([run/1]).

-define(S, erx_bwfm_sdpcm).
-define(ROUNDS, 6000).

run([Seed]) ->
    rand:seed(exsss, {20, 26, list_to_integer(Seed)}),
    Targets = [{frame, fun frame_round/0, ?ROUNDS div 10}, {glom, fun glom_round/0, ?ROUNDS div 10}],
    lists:foreach(fun({Name, Round, Floor}) ->
                          Accepted = length([ok || _ <- lists:seq(1, ?ROUNDS), Round() =:= accepted]),
                          Accepted >= Floor orelse error({too_few_accepted, Name, Accepted}),
                          io:format("fuzz ~p: ~p rounds ok, ~p accepted~n", [Name, ?ROUNDS, Accepted])
                  end, Targets),
    io:format("fuzz: ~p rounds ok, ~p targets~n", [?ROUNDS * length(Targets), length(Targets)]).

frame_round() ->
    Bytes = mutate(built(pick([0, 1, 2, 3, 3, 4, 15]))),
    Window = ?S:new(),
    {Answer, After} = ?S:frame(Bytes, Window),
    Expected = reference(Bytes),
    Answer =:= Expected orelse error({frame, Bytes, Answer, Expected}),
    case Answer of
        Taken when Taken =/= none, element(1, Taken) =/= drop ->
            <<_:9/binary, Max, _/binary>> = Bytes,
            ?S:credit(After) =:= credit(255, Max) orelse error({credit, Bytes}),
            accepted;
        _ ->
            ?S:credit(After) =:= ?S:credit(Window) orelse error({window_moved, Bytes}),
            refused
    end.

glom_round() ->
    Subframes = [mutate(built(pick([1, 2, 2, 0, 3]))) || _ <- lists:seq(1, rand:uniform(4))],
    Lengths = [12 + byte_size(hd(Subframes)) | [byte_size(S) || S <- tl(Subframes)]],
    Total = lists:sum(Lengths),
    Super = replace(header(Total, 3, 0, rand:uniform(256) - 1, 12)),
    Bytes = iolist_to_binary([Super | Subframes]),
    {Answer, _} = ?S:glom(Lengths, Bytes, ?S:new()),
    Expected = case superframe(Super, Total, byte_size(Bytes)) of
                   ok -> {ok, [sub_reference(S) || S <- Subframes], next(Super)};
                   Drop -> Drop
               end,
    Answer =:= Expected orelse error({glom, Bytes, Lengths, Answer, Expected}),
    case Answer of
        {ok, Results, _} -> case lists:keymember(ok, 1, Results) of true -> accepted; false -> refused end;
        _ -> refused
    end.

%% A frame near a valid one: a random payload on Channel, its data offset and length
%% sometimes off, the descriptor flag on a glom.
built(Channel) ->
    Payload = case Channel of
                  3 -> << <<(pick([24, 30, 12, 11, 40000])):16/little>> || _ <- lists:seq(1, rand:uniform(3)) >>;
                  _ -> rand:bytes(pick([0, 1, 30, 1500, 2036, 2037, 3000]))
              end,
    Length = 12 + byte_size(Payload),
    Flag = case Channel of 3 -> pick([16#80, 0]); _ -> 0 end,
    <<(header(pick([Length, Length, Length, Length + 8, 11]), Channel bor Flag, rand:uniform(256) - 1,
              rand:uniform(256) - 1, pick([12, 12, 12, 14, 11, Length + 1])))/binary, Payload/binary>>.

header(Length, ChannelByte, Next, Max, Offset) ->
    <<Length:16/little, (bnot Length band 16#FFFF):16/little, (rand:uniform(256) - 1), ChannelByte, Next,
      (Offset band 255), (rand:uniform(256) - 1), Max, (rand:uniform(65536) - 1):16/little>>.

%% Mostly unchanged; else one byte replaced, or the end cut.
mutate(Bytes) ->
    case rand:uniform(6) of
        1 -> replace(Bytes);
        2 -> binary_part(Bytes, 0, rand:uniform(byte_size(Bytes) + 1) - 1);
        _ -> Bytes
    end.

replace(Bytes) ->
    case rand:uniform(3) of
        1 ->
            At = rand:uniform(byte_size(Bytes)) - 1,
            <<Before:At/binary, _, After/binary>> = Bytes,
            <<Before/binary, (rand:uniform(256) - 1), After/binary>>;
        _ ->
            Bytes
    end.

%% The design's checks, read by byte offsets.
reference(Bytes) when byte_size(Bytes) < 12 ->
    {drop, {sdpcm, short}};
reference(<<0:16, 0:16, _/binary>>) ->
    none;
reference(<<Length:16/little, Check:16/little, _/binary>>) when Length bxor Check =/= 16#FFFF ->
    {drop, {sdpcm, checksum}};
reference(<<Length:16/little, _/binary>>) when Length < 12 ->
    {drop, {sdpcm, short}};
reference(<<Length:16/little, _/binary>> = Bytes) when Length > byte_size(Bytes) ->
    {drop, {sdpcm, over_read}};
reference(<<_:5/binary, ChannelByte, _/binary>>) when ChannelByte band 16#70 =/= 0 ->
    {drop, {sdpcm, flags}};
reference(<<Length:16/little, _:3/binary, ChannelByte, NextLength, Offset, _/binary>> = Bytes) ->
    Frame = binary_part(Bytes, 0, Length),
    Channel = ChannelByte band 16#0F,
    Descriptor = ChannelByte bsr 7,
    Kind = if
               Length =:= 12, Descriptor =:= 0 -> empty;
               Offset < 12; Offset > Length -> {drop, {sdpcm, data_offset}};
               Channel =:= 0, Descriptor =:= 0 -> {control, tail(Frame, Offset)};
               Channel =:= 3, Descriptor =:= 1 -> descriptor(tail(Frame, 12));
               Channel =:= 1 orelse Channel =:= 2, Descriptor =:= 0, Length > 2048 -> {drop, {sdpcm, too_long}};
               Channel =:= 1, Descriptor =:= 0 -> {event, tail(Frame, Offset)};
               Channel =:= 2, Descriptor =:= 0 -> {data, tail(Frame, Offset)};
               true -> {drop, {sdpcm, channel}}
           end,
    case Kind of
        {drop, {sdpcm, _}} -> Kind;
        {glom, _} -> Kind;
        _ -> {ok, Kind, NextLength * 16}
    end.

descriptor(Bytes) when Bytes =:= <<>>; byte_size(Bytes) rem 2 =/= 0 ->
    {drop, {sdpcm, descriptor}};
descriptor(Bytes) ->
    [First | _] = Lengths = [L || <<L:16/little>> <= Bytes],
    case First >= 24 andalso lists:min(Lengths) >= 12 andalso lists:sum(Lengths) =< 65536 of
        true -> {glom, Lengths};
        false -> {drop, {sdpcm, descriptor}}
    end.

superframe(_Super, Total, Read) when Total > Read -> {drop, {sdpcm, over_read}};
superframe(<<0:16, 0:16, _/binary>>, _Total, _Read) -> {drop, {sdpcm, short}};
superframe(<<Length:16/little, Check:16/little, _/binary>>, _Total, _Read) when Length bxor Check =/= 16#FFFF ->
    {drop, {sdpcm, checksum}};
superframe(<<Length:16/little, _/binary>>, _Total, _Read) when Length < 12 -> {drop, {sdpcm, short}};
superframe(<<Length:16/little, _/binary>>, _Total, Read) when Length > Read -> {drop, {sdpcm, over_read}};
superframe(<<_:5/binary, ChannelByte, _/binary>>, _Total, _Read) when ChannelByte band 16#70 =/= 0 -> {drop, {sdpcm, flags}};
superframe(<<_:5/binary, 3, _/binary>>, _Total, _Read) -> ok;
superframe(_Super, _Total, _Read) -> {drop, {sdpcm, channel}}.

next(<<_:6/binary, NextLength, _/binary>>) -> NextLength * 16.

sub_reference(Subframe) ->
    case reference(Subframe) of
        none -> {drop, {sdpcm, short}};
        {ok, {Channel, _} = Frame, _} when Channel =:= data; Channel =:= event -> {ok, Frame};
        {ok, empty, _} -> {drop, {sdpcm, short}};
        {glom, _} -> {drop, {sdpcm, channel}};
        {ok, _, _} -> {drop, {sdpcm, channel}};
        Drop -> Drop
    end.

credit(Next, Max) ->
    case (Max - Next) band 255 of
        Open when Open >= 128 -> 0;
        Open -> min(Open, 32)
    end.

tail(Frame, Offset) -> binary_part(Frame, Offset, byte_size(Frame) - Offset).

pick(List) -> lists:nth(rand:uniform(length(List)), List).

%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% The fuzz target of erx_bwfm_bss (tools/fuzz/erx_bwfm_bss.rb; docs/design-wifi.md,
%% "Untrusted input", fuzz_bwfm_bss): an escan result's data from a hostile firmware or
%% air, built well formed, a results header and up to three BSS records with elements,
%% and then mutated (bytes flipped, a length, offset or count rewritten, the bytes cut
%% or extended), through decode/1. It returns {ok, _, _} or {error, _} and never raises;
%% an accepted decode carries the header's sync id and as many BSSs as its count, each
%% with its SSID and rates within their arrays, a channel from 1 to 255, and binaries
%% that hold no reference to the data.
-module(erx_bwfm_bss_fuzz).
-export([run/1]).

-define(ROUNDS, 50000).
-define(MIN_ACCEPTED, ?ROUNDS div 20).
-define(OUI, 16#00, 16#0f, 16#ac).
-define(HEADER, 12).
-define(FIXED, 128).

run([Seed]) ->
    rand:seed(exsss, {80, 211, list_to_integer(Seed)}),
    Accepted = length([ok || _ <- lists:seq(1, ?ROUNDS), round_of() =:= accepted]),
    case Accepted >= ?MIN_ACCEPTED of
        true -> io:format("fuzz: ~p rounds ok, ~p accepted~n", [?ROUNDS, Accepted]);
        false -> error({too_few_accepted, Accepted})
    end.

round_of() ->
    {Data, Offsets} = results(),
    Mutated = mutate(Data, Offsets),
    case guarded(Mutated) of
        {ok, SyncId, Bsss} ->
            <<_:64, Sync:16/little, Count:16/little, _/binary>> = Mutated,
            check(SyncId =:= Sync andalso length(Bsss) =:= Count, header, Mutated),
            lists:foreach(fun(Bss) -> check(sound(Bss), bss_shape, Mutated) end, Bsss),
            accepted;
        {error, _} ->
            refused
    end.

guarded(Data) ->
    try
        erx_bwfm_bss:decode(Data)
    catch
        Class:Reason:Stack -> error({crash, decode, Class, Reason, Stack})
    end.

%% The privacy bit decides open, so an access point that protects its frames is never
%% shown as open, nor one that does not as protected.
sound(#{bssid := Bssid, ssid := Ssid, rates := Rates, elements := Elements, channel := Channel,
        capability := Capability, security := Security}) ->
    byte_size(Bssid) =:= 6 andalso byte_size(Ssid) =< 32 andalso byte_size(Rates) =< 16
        andalso Channel >= 1 andalso Channel =< 255
        andalso (Capability band 16#0010 =:= 0) =:= (Security =:= open)
        andalso lists:all(fun(B) -> binary:referenced_byte_size(B) =:= byte_size(B) end,
                          [Bssid, Ssid, Rates, Elements]).

check(true, _Property, _Input) -> ok;
check(false, Property, Input) -> error({Property, Input}).

%% The data and the offsets of the words a mutation rewrites: the header's buflen and
%% count, and each record's length, SSID length, rate count, chanspec, elements' offset
%% and elements' length.
results() ->
    Records = [record() || _ <- lists:seq(1, rand:uniform(4) - 1)],
    Body = iolist_to_binary(Records),
    Data = <<(?HEADER + byte_size(Body)):32/little, 109:32/little, (rand:uniform(16#10000) - 1):16/little,
             (length(Records)):16/little, Body/binary>>,
    {_, Starts} = lists:foldl(fun(Record, {At, Acc}) -> {At + byte_size(Record), [At | Acc]} end,
                              {?HEADER, []}, Records),
    Words = [{0, 32}, {10, 16}]
        ++ [{Start + Offset, Bits} || Start <- Starts,
                                      {Offset, Bits} <- [{4, 32}, {18, 8}, {52, 32}, {72, 16}, {116, 16}, {120, 32}]],
    {Data, Words}.

%% A BSS record of version 109 with random fields within their bounds, elements, and
%% sometimes bytes after them.
record() ->
    Ssid = rand:bytes(rand:uniform(33) - 1),
    Rates = rand:bytes(rand:uniform(17) - 1),
    Elements = iolist_to_binary([element(pick([ssid, ds, rsn, rsnxe, vendor])) || _ <- lists:seq(1, rand:uniform(5) - 1)]),
    Tail = rand:bytes(pick([0, 0, 4])),
    Chanspec = pick([16#1001, 16#1006, 16#e02a, 16#e06a, 16#e19b, 16#d826, 16#d926]),
    Capability = pick([16#0401, 16#0411]),
    <<109:32/little, (?FIXED + byte_size(Elements) + byte_size(Tail)):32/little, (rand:bytes(6))/binary,
      100:16/little, Capability:16/little, (byte_size(Ssid)), (pad(Ssid, 32))/binary, 0,
      (byte_size(Rates)):32/little, (pad(Rates, 16))/binary, Chanspec:16/little, (rand:bytes(42))/binary,
      ?FIXED:16/little, 0:16, (byte_size(Elements)):32/little, (rand:bytes(4))/binary,
      Elements/binary, Tail/binary>>.

pad(Bytes, Size) -> <<Bytes/binary, 0:((Size - byte_size(Bytes)) * 8)>>.

element(ssid) -> Ssid = rand:bytes(rand:uniform(33) - 1), <<0, (byte_size(Ssid)), Ssid/binary>>;
element(ds) -> <<3, 1, (rand:uniform(14))>>;
element(rsn) -> <<48, 20, 1, 0, ?OUI, 4, 1, 0, ?OUI, 4, 1, 0, ?OUI, (pick([2, 6, 8])), (pick([0, 16#80, 16#c0])), 0>>;
element(rsnxe) -> <<244, 1, (pick([0, 16#20]))>>;
element(vendor) -> Body = rand:bytes(rand:uniform(12)), <<221, (byte_size(Body)), Body/binary>>.

%% None, one or several of: a byte changed, a word rewritten to a value near a bound,
%% the bytes cut short, or bytes added.
mutate(Data, Words) ->
    lists:foldl(fun(_, Acc) -> mutation(pick([flip, word, word, cut, extend]), Acc, Words) end,
                Data, lists:seq(1, rand:uniform(3) - 1)).

mutation(_, <<>>, _Words) -> <<>>;
mutation(flip, Data, _Words) ->
    At = rand:uniform(byte_size(Data)) - 1,
    <<Head:At/binary, Byte, Tail/binary>> = Data,
    <<Head/binary, (Byte bxor (1 bsl (rand:uniform(8) - 1))), Tail/binary>>;
mutation(word, Data, Words) ->
    {At, Bits} = pick(Words),
    case At + Bits div 8 =< byte_size(Data) of
        true ->
            <<Head:At/binary, Old:Bits/little, Tail/binary>> = Data,
            Value = pick([0, 1, 11, 12, 13, 17, 32, 33, 127, 128, 129, 2047, 2048, 2049, Old - 1, Old + 1,
                          (1 bsl Bits) - 1]) band ((1 bsl Bits) - 1),
            <<Head/binary, Value:Bits/little, Tail/binary>>;
        false ->
            Data
    end;
mutation(cut, Data, _Words) -> binary:part(Data, 0, rand:uniform(byte_size(Data)) - 1);
mutation(extend, Data, _Words) -> <<Data/binary, (rand:bytes(rand:uniform(8)))/binary>>.

pick(List) -> lists:nth(rand:uniform(length(List)), List).

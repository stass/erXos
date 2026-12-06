%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% The fuzz target of erx_wifi_elements (tools/fuzz/erx_wifi_elements.rb;
%% docs/design-wifi.md, "Untrusted input", fuzz_wifi_elements): the elements of a BSS
%% from a hostile access point, built well formed and then mutated (bytes flipped,
%% lengths rewritten, the bytes cut or extended), through walk/1 and read/1. Each
%% returns {ok, _} or {error, _} and never raises; an accepted walk's elements are
%% exactly the bytes given, in order; read/1 accepts only what walk/1 accepts; and
%% reported/1 accepts what read/1 accepts, each element it gives one of the walk's.
%% Each round also builds the station's RSN element for a random AKM and PMF, which
%% read/1 must read back as built, and its RSNXE, which reads back as hash-to-element.
-module(erx_wifi_elements_fuzz).
-export([run/1]).

-define(ROUNDS, 50000).
-define(MIN_ACCEPTED, ?ROUNDS div 20).
-define(OUI, 16#00, 16#0f, 16#ac).

run([Seed]) ->
    rand:seed(exsss, {80, 211, list_to_integer(Seed)}),
    Accepted = length([ok || _ <- lists:seq(1, ?ROUNDS), round_of() =:= accepted]),
    case Accepted >= ?MIN_ACCEPTED of
        true -> io:format("fuzz: ~p rounds ok, ~p accepted~n", [?ROUNDS, Accepted]);
        false -> error({too_few_accepted, Accepted})
    end.

round_of() ->
    {Akm, Pmf} = {pick([psk, psk_sha256, sae]), pick([none, capable, required])},
    Built = guarded(station_rsn, fun() -> erx_wifi_elements:station_rsn(Akm, Pmf) end),
    Expected = #{akms => [Akm], pairwise => [ccmp], group => ccmp, mfpc => Pmf =/= none, mfpr => Pmf =:= required},
    check(erx_wifi_elements:read(Built) =:= {ok, #{rsn => Expected, h2e => false}}, station_rsn_reads_back, {Akm, Pmf}),
    check(erx_wifi_elements:read(erx_wifi_elements:station_rsnxe()) =:= {ok, #{rsn => none, h2e => true}},
          station_rsnxe_reads_back, none),
    Bytes = mutate(elements()),
    Walk = guarded(walk, fun() -> erx_wifi_elements:walk(Bytes) end),
    Read = guarded(read, fun() -> erx_wifi_elements:read(Bytes) end),
    Reported = guarded(reported, fun() -> erx_wifi_elements:reported(Bytes) end),
    check(reported(Reported, Walk, Read), reported_is_the_walks_elements, Bytes),
    case Walk of
        {ok, Elements} ->
            check(<< <<Id, (byte_size(Body)), Body/binary>> || {Id, Body} <- Elements >> =:= Bytes, walk_is_the_bytes, Bytes);
        {error, _} ->
            check(Walk =:= Read, read_refuses_what_walk_refuses, Bytes)
    end,
    case Read of
        {ok, #{rsn := Rsn, h2e := H2e}} ->
            check(is_boolean(H2e) andalso (Rsn =:= none orelse is_list(maps:get(akms, Rsn))), read_shape, Bytes),
            accepted;
        {error, _} ->
            refused
    end.

%% Whether reported/1's answer agrees with the walk and the read: accepted only where the
%% walk is and wherever the read is, its `rsn` the walk's element of id 48 whole and its
%% `rsnxe` the one of id 244, each `none` where the walk found none.
reported({ok, #{rsn := Rsn, rsnxe := Rsnxe}}, {ok, Elements}, _Read) ->
    Whole = fun(Of) ->
                    case [<<Id, (byte_size(Body)), Body/binary>> || {Id, Body} <- Elements, Id =:= Of] of
                        [] -> none;
                        [Element | _] -> Element
                    end
            end,
    Rsn =:= Whole(48) andalso Rsnxe =:= Whole(244);
reported({error, _}, _Walk, {error, _}) -> true;
reported(_Reported, _Walk, _Read) -> false.

guarded(Name, Fun) ->
    try
        Fun()
    catch
        Class:Reason:Stack -> error({crash, Name, Class, Reason, Stack})
    end.

check(true, _Property, _Input) -> ok;
check(false, Property, Input) -> error({Property, Input}).

%% A BSS's elements: an SSID, a DS parameter set, an RSN element, an RSNXE and vendor
%% elements, a few of them in any order.
elements() ->
    iolist_to_binary([element_bytes(pick([ssid, ds, rsn, rsnxe, vendor])) || _ <- lists:seq(1, rand:uniform(5))]).

element_bytes(ssid) -> Ssid = bytes(rand:uniform(33) - 1), <<0, (byte_size(Ssid)), Ssid/binary>>;
element_bytes(ds) -> <<3, 1, (rand:uniform(14))>>;
element_bytes(rsn) -> <<48, 20, 1, 0, ?OUI, 4, 1, 0, ?OUI, 4, 1, 0, ?OUI, (pick([2, 6, 8])), (pick([0, 16#80, 16#c0])), 0>>;
element_bytes(rsnxe) -> <<244, 1, (pick([0, 16#20]))>>;
element_bytes(vendor) -> Body = bytes(rand:uniform(12)), <<221, (byte_size(Body)), Body/binary>>.

%% None, one or several of: a byte changed, a byte made a length-like value, the bytes
%% cut short, or bytes added.
mutate(Bytes) ->
    lists:foldl(fun(_, Acc) -> mutation(pick([flip, length, cut, extend]), Acc) end,
                Bytes, lists:seq(1, rand:uniform(4) - 1)).

mutation(_, <<>>) -> <<>>;
mutation(flip, Bytes) -> replace(Bytes, rand:uniform(256) - 1);
mutation(length, Bytes) -> replace(Bytes, pick([0, 1, 2, 3, 4, 8, 16, 20, 48, 244, 255]));
mutation(cut, Bytes) -> binary:part(Bytes, 0, rand:uniform(byte_size(Bytes)) - 1);
mutation(extend, Bytes) -> <<Bytes/binary, (bytes(rand:uniform(8)))/binary>>.

replace(Bytes, Value) ->
    At = rand:uniform(byte_size(Bytes)) - 1,
    <<Head:At/binary, _, Tail/binary>> = Bytes,
    <<Head/binary, Value, Tail/binary>>.

bytes(N) -> rand:bytes(N).

pick(List) -> lists:nth(rand:uniform(length(List)), List).

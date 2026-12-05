%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% fuzz_bwfm_event (docs/design-wifi.md, "Untrusted input"): random event-channel frames,
%% their data included, through erx_bwfm_event, each compared with a reference that reads
%% the BCDC header and the event's fields by their byte offsets, big-endian
%% (bwfmreg.h:331-341, 754-783). Frames are built mostly near a good one: the event
%% ethertype, OUI and user subtype or another, a station event's number or any, a data
%% length within the frame or past it, the flags any bits, the name any bytes, the end cut. Every input answers
%% a value; none raises. The seed comes from make check-fuzz.

-module(erx_bwfm_event_fuzz).
-export([run/1]).

-define(E, erx_bwfm_event).
-define(ROUNDS, 20000).
-define(OUI, <<0, 16#10, 16#18>>).
-define(KINDS, #{0 => set_ssid, 3 => auth, 5 => deauth, 6 => deauth_ind, 7 => assoc, 11 => disassoc,
                 12 => disassoc_ind, 16 => link, 25 => eapol, 54 => interface, 69 => escan_result}).

run([Seed]) ->
    rand:seed(exsss, {20, 26, list_to_integer(Seed)}),
    Accepted = length([ok || _ <- lists:seq(1, ?ROUNDS), round() =:= accepted]),
    Accepted >= ?ROUNDS div 10 orelse error({too_few_accepted, Accepted}),
    io:format("fuzz event: ~p rounds ok, ~p accepted~n", [?ROUNDS, Accepted]),
    io:format("fuzz: ~p rounds ok, 1 targets~n", [?ROUNDS]).

round() ->
    Bytes = cut(frame()),
    Answer = ?E:decode(Bytes),
    Expected = reference(Bytes),
    Answer =:= Expected orelse error({event, Bytes, Answer, Expected}),
    case Answer of {ok, _} -> accepted; _ -> refused end.

frame() ->
    Data = rand:bytes(rand:uniform(64) - 1),
    Pad = rand:bytes(pick([0, 0, rand:uniform(8)])),
    Length = often(byte_size(Data),
                   fun() -> pick([byte_size(Data) + byte_size(Pad) + 1, rand:uniform(1 bsl 32) - 1]) end),
    Words = often(0, fun() -> pick([1, rand:uniform(256) - 1]) end),
    <<(often(16#20, fun byte/0)), (often(0, fun byte/0)), (often(0, fun byte/0)), Words,
      (rand:bytes(min(Words * 4, 16)))/binary, (rand:bytes(12))/binary,
      (often(16#886c, fun() -> pick([16#888e, rand:uniform(65536) - 1]) end)):16, (rand:bytes(5))/binary,
      (often(?OUI, fun() -> rand:bytes(3) end))/binary, (often(1, fun() -> rand:uniform(65536) - 1 end)):16,
      (rand:bytes(4))/binary,
      (often(pick(maps:keys(?KINDS)), fun() -> pick([1, 139, 187, rand:uniform(1 bsl 32) - 1]) end)):32,
      (rand:bytes(12))/binary, Length:32, (rand:bytes(24))/binary, Data/binary, Pad/binary>>.

%% The BCDC data header: unnamed flag bits refused, an interface other than wlan0's
%% (flags2's low four bits), then the data offset in words.
reference(Bytes) when byte_size(Bytes) < 4 ->
    {drop, bcdc_short};
reference(<<Flags, Priority, Flags2, _/binary>>) when Flags band 3 =/= 0; Priority band 16#F8 =/= 0;
                                                     Flags2 band 16#F0 =/= 0 ->
    {drop, bcdc_flags};
reference(<<_, _, Flags2, _/binary>>) when Flags2 band 16#0F =/= 0 ->
    {drop, bcdc_interface};
reference(<<_:3/binary, Words, Rest/binary>>) when Words * 4 > byte_size(Rest) ->
    {drop, bcdc_data_offset};
reference(<<_:3/binary, Words, _:Words/binary-unit:32, Event/binary>>) ->
    event(Event).

event(Event) when byte_size(Event) < 72 ->
    {drop, event_short};
event(<<_:12/binary, Ethertype:16, _/binary>>) when Ethertype =/= 16#886c ->
    {drop, event_ethertype};
event(<<_:19/binary, Oui:3/binary, _/binary>>) when Oui =/= ?OUI ->
    {drop, event_oui};
event(<<_:22/binary, Subtype:16, _/binary>>) when Subtype =/= 1 ->
    {drop, event_subtype};
event(<<_:44/binary, Length:32, _:24/binary, Rest/binary>>) when Length > byte_size(Rest) ->
    {drop, event_length};
event(<<_:26/binary, Flags:16, Type:32, Status:32, Reason:32, _:4/binary, Length:32, Address:6/binary,
        _:18/binary, Data:Length/binary, _/binary>>) ->
    case ?KINDS of
        #{Type := Kind} -> {ok, #{kind => Kind, status => Status, reason => Reason, address => Address,
                                  link => Flags band 1 =:= 1, data => Data}};
        #{} -> {drop, event_unknown}
    end.

%% Mostly whole; else the end cut.
cut(Bytes) ->
    case rand:uniform(8) of
        1 -> binary_part(Bytes, 0, rand:uniform(byte_size(Bytes) + 1) - 1);
        _ -> Bytes
    end.

pick(List) ->
    lists:nth(rand:uniform(length(List)), List).

%% Good seven times in eight, else another value.
often(Good, Other) ->
    case rand:uniform(8) of
        1 -> Other();
        _ -> Good
    end.

byte() ->
    rand:uniform(256) - 1.

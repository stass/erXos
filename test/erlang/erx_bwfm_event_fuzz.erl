%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% fuzz_bwfm_event (docs/design-wifi.md, "Untrusted input"): random event-channel frames,
%% their data included, through erx_bwfm_event, each compared with a reference that reads
%% the BCDC header and the event's fields by their byte offsets, big-endian
%% (bwfmreg.h:331-341, 754-783). Frames are built mostly near a good one: the event
%% ethertype, OUI and user subtype or another, a station event's number or any, a data
%% length within the frame or past it, the flags any bits, the name any bytes, the end cut. Every input answers
%% a value; none raises. The Cypress events of external authentication (FreeBSD 15.1.0
%% brcmfmac cyw/core.c:239-352; cyw/fwil_types.h:39-59) carry data near their own
%% structures: a request's 60 bytes with an SSID length at or past 32, a received frame's
%% 40 bytes of headers and a body, a transmit status's packet id, each one cut short at
%% times. The seed comes from make check-fuzz.

-module(erx_bwfm_event_fuzz).
-export([run/1]).

-define(E, erx_bwfm_event).
-define(ROUNDS, 20000).
-define(OUI, <<0, 16#10, 16#18>>).
-define(KINDS, #{0 => set_ssid, 3 => auth, 5 => deauth, 6 => deauth_ind, 7 => assoc, 11 => disassoc,
                 12 => disassoc_ind, 16 => link, 69 => escan_result, 187 => ext_auth_req,
                 188 => ext_auth_frame_rx, 189 => mgmt_frame_txs, 190 => mgmt_frame_txs_oc}).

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
    Type = often(pick(maps:keys(?KINDS)), fun() -> pick([1, 139, 191, rand:uniform(1 bsl 32) - 1]) end),
    Data = data(Type),
    Pad = rand:bytes(pick([0, 0, rand:uniform(8)])),
    Length = often(byte_size(Data),
                   fun() -> pick([byte_size(Data) + byte_size(Pad) + 1, rand:uniform(1 bsl 32) - 1]) end),
    Words = often(0, fun() -> pick([1, rand:uniform(256) - 1]) end),
    <<(often(16#20, fun byte/0)), (often(0, fun byte/0)), (often(0, fun byte/0)), Words,
      (rand:bytes(min(Words * 4, 16)))/binary, (rand:bytes(12))/binary,
      (often(16#886c, fun() -> pick([16#888e, rand:uniform(65536) - 1]) end)):16, (rand:bytes(5))/binary,
      (often(?OUI, fun() -> rand:bytes(3) end))/binary, (often(1, fun() -> rand:uniform(65536) - 1 end)):16,
      (rand:bytes(4))/binary,
      Type:32,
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
        #{Type := Kind} ->
            case kind(Kind, Data) of
                {drop, _} = Drop -> Drop;
                Read -> {ok, maps:merge(#{status => Status, reason => Reason, address => Address,
                                          link => Flags band 1 =:= 1}, Read)}
            end;
        #{} -> {drop, event_unknown}
    end.

%% The Cypress events' data, read in their structures, little-endian; any other kind's as it came.
kind(ext_auth_req, Data) when byte_size(Data) < 60 ->
    {drop, event_data_short};
kind(ext_auth_req, <<_:16, _:6/binary, Length:32/little, _/binary>>) when Length > 32 ->
    {drop, event_ext_auth_ssid};
kind(ext_auth_req, <<_:16, Peer:6/binary, Length:32/little, Ssid:Length/binary, _/binary>>) ->
    #{kind => ext_auth_req, address => Peer, data => Ssid};
kind(ext_auth_frame_rx, <<_:40/binary, Body/binary>>) ->
    #{kind => ext_auth_frame_rx, data => Body};
kind(Tx, <<Id:32/little, _/binary>> = Data) when Tx =:= mgmt_frame_txs; Tx =:= mgmt_frame_txs_oc ->
    #{kind => Tx, data => Data, packet_id => Id};
kind(Kind, _Short) when Kind =:= ext_auth_frame_rx; Kind =:= mgmt_frame_txs; Kind =:= mgmt_frame_txs_oc ->
    {drop, event_data_short};
kind(Kind, Data) ->
    #{kind => Kind, data => Data}.

%% An event's data: near its kind's structure for the Cypress events, else any bytes.
data(187) ->
    Ssid = often(rand:uniform(33) - 1, fun() -> pick([33, rand:uniform(1 bsl 32) - 1]) end),
    cut(<<(rand:bytes(8))/binary, Ssid:32/little, (rand:bytes(48 + rand:uniform(8) - 1))/binary>>);
data(188) ->
    cut(rand:bytes(40 + rand:uniform(40) - 1));
data(Tx) when Tx =:= 189; Tx =:= 190 ->
    cut(rand:bytes(rand:uniform(12) - 1 + 4));
data(_Type) ->
    rand:bytes(rand:uniform(64) - 1).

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

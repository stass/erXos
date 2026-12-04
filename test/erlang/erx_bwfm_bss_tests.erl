%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% EUnit cases of erx_bwfm_bss, the decoder of an escan result's data
%% (docs/design-wifi.md, "Verification"): results headers and BSS records built byte by
%% byte, little-endian, from OpenBSD's bwfmreg.h:347-376 and 578-583, not from the
%% generated codec, so an offset, width or signedness the layouts got wrong fails here;
%% the chanspecs the Pi 4's firmware sent (F19); and every check of a word the firmware
%% states, each refused by its name.

-module(erx_bwfm_bss_tests).
-include_lib("eunit/include/eunit.hrl").

%% The record builder, for the fake chip's air (erx_bwfm_seam_tests).
-export([record/1]).

-define(B, erx_bwfm_bss).
-define(ADDRESS, <<2, 0, 0, 0, 0, 1>>).
-define(SYNC_ID, 7).
-define(OUI, 16#00, 16#0f, 16#ac).
%% The probe's 5 GHz 80 MHz block centred on 42, its control channel the lowest, 36.
-define(CHANSPEC_36_80, 16#e02a).
-define(PRIVACY, 16#0010).

%% An element's bytes.
ie(Id, Body) -> <<Id, (byte_size(Body)), Body/binary>>.

%% A WPA2-PSK access point's RSN element: CCMP for both ciphers, PSK, MFPC.
rsn() -> ie(48, <<1:16/little, ?OUI, 4, 1:16/little, ?OUI, 4, 1:16/little, ?OUI, 2, 16#80, 0>>).

rsn_values() ->
    #{group => ccmp, pairwise => [ccmp], akms => [psk], mfpc => true, mfpr => false}.

%% A BSS record of version 109: the fixed part, its elements and Tail, with every field
%% Over leaves out at a well-formed value. The length, the SSID's length, the rate count
%% and the elements' range follow from the bytes unless Over states them.
record(Over) ->
    Fields = maps:merge(#{version => 109, bssid => ?ADDRESS, beacon => 100, capability => 16#0411,
                          ssid => <<"home">>, rates => <<16#82, 16#84, 16#8b, 16#96>>,
                          chanspec => ?CHANSPEC_36_80, rssi => -60, noise => -92,
                          elements => <<(ie(0, <<"home">>))/binary, (rsn())/binary>>, tail => <<>>},
                        Over),
    #{version := Version, bssid := Bssid, beacon := Beacon, capability := Capability, ssid := Ssid,
      rates := Rates, chanspec := Chanspec, rssi := Rssi, noise := Noise, elements := Elements,
      tail := Tail} = Fields,
    Length = maps:get(length, Fields, 128 + byte_size(Elements) + byte_size(Tail)),
    SsidLen = maps:get(ssid_len, Fields, byte_size(Ssid)),
    Nrates = maps:get(nrates, Fields, byte_size(Rates)),
    IeOffset = maps:get(ie_offset, Fields, 128),
    IeLength = maps:get(ie_length, Fields, byte_size(Elements)),
    <<Version:32/little, Length:32/little, Bssid/binary, Beacon:16/little, Capability:16/little,
      SsidLen, (pad(Ssid, 32))/binary, 0, Nrates:32/little, (pad(Rates, 16))/binary,
      Chanspec:16/little, 0:16, 3, 0, Rssi:16/little-signed, Noise:8/signed, 0, 0:16, 0:32,
      0, 0:24, 0:32, 0, 0:24, 0:128, IeOffset:16/little, 0:16, IeLength:32/little, 0:16, 0:16,
      Elements/binary, Tail/binary>>.

pad(Bytes, Size) -> <<Bytes/binary, 0:((Size - byte_size(Bytes)) * 8)>>.

%% An escan result's data: the results header, then the records, with the length, the
%% count Over leaves out following from them, version 109 and sync id ?SYNC_ID.
results(Records, Over) ->
    Body = iolist_to_binary(Records),
    Buflen = maps:get(buflen, Over, 12 + byte_size(Body)),
    Version = maps:get(version, Over, 109),
    Count = maps:get(bss_count, Over, length(Records)),
    <<Buflen:32/little, Version:32/little, ?SYNC_ID:16/little, Count:16/little, Body/binary>>.

results(Records) -> results(Records, #{}).

%% The one BSS of an event of one record.
bss(Over) ->
    {ok, ?SYNC_ID, [Bss]} = ?B:decode(results([record(Over)])),
    Bss.

refusal(Over) -> ?B:decode(results([record(Over)])).

%% A partial event as the firmware sends it, one record, decodes to the scan's record:
%% the SSID from the fixed part, the channel from the chanspec, the security from the
%% privacy bit and the RSN element, and the elements as the access point sent them.
a_partial_event_decodes_to_its_bss_test() ->
    Elements = <<(ie(0, <<"other">>))/binary, (ie(3, <<36>>))/binary, (rsn())/binary,
                 (ie(244, <<16#20>>))/binary, (ie(221, <<1, 2, 3>>))/binary>>,
    ?assertEqual({ok, ?SYNC_ID, [#{bssid => ?ADDRESS, ssid => <<"home">>, signal => -60, noise => -92,
                                   channel => 36, beacon => 100, capability => 16#0411,
                                   rates => <<16#82, 16#84, 16#8b, 16#96>>, elements => Elements,
                                   security => {rsn, rsn_values()}, h2e => true}]},
                 ?B:decode(results([record(#{elements => Elements})]))).

%% The success event is the header alone, its sync id with no record.
the_success_event_is_the_header_alone_test() ->
    ?assertEqual({ok, ?SYNC_ID, []}, ?B:decode(results([]))).

%% The pinned firmware sends one record an event (F19): an event of two well-formed
%% records, counted as two, is a batched form the decoder does not take.
a_batched_event_is_refused_test() ->
    First = record(#{bssid => <<2, 0, 0, 0, 0, 2>>}),
    Second = record(#{bssid => <<2, 0, 0, 0, 0, 3>>, ssid => <<>>, elements => <<>>}),
    ?assertEqual({error, bss_count}, ?B:decode(results([First, Second]))).

%% A record's bytes past its elements are within its length.
a_record_holds_bytes_past_its_elements_test() ->
    ?assertMatch({ok, ?SYNC_ID, [#{bssid := ?ADDRESS, ssid := <<"home">>}]},
                 ?B:decode(results([record(#{tail => <<0, 0, 0, 0>>})]))).

%% Bytes past buflen are not the results and are not read.
bytes_past_buflen_are_not_read_test() ->
    Data = results([record(#{})]),
    ?assertMatch({ok, ?SYNC_ID, [_]}, ?B:decode(<<Data/binary, 1, 2, 3, 4, 5>>)).

%% The control channel of each chanspec form: the probe's 20 MHz channel 1 and 80 MHz
%% blocks centred on 42, 106 and 155 (F19), the 40 MHz block centred on 38 from either
%% side, and a 160 MHz block's highest channel.
channel_comes_from_the_chanspec_test_() ->
    [?_assertMatch(#{channel := Channel}, bss(#{chanspec => Chanspec}))
     || {Chanspec, Channel} <- [{16#1001, 1}, {16#e02a, 36}, {16#e06a, 100}, {16#e19b, 153},
                                {16#d826, 36}, {16#d926, 40}, {16#ef32, 64}]].

%% A chanspec the encoding cannot place: 5, 10 and 80+80 MHz; a sideband outside its
%% block, at 20 and at 40 MHz; and a control channel outside 1 to 255: 20 MHz channel 0,
%% and 80 MHz blocks whose lowest channel falls below 1 or whose highest, above 255.
chanspec_without_a_control_channel_is_refused_test_() ->
    [?_assertEqual({error, chanspec}, refusal(#{chanspec => Chanspec}))
     || Chanspec <- [16#c024, 16#c824, 16#f02a, 16#1101, 16#da26, 16#1000, 16#e001, 16#e3ff]].

%% The header: the data must hold it, buflen must hold the header and fit the data,
%% and bss_count must be the records buflen holds.
the_header_is_checked_against_the_data_test_() ->
    Record = record(#{}),
    Data = results([Record]),
    [?_assertEqual({error, truncated}, ?B:decode(binary:part(Data, 0, 11))),
     ?_assertEqual({error, results_version}, ?B:decode(results([], #{version => 108}))),
     ?_assertEqual({error, buflen}, ?B:decode(results([Record], #{buflen => byte_size(Data) + 1}))),
     ?_assertEqual({error, buflen}, ?B:decode(results([], #{buflen => 11}))),
     ?_assertEqual({error, bss_count}, ?B:decode(results([Record], #{bss_count => 2}))),
     ?_assertEqual({error, bss_count}, ?B:decode(results([Record], #{bss_count => 0}))),
     ?_assertEqual({error, bss_count}, ?B:decode(results([Record, Record], #{bss_count => 1}))),
     ?_assertEqual({error, bss_count}, ?B:decode(results([], #{bss_count => 16#ffff})))].

%% buflen bounds the records: a record past buflen is not read, so a count that only the
%% bytes past buflen would satisfy is refused.
bss_count_is_held_to_buflen_test() ->
    ?assertEqual({error, bss_count}, ?B:decode(results([record(#{})], #{buflen => 12}))).

%% A record's length: at least the fixed part, at most what remains and
%% bwfm_bss_info_max; a remainder too short for a fixed part is refused the same way.
a_record_length_outside_its_bounds_is_refused_test_() ->
    Data = results([record(#{})]),
    [?_assertEqual({error, bss_length}, refusal(#{length => 0})),
     ?_assertEqual({error, bss_length}, refusal(#{length => 127})),
     ?_assertEqual({error, bss_length}, refusal(#{length => 128 + 300})),
     ?_assertEqual({error, bss_length}, ?B:decode(results([record(#{tail => <<0:(1940 * 8)>>})]))),
     ?_assertEqual({error, bss_length}, ?B:decode(<<(byte_size(Data) + 5):32/little,
                                                   (binary:part(Data, 4, byte_size(Data) - 4))/binary,
                                                   1, 2, 3, 4, 5>>))].

%% The largest record bwfm_bss_info_max allows is read.
a_record_of_the_largest_length_is_read_test() ->
    Tail = <<0:((2048 - 128 - byte_size(element_bytes())) * 8)>>,
    ?assertMatch({ok, ?SYNC_ID, [_]}, ?B:decode(results([record(#{tail => Tail})]))).

element_bytes() -> <<(ie(0, <<"home">>))/binary, (rsn())/binary>>.

%% A record of another version than 109 is dropped, never decoded.
a_record_of_another_version_is_refused_test() ->
    ?assertEqual({error, bss_version}, refusal(#{version => 108})).

%% The SSID's length against its 32 bytes, and the rate count against its 16.
ssid_and_rates_are_bounded_by_their_arrays_test_() ->
    Ssid32 = binary:copy(<<"s">>, 32),
    Rates16 = binary:copy(<<16#82>>, 16),
    [?_assertMatch(#{ssid := Ssid32}, bss(#{ssid => Ssid32})),
     ?_assertEqual({error, ssid_len}, refusal(#{ssid => Ssid32, ssid_len => 33})),
     ?_assertMatch(#{rates := Rates16}, bss(#{rates => Rates16})),
     ?_assertEqual({error, nrates}, refusal(#{rates => Rates16, nrates => 17}))].

%% The elements' range lies inside the record, after its fixed part.
the_elements_lie_inside_the_record_test_() ->
    Elements = element_bytes(),
    [?_assertMatch(#{elements := <<>>, security := legacy}, bss(#{ie_length => 0, elements => <<>>, tail => Elements})),
     ?_assertEqual({error, ie_range}, refusal(#{ie_length => byte_size(Elements) + 1})),
     ?_assertEqual({error, ie_range}, refusal(#{ie_offset => 127})),
     ?_assertEqual({error, ie_range}, refusal(#{ie_offset => 16#ffff})),
     ?_assertEqual({error, ie_range}, refusal(#{ie_length => 16#ffffffff}))].

%% The signal and the noise are signed.
signal_and_noise_are_signed_test() ->
    ?assertMatch(#{signal := -1, noise := -1}, bss(#{rssi => -1, noise => -1})),
    ?assertMatch(#{signal := -32768, noise := -128}, bss(#{rssi => -32768, noise => -128})).

%% Without the privacy bit a BSS is open, RSN element or not; with it and no RSN element
%% it is legacy; with both, its RSN element.
security_follows_the_privacy_bit_test_() ->
    Open = 16#0411 band bnot ?PRIVACY,
    NoRsn = ie(0, <<"home">>),
    [?_assertMatch(#{security := open}, bss(#{capability => Open})),
     ?_assertMatch(#{security := open}, bss(#{capability => Open, elements => NoRsn})),
     ?_assertMatch(#{security := legacy, h2e := false}, bss(#{elements => NoRsn})),
     ?_assertMatch(#{security := {rsn, _}}, bss(#{}))].

%% Malformed elements refuse the record with erx_wifi_elements's reason, without a crash.
malformed_elements_are_refused_test_() ->
    AkmPast = ie(48, <<1:16/little, ?OUI, 4, 1:16/little, ?OUI, 4, 2:16/little, ?OUI, 2>>),
    [?_assertEqual({error, {elements, {rsn, overrun}}}, refusal(#{elements => AkmPast})),
     ?_assertEqual({error, {elements, {rsn, truncated}}}, refusal(#{elements => ie(48, <<1:16/little, ?OUI>>)})),
     ?_assertEqual({error, {elements, {rsn, version}}}, refusal(#{elements => ie(48, <<2:16/little, ?OUI, 4>>)})),
     ?_assertEqual({error, {elements, overrun}}, refusal(#{elements => <<0, 5, "ab">>})),
     ?_assertEqual({error, {elements, {duplicate, rsn}}}, refusal(#{elements => <<(rsn())/binary, (rsn())/binary>>}))].

%% Every binary of a BSS is a copy, holding no reference to the event's data, so the
%% station's table keeps no frame alive (docs/design-wifi.md, "Performance").
the_bss_holds_no_reference_to_the_data_test() ->
    Elements = <<(element_bytes())/binary, (ie(221, binary:copy(<<1>>, 200)))/binary>>,
    #{bssid := Bssid, ssid := Ssid, rates := Rates, elements := Kept} = bss(#{elements => Elements}),
    ?assertEqual(Elements, Kept),
    ?assertEqual([byte_size(B) || B <- [Bssid, Ssid, Rates, Kept]],
                 [binary:referenced_byte_size(B) || B <- [Bssid, Ssid, Rates, Kept]]).

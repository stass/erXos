%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% erx_bwfm_event against frames built byte by byte, big-endian, from bwfmreg.h:754-783
%% (docs/design-wifi.md, "The chip", its "Events"), not from the generated codec, so a
%% byte order or offset the layout got wrong fails here.

-module(erx_bwfm_event_tests).
-include_lib("eunit/include/eunit.hrl").
-include("generated/erx_abi.hrl").

-define(E, erx_bwfm_event).
-define(ADDRESS, <<2, 0, 0, 0, 0, 1>>).
-define(KEYS, [address, data, kind, link, reason, status]).
-define(REASONS, [event_short, event_ethertype, event_oui, event_subtype, event_length, event_unknown,
                  event_data_short, event_ext_auth_ssid,
                  bcdc_short, bcdc_flags, bcdc_data_offset, bcdc_interface]).

%% An event frame as the fake chip sends it (erx_bwfm_fake:event_frame/1), from ?ADDRESS,
%% then Data, with the fields Over replaces.
frame(Over, Data) ->
    erx_bwfm_fake:event_frame(maps:merge(#{address => ?ADDRESS, data => Data}, Over)).

link_event_decodes_to_its_record_test() ->
    ?assertEqual({ok, #{kind => link, status => 1, reason => 2, address => ?ADDRESS, link => false,
                        data => <<"abc">>}},
                 ?E:decode(frame(#{status => 1, reason => 2}, <<"abc">>))).

%% Of the flags word only the link bit, 0x0001, is read: a link event with it is the link
%% coming up, without it the link's end (fweh.h:113); the other bits say nothing.
the_flags_link_bit_alone_is_read_test() ->
    Link = fun(Flags) -> {ok, #{link := L}} = ?E:decode(frame(#{flags => Flags}, <<>>)), L end,
    ?assertEqual([true, false, true, false], [Link(F) || F <- [16#0001, 16#0100, 16#ffff, 16#fffe]]).

every_station_event_has_its_kind_test() ->
    Kinds = [{0, set_ssid}, {3, auth}, {5, deauth}, {6, deauth_ind}, {7, assoc}, {11, disassoc},
             {12, disassoc_ind}, {16, link}, {69, escan_result}],
    [?assertMatch({ok, #{kind := Kind}}, ?E:decode(frame(#{type => Type}, <<>>))) || {Type, Kind} <- Kinds].

%% Byte order: 16 read little-endian would be 0x10000000, an unknown number.
fields_are_big_endian_test() ->
    ?assertMatch({ok, #{kind := link, status := 16#01020304}},
                 ?E:decode(frame(#{status => 16#01020304}, <<>>))).

unknown_event_number_is_counted_test() ->
    [?assertEqual({drop, event_unknown}, ?E:decode(frame(#{type => Type}, <<>>)))
     || Type <- [1, 2, 4, 25, 40, 54, 59, 75, 87, 88, 124, 138, 139, 144, 16#10000000, 16#FFFFFFFF]].

data_length_past_the_frame_is_refused_test() ->
    ?assertEqual({drop, event_length}, ?E:decode(frame(#{length => 4}, <<"abc">>))),
    ?assertEqual({drop, event_length}, ?E:decode(frame(#{length => 16#FFFFFFFF}, <<"abc">>))).

data_stops_at_its_length_test() ->
    ?assertMatch({ok, #{data := <<"ab">>}}, ?E:decode(frame(#{length => 2}, <<"abc">>))),
    ?assertMatch({ok, #{data := <<>>}}, ?E:decode(frame(#{length => 0}, <<"abc">>))).

oui_is_checked_test() ->
    [?assertEqual({drop, event_oui}, ?E:decode(frame(#{oui => Oui}, <<>>)))
     || Oui <- [<<1, 16#10, 16#18>>, <<0, 16#11, 16#18>>, <<0, 16#10, 16#19>>, <<16#18, 16#10, 0>>]].

ethertype_and_subtype_are_checked_test() ->
    ?assertEqual({drop, event_ethertype}, ?E:decode(frame(#{ethertype => 16#888e}, <<>>))),
    ?assertEqual({drop, event_ethertype}, ?E:decode(frame(#{ethertype => 16#6c88}, <<>>))),
    ?assertEqual({drop, event_subtype}, ?E:decode(frame(#{subtype => 2}, <<>>))),
    ?assertEqual({drop, event_subtype}, ?E:decode(frame(#{subtype => 16#0100}, <<>>))).

short_frames_are_refused_by_their_layer_test() ->
    Frame = frame(#{}, <<>>),
    ?assertEqual({drop, bcdc_short}, ?E:decode(binary_part(Frame, 0, 3))),
    ?assertEqual({drop, event_short}, ?E:decode(binary_part(Frame, 0, 4))),
    ?assertEqual({drop, event_short}, ?E:decode(binary_part(Frame, 0, byte_size(Frame) - 1))),
    ?assertMatch({ok, _}, ?E:decode(Frame)).

%% The BCDC header's data offset is honoured before the event is read.
bcdc_data_offset_is_skipped_test() ->
    <<_:4/binary, Event/binary>> = frame(#{}, <<"x">>),
    ?assertMatch({ok, #{data := <<"x">>}}, ?E:decode(<<16#20, 0, 0, 1, 0:32, Event/binary>>)),
    ?assertEqual({drop, bcdc_data_offset}, ?E:decode(<<16#20, 0, 0, 255, Event/binary>>)).

%% Whatever the firmware writes as the interface name, control and escape bytes
%% included, the record holds no text of it.
record_carries_no_firmware_text_test() ->
    rand:seed(exsss, {5, 6, 7}),
    lists:foreach(fun(_) ->
                          Name = << <<(pick([0, 27, $[, $], 16#9b, 16#c2, $\n, rand:uniform(256) - 1]))>>
                                    || _ <- lists:seq(1, 16) >>,
                          {ok, Event} = ?E:decode(frame(#{name => Name}, <<>>)),
                          ?assertEqual(?KEYS, lists:sort(maps:keys(Event))),
                          ?assertEqual({ok, Event}, ?E:decode(frame(#{}, <<>>)))
                  end, lists:seq(1, 200)).

%% Random mutations of good frames: every answer is a record of the closed shape or a
%% drop of the closed set, never a crash.
mutated_frames_never_crash_test() ->
    rand:seed(exsss, {8, 9, 10}),
    lists:foreach(fun(_) ->
                          Bytes = mutate(frame(#{type => pick([3, 16, 69, 200])}, rand:bytes(rand:uniform(40) - 1))),
                          case ?E:decode(Bytes) of
                              {ok, Event} ->
                                  ?assertEqual(?KEYS, lists:sort(maps:keys(Event))),
                                  ?assert(byte_size(maps:get(data, Event)) < byte_size(Bytes));
                              {drop, Reason} -> ?assert(lists:member(Reason, ?REASONS))
                          end
                  end, lists:seq(1, 3000)).

mutate(Bytes) ->
    case rand:uniform(3) of
        1 -> binary_part(Bytes, 0, rand:uniform(byte_size(Bytes)) - 1);
        2 -> flip(Bytes, rand:uniform(byte_size(Bytes)) - 1);
        3 -> flip(Bytes, 4 + 44 + rand:uniform(4) - 1)
    end.

flip(Bytes, At) ->
    <<Before:At/binary, B, After/binary>> = Bytes,
    <<Before/binary, (B bxor (1 bsl (rand:uniform(8) - 1))), After/binary>>.

pick(List) ->
    lists:nth(rand:uniform(length(List)), List).

%%% The Cypress events of external authentication, their data built byte by byte,
%%% little-endian but the receive header, from FreeBSD 15.1.0 brcmfmac's
%%% cyw/fwil_types.h:39-84, fwil_types.h:718-724 and cyw/core.c:239-352.

-define(PEER, <<2, 0, 0, 0, 0, 16#0a>>).

%% brcmf_auth_req_status_le: flags, the peer, the SSID's length and 32 bytes, a PMKID.
auth_req(SsidLen, Ssid) ->
    <<0:16, ?PEER/binary, SsidLen:32/little, Ssid/binary, 0:((32 - byte_size(Ssid)) * 8), 0:128>>.

%% The request's address is the peer its data names, which brcmfmac reads
%% (cyw/core.c:263), not the event header's; its data is the SSID, cut at its length.
an_external_authentication_request_names_its_peer_and_ssid_test() ->
    ?assertEqual({ok, #{kind => ext_auth_req, status => 0, reason => 0, address => ?PEER, link => false,
                        data => <<"home">>}},
                 ?E:decode(frame(#{type => 187}, auth_req(4, <<"home">>)))),
    ?assertMatch({ok, #{data := <<"ho">>}}, ?E:decode(frame(#{type => 187}, auth_req(2, <<"home">>)))),
    ?assertMatch({ok, #{data := <<0:256>>}}, ?E:decode(frame(#{type => 187}, auth_req(32, <<>>)))).

an_external_authentication_request_short_or_past_32_is_dropped_test() ->
    Good = auth_req(4, <<"home">>),
    ?assertEqual({drop, event_data_short}, ?E:decode(frame(#{type => 187}, binary_part(Good, 0, 59)))),
    [?assertEqual({drop, event_ext_auth_ssid}, ?E:decode(frame(#{type => 187}, auth_req(Len, <<"home">>))))
     || Len <- [33, 16#100, 16#FFFFFFFF]].

%% The received frame's body follows a 16-byte receive header and the 24-byte 802.11
%% header; its address is the event's, the frame's source (cyw/core.c:308).
a_received_authentication_frame_is_its_body_test() ->
    Body = <<3:16/little, 1:16/little, 0:16/little, "commit">>,
    Data = <<1:16, 16#d024:16, -40:32, 7:32, 2:32, 16#b0, 0, 0:(22 * 8), Body/binary>>,
    ?assertEqual({ok, #{kind => ext_auth_frame_rx, status => 0, reason => 0, address => ?ADDRESS, link => false,
                        data => Body}},
                 ?E:decode(frame(#{type => 188}, Data))),
    ?assertMatch({ok, #{data := <<>>}}, ?E:decode(frame(#{type => 188}, <<0:(40 * 8)>>))),
    ?assertEqual({drop, event_data_short}, ?E:decode(frame(#{type => 188}, <<0:(39 * 8)>>))).

%% Both transmit-status events carry the packet id as their data's first word,
%% little-endian; 0x01020304 read big-endian would be 0x04030201.
a_transmit_status_carries_its_packet_id_test() ->
    [?assertEqual({ok, #{kind => Kind, status => 1, reason => 0, address => ?ADDRESS, link => false,
                         data => <<4, 3, 2, 1, 9>>, packet_id => 16#01020304}},
                  ?E:decode(frame(#{type => Type, status => 1}, <<4, 3, 2, 1, 9>>)))
     || {Type, Kind} <- [{189, mgmt_frame_txs}, {190, mgmt_frame_txs_oc}]],
    [?assertEqual({drop, event_data_short}, ?E:decode(frame(#{type => Type}, <<1, 0, 0>>))) || Type <- [189, 190]].

%% The extended mask sets the four Cypress events beside the station's, and the plain
%% mask, which reaches only event 143, sets none of them.
the_extended_mask_sets_events_187_to_190_test() ->
    <<1, 3, 25, 0, Mask:25/binary>> = ?E:mask(extended),
    <<Bits:200/little>> = Mask,
    ?assertEqual([187, 188, 189, 190], [N || N <- lists:seq(140, 199), Bits band (1 bsl N) =/= 0]),
    ?assertEqual(18, byte_size(?E:mask(plain))).

%% The escan's layouts (abi/formats/bwfm.txt) against the records the Pi 4's firmware,
%% 7.45.286, sent and took (docs/design-wifi.md, F19), built byte by byte, little-endian,
%% from bwfmreg.h:347-376 and 510-583, so an offset, width or signedness the layouts got
%% wrong fails here.

%% A BSS record's fixed part: a 5 GHz 80 MHz record of the probe's chanspec, a signal
%% and a noise below zero, its elements after the fixed part, and the bytes no reader
%% takes written as the firmware writes them, not zero: the decoder refuses padding
%% that is not zero, so a field declared padding would refuse every real record.
bss_info_reads_the_fixed_part_test() ->
    Ssid = <<"home">>,
    Rates = <<16#82, 16#84, 16#8b, 16#96, 0:96>>,
    Record = <<109:32/little, 432:32/little, ?ADDRESS/binary, 100:16/little, 16#0411:16/little,
               (byte_size(Ssid)), Ssid/binary, 0:(28 * 8), 0, 4:32/little, Rates/binary,
               16#e02a:16/little, 0:16, 3, 0, -60:16/little-signed, -92:8/signed, 1, 0:16, 0:32, 36, 0:24,
               0:32, 16#80, 0:24, 0:128, 128:16/little, 0:16, 304:32/little, 25:16/little, 16#5a5a:16>>,
    ?assertEqual(?ERX_BWFM_BSS_INFO_SIZE, byte_size(Record)),
    ?assertMatch({ok, #{version := ?ERX_BWFM_BSS_VERSION, length := 432, bssid := ?ADDRESS,
                        beacon_period := 100, capability := 16#0411, ssid_len := 4, nrates := 4,
                        rates := Rates,
                        chanspec := #{channel := 42, sideband := 0, bandwidth := ?ERX_BWFM_CHANSPEC_BW_80,
                                      radio_band := ?ERX_BWFM_CHANSPEC_BAND_5G},
                        rssi := -60, phy_noise := -92, ctl_ch := 36, ie_offset := 128, ie_length := 304}},
                 erx_abi_layout:decode(bwfm_bss_info, Record)),
    {ok, #{ssid := Bytes}} = erx_abi_layout:decode(bwfm_bss_info, Record),
    ?assertEqual(<<Ssid/binary, 0:(28 * 8)>>, Bytes).

%% The probe's chanspecs: channel 1 at 20 MHz in 2.4 GHz, and 80 MHz blocks of 5 GHz
%% whose control channel is the first, or, at sideband 1, the second of the block.
chanspecs_are_the_80211ac_encoding_test() ->
    Chanspec = fun(Word) ->
                       {ok, #{chanspec := Fields}} =
                           erx_abi_layout:decode(bwfm_bss_info, <<0:(72 * 8), Word:16/little, 0:(54 * 8)>>),
                       Fields
               end,
    ?assertEqual(#{channel => 1, sideband => 0, bandwidth => ?ERX_BWFM_CHANSPEC_BW_20,
                   radio_band => ?ERX_BWFM_CHANSPEC_BAND_2G}, Chanspec(16#1001)),
    ?assertEqual(#{channel => 106, sideband => 0, bandwidth => ?ERX_BWFM_CHANSPEC_BW_80,
                   radio_band => ?ERX_BWFM_CHANSPEC_BAND_5G}, Chanspec(16#e06a)),
    ?assertEqual(#{channel => 155, sideband => 1, bandwidth => ?ERX_BWFM_CHANSPEC_BW_80,
                   radio_band => ?ERX_BWFM_CHANSPEC_BAND_5G}, Chanspec(16#e19b)).

%% The results' header of a partial event and of the success event, which carries the
%% header alone, the sync id included.
escan_results_header_carries_the_sync_id_test() ->
    Header = fun(Buflen, Count) -> <<Buflen:32/little, 109:32/little, 16#1234:16/little, Count:16/little>> end,
    ?assertEqual({ok, #{buflen => 444, version => ?ERX_BWFM_BSS_VERSION, sync_id => 16#1234, bss_count => 1}},
                 erx_abi_layout:decode(bwfm_escan_results, Header(444, 1))),
    ?assertEqual({ok, #{buflen => ?ERX_BWFM_ESCAN_RESULTS_SIZE, version => ?ERX_BWFM_BSS_VERSION,
                        sync_id => 16#1234, bss_count => 0}},
                 erx_abi_layout:decode(bwfm_escan_results, Header(12, 0))).

%% The request the firmware took: version 0's 72 bytes, a passive start with the
%% broadcast BSSID, any BSS type, every count and time the firmware's default, and no
%% channel or SSID after it (bwfm.c:2158-2192).
escan_params_encode_the_request_the_firmware_took_test() ->
    Default = ?ERX_BWFM_SCAN_COUNT_DEFAULT,
    Params = #{version => ?ERX_BWFM_ESCAN_VERSION, action => ?ERX_BWFM_ESCAN_ACTION_START, sync_id => 16#1234,
               ssid => #{length => 0, ssid => <<0:256>>}, bssid => <<16#ffffffffffff:48>>,
               bss_type => ?ERX_BWFM_BSS_TYPE_ANY, scan_type => ?ERX_BWFM_SCAN_TYPE_PASSIVE,
               nprobes => Default, active_time => Default, passive_time => Default, home_time => Default,
               channel_num => #{channels => 0, ssids => 0}},
    ?assertEqual(<<1:32/little, 1:16/little, 16#1234:16/little, 0:(36 * 8), 16#ffffffffffff:48, 2, 1,
                   16#ffffffff:32, 16#ffffffff:32, 16#ffffffff:32, 16#ffffffff:32, 0:32>>,
                 erx_abi_layout:encode(bwfm_escan_params, Params)).

%% The country the probe set and read back: "US", revision 0, "US".
country_encodes_the_probes_bytes_test() ->
    Country = #{country_abbrev => <<"US", 0, 0>>, rev => 0, ccode => <<"US", 0, 0>>},
    Bytes = <<"US", 0, 0, 0:32, "US", 0, 0>>,
    ?assertEqual(Bytes, erx_abi_layout:encode(bwfm_country, Country)),
    ?assertEqual({ok, Country}, erx_abi_layout:decode(bwfm_country, Bytes)).

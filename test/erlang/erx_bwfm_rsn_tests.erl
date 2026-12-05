%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% Host tests of erx_bwfm_rsn, the chip side of a protected join (docs/design-wifi.md,
%% "The seam to the station"): the security variables of a connect, the firmware's key
%% layout for each kind of key and for a deletion, and the elements the association
%% request carried, read from the firmware's replies. The keys are checked byte by
%% byte against a buffer built here from brcmfmac's struct brcmf_wsec_key_le
%% (fwil_types.h:558-575), not from abi/formats/bwfm.txt, so a wrong row there fails
%% too.

-module(erx_bwfm_rsn_tests).

-include_lib("eunit/include/eunit.hrl").

-define(BSSID, <<16#02, 16#11, 16#22, 16#33, 16#44, 16#55>>).
-define(TK, <<16#a0, 16#a1, 16#a2, 16#a3, 16#a4, 16#a5, 16#a6, 16#a7,
              16#a8, 16#a9, 16#aa, 16#ab, 16#ac, 16#ad, 16#ae, 16#af>>).
-define(RSN, <<48, 20, 1, 0, 0, 16#0f, 16#ac, 4, 1, 0, 0, 16#0f, 16#ac, 4, 1, 0, 0, 16#0f, 16#ac, 2, 0, 0>>).
-define(RSNXE, <<244, 1, 16#20>>).

u32(Value) -> <<Value:32/little>>.

%% struct brcmf_wsec_key_le, field by field (fwil_types.h:558-575): index, len, data[32],
%% pad_1[18], algo, flags, pad_2[3], iv_initialized, pad_3, rxiv.hi, rxiv.lo, the
%% struct's padding to rxiv's alignment, pad_4[2], ea[6], and the padding to 164.
wsec_key(#{index := Index, len := Len, data := Data, flags := Flags, iv := Iv, hi := Hi, lo := Lo, ea := Ea} = Key) ->
    Algo = maps:get(algo, Key, 4),
    <<Index:32/little, Len:32/little, Data:32/binary, 0:(18 * 32), Algo:32/little, Flags:32/little,
      0:(3 * 32), Iv:32/little, 0:32, Hi:32/little, Lo:16/little, 0:16, 0:(2 * 32), Ea:6/binary, 0:16>>.

padded(Key) -> <<Key/binary, 0:((32 - byte_size(Key)) * 8)>>.

%%% The security variables

an_open_join_clears_wpaie_and_sets_the_four_to_zero_test() ->
    ?assertEqual([{wpaie, <<>>}, {wpa_auth, u32(0)}, {wsec, u32(0)}, {auth, u32(0)}, {mfp, u32(0)}],
                 erx_bwfm_rsn:settings(none, none, #{rsn => none, rsnxe => none})).

a_psk_join_sets_the_rsn_element_in_wpaie_then_the_four_test() ->
    ?assertEqual([{wpaie, ?RSN}, {wpa_auth, u32(16#80)}, {wsec, u32(4)}, {auth, u32(0)}, {mfp, u32(0)}],
                 erx_bwfm_rsn:settings(psk, none, #{rsn => ?RSN, rsnxe => none})).

psk_sha256_names_its_akm_and_mfp_follows_pmf_test() ->
    Settings = fun(Pmf) -> erx_bwfm_rsn:settings(psk_sha256, Pmf, #{rsn => ?RSN, rsnxe => none}) end,
    ?assertEqual({wpa_auth, u32(16#8000)}, lists:keyfind(wpa_auth, 1, Settings(none))),
    ?assertEqual({mfp, u32(0)}, lists:keyfind(mfp, 1, Settings(none))),
    ?assertEqual({mfp, u32(1)}, lists:keyfind(mfp, 1, Settings(capable))),
    ?assertEqual({mfp, u32(2)}, lists:keyfind(mfp, 1, Settings(required))).

%%% The keys

the_pairwise_key_carries_the_bss_address_and_no_primary_flag_test() ->
    Expected = wsec_key(#{index => 0, len => 16, data => padded(?TK), flags => 0, iv => 1, hi => 0, lo => 0,
                          ea => ?BSSID}),
    Got = erx_bwfm_rsn:install(?BSSID, #{slot => pairwise, key => ?TK, rsc => 0}),
    ?assertEqual(164, byte_size(Got)),
    ?assertEqual(Expected, Got).

a_group_key_carries_no_address_and_the_primary_flag_test() ->
    Gtk = binary:copy(<<16#5a>>, 16),
    Expected = wsec_key(#{index => 2, len => 16, data => padded(Gtk), flags => 2, iv => 1, hi => 16#03040506,
                          lo => 16#0708, ea => <<0:48>>}),
    ?assertEqual(Expected, erx_bwfm_rsn:install(?BSSID, #{slot => {gtk, 2}, key => Gtk, rsc => 16#0102030405060708})).

the_igtk_takes_its_own_index_test() ->
    Igtk = binary:copy(<<16#c3>>, 16),
    Expected = wsec_key(#{index => 4, len => 16, data => padded(Igtk), flags => 2, iv => 1, hi => 0, lo => 16#0009,
                          ea => <<0:48>>}),
    ?assertEqual(Expected, erx_bwfm_rsn:install(?BSSID, #{slot => {igtk, 4}, key => Igtk, rsc => 9})).

the_receive_counter_is_split_at_16_bits_test() ->
    #{hi := Hi, lo := Lo} = counter(erx_bwfm_rsn:install(?BSSID, #{slot => {gtk, 1}, key => ?TK,
                                                                     rsc => 16#0000_beef_cafe_1234})),
    ?assertEqual({16#beefcafe, 16#1234}, {Hi, Lo}).

counter(<<_:140/binary, Hi:32/little, Lo:16/little, _/binary>>) -> #{hi => Hi, lo => Lo}.

deleting_sends_a_key_of_length_zero_per_index_test() ->
    %% brcmfmac clears the whole key and sets its index and the primary flag alone, the
    %% algorithm left CRYPTO_ALGO_OFF, zero (cfg80211.c:2852-2857).
    Deleted = fun(Index) -> wsec_key(#{index => Index, len => 0, data => <<0:256>>, algo => 0, flags => 2, iv => 0,
                                       hi => 0, lo => 0, ea => <<0:48>>})
              end,
    %% The pairwise key and GTK id 0 share index 0, deleted once.
    ?assertEqual([Deleted(0), Deleted(1), Deleted(4)],
                 erx_bwfm_rsn:deletions([pairwise, {gtk, 0}, {gtk, 1}, {igtk, 4}])),
    ?assertEqual([], erx_bwfm_rsn:deletions([])).

a_failed_install_carries_no_key_byte_test() ->
    Secret = binary:copy(<<16#e7>>, 16),
    Report = fun(Install) ->
                     try erx_bwfm_rsn:install(?BSSID, Install) of
                         _ -> no_failure
                     catch
                         Class:Reason:Stack -> term_to_binary({Class, Reason, Stack})
                     end
             end,
    Failed = [Report(#{slot => {gtk, 9}, key => Secret, rsc => 0}),
              Report(#{slot => pairwise, key => Secret}),
              Report(#{slot => pairwise, key => <<Secret/binary, Secret/binary>>, rsc => 0})],
    ?assertEqual([], [no_failure || no_failure <- Failed]),
    ?assertEqual([nomatch, nomatch, nomatch], [binary:match(Bytes, Secret) || Bytes <- Failed]).

%%% What the association request carried

%% assoc_info's answer for a request of Elements bytes of elements: its req_len counts the
%% request's four bytes of fixed fields too, as the board answered it (design-wifi.md, F27 (d)).
assoc_info(Elements) -> <<(Elements + 4):32/little, 77:32/little, 0:(504 * 8)>>.

answered(Elements) -> <<Elements/binary, 16#ee, 0:((512 - byte_size(Elements) - 1) * 8)>>.

the_rsn_element_and_rsnxe_are_read_within_req_len_test() ->
    Elements = <<0, 3, "net", ?RSN/binary, ?RSNXE/binary>>,
    ?assertEqual({ok, #{rsn => ?RSN, rsnxe => ?RSNXE}},
                 erx_bwfm_rsn:sent(assoc_info(byte_size(Elements)), answered(Elements))).

a_request_without_an_rsn_element_sent_none_test() ->
    Elements = <<0, 3, "net", 1, 1, 16#82>>,
    ?assertEqual({ok, #{rsn => none, rsnxe => none}},
                 erx_bwfm_rsn:sent(assoc_info(byte_size(Elements)), answered(Elements))),
    ?assertEqual({ok, #{rsn => none, rsnxe => none}}, erx_bwfm_rsn:sent(assoc_info(0), <<>>)).

%% The elements end req_len - 4 bytes into assoc_req_ies, the request's fixed fields
%% not among them: the four bytes after them, here an RSN element's start, are not read.
req_len_counts_the_fixed_fields_test() ->
    Elements = <<0, 3, "net", ?RSN/binary>>,
    ?assertEqual({ok, #{rsn => ?RSN, rsnxe => none}},
                 erx_bwfm_rsn:sent(assoc_info(byte_size(Elements)), <<Elements/binary, 48, 2, 1, 0, 0:(64 * 8)>>)),
    ?assertEqual({error, assoc_req_len}, erx_bwfm_rsn:sent(<<3:32/little, 0:32>>, answered(Elements))).

the_firmwares_lengths_are_checked_test() ->
    Elements = <<?RSN/binary>>,
    ?assertEqual({error, assoc_info_short}, erx_bwfm_rsn:sent(<<22:32/little, 0:24>>, answered(Elements))),
    ?assertEqual({error, assoc_req_len}, erx_bwfm_rsn:sent(assoc_info(513), answered(Elements))),
    %% Past bwfm_assoc_info_max although the answer holds that many bytes.
    Long = binary:copy(<<221, 3, 0, 16#90, 16#4c>>, 120),
    ?assertEqual({error, assoc_req_len}, erx_bwfm_rsn:sent(assoc_info(600), Long)),
    ?assertEqual({error, assoc_req_len}, erx_bwfm_rsn:sent(assoc_info(byte_size(Elements) + 1), Elements)),
    ?assertEqual({error, assoc_req_len}, erx_bwfm_rsn:sent(<<16#ffffffff:32/little, 0:32>>, answered(Elements))).

malformed_or_repeated_elements_are_refused_test() ->
    Cut = <<48, 20, 1, 0>>,
    ?assertEqual({error, assoc_elements}, erx_bwfm_rsn:sent(assoc_info(byte_size(Cut)), answered(Cut))),
    Twice = <<?RSN/binary, ?RSN/binary>>,
    ?assertEqual({error, assoc_elements}, erx_bwfm_rsn:sent(assoc_info(byte_size(Twice)), answered(Twice))).

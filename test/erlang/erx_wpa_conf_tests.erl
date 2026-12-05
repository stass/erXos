%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% erx_wpa_conf (docs/design-wifi.md, "Configuration, credentials and control" and
%% "Verification"): the subset read, the keys a block leaves out read from the default
%% block, and every refusal with its line and key, `psk` as `secret_in_file`, SAE with
%% `ieee80211w=0` and `NONE` beside another AKM among them.
-module(erx_wpa_conf_tests).

-include_lib("eunit/include/eunit.hrl").
-include("generated/erx_abi.hrl").

conf(Lines) -> iolist_to_binary([[Line, $\n] || Line <- Lines]).

parse(Lines) -> erx_wpa_conf:parse(conf(Lines)).

blocks(Lines) ->
    {ok, #{blocks := Blocks}} = parse(Lines),
    Blocks.

refusal(Lines) ->
    {error, {config, Line, Key}} = parse(Lines),
    {Line, Key}.

reads_the_subset_test() ->
    Conf = ["# home and the cafe",
            "ctrl_interface=/var/run/wpa_supplicant",
            "ctrl_interface_group=wheel",
            "update_config=1",
            "country=DE",
            "",
            "network={",
            "\tssid=\"home\"",
            "\tscan_ssid=1",
            "\tkey_mgmt=SAE WPA-PSK",
            "\tieee80211w=2",
            "\tpriority=-5",
            "}",
            "network={",
            "  ssid=636166c3a9",
            "  key_mgmt=NONE",
            "}"],
    ?assertEqual({ok, #{country => <<"DE">>,
                        blocks => #{<<"home">> => #{key_mgmt => [psk, sae], ieee80211w => 2, priority => -5,
                                                    scan_ssid => true},
                                    <<"caf", 16#c3, 16#a9>> => #{key_mgmt => [none], ieee80211w => 0, priority => 0,
                                                                 scan_ssid => false}}}},
                 parse(Conf)).

an_empty_file_sets_nothing_test() ->
    ?assertEqual({ok, #{country => none, blocks => #{}}}, erx_wpa_conf:parse(<<>>)),
    ?assertEqual({ok, #{country => none, blocks => #{}}}, parse(["# only a comment", "   ", "\t"])).

blanks_at_line_ends_and_crlf_are_not_part_of_a_line_test() ->
    ?assertEqual(#{<<"a b">> => (erx_wpa_conf_default())#{priority => 7}},
                 blocks([" network={ \r", "ssid=\"a b\"\t\r", " priority=7\r", "} "])).

default_block_fills_left_out_keys_test() ->
    ?assertEqual(#{<<"x">> => erx_wpa_conf_default()}, blocks(["network={", "ssid=\"x\"", "}"])),
    ?assertMatch(#{<<"x">> := #{ieee80211w := 1, key_mgmt := [psk, psk_sha256, sae]}},
                 blocks(["network={", "ssid=\"x\"", "priority=3", "}"])),
    ?assertMatch(#{<<"x">> := #{ieee80211w := 1, key_mgmt := [psk]}},
                 blocks(["network={", "ssid=\"x\"", "key_mgmt=WPA-PSK", "}"])).

erx_wpa_conf_default() -> erx_wifi_choose:default_block().

ssid_forms_test_() ->
    Max = binary:copy(<<"a">>, 32),
    [?_assertMatch(#{Max := _}, blocks(["network={", ["ssid=\"", Max, "\""], "}"])),
     ?_assertMatch(#{<<16#ff, 16#00>> := _}, blocks(["network={", "ssid=FF00", "}"])),
     ?_assertMatch(#{<<"a">> := _}, blocks(["network={", "ssid=61", "}"])),
     ?_assertMatch(#{<<"#">> := _}, blocks(["network={", "ssid=\"#\"", "}"]))].

refuses_an_ssid_outside_its_form_or_length_test_() ->
    Long = binary:copy(<<"a">>, 33),
    LongHex = binary:copy(<<"61">>, 33),
    [?_assertEqual({2, <<"ssid">>}, refusal(["network={", Ssid, "}"]))
     || Ssid <- [["ssid=\"", Long, "\""], ["ssid=", LongHex], "ssid=\"\"", "ssid=", "ssid=\"", "ssid=\"ab",
                 "ssid=abc", "ssid=6g", "ssid=\"a\\\"b\"", "ssid=\"a\\\\b\"", "ssid=\"a\tb\"",
                 <<"ssid=\"caf", 16#c3, 16#a9, "\"">>, "ssid=home"]].

reads_key_mgmt_lists_test() ->
    ?assertMatch(#{<<"x">> := #{key_mgmt := [psk, psk_sha256]}},
                 blocks(["network={", "ssid=\"x\"", "key_mgmt=WPA-PSK-SHA256  WPA-PSK WPA-PSK", "}"])),
    ?assertEqual({3, <<"key_mgmt">>}, refusal(["network={", "ssid=\"x\"", "key_mgmt=WPA-EAP", "}"])),
    ?assertEqual({3, <<"key_mgmt">>}, refusal(["network={", "ssid=\"x\"", "key_mgmt=", "}"])),
    ?assertEqual({3, <<"key_mgmt">>}, refusal(["network={", "ssid=\"x\"", "key_mgmt=wpa-psk", "}"])).

refuses_none_beside_another_akm_test_() ->
    [?_assertEqual({3, <<"key_mgmt">>}, refusal(["network={", "ssid=\"x\"", ["key_mgmt=", List], "}"]))
     || List <- ["NONE WPA-PSK", "SAE NONE", "NONE NONE"]].

refuses_sae_without_pmf_test_() ->
    [?_assertEqual({3, <<"ieee80211w">>}, refusal(["network={", "ssid=\"x\"", "ieee80211w=0", "}"])),
     ?_assertEqual({4, <<"ieee80211w">>}, refusal(["network={", "ssid=\"x\"", "key_mgmt=SAE", "ieee80211w=0", "}"])),
     ?_assertEqual({4, <<"key_mgmt">>}, refusal(["network={", "ssid=\"x\"", "ieee80211w=0", "key_mgmt=WPA-PSK SAE", "}"])),
     ?_assertMatch(#{<<"x">> := #{ieee80211w := 0, key_mgmt := [psk]}},
                   blocks(["network={", "ssid=\"x\"", "ieee80211w=0", "key_mgmt=WPA-PSK", "}"]))].

refuses_values_outside_their_range_test_() ->
    [?_assertEqual({3, Key}, refusal(["network={", "ssid=\"x\"", [Key, "=", Value], "}"]))
     || {Key, Value} <- [{<<"scan_ssid">>, "2"}, {<<"scan_ssid">>, ""}, {<<"ieee80211w">>, "3"},
                         {<<"ieee80211w">>, "01"}, {<<"priority">>, "2147483648"}, {<<"priority">>, "-2147483649"},
                         {<<"priority">>, "+1"}, {<<"priority">>, "-"}, {<<"priority">>, "1 2"},
                         {<<"priority">>, "99999999999999999999"}, {<<"priority">>, "0x10"}]].

reads_priority_at_its_bounds_test() ->
    ?assertMatch(#{<<"x">> := #{priority := 2147483647}}, blocks(["network={", "ssid=\"x\"", "priority=2147483647", "}"])),
    ?assertMatch(#{<<"x">> := #{priority := -2147483648}}, blocks(["network={", "ssid=\"x\"", "priority=-2147483648", "}"])).

refuses_a_secret_in_the_file_test_() ->
    [?_assertEqual({3, secret_in_file}, refusal(["network={", "ssid=\"x\"", Line, "}"]))
     || Line <- ["psk=\"very secret passphrase\"", "psk=" ++ lists:duplicate(64, $a), "sae_password=\"pw\"",
                 "sae_password_id=\"id\""]] ++
    [?_assertEqual({2, secret_in_file}, refusal(["country=DE", "psk=\"x\""]))].

refuses_an_open_block_with_pmf_test_() ->
    [?_assertEqual({4, <<"ieee80211w">>}, refusal(["network={", "ssid=\"x\"", "key_mgmt=NONE", ["ieee80211w=", W], "}"]))
     || W <- ["1", "2"]] ++
    [?_assertEqual({4, <<"key_mgmt">>}, refusal(["network={", "ssid=\"x\"", "ieee80211w=2", "key_mgmt=NONE", "}"])),
     ?_assertEqual(#{<<"x">> => #{key_mgmt => [none], ieee80211w => 0, priority => 0, scan_ssid => false}},
                   blocks(["network={", "ssid=\"x\"", "key_mgmt=NONE", "ieee80211w=0", "}"]))].

refuses_an_unknown_key_test_() ->
    [?_assertEqual({3, <<"bssid">>}, refusal(["network={", "ssid=\"x\"", "bssid=02:00:00:00:00:01", "}"])),
     ?_assertEqual({1, <<"ap_scan">>}, refusal(["ap_scan=1"])),
     ?_assertEqual({1, <<"ssid">>}, refusal(["ssid=\"x\""])),
     ?_assertEqual({2, <<"country">>}, refusal(["network={", "country=DE", "ssid=\"x\"", "}"])),
     ?_assertEqual({3, <<"ctrl_interface">>}, refusal(["network={", "ssid=\"x\"", "ctrl_interface=/x", "}"]))].

refuses_a_bad_country_test_() ->
    [?_assertEqual({1, <<"country">>}, refusal([["country=", Code]])) || Code <- ["de", "DEU", "D", "", "\"DE\""]] ++
    [?_assertEqual({2, <<"country">>}, refusal(["country=DE", "country=FR"]))].

refuses_malformed_lines_test_() ->
    [?_assertEqual({2, syntax}, refusal(["country=DE", "network = {"])),
     ?_assertEqual({2, syntax}, refusal(["network={", "ssid = \"x\"", "}"])),
     ?_assertEqual({2, syntax}, refusal(["network={", "ssid", "}"])),
     ?_assertEqual({2, syntax}, refusal(["network={", "=x", "}"])),
     ?_assertEqual({2, syntax}, refusal(["network={", "Ssid=\"x\"", "}"])),
     ?_assertEqual({1, syntax}, refusal(["}"])),
     ?_assertEqual({1, syntax}, refusal([[binary:copy(<<"k">>, 21), "=1"]])),
     ?_assertEqual({1, <<"ctrl_interface_grou2">>}, refusal(["ctrl_interface_grou2=1"])),
     ?_assertEqual({2, syntax}, refusal(["network={", "network={", "ssid=\"x\"", "}"])),
     ?_assertEqual({1, <<"network">>}, refusal(["network={ssid=\"x\"}"]))].

refuses_a_block_without_ssid_or_end_test_() ->
    [?_assertEqual({2, <<"ssid">>}, refusal(["", "network={", "priority=1", "}"])),
     ?_assertEqual({1, syntax}, refusal(["network={", "ssid=\"x\""]))].

refuses_a_key_given_twice_test_() ->
    [?_assertEqual({4, Key}, refusal(["network={", "ssid=\"x\"", Line, Line, "}"]))
     || {Key, Line} <- [{<<"priority">>, "priority=1"}, {<<"key_mgmt">>, "key_mgmt=SAE"}]] ++
    [?_assertEqual({3, <<"ssid">>}, refusal(["network={", "ssid=\"x\"", "ssid=\"y\"", "}"]))].

refuses_an_ssid_two_blocks_name_test() ->
    ?assertEqual({5, <<"ssid">>}, refusal(["network={", "ssid=\"ab\"", "}", "network={", "ssid=6162", "}"])).

the_first_error_is_the_one_reported_test() ->
    ?assertEqual({2, <<"bssid">>}, refusal(["network={", "bssid=x", "psk=\"y\"", "}", "}"])).

reads_up_to_wifi_conf_max_bytes_test() ->
    Line = <<"# ", (binary:copy(<<"x">>, 61))/binary, "\n">>,
    Lines = ?ERX_WIFI_CONF_MAX div byte_size(Line),
    Full = <<(binary:copy(Line, Lines))/binary, (binary:copy(<<"#">>, ?ERX_WIFI_CONF_MAX rem byte_size(Line)))/binary>>,
    ?assertEqual(?ERX_WIFI_CONF_MAX, byte_size(Full)),
    ?assertEqual({ok, #{country => none, blocks => #{}}}, erx_wpa_conf:parse(Full)),
    ?assertEqual({error, {config, Lines + 1, too_large}}, erx_wpa_conf:parse(<<Full/binary, "#">>)),
    ?assertEqual({error, {config, Lines + 1, too_large}}, erx_wpa_conf:parse(<<Full/binary, "\n">>)).

%% The file holds at most wifi_networks_max blocks: the next block's `network={` line is
%% refused, so neither the choice nor `/proc` ever holds more.
holds_at_most_wifi_networks_max_blocks_test() ->
    Block = fun(N) -> ["network={", ["ssid=\"n", integer_to_list(N), "\""], "}"] end,
    Most = lists:append([Block(N) || N <- lists:seq(1, ?ERX_WIFI_NETWORKS_MAX)]),
    {ok, #{blocks := Blocks}} = parse(Most),
    ?assertEqual(?ERX_WIFI_NETWORKS_MAX, map_size(Blocks)),
    ?assertEqual({length(Most) + 1, too_many_networks}, refusal(Most ++ Block(0))).

makes_no_atom_from_the_file_test() ->
    Novel = [iolist_to_binary(["erx_wpa_conf_novel_", integer_to_list(N)]) || N <- lists:seq(1, 3)],
    _ = [parse(Lines) || Lines <- [["network={", "ssid=\"x\"", [Key, "=1"], "}"] || Key <- Novel] ++ [[[Key, "=1"]] || Key <- Novel]],
    ?assertEqual([], [Key || Key <- Novel, is_existing_atom(Key)]).

is_existing_atom(Name) ->
    try binary_to_existing_atom(Name) of
        _ -> true
    catch
        error:badarg -> false
    end.

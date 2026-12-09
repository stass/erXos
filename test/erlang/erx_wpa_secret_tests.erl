%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% erx_wpa_secret against published vectors (docs/design-wifi.md, "Verification"):
%% the PSK passphrase vectors of IEEE 802.11 Annex J.4, as wpa_supplicant 2.12 carries
%% them in src/crypto/crypto_module_tests.c (lines 1158-1257); and RFC 6070's
%% PBKDF2-HMAC-SHA1 vectors of 4,096 iterations whose password and salt are a passphrase
%% and an SSID (section 2; rfc-editor.org, SHA-256 e8cb0810...9105ea), each a prefix of
%% the PMK, since the PMK's first 20 bytes are PBKDF2's first block. RFC 6070's other
%% vectors use other iteration counts, a salt longer than an SSID or a NUL, which no PMK
%% admits; the last of them is a refusal below. Every passphrase here is made up.
-module(erx_wpa_secret_tests).

-include_lib("eunit/include/eunit.hrl").
-include("generated/erx_abi.hrl").

h(Hex) -> binary:decode_hex(iolist_to_binary(string:replace(Hex, " ", "", all))).

pmk_matches_the_annex_j_passphrase_vectors_test_() ->
    [?_assertEqual({ok, h(Psk)}, erx_wpa_secret:pmk(Passphrase, Ssid))
     || {Passphrase, Ssid, Psk} <-
            [{<<"password">>, <<"IEEE">>,
              "f42c6fc52df0ebef9ebb4b90b38a5f902e83fe1b135a70e23aed762e9710a12e"},
             {<<"ThisIsAPassword">>, <<"ThisIsASSID">>,
              "0dc0d6eb90555ed6419756b9a15ec3e3209b63df707dd508d14581f8982721af"},
             {binary:copy(<<"a">>, 32), binary:copy(<<"Z">>, 32),
              "becb93866bb8c3832cb777c2f559807c8c59afcb6eae734885001300a981cc62"}]].

pmk_begins_with_rfc_6070_s_first_block_test() ->
    {ok, Pmk} = erx_wpa_secret:pmk(<<"password">>, <<"salt">>),
    ?assertEqual(h("4b007901b765489abead49d926f721d065a429c1"), binary:part(Pmk, 0, 20)).

%% A raw PSK of 64 hexadecimal digits, either case, is the PMK itself.
raw_psk_is_the_pmk_test_() ->
    Pmk = h("f42c6fc52df0ebef9ebb4b90b38a5f902e83fe1b135a70e23aed762e9710a12e"),
    [?_assertEqual({ok, Pmk}, erx_wpa_secret:pmk(Hex, <<"IEEE">>))
     || Hex <- [binary:encode_hex(Pmk, lowercase), binary:encode_hex(Pmk, uppercase)]].

%% The lengths and characters design-wifi.md's "Credentials" admits: 8 to 63 printable
%% ASCII characters, or 64 hexadecimal digits; anything else is refused by its rule.
refusals_test_() ->
    Printable = list_to_binary(lists:seq($\s, $~)),
    [?_assertMatch({ok, _}, erx_wpa_secret:pmk(binary:part(Printable, 0, 8), <<"n">>)),
     ?_assertMatch({ok, _}, erx_wpa_secret:pmk(binary:part(Printable, 32, 63), <<"n">>)),
     ?_assertEqual({error, passphrase}, erx_wpa_secret:pmk(<<"short12">>, <<"n">>)),
     ?_assertEqual({error, passphrase}, erx_wpa_secret:pmk(binary:copy(<<"x">>, 65), <<"n">>)),
     ?_assertEqual({error, passphrase}, erx_wpa_secret:pmk(<<"pass", 0, "word">>, <<"sa", 0, "lt">>)),
     ?_assertEqual({error, passphrase}, erx_wpa_secret:pmk(<<"tab\tinside">>, <<"n">>)),
     ?_assertEqual({error, passphrase}, erx_wpa_secret:pmk(<<"caf", 16#c3, 16#a9, "-latte">>, <<"n">>)),
     ?_assertEqual({error, passphrase}, erx_wpa_secret:pmk(<<"g", (binary:copy(<<"0">>, 63))/binary>>, <<"n">>)),
     ?_assertEqual({error, passphrase}, erx_wpa_secret:pmk(not_a_binary, <<"n">>)),
     ?_assertEqual({error, ssid}, erx_wpa_secret:pmk(<<"made-up phrase">>, <<>>)),
     ?_assertEqual({error, ssid}, erx_wpa_secret:pmk(<<"made-up phrase">>,
                                                      binary:copy(<<"s">>, ?ERX_IEEE80211_SSID_MAX + 1)))].

%% SAE's two hashed values (docs/design-wifi.md, "Credentials"): HKDF over HMAC-SHA256
%% of the SSID, the password and its identifier, as the tests' model makes them, which
%% maps them to Annex J.10's PT (IEEE 802.11-2020, J.10; crypto_sae_tests).
sae_hashed_values_are_hash_to_elements_test_() ->
    Ssid = <<"byteme">>,
    [?_assertEqual({ok, erx_sae_peer:hashed_values(Ssid, Password, Id)},
                   erx_wpa_secret:sae(Password, Ssid, case Id of <<>> -> none; _ -> Id end))
     || {Password, Id} <- [{<<"mekmitasdigoat">>, <<"psk4internet">>}, {<<"mekmitasdigoat">>, <<>>},
                           {<<"x">>, <<>>}, {binary:copy(<<0>>, 128), binary:copy(<<"i">>, 64)}]].

%% Annex J.10's PWE, val times PT between its two addresses, from the hashed values of
%% its SSID, password and identifier (crypto_sae_tests, h2e_pwe_vector_test).
sae_hashed_values_give_annex_j10_s_pwe_test() ->
    {ok, {U1, U2}} = erx_wpa_secret:sae(<<"mekmitasdigoat">>, <<"byteme">>, <<"psk4internet">>),
    ?assertEqual({48, 48}, {byte_size(U1), byte_size(U2)}),
    {X, Y} = erx_sae_peer:pwe(erx_sae_peer:pt(U1, U2), h("00095b66ec1e"), h("000b6bd90246")),
    ?assertEqual(h("c93049b9e64000f848201649e999f2b5c22dea69b5632c9df4d633b8aa1f6c1e"
                   "73634e94b53d82e7383a8d258199d9dc1a5ee8269d060382ccbf33e614ff59a0"), <<X:256, Y:256>>).

%% A password of 1 to 128 bytes, an identifier of 1 to 64 or none, an SSID of 1 to 32.
sae_refusals_test_() ->
    [?_assertEqual({error, password}, erx_wpa_secret:sae(<<>>, <<"n">>, none)),
     ?_assertEqual({error, password}, erx_wpa_secret:sae(binary:copy(<<"p">>, 129), <<"n">>, none)),
     ?_assertEqual({error, identifier}, erx_wpa_secret:sae(<<"p">>, <<"n">>, <<>>)),
     ?_assertEqual({error, identifier}, erx_wpa_secret:sae(<<"p">>, <<"n">>, binary:copy(<<"i">>, 65))),
     ?_assertEqual({error, ssid}, erx_wpa_secret:sae(<<"p">>, <<>>, none)),
     ?_assertEqual({error, ssid}, erx_wpa_secret:sae(<<"p">>, binary:copy(<<"s">>, 33), none)),
     ?_assertEqual({error, password}, erx_wpa_secret:sae(not_a_binary, <<"n">>, none))].

%% `wlankey set`'s request to the holder (docs/design-wifi.md, "Giving a secret"): a
%% passphrase serves WPA2 and WPA3, so it gives the PMK and the hashed values of itself
%% with no identifier; a raw PSK gives the PMK alone; an SAE password of its own gives
%% the hashed values of it and its identifier, beside the passphrase's PMK, or alone
%% when the first answer was empty.
set_request_of_a_passphrase_serves_wpa2_and_wpa3_test() ->
    {ok, Pmk} = erx_wpa_secret:pmk(<<"made-up phrase">>, <<"home">>),
    {ok, {U1, U2}} = erx_wpa_secret:sae(<<"made-up phrase">>, <<"home">>, none),
    ?assertEqual({ok, {set, #{ssid => <<"home">>, pmk => Pmk, sae => #{u1 => U1, u2 => U2, identifier => none}}}},
                 erx_wpa_secret:set(<<"home">>, <<"made-up phrase">>, none)).

set_request_of_a_raw_psk_serves_wpa2_alone_test() ->
    Raw = binary:copy(<<"0f">>, ?ERX_WPA_PMK_SIZE),
    ?assertEqual({ok, {set, #{ssid => <<"home">>, pmk => binary:decode_hex(Raw), sae => none}}},
                 erx_wpa_secret:set(<<"home">>, Raw, none)).

set_request_of_an_sae_password_test_() ->
    {ok, Pmk} = erx_wpa_secret:pmk(<<"made-up phrase">>, <<"home">>),
    {ok, {U1, U2}} = erx_wpa_secret:sae(<<"sae word">>, <<"home">>, <<"me">>),
    Sae = #{u1 => U1, u2 => U2, identifier => <<"me">>},
    [?_assertEqual({ok, {set, #{ssid => <<"home">>, pmk => Pmk, sae => Sae}}},
                   erx_wpa_secret:set(<<"home">>, <<"made-up phrase">>, {<<"sae word">>, <<"me">>})),
     ?_assertEqual({ok, {set, #{ssid => <<"home">>, pmk => none, sae => Sae}}},
                   erx_wpa_secret:set(<<"home">>, <<>>, {<<"sae word">>, <<"me">>}))].

set_request_refusals_test_() ->
    [?_assertEqual({error, passphrase}, erx_wpa_secret:set(<<"home">>, <<>>, none)),
     ?_assertEqual({error, passphrase}, erx_wpa_secret:set(<<"home">>, <<"short">>, none)),
     ?_assertEqual({error, passphrase}, erx_wpa_secret:set(<<"home">>, <<"short">>, {<<"p">>, none})),
     ?_assertEqual({error, password}, erx_wpa_secret:set(<<"home">>, <<>>, {<<>>, none})),
     ?_assertEqual({error, identifier}, erx_wpa_secret:set(<<"home">>, <<>>, {<<"p">>, <<>>})),
     ?_assertEqual({error, ssid}, erx_wpa_secret:set(<<>>, <<"made-up phrase">>, none))].

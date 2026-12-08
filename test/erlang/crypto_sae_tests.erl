%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% crypto's SAE functions, sae_pt/3, sae_commit/5 and sae_key/5, through the Erlang API
%% (docs/design-wifi.md, "OTP's crypto: SAE's arithmetic", and Verification's crypto
%% bullet): RFC 9380 J.1.1's P-256 vectors for the map; IEEE 802.11-2020 Annex J.10's
%% hash-to-element, commit and key vectors as erx_sae_tests carries them; two parties
%% agreeing on K, and K agreeing with erx_sae_peer's arithmetic on Erlang integers;
%% `retry`, `infinity` and every `badarg` the design names. Runs only on a crypto built
%% from the tree (test/host/crypto_sae_nif_test.rb).
-module(crypto_sae_tests).

-include_lib("eunit/include/eunit.hrl").

-define(C, secp256r1).

hex(Text) -> binary:decode_hex(Text).

order() -> binary:decode_unsigned(element(4, crypto:ec_curve(?C))).

prime() -> {prime_field, P} = element(1, crypto:ec_curve(?C)), binary:decode_unsigned(P).

%% A field element or hashed value as the 48 bytes sae_pt/3 takes.
hashed(N) -> <<N:384>>.

point({X, Y}) -> <<4, X:256, Y:256>>.

%% ---- RFC 9380 J.1.1: u[0], u[1] and P = Q0 + Q1 ----

-define(RFC_9380, [{<<"ad5342c66a6dd0ff080df1da0ea1c04b96e0330dd89406465eeba11582515009">>,
                    <<"8c0f1d43204bd6f6ea70ae8013070a1518b43873bcd850aafa0a9e220e2eea5a">>,
                    <<"2c15230b26dbc6fc9a37051158c95b79656e17a1a920b11394ca91c44247d3e4">>,
                    <<"8a7a74985cc5c776cdfe4b1f19884970453912e9d31528c060be9ab5c43e8415">>},
                   {<<"afe47f2ea2b10465cc26ac403194dfb68b7f5ee865cda61e9f3e07a537220af1">>,
                    <<"379a27833b0bfe6f7bdca08e1e83c760bf9a338ab335542704edcd69ce9e46e0">>,
                    <<"0bb8b87485551aa43ed54f009230450b492fead5f1cc91658775dac4a3388a0f">>,
                    <<"5c41b3d0731a27a7b14bc0bf0ccded2d8751f83493404c84a88e71ffd424212e">>}]).

%% Each hashed value is reduced modulo p before the map, so u + p maps as u.
rfc_9380_pt_test() ->
    [begin
         [U0, U1] = [binary:decode_unsigned(hex(U)) || U <- [U0Hex, U1Hex]],
         P = <<4, (hex(Px))/binary, (hex(Py))/binary>>,
         ?assertEqual(P, crypto:sae_pt(?C, hashed(U0), hashed(U1))),
         ?assertEqual(P, crypto:sae_pt(?C, hashed(U0 + prime()), hashed(U1)))
     end || {U0Hex, U1Hex, Px, Py} <- ?RFC_9380].

%% ---- Annex J.10 ----

-define(SSID, <<"byteme">>).
-define(PASSWORD, <<"mekmitasdigoat">>).
-define(LOCAL_RAND, hex(<<"992465fd3daa3c60aa6565b7f62a2a7f2e12dd12f198faf4fbed89d7ff1ace94">>)).
-define(LOCAL_MASK, hex(<<"9507a90f777a044d6a0830b91ea3d5dd70bece44e1acffb86983b5e1bf9fb322">>)).
-define(LOCAL_SCALAR, hex(<<"2e2c0f0db52440ad146d967114ce005ce1eab0aa2c2e5c2871b774f6c2575c65">>)).
-define(LOCAL_ELEMENT, hex(<<"04d5ad9e00829707aa36ba8b859738fc961d08243505f47c035376d7ac4bc8d7b9"
                             "5083bf43827d0fc31ed778dd3671fd21a46d1091d64b6f9a1e1272621325dbe1">>)).
-define(PEER_SCALAR, hex(<<"591b96f3397fb945100848e7b550543b6720d88337ee93fc49fd6df7e08b5223">>)).
-define(PEER_ELEMENT, hex(<<"04e71b9bb048d3873f20556953a96c91536fd8ee6ca9b4a68a148b056a909be03e"
                            "83ae208f60f8ef5537858074db06687032399862999b511e0a1552a5fea317c2">>)).
-define(KCK, hex(<<"1e733f6d9bd53256287304338831b09a39406d121017073a5c30db36f36cb81a">>)).
-define(PMK, hex(<<"4e4dfab1a2dd8ac1a91790f953faaa452ae5c6873ab75b63605ba663f8a7fe59">>)).

%% PT from the hashed values of SSID, password and identifier, then PWE, val times PT,
%% between two addresses.
h2e_pwe_vector_test() ->
    {U1, U2} = erx_sae_peer:hashed_values(?SSID, ?PASSWORD, <<"psk4internet">>),
    Val = erx_sae_peer:val(hex(<<"00095b66ec1e">>), hex(<<"000b6bd90246">>)),
    {Pwe, _, _} = crypto:sae_commit(?C, crypto:sae_pt(?C, U1, U2), <<Val:256>>, ?LOCAL_RAND, ?LOCAL_MASK),
    ?assertEqual(hex(<<"04c93049b9e64000f848201649e999f2b5c22dea69b5632c9df4d633b8aa1f6c1e"
                       "73634e94b53d82e7383a8d258199d9dc1a5ee8269d060382ccbf33e614ff59a0">>), Pwe).

%% The commit and key vector is hunting-and-pecking's, whose PWE it does not state:
%% PWE is recovered from the element and mask and given as PT with a val of 1.
vector_pwe() ->
    Mask = binary:decode_unsigned(?LOCAL_MASK),
    <<4, Element:64/binary>> = ?LOCAL_ELEMENT,
    point(erx_sae_peer:mul(erx_sae_peer:scalar_inverse(Mask), erx_sae_peer:neg(erx_sae_peer:point(Element)))).

commit_vector_test() ->
    Pwe = vector_pwe(),
    ?assertEqual({Pwe, ?LOCAL_SCALAR, ?LOCAL_ELEMENT}, crypto:sae_commit(?C, Pwe, <<1:256>>, ?LOCAL_RAND, ?LOCAL_MASK)).

key_vector_test() ->
    K = crypto:sae_key(?C, vector_pwe(), ?LOCAL_RAND, ?PEER_SCALAR, ?PEER_ELEMENT),
    [Own, Peer] = [binary:decode_unsigned(S) || S <- [?LOCAL_SCALAR, ?PEER_SCALAR]],
    ?assertEqual({?KCK, ?PMK}, erx_sae_peer:kck_pmk(K, Own, Peer, <<>>)).

%% ---- Two parties ----

%% Each party's commit from the same PT and its own pair, then K from the other's
%% commit: both K agree, and agree with the arithmetic on integers.
two_parties_agree_on_k_test() ->
    {U1, U2} = erx_sae_peer:hashed_values(?SSID, ?PASSWORD, <<>>),
    Pt = crypto:sae_pt(?C, U1, U2),
    ?assertEqual(Pt, point(erx_sae_peer:pt(U1, U2))),
    Val = <<(erx_sae_peer:val(<<1, 2, 3, 4, 5, 6>>, <<6, 5, 4, 3, 2, 1>>)):256>>,
    [RandA, MaskA, RandB, MaskB] = [crypto:strong_rand_bytes(32) || _ <- lists:seq(1, 4)],
    {Pwe, ScalarA, ElementA} = crypto:sae_commit(?C, Pt, Val, RandA, MaskA),
    {Pwe, ScalarB, ElementB} = crypto:sae_commit(?C, Pt, Val, RandB, MaskB),
    K = crypto:sae_key(?C, Pwe, RandA, ScalarB, ElementB),
    ?assertEqual(K, crypto:sae_key(?C, Pwe, RandB, ScalarA, ElementA)),
    %% K's x-coordinate on integers: RandA x (ScalarB x PWE + ElementB).
    <<4, PweXY:64/binary>> = Pwe,
    <<4, ElementBXY:64/binary>> = ElementB,
    Sum = erx_sae_peer:add(erx_sae_peer:mul(binary:decode_unsigned(ScalarB), erx_sae_peer:point(PweXY)),
                           erx_sae_peer:point(ElementBXY)),
    {Kx, _} = erx_sae_peer:mul(binary:decode_unsigned(RandA), Sum),
    ?assertEqual(<<Kx:256>>, K).

%% ---- retry, infinity ----

%% rand or mask outside 2 to r - 1, or a scalar (rand + mask) mod r below 2.
retry_test() ->
    {Pt, Val} = pt_and_val(),
    R = order(),
    Good = <<12345:256>>,
    [?assertEqual(retry, crypto:sae_commit(?C, Pt, Val, Rand, Mask))
     || {Rand, Mask} <- [{<<0:256>>, Good}, {<<1:256>>, Good}, {<<R:256>>, Good}, {<<(bnot 0):256>>, Good},
                         {Good, <<0:256>>}, {Good, <<1:256>>}, {Good, <<R:256>>},
                         {<<(R - 2):256>>, <<2:256>>}, {<<(R - 2):256>>, <<3:256>>}]],
    ?assertMatch({_, <<2:256>>, _}, crypto:sae_commit(?C, Pt, Val, <<(R - 2):256>>, <<4:256>>)).

%% The peer's element cancels its scalar times PWE: K is the point at infinity.
infinity_test() ->
    {Pt, Val} = pt_and_val(),
    {Pwe, _, Element} = crypto:sae_commit(?C, Pt, Val, <<7:256>>, <<11:256>>),
    ?assertEqual(infinity, crypto:sae_key(?C, Pwe, <<5:256>>, <<11:256>>, Element)).

pt_and_val() ->
    {U1, U2} = erx_sae_peer:hashed_values(?SSID, ?PASSWORD, <<>>),
    {crypto:sae_pt(?C, U1, U2), <<1000:256>>}.

%% ---- badarg ----

badarg_pt_test() ->
    U = hashed(5),
    P = prime(),
    [?assertError(badarg, crypto:sae_pt(Curve, U1, U2))
     || {Curve, U1, U2} <- [{secp384r1, U, U}, {x25519, U, U}, {"secp256r1", U, U},
                            {?C, <<5:376>>, U}, {?C, U, <<5:392>>}, {?C, <<>>, U}, {?C, [U], U}, {?C, U, 5},
                            %% u and p - u map to a point and its negation, which cancel.
                            {?C, U, hashed(P - 5)}]].

badarg_commit_test() ->
    {Pt, Val} = pt_and_val(),
    R = order(),
    Rand = <<7:256>>,
    Mask = <<11:256>>,
    <<4, X:256, Y:256>> = Pt,
    OffCurve = <<4, X:256, (Y bxor 1):256>>,
    Compressed = <<(2 + (Y band 1)), X:256>>,
    [?assertError(badarg, crypto:sae_commit(Curve, P, V, Rand, Mask))
     || {Curve, P, V} <- [{secp384r1, Pt, Val}, {?C, OffCurve, Val}, {?C, Compressed, Val}, {?C, <<X:256, Y:256>>, Val},
                          {?C, <<4, 0:512>>, Val}, {?C, <<0>>, Val}, {?C, Pt, <<0:256>>}, {?C, Pt, <<R:256>>},
                          {?C, Pt, <<1:248>>}, {?C, Pt, <<1:264>>}, {?C, Pt, 1000}]],
    [?assertError(badarg, crypto:sae_commit(?C, Pt, Val, Ra, Ma))
     || {Ra, Ma} <- [{<<7:248>>, Mask}, {Rand, <<11:264>>}, {Rand, undefined}]].

badarg_key_test() ->
    {Pt, Val} = pt_and_val(),
    R = order(),
    {Pwe, Scalar, Element} = crypto:sae_commit(?C, Pt, Val, <<7:256>>, <<11:256>>),
    <<4, X:256, Y:256>> = Element,
    Rand = <<5:256>>,
    [?assertError(badarg, crypto:sae_key(Curve, P, Ra, S, E))
     || {Curve, P, Ra, S, E} <- [{secp384r1, Pwe, Rand, Scalar, Element},
                                 {?C, Pwe, <<1:256>>, Scalar, Element}, {?C, Pwe, <<R:256>>, Scalar, Element},
                                 {?C, Pwe, Rand, <<1:256>>, Element}, {?C, Pwe, Rand, <<R:256>>, Element},
                                 {?C, Pwe, Rand, <<5:248>>, Element}, {?C, Pwe, Rand, Scalar, <<4, X:256, (Y + 1):256>>},
                                 {?C, Pwe, Rand, Scalar, <<X:256, Y:256>>}, {?C, <<4, 0:512>>, Rand, Scalar, Element}]].

%% ---- no argument in an exception ----

%% Every argument but the curve may be a secret (the hashed values, PT, PWE, Rand and
%% Mask), so no exception of the three functions carries one: its stack trace names
%% each function by its arity alone. The peer's element off the curve is the case the
%% key holder meets.
no_argument_in_an_exception_test() ->
    {Pt, Val} = pt_and_val(),
    {Pwe, Scalar, _} = crypto:sae_commit(?C, Pt, Val, <<7:256>>, <<11:256>>),
    <<4, X:256, Y:256>> = Pt,
    OffCurve = <<4, X:256, (Y bxor 1):256>>,
    Rand = <<5:256>>,
    Mask = <<6:256>>,
    U = hashed(5),
    Calls = [{[U], fun() -> crypto:sae_pt(secp384r1, U, U) end},
             {[Pt, Rand, Mask], fun() -> crypto:sae_commit(?C, Pt, <<0:256>>, Rand, Mask) end},
             {[Pwe, Rand], fun() -> crypto:sae_key(?C, Pwe, Rand, Scalar, OffCurve) end}],
    [?assertEqual([], [Secret || Secret <- Secrets, carries(badarg_stack(Call), Secret)])
     || {Secrets, Call} <- Calls].

badarg_stack(Call) ->
    try Call() of
        Answer -> error({no_exception, Answer})
    catch
        error:badarg:Stack -> Stack
    end.

carries(Term, Secret) -> binary:match(term_to_binary(Term), Secret) =/= nomatch.

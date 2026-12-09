%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_wpa_arith).

-moduledoc """
The key holder's arithmetic (docs/design-wifi.md, "Where the holder runs" and "SAE and
protected management frames"): the one module that derives a key from a network's
secret, and erx_wpa_holder its one caller (WF5). The PTK is erx_wpa_kdf's, from an
entry's PMK or the PMK an SAE exchange agreed; SAE's PT, commit and K are the three
functions of OTP's `crypto` ("OTP's crypto: SAE's arithmetic"), group 19 alone, and
SAE's KCK and PMK the KDF over HMAC-SHA256 from K.

Every function is pure and keeps nothing: what it is given and what it answers are the
holder's secrets, which the holder's process holds. No secret becomes an Erlang
integer: only val, from the two public addresses, and the sum of the two public
scalars are computed here. crypto raises its SAE functions' `badarg` with no arguments,
and each is caught here unbound and answered as an atom, so no secret reaches an error
term from here.
""".

-include("generated/erx_abi.hrl").

-export([ptk/6, pt/2, commit/5, keys/6, kck_pmk/4]).

-define(CURVE, secp256r1).
%% SEC 1's tag of an uncompressed point, which the station's element, its two
%% coordinates alone, goes without.
-define(UNCOMPRESSED, 4).

-doc """
The PTK of a network from a PMK, between the authenticator's address Aa and the
station's Spa, from the ANonce and the SNonce: PSK's and PSK-SHA256's from the entry's
PMK, SAE's from its exchange's.
""".
-spec ptk(psk | psk_sha256 | sae, <<_:256>>, <<_:48>>, <<_:48>>, <<_:256>>, <<_:256>>) -> erx_wpa_kdf:ptk().
ptk(Akm, Pmk, Aa, Spa, ANonce, SNonce) ->
    erx_wpa_kdf:ptk(erx_abi_enums:value(ieee80211_akm, Akm), Pmk, Aa, Spa, ANonce, SNonce).

-doc """
PT of the password's two hashed values, `{ok, Pt}`, or `badarg` when crypto refuses
them: values whose images cancel.
""".
-spec pt(<<_:384>>, <<_:384>>) -> {ok, <<_:520>>} | badarg.
pt(U1, U2) ->
    try crypto:sae_pt(?CURVE, U1, U2) of
        Pt -> {ok, Pt}
    catch
        error:badarg -> badarg
    end.

-doc """
The station's commit between its address Spa and the BSS's Aa, from PT and one draw
of `rand` and `mask`: PWE, val times PT, with val from the two addresses; the scalar;
and the element, its two coordinates. `retry` when `rand` or `mask` is outside 2 to
r - 1 or the scalar below 2, for the holder to draw again; `badarg` when crypto
refuses PT, which a holder that made it never meets.
""".
-spec commit(<<_:520>>, <<_:48>>, <<_:48>>, <<_:256>>, <<_:256>>) ->
          {<<_:520>>, <<_:256>>, <<_:512>>} | retry | badarg.
commit(Pt, Spa, Aa, Rand, Mask) ->
    try crypto:sae_commit(?CURVE, Pt, val(Spa, Aa), Rand, Mask) of
        retry -> retry;
        {Pwe, Scalar, Element} -> {Pwe, Scalar, binary:part(Element, 1, 2 * ?ERX_SAE_SCALAR_SIZE)}
    catch
        error:badarg -> badarg
    end.

%% val from the two addresses, the larger first: HMAC-SHA256 under a key of zeros,
%% reduced to 1 to r - 1 (sae.c, sae_derive_pwe_from_pt_ecc, lines 1158 onward). Both
%% addresses are public, so val may be an Erlang integer.
val(Addr1, Addr2) ->
    [Min, Max] = lists:sort([Addr1, Addr2]),
    Hash = binary:decode_unsigned(crypto:mac(hmac, sha256, <<0:(8 * ?ERX_SAE_SCALAR_SIZE)>>, [Max, Min])),
    <<(Hash rem (order() - 1) + 1):(8 * ?ERX_SAE_SCALAR_SIZE)>>.

-doc """
The KCK and the PMK of an exchange (sae.c, sae_derive_keys, lines 1539-1680): K is
`rand` times the sum of the peer's scalar times PWE and the peer's element; keyseed is
HMAC-SHA256 of K's x-coordinate salted with the peer's Rejected Groups list, or with
zeros when it is empty, since the station's own list is always empty; and the KCK and
the PMK are the KDF of keyseed over the sum of the two scalars modulo r.
`bad_element` when the peer's element is off the curve, its scalar out of range, or K
the point at infinity.
""".
-spec keys(<<_:520>>, <<_:256>>, <<_:256>>, <<_:256>>, <<_:512>>, binary()) ->
          {ok, <<_:256>>, <<_:256>>} | bad_element.
keys(Pwe, Rand, OwnScalar, PeerScalar, PeerElement, Rejected) ->
    try crypto:sae_key(?CURVE, Pwe, Rand, PeerScalar, <<?UNCOMPRESSED, PeerElement/binary>>) of
        infinity -> bad_element;
        K -> kck_pmk(K, OwnScalar, PeerScalar, Rejected)
    catch
        error:badarg -> bad_element
    end.

-doc """
keys/6's last step, from K's x-coordinate on: keyseed, then the KCK and the PMK. It
needs no secret arithmetic but HMAC, so the hostapd differential test holds it to the
recorded K, keyseed, KCK and PMK on an OTP without crypto's SAE functions.
""".
-spec kck_pmk(<<_:256>>, <<_:256>>, <<_:256>>, binary()) -> {ok, <<_:256>>, <<_:256>>}.
kck_pmk(K, <<Own:256>>, <<Peer:256>>, Rejected) ->
    Salt = case Rejected of
               <<>> -> <<0:(8 * ?ERX_SAE_SCALAR_SIZE)>>;
               _ -> Rejected
           end,
    Keyseed = crypto:mac(hmac, sha256, Salt, K),
    Context = <<((Own + Peer) rem order()):(8 * ?ERX_SAE_SCALAR_SIZE)>>,
    <<Kck:?ERX_SAE_KCK_SIZE/binary, Pmk:?ERX_WPA_PMK_SIZE/binary>> =
        erx_wpa_kdf:kdf_sha256(Keyseed, <<"SAE KCK and PMK">>, Context, 8 * (?ERX_SAE_KCK_SIZE + ?ERX_WPA_PMK_SIZE)),
    {ok, Kck, Pmk}.

%% r, the order of P-256's group.
order() -> binary:decode_unsigned(element(4, crypto:ec_curve(?CURVE))).

%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_wpa_secret).

-moduledoc """
`wlankey`'s derivation (docs/design-wifi.md, "Credentials"): the PMK a network's
passphrase gives, and SAE's two hashed values of its password, computed in the
administrator's session that typed it, so the passphrase and the password never
leave that session and the key holder receives the PMK and the hashed values alone.
It is a module of erx_wifi_client, the library every session ships, since `wlankey`
runs in root's session and the WiFi stack does not.

What was typed is either a passphrase of wpa_passphrase_min to wpa_passphrase_max
printable ASCII characters, whose PMK is PBKDF2-HMAC-SHA1 salted with the SSID over
wpa_psk_iterations rounds, wpa_pmk_size bytes (IEEE 802.11-2020, J.4.1), or exactly
twice wpa_pmk_size hexadecimal digits, a raw PSK, which is the PMK itself. SAE's
password, the passphrase or a password of its own of 1 to sae_password_max bytes,
gives two values of sae_hashed_value_size bytes by HKDF over HMAC-SHA256: pwd-seed is
HKDF-Extract salted with the SSID over the password and its identifier, and each value
HKDF-Expand of it under its label (sae.c, sae_derive_pt_ecc, lines 874-1052), from
which the holder makes PT. This
module is the only caller of `crypto:pbkdf2_hmac/5` (chokepoint
`wpa-passphrase-in-the-secret`).

The functions are pure and total: a refusal is an atom that names the rule, never a
crash, and a failure of crypto's call, whose stack trace would carry its arguments,
is caught unbound and answered `derivation`, so no secret
reaches an error term, a stack trace or a crash report from here.
""".

-include("generated/erx_abi.hrl").

-export([pmk/2, sae/3, set/3]).

-define(HEX_DIGITS, (2 * ?ERX_WPA_PMK_SIZE)).

-doc """
The PMK of the secret typed for the network Ssid: `{ok, Pmk}`; `{error, passphrase}`
when the secret is neither a passphrase nor a raw PSK; `{error, ssid}` when the SSID
is not 1 to ieee80211_ssid_max bytes; `{error, derivation}` when crypto fails.
""".
-spec pmk(binary(), binary()) -> {ok, <<_:256>>} | {error, passphrase | ssid | derivation}.
pmk(Secret, Ssid) when is_binary(Secret), is_binary(Ssid) ->
    case {form(Secret), byte_size(Ssid)} of
        {_, SsidSize} when SsidSize < 1; SsidSize > ?ERX_IEEE80211_SSID_MAX ->
            {error, ssid};
        {passphrase, _} ->
            derived(Secret, Ssid);
        {raw, _} ->
            {ok, binary:decode_hex(Secret)};
        {none, _} ->
            {error, passphrase}
    end;
pmk(_Secret, _Ssid) ->
    {error, passphrase}.

-doc """
SAE's two hashed values of Password, with its identifier Id or none, for the network
Ssid: `{ok, {U1, U2}}`; `{error, password}` when the password is not 1 to
sae_password_max bytes; `{error, identifier}` when the identifier is not 1 to
sae_password_identifier_max bytes; `{error, ssid}` as pmk/2 refuses one; `{error,
derivation}` when crypto fails.
""".
-spec sae(binary(), binary(), binary() | none) ->
          {ok, {<<_:384>>, <<_:384>>}} | {error, password | identifier | ssid | derivation}.
sae(Password, _Ssid, _Id)
  when not is_binary(Password); byte_size(Password) < 1; byte_size(Password) > ?ERX_SAE_PASSWORD_MAX ->
    {error, password};
sae(_Password, _Ssid, Id)
  when Id =/= none, not is_binary(Id) orelse byte_size(Id) < 1 orelse byte_size(Id) > ?ERX_SAE_PASSWORD_IDENTIFIER_MAX ->
    {error, identifier};
sae(_Password, Ssid, _Id) when not is_binary(Ssid); byte_size(Ssid) < 1; byte_size(Ssid) > ?ERX_IEEE80211_SSID_MAX ->
    {error, ssid};
sae(Password, Ssid, Id) ->
    try
        Seed = crypto:mac(hmac, sha256, Ssid, [Password, case Id of none -> <<>>; _ -> Id end]),
        {ok, {expanded(Seed, <<"SAE Hash to Element u1 P1">>), expanded(Seed, <<"SAE Hash to Element u2 P2">>)}}
    catch
        _:_ -> {error, derivation}
    end.

-doc """
`wlankey set`'s request to the key holder's `set` for the network Ssid, from what was
typed: Passphrase, a passphrase or a raw PSK, or empty when an SAE password alone is
given; and Sae, `none` or the SAE password and its identifier. A passphrase serves WPA2
and WPA3 alike, so with no SAE password it gives the PMK and the hashed values of
itself with no identifier; a raw PSK gives the PMK alone; an SAE password gives the
hashed values of itself and its identifier. Answers `{ok, {set, Secrets}}`, or the
refusal of pmk/2, then of sae/3, which an empty passphrase with no SAE password is
among: `{error, passphrase}`.
""".
-spec set(binary(), binary(), none | {binary(), none | binary()}) ->
          {ok, erx_wpa_holder:admin_operation()}
        | {error, passphrase | password | identifier | ssid | derivation}.
set(Ssid, <<>>, {Password, Id}) ->
    secrets(Ssid, {ok, none}, sae(Password, Ssid, Id), Id);
set(Ssid, Passphrase, {Password, Id}) ->
    secrets(Ssid, pmk(Passphrase, Ssid), sae(Password, Ssid, Id), Id);
set(Ssid, Passphrase, none) ->
    Sae = case form(Passphrase) of
              passphrase -> sae(Passphrase, Ssid, none);
              _RawOrNone -> none
          end,
    secrets(Ssid, pmk(Passphrase, Ssid), Sae, none).

%% The holder's set of the two derivations, or the first one's refusal.
secrets(_Ssid, {error, _} = Refused, _Sae, _Id) ->
    Refused;
secrets(_Ssid, _Pmk, {error, _} = Refused, _Id) ->
    Refused;
secrets(Ssid, {ok, Pmk}, none, _Id) ->
    {ok, {set, #{ssid => Ssid, pmk => Pmk, sae => none}}};
secrets(Ssid, {ok, Pmk}, {ok, {U1, U2}}, Id) ->
    {ok, {set, #{ssid => Ssid, pmk => Pmk, sae => #{u1 => U1, u2 => U2, identifier => Id}}}}.

%% HKDF-Expand of Prk under Info to sae_hashed_value_size bytes, two blocks of SHA-256.
expanded(Prk, Info) ->
    T1 = crypto:mac(hmac, sha256, Prk, [Info, 1]),
    T2 = crypto:mac(hmac, sha256, Prk, [T1, Info, 2]),
    <<Value:?ERX_SAE_HASHED_VALUE_SIZE/binary, _/binary>> = <<T1/binary, T2/binary>>,
    Value.

%% The PBKDF2 of a passphrase. The exception is dropped and its stack trace, whose
%% frame names the call's arguments, is never bound.
derived(Passphrase, Ssid) ->
    try crypto:pbkdf2_hmac(sha, Passphrase, Ssid, ?ERX_WPA_PSK_ITERATIONS, ?ERX_WPA_PMK_SIZE) of
        Pmk -> {ok, Pmk}
    catch
        _:_ -> {error, derivation}
    end.

%% Which of the two forms Secret has, or none: a raw PSK is all hexadecimal digits,
%% a passphrase all printable characters, each of its own lengths. The bytes are
%% walked in place, so no list copy of the passphrase is made.
form(Secret) when byte_size(Secret) =:= ?HEX_DIGITS ->
    all(fun hex/1, Secret, raw);
form(Secret) when byte_size(Secret) >= ?ERX_WPA_PASSPHRASE_MIN, byte_size(Secret) =< ?ERX_WPA_PASSPHRASE_MAX ->
    all(fun printable/1, Secret, passphrase);
form(_Secret) ->
    none.

all(Pred, <<C, Rest/binary>>, Form) ->
    case Pred(C) of
        true -> all(Pred, Rest, Form);
        false -> none
    end;
all(_Pred, <<>>, Form) ->
    Form.

printable(C) -> C >= $\s andalso C =< $~.

hex(C) -> (C >= $0 andalso C =< $9) orelse (C >= $a andalso C =< $f) orelse (C >= $A andalso C =< $F).

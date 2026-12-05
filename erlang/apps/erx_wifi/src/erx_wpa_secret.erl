%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_wpa_secret).

-moduledoc """
`wlankey`'s derivation (docs/design-wifi.md, "Credentials"): the PMK a network's
passphrase gives, computed in the administrator's session that typed it, so the
passphrase never leaves that session and the key holder receives the PMK alone.

What was typed is either a passphrase of wpa_passphrase_min to wpa_passphrase_max
printable ASCII characters, whose PMK is PBKDF2-HMAC-SHA1 salted with the SSID over
wpa_psk_iterations rounds, wpa_pmk_size bytes (IEEE 802.11-2020, J.4.1), or exactly
twice wpa_pmk_size hexadecimal digits, a raw PSK, which is the PMK itself. This
module is the only caller of `crypto:pbkdf2_hmac/5` (chokepoint
`wpa-passphrase-in-the-secret`).

The function is pure and total: a refusal is an atom that names the rule, never a
crash, and a failure of crypto's call, whose stack trace would carry its arguments,
is caught unbound and answered `derivation`, so neither the passphrase nor the PMK
reaches an error term, a stack trace or a crash report from here.
""".

-include("generated/erx_abi.hrl").

-export([pmk/2]).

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

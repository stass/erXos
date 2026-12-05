%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_wpa_arith).

-moduledoc """
The key holder's arithmetic (docs/design-wifi.md, "Where the holder runs"): the one
module that derives a key from a network's secret, and erx_wpa_holder its one caller
(WF5). Its PSK part is the PTK, by erx_wpa_kdf, from an entry's PMK; SAE's PT, commit
and key, over OTP's `crypto`, join it with the holder's SAE half.

Every function is pure and keeps nothing: what it is given and what it answers are the
holder's secrets, which the holder's process holds.
""".

-export([ptk/6]).

-doc """
The PTK of a PSK or PSK-SHA256 network from its PMK, between the authenticator's
address Aa and the station's Spa, from the ANonce and the SNonce.
""".
-spec ptk(psk | psk_sha256, <<_:256>>, <<_:48>>, <<_:48>>, <<_:256>>, <<_:256>>) -> erx_wpa_kdf:ptk().
ptk(Akm, Pmk, Aa, Spa, ANonce, SNonce) ->
    erx_wpa_kdf:ptk(erx_abi_enums:value(ieee80211_akm, Akm), Pmk, Aa, Spa, ANonce, SNonce).

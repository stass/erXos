%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_wifi_keys).

-moduledoc """
The station's side of the key holder's `wpa_key` facet (docs/design-wifi.md,
"Credentials"): the one module through which the station reaches the holder. The
join machine never derives a key: it returns a request made here as an action, and
the station's process performs it as a call and hands the answer back to the join
machine before any other event ("Concurrency and ordering").

Every request has a fixed shape, an SSID of 1 to 32 bytes, addresses of 6 bytes,
nonces of 32 and one of three AKMs, so a request of any other shape is refused
here, where it is made, and the holder checks lengths and parses nothing.

names/0, mark/1 and ask/1 are the three calls the station's process makes, to the
development build's holder, erx_wifi_keys_dev, whose `wpa_key` entry this module alone
calls ("Where the holder runs"). Each answers within the holder call's deadline: a
holder that is not running answers `unavailable`, and one that does not answer in time
`timeout` to names/0, which `ctl names` tells apart, and to mark/1, and `unavailable`
to ask/1,
since the join machine takes the two alike ("Concurrency and ordering"). What they
carry back is what the facet gives the station: the names, which never hold a key,
and a request's answer. The requests and answers are the facet's protocol, which
erx_wpa_holder declares.
""".

-include("generated/erx_abi.hrl").

-export([names/0, mark/1, ask/1, sae_commit/3, sae_key/4, ptk/6]).

-type akm() :: erx_abi_enums:ieee80211_akm().
-type request() :: erx_wpa_holder:key_operation().

-define(ADDRESS, 6).

-doc """
The holder's names, keyed by SSID, each entry whether it has a PSK, whether it has an
SAE secret and that secret's identifier, and its mark; `unavailable` while the holder
is not running, and `timeout` while it does not answer by its deadline ("The names").
""".
-spec names() -> erx_wifi_sta:names().
names() ->
    listed(erx_wifi_keys_dev:request(names)).

-doc """
The holder's mark of SSID as SAE-only ("The SAE-only mark"), the one change the
station's facet makes, and one that only narrows: the holder's names as names/0 gives
them, SSID's mark `pending` until written and `kept` once; `{error, no_entry}` when the
holder has no entry for SSID; `unavailable` and `timeout` as for names/0.
""".
-spec mark(binary()) -> erx_wifi_sta:names() | {error, no_entry}.
mark(Ssid) when byte_size(Ssid) >= 1, byte_size(Ssid) =< ?ERX_IEEE80211_SSID_MAX ->
    listed(erx_wifi_keys_dev:request({mark, Ssid})).

%% A holder's answer that lists its names, keyed by SSID; or why it lists none.
listed({ok, Entries}) -> {ok, #{Ssid => maps:remove(ssid, Entry) || #{ssid := Ssid} = Entry <- Entries}};
listed({error, no_entry} = NoEntry) -> NoEntry;
listed({error, unavailable}) -> unavailable;
listed(timeout) -> timeout.

-doc "The holder's answer to Request, one this module made; its deadline is `unavailable`.".
-spec ask(request()) -> erx_wpa_holder:answer().
ask(Request) ->
    case erx_wifi_keys_dev:request(Request) of
        timeout -> {error, unavailable};
        Answer -> Answer
    end.

-doc """
The request for SAE's commit under SSID's PT between the station's address Spa and
the BSS's Aa: the holder draws `rand` and `mask`, keeps the exchange, and answers the
scalar and element.
""".
-spec sae_commit(binary(), <<_:48>>, <<_:48>>) -> request().
sae_commit(Ssid, Spa, Aa)
  when byte_size(Ssid) >= 1, byte_size(Ssid) =< ?ERX_IEEE80211_SSID_MAX,
       byte_size(Spa) =:= ?ADDRESS, byte_size(Aa) =:= ?ADDRESS ->
    {sae_commit, #{ssid => Ssid, spa => Spa, aa => Aa}}.

-doc """
The request for the KCK of SSID's exchange in progress from the peer's commit: its
scalar, its element and its Rejected Groups list, empty when its commit carried none.
""".
-spec sae_key(binary(), <<_:256>>, <<_:512>>, binary()) -> request().
sae_key(Ssid, Scalar, Element, Rejected)
  when byte_size(Ssid) >= 1, byte_size(Ssid) =< ?ERX_IEEE80211_SSID_MAX,
       byte_size(Scalar) =:= ?ERX_SAE_SCALAR_SIZE, byte_size(Element) =:= 2 * ?ERX_SAE_SCALAR_SIZE,
       byte_size(Rejected) rem 2 =:= 0, byte_size(Rejected) =< ?ERX_SAE_REJECTED_GROUPS_MAX ->
    {sae_key, #{ssid => Ssid, scalar => Scalar, element => Element, rejected => Rejected}}.

-doc """
The request for the PTK of SSID's secret under AKM, between the authenticator's
address Aa and the station's Spa, from the access point's ANonce and the station's
SNonce.
""".
-spec ptk(binary(), akm(), <<_:48>>, <<_:48>>, <<_:256>>, <<_:256>>) -> request().
ptk(Ssid, Akm, Aa, Spa, ANonce, SNonce)
  when byte_size(Ssid) >= 1, byte_size(Ssid) =< ?ERX_IEEE80211_SSID_MAX,
       (Akm =:= psk orelse Akm =:= psk_sha256 orelse Akm =:= sae),
       byte_size(Aa) =:= ?ADDRESS, byte_size(Spa) =:= ?ADDRESS,
       byte_size(ANonce) =:= ?ERX_WPA_NONCE_SIZE, byte_size(SNonce) =:= ?ERX_WPA_NONCE_SIZE ->
    {ptk, #{ssid => Ssid, akm => Akm, aa => Aa, spa => Spa, anonce => ANonce, snonce => SNonce}}.

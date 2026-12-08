%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_bwfm_rsn).
-moduledoc """
The chip side of a protected join (docs/design-wifi.md, "The seam to the station"):
what erx_bwfm_mlme sends the firmware for a `connect`'s security, for `set_keys` and
for `delete_keys`, and its reader of what the association request carried, the
`Sent` of `connect_confirm`. Pure functions of the seam's records to the firmware's
variables and back, in the layouts of abi/formats/bwfm.txt.

* settings/3: the security variables of a connect, each set in turn before `join`:
  for a protected join the station's RSN element as `wpaie`, then `wpa_auth`,
  `wsec`, `auth` and `mfp`, in OpenBSD's order (bwfm.c:2005, 2030-2040), `wpaie`
  first as brcmfmac also sets it (cfg80211.c:2491, 2520-2539). An open join sets
  `wpaie` empty, as brcmfmac does for every connect without an RSN element
  (cfg80211.c:2470-2491), so no element of an earlier join lingers, and the four
  to zero. Of the elements only the RSN element
  goes to the firmware: brcmfmac hands it the association request's other elements
  as vendor elements alone (cfg80211.c:2494, 4908), and a PSK join's station has no
  other; SAE's RSNXE is W5's. An SAE join sets `wpa_auth` to WPA3-SAE and `auth` to
  SAE's algorithm, 3 (brcmu_wifi.h:234; cfg80211.c:2027-2032, 2066-2068).
* install/2: one `wsec_key` per key, as brcmfmac's add_key builds it
  (cfg80211.c:2898-2973): AES-CCM for every slot; the pairwise key at index 0 with
  the BSS's address, and each group key at its id with no address and the primary
  flag, so the pairwise key and GTK id 0 are two keys in the chip; the receive
  counter's low 48 bits, the packet number CCMP and BIP count, split as brcmfmac
  splits its six bytes, with the flag that says it is set.
* deletions/1: one `wsec_key` of length zero per index the slots name, with the
  primary flag and nothing else, as brcmfmac's del_key clears a key
  (cfg80211.c:2852-2857); the pairwise key and GTK id 0 share index 0, which is
  cleared once.
* sent/2: the replies to `assoc_info` and `assoc_req_ies`, both untrusted. The
  request's length is the firmware's word and counts the request's
  `bwfm_assoc_req_fixed` bytes of fixed fields, which `assoc_req_ies` does not answer
  (docs/design-wifi.md, F27 (d)); the elements' length, the rest, is checked against
  `bwfm_assoc_info_max` and against the bytes `assoc_req_ies` answered before it is
  used, so the answer's bytes past the elements are never read as elements; the elements within
  it are walked by erx_wifi_elements, and the RSN element and RSNXE are kept whole,
  as message 2 repeats them. A reply that fails a check is refused whole, with the
  check's name, through one route, a throw caught at sent/2:
  * `assoc_info_short`: `assoc_info` answered fewer than its eight bytes.
  * `assoc_req_len`: the request's length is shorter than its fixed fields, or its
    elements' length is past `bwfm_assoc_info_max` or past the bytes `assoc_req_ies`
    answered.
  * `assoc_elements`: the elements do not walk, or name the RSN element or the
    RSNXE twice, which leaves message 2 no one element to repeat.

Keys: a key's bytes go only into the buffer install/2 returns. No function here
logs, counts or names a key in an error: an install of another shape than its
type's, a key of another length among them, fails as `install_shape` from a
clause that binds nothing, and a slot out of range in index/1, which never sees
the key.
""".

-include("generated/erx_abi.hrl").

-export([settings/3, install/2, deletions/1, sent/2]).

-export_type([variable/0, reason/0]).

-doc "A firmware variable a connect sets, and the bytes it is set to.".
-type variable() :: {wpa_auth | wsec | auth | mfp | wpaie, binary()}.
-doc "Why sent/2 refused the firmware's replies: the name of the check that failed.".
-type reason() :: assoc_info_short | assoc_req_len | assoc_elements.

%% The receive counter's bits the firmware takes: CCMP's and BIP's packet number.
-define(PN_MASK, 16#ffff_ffff_ffff).

-doc """
The security variables of a connect to a BSS of AKM, under PMF, with the station's
Elements, in the order they are set.
""".
-spec settings(none | psk | psk_sha256 | sae, erx_wifi_mlme:pmf(), erx_wifi_mlme:elements()) -> [variable()].
settings(none, none, _Elements) ->
    [{wpaie, <<>>}, {wpa_auth, u32(?ERX_BWFM_WPA_AUTH_DISABLED)}, {wsec, u32(?ERX_BWFM_WSEC_NONE)},
     {auth, u32(?ERX_BWFM_AUTH_OPEN)}, {mfp, u32(?ERX_BWFM_MFP_NONE)}];
settings(Akm, Pmf, #{rsn := Rsn}) when is_binary(Rsn) ->
    [{wpaie, Rsn}, {wpa_auth, u32(wpa_auth(Akm))}, {wsec, u32(?ERX_BWFM_WSEC_AES)},
     {auth, u32(auth(Akm))}, {mfp, u32(mfp(Pmf))}].

-doc "The `wsec_key` that installs a key, the pairwise key bound to the BSS's address Bssid.".
-spec install(erx_wifi_mlme:bssid(), erx_wifi_mlme:install()) -> binary().
install(Bssid, #{slot := Slot, key := Key, rsc := Rsc}) when byte_size(Key) =:= 16, is_integer(Rsc) ->
    {Address, Flags} = case Slot of
                           pairwise -> {Bssid, 0};
                           _Group -> {<<0:48>>, ?ERX_BWFM_WSEC_PRIMARY_KEY}
                       end,
    Pn = Rsc band ?PN_MASK,
    erx_abi_layout:encode(bwfm_wsec_key,
                          #{index => index(Slot), len => byte_size(Key), data => <<Key/binary, 0:((32 - byte_size(Key)) * 8)>>,
                            algo => ?ERX_BWFM_CRYPTO_ALGO_AES_CCM, flags => Flags, iv_initialized => 1,
                            rxiv_hi => Pn bsr 16, rxiv_lo => Pn band 16#ffff, ea => Address});
install(_Bssid, _Install) ->
    error(install_shape).

-doc "The `wsec_key`s that delete the keys in Slots, one per index, in the order the slots name them.".
-spec deletions([erx_wifi_mlme:slot()]) -> [binary()].
deletions(Slots) ->
    [erx_abi_layout:encode(bwfm_wsec_key,
                           #{index => Index, len => 0, data => <<0:256>>, algo => 0,
                             flags => ?ERX_BWFM_WSEC_PRIMARY_KEY, iv_initialized => 0, rxiv_hi => 0, rxiv_lo => 0,
                             ea => <<0:48>>})
     || Index <- lists:uniq([index(Slot) || Slot <- Slots])].

-doc """
The elements the firmware put in its association request, from its answers to
`assoc_info` and `assoc_req_ies`, or the check they failed.
""".
-spec sent(binary(), binary()) -> {ok, erx_wifi_mlme:elements()} | {error, reason()}.
sent(AssocInfo, ReqIes) ->
    try
        {ok, elements(request(elements_len(AssocInfo), ReqIes))}
    catch
        throw:{drop, Reason} -> {error, Reason}
    end.

%%% Internal

u32(Value) -> <<Value:32/little>>.

wpa_auth(psk) -> ?ERX_BWFM_WPA_AUTH_WPA2_PSK;
wpa_auth(psk_sha256) -> ?ERX_BWFM_WPA_AUTH_WPA2_PSK_SHA256;
wpa_auth(sae) -> ?ERX_BWFM_WPA_AUTH_SAE_PSK.

%% The authentication algorithm: open for PSK, SAE's own for SAE, which the firmware
%% then hands to the host as external authentication (cfg80211.c:2066-2068).
auth(sae) -> ?ERX_BWFM_AUTH_SAE;
auth(_Psk) -> ?ERX_BWFM_AUTH_OPEN.

mfp(none) -> ?ERX_BWFM_MFP_NONE;
mfp(capable) -> ?ERX_BWFM_MFP_CAPABLE;
mfp(required) -> ?ERX_BWFM_MFP_REQUIRED.

index(pairwise) -> 0;
index({gtk, Id}) when Id >= 0, Id =< 3 -> Id;
index({igtk, Id}) when Id >= 4, Id =< 5 -> Id.

%% The length of the request's elements: req_len less the request's fixed fields, which
%% request/2 refuses when negative.
elements_len(<<Info:8/binary, _/binary>>) ->
    {ok, #{req_len := ReqLen}} = erx_abi_layout:decode(bwfm_assoc_info, Info),
    %% erx-seed: bwfm-rsn-fixed-fields
    ReqLen - ?ERX_BWFM_ASSOC_REQ_FIXED;
elements_len(_Short) ->
    throw({drop, assoc_info_short}).

%% erx-seed: bwfm-rsn-assoc-info-max
request(Len, ReqIes) when Len >= 0, Len =< ?ERX_BWFM_ASSOC_INFO_MAX,
                          %% erx-seed: bwfm-rsn-bytes-answered
                          Len =< byte_size(ReqIes) ->
    binary:part(ReqIes, 0, Len);
request(_Len, _ReqIes) ->
    throw({drop, assoc_req_len}).

elements(Request) ->
    case erx_wifi_elements:walk(Request) of
        {ok, Elements} -> #{rsn => whole(?ERX_IEEE80211_EID_RSN, Elements), rsnxe => whole(?ERX_IEEE80211_EID_RSNXE, Elements)};
        {error, _} -> throw({drop, assoc_elements})
    end.

%% The one element of Id, whole, a copy so nothing keeps the reply's buffer; none if absent.
whole(Id, Elements) ->
    case [Body || {Found, Body} <- Elements, Found =:= Id] of
        [] -> none;
        [Body] -> <<Id, (byte_size(Body)), Body/binary>>;
        [_, _ | _] -> throw({drop, assoc_elements})
    end.

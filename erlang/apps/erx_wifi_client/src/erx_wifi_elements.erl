%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_wifi_elements).

-moduledoc """
The one walker of IEEE 802.11 information elements (docs/design-wifi.md, "Control
and inspection", "`ifconfig`"): what a BSS record carries after its fixed part, as an
access point sent it, which the BSS decoder and `ifconfig` both read, so the two never
disagree on where an element ends.

An element is an id byte, a length byte and that many bytes of body, repeated to the
end of the bytes. walk/1 lists them all; read/1 parses the two the station's choice
reads (erx_wifi_choose), the RSN element and the RSNXE, with the ids and fields of
abi/formats/ieee80211.txt, and leaves every other element as bytes; reported/1 gives
those two whole, as the join keeps them. station_rsn/2 builds the station's own RSN
element, which read/1 reads back as it was built, and station_rsnxe/0 its RSNXE.

The bytes are untrusted, so every read is bounded by what remains, and a malformed
list fails the whole call with a named reason through one route, a `malformed` throw
caught at each entry; no binary it is handed raises.

* `truncated`: the bytes end inside an element's id and length.
* `overrun`: an element's length runs past the bytes.
* `{duplicate, rsn | rsnxe}`: a second RSN element or RSNXE.
* `{rsn, version}`: an RSN element of a version other than 1.
* `{rsn, truncated}`: an RSN element that ends inside its version, its group cipher, a
  count or its capabilities.
* `{rsn, overrun}`: a suite count that runs past the RSN element.
* `{rsnxe, truncated}`: an RSNXE with an empty body.
""".

-include("generated/erx_abi.hrl").

-export([walk/1, read/1, reported/1, station_rsn/2, station_rsnxe/0]).
-export_type([element/0, akm/0, pmf/0, rsn/0, cipher/0, read/0, error/0]).

%% An element: its id and its body, a sub-binary of the bytes walked, which holds them
%% all while it is kept.
-type element() :: {Id :: byte(), Body :: binary()}.
%% The AKMs the station supports, the members of ieee80211_akm.
-type akm() :: erx_abi_enums:ieee80211_akm().
%% Protected management frames as a join negotiates them: not offered, offered, or required.
-type pmf() :: none | capable | required.
%% A suite the station does not know, under any OUI, is `{other, Selector}`: its OUI
%% and type as one big-endian 32-bit integer.
-type other() :: {other, 0..16#ffffffff}.
-type cipher() :: ccmp | tkip | other().
%% The RSN element's values: the AKM suites and the pairwise ciphers in the element's
%% order, the group cipher, and RSN capabilities' MFPC and MFPR, both false when the
%% element ends before its capabilities.
-type rsn() :: #{akms := [akm() | other()], pairwise := [cipher()], group := cipher(),
                 mfpc := boolean(), mfpr := boolean()}.
%% The elements' values the choice reads: the RSN element, `none` without one, and the
%% RSNXE's hash-to-element bit, false without an RSNXE.
-type read() :: #{rsn := rsn() | none, h2e := boolean()}.
-type error() :: truncated | overrun | {duplicate, rsn | rsnxe} | {rsn, version | truncated | overrun}
               | {rsnxe, truncated}.

-doc "Every element of the bytes, in order.".
-spec walk(binary()) -> {ok, [element()]} | {error, truncated | overrun}.
walk(Bytes) when is_binary(Bytes) ->
    run(fun() -> elements(Bytes, []) end).

-doc "The RSN element and the RSNXE of the bytes, parsed; every element walked first.".
-spec read(binary()) -> {ok, read()} | {error, error()}.
read(Bytes) when is_binary(Bytes) ->
    run(fun() ->
                Elements = elements(Bytes, []),
                #{rsn => rsn(once(?ERX_IEEE80211_EID_RSN, rsn, Elements)),
                  h2e => h2e(once(?ERX_IEEE80211_EID_RSNXE, rsnxe, Elements))}
        end).

run(Fun) ->
    try
        {ok, Fun()}
    catch
        throw:{malformed, Reason} -> {error, Reason}
    end.

malformed(Reason) ->
    throw({malformed, Reason}).

%% Each step takes an id and a length, then a body of at most the bytes that remain,
%% so the walk consumes at least two bytes a step and ends within them.
elements(<<>>, Elements) ->
    lists:reverse(Elements);
%% erx-seed: wifi-elements-length-by-rest
elements(<<Id, Length, Rest/binary>>, Elements) when Length =< byte_size(Rest) ->
    <<Body:Length/binary, Next/binary>> = Rest,
    elements(Next, [{Id, Body} | Elements]);
elements(<<_Id, _Length, _/binary>>, _Elements) ->
    malformed(overrun);
elements(_Bytes, _Elements) ->
    malformed(truncated).

%% The body of the one element of an id, none without one.
once(Id, Name, Elements) ->
    case [Body || {Of, Body} <- Elements, Of =:= Id] of
        [] -> none;
        [Body] -> Body;
        [_, _ | _] -> malformed({duplicate, Name})
    end.

%% The fields up to the AKM suites are required, as FreeBSD's ieee80211_parse_rsn
%% requires them. The capabilities are read when the body goes on; a lone byte where
%% they start is refused as truncated, where FreeBSD ignores it. The PMKIDs and the
%% group management cipher after them are not read.
rsn(none) ->
    none;
rsn(<<Version:16/little, _/binary>>) when Version =/= ?ERX_IEEE80211_RSN_VERSION ->
    malformed({rsn, version});
rsn(<<_Version:16/little, Group:4/binary, AfterGroup/binary>>) ->
    {Pairwise, AfterPairwise} = suites(AfterGroup),
    {Akms, AfterAkms} = suites(AfterPairwise),
    Capabilities = capabilities(AfterAkms),
    #{group => suite(?ERX_IEEE80211_CIPHER_MEMBERS, Group),
      pairwise => [suite(?ERX_IEEE80211_CIPHER_MEMBERS, Suite) || Suite <- Pairwise],
      akms => [suite(?ERX_IEEE80211_AKM_MEMBERS, Suite) || Suite <- Akms],
      mfpc => Capabilities band ?ERX_IEEE80211_RSN_CAP_MFPC =/= 0,
      mfpr => Capabilities band ?ERX_IEEE80211_RSN_CAP_MFPR =/= 0};
rsn(_Body) ->
    malformed({rsn, truncated}).

%% A suite list: its count, then that many suites of four bytes, bounded by the bytes
%% that remain; the suites and the bytes after them.
%% erx-seed: wifi-elements-suite-count
suites(<<Count:16/little, Bytes/binary>>) when Count * 4 =< byte_size(Bytes) ->
    <<Suites:(Count * 4)/binary, Rest/binary>> = Bytes,
    {[Suite || <<Suite:4/binary>> <= Suites], Rest};
suites(<<_Count:16/little, _/binary>>) ->
    malformed({rsn, overrun});
suites(_Bytes) ->
    malformed({rsn, truncated}).

capabilities(<<>>) ->
    0;
capabilities(<<Capabilities:16/little, _/binary>>) ->
    Capabilities;
capabilities(_Byte) ->
    malformed({rsn, truncated}).

%% A suite's name among an enum's members under the standard's OUI, else its selector.
suite(Members, <<Oui:24, Type>>) when Oui =:= ?ERX_IEEE80211_OUI ->
    case lists:keyfind(Type, 2, Members) of
        {Name, Type} -> Name;
        false -> {other, (Oui bsl 8) bor Type}
    end;
suite(_Members, <<Selector:32>>) ->
    {other, Selector}.

h2e(none) ->
    false;
h2e(<<Capabilities, _/binary>>) ->
    Capabilities band ?ERX_IEEE80211_RSNXE_H2E =/= 0;
h2e(<<>>) ->
    malformed({rsnxe, truncated}).

-doc """
The station's own RSN element for an AKM and a PMF, its header included, in the layout
erx_ieee80211_rsn_station: CCMP-128 as the group and pairwise cipher, the one AKM, and
MFPC when PMF is offered, with MFPR when it is required.
""".
-spec station_rsn(akm(), pmf()) -> binary().
station_rsn(Akm, Pmf) ->
    Ccmp = erx_abi_enums:value(ieee80211_cipher, ccmp),
    Body = erx_abi_packed:encode(erx_ieee80211_rsn_station,
                                 #{version => ?ERX_IEEE80211_RSN_VERSION,
                                   group_oui => <<?ERX_IEEE80211_OUI:24>>, group => Ccmp,
                                   pairwise_count => 1, pairwise_oui => <<?ERX_IEEE80211_OUI:24>>, pairwise => Ccmp,
                                   akm_count => 1, akm_oui => <<?ERX_IEEE80211_OUI:24>>,
                                   akm => erx_abi_enums:value(ieee80211_akm, Akm),
                                   capabilities => pmf_capabilities(Pmf)}),
    <<?ERX_IEEE80211_EID_RSN, (byte_size(Body)), Body/binary>>.

pmf_capabilities(none) -> 0;
%% erx-seed: wifi-elements-pmf-bits-swapped
pmf_capabilities(capable) -> ?ERX_IEEE80211_RSN_CAP_MFPC;
pmf_capabilities(required) -> ?ERX_IEEE80211_RSN_CAP_MFPC bor ?ERX_IEEE80211_RSN_CAP_MFPR.

-doc """
The station's own RSNXE for an SAE join, its header included: one byte of capabilities,
the length less one in bits 0-3, which is 0, and hash-to-element.
""".
-spec station_rsnxe() -> binary().
station_rsnxe() ->
    <<?ERX_IEEE80211_EID_RSNXE, 1, ?ERX_IEEE80211_RSNXE_H2E>>.

-doc """
The RSN element and the RSNXE of the bytes as the access point sent them, each with its
header, `none` where there is none: what the 4-way handshake's message 3 must repeat.
Every element is walked first, and a second of either fails as read/1 fails.
""".
-spec reported(binary()) -> {ok, #{rsn := binary() | none, rsnxe := binary() | none}} | {error, error()}.
reported(Bytes) when is_binary(Bytes) ->
    run(fun() ->
                Elements = elements(Bytes, []),
                #{rsn => whole(?ERX_IEEE80211_EID_RSN, once(?ERX_IEEE80211_EID_RSN, rsn, Elements)),
                  rsnxe => whole(?ERX_IEEE80211_EID_RSNXE, once(?ERX_IEEE80211_EID_RSNXE, rsnxe, Elements))}
        end).

whole(_Id, none) -> none;
whole(Id, Body) -> <<Id, (byte_size(Body)), Body/binary>>.

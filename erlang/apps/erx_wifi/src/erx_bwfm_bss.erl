%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_bwfm_bss).

-moduledoc """
The decoder of an escan result's data (docs/design-wifi.md, "The chip", "The scan's
forms"): the results header and the BSS records after it, each record made the scan's
BSS of erx_wifi_mlme. It reads the forms the pinned firmware, 7.45.286, sends (F19):
BSS records of version 109 and 802.11ac chanspecs, in the layouts bwfm_escan_results
and bwfm_bss_info of abi/formats/bwfm.txt.

Each field of a BSS comes from one source: the SSID from the record's fixed part, never
its SSID element, and the channel from the chanspec, never `ctl_ch`. The information
elements after the fixed part are walked by erx_wifi_elements, which parses the RSN
element and the RSNXE; the rest stay the bytes the access point sent. Every binary of a
BSS is a copy, so the station's table holds no reference into the event's frame.

Every count, length and offset is the firmware's word and is checked before it is used,
as OpenBSD's bwfm_rx_event_cb and bwfm_scan_node check them (bwfm.c:2665-2717,
2784-2787). An event that fails a check is refused whole, with the check's name, through
one route, a `malformed` throw caught at decode/1:

* `truncated`: the data ends inside the results header.
* `results_version`: a results header of another version than 109.
* `buflen`: the header's buflen is shorter than the header or longer than the data.
* `bss_count`: the header's count is more than one, or not the number of records
  within buflen.
* `bss_length`: a record's length is shorter than the fixed part, longer than what
  remains, or longer than `bwfm_bss_info_max`.
* `bss_version`: a record of another version than 109.
* `ssid_len`, `nrates`: the SSID's length or the rate count past its array.
* `ie_range`: the elements do not lie inside the record, after the fixed part.
* `chanspec`: a chanspec that names no control channel from 1 to 255.
* `{elements, Reason}`: erx_wifi_elements refused the elements.

The pinned firmware sends one record a partial event and none at the end (F19), so
the decoder takes those forms only: a count of 0 or 1, and an event of more records
is refused as `bss_count`. Refusing an event drops the one BSS that failed.
""".

-include("generated/erx_abi.hrl").

-export([decode/1, reason/1]).
-export_type([error/0, reason/0]).

-type error() :: truncated | results_version | buflen | bss_count | bss_length | bss_version | ssid_len
               | nrates | ie_range | chanspec | {elements, erx_wifi_elements:error()}.
-type reason() :: bss_truncated | bss_results_version | bss_buflen | bss_ssid_len | bss_nrates | bss_ie_range
                | bss_chanspec | bss_count | bss_length | bss_version | bss_elements_truncated | bss_elements_overrun
                | bss_elements_duplicate_rsn | bss_elements_duplicate_rsnxe | bss_elements_rsn_version
                | bss_elements_rsn_truncated | bss_elements_rsn_overrun | bss_elements_rsnxe_truncated | bss_elements_other.

-doc "The sync id of an escan result's data and its BSSs, in the firmware's order.".
-spec decode(binary()) -> {ok, 0..16#ffff, [erx_wifi_mlme:bss()]} | {error, error()}.
decode(Data) when is_binary(Data) ->
    try
        {SyncId, Bsss} = results(Data),
        {ok, SyncId, Bsss}
    catch
        throw:{malformed, Reason} -> {error, Reason}
    end.

-doc """
An error as /proc/wifi counts it, a member of `wifi_count_reason`: `bss_` and its name, the
elements' errors as `bss_elements_` and theirs flattened, and `bss_count`, `bss_length` and
`bss_version` as they are; an elements error not named here is `bss_elements_other`.
""".
-spec reason(error()) -> reason().
reason(truncated) -> bss_truncated;
reason(results_version) -> bss_results_version;
reason(buflen) -> bss_buflen;
reason(ssid_len) -> bss_ssid_len;
reason(nrates) -> bss_nrates;
reason(ie_range) -> bss_ie_range;
reason(chanspec) -> bss_chanspec;
reason(bss_count) -> bss_count;
reason(bss_length) -> bss_length;
reason(bss_version) -> bss_version;
reason({elements, truncated}) -> bss_elements_truncated;
reason({elements, overrun}) -> bss_elements_overrun;
reason({elements, {duplicate, rsn}}) -> bss_elements_duplicate_rsn;
reason({elements, {duplicate, rsnxe}}) -> bss_elements_duplicate_rsnxe;
reason({elements, {rsn, version}}) -> bss_elements_rsn_version;
reason({elements, {rsn, truncated}}) -> bss_elements_rsn_truncated;
reason({elements, {rsn, overrun}}) -> bss_elements_rsn_overrun;
reason({elements, {rsnxe, truncated}}) -> bss_elements_rsnxe_truncated;
%% An elements error this mapping does not name yet, so an access point's element never
%% stops the chip process.
reason({elements, _Other}) -> bss_elements_other.

malformed(Reason) ->
    throw({malformed, Reason}).

%% The header states the results' version, their length, buflen, which includes the
%% header, and the count of records, at most the one record the pinned firmware sends; the
%% records are read within buflen alone, and must be its count.
results(<<Header:?ERX_BWFM_ESCAN_RESULTS_SIZE/binary, _/binary>> = Data) ->
    {ok, #{version := Version, buflen := Buflen, sync_id := SyncId, bss_count := Count}} =
        erx_abi_layout:decode(bwfm_escan_results, Header),
    Version =:= ?ERX_BWFM_BSS_VERSION orelse malformed(results_version),
    Count =< 1 orelse malformed(bss_count),
    Bsss = records(within(Data, Buflen)),
    length(Bsss) =:= Count orelse malformed(bss_count),
    {SyncId, Bsss};
results(_Data) ->
    malformed(truncated).

%% erx-seed: bwfm-bss-buflen-by-data
within(Data, Buflen) when Buflen >= ?ERX_BWFM_ESCAN_RESULTS_SIZE, Buflen =< byte_size(Data) ->
    binary:part(Data, ?ERX_BWFM_ESCAN_RESULTS_SIZE, Buflen - ?ERX_BWFM_ESCAN_RESULTS_SIZE);
within(_Data, _Buflen) ->
    malformed(buflen).

%% Each record is at least the fixed part long, so the walk consumes that much a step
%% and ends within the bytes.
records(<<>>) ->
    [];
records(<<_Version:32/little, Length:32/little, _/binary>> = Bytes)
  %% erx-seed: bwfm-bss-length-by-fixed-part
  when Length >= ?ERX_BWFM_BSS_INFO_SIZE, Length =< byte_size(Bytes), Length =< ?ERX_BWFM_BSS_INFO_MAX ->
    <<Record:Length/binary, Rest/binary>> = Bytes,
    [record(Record) | records(Rest)];
records(_Bytes) ->
    malformed(bss_length).

%% A record's fixed part as the layout's fields, then the BSS they and the record make.
record(<<Fixed:?ERX_BWFM_BSS_INFO_SIZE/binary, _/binary>> = Record) ->
    {ok, Fields} = erx_abi_layout:decode(bwfm_bss_info, Fixed),
    bss(Fields, Record).

bss(#{version := ?ERX_BWFM_BSS_VERSION, bssid := Bssid, beacon_period := Beacon, capability := Capability,
      ssid_len := SsidLen, ssid := Ssid, nrates := Nrates, rates := Rates, chanspec := Chanspec,
      rssi := Signal, phy_noise := Noise, ie_offset := IeOffset, ie_length := IeLength}, Record) ->
    Elements = binary:copy(elements(Record, IeOffset, IeLength)),
    #{rsn := Rsn, h2e := H2e} = read(Elements),
    #{bssid => binary:copy(Bssid), ssid => leading(Ssid, SsidLen, ssid_len), signal => Signal, noise => Noise,
      channel => channel(Chanspec), beacon => Beacon, capability => Capability,
      rates => leading(Rates, Nrates, nrates), elements => Elements, security => security(Capability, Rsn),
      h2e => H2e};
bss(#{version := _}, _Record) ->
    malformed(bss_version).

%% The first Length bytes of a fixed array, copied.
leading(Array, Length, _Reason) when Length =< byte_size(Array) ->
    binary:copy(binary:part(Array, 0, Length));
leading(_Array, _Length, Reason) ->
    malformed(Reason).

%% erx-seed: bwfm-bss-elements-by-record
elements(Record, Offset, Length) when Offset >= ?ERX_BWFM_BSS_INFO_SIZE, Offset + Length =< byte_size(Record) ->
    binary:part(Record, Offset, Length);
elements(_Record, _Offset, _Length) ->
    malformed(ie_range).

read(Elements) ->
    case erx_wifi_elements:read(Elements) of
        {ok, Read} -> Read;
        {error, Reason} -> malformed({elements, Reason})
    end.

%% The chanspec's channel is the centre of a block of 20 MHz channels, four channel
%% numbers apart, and its sideband the index of the control channel in the block from
%% the lowest, as the sideband names LLL to UUU order them (bwfmreg.h:210-232) and
%% OpenBSD's bwfm_spec2chan_d11ac places 40 and 80 MHz (bwfm.c:1940-1981); 160 MHz
%% is read in the same order, which no source states (docs/design-wifi.md, "The scan's forms").
channel(#{channel := Centre, sideband := Sideband, bandwidth := Bandwidth}) ->
    Width = width(Bandwidth),
    Channel = Centre - 2 * (Width - 1) + 4 * Sideband,
    case Sideband < Width andalso Channel >= 1 andalso Channel =< 255 of
        true -> Channel;
        false -> malformed(chanspec)
    end.

%% A bandwidth's 20 MHz channels; 5, 10 and 80+80 MHz name no block of them. A 20 MHz
%% chanspec's sideband must be 0, where OpenBSD ignores it (bwfm.c:1946-1980), as the
%% probe's was (F19). The band is not read: no field of a BSS carries it.
width(?ERX_BWFM_CHANSPEC_BW_20) -> 1;
width(?ERX_BWFM_CHANSPEC_BW_40) -> 2;
width(?ERX_BWFM_CHANSPEC_BW_80) -> 4;
width(?ERX_BWFM_CHANSPEC_BW_160) -> 8;
width(_Bandwidth) -> malformed(chanspec).

%% The privacy bit decides whether the BSS protects its frames at all; its RSN element,
%% how.
security(Capability, _Rsn) when Capability band ?ERX_IEEE80211_CAPINFO_PRIVACY =:= 0 -> open;
security(_Capability, none) -> legacy;
security(_Capability, Rsn) -> {rsn, Rsn}.

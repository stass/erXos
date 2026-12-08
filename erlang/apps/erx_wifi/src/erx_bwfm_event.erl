%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_bwfm_event).
-moduledoc """
The firmware's events as a pure core (docs/design-wifi.md, "The chip", its
"Events"): an event-channel frame into one of a closed set of event records.

The chip process hands it only frames `erx_bwfm_sdpcm` tagged with the event
channel, so nothing a radio peer sends on the data channel reaches it (WF10). A frame is a BCDC data
header, read by `erx_bwfm_bcdc:data/1`, then an Ethernet frame whose header,
Broadcom's header and event message are big-endian (bwfmreg.h:754-783), read
through the generated codec of `bwfm_event`. The frame is taken only with the
event ethertype, Broadcom's OUI and the event user subtype, as OpenBSD takes it
(bwfm.c:2367-2374), and only when the message's data length fits the bytes after
it; bytes past that length are the frame's padding. Its number must be one of
the events of kind/0 (bwfm.c:492-500; FreeBSD brcmfmac fweh.h:26-38; cyw/core.c:17-20); any
other is dropped as `unknown`, counted and never acted on.

A record holds the event's kind, status, reason and address, whether its flags
word has the link bit, `bwfm_event_flag_link`, the one flag a station reads (a
`link` event without it is the link's end, FreeBSD brcmfmac fweh.h:113,
cfg80211.c:6307), and its data, which
`erx_bwfm_bss` and `erx_bwfm_mlme` read. The data of the four Cypress events of
external authentication is read here, in their layouts of abi/formats/bwfm.txt
(FreeBSD 15.1.0 brcmfmac cyw/core.c:239-352): an `ext_auth_req` names its peer as the
record's address, as brcmfmac reads it, and its SSID as the data, a length past 32
dropped as `ext_auth_ssid`; an `ext_auth_frame_rx` keeps only the frame's body, past
the receive header and the 802.11 header; the two transmit statuses add the packet id
of their data's first word. Data shorter than its kind's structure is dropped as
`data_short`. It has no text field: the firmware's
interface name is padding in the layout, never read. Its data is the firmware's
bytes, an escan result's SSIDs among them, and reaches a log or `/proc` only
through that sink's escaping. The core keeps no state, so nothing
the chip sends grows anything.
""".

-include("generated/erx_abi.hrl").

-export([decode/1, mask/1]).

-export_type([kind/0, event/0, reason/0]).

%% The numbers of the station's events, and the Cypress events the extended mask adds.
-define(EVENTS, [?ERX_BWFM_EVENT_SET_SSID, ?ERX_BWFM_EVENT_AUTH, ?ERX_BWFM_EVENT_DEAUTH, ?ERX_BWFM_EVENT_DEAUTH_IND,
                 ?ERX_BWFM_EVENT_ASSOC, ?ERX_BWFM_EVENT_DISASSOC, ?ERX_BWFM_EVENT_DISASSOC_IND, ?ERX_BWFM_EVENT_LINK,
                 ?ERX_BWFM_EVENT_ESCAN_RESULT]).
-define(EXT_EVENTS, [?ERX_BWFM_EVENT_EXT_AUTH_REQ, ?ERX_BWFM_EVENT_EXT_AUTH_FRAME_RX,
                     ?ERX_BWFM_EVENT_MGMT_FRAME_TXS, ?ERX_BWFM_EVENT_MGMT_FRAME_TXS_OC]).

-doc """
The events of OpenBSD's station mask (bwfm.c:492-500; bwfmreg.h:662-722) but eapol and
if, which carry nothing the station acts on; brcmfmac's set_ssid, deauth_ind and
disassoc_ind (FreeBSD brcmfmac fweh.h:26-38); and the Cypress events of external
authentication: its request, a received frame, and a sent frame's two transmit
statuses (cyw/core.c:17-20).
""".
-type kind() :: set_ssid | auth | deauth | deauth_ind | assoc | disassoc | disassoc_ind | link | escan_result
              | ext_auth_req | ext_auth_frame_rx | mgmt_frame_txs | mgmt_frame_txs_oc.
-doc """
An event: its kind, the firmware's status and reason words, the address it
concerns, whether its flags have the link bit, and its data, at most the frame's
bytes; a transmit status also its packet id.
""".
-type event() :: #{kind := kind(), status := non_neg_integer(), reason := non_neg_integer(),
                   address := <<_:48>>, link := boolean(), data := binary(), packet_id => non_neg_integer()}.
-doc """
Why a frame was dropped, named with the layer that refused it first so that a
count names it: its BCDC header's reasons (`erx_bwfm_bcdc:data_reason/0`); or,
with `event_` before each name below, shorter than the event's headers (`short`), another ethertype
(`ethertype`), another OUI (`oui`), another user subtype (`subtype`), a data
length past the frame (`length`), a number outside `kind/0` (`unknown`), data
shorter than its kind's structure (`data_short`), or an external-authentication
request whose SSID length is past 32 (`ext_auth_ssid`).
""".
-type reason() :: erx_bwfm_bcdc:data_reason()
                | event_short | event_ethertype | event_oui | event_subtype | event_length | event_unknown
                | event_data_short | event_ext_auth_ssid.

-doc "An event-channel frame, its BCDC header first, as its record or a drop.".
-spec decode(binary()) -> {ok, event()} | {drop, reason()}.
decode(Frame) ->
    try
        event(ethernet(erx_bwfm_bcdc:data(Frame)))
    catch
        throw:Drop -> Drop
    end.

-doc """
The event mask the station sets: a bit for each of the station's events, in
OpenBSD's 18 bytes; or, with `sae_ext`, the extended mask's header and
its 25 bytes, with the Cypress events 187 to 190 beside them (docs/design-wifi.md,
"Settings").
""".
-spec mask(plain | extended) -> binary().
mask(plain) ->
    bits(?ERX_BWFM_EVENT_MASK_BYTES, ?EVENTS);
mask(extended) ->
    <<?ERX_BWFM_EVENTMSGS_VERSION, ?ERX_BWFM_EVENTMSGS_SET_MASK, ?ERX_BWFM_EVENT_MASK_EXT_BYTES, 0,
      (bits(?ERX_BWFM_EVENT_MASK_EXT_BYTES, ?EVENTS ++ ?EXT_EVENTS))/binary>>.

%% Bytes of a mask with the bit of each event number set, bit N % 8 of byte N / 8
%% (bwfm.c:491).
bits(Bytes, Numbers) ->
    Set = lists:foldl(fun(N, Mask) -> Mask bor (1 bsl N) end, 0, Numbers),
    <<Set:(Bytes * 8)/little>>.

ethernet({ok, Ethernet}) -> Ethernet;
ethernet({drop, _Reason} = Drop) -> throw(Drop).

event(<<Header:?ERX_BWFM_EVENT_FRAME_SIZE/binary, Rest/binary>>) ->
    #{ethertype := Ethertype, oui := Oui, user_subtype := Subtype, type := Number, status := Status,
      reason := Reason, data_length := Length, address := Address, flags := Flags}
        = erx_abi_packed:decode(bwfm_event_frame, Header),
    Ethertype =:= ?ERX_BWFM_ETHERTYPE_EVENT orelse throw({drop, event_ethertype}),
    Oui =:= <<?ERX_BWFM_OUI:24>> orelse throw({drop, event_oui}),
    Subtype =:= ?ERX_BWFM_USER_SUBTYPE_EVENT orelse throw({drop, event_subtype}),
    %% erx-seed: bwfm-event-a-data-length-past-the-frame-taken
    Length =< byte_size(Rest) orelse throw({drop, event_length}),
    {ok, record(kind(Number), binary_part(Rest, 0, Length),
                #{status => Status, reason => Reason, address => Address,
                  %% erx-seed: bwfm-event-link-bit
                  link => Flags band ?ERX_BWFM_EVENT_FLAG_LINK =/= 0})};
event(_Short) ->
    throw({drop, event_short}).

kind(?ERX_BWFM_EVENT_SET_SSID) -> set_ssid;
kind(?ERX_BWFM_EVENT_AUTH) -> auth;
kind(?ERX_BWFM_EVENT_DEAUTH) -> deauth;
kind(?ERX_BWFM_EVENT_DEAUTH_IND) -> deauth_ind;
kind(?ERX_BWFM_EVENT_ASSOC) -> assoc;
kind(?ERX_BWFM_EVENT_DISASSOC) -> disassoc;
kind(?ERX_BWFM_EVENT_DISASSOC_IND) -> disassoc_ind;
kind(?ERX_BWFM_EVENT_LINK) -> link;
kind(?ERX_BWFM_EVENT_ESCAN_RESULT) -> escan_result;
kind(?ERX_BWFM_EVENT_EXT_AUTH_REQ) -> ext_auth_req;
kind(?ERX_BWFM_EVENT_EXT_AUTH_FRAME_RX) -> ext_auth_frame_rx;
kind(?ERX_BWFM_EVENT_MGMT_FRAME_TXS) -> mgmt_frame_txs;
kind(?ERX_BWFM_EVENT_MGMT_FRAME_TXS_OC) -> mgmt_frame_txs_oc;
kind(_Number) -> throw({drop, event_unknown}).

%% The record of an event of Kind: its kind and its Data, once the data is at least
%% the least its kind's structure takes, with the fields read() takes from it.
record(Kind, Data, Record) ->
    byte_size(Data) >= least(Kind) orelse throw({drop, event_data_short}),
    read(Kind, Data, Record#{kind => Kind, data => Data}).

%% The bytes of data each kind's structure takes: the Cypress events' layouts
%% (cyw/core.c:239-352); every other kind takes its data as it came.
least(ext_auth_req) -> ?ERX_BWFM_AUTH_REQ_STATUS_SIZE;
least(ext_auth_frame_rx) -> ?ERX_BWFM_RX_MGMT_HEADER_BYTES + ?ERX_BWFM_DOT11_MGMT_HEADER_BYTES;
least(mgmt_frame_txs) -> ?ERX_BWFM_MGMT_TX_STATUS_SIZE;
least(mgmt_frame_txs_oc) -> ?ERX_BWFM_MGMT_TX_STATUS_SIZE;
least(_Kind) -> 0.

%% The Cypress events' fields: a request's peer as the record's address and its SSID
%% as the data; a received frame's body past its two headers; a transmit status's
%% packet id.
read(ext_auth_req, <<Request:?ERX_BWFM_AUTH_REQ_STATUS_SIZE/binary, _/binary>>, Record) ->
    {ok, #{peer := Peer, ssid_len := Length, ssid := Ssid}} = erx_abi_layout:decode(bwfm_auth_req_status, Request),
    %% erx-seed: bwfm-event-ext-auth-ssid-past-32
    Length =< byte_size(Ssid) orelse throw({drop, event_ext_auth_ssid}),
    Record#{address => Peer, data => binary_part(Ssid, 0, Length)};
read(ext_auth_frame_rx, <<_:?ERX_BWFM_RX_MGMT_HEADER_BYTES/binary, _:?ERX_BWFM_DOT11_MGMT_HEADER_BYTES/binary,
                          Body/binary>>, Record) ->
    Record#{data => Body};
read(Kind, <<Status:?ERX_BWFM_MGMT_TX_STATUS_SIZE/binary, _/binary>>, Record)
  when Kind =:= mgmt_frame_txs; Kind =:= mgmt_frame_txs_oc ->
    {ok, #{packet_id := Id}} = erx_abi_layout:decode(bwfm_mgmt_tx_status, Status),
    Record#{packet_id => Id};
read(_Kind, _Data, Record) ->
    Record.

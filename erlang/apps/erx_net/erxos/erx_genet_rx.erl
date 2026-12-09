%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_genet_rx).
-moduledoc """
The Raspberry Pi 4 Ethernet controller's receive decision as a pure function
(docs/design-platforms.md, "Raspberry Pi 4 Model B"): what one receive
completion of the device NIF means. It reads no register and copies nothing;
the NIF walks the ring, moves the consumer index and copies each buffer, and
`frame/2` judges what it handed up.

A completion is the NIF's `{Status, Bytes}` (docs/design-device-dma.md, "The
register ring (GENET)"). `Status` is the descriptor's whole status word: its
flags, bits 15:0, and its length field, bits 31:16 (FreeBSD masks 12 of them).
`Bytes` are the bytes the controller wrote, as many as the length field said
when that is at most the receive buffer (erx_genet_core:buffer/0), and none
when it is more: the NIF copies nothing a buffer cannot hold, hands the
buffer back all the same, and the length field alone says why the bytes are
missing. Otherwise the frame is cut from `Bytes`, never from the field. Both are untrusted device
data. The length counts the two bytes of padding the controller writes before
the frame so that the IP header lands aligned; the frame is the bytes after
them, a sub-binary of `Bytes`, which are the NIF's own copy and never memory
the controller may write again.

A completion whose length field says more bytes than came, which the NIF
hands up only for a length past the buffer, is dropped as `too_long` first,
so a board's counters keep those apart from the fragments they may also be
(docs/track/drivers.dl, GENET's receive descriptors past the buffer). Then one whose flags
carry any of the error bits 0 to 4, or lack the start or end of packet, is
dropped with its reason, as is one shorter than the padding and an Ethernet
header. The other published driver drops a length past the buffer and goes
on, and FreeBSD drops a descriptor without start of packet as a fragment
(the GENET facts record, "What drops a frame"); neither resets the queue
for a status.

Facts from FreeBSD 975e3605ebb1, `sys/arm64/broadcom/genet/`: the status bits
(`if_genetreg.h:169-176`; bits 0, 1, 3 and 4 from the GENET facts record,
docs/research-genet-bcm2711.md, "The receive status word", whose rule of
dropping on any of them the design takes), and the padding, turned on by
`GENET_RBUF_ALIGN_2B` and counted in the length (`if_genet.c:521-524,
1440-1443`).
""".

-export([frame/2]).
-export_type([status/0, drop/0, result/0]).

-include("generated/erx_hw_genet.hrl").

%% The padding before the frame, counted in the length field.
-define(PAD, 2).
-include("erx_net_eth.hrl").
%% The status word's bits, RX_DESC_STATUS's fields in hw/svd/genet/genet.svd.
-define(STATUS_EOP, ?ERX_HW_GENET_RX_DESC_STATUS_EOP_MASK).
-define(STATUS_SOP, ?ERX_HW_GENET_RX_DESC_STATUS_SOP_MASK).
%% The error bits, lowest first, each with the reason it drops a frame.
-define(STATUS_ERRORS, [{?ERX_HW_GENET_RX_DESC_STATUS_OVERFLOW_MASK, overflow},
                        {?ERX_HW_GENET_RX_DESC_STATUS_CRC_ERROR_MASK, crc_error},
                        {?ERX_HW_GENET_RX_DESC_STATUS_RX_ERROR_MASK, rx_error},
                        {?ERX_HW_GENET_RX_DESC_STATUS_NON_OCTET_MASK, non_octet},
                        {?ERX_HW_GENET_RX_DESC_STATUS_LENGTH_ERROR_MASK, length_error}]).
-define(STATUS_ERROR_MASK, (?ERX_HW_GENET_RX_DESC_STATUS_OVERFLOW_MASK bor
                            ?ERX_HW_GENET_RX_DESC_STATUS_CRC_ERROR_MASK bor
                            ?ERX_HW_GENET_RX_DESC_STATUS_RX_ERROR_MASK bor
                            ?ERX_HW_GENET_RX_DESC_STATUS_NON_OCTET_MASK bor
                            ?ERX_HW_GENET_RX_DESC_STATUS_LENGTH_ERROR_MASK)).

-doc "A receive completion's status: the descriptor's 32-bit status word, flags and length.".
-type status() :: 0..16#ffffffff.
-doc """
Why a completion carried no frame: `too_long`, a length field past the
bytes that came, the NIF having copied none of a length past the buffer; the lowest error bit set, `overflow` (bit
0), `crc_error` (1), `rx_error` (2, the controller's receive-error bit),
`non_octet` (3) or `length_error` (4); `fragment`, the start or end of packet
missing; `runt`, fewer bytes than the padding and an Ethernet header.
""".
-type drop() :: overflow | crc_error | rx_error | non_octet | length_error | fragment | runt | too_long.
-type result() :: {frame, binary()} | {drop, drop()}.

-doc """
One receive completion: its status and the bytes the controller wrote, the
padding first. A frame is a sub-binary of `Bytes`.
""".
-spec frame(status(), binary()) -> result().
frame(Status, Bytes) when is_integer(Status), Status >= 0, Status =< 16#ffffffff, is_binary(Bytes) ->
    if
        %% erx-seed: genet-rx-too-long
        ?ERX_HW_GENET_RX_DESC_STATUS_BUFLEN_GET(Status) > byte_size(Bytes) -> {drop, too_long};
        %% erx-seed: genet-rx-error-bit
        Status band ?STATUS_ERROR_MASK =/= 0 -> {drop, error_reason(Status)};
        Status band ?STATUS_SOP =:= 0 -> {drop, fragment};
        Status band ?STATUS_EOP =:= 0 -> {drop, fragment};
        byte_size(Bytes) < ?PAD + ?ETHER_HDR_LEN -> {drop, runt};
        %% erx-seed: genet-rx-padding
        true -> {frame, binary:part(Bytes, ?PAD, byte_size(Bytes) - ?PAD)}
    end.

error_reason(Status) ->
    hd([Reason || {Bit, Reason} <- ?STATUS_ERRORS, Status band Bit =/= 0]).

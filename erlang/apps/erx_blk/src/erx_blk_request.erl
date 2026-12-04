%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% The virtio transport's pure core (docs/design-storage.md, "The block driver"): what the
%% driver checks before it touches the device and what it makes of the bytes the device
%% wrote. Nothing here calls the device NIF, so the module builds and runs anywhere and its
%% decisions are tested and fuzzed on the host (test/erlang/erx_blk_request_tests.erl and
%% erx_blk_request_fuzz.erl).
%%
%% It also holds what every block transport shares: the range check, range/4, and the
%% transport contract's deadline rule, accepted/2, issue_by/1 and answer_by/1, which the SD
%% host controller's core and the USB Bulk-Only core call too.
%%
%% A request is virtio's (section 5.2.6 of the specification): a 16-byte header the device
%% reads, then the sectors it reads or writes, then one status byte it writes. Its segments
%% are built and posted by erx_blk_write, the one module that posts and so the driver's one
%% write path, with range/4.
%%
%% Everything the device wrote is untrusted. decode/2 takes the bytes erx_device:complete/2
%% copied out of the pool, of any size, and returns the request's result or a reason built
%% from fixed atoms and integers, never an atom made from the device's bytes.

-module(erx_blk_request).

-export([capacity/2, range/4, decode/2]).
-export([queue_size/0, max_sectors/1, buffer_size/1]).
-export([accepted/2, issue_by/1, answer_by/1]).

-export_type([request/0, reason/0]).

-include("generated/erx_abi.hrl").

%% The status byte the device writes last, after a request's sectors.
-define(STATUS_BYTES, 1).
%% The transport contract's one bound (abi/formats/blk.txt): every request is answered
%% within blk_answer_ms of its acceptance.
-define(ANSWER_MS, ?ERX_BLK_ANSWER_MS).
%% Every transport's one issue allowance, blk_issue_allowance_ms (abi/formats/blk.txt).
-define(ALLOWANCE_MS, ?ERX_BLK_ISSUE_ALLOWANCE_MS).
%% The request queue's descriptors and buffers.
-define(QUEUE_SIZE, 16).
%% The queue's three ring parts, the descriptor table, the available ring and the used ring.
-define(RING_PARTS, 3).

%% What a completion answers, as the device process remembers it beside the tag it posted.
-type request() :: {read, Count :: pos_integer()} | write | flush.
-type reason() :: out_of_range | bad_count | ioerr | unsupp | {status, 0..255}
                | {length, non_neg_integer()}.

-spec queue_size() -> pos_integer().
queue_size() -> ?QUEUE_SIZE.

%% The most sectors one request moves on a device whose record gives Memory bytes of DMA
%% memory (docs/design-storage.md, "Data model"), derived from what the transport takes,
%% since the device bounds none: virtio 1.2 bounds a read or a write by the capacity and
%% whole sectors alone (5.2.6.1), and size_max and seg_max belong to features erXos does
%% not accept (5.2.3). It is the largest power of two of sectors whose whole queue fits
%% the memory: its buffers, each one request's header, sectors and status byte end to end,
%% and its rings, each counted at a page, the largest granule a queue rounds to. The
%% record's 1 MiB holds the queue of 64 sectors and not that of 128, whose 16 buffers alone
%% pass it. A power of two keeps a client that splits a long run at the limit on whole
%% blocks and clusters of any power-of-two size, as the SD controller's limit does. 0 for
%% memory that holds no queue of one sector, which the start refuses.
-spec max_sectors(non_neg_integer()) -> non_neg_integer().
max_sectors(Memory) -> largest_fitting(Memory, 0).

%% The largest power of two of sectors above Fits whose queue fits Memory, or Fits.
largest_fitting(Memory, Fits) ->
    Next = max(1, 2 * Fits),
    case queue_bytes(Next) =< Memory andalso request_bytes(Next) =< ?ERX_DEVICE_BUFFER_MAX of
        true -> largest_fitting(Memory, Next);
        false -> Fits
    end.

queue_bytes(Sectors) ->
    ?RING_PARTS * ?ERX_PAGE_SIZE + ?QUEUE_SIZE * page_round(request_bytes(Sectors)).

page_round(Bytes) -> (Bytes + ?ERX_PAGE_SIZE - 1) div ?ERX_PAGE_SIZE * ?ERX_PAGE_SIZE.

%% The bytes of the queue's every buffer: one request of the device's limit, Max sectors.
-spec buffer_size(pos_integer()) -> pos_integer().
buffer_size(Max) -> request_bytes(Max).

request_bytes(Sectors) ->
    ?ERX_VIRTIO_BLK_REQ_HEADER_SIZE + Sectors * ?ERX_VIRTIO_BLK_SECTOR_SIZE + ?STATUS_BYTES.

%% The transport contract's deadline rule, which every transport keeps
%% (docs/design-storage.md, "Data model"), in monotonic milliseconds. A request is accepted
%% at the stamp its caller took as it made the call, or at Now, the device process's clock,
%% if the stamp is later, so no caller lengthens its own bound: accepted(Stamp, Now). A
%% request accepted at Accepted is issued, and a command of it sent again, only before
%% issue_by(Accepted), so that the one issue allowance of every transport,
%% blk_issue_allowance_ms, counted from that moment, still ends within the answer bound; at
%% that moment or after, it is answered {device, deadline} unissued. An issued request
%% still not complete at answer_by(Accepted) is a failure of its device.
-spec accepted(integer(), integer()) -> integer().
accepted(Stamp, Now) -> min(Stamp, Now).

-spec issue_by(integer()) -> integer().
issue_by(Accepted) -> Accepted + ?ANSWER_MS - ?ALLOWANCE_MS.

-spec answer_by(integer()) -> integer().
answer_by(Accepted) -> Accepted + ?ANSWER_MS.

%% The capacity in sectors from the configuration space's two 32-bit words.
-spec capacity(0..16#ffffffff, 0..16#ffffffff) -> non_neg_integer().
capacity(Low, High) -> (High bsl 32) bor Low.

%% Whether Count sectors from Sector lie on a device of Capacity sectors, and Count is one
%% request's worth, at most Max, the transport's own limit: max_sectors/1 on virtio,
%% erx_blk_sd_host:max_sectors/1 on the SD controller, and erx_blk_usb's bulk buffer on a
%% USB medium. One clause admits, on integers alone: Erlang orders every number below every
%% non-number, so a bare comparison would admit any sector against a Capacity that is not an
%% integer. The sum is an Erlang integer, so it cannot wrap.
-spec range(term(), term(), pos_integer(), term()) -> ok | {error, out_of_range | bad_count}.
range(_Sector, Count, Max, _Capacity) when not is_integer(Count); Count < 1; Count > Max ->
    {error, bad_count};
range(Sector, Count, _Max, Capacity) when is_integer(Sector), Sector >= 0, is_integer(Capacity),
                                          Sector + Count =< Capacity ->
    ok;
range(_Sector, _Count, _Max, _Capacity) ->
    {error, out_of_range}.

%% The result of a request from the bytes the device wrote into its in segments, end to end
%% and cut at the length it reported. A read must have written every sector and the status;
%% a write or a flush only the status. Any other length is refused whole: the status byte
%% is the last one written, so a short completion has no status to believe.
-spec decode(request(), binary()) -> ok | {ok, binary()} | {error, reason()}.
decode({read, Count}, Bytes) ->
    Size = Count * ?ERX_VIRTIO_BLK_SECTOR_SIZE,
    case Bytes of
        %% erx-seed: blk-request-exact-completion
        <<Data:Size/binary, Status:8>> ->
            case status(Status) of
                ok -> {ok, Data};
                Error -> Error
            end;
        _ ->
            {error, {length, byte_size(Bytes)}}
    end;
decode(Kind, <<Status:8>>) when Kind =:= write; Kind =:= flush ->
    status(Status);
decode(Kind, Bytes) when Kind =:= write; Kind =:= flush ->
    {error, {length, byte_size(Bytes)}}.

status(?ERX_VIRTIO_BLK_S_OK) -> ok;
status(?ERX_VIRTIO_BLK_S_IOERR) -> {error, ioerr};
status(?ERX_VIRTIO_BLK_S_UNSUPP) -> {error, unsupp};
status(Other) -> {error, {status, Other}}.

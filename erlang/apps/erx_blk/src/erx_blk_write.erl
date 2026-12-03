%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% The block driver's one write path (docs/design-storage.md, "The block driver", and
%% invariant U4), held by construction: this module is the only one that posts a request
%% to the device, and it builds every request it posts, the header's request type
%% included, so it holds the virtio transport's request builder. The virtio device
%% process, erx_blk_virtio, calls it for every request it hands the device. read/7 posts a
%% read, whose type is ERX_VIRTIO_BLK_T_IN; flush/3 posts a flush, whose type is
%% ERX_VIRTIO_BLK_T_FLUSH and which moves no sectors; write/7 posts a write, whose type is
%% ERX_VIRTIO_BLK_T_OUT, and is the only function that builds one. Nothing a caller passes
%% chooses the type, so no other module can make the device write.
%% tools/lib/erx/chokepoint_rules/device.rb holds the rule as a build check: no module but this one
%% calls erx_device:post/4.
%%
%% read_segments/4, write_segments/4 and flush_segments/0 are pure, so the requests are
%% tested and fuzzed on the host (test/erlang/erx_blk_request_tests.erl and
%% erx_blk_request_fuzz.erl). write/7 does not apply U4's trial rule, which refuses every
%% write but the boot-selection record's while a trial boots: TODO.md holds that gap.
%%
%% The SD host controller's half is the same rule for the other act: writing the command
%% register, which issues one command to the card. Only this module calls
%% erx_device:command/2 (tools/lib/erx/chokepoint_rules/device.rb), and it builds every command word
%% itself from the generated field macros of hw/svd/sdhci/sdhci.svd. A device process names
%% a card-identification step of erx_blk_sd_card, which the SD table admits only if it lists
%% the command, or asks for a read, a write or a status; only sd_read_command/4,
%% sd_write_command/4 and sd_status_command/1 build CMD17 and CMD18, CMD24 and CMD25, and
%% CMD13 as SEND_STATUS (ACMD13 is the table's), and sd_probe_timeout_plan/1 builds CMD13 as
%% the board probe's read that gets no block, so one table and four builders decide every
%% command that reaches the card. Each builder makes a plan (sd_plan/1, sd_read_plan/4,
%% sd_write_plan/4, sd_status_plan/1), the one value sd_issue/2 issues and sd_feed/3 feeds a
%% write's blocks from, so the bytes that reach `data` and the block count are the ones the
%% builder checked. The builders are pure and tested and fuzzed on the host
%% (test/erlang/erx_blk_write_sd_tests.erl and erx_blk_sd_fuzz.erl); sd_issue/2 and sd_feed/3
%% are tested against a recording stand-in for the device NIF
%% (test/erlang/stand_in/erx_device.erl).
%%
%% The legacy controller's I/O card has a table of its own, the SDIO table
%% (docs/design-wifi.md, "Commands go through erx_blk_write"): sdio_plan/1 alone builds
%% CMD5, CMD3, CMD7, CMD52 and CMD53 into an sdio_plan(), sdio_issue/2 issues one only
%% through a register handle of kind sdio and sd_issue/2 an SD plan only through one of
%% kind sd, and sdio_feed/3 alone writes a CMD53's bytes. So no SD memory command reaches
%% the I/O card and no SDIO command reaches the memory card. The SDIO table is tested and
%% fuzzed on the host (test/erlang/erx_blk_write_sdio_tests.erl and erx_sdio_fuzz.erl).
%%
%% A USB medium's act is a Bulk-Only command wrapper (CBW) whose command writes the
%% medium, then that command's data phase on bulk-out (docs/design-usb.md, "The block
%% transport"). The BOT engine names a command of erx_usb_bot_core, never its bytes, and
%% its function performs the engine's `command` and `data_out` actions by calling
%% bot_command/3 and bot_data_out/3, the only callers of erx_usb_pipe:bulk_out/3.
%% bot_cbw/2 builds every CBW from the SCSI table of abi/formats/usb.txt (BOT 1.0, 5.1;
%% the command blocks of sys/cam/scsi/scsi_all.h, struct scsi_test_unit_ready,
%% scsi_request_sense, scsi_inquiry, scsi_read_capacity, scsi_read_capacity_16,
%% scsi_sync_cache, scsi_rw_10 and scsi_rw_16): READ(10) and WRITE(10), or READ(16) and
%% WRITE(16) for a request reaching past sector 2^32 - 1, and SYNCHRONIZE CACHE(10) of the
%% whole medium. Like write/7, bot_command/3 does not yet apply U4's trial rule.

-module(erx_blk_write).

-export([read_segments/4, write_segments/4, flush_segments/0, read/7, write/7, flush/3]).
-export([sd_command/1, sd_read_command/4, sd_write_command/4, sd_status_command/1]).
-export([sd_plan/1, sd_read_plan/4, sd_write_plan/4, sd_status_plan/1, sd_probe_timeout_plan/1,
         sd_shape/1]).
-export([sd_issue/2, sd_feed/3]).
-export([sdio_plan/1, sdio_command/1, sdio_shape/1, sdio_issue/2, sdio_feed/3, sdio_mode/2,
         sdio_block_size/2]).
-export([bot_cbw/2, bot_command/3, bot_data_out/3]).

-export_type([sd_command/0, sd_plan/0, sdio_plan/0, sdio_step/0]).

-include("generated/erx_abi.hrl").
-include("generated/erx_hw_sdhci.hrl").

%% The status byte the device writes last, after the sectors.
-define(STATUS_BYTES, 1).
%% An SD data block, and how long an SD issue waits for the inhibits it needs to clear.
-define(SD_BLOCK, 512).
-define(INHIBIT_US, 10000).
-define(IS_SD_WORD(W), (is_integer(W) andalso W >= 0 andalso W =< 16#FFFFFFFF)).
%% CMD49's argument (Physical Layer 5.7.2.2, p.249): MIO in bit 31, the
%% mask-write bit 26, the address from bit 9 and the length less one in bits
%% 8-0; and the two bytes of the Performance Enhancement register set the
%% cache rule writes (Table 5-30, p.268-269).
-define(SD_EXT_MIO, 16#80000000).
-define(SD_EXT_MASK_WRITE, 16#04000000).
-define(SD_EXT_ADDRESS_SHIFT, 9).
-define(SD_EXT_LENGTH, 16#1FF).
-define(SD_PE_CACHE_ENABLE, 260).
-define(SD_PE_FLUSH_CACHE, 261).

%% One SD command as the controller issues it: the argument, the cmdtm word, the
%% blksizecnt word of a data command, and whether it uses the data lines.
-type sd_command() :: #{argument := 0..16#FFFFFFFF, word := 0..16#FFFFFFFF,
                        blksizecnt := none | 0..16#FFFFFFFF, dat := boolean()}.

%% A command ready to issue, made only by the plan builders below: the built
%% command, the response the controller takes, the data phase (direction, block
%% size and count), and for a write the bytes the builder checked, which
%% sd_feed/3 alone writes to `data`.
-record(sd_plan, {command :: sd_command(), response :: none | r1 | r1b | r2 | r3,
                  data :: none | {read | write, pos_integer(), pos_integer()},
                  feed = none :: none | binary()}).
-opaque sd_plan() :: #sd_plan{}.

%% A read of Count sectors from Sector: the header out, the sectors and the status in.
-spec read_segments(term(), term(), pos_integer(), non_neg_integer()) ->
          {ok, [erx_device:segment()]} | {error, out_of_range | bad_count}.
read_segments(Sector, Count, Max, Capacity) ->
    case erx_blk_request:range(Sector, Count, Max, Capacity) of
        ok ->
            {ok, [{out, header(?ERX_VIRTIO_BLK_T_IN, Sector)},
                  {in, Count * ?ERX_VIRTIO_BLK_SECTOR_SIZE},
                  {in, ?STATUS_BYTES}]};
        Refused ->
            Refused
    end.

%% A write of Data, a whole number of sectors, from Sector: the header and the sectors out,
%% the status in. Data that is not a binary of one to Max, the device's limit, whole sectors
%% is bad_count, and sectors past Capacity are out_of_range.
-spec write_segments(term(), term(), pos_integer(), non_neg_integer()) ->
          {ok, [erx_device:segment()]} | {error, out_of_range | bad_count}.
write_segments(Sector, Data, Max, Capacity) when is_binary(Data),
                                                 byte_size(Data) rem ?ERX_VIRTIO_BLK_SECTOR_SIZE =:= 0 ->
    Count = byte_size(Data) div ?ERX_VIRTIO_BLK_SECTOR_SIZE,
    case erx_blk_request:range(Sector, Count, Max, Capacity) of
        ok ->
            {ok, [{out, header(?ERX_VIRTIO_BLK_T_OUT, Sector)}, {out, Data}, {in, ?STATUS_BYTES}]};
        Refused ->
            Refused
    end;
write_segments(_Sector, _Data, _Max, _Capacity) ->
    {error, bad_count}.

%% A flush: the header out, with sector 0, since a flush names none (section 5.2.6), and
%% the status in.
-spec flush_segments() -> {ok, [erx_device:segment()]}.
flush_segments() ->
    {ok, [{out, header(?ERX_VIRTIO_BLK_T_FLUSH, 0)}, {in, ?STATUS_BYTES}]}.

%% Posts a read of Count sectors from Sector under Tag on the device's queue, at most Max.
%% A refused read touches nothing.
-spec read(erx_device:device(), erx_device:queue(), non_neg_integer(), term(), term(),
           pos_integer(), non_neg_integer()) -> ok | {error, out_of_range | bad_count | full | broken}.
read(Dev, Queue, Tag, Sector, Count, Max, Capacity) ->
    post(Dev, Queue, Tag, read_segments(Sector, Count, Max, Capacity)).

%% Posts a write of Data from Sector under Tag on the device's queue, at most Max sectors.
%% A refused write touches nothing.
-spec write(erx_device:device(), erx_device:queue(), non_neg_integer(), term(), term(),
            pos_integer(), non_neg_integer()) -> ok | {error, out_of_range | bad_count | full | broken}.
write(Dev, Queue, Tag, Sector, Data, Max, Capacity) ->
    post(Dev, Queue, Tag, write_segments(Sector, Data, Max, Capacity)).

%% Posts a flush under Tag on the device's queue. Its completion says every write the
%% device completed before it is on the medium.
-spec flush(erx_device:device(), erx_device:queue(), non_neg_integer()) -> ok | {error, full | broken}.
flush(Dev, Queue, Tag) ->
    post(Dev, Queue, Tag, flush_segments()).

-doc "Posts the CBW of Command under Tag on bulk-out Pipe; its completion reaches the caller.".
-spec bot_command(erx_usb_pipe:pipe(), non_neg_integer(), erx_usb_bot_core:command()) -> ok.
bot_command(Pipe, Tag, Command) ->
    erx_usb_pipe:bulk_out(Pipe, Tag, bot_cbw(Tag, Command)).

-doc "Posts the data phase of the write Command, whose CBW bot_command/3 posted under Tag.".
-spec bot_data_out(erx_usb_pipe:pipe(), non_neg_integer(), erx_usb_bot_core:command()) -> ok.
bot_data_out(Pipe, Tag, {write, _Lun, _Sector, Data}) ->
    erx_usb_pipe:bulk_out(Pipe, Tag, Data).

-doc "The 31-byte CBW of Command under Tag: its data phase's length and direction, its unit and its command block.".
-spec bot_cbw(non_neg_integer(), erx_usb_bot_core:command()) -> <<_:248>>.
bot_cbw(Tag, Command) ->
    {Direction, Length} = erx_usb_bot_core:data_phase(Command),
    Flags = case Direction of
                in -> ?ERX_USB_BOT_CBW_FLAG_IN;
                _OutOrNone -> 0
            end,
    Block = command_block(Command),
    Pad = (?ERX_USB_BOT_CB_MAX - byte_size(Block)) * 8,
    <<?ERX_USB_BOT_CBW_SIGNATURE:32/little, Tag:32/little, Length:32/little, Flags, (element(2, Command)),
      (byte_size(Block)), Block/binary, 0:Pad>>.

%% Each command's block, its multi-byte fields big-endian as SCSI's are.
command_block({test_unit_ready, _Lun}) -> <<?ERX_SCSI_OP_TEST_UNIT_READY, 0:40>>;
command_block({request_sense, _Lun}) -> <<?ERX_SCSI_OP_REQUEST_SENSE, 0:24, ?ERX_SCSI_SENSE_LENGTH, 0>>;
command_block({inquiry, _Lun}) -> <<?ERX_SCSI_OP_INQUIRY, 0, 0, ?ERX_SCSI_INQUIRY_LENGTH:16, 0>>;
command_block({read_capacity_10, _Lun}) -> <<?ERX_SCSI_OP_READ_CAPACITY_10, 0:72>>;
command_block({read_capacity_16, _Lun}) ->
    <<?ERX_SCSI_OP_SERVICE_ACTION_IN, ?ERX_SCSI_READ_CAPACITY_16_ACTION, 0:64,
      ?ERX_SCSI_READ_CAPACITY_16_LENGTH:32, 0, 0>>;
command_block({synchronize_cache, _Lun}) -> <<?ERX_SCSI_OP_SYNCHRONIZE_CACHE_10, 0:72>>;
command_block({read, _Lun, Sector, Count}) -> rw_block(?ERX_SCSI_OP_READ_10, ?ERX_SCSI_OP_READ_16, Sector, Count);
command_block({write, _Lun, Sector, Data}) ->
    rw_block(?ERX_SCSI_OP_WRITE_10, ?ERX_SCSI_OP_WRITE_16, Sector, byte_size(Data) div ?ERX_SCSI_BLOCK_LENGTH).

rw_block(Op10, _Op16, Sector, Count) when Sector + Count =< 16#100000000, Count =< 16#ffff ->
    <<Op10, 0, Sector:32, 0, Count:16, 0>>;
rw_block(_Op10, Op16, Sector, Count) ->
    <<Op16, 0, Sector:64, Count:32, 0, 0>>.

post(Dev, Queue, Tag, {ok, Segments}) -> erx_device:post(Dev, Queue, Tag, Segments);
post(_Dev, _Queue, _Tag, Refused) -> Refused.

%% A request's header, laid out as abi/formats/virtio.txt's erx_virtio_blk_req_header:
%% type, a reserved word and the first sector.
header(Type, Sector) ->
    <<Type:32/little, 0:32/little, Sector:64/little>>.

%%% The SD host controller

%% The SD table: the allowlist of the commands the card's identification may
%% issue (erx_blk_sd_card's steps), each with the response the controller is to
%% take and the data block it moves. R6 and R7 have R1's form, 48 bits with CRC
%% and index; R2 is 136 bits with CRC; R3, ACMD41's OCR, has neither check; R1b
%% is R1 followed by busy on DAT0 (Physical Layer 4.9, p.125-128; the command
%% list, 4.7.4, p.105-114). Any other command is refused: the reads, the writes
%% and CMD13 are built only by sd_read_command/4, sd_write_command/4 and
%% sd_status_command/1 below. sd_argument/3 fixes the arguments of the two
%% commands whose argument changes what the card keeps.
sd_table({cmd, 0}) -> {ok, none, none};
sd_table({cmd, 2}) -> {ok, r2, none};
sd_table({cmd, 3}) -> {ok, r1, none};
sd_table({cmd, 7}) -> {ok, r1b, none};
sd_table({cmd, 8}) -> {ok, r1, none};
sd_table({cmd, 9}) -> {ok, r2, none};
sd_table({cmd, 16}) -> {ok, r1, none};
sd_table({cmd, 48}) -> {ok, r1, {read, ?SD_BLOCK}};
sd_table({cmd, 49}) -> {ok, r1, {write, ?SD_BLOCK}};
sd_table({cmd, 55}) -> {ok, r1, none};
sd_table({acmd, 6}) -> {ok, r1, none};
sd_table({acmd, 13}) -> {ok, r1, {read, 64}};
sd_table({acmd, 41}) -> {ok, r3, none};
sd_table({acmd, 51}) -> {ok, r1, {read, 8}};
sd_table(_Command) -> refused.

%% CMD16 sets the block length to 512 and nothing else (Physical Layer 4.3.2,
%% p.52). CMD49 makes only the cache rule's writes of the Performance
%% Enhancement register set (Physical Layer 5.7.2.2, p.249; Table 5-30,
%% p.268-269): one byte (length field 0), memory space (MIO clear), no mask,
%% Flush Cache (byte 261 of the page) set to 1 or Cache Enable (byte 260)
%% set to 0 or 1, the rest of the block zero. Whether the cache goes on is
%% erx_blk_sd_card's decision, from the option and what the card reports.
sd_argument({cmd, 16}, Arg, none) ->
    Arg =:= ?SD_BLOCK;
sd_argument({cmd, 49}, Arg, {write, <<Value, Rest/binary>>}) ->
    Offset = (Arg bsr ?SD_EXT_ADDRESS_SHIFT) band (?SD_BLOCK - 1),
    Arg band (?SD_EXT_MIO bor ?SD_EXT_MASK_WRITE bor ?SD_EXT_LENGTH) =:= 0
        andalso Rest =:= <<0:((?SD_BLOCK - 1) * 8)>>
        andalso lists:member({Offset, Value}, [{?SD_PE_FLUSH_CACHE, 1}, {?SD_PE_CACHE_ENABLE, 0},
                                               {?SD_PE_CACHE_ENABLE, 1}]);
sd_argument(_Command, _Arg, _Data) ->
    true.

%% One identification step of erx_blk_sd_card as the command the controller
%% issues: its argument, its cmdtm word, the block size and count for
%% blksizecnt, and whether it uses the data lines. A step the table does not
%% list, whose data disagrees with the table's, or whose argument
%% sd_argument/3 refuses, is refused.
-spec sd_command(term()) -> {ok, sd_command()} | {error, {sd_refused, term()}}.
sd_command(Step) ->
    command_of(sd_plan(Step)).

%% A read of Count sectors, at most Max, from Sector of the identified Card: CMD17 for one,
%% CMD18 with Auto CMD12 for more. The argument is the sector, times 512 on a
%% card addressed in bytes; the card's admission bounds both below 2^32.
-spec sd_read_command(term(), term(), pos_integer(), erx_blk_sd_card:card()) ->
          {ok, sd_command()} | {error, out_of_range | bad_count}.
sd_read_command(Sector, Count, Max, Card) ->
    command_of(sd_read_plan(Sector, Count, Max, Card)).

%% A write of Data, whole sectors and at most Max, from Sector: CMD24 for one, CMD25 with Auto
%% CMD12 for more. The only builder of a command that writes the medium.
-spec sd_write_command(term(), term(), pos_integer(), erx_blk_sd_card:card()) ->
          {ok, sd_command()} | {error, out_of_range | bad_count}.
sd_write_command(Sector, Data, Max, Card) ->
    command_of(sd_write_plan(Sector, Data, Max, Card)).

%% CMD13, SEND_STATUS, to the card's address: a write's check that the card
%% has programmed it, and a flush (docs/design-storage.md, "Reads and writes").
-spec sd_status_command(erx_blk_sd_card:card()) -> {ok, sd_command()}.
sd_status_command(Card) ->
    command_of(sd_status_plan(Card)).

command_of({ok, #sd_plan{command = Command}}) -> {ok, Command};
command_of(Refused) -> Refused.

%% The plans: each builder above as the one value sd_issue/2 issues and
%% sd_feed/3 feeds, so the command issued, the blocks the device process
%% counts and the bytes it writes to `data` all come from the one check.
-spec sd_plan(term()) -> {ok, sd_plan()} | {error, {sd_refused, term()}}.
sd_plan({Kind, Index, Arg}) when ?IS_SD_WORD(Arg) ->
    sd_step(Kind, Index, Arg, none);
sd_plan({Kind, Index, Arg, {read, Size}}) when ?IS_SD_WORD(Arg) ->
    sd_step(Kind, Index, Arg, {read, Size});
sd_plan({Kind, Index, Arg, {write, Block}}) when ?IS_SD_WORD(Arg), is_binary(Block) ->
    sd_step(Kind, Index, Arg, {write, Block});
sd_plan(_Step) ->
    {error, {sd_refused, malformed}}.

sd_step(Kind, Index, Arg, Data) ->
    case {sd_table({Kind, Index}), sd_size(Data)} of
        {{ok, Response, Size}, Size} ->
            case sd_argument({Kind, Index}, Arg, Data) of
                true -> {ok, sd_plan_of(Index, Arg, Response, sd_blocks(Size, 1), sd_feed_of(Data))};
                false -> {error, {sd_refused, {argument, Kind, Index}}}
            end;
        {{ok, _Response, _Other}, _Size} ->
            {error, {sd_refused, {data, Kind, Index}}};
        {refused, _Size} when is_integer(Index) ->
            {error, {sd_refused, {Kind, Index}}};
        {refused, _Size} ->
            {error, {sd_refused, malformed}}
    end.

sd_size(none) -> none;
sd_size({read, Size}) -> {read, Size};
sd_size({write, Block}) -> {write, byte_size(Block)}.

sd_feed_of({write, Block}) -> Block;
sd_feed_of(_Data) -> none.

-spec sd_read_plan(term(), term(), pos_integer(), erx_blk_sd_card:card()) ->
          {ok, sd_plan()} | {error, out_of_range | bad_count}.
sd_read_plan(Sector, Count, Max, Card) ->
    case sd_range(Sector, Count, Max, Card) of
        ok -> {ok, sd_plan_of(sd_index(Count, 17, 18), sd_address(Sector, Card), r1,
                              {read, ?SD_BLOCK, Count}, none)};
        Refused -> Refused
    end.

-spec sd_write_plan(term(), term(), pos_integer(), erx_blk_sd_card:card()) ->
          {ok, sd_plan()} | {error, out_of_range | bad_count}.
sd_write_plan(Sector, Data, Max, Card)
  when is_binary(Data), byte_size(Data) rem ?SD_BLOCK =:= 0 ->
    Count = byte_size(Data) div ?SD_BLOCK,
    case sd_range(Sector, Count, Max, Card) of
        ok -> {ok, sd_plan_of(sd_index(Count, 24, 25), sd_address(Sector, Card), r1,
                              {write, ?SD_BLOCK, Count}, Data)};
        Refused -> Refused
    end;
sd_write_plan(_Sector, _Data, _Max, _Card) ->
    {error, bad_count}.

-spec sd_status_plan(erx_blk_sd_card:card()) -> {ok, sd_plan()}.
sd_status_plan(#{rca := Rca}) ->
    {ok, sd_plan_of(13, Rca bsl 16, r1, none, none)}.

%% The board probe's deliberate data timeout (docs/design-storage.md, "The board probe";
%% erx_blk_sd_probe): CMD13 to the card's address, issued as a read of one block. CMD13 is
%% an addressed command with no data (Physical Layer 4.7.4, p.103), so the card answers its
%% status on the command line and sends nothing on DAT, while the controller, told that
%% data is present and flows from the card (Host Controller 2.2.5, p.42, and 2.2.6, p.46),
%% waits for a block until its data timeout counter runs out and raises Data Timeout Error,
%% a read data timeout (2.2.19, p.84). The direction is read, so the controller never
%% drives the data lines, and CMD13 changes no state of the card.
-spec sd_probe_timeout_plan(erx_blk_sd_card:card()) -> {ok, sd_plan()}.
sd_probe_timeout_plan(#{rca := Rca}) ->
    {ok, sd_plan_of(13, Rca bsl 16, r1, {read, ?SD_BLOCK, 1}, none)}.

%% What the device process waits for after the issue: the response it reads
%% and the data phase, the block size and count.
-spec sd_shape(sd_plan()) -> #{response := none | r1 | r1b | r2 | r3,
                               data := none | {read | write, pos_integer(), pos_integer()}}.
sd_shape(#sd_plan{response = Response, data = Data}) ->
    #{response => Response, data => Data}.

%% Whether Count sectors from Sector are one request on Card, at most Max, the SD
%% transport's own limit (erx_blk_sd_host:max_sectors/1).
sd_range(Sector, Count, Max, #{sectors := Sectors}) ->
    erx_blk_request:range(Sector, Count, Max, Sectors).

sd_blocks(none, _Count) -> none;
sd_blocks({Direction, Size}, Count) -> {Direction, Size, Count}.

sd_index(1, Single, _Multiple) -> Single;
sd_index(_Count, _Single, Multiple) -> Multiple.

sd_address(Sector, #{addressing := byte}) -> Sector * ?SD_BLOCK;
sd_address(Sector, #{addressing := block}) -> Sector.

sd_plan_of(Index, Arg, Response, Blocks, Feed) ->
    #sd_plan{command = sd_build(Index, Arg, Response, Blocks, auto_cmd12), response = Response, data = Blocks,
             feed = Feed}.

%% The command: the cmdtm word from the generated field macros, transfer mode
%% and command, DMA always off; blksizecnt for a data command. Stop is
%% auto_cmd12 for SD memory, whose multiple-block transfer needs Auto CMD12, and
%% no_stop for the I/O card, whose counted CMD53 does not.
sd_build(Index, Arg, Response, Blocks, Stop) ->
    {Resp, Crc, IndexCheck} = sd_response(Response),
    Data = case Blocks of none -> 0; _ -> 1 end,
    Command = ?ERX_HW_SDHCI_CMDTM_CMD_INDEX_PUT(Index)
        bor ?ERX_HW_SDHCI_CMDTM_CMD_TYPE_PUT(?ERX_HW_SDHCI_CMDTM_CMD_TYPE_NORMAL)
        bor ?ERX_HW_SDHCI_CMDTM_CMD_RESP_PUT(Resp)
        bor ?ERX_HW_SDHCI_CMDTM_CMD_CRC_PUT(Crc)
        bor ?ERX_HW_SDHCI_CMDTM_CMD_INDEX_CHECK_PUT(IndexCheck)
        bor ?ERX_HW_SDHCI_CMDTM_CMD_DATA_PUT(Data),
    #{argument => Arg, word => Command bor sd_mode(Blocks, Stop), blksizecnt => sd_blksizecnt(Blocks),
      dat => Blocks =/= none orelse Response =:= r1b}.

sd_response(none) -> {?ERX_HW_SDHCI_CMDTM_CMD_RESP_NONE, 0, 0};
sd_response(r2) -> {?ERX_HW_SDHCI_CMDTM_CMD_RESP_BITS136, 1, 0};
sd_response(r3) -> {?ERX_HW_SDHCI_CMDTM_CMD_RESP_BITS48, 0, 0};
sd_response(r1) -> {?ERX_HW_SDHCI_CMDTM_CMD_RESP_BITS48, 1, 1};
sd_response(r1b) -> {?ERX_HW_SDHCI_CMDTM_CMD_RESP_BITS48_BUSY, 1, 1}.

%% The transfer mode (sdhci.c:1730-1743): block count enabled for every data
%% command, multiple blocks and Auto CMD12 for more than one, the direction;
%% TRNS_DMA is never set, and erx_device:command/2 refuses a word that sets it.
sd_mode(none, _Stop) ->
    0;
sd_mode({Direction, _Size, Count}, Stop) ->
    Multiple = case Count of 1 -> 0; _ -> 1 end,
    Read = case Direction of read -> 1; write -> 0 end,
    AutoCmd12 = case Stop of auto_cmd12 -> Multiple; no_stop -> 0 end,
    ?ERX_HW_SDHCI_CMDTM_TRNS_BLK_CNT_EN_PUT(1)
        bor ?ERX_HW_SDHCI_CMDTM_TRNS_MULTI_PUT(Multiple)
        bor ?ERX_HW_SDHCI_CMDTM_TRNS_ACMD12_PUT(AutoCmd12)
        bor ?ERX_HW_SDHCI_CMDTM_TRNS_READ_PUT(Read).

sd_blksizecnt(none) ->
    none;
sd_blksizecnt({_Direction, Size, Count}) ->
    ?ERX_HW_SDHCI_BLKSIZECNT_BLKSIZE_PUT(Size) bor ?ERX_HW_SDHCI_BLKSIZECNT_BLKCNT_PUT(Count).

%% The issue (facts record, "Issuing a command") of a plan the builders above
%% made: present until the inhibits the command needs clear, for at most
%% INHIBIT_US; `interrupt`'s one-to-clear bits, so that no status an earlier command
%% left before the issue reaches this one's wait (one it raises later still can); blksizecnt for a data command; arg; then the cmdtm
%% word, the one write erx_device:command/2 makes. Each write is spaced by
%% erx_blk_sd_regs.
%% An inhibited command touches nothing but `present`.
%% A handle of kind sdio is refused before any access, as sdio_issue/2 refuses one of kind sd.
-spec sd_issue(erx_blk_sd_regs:regs(), sd_plan()) ->
          {ok, erx_blk_sd_regs:regs()} | {error, {device, inhibit} | {sd_refused, kind}}.
sd_issue(Regs, #sd_plan{command = Command}) ->
    case erx_blk_sd_regs:kind(Regs) of
        sd -> issue(Regs, Command);
        _Other -> {error, {sd_refused, kind}}
    end.

issue(Regs, #{argument := Arg, word := Word, blksizecnt := BlkSizeCnt, dat := Dat}) ->
    Dev = erx_blk_sd_regs:device(Regs),
    case sd_wait_inhibit(Dev, Dat, erlang:monotonic_time(microsecond) + ?INHIBIT_US) of
        ok ->
            Cleared = erx_blk_sd_regs:write(Regs, interrupt, erx_blk_sd_host:ack_mask()),
            Sized = case BlkSizeCnt of
                        none -> Cleared;
                        _ -> erx_blk_sd_regs:write(Cleared, blksizecnt, BlkSizeCnt)
                    end,
            Argued = erx_blk_sd_regs:write(Sized, arg, Arg),
            {ok, erx_blk_sd_regs:spaced(Argued, fun() -> erx_device:command(Dev, Word) end)};
        inhibited ->
            {error, {device, inhibit}}
    end.

sd_wait_inhibit(Dev, Dat, Until) ->
    case erx_blk_sd_host:inhibited(erx_device:read(Dev, present), Dat) of
        false -> ok;
        true ->
            case erlang:monotonic_time(microsecond) >= Until of
                true -> inhibited;
                false -> sd_wait_inhibit(Dev, Dat, Until)
            end
    end.

%% Block Index of a write plan's data into `data` at a buffer write ready:
%% 128 words in one FIFO run, the first byte in the low byte of the first word
%% (facts record, "PIO data transfer"), a sub-binary of the plan's bytes. The
%% data port is exempt from the spacing. A block the plan does not hold is
%% refused before any write.
-spec sd_feed(erx_blk_sd_regs:regs(), sd_plan(), term()) -> ok | {error, {feed, term()}}.
sd_feed(Regs, #sd_plan{data = {write, Size, Count}, feed = Feed}, Index)
  when is_integer(Index), Index >= 0, Index < Count ->
    Dev = erx_blk_sd_regs:device(Regs),
    erx_device:write_fifo(Dev, data, binary:part(Feed, Index * Size, Size));
sd_feed(_Regs, _Plan, Index) ->
    {error, {feed, Index}}.

%%% The SDIO card

%% The SDIO table (docs/design-wifi.md, "Commands go through erx_blk_write"):
%% the commands the SDIO host issues to the legacy controller's I/O card, each
%% with the response the controller takes. R4, CMD5's I/O OCR, has neither CRC
%% nor index, as R3; R5 and R6 have R1's form; CMD7's R1b adds busy on DAT0
%% (FreeBSD mmcreg.h:87-94). The arguments are the SDIO Simplified
%% Specification's (Part E1 version 3.00, "SDIO" below): CMD5's S18R in bit 24
%% and I/O OCR in 23:0 (3.2, Figure 3-4, p.23). CMD52's and CMD53's arguments
%% are the layouts erx_sdio_cmd52_argument and erx_sdio_cmd53_argument of
%% abi/formats/sdio.txt (5.1, Figure 5-1, p.35; 5.3, Figure 5-4, p.38), which
%% erx_abi_layout encodes (sdio_argument/2), and whose ranges' largest values
%% bound the plan's guards and its step type.
%% A step this table does not build is refused, so no SD memory command
%% reaches the I/O card, and sdio_issue/2 issues only on a record of kind sdio.
%% A byte-mode CMD53 carries 1 to 512 bytes, 512 written as a count of 0; a
%% block-mode one 1 to 511 blocks, since a count of 0 is the transfer that only
%% an abort ends, which the table never builds (SDIO Table 5-3, p.39). 2,048
%% bytes is the largest block a function's block size register names (SDIO
%% Table 6-2, p.49; Table 6-4, p.55).
-define(SDIO_BYTES_MAX, 512).
-define(SDIO_BLOCKS_MAX, ?ERX_SDIO_CMD53_ARGUMENT_ARGUMENT_COUNT_MAX).
-define(SDIO_BLOCK_SIZE_MAX, 2048).
%% CMD5's argument is a part of the 3.3 V window, OCR bits 20 and 21 (3.2-3.3 V
%% and 3.3-3.4 V, SDIO Table 3-1, p.23), the slot's only voltage; S18R, bit 24,
%% the request to switch to 1.8 V, is outside it, so no CMD5 the table builds
%% asks for 1.8 V or another voltage.
-define(SDIO_OCR_3V3, 16#00300000).
-define(IS_SDIO_RANGE(V, Max), (is_integer(V) andalso V >= 0 andalso V =< Max)).
-define(IS_SDIO_CMD52(Fn, Addr), (?IS_SDIO_RANGE(Fn, ?ERX_SDIO_CMD52_ARGUMENT_ARGUMENT_FUNCTION_MAX)
                                  andalso ?IS_SDIO_RANGE(Addr, ?ERX_SDIO_CMD52_ARGUMENT_ARGUMENT_ADDRESS_MAX))).
-define(IS_SDIO_CMD53(Fn, Addr), (?IS_SDIO_RANGE(Fn, ?ERX_SDIO_CMD53_ARGUMENT_ARGUMENT_FUNCTION_MAX)
                                  andalso ?IS_SDIO_RANGE(Addr, ?ERX_SDIO_CMD53_ARGUMENT_ARGUMENT_ADDRESS_MAX))).
-define(IS_SDIO_BLOCK_SIZE(Size), (is_integer(Size) andalso Size >= 1 andalso Size =< ?SDIO_BLOCK_SIZE_MAX)).
-define(IS_SDIO_BLOCKS(Size, Count), (?IS_SDIO_BLOCK_SIZE(Size)
                                      andalso is_integer(Count) andalso Count >= 1 andalso Count =< ?SDIO_BLOCKS_MAX)).

%% One SDIO command as the caller names it. A CMD53 read names its data as
%% `{bytes, N}` or `{blocks, Size, Count}`; a write gives the bytes, in byte
%% mode or as Count blocks of Size.
-type sdio_function() :: 0..?ERX_SDIO_CMD52_ARGUMENT_ARGUMENT_FUNCTION_MAX.
-type sdio_address() :: 0..?ERX_SDIO_CMD52_ARGUMENT_ARGUMENT_ADDRESS_MAX.
-type sdio_step() :: {io_send_op_cond, non_neg_integer()}
                   | send_relative_addr
                   | {select, 1..16#FFFF}
                   | {direct, read, sdio_function(), sdio_address()}
                   | {direct, write, sdio_function(), sdio_address(), byte()}
                   | {extended, read, sdio_function(), sdio_address(), incr | fixed,
                      {bytes, 1..512} | {blocks, pos_integer(), 1..511}}
                   | {extended, write, sdio_function(), sdio_address(), incr | fixed,
                      {bytes, binary()} | {blocks, pos_integer(), binary()}}.

%% A command ready to issue on an I/O card, made only by sdio_plan/1: the
%% built command, the response, the data phase, and a write's bytes, which
%% sdio_feed/3 alone writes to `data`.
-record(sdio_plan, {command :: sd_command(), response :: r4 | r5 | r6 | r1b,
                    data :: none | {read | write, pos_integer(), pos_integer()},
                    feed = none :: none | binary()}).
-opaque sdio_plan() :: #sdio_plan{}.

-spec sdio_plan(term()) -> {ok, sdio_plan()} | {error, {sdio_refused, term()}}.
sdio_plan({io_send_op_cond, Ocr}) when is_integer(Ocr), Ocr >= 0, Ocr band (bnot ?SDIO_OCR_3V3) =:= 0 ->
    {ok, sdio_plan_of(5, Ocr, r4, none, none)};
sdio_plan(send_relative_addr) ->
    {ok, sdio_plan_of(3, 0, r6, none, none)};
sdio_plan({select, Rca}) when is_integer(Rca), Rca >= 1, Rca =< 16#FFFF ->
    {ok, sdio_plan_of(7, Rca bsl 16, r1b, none, none)};
sdio_plan({direct, read, Fn, Addr}) when ?IS_SDIO_CMD52(Fn, Addr) ->
    {ok, sdio_plan_of(52, sdio_direct(read, Fn, Addr, 0), r5, none, none)};
sdio_plan({direct, write, Fn, Addr, Byte})
  when ?IS_SDIO_CMD52(Fn, Addr), ?IS_SDIO_RANGE(Byte, ?ERX_SDIO_CMD52_ARGUMENT_ARGUMENT_DATA_MAX) ->
    {ok, sdio_plan_of(52, sdio_direct(write, Fn, Addr, Byte), r5, none, none)};
sdio_plan({extended, Direction, Fn, Addr, Mode, Data})
  when (Direction =:= read orelse Direction =:= write), ?IS_SDIO_CMD53(Fn, Addr),
       (Mode =:= incr orelse Mode =:= fixed) ->
    case sdio_extent(Direction, Data) of
        {ok, Extent, Blocks, Feed} ->
            Arg = sdio_argument(erx_sdio_cmd53_argument,
                                Extent#{write => sdio_write(Direction), function => Fn,
                                        increment => sdio_increment(Mode), address => Addr}),
            {ok, sdio_plan_of(53, Arg, r5, Blocks, Feed)};
        refused ->
            {error, {sdio_refused, {length, Direction}}}
    end;
sdio_plan(_Step) ->
    {error, {sdio_refused, malformed}}.

%% A CMD53's data: the argument's block_mode and count ranges, the controller's
%% block size and count, and the bytes a write feeds.
sdio_extent(read, {bytes, N}) when is_integer(N), N >= 1, N =< ?SDIO_BYTES_MAX ->
    {ok, #{block_mode => 0, count => N rem ?SDIO_BYTES_MAX}, {read, N, 1}, none};
sdio_extent(write, {bytes, Bytes}) when is_binary(Bytes), byte_size(Bytes) >= 1,
                                        byte_size(Bytes) =< ?SDIO_BYTES_MAX ->
    N = byte_size(Bytes),
    {ok, #{block_mode => 0, count => N rem ?SDIO_BYTES_MAX}, {write, N, 1}, Bytes};
sdio_extent(read, {blocks, Size, Count}) when ?IS_SDIO_BLOCKS(Size, Count) ->
    {ok, #{block_mode => 1, count => Count}, {read, Size, Count}, none};
sdio_extent(write, {blocks, Size, Bytes}) when is_integer(Size), Size >= 1, is_binary(Bytes),
                                               byte_size(Bytes) rem Size =:= 0,
                                               ?IS_SDIO_BLOCKS(Size, byte_size(Bytes) div Size) ->
    Count = byte_size(Bytes) div Size,
    {ok, #{block_mode => 1, count => Count}, {write, Size, Count}, Bytes};
sdio_extent(_Direction, _Data) ->
    refused.

-doc """
How a CMD53 moves Len bytes on a function whose programmed block size is Size,
or none when no block size was programmed: in byte mode when Len is 1 to both
the wire's 512 bytes and Size; else in block mode as Count whole blocks of
Size, Count 1 to 511; refused when neither holds, and for anything but such
integers. sdio_plan/1's extents admit exactly what this answers, so a step this
decides is never refused by the table, and the SDIO host's run and the `sdio`
request check (erx_sdio:check/2) both ask it.
""".
-spec sdio_mode(term(), term()) -> bytes | {blocks, pos_integer(), pos_integer()} | refused.
sdio_mode(Len, none) when is_integer(Len), Len >= 1, Len =< ?SDIO_BYTES_MAX ->
    bytes;
sdio_mode(Len, Size) when is_integer(Len), Len >= 1, Len =< ?SDIO_BYTES_MAX, ?IS_SDIO_BLOCK_SIZE(Size),
                          Len =< Size ->
    bytes;
sdio_mode(Len, Size) when is_integer(Len), Len >= 1, ?IS_SDIO_BLOCK_SIZE(Size), Len rem Size =:= 0,
                          Len div Size =< ?SDIO_BLOCKS_MAX ->
    {blocks, Size, Len div Size};
sdio_mode(_Len, _Size) ->
    refused.

-doc """
Whether Size is a block size a function may be given on a controller whose
largest block is Largest: 1 to the smaller of the register's 2,048 bytes and
Largest (docs/design-wifi.md, "The `sdio` interface").
""".
-spec sdio_block_size(term(), pos_integer()) -> boolean().
sdio_block_size(Size, Largest) ->
    ?IS_SDIO_BLOCK_SIZE(Size) andalso Size =< Largest.

%% A CMD52 never asks to read after its write: the R5 of a write carries the
%% byte written.
sdio_direct(Direction, Fn, Addr, Byte) ->
    sdio_argument(erx_sdio_cmd52_argument,
                  #{write => sdio_write(Direction), function => Fn, read_after_write => 0,
                    address => Addr, data => Byte}).

%% An argument word from its layout's ranges. The plan's guards have bounded
%% every value, so the encoder refuses none.
sdio_argument(Layout, Ranges) ->
    <<Argument:32/little>> = erx_abi_layout:encode(Layout, #{argument => Ranges}),
    Argument.

sdio_write(read) -> 0;
sdio_write(write) -> 1.

sdio_increment(incr) -> 1;
sdio_increment(fixed) -> 0.

%% Every SDIO command, built without Auto CMD12: a counted CMD53 needs no stop
%% command, and the others move no data.
sdio_plan_of(Index, Arg, Response, Blocks, Feed) ->
    #sdio_plan{command = sd_build(Index, Arg, sd_response_class(Response), Blocks, no_stop),
               response = Response, data = Blocks, feed = Feed}.

sd_response_class(r4) -> r3;
sd_response_class(r5) -> r1;
sd_response_class(r6) -> r1;
sd_response_class(r1b) -> r1b.

-doc "The built command of an SDIO plan, which the tests read.".
-spec sdio_command(sdio_plan()) -> sd_command().
sdio_command(#sdio_plan{command = Command}) ->
    Command.

-doc "What the SDIO host waits for after the issue: the response and the data phase.".
-spec sdio_shape(sdio_plan()) -> #{response := r4 | r5 | r6 | r1b,
                                   data := none | {read | write, pos_integer(), pos_integer()}}.
sdio_shape(#sdio_plan{response = Response, data = Data}) ->
    #{response => Response, data => Data}.

-doc """
Issues Plan on a handle whose record is of kind sdio, as sd_issue/2 issues an
SD plan; a handle of any other kind is refused before any access.
""".
-spec sdio_issue(erx_blk_sd_regs:regs(), sdio_plan()) ->
          {ok, erx_blk_sd_regs:regs()} | {error, {device, inhibit} | {sdio_refused, kind}}.
sdio_issue(Regs, #sdio_plan{command = Command}) ->
    case erx_blk_sd_regs:kind(Regs) of
        sdio -> issue(Regs, Command);
        _Other -> {error, {sdio_refused, kind}}
    end.

-doc """
Block Index of a CMD53 write plan's bytes into `data`, in whole 32-bit words,
the last padded with zeros: the data port takes only whole words, and the
controller keeps a block's bytes alone, ignoring the excess of the last write
(Host Controller 1.7.1 (8), p.7).
""".
-spec sdio_feed(erx_blk_sd_regs:regs(), sdio_plan(), term()) -> ok | {error, {feed, term()}}.
sdio_feed(Regs, #sdio_plan{data = {write, Size, Count}, feed = Feed}, Index)
  when is_integer(Index), Index >= 0, Index < Count ->
    Block = binary:part(Feed, Index * Size, Size),
    Pad = (4 - Size rem 4) rem 4,
    erx_device:write_fifo(erx_blk_sd_regs:device(Regs), data, <<Block/binary, 0:(Pad * 8)>>);
sdio_feed(_Regs, _Plan, Index) ->
    {error, {feed, Index}}.

%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_blk_sd_host).
-moduledoc """
The SD host controller's pure core (docs/design-storage.md, "The SD host
controller"): the decode of the `interrupt` word into a closed set of
events, the clock divider the controller's version gives, one identification command's wait
(command/1 and command_step/2), and one request's transfer as a state
machine with the transport contract's deadlines (erx_blk_request:issue_by/1
and answer_by/1), and the request limit (max_sectors/1). Nothing here
touches a device; the device process, erx_blk_sd, reads and writes the
registers, performs the actions and hands back the events. Tested and fuzzed on the
host (test/erlang/erx_blk_sd_host_tests.erl and erx_blk_sd_fuzz.erl).

A transfer is new/1 and then step/3, each event with the time it is taken
at, or step/2 for an event that carries its time. Its events:

* `{start, Now}`, the device process's offer to issue the request;
* `{tick, Now}`, the request's timer;
* `{command_complete, R1}`, with `resp0` read at that event;
* `buffer_read_ready` and `buffer_write_ready`;
* `{transfer_complete, AutoR1}`, with `resp3`, where the controller leaves
  Auto CMD12's R1 (Host Controller p.48), read at that event;
* `{error, Name}`, an error bit of decode/1;
* `{polled, Block}`, a cache flush's poll: the 512 bytes of the Performance
  Enhancement register set just read, which this core parses;
* `space`, a write's Buffer Write Enable read set in `present`
  (write_space/1) after an `await_space` action.

Its actions: `{issue, transfer}`, the request's own CMD17, CMD18, CMD24 or
CMD25, or a cache flush's CMD49, which erx_blk_write builds; `{issue, status}`,
CMD13, and `{issue, poll}`, a cache flush's CMD48, which erx_blk_write builds too;
`read_block`, 128 words from `data`; `read_poll`, a poll's 128 words from
`data`, handed back as `{polled, Block}`; `await_space`, `present` read until
Buffer Write Enable is set, at most a bounded number of reads, handed back as
`space` when it is and dropped when it is not, so the next buffer write ready
interrupt asks again; `{write_block, Index}`, the request's block Index into
`data`; and at the end exactly one of `{answer, ok}`,
`{answer, {error, {device, deadline}}}` for a request whose allowance no
longer ends within blk_answer_ms of its acceptance, never issued, or
`{fail, Detail}`, after which the device process ends. Times are monotonic milliseconds.
""".

-export([decode/1, ack_mask/0, enable_mask/0, signalling/1, divider/2]).
-export([inhibited/2, dat0_high/1, base_clock/2, timeout_counter/1, version/1]).
-export([spec_version/1, supply/2, timing/4, write_space/1, space_ack/0]).
-export([command/1, command_step/2, awaited/1]).
-export([new/1, step/2, step/3, phase/1, deadline/1, dirty/2, flush_kind/1]).
-export([max_sectors/1]).

-export_type([event/0, interrupt_event/0, transfer/0, request/0, action/0, command/0, command_action/0]).
-export_type([base/0]).

-include("generated/erx_abi.hrl").
-include("generated/erx_hw_sdhci.hrl").

%% The divisors of the base clock each divided clock mode offers (Host Controller 2.2.15,
%% pp.68-69): from version 3.00 the 10-bit mode, every even divisor up to 2046
%% (SDHCI_300_MAX_DIVIDER); before it the 8-bit mode, a power of two up to 256.
-define(DIVISORS_10BIT, lists:seq(2, 2046, 2)).
-define(DIVISORS_8BIT, [1 bsl N || N <- lists:seq(1, 8)]).

%% A controller's base clock as its divider takes it: the rate in hertz and the
%% specification version code of its Host Controller Version register, which picks the
%% divided clock mode (Host Controller 2.3.16, p.138: 1 is 2.00, 2 is 3.00).
-type base() :: #{hz := pos_integer(), version := 0..255}.
%% The SD block, and the blocks one ADMA2 entry moves, 32 KiB (docs/design-device-dma.md, the
%% ADMA2 table's row of the plans).
-define(BLOCK_BYTES, 512).
-define(ADMA2_ENTRY_BLOCKS, 64).
-define(SIGNALLING_1V8, ?ERX_HW_SDHCI_CONTROL2_S18_ENABLE_MASK).
%% Card status bits of an R1 response, which the card sends and no register holds.
-define(R1_OUT_OF_RANGE, 16#80000000).
-define(R1_STATE_TRAN, 4).
-define(R1_READY_FOR_DATA, 16#100).
-define(IS_WORD(W), (is_integer(W) andalso W >= 0 andalso W =< 16#FFFFFFFF)).
%% The data timeout counter's law: value C gives 2^(13 + C) periods of the timeout clock
%% (Host Controller 2.2.16, p.73). The longest busy a read, a write or a flush may meet is the
%% card's cache flush, 1 s (Physical Layer 4.17, p.179); a write's are at most 500 ms
%% (4.6.2.2). An erase is bounded apart (docs/design-storage.md, "Data model").
-define(TIMEOUT_PERIODS_EXPONENT, 13).
-define(LONGEST_BUSY_US, 1000000).
-define(MAX_CURRENT_STEP_MA, 4).

-type error_name() :: command_timeout | command_crc | command_end_bit | command_index
                    | data_timeout | data_crc | data_end_bit | current_limit
                    | auto_cmd | adma | tuning | response | error_interrupt
                    | {vendor, 28..31}.
-type interrupt_event() :: command_complete | transfer_complete | buffer_write_ready
                         | buffer_read_ready | {error, error_name()}.
-type event() :: {start, integer()} | {tick, integer()}
               | {command_complete, term()} | {transfer_complete, term()}
               | buffer_read_ready | buffer_write_ready | {error, error_name()}
               | {polled, binary()} | space.
%% A flush carries the card's cache as the start left it and whether a write was issued
%% since the last flush answered ok (dirty/2).
-type request() :: #{op := read | write, sector := non_neg_integer(),
                     count := pos_integer(), capacity := pos_integer(),
                     accepted := integer()}
                 | #{op := flush, accepted := integer(), cache := on | off, dirty := boolean()}.
-type action() :: {issue, transfer | status | poll} | read_block | read_poll | await_space
                | {write_block, non_neg_integer()} | {answer, ok}
                | {answer, {error, {device, deadline}}} | {fail, term()}.
-type phase() :: waiting | command | data | status | flush_write | flush_block
               | flush_poll | flush_read | done.

%% One request: moved counts the blocks through `data` so far. flush is what a flush
%% does once issued (kind_of/1); polled is a cache flush's last poll: none before its
%% block, reading while the block is read, then whether the card still flushes.
-record(transfer, {phase = waiting :: phase(),
                   op :: read | write | flush,
                   count = 0 :: non_neg_integer(),
                   last = false :: boolean(),
                   accepted :: integer(),
                   issue_by :: integer(),
                   moved = 0 :: non_neg_integer(),
                   flush = status :: clean | status | cache,
                   polled = none :: none | reading | boolean()}).
-opaque transfer() :: #transfer{}.

%% One identification command's wait (command/1): whether command complete, the response,
%% has come, and what its data track still awaits: none for a command with no data track,
%% [] once its data track is done.
-record(wait, {response = waiting :: waiting | taken,
                  data = none :: none | [interrupt_event()]}).
-opaque command() :: #wait{}.
-type command_action() :: read_response | read_block | write_block.

%%% The interrupt word

-doc """
The `interrupt` word as events, errors first, then command complete, the
buffer events and transfer complete, so a word carrying an error fails the
transfer before anything acts on its data. A word of zero or all ones is
not this controller's, `none` (facts record, "Interrupts"). Normal bits
other than the four the transfer uses (block gap, DMA, card insertion and
removal, card interrupt, INT_A to INT_C, re-tuning, FX event) are not
events: the driver arms no DMA, forces the card present and offers none of
the rest. Bit 15, error interrupt, is an event only when no error bit
says which error it was (Host Controller p.30-35).
""".
-spec decode(term()) -> none | [interrupt_event()].
decode(0) ->
    none;
decode(16#FFFFFFFF) ->
    none;
decode(Word) when ?IS_WORD(Word) ->
    Errors = [{error, Name} || {Mask, Name} <- error_bits(), Word band Mask =/= 0],
    Summary = [{error, error_interrupt} || Errors =:= [], Word band ?ERX_HW_SDHCI_INTERRUPT_ERROR_MASK =/= 0],
    Normal = [Event || {Mask, Event} <- [{?ERX_HW_SDHCI_INTERRUPT_RESPONSE_MASK, command_complete},
                                         {?ERX_HW_SDHCI_INTERRUPT_SPACE_AVAIL_MASK, buffer_write_ready},
                                         {?ERX_HW_SDHCI_INTERRUPT_DATA_AVAIL_MASK, buffer_read_ready},
                                         {?ERX_HW_SDHCI_INTERRUPT_DATA_END_MASK, transfer_complete}],
                       Word band Mask =/= 0],
    Errors ++ Summary ++ Normal;
decode(_) ->
    none.

%% The error bits from the lowest, each with its name: the error fields of
%% INTERRUPT in hw/svd/sdhci/sdhci.svd (Host Controller 2.2.19, p.82-85), the
%% four vendor bits of VENDOR_ERR one by one.
error_bits() ->
    [{?ERX_HW_SDHCI_INTERRUPT_TIMEOUT_MASK, command_timeout},
     {?ERX_HW_SDHCI_INTERRUPT_CRC_MASK, command_crc},
     {?ERX_HW_SDHCI_INTERRUPT_END_BIT_MASK, command_end_bit},
     {?ERX_HW_SDHCI_INTERRUPT_INDEX_MASK, command_index},
     {?ERX_HW_SDHCI_INTERRUPT_DATA_TIMEOUT_MASK, data_timeout},
     {?ERX_HW_SDHCI_INTERRUPT_DATA_CRC_MASK, data_crc},
     {?ERX_HW_SDHCI_INTERRUPT_DATA_END_BIT_MASK, data_end_bit},
     {?ERX_HW_SDHCI_INTERRUPT_BUS_POWER_MASK, current_limit},
     {?ERX_HW_SDHCI_INTERRUPT_ACMD12ERR_MASK, auto_cmd},
     {?ERX_HW_SDHCI_INTERRUPT_ADMAERR_MASK, adma},
     {?ERX_HW_SDHCI_INTERRUPT_TUNEERR_MASK, tuning},
     {?ERX_HW_SDHCI_INTERRUPT_RESP_ERR_MASK, response}
     | [{1 bsl Bit, {vendor, Bit}}
        || Bit <- lists:seq(?ERX_HW_SDHCI_INTERRUPT_VENDOR_ERR_SHIFT,
                            ?ERX_HW_SDHCI_INTERRUPT_VENDOR_ERR_SHIFT + ?ERX_HW_SDHCI_INTERRUPT_VENDOR_ERR_WIDTH - 1)]].

-doc """
The bits of an `interrupt` word the device process writes back to clear
them: every one-to-clear field of INTERRUPT. The rest (card interrupt,
INT_A to INT_C, re-tuning and the error summary) follow their sources and
are read-only, so erx_device:write/3 refuses a word that sets them.
""".
-spec ack_mask() -> 0..16#FFFFFFFF.
ack_mask() ->
    lists:foldl(fun(Mask, Acc) -> Mask bor Acc end, 0, [Mask || {Mask, _Name} <- clear_bits()]).

-doc """
The status and signal enable word, written to both `irpt_mask` and
`irpt_en` at the start, whose fields lie as INTERRUPT's (Host Controller
2.2.20-2.2.23, p.86-93): the enable of every status the device process can
clear, the statuses decode/1 turns into events: command complete, the two
buffer events, transfer complete and every error. Block gap, DMA and card
insertion and removal are cleared when seen but not enabled, since the
driver arms no DMA and forces the card present; a status that follows its
source is never enabled, so no level the driver cannot clear holds the line.
""".
-spec enable_mask() -> 0..16#FFFFFFFF.
enable_mask() ->
    lists:foldl(fun(Mask, Acc) -> Mask bor Acc end, 0,
                [?ERX_HW_SDHCI_IRPT_MASK_RESPONSE_MASK, ?ERX_HW_SDHCI_IRPT_MASK_DATA_END_MASK,
                 ?ERX_HW_SDHCI_IRPT_MASK_SPACE_AVAIL_MASK, ?ERX_HW_SDHCI_IRPT_MASK_DATA_AVAIL_MASK,
                 ?ERX_HW_SDHCI_IRPT_MASK_TIMEOUT_MASK, ?ERX_HW_SDHCI_IRPT_MASK_CRC_MASK,
                 ?ERX_HW_SDHCI_IRPT_MASK_END_BIT_MASK, ?ERX_HW_SDHCI_IRPT_MASK_INDEX_MASK,
                 ?ERX_HW_SDHCI_IRPT_MASK_DATA_TIMEOUT_MASK, ?ERX_HW_SDHCI_IRPT_MASK_DATA_CRC_MASK,
                 ?ERX_HW_SDHCI_IRPT_MASK_DATA_END_BIT_MASK, ?ERX_HW_SDHCI_IRPT_MASK_BUS_POWER_MASK,
                 ?ERX_HW_SDHCI_IRPT_MASK_ACMD12ERR_MASK, ?ERX_HW_SDHCI_IRPT_MASK_ADMAERR_MASK,
                 ?ERX_HW_SDHCI_IRPT_MASK_TUNEERR_MASK, ?ERX_HW_SDHCI_IRPT_MASK_RESP_ERR_MASK,
                 ?ERX_HW_SDHCI_IRPT_MASK_VENDOR_ERR_MASK]).

%% INTERRUPT's one-to-clear fields: the normal ones, then error_bits/0's.
clear_bits() ->
    [{?ERX_HW_SDHCI_INTERRUPT_RESPONSE_MASK, command_complete},
     {?ERX_HW_SDHCI_INTERRUPT_DATA_END_MASK, transfer_complete},
     {?ERX_HW_SDHCI_INTERRUPT_BLOCK_GAP_MASK, block_gap},
     {?ERX_HW_SDHCI_INTERRUPT_DMA_END_MASK, dma},
     {?ERX_HW_SDHCI_INTERRUPT_SPACE_AVAIL_MASK, buffer_write_ready},
     {?ERX_HW_SDHCI_INTERRUPT_DATA_AVAIL_MASK, buffer_read_ready},
     {?ERX_HW_SDHCI_INTERRUPT_CARD_INSERT_MASK, card_insert},
     {?ERX_HW_SDHCI_INTERRUPT_CARD_REMOVE_MASK, card_remove}
     | error_bits()].

%%% Register values the start and the issue decide on

-doc """
The 3.3 V supply in mA the card's check is held to, and its source
(docs/design-storage.md, "High speed", input 1): `{platform, Platform}` when
the platform record's row for the controller states the slot's supply,
Platform mA, and otherwise `{register, Supply}`, the Maximum Current for 3.3 V
VDD1 of the Maximum Current Capabilities word at `0x48`, bits 7-0 in steps of
4 mA (Host Controller 2.2.27, Table 2-38, p.111), 0 when the controller states
none or the read gave no word. The register is what the controller reports,
not the slot's supply.
""".
-spec supply(term(), pos_integer() | undefined) -> {platform | register, non_neg_integer()}.
supply(_MaxCurrent, Platform) when is_integer(Platform), Platform > 0 ->
    {platform, Platform};
supply(MaxCurrent, undefined) when ?IS_WORD(MaxCurrent) ->
    {register, ?ERX_HW_SDHCI_MAX_CURRENT_VDD_330_GET(MaxCurrent) * ?MAX_CURRENT_STEP_MA};
supply(_MaxCurrent, undefined) ->
    {register, 0}.

-doc """
The timing the start may try (docs/design-storage.md, "High speed", inputs 1
and 2), from `capabilities`, the Maximum Current Capabilities word at `0x48`
and `control0` as step 1 of the start reads it, before the reset for all, and
Platform, the platform record's figure for the slot's 3.3 V supply in mA or
`undefined` (supply/2): `{default, host}` when the controller does not offer
high speed (bit 21, CAN_DO_HISPD) or the supply is 0; `{default, restart}`
when an earlier start of this power-on set the high-speed enable (HISPD);
otherwise `{high_speed, Supply}` with the supply in mA. A value that is not a
word gives `{default, host}`.
""".
-spec timing(term(), term(), term(), pos_integer() | undefined) ->
          {high_speed, pos_integer()} | {default, host | restart}.
timing(Capabilities, MaxCurrent, Control0, Platform) when ?IS_WORD(Capabilities), ?IS_WORD(MaxCurrent),
                                                          ?IS_WORD(Control0) ->
    {_Source, Supply} = supply(MaxCurrent, Platform),
    if
        Capabilities band ?ERX_HW_SDHCI_CAPABILITIES_CAN_DO_HISPD_MASK =:= 0 -> {default, host};
        Supply =:= 0 -> {default, host};
        Control0 band ?ERX_HW_SDHCI_CONTROL0_HISPD_MASK =/= 0 -> {default, restart};
        true -> {high_speed, Supply}
    end;
timing(_Capabilities, _MaxCurrent, _Control0, _Platform) ->
    {default, host}.

-doc """
Whether `present` says the buffer takes a write's next block: Buffer Write
Enable (bit 10, Host Controller 2.2.9, p.50-57), which the controller sets as
the top of a block can be written and never after a transfer's last block. A
value that is not a word is not, so it never lets a block through.
""".
-spec write_space(term()) -> boolean().
write_space(Present) when ?IS_WORD(Present) ->
    Present band ?ERX_HW_SDHCI_PRESENT_SPACE_AVAILABLE_MASK =/= 0;
write_space(_Present) ->
    false.

-doc """
The `interrupt` bit to write back once a poll has seen Buffer Write Enable: buffer
write ready, one to clear (Host Controller 2.2.18, p.79), so the interrupt that
announced the block the poll took raises no event of its own.
""".
-spec space_ack() -> pos_integer().
space_ack() -> ?ERX_HW_SDHCI_INTERRUPT_SPACE_AVAIL_MASK.

-doc """
Whether `present` says the next command cannot issue: command inhibit, or
for a command that uses the data lines or answers with busy, data inhibit
as well (SDHCI_CMD_INHIBIT, SDHCI_DAT_INHIBIT, sdhci.h:148-149). A value
that is not a word is inhibited, so it never lets a command through.
""".
-spec inhibited(term(), boolean()) -> boolean().
inhibited(Present, UsesDat) when ?IS_WORD(Present) ->
    Dat = case UsesDat of
              true -> ?ERX_HW_SDHCI_PRESENT_DAT_INHIBIT_MASK;
              false -> 0
          end,
    Present band (?ERX_HW_SDHCI_PRESENT_CMD_INHIBIT_MASK bor Dat) =/= 0;
inhibited(_Present, _UsesDat) ->
    true.

-doc """
Whether `present` reads DAT0 high, the end of a card's busy (Host
Controller p.53-57): DAT_LEVEL's lowest bit.
""".
-spec dat0_high(term()) -> boolean().
dat0_high(Present) when ?IS_WORD(Present) ->
    ?ERX_HW_SDHCI_PRESENT_DAT_LEVEL_GET(Present) band 1 =:= 1;
dat0_high(_Present) ->
    false.

-doc """
The controller's base clock in Hz from `capabilities` (BASE_CLOCK, MHz,
sdhci.h:278), or the platform's `clock` when the field is zero (Host
Controller p.110); a zero field and no clock is refused, never guessed.
""".
-spec base_clock(term(), non_neg_integer() | undefined) -> {ok, pos_integer()} | {error, no_base_clock}.
base_clock(Capabilities, Platform) when ?IS_WORD(Capabilities) ->
    case ?ERX_HW_SDHCI_CAPABILITIES_BASE_CLOCK_GET(Capabilities) of
        0 when is_integer(Platform), Platform > 0 -> {ok, Platform};
        0 -> {error, no_base_clock};
        Mhz -> {ok, Mhz * 1000000}
    end;
base_clock(_Capabilities, _Platform) ->
    {error, no_base_clock}.

-doc """
The data timeout counter the start sets, with its interval in microseconds,
as {Counter, IntervalUs}
(docs/design-storage.md, "Data model"): the smallest value C, 0 to 0xE,
whose timeout_periods(C) periods of the timeout clock exceed
?LONGEST_BUSY_US, so the controller fails a stuck busy as soon after the
longest busy as the counter allows. The timeout clock is the capabilities
word's TIMEOUT_CLK, in kHz, or MHz with its unit bit; a word that names
none is refused. At the field's largest clock, 63 MHz, 0xE's 2^27 periods
last over 2 s, so some counter always exceeds the busy. A word that
overstates the clock only lengthens the interval; the answer bound ends a
busy the counter does not.
""".
-spec timeout_counter(term()) -> {ok, {0..14, pos_integer()}} | {error, {timeout_clock, none}}.
timeout_counter(Capabilities) when ?IS_WORD(Capabilities) ->
    Field = ?ERX_HW_SDHCI_CAPABILITIES_TIMEOUT_CLK_GET(Capabilities),
    case {Field, ?ERX_HW_SDHCI_CAPABILITIES_TIMEOUT_CLK_UNIT_GET(Capabilities)} of
        {0, _} -> {error, {timeout_clock, none}};
        {Khz, 0} -> {ok, counter_above_busy(0, Khz * 1000)};
        {Mhz, 1} -> {ok, counter_above_busy(0, Mhz * 1000000)}
    end;
timeout_counter(_Capabilities) ->
    {error, {timeout_clock, none}}.

%% Counter C's interval exceeds the busy when its periods x 10^6 > ?LONGEST_BUSY_US x Hz, in
%% integers; each step doubles it.
counter_above_busy(C, Hz) when C =< ?ERX_HW_SDHCI_CONTROL1_TIMEOUT_MAX ->
    Periods = timeout_periods(C),
    case Periods * 1000000 > ?LONGEST_BUSY_US * Hz of
        true -> {C, Periods * 1000000 div Hz};
        false -> counter_above_busy(C + 1, Hz)
    end.

%% The periods of the timeout clock that data timeout counter value C gives before Data
%% Timeout Error, 2^(13 + C) (Host Controller 2.2.16, p.73).
-spec timeout_periods(0..14) -> pos_integer().
timeout_periods(C) ->
    1 bsl (?TIMEOUT_PERIODS_EXPONENT + C).

-doc """
The start's refusal of a controller older than version 3.00, from
`slotisr_ver`'s SPEC_VER: 2 is version 3.00, each later version one more
(sdhci.h:335; Host Controller 2.3.16, p.138).
""".
-spec version(term()) -> ok | {error, {version, non_neg_integer() | malformed}}.
version(SlotIsrVer) ->
    case spec_version(SlotIsrVer) of
        {ok, Spec} when Spec >= ?ERX_HW_SDHCI_SLOTISR_VER_SPEC_VER_V300 -> ok;
        {ok, Spec} -> {error, {version, Spec}};
        {error, _} = Malformed -> Malformed
    end.

-doc """
The specification version code of a `slotisr_ver` word, its SPEC_VER, the
low byte of the Host Controller Version register: 0 is version 1.00, 1 is
2.00, 2 is 3.00, 3 is 4.00, 4 is 4.10, 5 is 4.20 (Host Controller 2.3.16,
p.138, Table 2-63).
""".
-spec spec_version(term()) -> {ok, 0..255} | {error, {version, malformed}}.
spec_version(SlotIsrVer) when ?IS_WORD(SlotIsrVer) ->
    {ok, ?ERX_HW_SDHCI_SLOTISR_VER_SPEC_VER_GET(SlotIsrVer)};
spec_version(_SlotIsrVer) ->
    {error, {version, malformed}}.

%%% Signalling

-doc """
The start's refusal of a card switched to 1.8 V: the `control2` word, read
before the reset for all clears it, holds host control 2 in its upper half,
whose bit 3 is the 1.8 V signalling enable (Host Controller p.53, p.96), so
word bit 19. Only a power cycle returns such a card to 3.3 V, which the
driver cannot do.
""".
-spec signalling(term()) -> ok | {error, needs_power_cycle | malformed}.
signalling(Control2) when ?IS_WORD(Control2), Control2 band ?SIGNALLING_1V8 =/= 0 ->
    {error, needs_power_cycle};
signalling(Control2) when ?IS_WORD(Control2) ->
    ok;
signalling(_) ->
    {error, malformed}.

%%% The clock

-doc """
The divided clock for a base clock and a target in Hz, in the mode the
controller's version gives (Host Controller 2.2.15, pp.68-69): the base
itself when the target is at least the base, otherwise the smallest divisor
the mode offers whose quotient is at most the target. From version 3.00 the
10-bit mode offers every even divisor up to 2046; before it the 8-bit mode
offers a power of two up to 256, so a 2.00 controller cannot clock 400 kHz
from more than 102.4 MHz. The result is the divisor and the clock control
bits that select it: half the divisor, its low 8 bits in bits 15-8 and, in
the 10-bit mode only, its high 2 bits in bits 7-6 (sdhci.c:463-484;
sdhci.h:186-190). A target no divisor reaches is refused rather than
exceeded.
""".
-spec divider(term(), term()) -> {ok, pos_integer(), 0..16#FFC0}
                                     | {error, bad_clock | too_slow}.
divider(#{hz := Base}, Target) when is_integer(Base), Base > 0, is_integer(Target), Target >= Base ->
    {ok, 1, 0};
divider(#{hz := Base, version := Version}, Target)
  when is_integer(Base), Base > 0, is_integer(Target), Target > 0, is_integer(Version) ->
    %% Base / Divisor is at most Target exactly when Base =< Target * Divisor.
    case [D || D <- divisors(Version), Base =< Target * D] of
        [Divisor | _] ->
            %% CONTROL1's DIVIDER takes half the divisor's low bits, DIVIDER_HI the rest.
            Half = Divisor div 2,
            Low = Half band ((1 bsl ?ERX_HW_SDHCI_CONTROL1_DIVIDER_WIDTH) - 1),
            High = Half bsr ?ERX_HW_SDHCI_CONTROL1_DIVIDER_WIDTH,
            {ok, Divisor, ?ERX_HW_SDHCI_CONTROL1_DIVIDER_PUT(Low) bor ?ERX_HW_SDHCI_CONTROL1_DIVIDER_HI_PUT(High)};
        [] ->
            {error, too_slow}
    end;
divider(_, _) ->
    {error, bad_clock}.

divisors(Version) when Version >= ?ERX_HW_SDHCI_SLOTISR_VER_SPEC_VER_V300 -> ?DIVISORS_10BIT;
divisors(_Version) -> ?DIVISORS_8BIT.

%%% One command

-doc """
The wait for one command, from its plan's shape (erx_blk_write:sd_shape/1 for
an SD identification command, sdio_shape/1 for an SDIO host's command). It
has two tracks, as FreeBSD keeps cmd_done and
data_done (sdhci.c:1878, 1921-1923, 2047, 2057-2059). The command track is
command complete, which every command raises. The data track is transfer
complete for a busy response (R1b); one buffer event for each block and then
transfer complete for a data command, one block for SD identification and
up to 511 for a block-mode CMD53; and there is none for any other command. The
tracks advance independently, since a controller may raise transfer
complete before command complete (sdhci.c:2026-2033), and the command is
answered once both are empty.
""".
-spec command(#{response := none | r1 | r1b | r2 | r3 | r4 | r5 | r6,
                data := none | {read | write, pos_integer(), 1..511}}) -> command().
command(#{response := Response, data := Data}) ->
    #wait{data = data_track(Response, Data)}.

%% A data command of Count blocks awaits Count buffer events and then transfer
%% complete: an SD identification command moves one block, a block-mode CMD53
%% of the SDIO host up to 511 (docs/design-wifi.md, "One controller core").
data_track(_Response, {read, _Size, Count}) -> lists:duplicate(Count, buffer_read_ready) ++ [transfer_complete];
data_track(_Response, {write, _Size, Count}) -> lists:duplicate(Count, buffer_write_ready) ++ [transfer_complete];
data_track(r1b, none) -> [transfer_complete];
data_track(_Response, none) -> none.

-doc """
One `interrupt` word's events, as decode/1 gives them, taken by the command:
`{continue, Actions, Command}` while a track still waits, `{done, Actions}`
once both are empty, or `{fail, Event}` with the event erx_blk_sd_card takes:
`timeout` for a command timeout alone, `{error, {interrupt, Names}}` for any
other error bits, and `{error, {unexpected, Awaited, Got}}` for an event of
a track the command has that is not that track's next. Error bits fail the
word before any of its other events acts. An event of a track the command
does not have is not this command's and is ignored, as FreeBSD ignores a
data interrupt for a command with neither data nor busy (sdhci.c:2242-2249);
a buffer event of a busy command is not ignored, as FreeBSD's is not
(sdhci.c:2254-2260). The actions, in the order the device process performs
them: `read_response` at command complete, `read_block` at buffer read
ready and `write_block` at buffer write ready.
""".
-spec command_step(command(), [interrupt_event()]) ->
          {continue, [command_action()], command()} | {done, [command_action()]}
          | {fail, timeout | {error, term()}}.
command_step(#wait{} = W, Events) when is_list(Events) ->
    case [Name || {error, Name} <- Events] of
        [] -> take(Events, W, []);
        [command_timeout] -> {fail, timeout};
        Names -> {fail, {error, {interrupt, Names}}}
    end.

-doc "The events the command still awaits, in each track's order, which a missed deadline names.".
-spec awaited(command()) -> [interrupt_event()].
awaited(#wait{response = Response, data = Data}) ->
    [command_complete || Response =:= waiting] ++ [Event || is_list(Data), Event <- Data].

%% The clauses' order is the rule: command complete on its track, the data track's next
%% event, a data event of a command with no data track ignored, anything else a failure.
take([], #wait{response = taken, data = Data}, Actions) when Data =:= []; Data =:= none ->
    {done, lists:reverse(Actions)};
take([], W, Actions) ->
    {continue, lists:reverse(Actions), W};
take([command_complete | Rest], #wait{response = waiting} = W, Actions) ->
    take(Rest, W#wait{response = taken}, [read_response | Actions]);
take([Event | Rest], #wait{data = [Event | Track]} = W, Actions) ->
    take(Rest, W#wait{data = Track}, data_action(Event) ++ Actions);
take([Event | Rest], #wait{data = none} = W, Actions) when Event =/= command_complete ->
    take(Rest, W, Actions);
take([Event | _Rest], W, _Actions) ->
    {fail, {error, {unexpected, awaited(W), event_name(Event)}}}.

data_action(buffer_read_ready) -> [read_block];
data_action(buffer_write_ready) -> [write_block];
data_action(transfer_complete) -> [].

%%% The transfer

-doc """
The most sectors one request moves on a controller whose record gives Memory
bytes of DMA memory, which info/0 of erx_blk reports as max_sectors
(docs/design-storage.md, "The SD limit comes from the data path"): the largest
power of two whose ADMA2 queue fits the memory, one buffer of that many sectors
and its table, one entry for every 64 blocks, each region at whole pages, the
buffer no larger than the device NIF's largest (device_buffer_max, 2,048 blocks),
which is also the most a programmed-I/O read appends to. The Raspberry Pi 4's
1 MiB gives 1,024. Programmed I/O, whose 16-bit block count
allows 65,535 blocks, answers the same limit, so neither the mode nor the bus's
clock changes what a client sees. 0 for memory that holds no queue of one
block, which the start refuses.
""".
-spec max_sectors(non_neg_integer()) -> non_neg_integer().
max_sectors(Memory) -> largest_fitting(Memory, 0).

%% The largest power of two of sectors above Fits whose ADMA2 queue fits Memory and whose
%% buffer fits the device NIF's largest, or Fits.
largest_fitting(Memory, Fits) ->
    Next = max(1, 2 * Fits),
    Buffer = page_round(Next * ?BLOCK_BYTES),
    case adma2_bytes(Next) =< Memory andalso Buffer =< ?ERX_DEVICE_BUFFER_MAX of
        true -> largest_fitting(Memory, Next);
        false -> Fits
    end.

adma2_bytes(Sectors) ->
    Entries = (Sectors + ?ADMA2_ENTRY_BLOCKS - 1) div ?ADMA2_ENTRY_BLOCKS,
    page_round(Entries * ?ERX_SDHCI_ADMA2_ENTRY_SIZE) + page_round(Sectors * ?BLOCK_BYTES).

page_round(Bytes) -> (Bytes + ?ERX_PAGE_SIZE - 1) div ?ERX_PAGE_SIZE * ?ERX_PAGE_SIZE.

-doc """
A request accepted at `accepted`, not yet issued. last records whether it
ends at the card's last sector, which only a multi-block read may report as
out of range (Physical Layer 4.3.3, p.52). A flush with nothing written since
the last is answered at once; otherwise, with the cache off it moves no block
and is CMD13 alone, issued as the status phase; with the cache on it writes
Flush Cache with CMD49's one block and reads the register set with CMD48 until
the card clears the bit.
""".
-spec new(request()) -> transfer().
new(#{op := flush, accepted := Accepted} = Request) ->
    Kind = kind_of(Request),
    Count = case Kind of cache -> 1; _NoBlock -> 0 end,
    #transfer{op = flush, count = Count, accepted = Accepted, issue_by = issue_by(Request),
              flush = Kind};
new(#{op := Op, sector := Sector, count := Count, capacity := Capacity,
      accepted := Accepted} = Request) when Op =:= read; Op =:= write ->
    #transfer{op = Op, count = Count, last = Sector + Count =:= Capacity, accepted = Accepted,
              issue_by = issue_by(Request)}.

issue_by(#{accepted := Accepted}) ->
    erx_blk_request:issue_by(Accepted).

-doc """
When the request's one timer must next fire: while it waits, the moment
from which its allowance no longer ends within blk_answer_ms of its
acceptance; once issued, blk_answer_ms after its acceptance; none once it
is finished. The device process arms the timer after every step and hands
back `{tick, Now}` when it fires.
""".
-spec deadline(transfer()) -> integer() | none.
deadline(#transfer{phase = waiting, issue_by = IssueBy}) -> IssueBy;
deadline(#transfer{phase = done}) -> none;
deadline(#transfer{accepted = Accepted}) -> erx_blk_request:answer_by(Accepted).

-doc """
Whether the card may hold writes no flush has made durable, after Event: a
request that is neither a read nor a flush marks it as it is offered to
issue, and only a flush answered `ok` clears it.
new/1 answers the flush of a clean card with no command, so nothing but that
answer may leave it clean.
""".
-spec dirty(boolean(), {issued, atom()} | {answered, atom(), term()}) -> boolean().
dirty(_Dirty, {issued, Op}) when Op =/= read, Op =/= flush -> true;
dirty(_Dirty, {answered, flush, ok}) -> false;
dirty(Dirty, _Event) -> Dirty.

-doc "The phase a transfer is in, which a failure's log line names.".
-spec phase(transfer()) -> phase().
phase(#transfer{phase = Phase}) -> Phase.

-doc """
Event taken at Now: the deadlines due at Now decide first, as the timer's
tick then would, and the event is the transfer's only if they changed
nothing. An interrupt that comes past the answer bound thus fails the
transfer, never completes it, whatever order the device process's mailbox
delivers it and the timer in. The device process takes every event
through it.
""".
-spec step(transfer(), term(), integer()) -> {transfer(), [action()]}.
step(T, Event, Now) when is_integer(Now) ->
    case step(T, {tick, Now}) of
        {T, []} -> step(T, Event);
        Decided -> Decided
    end.

-doc """
One transition of the transfer. An event in a finished transfer, or any
event but start and tick before it is issued, is no request's and gives no
action, as the design drops an event with no request in flight.
""".
%% Any term is taken; one that is not an event() fails an issued transfer.
-spec step(transfer(), term()) -> {transfer(), [action()]}.
step(#transfer{phase = done} = T, _Event) ->
    {T, []};
step(#transfer{phase = waiting, issue_by = IssueBy} = T, {Offer, Now})
  when (Offer =:= start orelse Offer =:= tick), is_integer(Now), Now >= IssueBy ->
    finish(T, {answer, {error, {device, deadline}}});
step(#transfer{phase = waiting, op = flush, flush = clean} = T, {start, Now}) when is_integer(Now) ->
    finish(T, {answer, ok});
step(#transfer{phase = waiting, op = flush, flush = status} = T, {start, Now}) when is_integer(Now) ->
    {T#transfer{phase = status}, [{issue, status}]};
step(#transfer{phase = waiting, op = flush, flush = cache} = T, {start, Now}) when is_integer(Now) ->
    {T#transfer{phase = flush_write}, [{issue, transfer}]};
step(#transfer{phase = waiting} = T, {start, Now}) when is_integer(Now) ->
    {T#transfer{phase = command}, [{issue, transfer}]};
step(#transfer{phase = waiting} = T, _Event) ->
    {T, []};
step(#transfer{accepted = Accepted} = T, {tick, Now}) when is_integer(Now) ->
    case Now >= erx_blk_request:answer_by(Accepted) of
        true -> finish(T, {fail, answer_bound});
        false -> {T, []}
    end;
step(T, {error, Name}) ->
    finish(T, {fail, {interrupt, Name}});
step(T, Event) ->
    issued(T, Event).

%% The issued phases: the command's R1, the blocks, transfer complete with
%% Auto CMD12's R1, and after a write CMD13's R1.
issued(#transfer{phase = command} = T, {command_complete, R1}) ->
    case r1_errors(R1) of
        0 -> {T#transfer{phase = data}, []};
        _ -> finish(T, {fail, {r1, word(R1)}})
    end;
issued(#transfer{phase = data, op = read, moved = Moved, count = Count} = T, buffer_read_ready)
  when Moved < Count ->
    {T#transfer{moved = Moved + 1}, [read_block]};
%% A write's block goes into `data` only after `present` showed Buffer Write Enable
%% (space), so a stale buffer write ready can never feed a block the buffer does not
%% take. The interrupt asks for the read; after each block but the last the core asks at
%% once, so the next block follows without an interrupt's round trip. A buffer write ready
%% after the last block is ignored, as the specification asks (Host Controller 1.7, p.21).
issued(#transfer{phase = data, op = write, moved = Moved, count = Count} = T, buffer_write_ready)
  when Moved < Count ->
    {T, [await_space]};
issued(#transfer{phase = data, op = write, moved = Count, count = Count} = T, buffer_write_ready) ->
    {T, []};
issued(#transfer{phase = data, op = write, moved = Moved, count = Count} = T, space)
  when Moved < Count ->
    {T#transfer{moved = Moved + 1}, [{write_block, Moved} | [await_space || Moved + 1 < Count]]};
issued(#transfer{phase = data, moved = Count, count = Count} = T, {transfer_complete, AutoR1}) ->
    case auto_cmd12_errors(T, AutoR1) of
        0 when T#transfer.op =:= read ->
            finish(T, {answer, ok});
        0 ->
            {T#transfer{phase = status}, [{issue, status}]};
        _ ->
            finish(T, {fail, {auto_cmd12, word(AutoR1)}})
    end;
issued(#transfer{phase = status} = T, {command_complete, R1}) ->
    case ready(R1) of
        true -> finish(T, {answer, ok});
        false -> finish(T, {fail, {not_ready, word(R1)}})
    end;
%% A cache flush: CMD49's R1, its one block, its transfer complete once the card's busy
%% ends; then CMD48 polls, each an R1, a block and transfer complete, until a block reads
%% Flush Cache clear (Physical Layer 4.17, p.179; Table 5-30, p.268-269).
issued(#transfer{phase = Phase} = T, {command_complete, R1}) when Phase =:= flush_write;
                                                                Phase =:= flush_poll ->
    case r1_errors(R1) of
        0 when Phase =:= flush_write -> {T#transfer{phase = flush_block}, []};
        0 -> {T#transfer{phase = flush_read, polled = none}, []};
        _ -> finish(T, {fail, {r1, word(R1)}})
    end;
issued(#transfer{phase = flush_block, moved = 0} = T, buffer_write_ready) ->
    {T#transfer{moved = 1}, [{write_block, 0}]};
issued(#transfer{phase = flush_block, moved = 1} = T, {transfer_complete, _AutoR1}) ->
    {T#transfer{phase = flush_poll}, [{issue, poll}]};
issued(#transfer{phase = flush_read, polled = none} = T, buffer_read_ready) ->
    {T#transfer{polled = reading}, [read_poll]};
issued(#transfer{phase = flush_read, polled = reading} = T, {polled, Block}) ->
    case erx_blk_sd_card:performance_enhancement(Block) of
        {ok, #{flush := Flushing}} -> {T#transfer{polled = Flushing}, []};
        {error, malformed} -> finish(T, {fail, {poll, malformed}})
    end;
issued(#transfer{phase = flush_read, polled = false} = T, {transfer_complete, _AutoR1}) ->
    finish(T, {answer, ok});
issued(#transfer{phase = flush_read, polled = true} = T, {transfer_complete, _AutoR1}) ->
    {T#transfer{phase = flush_poll}, [{issue, poll}]};
issued(#transfer{phase = Phase} = T, Event) ->
    finish(T, {fail, {unexpected, Phase, event_name(Event)}}).

-doc """
What a flush transfer does once issued, fixed by new/1: `clean` answers with no
command, `status` is CMD13 alone, `cache` is Flush Cache and its polls; `none`
for a read or a write. The device process asks it which flushes to log.
""".
-spec flush_kind(transfer()) -> clean | status | cache | none.
flush_kind(#transfer{op = flush, flush = Kind}) -> Kind;
flush_kind(#transfer{}) -> none.

%% What a flush request does once issued: nothing for a card with no write since the
%% last flush answered ok, CMD13 alone with the cache off, Flush Cache and its polls with
%% it on.
kind_of(#{dirty := false}) -> clean;
kind_of(#{cache := off, dirty := true}) -> status;
kind_of(#{cache := on, dirty := true}) -> cache.

%% Auto CMD12 ends only a transfer of more than one block; on a CMD18 that
%% ends at the card's last sector its out of range alone is not an error.
auto_cmd12_errors(#transfer{count = 1}, _AutoR1) ->
    0;
auto_cmd12_errors(#transfer{op = read, last = true}, AutoR1) ->
    without_out_of_range(r1_errors(AutoR1));
auto_cmd12_errors(#transfer{}, AutoR1) ->
    r1_errors(AutoR1).

%% A write is done when CMD13 finds no error, the transfer state and ready
%% for data (mmcreg.h:145, 155; Physical Layer p.54).
ready(R1) ->
    r1_errors(R1) =:= 0 andalso (R1 bsr 9) band 15 =:= ?R1_STATE_TRAN
        andalso R1 band ?R1_READY_FOR_DATA =/= 0.

%% An R1's error bits, or malformed, which is never 0 and so never passes.
r1_errors(R1) ->
    case erx_blk_sd_card:r1_errors(R1) of
        {ok, Errors} -> Errors;
        {error, malformed} -> malformed
    end.

without_out_of_range(malformed) -> malformed;
without_out_of_range(Errors) -> Errors band bnot ?R1_OUT_OF_RANGE.

word(W) when ?IS_WORD(W) -> W;
word(_) -> malformed.

event_name(Event) when is_atom(Event) -> Event;
event_name(Event) when is_tuple(Event), tuple_size(Event) > 0, is_atom(element(1, Event)) ->
    element(1, Event);
event_name(_) -> other.

finish(T, Action) ->
    {T#transfer{phase = done}, [Action]}.

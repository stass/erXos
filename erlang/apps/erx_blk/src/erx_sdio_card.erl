%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_sdio_card).
-moduledoc """
The SDIO card's bring-up and the parsers of its answers (docs/design-wifi.md,
"Bringing the card up"), pure, so the SDIO host's effects are the only part
that touches the controller.

The bring-up is a state machine that names the next command as a step of
erx_blk_write's SDIO table and is fed each command's answer, in OpenBSD's
order (sdmmc_io.c:73-132, 673-686, 688, 873-884): the card's I/O reset by a
CMD52 write of RES, bit 3 of the CCCR's register 06h, whose failure is
ignored and whose answer is followed by 100 ms for the card to settle
(sdmmc_io.c:684-685); CMD5 with no voltage, which reads the I/O OCR, the
number of functions and the memory-present bit; CMD5 with the card's part of
the 3.3 V window until it reports ready, at most 100 times 10 ms apart
(sdmmc_io.c:701-716), never asking for 1.8 V; CMD3 for its address; CMD7 to
select it; the card capability register 08h; and the 4-bit bus through the
bus interface control register 07h, read, changed in its width bits alone
and written back (sdmmc_io.c:873-884), unless the card is a low-speed card
without 4-bit support. The machine ends with the card, its bus width and the
clock it takes, which the host then sets on the controller: 25 MHz for a
full-speed card, the 400 kHz identification clock for a low-speed one.

A card that answers no CMD5 is `no_card`, as OpenBSD treats the same silence
(sdmmc_io.c:88-92); a card with memory, or with no I/O function, is refused,
since the slot holds an I/O card.

The SDIO specification is not among the sources read: the R4 and R5 fields
and the CCCR's registers rest on OpenBSD's sdmmc_ioreg.h:23-84 and FreeBSD's
mmcreg.h:162-188, 558-583. Where the two disagree, the R4's function count
is OpenBSD's three bits (FreeBSD masks two) and its memory-present bit is
FreeBSD's bit 27 alone (OpenBSD masks bits 27 to 24). The 4-bit-support bit of register
08h, 4BLS, is bit 7, which neither BSD names: it is unverified until the
specification or the board settles it.
""".

-export([new/0, step/2, r4/1, r5/1]).

-export_type([state/0, event/0, action/0, card/0, reason/0]).

-define(IS_WORD(W), (is_integer(W) andalso W >= 0 andalso W =< 16#FFFFFFFF)).

%% R4, CMD5's answer: ready (the C bit) in 31, the number of I/O functions in
%% 30:28, memory present in 27, the I/O OCR's voltage window in 23:4.
-define(R4_READY, 16#80000000).
-define(R4_FUNCTIONS_SHIFT, 28).
-define(R4_MEMORY_PRESENT, 16#08000000).
-define(R4_OCR, 16#00FFFFF0).
%% The 3.3 V window the host offers: 3.2-3.3 V and 3.3-3.4 V, OCR bits 20 and
%% 21 (Physical Layer 5.1, Table 5-1); the slot stays at 3.3 V.
-define(OCR_3V3, 16#00300000).
%% R5, CMD52's and CMD53's answer: the response flags in 15:8 and the data
%% byte in 7:0 (mmcreg.h:182-188, 325). The current state, 13:12, is no error.
-define(R5_FLAGS, [{16#8000, com_crc_error}, {16#4000, illegal_command}, {16#0800, error},
                   {16#0200, function_number}, {16#0100, out_of_range}]).
%% CCCR registers of function 0 and their bits (sdmmc_ioreg.h:64-74; mmcreg.h:564-571).
-define(CCCR_IO_ABORT, 16#06).
%% The I/O abort register's RES bit, which resets the card's I/O functions.
-define(IO_ABORT_RES, 16#08).
-define(CCCR_BUS_INTERFACE, 16#07).
-define(BUS_WIDTH_MASK, 16#03).
-define(BUS_WIDTH_4, 16#02).
-define(CCCR_CARD_CAPABILITY, 16#08).
-define(CAPABILITY_LSC, 16#40).
-define(CAPABILITY_4BLS, 16#80).
%% OpenBSD's waits and its bound on CMD5's polling.
-define(RESET_SETTLE_MS, 100).
-define(READY_RETRY_MS, 10).
-define(READY_TRIES, 100).
-define(FULL_SPEED_HZ, 25000000).
-define(IDENTIFICATION_HZ, 400000).

-type phase() :: reset | settle | probe | ready | retry | address | select | capability
               | bus_read | bus_write | over.
-record(sdio, {phase = reset :: phase(), tries = 0 :: 0..?READY_TRIES, ocr = 0 :: non_neg_integer(),
               functions = 0 :: 0..7, rca = 0 :: 0..16#FFFF, low_speed = false :: boolean()}).
-opaque state() :: #sdio{}.

%% What the host reports of each step: the command's answer, the response
%% word; its command timeout; any other controller error; or the end of a wait.
-type event() :: {answer, 0..16#FFFFFFFF} | timeout | {error, term()} | waited.
-type card() :: #{ocr := non_neg_integer(), functions := 1..7, rca := 1..16#FFFF,
                  bus_width := 1 | 4, clock_hz := pos_integer()}.
-type reason() :: no_card | memory_present | no_functions | {voltage, non_neg_integer()}
                | not_ready | {rca, 0} | {r6, 0..16#FFFFFFFF} | {card, [atom()]} | {timeout, phase()}
                | {device, term()} | {unexpected, phase(), term()}.
-type action() :: {issue, erx_blk_write:sdio_step()} | {wait, pos_integer()}
                | {done, card()} | {fail, reason()}.

-doc "The bring-up from the controller's reset: its first action and state.".
-spec new() -> {action(), state()}.
new() ->
    {{issue, {direct, write, 0, ?CCCR_IO_ABORT, ?IO_ABORT_RES}}, #sdio{}}.

-doc """
The next action once Event ends the last one. `done` and `fail` end the
bring-up: the state they return answers every further event with
`{fail, {unexpected, over, Event}}`.
""".
-spec step(state(), event()) -> {action(), state()}.
step(#sdio{phase = over} = S, Event) ->
    {{fail, {unexpected, over, Event}}, S};
%% The reset's failure is ignored; only an answer is followed by the settle.
step(#sdio{phase = reset} = S, {answer, W}) when ?IS_WORD(W) ->
    {{wait, ?RESET_SETTLE_MS}, S#sdio{phase = settle}};
step(#sdio{phase = reset} = S, timeout) ->
    probe(S);
step(#sdio{phase = reset} = S, {error, _Reason}) ->
    probe(S);
step(#sdio{phase = settle} = S, waited) ->
    probe(S);
step(#sdio{phase = probe} = S, {answer, W}) when ?IS_WORD(W) ->
    {ok, #{memory := Memory, functions := Functions, ocr := Ocr}} = r4(W),
    case {Memory, Functions, Ocr band ?OCR_3V3} of
        {true, _, _} -> fail(S, memory_present);
        {false, 0, _} -> fail(S, no_functions);
        {false, _, 0} -> fail(S, {voltage, Ocr});
        {false, _, Window} -> ready(S#sdio{ocr = Window, functions = Functions})
    end;
step(#sdio{phase = probe} = S, timeout) ->
    fail(S, no_card);
step(#sdio{phase = ready, tries = Tries} = S, {answer, W}) when ?IS_WORD(W) ->
    case r4(W) of
        {ok, #{ready := true}} ->
            {{issue, send_relative_addr}, S#sdio{phase = address}};
        {ok, #{ready := false}} when Tries < ?READY_TRIES ->
            {{wait, ?READY_RETRY_MS}, S#sdio{phase = retry}};
        {ok, #{ready := false}} ->
            fail(S, not_ready)
    end;
step(#sdio{phase = retry} = S, waited) ->
    ready(S);
%% CMD3's R6 carries card status bits 23, 22, 19 and 12-0, refused as the SD
%% path refuses them (erx_blk_sd_card:r6/1, r1_error_mask/0).
step(#sdio{phase = address} = S, {answer, W}) when ?IS_WORD(W) ->
    Errors = erx_blk_sd_card:r1_error_mask(),
    case erx_blk_sd_card:r6(W) of
        {ok, #{rca := 0}} -> fail(S, {rca, 0});
        {ok, #{status := Status}} when Status band Errors =/= 0 -> fail(S, {r6, W});
        {ok, #{rca := Rca}} -> {{issue, {select, Rca}}, S#sdio{phase = select, rca = Rca}}
    end;
step(#sdio{phase = select} = S, {answer, W}) when ?IS_WORD(W) ->
    {{issue, {direct, read, 0, ?CCCR_CARD_CAPABILITY}}, S#sdio{phase = capability}};
step(#sdio{phase = Phase} = S, {answer, W})
  when ?IS_WORD(W), (Phase =:= capability orelse Phase =:= bus_read orelse Phase =:= bus_write) ->
    case r5(W) of
        {ok, Byte} -> card_register(S, Byte);
        {error, Card} -> fail(S, Card)
    end;
step(#sdio{phase = Phase} = S, timeout) when Phase =/= settle, Phase =/= retry ->
    fail(S, {timeout, Phase});
step(#sdio{phase = Phase} = S, {error, Reason}) when Phase =/= settle, Phase =/= retry ->
    fail(S, {device, Reason});
step(#sdio{phase = Phase} = S, Event) ->
    fail(S, {unexpected, Phase, Event}).

%% The register read or written in the capability and bus phases.
card_register(#sdio{phase = capability} = S, Capability) ->
    LowSpeed = Capability band ?CAPABILITY_LSC =/= 0,
    case LowSpeed andalso Capability band ?CAPABILITY_4BLS =:= 0 of
        true -> done(S#sdio{low_speed = true}, 1);
        false -> {{issue, {direct, read, 0, ?CCCR_BUS_INTERFACE}}, S#sdio{phase = bus_read, low_speed = LowSpeed}}
    end;
card_register(#sdio{phase = bus_read} = S, Bus) ->
    Width4 = (Bus band bnot ?BUS_WIDTH_MASK) bor ?BUS_WIDTH_4,
    {{issue, {direct, write, 0, ?CCCR_BUS_INTERFACE, Width4}}, S#sdio{phase = bus_write}};
card_register(#sdio{phase = bus_write} = S, _Written) ->
    done(S, 4).

probe(S) ->
    {{issue, {io_send_op_cond, 0}}, S#sdio{phase = probe}}.

ready(#sdio{ocr = Ocr, tries = Tries} = S) ->
    {{issue, {io_send_op_cond, Ocr}}, S#sdio{phase = ready, tries = Tries + 1}}.

done(#sdio{ocr = Ocr, functions = Functions, rca = Rca, low_speed = LowSpeed} = S, Width) ->
    Clock = case LowSpeed of
                true -> ?IDENTIFICATION_HZ;
                false -> ?FULL_SPEED_HZ
            end,
    {{done, #{ocr => Ocr, functions => Functions, rca => Rca, bus_width => Width, clock_hz => Clock}},
     S#sdio{phase = over}}.

fail(S, Reason) ->
    {{fail, Reason}, S#sdio{phase = over}}.

-doc """
An R4: whether the card is ready, its number of I/O functions, whether it
has memory, and its I/O OCR's voltage window.
""".
-spec r4(term()) -> {ok, #{ready := boolean(), functions := 0..7, memory := boolean(),
                           ocr := non_neg_integer()}} | {error, malformed}.
r4(W) when ?IS_WORD(W) ->
    {ok, #{ready => W band ?R4_READY =/= 0, functions => (W bsr ?R4_FUNCTIONS_SHIFT) band 7,
           memory => W band ?R4_MEMORY_PRESENT =/= 0, ocr => W band ?R4_OCR}};
r4(_) ->
    {error, malformed}.

-doc """
An R5: its data byte, or the error flags it raises, named
(`com_crc_error`, `illegal_command`, `error`, `function_number`,
`out_of_range`), as `{card, Names}`.
""".
-spec r5(term()) -> {ok, byte()} | {error, {card, [atom()]} | malformed}.
r5(W) when ?IS_WORD(W) ->
    case [Name || {Bit, Name} <- ?R5_FLAGS, W band Bit =/= 0] of
        [] -> {ok, W band 16#FF};
        Names -> {error, {card, Names}}
    end;
r5(_) ->
    {error, malformed}.

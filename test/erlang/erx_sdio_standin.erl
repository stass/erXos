%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% The stand-in card of the SDIO host's tests and its client's (docs/design-wifi.md,
%% "Verification"): a process that plays the legacy controller with an SDIO card behind it
%% through the device stand-in's played form (test/erlang/stand_in/erx_device.erl). The
%% card answers the bring-up, CMD52 and CMD53 from its registers, and can stop answering,
%% time out a command or raise R5 flags, so each failure path and each deadline runs. As a
%% CYW43455 it reports its function count, sets I/O Ready in CCCR 03h a number of reads
%% after an enable, and answers a 4-byte read through function 1's backplane window from
%% its backplane words. Given `chip`, it plays the chip's bring-up too, and with the chip's
%% `firmware` what runs after it, function 2 and the SDIO core's interrupt status and
%% mailbox, which erx_bwfm_fake plays. The card is erx_sdio_fake_card's model, which the
%% `virt` test image's stand-in host (erx_sdio_fake_host) plays too; this module plays only
%% the controller around it.

-module(erx_sdio_standin).

-export([card/1, player/1, set/3, log/1, writes/2, argument/2]).

-include("generated/erx_hw_sdhci.hrl").
-include("generated/erx_abi.hrl").

-define(BASE_HZ, 100000000).
%% A card as the player holds it: the card's model (erx_sdio_fake_card, whose options it
%% takes) inside the controller's state: what it does with a command (normal, silent: no
%% event at all; timeout: the controller's command timeout; each optionally only for one
%% command index; {crc, command | data, Index}: that command ends in the controller's
%% command or data CRC error; {conflict, Index}: that command ends in the command timeout
%% and command CRC errors together, the controller's CMD line conflict (SD Host Controller
%% 4.20, 2.2.19, p.84, Table 2-26, p.85)), the controller's pending `interrupt` bits, how
%% many polls after a command its answer shows there and how many are left, a transfer's
%% remaining blocks and every call the host made. The controller keeps bus power only
%% while it takes a card as inserted (SD Host Controller 4.20, 2.2.12, p.63). While the
%% card-detect test bits select it, the test level says whether a card is in (2.2.11,
%% p.60); otherwise the card-detect input does, which shows a card unless `detect` is
%% false. The reset for all clears the test bits and bus power. The `capabilities` word
%% is 0 unless given, a base-clock field of zero, so the record's `clock` is the base clock;
%% the `slotisr_ver` word names version 3.00 unless given (Host Controller 2.3.16, p.138).
card(Options) ->
    Player = spawn_link(fun() -> play(erx_sdio_fake_card:new(
                                        maps:merge(#{mode => normal, pending => 0, delay => 0, hidden => 0,
                                                     resp => 0, arg => 0, blk => 0, blocks => [], log => [],
                                                     detect => true, card_det => 0, force_card => 0, power_on => 0,
                                                     capabilities => 0, slotisr_ver => 16#00020000},
                                                   Options))) end),
    #{stand_in => Player, role => sdio, peripheral => sdhci, clock => ?BASE_HZ}.

player(#{stand_in := Player}) -> Player.

set(Record, Key, Value) ->
    player(Record) ! {set, Key, Value},
    ok.

log(Record) ->
    player(Record) ! {log, self()},
    receive {log, Log} -> lists:reverse(Log) end.

play(C) ->
    receive
        {set, Key, Value} -> play(C#{Key := Value});
        {log, From} -> From ! {log, maps:get(log, C)}, play(C);
        {firmware, From, Message} ->
            {Answer, Next} = erx_sdio_fake_card:message(Message, C),
            _ = [From ! {firmware, Answer} || From =/= none],
            play(Next);
        {erx_device, Caller, Call} ->
            {Answer, Next} = device(Call, C),
            Caller ! {erx_device, Answer},
            play(Next#{log := [Call | maps:get(log, Next)]})
    end.

device({read_field, control1, clock_int_stable}, C) -> {1, C};
device({read_field, control1, _Reset}, C) -> {0, C};
device({read_field, control0, power_on}, #{power_on := On} = C) -> {On band inserted(C), C};
device({write_field, control1, reset_all, 1}, C) -> {ok, C#{card_det := 0, force_card := 0, power_on := 0}};
device({write, control0, V}, C) ->
    Detect = C#{card_det := ?ERX_HW_SDHCI_CONTROL0_CARD_DET_GET(V), force_card := ?ERX_HW_SDHCI_CONTROL0_FORCE_CARD_GET(V)},
    {ok, Detect#{power_on := ?ERX_HW_SDHCI_CONTROL0_POWER_ON_GET(V) band inserted(Detect)}};
device({write_field, control0, power_on, V}, C) -> {ok, C#{power_on := V band inserted(C)}};
device({write_field, control0, Field, V}, C) when Field =:= card_det; Field =:= force_card -> {ok, C#{Field := V}};
device({read, present}, C) -> {0, C};
device({read, capabilities}, #{capabilities := Word} = C) -> {Word, C};
device({read, slotisr_ver}, #{slotisr_ver := Word} = C) -> {Word, C};
device({read, interrupt}, #{hidden := Hidden} = C) when Hidden > 0 ->
    {card_bit(erx_sdio_fake_card:interrupt(C), C), C#{hidden := Hidden - 1}};
device({read, interrupt}, #{pending := P} = C) ->
    {P bor card_bit(erx_sdio_fake_card:interrupt(C), C), C};
device({read, {resp, 0}}, #{resp := R} = C) -> {R, C};
device({write, interrupt, V}, #{pending := P} = C) -> {ok, C#{pending := P band bnot V}};
device({write, arg, A}, C) -> {ok, C#{arg := A}};
device({write, blksizecnt, V}, C) -> {ok, C#{blk := V}};
device({command, Word}, C) -> {ok, command(?ERX_HW_SDHCI_CMDTM_CMD_INDEX_GET(Word), C)};
device({read_fifo, data, Count, Acc}, #{blocks := [Block | Rest], pending := P} = C) ->
    <<Words:(Count * 4)/binary, _/binary>> = <<Block/binary, 0:32>>,
    {<<Acc/binary, Words/binary>>, C#{blocks := Rest, pending := P bor next_block(Rest)}};
device({write_fifo, data, Bytes}, #{blocks := [_ | Rest], pending := P} = C) ->
    {ok, (erx_sdio_fake_card:write_block(Bytes, C))#{blocks := Rest, pending := P bor next_write(Rest)}};
device({write, _Register, _Value}, C) -> {ok, C};
device({write_field, _Register, _Field, _Value}, C) -> {ok, C}.

%% What the card does with a command: a chip whose firmware has gone times out every one.
mode(#{mode := Mode} = C) ->
    case erx_sdio_fake_card:gone(C) of
        true -> timeout;
        false -> Mode
    end.

%% 1 while the controller takes a card as inserted, else 0.
inserted(#{force_card := 1, card_det := Level}) -> Level;
inserted(#{detect := true}) -> 1;
inserted(#{detect := false}) -> 0.

%% The card interrupt shows in `interrupt` only while the status enable admits it.
card_bit(true, #{log := Log}) ->
    case [V || {write, irpt_mask, V} <- Log] of
        [Mask | _] when Mask band ?ERX_HW_SDHCI_IRPT_MASK_CARD_INT_MASK =/= 0 -> ?ERX_HW_SDHCI_INTERRUPT_CARD_INT_MASK;
        _ -> 0
    end;
card_bit(false, _C) -> 0.

next_block([]) -> ?ERX_HW_SDHCI_INTERRUPT_DATA_END_MASK;
next_block(_) -> ?ERX_HW_SDHCI_INTERRUPT_DATA_AVAIL_MASK.

next_write([]) -> ?ERX_HW_SDHCI_INTERRUPT_DATA_END_MASK;
next_write(_) -> ?ERX_HW_SDHCI_INTERRUPT_SPACE_AVAIL_MASK.

command(Index, C) ->
    case mode(C) of
        silent -> C;
        {silent, Index} -> C;
        timeout -> C#{pending := ?ERX_HW_SDHCI_INTERRUPT_TIMEOUT_MASK};
        {timeout, Index} -> C#{pending := ?ERX_HW_SDHCI_INTERRUPT_TIMEOUT_MASK};
        {crc, command, Index} -> C#{pending := ?ERX_HW_SDHCI_INTERRUPT_CRC_MASK};
        {crc, data, Index} -> C#{pending := ?ERX_HW_SDHCI_INTERRUPT_DATA_CRC_MASK};
        {conflict, Index} ->
            C#{pending := ?ERX_HW_SDHCI_INTERRUPT_TIMEOUT_MASK bor ?ERX_HW_SDHCI_INTERRUPT_CRC_MASK};
        _ -> answer(Index, C)
    end.

answer(5, #{arg := Arg} = C) -> respond(erx_sdio_fake_card:r4(Arg, C), 0, C);
answer(3, C) -> respond(16#00010000, 0, C);
answer(7, C) -> respond(0, ?ERX_HW_SDHCI_INTERRUPT_DATA_END_MASK, C);
answer(52, #{arg := Arg} = C) ->
    #{write := Write, function := Fn, address := Addr, data := Data, read_after_write := 0} =
        argument(erx_sdio_cmd52_argument, Arg),
    {R5, Next} = erx_sdio_fake_card:direct(Write, Fn, Addr, Data, C),
    respond(R5, 0, Next);
answer(53, #{arg := Arg, blk := Blk} = C) ->
    #{write := Write, function := Fn, address := Addr, block_mode := BlockMode} =
        argument(erx_sdio_cmd53_argument, Arg),
    {Size, Count} = case BlockMode of
                        0 -> {Blk band 16#3FF, 1};
                        1 -> {Blk band 16#3FF, Blk bsr 16}
                    end,
    case Write of
        0 ->
            {R5, Blocks, Next} = erx_sdio_fake_card:read(Fn, Addr, Size, Count, C),
            respond(R5, ?ERX_HW_SDHCI_INTERRUPT_DATA_AVAIL_MASK, Next#{blocks := Blocks});
        1 ->
            {R5, Next} = erx_sdio_fake_card:write(Fn, Addr, Count, C),
            respond(R5, ?ERX_HW_SDHCI_INTERRUPT_SPACE_AVAIL_MASK, Next#{blocks := lists:duplicate(Count, <<>>)})
    end.

%% The card reads an argument as abi/formats/sdio.txt lays it out, so a word
%% with a stuff bit set fails the case.
argument(Layout, Arg) ->
    {ok, #{argument := Fields}} = erx_abi_layout:decode(Layout, <<Arg:32/little>>),
    Fields.

respond(Response, Also, #{pending := P, delay := Delay} = C) ->
    C#{resp := Response, pending := P bor ?ERX_HW_SDHCI_INTERRUPT_RESPONSE_MASK bor Also,
      hidden := Delay}.

writes(Record, Register) ->
    [V || {write, R, V} <- log(Record), R =:= Register].

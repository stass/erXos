%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% The stand-in card of the SDIO host's tests and its client's (docs/design-wifi.md,
%% "Verification"): a process that plays the legacy controller with an SDIO card behind it
%% through the device stand-in's played form (test/erlang/stand_in/erx_device.erl). The
%% card answers the bring-up, CMD52 and CMD53 from its registers, and can stop answering,
%% time out a command or raise R5 flags, so each failure path and each deadline runs. As a
%% CYW43455 it reports its function count, sets I/O Ready in CCCR 03h a number of reads
%% after an enable, and answers a 4-byte read through function 1's backplane window from
%% its backplane words.

-module(erx_sdio_standin).

-export([card/1, player/1, set/3, log/1, writes/2, argument/2]).

-include("generated/erx_hw_sdhci.hrl").
-include("generated/erx_abi.hrl").

-define(BASE_HZ, 100000000).
%% The card's R4: its function count in bits 30:28, the 3.3 V window, and ready in bit 31
%% once asked with it.
-define(R4(Functions), ((Functions bsl 28) bor 16#00300000)).
-define(READY, 16#80000000).
%% Function 1's backplane window registers and the 4-byte access flag (if_bwfm_sdio.h).
-define(WINDOW_LOW, 16#1000A).
-define(WINDOW_MID, 16#1000B).
-define(WINDOW_HIGH, 16#1000C).
-define(ACCESS_4B, 16#8000).

%% A card as the player holds it: its registers by {Function, Address}, what it does with
%% a command (normal, silent: no event at all; timeout: the controller's command timeout;
%% each optionally only for one command index; {crc, command | data, Index}: that command
%% ends in the controller's command or data CRC error; {conflict, Index}: that command ends in the
%% command timeout and command CRC errors together, the controller's CMD line conflict (SD Host
%% Controller 4.20, 2.2.19, p.84, Table 2-26, p.85)), its R5 flags by address, the controller's
%% pending `interrupt` bits, how many polls after a command its answer shows there and
%% how many are left, the card interrupt's level, a transfer's remaining blocks and every call
%% the host made; and as a CYW43455: its function count, the reads of 03h after which it
%% shows I/O Ready (`never` for a function that never comes up; absent, 03h is a plain
%% register), and its backplane's words by address. The controller keeps bus power only
%% while it takes a card as inserted (SD Host Controller 4.20, 2.2.12, p.63). While the
%% card-detect test bits select it, the test level says whether a card is in (2.2.11,
%% p.60); otherwise the card-detect input does, which shows a card unless `detect` is
%% false. The reset for all clears the test bits and bus power. The `capabilities` word
%% is 0 unless given, a base-clock field of zero, so the record's `clock` is the base clock;
%% the `slotisr_ver` word names version 3.00 unless given (Host Controller 2.3.16, p.138).
card(Options) ->
    Player = spawn_link(fun() -> play(maps:merge(#{regs => #{}, mode => normal, flags => #{}, pending => 0,
                                                   delay => 0, hidden => 0, functions => 1, backplane => #{},
                                                   level => false, resp => 0, arg => 0, blk => 0,
                                                   blocks => [], written => <<>>, log => [],
                                                   detect => true, card_det => 0, force_card => 0, power_on => 0,
                                                   capabilities => 0, slotisr_ver => 16#00020000},
                                                 Options)) end),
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
device({read, interrupt}, #{hidden := Hidden, level := Level} = C) when Hidden > 0 ->
    {card_bit(Level, C), C#{hidden := Hidden - 1}};
device({read, interrupt}, #{pending := P, level := Level} = C) ->
    {P bor card_bit(Level, C), C};
device({read, {resp, 0}}, #{resp := R} = C) -> {R, C};
device({write, interrupt, V}, #{pending := P} = C) -> {ok, C#{pending := P band bnot V}};
device({write, arg, A}, C) -> {ok, C#{arg := A}};
device({write, blksizecnt, V}, C) -> {ok, C#{blk := V}};
device({command, Word}, C) -> {ok, command(?ERX_HW_SDHCI_CMDTM_CMD_INDEX_GET(Word), C)};
device({read_fifo, data, Count, Acc}, #{blocks := [Block | Rest], pending := P} = C) ->
    <<Words:(Count * 4)/binary, _/binary>> = <<Block/binary, 0:32>>,
    {<<Acc/binary, Words/binary>>, C#{blocks := Rest, pending := P bor next_block(Rest)}};
device({write_fifo, data, Bytes}, #{blocks := [_ | Rest], pending := P, written := W} = C) ->
    {ok, C#{blocks := Rest, written := <<W/binary, Bytes/binary>>, pending := P bor next_write(Rest)}};
device({write, _Register, _Value}, C) -> {ok, C};
device({write_field, _Register, _Field, _Value}, C) -> {ok, C}.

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

command(Index, #{mode := Mode} = C) ->
    case Mode of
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

answer(5, #{arg := 0, functions := Functions} = C) -> respond(?R4(Functions), 0, C);
answer(5, #{functions := Functions} = C) -> respond(?R4(Functions) bor ?READY, 0, C);
answer(3, C) -> respond(16#00010000, 0, C);
answer(7, C) -> respond(0, ?ERX_HW_SDHCI_INTERRUPT_DATA_END_MASK, C);
answer(52, #{arg := Arg, regs := Regs} = C) ->
    %% The card models no read-after-write, and a read's data bits must be 0
    %% (SDIO 3.00, 5.1, p.35).
    #{write := Write, function := Fn, address := Addr, data := Data, read_after_write := 0} =
        argument(erx_sdio_cmd52_argument, Arg),
    {Byte, Stored} = case Write of
                         1 -> {Data, C#{regs := Regs#{{Fn, Addr} => Data}}};
                         0 when Data =:= 0 -> register(Fn, Addr, C)
                     end,
    respond(r5(Addr, Byte, C), 0, Stored);
answer(53, #{arg := Arg, blk := Blk} = C) ->
    #{write := Write, function := Fn, address := Addr, block_mode := BlockMode} =
        argument(erx_sdio_cmd53_argument, Arg),
    {Size, Count} = case BlockMode of
                        0 -> {Blk band 16#3FF, 1};
                        1 -> {Blk band 16#3FF, Blk bsr 16}
                    end,
    Blocks = case backplane(Fn, Addr, C) of
                 {ok, Word} when Write =:= 0, Size =:= 4, Count =:= 1 -> [<<Word:32/little>>];
                 _ -> [<< <<(B rem 256)>> || B <- lists:seq(N * Size, N * Size + Size - 1) >>
                       || N <- lists:seq(0, Count - 1)]
             end,
    First = case Write of
                0 -> ?ERX_HW_SDHCI_INTERRUPT_DATA_AVAIL_MASK;
                1 -> ?ERX_HW_SDHCI_INTERRUPT_SPACE_AVAIL_MASK
            end,
    respond(r5(Addr, 0, C), First, C#{blocks := Blocks}).

%% The card reads an argument as abi/formats/sdio.txt lays it out, so a word
%% with a stuff bit set fails the case.
argument(Layout, Arg) ->
    {ok, #{argument := Fields}} = erx_abi_layout:decode(Layout, <<Arg:32/little>>),
    Fields.

r5(Addr, Byte, #{flags := Flags}) -> maps:get(Addr, Flags, 0) bor Byte.

%% A register's byte. CCCR 03h, I/O Ready, on a card that counts its reads, shows the
%% functions 02h enables once that many reads have passed, and none for `never`.
register(0, 16#03, #{ready := never} = C) ->
    {0, C};
register(0, 16#03, #{ready := 0, regs := Regs} = C) ->
    {maps:get({0, 16#02}, Regs, 0), C};
register(0, 16#03, #{ready := Reads} = C) ->
    {0, C#{ready := Reads - 1}};
register(Fn, Addr, #{regs := Regs} = C) ->
    {maps:get({Fn, Addr}, Regs, 0), C}.

%% The backplane word a function-1 access with the 4-byte flag reaches through the window
%% its registers set, if the card has one there.
backplane(1, Addr, #{regs := Regs, backplane := Backplane}) when Addr band ?ACCESS_4B =/= 0 ->
    Window = (maps:get({1, ?WINDOW_HIGH}, Regs, 0) bsl 24) bor (maps:get({1, ?WINDOW_MID}, Regs, 0) bsl 16)
        bor ((maps:get({1, ?WINDOW_LOW}, Regs, 0) band 16#80) bsl 8),
    maps:find(Window bor (Addr band 16#7FFF), Backplane);
backplane(_Fn, _Addr, _C) ->
    error.

respond(Response, Also, #{pending := P, delay := Delay} = C) ->
    C#{resp := Response, pending := P bor ?ERX_HW_SDHCI_INTERRUPT_RESPONSE_MASK bor Also,
      hidden := Delay}.

writes(Record, Register) ->
    [V || {write, R, V} <- log(Record), R =:= Register].

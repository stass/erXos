%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% The stand-in card of the SDIO host's tests and its client's (docs/design-wifi.md,
%% "Verification"): a process that plays the legacy controller with an SDIO card behind it
%% through the device stand-in's played form (test/erlang/stand_in/erx_device.erl). The
%% card answers the bring-up, CMD52 and CMD53 from its registers, and can stop answering,
%% time out a command or raise R5 flags, so each failure path and each deadline runs. As a
%% CYW43455 it reports its function count, sets I/O Ready in CCCR 03h a number of reads
%% after an enable, and answers a 4-byte read through function 1's backplane window from
%% its backplane words. Given `chip`, it plays the chip's bring-up too (`chip_register/3` below),
%% and with the chip's `firmware` what runs after it, function 2 and the SDIO core's
%% interrupt status and mailbox, which erx_bwfm_fake plays.

-module(erx_sdio_standin).

-export([card/1, player/1, set/3, log/1, writes/2, argument/2]).

-include("generated/erx_hw_sdhci.hrl").
-include("generated/erx_abi.hrl").

-define(BASE_HZ, 100000000).
%% The card's R4: its function count in bits 30:28, the 3.3 V window, and ready in bit 31
%% once asked with it.
-define(R4(Functions), ((Functions bsl 28) bor 16#00300000)).
-define(READY, 16#80000000).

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
                                                   capabilities => 0, slotisr_ver => 16#00020000,
                                                   chip => none, mem => #{}, settle => #{}, resets => #{},
                                                   avail => 0, alp_row => alp, target => none},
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
        {firmware, From, Message} ->
            {Answer, Next} = erx_bwfm_fake:info(Message, firmware(C)),
            _ = [From ! {firmware, Answer} || From =/= none],
            play(firmware(Next, C));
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
    {card_bit(level(C), C), C#{hidden := Hidden - 1}};
device({read, interrupt}, #{pending := P} = C) ->
    {P bor card_bit(level(C), C), C};
device({read, {resp, 0}}, #{resp := R} = C) -> {R, C};
device({write, interrupt, V}, #{pending := P} = C) -> {ok, C#{pending := P band bnot V}};
device({write, arg, A}, C) -> {ok, C#{arg := A}};
device({write, blksizecnt, V}, C) -> {ok, C#{blk := V}};
device({command, Word}, C) -> {ok, command(?ERX_HW_SDHCI_CMDTM_CMD_INDEX_GET(Word), C)};
device({read_fifo, data, Count, Acc}, #{blocks := [Block | Rest], pending := P} = C) ->
    <<Words:(Count * 4)/binary, _/binary>> = <<Block/binary, 0:32>>,
    {<<Acc/binary, Words/binary>>, C#{blocks := Rest, pending := P bor next_block(Rest)}};
device({write_fifo, data, Bytes}, #{blocks := [_ | Rest], pending := P, target := {f2, Acc}} = C) ->
    Frame = <<Acc/binary, Bytes/binary>>,
    Next = case Rest of
               [] -> firmware(erx_bwfm_fake:f2_write(Frame, firmware(C)), C#{target := none});
               _ -> C#{target := {f2, Frame}}
           end,
    {ok, Next#{blocks := Rest, pending := P bor next_write(Rest)}};
device({write_fifo, data, Bytes}, #{blocks := [_ | Rest], pending := P, target := Target} = C) when Target =/= none ->
    {ok, (stored(Target, Bytes, C))#{blocks := Rest, target := Target + byte_size(Bytes),
                                    pending := P bor next_write(Rest)}};
device({write_fifo, data, Bytes}, #{blocks := [_ | Rest], pending := P, written := W} = C) ->
    {ok, C#{blocks := Rest, written := <<W/binary, Bytes/binary>>, pending := P bor next_write(Rest)}};
device({write, _Register, _Value}, C) -> {ok, C};
device({write_field, _Register, _Field, _Value}, C) -> {ok, C}.

%% The card interrupt's level: as a chip with a firmware, the firmware's while CCCR 04h
%% enables function 1's interrupt and the master (SDIO 3.00, Table 6-1, p.43); otherwise
%% the `level` the test sets.
level(#{chip := #{firmware := Fw}, regs := Regs}) ->
    maps:get({0, 16#04}, Regs, 0) band 3 =:= 3 andalso erx_bwfm_fake:level(Fw);
level(#{level := Level}) ->
    Level.

%% What the card does with a command: a chip whose firmware has gone times out every one.
mode(#{chip := #{firmware := Fw}, mode := Mode}) ->
    case erx_bwfm_fake:gone(Fw) of
        true -> timeout;
        false -> Mode
    end;
mode(#{mode := Mode}) ->
    Mode.

firmware(#{chip := #{firmware := Fw}}) -> Fw.
firmware(Fw, #{chip := Chip} = C) -> C#{chip := Chip#{firmware := Fw}}.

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
                         1 -> {Data, written(Fn, Addr, Data, maps:get({Fn, Addr}, Regs, 0),
                                             C#{regs := Regs#{{Fn, Addr} => Data}})};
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
    {Blocks, Accessed} = case backplane(Fn, Addr, C) of
                 f2 when Write =:= 0 ->
                     {Bytes, Fw} = erx_bwfm_fake:f2_read(Size * Count, firmware(C)),
                     {[binary:part(Bytes, N * Size, Size) || N <- lists:seq(0, Count - 1)], firmware(Fw, C)};
                 f2 ->
                     {[<<>> || _ <- lists:seq(1, Count)], C#{target := {f2, <<>>}}};
                 {chip, Base} when Write =:= 0 ->
                     {Bytes, Read} = memory(Base, Size * Count, C),
                     {[binary:part(Bytes, N * Size, Size) || N <- lists:seq(0, Count - 1)], Read};
                 {chip, Base} ->
                     {[<<>> || _ <- lists:seq(1, Count)], C#{target := Base}};
                 {ok, Word} when Write =:= 0, Size =:= 4, Count =:= 1 -> {[<<Word:32/little>>], C};
                 _ -> {[<< <<(B rem 256)>> || B <- lists:seq(N * Size, N * Size + Size - 1) >>
                       || N <- lists:seq(0, Count - 1)], C}
             end,
    First = case Write of
                0 -> ?ERX_HW_SDHCI_INTERRUPT_DATA_AVAIL_MASK;
                1 -> ?ERX_HW_SDHCI_INTERRUPT_SPACE_AVAIL_MASK
            end,
    respond(r5(Addr, 0, C), First, Accessed#{blocks := Blocks}).

%% The card reads an argument as abi/formats/sdio.txt lays it out, so a word
%% with a stuff bit set fails the case.
argument(Layout, Arg) ->
    {ok, #{argument := Fields}} = erx_abi_layout:decode(Layout, <<Arg:32/little>>),
    Fields.

r5(Addr, Byte, #{flags := Flags}) -> maps:get(Addr, Flags, 0) bor Byte.

%% A register's byte. CCCR 03h, I/O Ready, on a card that counts its reads, shows the
%% functions 02h enables once that many reads have passed, and none for `never`.
register(Fn, Addr, #{chip := Chip} = C) when Chip =/= none ->
    chip_register(Fn, Addr, C);
register(0, 16#03, #{ready := never} = C) ->
    {0, C};
register(0, 16#03, #{ready := 0, regs := Regs} = C) ->
    {maps:get({0, 16#02}, Regs, 0), C};
register(0, 16#03, #{ready := Reads} = C) ->
    {0, C#{ready := Reads - 1}};
register(Fn, Addr, #{regs := Regs} = C) ->
    {maps:get({Fn, Addr}, Regs, 0), C}.

%% The backplane word a function-1 access with the 4-byte flag reaches through the window
%% its registers set, if the card has one there; as a chip, the address it reaches.
backplane(1, Addr, #{regs := Regs, backplane := Backplane} = C) when Addr band ?ERX_BWFM_WINDOW_ACCESS_4B =/= 0 ->
    Window = (maps:get({1, ?ERX_BWFM_F1_WINDOW_HIGH}, Regs, 0) bsl 24) bor (maps:get({1, ?ERX_BWFM_F1_WINDOW_MID}, Regs, 0) bsl 16)
        bor ((maps:get({1, ?ERX_BWFM_F1_WINDOW_LOW}, Regs, 0) band 16#80) bsl 8),
    case C of
        #{chip := none} -> maps:find(Window bor (Addr band ?ERX_BWFM_WINDOW_OFFSET_MASK), Backplane);
        _Chip -> {chip, Window bor (Addr band ?ERX_BWFM_WINDOW_OFFSET_MASK)}
    end;
backplane(2, _Addr, #{chip := #{firmware := _}}) ->
    f2;
backplane(_Fn, _Addr, _C) ->
    error.

respond(Response, Also, #{pending := P, delay := Delay} = C) ->
    C#{resp := Response, pending := P bor ?ERX_HW_SDHCI_INTERRUPT_RESPONSE_MASK bor Also,
      hidden := Delay}.

writes(Record, Register) ->
    [V || {write, R, V} <- log(Record), R =:= Register].

%%% The chip

%% As a chip (`chip` given), the card plays the CYW43455's bring-up (docs/design-wifi.md,
%% "The chip"): function 1 and 2's I/O Ready after their enables, the ALP and HT clocks
%% after their requests, KSO's device-on after its writes, each core's reset control
%% after a reset or a release is written, the CR4's bank information by the bank index
%% last written, and the PMU's chip-control data, over a backplane whose bytes the host
%% writes and reads back through function 1's window; a `corrupt` address stores its byte
%% with bit 0 flipped. Each wait of the table settles a number of reads after its change
%% (writes for `kso`), the `late` count for its row, 0 unless given, or never.
chip_register(0, 16#03, #{regs := Regs} = C) ->
    Enabled = maps:get({0, 16#02}, Regs, 0),
    lists:foldl(fun({Bit, Wait}, {Ready, Acc}) when Enabled band Bit =/= 0 ->
                        {Settled, Next} = settled(Wait, Wait, Acc),
                        {Ready bor (case Settled of true -> Bit; false -> 0 end), Next};
                   (_Off, Done) -> Done
                end, {0, C}, [{2, f1_ready}, {4, f2_ready}]);
chip_register(1, ?ERX_BWFM_F1_CHIP_CLOCK, #{regs := Regs} = C) ->
    Clock = fun({Request, Wait, Bits}, Acc = #{avail := Avail}) ->
                    case maps:get({1, ?ERX_BWFM_F1_CHIP_CLOCK}, Regs, 0) band Request =/= 0 of
                        true ->
                            case settled(Wait, Wait, Acc) of
                                {true, Next} -> Next#{avail := Avail bor Bits};
                                {false, Next} -> Next
                            end;
                        false -> Acc
                    end
            end,
    Next = lists:foldl(Clock, C, [{?ERX_BWFM_CLOCK_ALP_REQUEST, maps:get(alp_row, C), ?ERX_BWFM_CLOCK_ALP_AVAILABLE},
                                  {?ERX_BWFM_CLOCK_HT_REQUEST, ht,
                                   ?ERX_BWFM_CLOCK_HT_AVAILABLE bor ?ERX_BWFM_CLOCK_ALP_AVAILABLE}]),
    {(maps:get({1, ?ERX_BWFM_F1_CHIP_CLOCK}, Regs, 0) band 16#3F) bor maps:get(avail, Next), Next};
chip_register(1, ?ERX_BWFM_F1_SLEEP, #{regs := Regs, settle := Settle} = C) ->
    Written = maps:get({1, ?ERX_BWFM_F1_SLEEP}, Regs, 0) band ?ERX_BWFM_SLEEP_KSO,
    Awake = case {maps:find(kso, Settle), late(kso, C)} of
                {{ok, Writes}, Late} when Late =/= never, Writes >= Late -> ?ERX_BWFM_SLEEP_DEVICE_ON;
                _ -> 0
            end,
    {Written bor Awake, C};
chip_register(Fn, Addr, #{regs := Regs} = C) ->
    {maps:get({Fn, Addr}, Regs, 0), C}.

%% A register write's effect on the waits: an enable starts its function's, a clock
%% request its clock's, and each KSO write counts toward `kso` from the first. The clock
%% register written 0 releases both clocks, and an ALP request after it is the
%% download's, the `download_alp` row's.
written(Fn, Addr, Data, Old, #{chip := Chip, settle := Settle, alp_row := Alp} = C)
  when Chip =/= none ->
    Released = {Fn, Addr, Data} =:= {1, ?ERX_BWFM_F1_CHIP_CLOCK, 0},
    Starts = case {Fn, Addr} of
                 {0, 16#02} -> [Wait || {Bit, Wait} <- [{2, f1_ready}, {4, f2_ready}],
                                        Data band Bit =/= 0, Old band Bit =:= 0];
                 {1, ?ERX_BWFM_F1_CHIP_CLOCK} ->
                     [Wait || {Bit, Wait} <- [{?ERX_BWFM_CLOCK_ALP_REQUEST, Alp}, {?ERX_BWFM_CLOCK_HT_REQUEST, ht}],
                              Data band Bit =/= 0];
                 _ -> []
             end,
    Counted = case {Fn, Addr} of
                  {1, ?ERX_BWFM_F1_SLEEP} when Data band ?ERX_BWFM_SLEEP_KSO =/= 0 ->
                      Settle#{kso => case maps:find(kso, Settle) of {ok, N} -> N + 1; error -> 0 end};
                  _ -> Settle
              end,
    case Released of
        true -> C#{settle := Counted, avail := 0, alp_row := download_alp};
        false -> C#{settle := maps:merge(Counted, maps:from_keys(Starts, 0))}
    end;
written(_Fn, _Addr, _Data, _Old, C) ->
    C.

%% Whether the wait Key, of the table's row Name, has settled at this read, counting it.
settled(Key, Name, #{settle := Settle} = C) ->
    Count = maps:get(Key, Settle, 0),
    Late = late(Name, C),
    {Late =/= never andalso Count >= Late, C#{settle := Settle#{Key => Count + 1}}}.

late(Name, #{chip := #{late := Late}}) -> maps:get(Name, Late, 0);
late(_Name, _C) -> 0.

%% Bytes stored at Address, a reset control's write noted as the change of its wait.
stored(Address, Bytes, #{chip := Chip, mem := Mem} = C) ->
    Corrupt = maps:get(corrupt, Chip, none),
    Stored = lists:foldl(fun({At, Byte}, Acc) when At =:= Corrupt -> Acc#{At => Byte bxor 1};
                            ({At, Byte}, Acc) -> Acc#{At => Byte}
                         end, Mem, lists:zip(lists:seq(Address, Address + byte_size(Bytes) - 1),
                                             binary_to_list(Bytes))),
    Reset = lists:foldl(fun(Wrapper, Acc) -> reset_written(Wrapper + ?ERX_BWFM_AGENT_RESET_CTL, Address, Bytes, Acc) end,
                        C#{mem := Stored}, maps:get(wrappers, Chip, [])),
    firmware_written(Address, Bytes, Reset).

%% As a chip with a firmware: a word written to an SDIO core register goes to the
%% firmware, and the CR4's I/O control written without its halt once the vector is at
%% address 0 starts it.
firmware_written(Address, <<Value:32/little>>, #{chip := #{firmware := Fw, sdio := Sdio, cr4_wrapper := Cr4},
                                                 mem := Mem} = C) ->
    if
        Address >= Sdio, Address < Sdio + 16#1000 ->
            firmware(erx_bwfm_fake:core_write(Address - Sdio, Value, Fw), C);
        Address =:= Cr4 + ?ERX_BWFM_AGENT_IO_CTL, Value band ?ERX_BWFM_AGENT_CPU_HALT =:= 0, is_map_key(0, Mem) ->
            firmware(erx_bwfm_fake:started(Fw), C);
        true ->
            C
    end;
firmware_written(_Address, _Bytes, C) ->
    C.

reset_written(Register, Register, <<Value:32/little>>, #{resets := Resets, settle := Settle} = C) ->
    Mode = case Value band ?ERX_BWFM_AGENT_RESET of 0 -> core_release; _ -> core_reset end,
    case maps:find(Register, Resets) of
        {ok, Mode} -> C;
        _ -> C#{resets := Resets#{Register => Mode}, settle := Settle#{{reset, Register} => 0}}
    end;
reset_written(_Register, _Address, _Bytes, C) ->
    C.

%% Length bytes from Address: a core's reset control, the CR4's bank information and the
%% PMU's chip-control data as the chip answers them, otherwise what was written there or
%% the backplane's initial words.
memory(Address, 4, #{chip := Chip, resets := Resets} = C) when is_map_key(Address, Resets) ->
    Mode = maps:get(Address, Resets),
    {Settled, Next} = settled({reset, Address}, Mode, C),
    Value = case {Mode, Settled} of
                {core_reset, true} -> ?ERX_BWFM_AGENT_RESET;
                {core_reset, false} -> 0;
                {core_release, true} -> 0;
                {core_release, false} -> ?ERX_BWFM_AGENT_RESET
            end,
    _ = Chip,
    {<<Value:32/little>>, Next};
memory(Address, 4, #{chip := #{sdio := Sdio, firmware := Fw}} = C) when Address >= Sdio, Address < Sdio + 16#1000 ->
    case erx_bwfm_fake:core_read(Address - Sdio, Fw) of
        none -> {bytes(Address, 4, C), C};
        Word -> {<<Word:32/little>>, C}
    end;
memory(Address, 4, #{chip := #{cr4 := Cr4, banks := Banks}} = C) when Address =:= Cr4 + ?ERX_BWFM_CR4_BANK_INFO ->
    <<Index:32/little>> = bytes(Cr4 + ?ERX_BWFM_CR4_BANK_INDEX, 4, C),
    {<<(lists:nth(Index + 1, Banks)):32/little>>, C};
memory(Address, 4, #{chip := #{pmu := Pmu, sr := Sr}} = C) when Address =:= Pmu + ?ERX_BWFM_PMU_CHIP_CONTROL_DATA ->
    {<<Sr:32/little>>, C};
memory(Address, Length, C) ->
    {bytes(Address, Length, C), C}.

bytes(Address, Length, #{mem := Mem, backplane := Words}) ->
    << <<(case Mem of
              #{At := Byte} -> Byte;
              _ -> (maps:get(At band bnot 3, Words, 0) bsr (8 * (At band 3))) band 16#FF
          end)>> || At <- lists:seq(Address, Address + Length - 1) >>.

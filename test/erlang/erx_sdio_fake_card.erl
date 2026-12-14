%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_sdio_fake_card).
-moduledoc """
Test only: the fake SDIO card (docs/design-wifi.md, "Verification"), a pure model of the
card behind the `sdio` interface, answering at the level of its commands: CMD5's R4, a
CMD52's R5 and a CMD53's blocks. Two players drive it: the stand-in controller of the
host's tests (test/erlang/erx_sdio_standin.erl), which plays the legacy controller's
registers around it, and the stand-in host of the `virt` test image (erx_sdio_fake_host),
which plays the `sdio` interface's host around it, so hosted mode and the guest run one
card.

A card is a map: its registers by {Function, Address}, its R5 flags by address, its
function count, the interrupt `level` a test sets for a card that is no chip, the bytes a
CMD53 wrote where no backplane reaches (`written`) and the transfer a CMD53 write has
started (`target`); and as a CYW43455: the reads of CCCR 03h after which it shows I/O
Ready (`ready`, `never` for a function that never comes up; absent, 03h is a plain
register), its backplane's initial words by address, the bytes the host wrote there
(`mem`), the settling waits, the cores' reset controls, the clocks available, and the
chip (`chip`, `none` for a plain card), whose `firmware` erx_bwfm_fake plays.
""".

-export([new/1, r4/2, direct/5, read/5, write/4, write_block/2, interrupt/1, gone/1, message/2]).

-export_type([card/0]).

-include("generated/erx_abi.hrl").

%% The card's R4: its function count in bits 30:28, the 3.3 V window, and ready in bit 31
%% once asked with it.
-define(R4(Functions), ((Functions bsl 28) bor 16#00300000)).
-define(READY, 16#80000000).

-type card() :: #{atom() => term()}.

-doc "A card of Options over the defaults: a plain card of one function, no chip.".
-spec new(map()) -> card().
new(Options) ->
    maps:merge(#{regs => #{}, flags => #{}, functions => 1, backplane => #{}, level => false,
                 written => <<>>, target => none, chip => none, mem => #{}, settle => #{},
                 resets => #{}, avail => 0, alp_row => alp},
               Options).

-doc "CMD5's R4 for its argument: the window and function count, ready once asked with a window.".
-spec r4(non_neg_integer(), card()) -> non_neg_integer().
r4(0, #{functions := Functions}) -> ?R4(Functions);
r4(_Window, #{functions := Functions}) -> ?R4(Functions) bor ?READY.

-doc """
A CMD52 of Write (0 or 1) at {Fn, Addr}: its R5 word, the register's byte under the
address's flags, and the card after it. The card models no read-after-write, and a
read's data bits must be 0 (SDIO 3.00, 5.1, p.35).
""".
-spec direct(0 | 1, non_neg_integer(), non_neg_integer(), byte(), card()) -> {non_neg_integer(), card()}.
direct(1, Fn, Addr, Data, #{regs := Regs} = C) ->
    Stored = written(Fn, Addr, Data, maps:get({Fn, Addr}, Regs, 0), C#{regs := Regs#{{Fn, Addr} => Data}}),
    {r5(Addr, Data, C), Stored};
direct(0, Fn, Addr, 0, C) ->
    {Byte, Read} = register(Fn, Addr, C),
    {r5(Addr, Byte, C), Read}.

-doc """
A CMD53 read of Count blocks of Size bytes at {Fn, Addr}: its R5 word, the blocks and the
card after it. Function 2 of a chip reads the firmware's frames; function 1 with the
4-byte flag reaches the backplane through the window; any other address reads a counting
pattern.
""".
-spec read(non_neg_integer(), non_neg_integer(), pos_integer(), pos_integer(), card()) ->
          {non_neg_integer(), [binary()], card()}.
read(Fn, Addr, Size, Count, C) ->
    {Bytes, Next} = case backplane(Fn, Addr, C) of
                        f2 ->
                            {Frames, Fw} = erx_bwfm_fake:f2_read(Size * Count, firmware(C)),
                            {Frames, firmware(Fw, C)};
                        {chip, Base} -> memory(Base, Size * Count, C);
                        {ok, Word} when Size =:= 4, Count =:= 1 -> {<<Word:32/little>>, C};
                        _ -> {<< <<(B rem 256)>> || B <- lists:seq(0, Size * Count - 1) >>, C}
                    end,
    {r5(Addr, 0, C), [binary:part(Bytes, N * Size, Size) || N <- lists:seq(0, Count - 1)], Next}.

-doc """
A CMD53 write of Count blocks at {Fn, Addr}: its R5 word and the card awaiting the blocks,
which write_block/2 takes one at a time. Function 2 of a chip takes one frame for the
firmware; function 1 through the window stores its bytes on the backplane; any other
address keeps them in `written`.
""".
-spec write(non_neg_integer(), non_neg_integer(), pos_integer(), card()) -> {non_neg_integer(), card()}.
write(Fn, Addr, Count, C) ->
    Target = case backplane(Fn, Addr, C) of
                 f2 -> {f2, <<>>};
                 {chip, Base} -> {mem, Base};
                 _ -> written
             end,
    {r5(Addr, 0, C), C#{target := {Target, Count}}}.

-doc "One block of the CMD53 write in progress, the frame given to the firmware with its last block.".
-spec write_block(binary(), card()) -> card().
write_block(Bytes, #{target := {{f2, Acc}, 1}} = C) ->
    firmware(erx_bwfm_fake:f2_write(<<Acc/binary, Bytes/binary>>, firmware(C)), C#{target := none});
write_block(Bytes, #{target := {{f2, Acc}, Left}} = C) ->
    C#{target := {{f2, <<Acc/binary, Bytes/binary>>}, Left - 1}};
write_block(Bytes, #{target := {{mem, At}, Left}} = C) ->
    remaining((stored(At, Bytes, C))#{target := {{mem, At + byte_size(Bytes)}, Left}});
write_block(Bytes, #{target := {written, Left}, written := W} = C) ->
    remaining(C#{written := <<W/binary, Bytes/binary>>, target := {written, Left}}).

remaining(#{target := {_Target, 1}} = C) -> C#{target := none};
remaining(#{target := {Target, Left}} = C) -> C#{target := {Target, Left - 1}}.

-doc """
The card interrupt's level: as a chip with a firmware, the firmware's while CCCR 04h
enables function 1's interrupt and the master (SDIO 3.00, Table 6-1, p.43); otherwise the
`level` a test sets.
""".
-spec interrupt(card()) -> boolean().
interrupt(#{chip := #{firmware := Fw}, regs := Regs}) ->
    maps:get({0, 16#04}, Regs, 0) band 3 =:= 3 andalso erx_bwfm_fake:level(Fw);
interrupt(#{level := Level}) ->
    Level.

-doc "Whether the card answers no command: a chip whose firmware has gone.".
-spec gone(card()) -> boolean().
gone(#{chip := #{firmware := Fw}}) -> erx_bwfm_fake:gone(Fw);
gone(_C) -> false.

-doc "A message to the chip's firmware, as erx_bwfm_fake:info/2 takes it: its answer and the card after it.".
-spec message(term(), card()) -> {term(), card()}.
message(Message, C) ->
    {Answer, Next} = erx_bwfm_fake:info(Message, firmware(C)),
    {Answer, firmware(Next, C)}.

firmware(#{chip := #{firmware := Fw}}) -> Fw.
firmware(Fw, #{chip := Chip} = C) -> C#{chip := Chip#{firmware := Fw}}.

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
memory(Address, 4, #{resets := Resets} = C) when is_map_key(Address, Resets) ->
    Mode = maps:get(Address, Resets),
    {Settled, Next} = settled({reset, Address}, Mode, C),
    Value = case {Mode, Settled} of
                {core_reset, true} -> ?ERX_BWFM_AGENT_RESET;
                {core_reset, false} -> 0;
                {core_release, true} -> 0;
                {core_release, false} -> ?ERX_BWFM_AGENT_RESET
            end,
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

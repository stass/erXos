%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_bwfm_boot).
-moduledoc """
The chip's bring-up as a pure state machine (docs/design-wifi.md, "The chip", its
"Bring-up", "The ROM and the RAM", "Waits" and "The files"), from the attached card
to a firmware whose function 2 is ready, in OpenBSD's order: block sizes and
function 1, the ALP clock forced and the pull-ups off, the chip's identity, its
cores from the enumeration ROM, the ARM CR4 halted and the 802.11 core disabled,
the RAM's size, the PMU's revision, KSO, the card-control reset and the PMU's
resource reload with the clock released, the ALP clock asked for again, the
firmware at the RAM's base and the NVRAM at its top, each written and read back
two backplane windows to a list, the CR4 started at the firmware's first word,
the clock released and the HT clock awaited, the protocol version in the SDIO
core's mailbox, function 2, the interrupt mask, watermark and enables, and
save-and-restore where the PMU is of revision 17 or later and its chip-control
register 3 reports it.

Each answer is the next action for erx_bwfm to perform: an `sdio` step list to
run, a wait before the next poll, the chip up, or the bring-up failed. The process
feeds back each list's answer as erx_sdio:run/3 gave it, or `waited` once a wait
has passed, with the monotonic time in ms.

The plan is a list of operations taken in order; an operation is one list whose
answer it takes, a wait of the table, or a step that only decides (the size check)
or expands into further operations (a core's reset). Every wait is a row of
`erx_abi_waits:wifi/0`: the list that makes the change ends with a read of the
register unless the row's first read waits for the first poll, each poll runs the
row's list every `wifi_wait_poll_ms` as a timer between lists, and a wait that has
not reached its state at its bound, counted from the answer of the list that made
the change, fails the bring-up as `{wait, Name}`. There is no second outcome: a
core that misses its reset ends the bring-up, where both drivers print and go on.

Everything the card answers is untrusted. An answer of another shape than its list
asked for fails as `malformed`, checked once for every list before any value is
read; a chip other than the CYW43455 as `{chip, Id, Rev}`; a ROM `erx_bwfm_chip`
refuses as `{erom, Reason}`; firmware and NVRAM that together pass the RAM the chip
reports as `too_large`, before anything is written, so every write and read-back
lies inside that RAM; and a block that reads back otherwise as `readback`. The
firmware and the NVRAM text are the caller's bytes; an NVRAM `erx_bwfm_nvram`
refuses fails as `{nvram, Reason}`, and a firmware without its first word, the
CR4's reset vector, as `{firmware, short}`.
""".

-include("generated/erx_abi.hrl").

-export([start/1, next/3, talk/3, heard/3]).

-export_type([boot/0, action/0, reason/0, files/0, chip/0, talk/0, said/0, description/0]).

%% A function's bit in I/O Enable and I/O Ready, and the master interrupt enable (SDIO
%% 3.00, Table 6-2, p.44).
-define(FN_BIT(Fn), (1 bsl (Fn))).
-define(MASTER_BIT, 1).
%% Function 1's block size, a backplane window's base, and a word's largest value.
-define(BLOCK, ?ERX_BWFM_F1_BLOCK).
-define(WINDOW_BASE(Address), ((Address) band bnot ?ERX_BWFM_WINDOW_OFFSET_MASK)).
-define(WORD_MAX, 16#FFFFFFFF).

-doc "The firmware image, the NVRAM text and the CLM blob the chip process read from its files.".
-type files() :: #{firmware := binary(), nvram := binary(), clm := binary()}.
-doc "The chip once its firmware runs: identity, RAM, the NVRAM's address, save-and-restore and the SDIO core's base.".
-type chip() :: #{id := ?ERX_BWFM_CHIP_43455, rev := 0..?ERX_BWFM_CHIP_REV_MASK, ram := pos_integer(),
                  mac := <<_:48>> | none, save_restore := boolean(), sdio := non_neg_integer()}.
-doc "What erx_bwfm does next.".
-type action() :: {run, [erx_sdio:step()]} | {wait, pos_integer()} | {up, chip()} | {fail, reason()}.
-doc """
Why the bring-up failed: a wait of the table past its bound, a chip other than the
43455, a ROM refused, files that do not fit or a firmware without its reset vector,
an NVRAM refused, a read-back that differs, an answer of another shape than its
list, a step's error with its index, or the run's own error (`failed` when the
attachment ended, `stale`, `busy`).
""".
-type reason() :: {wait, atom()} | {chip, 0..?ERX_BWFM_CHIP_ID_MASK, 0..?ERX_BWFM_CHIP_REV_MASK}
                | {erom, erx_bwfm_chip:reason()} | too_large | {firmware, short} | {nvram, term()}
                | readback | malformed | {step, non_neg_integer(), term()} | atom().
-type event() :: {ok, list()} | {error, {non_neg_integer(), term()}, list()} | {error, term()} | waited.

%% A wait of the table: its row's name, the list each poll runs, and the state of the
%% last value read that ends it.
-record(wait, {name :: atom(), poll :: [erx_sdio:step()],
               until :: {all | any | clear, non_neg_integer()} | {equal, non_neg_integer()}}).

%% The operations still to take, what the chip has told so far, and what is in flight: a
%% list with its steps, or a wait sleeping until its next poll.
-record(boot, {todo :: [term()], facts :: map(),
               doing :: {{list, term()} | {poll, #wait{}, integer()} | {change, #wait{}}, [erx_sdio:step()]}
                      | {sleeping, #wait{}, integer()} | none}).
-opaque boot() :: #boot{}.

%% An answer to cur_etheraddr that could be this board's own (docs/design-wifi.md, "The
%% address"): unicast, not zero, not Broadcom's default (brcmfmac common.c:258) and not the
%% NVRAM text's, which every Pi shares.
-define(BROADCOM_DEFAULT, <<16#00, 16#90, 16#4C, 16#C5, 16#12, 16#38>>).

-doc """
The chip's description, `{chip, _}`'s fields: its id and revision, the firmware's
and the CLM's version texts and `cap`'s words, each the firmware's bytes before
their first NUL, whether `mfp` answered, and wlan0's address with its source.
""".
-type description() :: #{id := ?ERX_BWFM_CHIP_43455, rev := 0..?ERX_BWFM_CHIP_REV_MASK, firmware := binary(),
                         clm := binary(), cap := [binary()], mfp := boolean(),
                         address := {chip | random, <<_:48>>}}.
-doc """
What the chip process does in the conversation: make a request, log a text of the
firmware's after its label as one record, log the address with its source, hold
the description, or end.
""".
-type said() :: {ask, erx_bwfm_bus:kind(), atom(), binary()} | {text, binary(), binary()}
              | {address, chip | random, <<_:48>>} | {chip, description()} | {fail, talk_reason()}.
-doc """
Why the conversation ends: a request refused with the firmware's status, or
answered with a text without its NUL or out of turn; a CLM chunk refused, with
its number, its status and what `clmload_status` read.
""".
-type talk_reason() :: {control, atom(), integer() | erx_bwfm_bcdc:reason() | unexpected}
                     | {clmload, pos_integer(), integer(), integer() | {unread, term()}}.

%% The conversation: the chip, the CLM still to send and the chunks sent, the random
%% address, what the description holds so far, and the reply it waits on.
-record(talk, {chip :: chip(), clm :: binary(), chunk = 0 :: non_neg_integer(), random :: <<_:48>>,
               said = #{} :: map(),
               doing :: ver | address | set_address | {clm, pos_integer()} | {clm_refused, pos_integer(), integer()}
                      | clmver | cap | mfp | {settings, [atom()]} | done}).
-opaque talk() :: #talk{}.

%% The bring-up in order (docs/design-wifi.md, "Bring-up").
-define(PLAN, [f1, alp, identity, rom, halt, ram, pmu_revision, kso, card_reset, files, download_clock,
               {load, firmware}, {check, firmware}, {load, nvram}, {check, nvram}, activate,
               ht, f2, interrupts, save_restore_read, save_restore]).

-doc "The first action, once the card is attached, over the caller's files.".
-spec start(files()) -> {action(), boot()}.
start(#{firmware := Firmware, nvram := Nvram}) when is_binary(Firmware), is_binary(Nvram) ->
    advance(#boot{todo = ?PLAN, facts = #{files => {Firmware, Nvram}}, doing = none}).

-doc "The action after Event, at Now ms.".
-spec next(event(), integer(), boot()) -> {action(), boot()} | {action(), done}.
next({error, {Index, Why}, _Results}, _Now, _Boot) ->
    fail({step, Index, Why});
next({error, Why}, _Now, _Boot) ->
    fail(Why);
next(waited, _Now, #boot{doing = {sleeping, #wait{poll = Steps} = Wait, Deadline}} = Boot) ->
    {{run, Steps}, Boot#boot{doing = {{poll, Wait, Deadline}, Steps}}};
next({ok, Results}, Now, #boot{doing = {Doing, Steps}} = Boot) ->
    try
        took(Doing, values(Steps, Results), Now, Boot)
    catch
        throw:Reason -> fail(Reason)
    end;
next(_Event, _Now, _Boot) ->
    fail(malformed).

fail(Reason) ->
    {{fail, Reason}, done}.

%% The values a list's reads gave, in order, once every answer has its step's shape: ok
%% for a write, a byte for a CMD52 read, and as many bytes as asked for a CMD53 read.
values(Steps, Results) when length(Steps) =:= length(Results) ->
    lists:filtermap(fun answered/1, lists:zip(Steps, Results));
values(_Steps, _Results) ->
    throw(malformed).

answered({{read, _Fn, _Addr}, Byte}) when is_integer(Byte), Byte >= 0, Byte =< 16#FF -> {true, Byte};
answered({{read, _Fn, _Addr, Len, _Incr}, Bytes}) when byte_size(Bytes) =:= Len -> {true, Bytes};
answered({Step, ok}) when element(1, Step) =:= write; element(1, Step) =:= block_size -> false;
answered(_Mismatch) -> throw(malformed).

took({list, Op}, Values, _Now, #boot{facts = Facts, todo = Todo} = Boot) ->
    {Ops, Taken} = take(Op, Values, Facts),
    advance(Boot#boot{todo = Ops ++ Todo, facts = Taken});
took({change, #wait{name = Name} = Wait}, Values, Now, Boot) ->
    took({poll, Wait, Now + maps:get(Name, erx_abi_waits:wifi())}, Values, Now, Boot);
took({poll, #wait{name = Name, until = Until} = Wait, Deadline}, Values, Now, #boot{facts = Facts} = Boot) ->
    case reached(Until, Values) of
        {true, Value} -> advance(Boot#boot{facts = Facts#{Name => Value}});
        false when Now >= Deadline -> fail({wait, Name});
        false -> {{wait, ?ERX_WIFI_WAIT_POLL_MS}, Boot#boot{doing = {sleeping, Wait, Deadline}}}
    end.

%% Whether the last value read reaches the wait's state; a list that reads nothing, the
%% change of a row whose first read waits for the first poll, has not reached it yet.
reached(_Until, []) ->
    false;
reached(Until, Values) ->
    Value = case lists:last(Values) of
                <<Word:32/little>> -> Word;
                Byte -> Byte
            end,
    case Until of
        {all, Mask} when Value band Mask =:= Mask -> {true, Value};
        {any, Mask} when Value band Mask =/= 0 -> {true, Value};
        {clear, Mask} when Value band Mask =:= 0 -> {true, Value};
        {equal, Value} -> {true, Value};
        _Other -> false
    end.

advance(#boot{todo = [Op | Todo], facts = Facts} = Boot) ->
    case begin_op(Op, Facts) of
        {list, Steps} -> {{run, Steps}, Boot#boot{todo = Todo, doing = {{list, Op}, Steps}}};
        {change, Wait, Steps} -> {{run, Steps}, Boot#boot{todo = Todo, doing = {{change, Wait}, Steps}}};
        {then, Ops, Next} -> advance(Boot#boot{todo = Ops ++ Todo, facts = Next})
    end;
advance(#boot{todo = [], facts = Facts}) ->
    #{cores := #{sdio := #{base := Sdio}}} = Facts,
    {{up, (maps:with([id, rev, ram, mac, save_restore], Facts))#{sdio => Sdio}}, done}.

%%% The operations: each begins as a list, a wait or further operations

begin_op(f1, _Facts) ->
    {change, #wait{name = f1_ready, poll = [{read, 0, ?ERX_SDIO_CCCR_IO_READY}], until = {all, ?FN_BIT(1)}},
     [{block_size, 1, ?ERX_BWFM_F1_BLOCK}, {block_size, 2, ?ERX_BWFM_F2_BLOCK},
      {write, 0, ?ERX_SDIO_CCCR_IO_ENABLE, ?FN_BIT(1)}, {read, 0, ?ERX_SDIO_CCCR_IO_READY}]};
%% The ALP clock requested with the PLL forced off, until ALP or HT reads available
%% (if_bwfm_sdio.c:294-297, 1008-1032).
begin_op(alp, _Facts) ->
    Clock = [{read, 1, ?ERX_BWFM_F1_CHIP_CLOCK}],
    {change, #wait{name = alp, poll = Clock,
                   until = {any, ?ERX_BWFM_CLOCK_ALP_AVAILABLE bor ?ERX_BWFM_CLOCK_HT_AVAILABLE}},
     [{write, 1, ?ERX_BWFM_F1_CHIP_CLOCK, ?ERX_BWFM_CLOCK_ALP_REQUEST bor ?ERX_BWFM_CLOCK_HW_REQUEST_OFF}
      | Clock]};
%% ALP forced once available and the SDIO pull-ups turned off (if_bwfm_sdio.c:1034-1039;
%% brcmfmac sdio.c:3880-3885); the chip id, the common core's capabilities and extended
%% capabilities, and its ROM pointer.
begin_op(identity, _Facts) ->
    {list, [{write, 1, ?ERX_BWFM_F1_CHIP_CLOCK, ?ERX_BWFM_CLOCK_HW_REQUEST_OFF bor ?ERX_BWFM_CLOCK_FORCE_ALP},
            {write, 1, ?ERX_BWFM_F1_PULLUP, 0}
            | backplane([{read, ?ERX_BWFM_CHIP_BASE},
                         {read, ?ERX_BWFM_CHIP_BASE + ?ERX_BWFM_CHIP_CAPABILITIES},
                         {read, ?ERX_BWFM_CHIP_BASE + ?ERX_BWFM_CHIP_CAPABILITIES_EXT},
                         {read, ?ERX_BWFM_CHIP_BASE + ?ERX_BWFM_CHIP_ROM_POINTER}])]};
begin_op(rom, #{rom := {Address, Length}}) ->
    {list, backplane([{read, Address, Length}])};
%% The PMU's revision from its capabilities where the common core reports a PMU, 0 where it
%% reports none (bwfm.c:980-985; brcmfmac chip.c:1104-1110).
begin_op(pmu_revision, #{capabilities := Capabilities, pmu := Pmu})
  when Capabilities band ?ERX_BWFM_CHIP_PMU =/= 0 ->
    {list, backplane([{read, Pmu + ?ERX_BWFM_PMU_CAPABILITIES}])};
begin_op(pmu_revision, Facts) ->
    {then, [], Facts#{pmu_revision => 0}};
%% The CR4 halted and the 802.11 core disabled (bwfm.c:1288-1307), once: neither driver's
%% SDIO bus has the reset hook after which they are halted again (bwfm.c:957-962;
%% if_bwfm_sdio.c:186; brcmfmac chip.c:1043-1048, sdio.c:3941-3946). Its halt bit as the
%% reset's first I/O control, as it reads now.
begin_op(halt, #{cores := #{arm_cr4 := Cr4}}) ->
    {list, backplane([{read, io_ctl(Cr4)}])};
begin_op(kso, #{cores := #{sdio := #{revision := Revision}}}) when Revision >= 12 ->
    Write = {write, 1, ?ERX_BWFM_F1_SLEEP, ?ERX_BWFM_SLEEP_KSO},
    {change, #wait{name = kso, poll = [Write, {read, 1, ?ERX_BWFM_F1_SLEEP}],
                   until = {all, ?ERX_BWFM_SLEEP_KSO bor ?ERX_BWFM_SLEEP_DEVICE_ON}}, [Write]};
begin_op(kso, Facts) ->
    {then, [], Facts};
begin_op(card_reset, #{pmu := Pmu}) ->
    {list, [{read, 0, ?ERX_BWFM_CCCR_CARD_CTL} | backplane([{read, Pmu + ?ERX_BWFM_PMU_CONTROL}])]};
%% The card-control reset and the PMU's resource reload, then the clock released
%% (if_bwfm_sdio.c:320-334; brcmfmac sdio.c:4526). OpenBSD's disable of function 2 between
%% them (if_bwfm_sdio.c:332) is not written: I/O Enable holds function 1's bit alone since `f1`.
begin_op({card_reset, Control, PmuControl}, #{pmu := Pmu}) ->
    {list, [{write, 0, ?ERX_BWFM_CCCR_CARD_CTL, Control bor ?ERX_BWFM_CARD_CTL_WLAN_RESET}
            | backplane([{write, Pmu + ?ERX_BWFM_PMU_CONTROL, PmuControl bor ?ERX_BWFM_PMU_RESOURCE_RELOAD}])]
           ++ [{write, 1, ?ERX_BWFM_F1_CHIP_CLOCK, 0}]};
begin_op(ram, #{cores := #{arm_cr4 := #{base := Base}}}) ->
    {list, backplane([{read, Base + ?ERX_BWFM_CR4_CAP}])};
begin_op({banks, Cap}, #{cores := #{arm_cr4 := #{base := Base}}} = Facts) ->
    case erx_bwfm_chip:banks(Cap) of
        0 -> {then, [], Facts#{ram => 0}};
        Banks -> {list, backplane(lists:append([[{write, Base + ?ERX_BWFM_CR4_BANK_INDEX, Bank},
                                                 {read, Base + ?ERX_BWFM_CR4_BANK_INFO}]
                                                || Bank <- lists:seq(0, Banks - 1)]))}
    end;
%% Save-and-restore is read only from the PMU's revision 17 (bwfm.c:1389; brcmfmac
%% chip.c:1418-1420).
begin_op(save_restore_read, #{pmu := Pmu, pmu_revision := Revision})
  when Revision >= ?ERX_BWFM_PMU_SR_REVISION ->
    {list, backplane([{write, Pmu + ?ERX_BWFM_PMU_CHIP_CONTROL_ADDR, ?ERX_BWFM_PMU_SR_REGISTER},
                      {read, Pmu + ?ERX_BWFM_PMU_CHIP_CONTROL_DATA}])
           ++ [{read, 1, ?ERX_BWFM_F1_WAKE_CTL}]};
begin_op(save_restore_read, Facts) ->
    {then, [], Facts#{save_restore => false}};
%% The ALP clock asked for again for the download, with the hardware's own request left
%% on, until ALP alone reads available (if_bwfm_sdio.c:420-421, 506, 604-631;
%% if_bwfm_sdio.h:64-66; brcmfmac sdio.c:3393, 4233).
begin_op(download_clock, _Facts) ->
    Clock = [{read, 1, ?ERX_BWFM_F1_CHIP_CLOCK}],
    {change, #wait{name = download_alp, poll = Clock, until = {all, ?ERX_BWFM_CLOCK_ALP_AVAILABLE}},
     [{write, 1, ?ERX_BWFM_F1_CHIP_CLOCK, ?ERX_BWFM_CLOCK_ALP_REQUEST} | Clock]};
begin_op(files, Facts) ->
    {then, [], placed(Facts)};
%% A file is written, then read back, two backplane windows to a list.
begin_op({load, File}, Facts) ->
    {then, [{write, Pieces} || Pieces <- pairs(windows(maps:get(File, Facts)))], Facts};
begin_op({check, File}, Facts) ->
    {then, [{verify, Pieces} || Pieces <- pairs(windows(maps:get(File, Facts)))], Facts};
begin_op({write, Pieces}, _Facts) ->
    {list, backplane([{write, Address, Chunk} || {Address, Chunk} <- Pieces])};
begin_op({verify, Pieces}, _Facts) ->
    {list, backplane([{read, Address, byte_size(Chunk)} || {Address, Chunk} <- Pieces])};
%% The SDIO core's interrupts cleared and the reset vector at address 0, then the CR4
%% reset with its halt released (if_bwfm_sdio.c:1045-1053; bwfm.c:1275-1285).
begin_op(activate, #{cores := #{sdio := #{base := Sdio}}, firmware := {_Base, <<Vector:32/little, _/binary>>}}) ->
    {list, backplane([{write, Sdio + ?ERX_BWFM_SDIO_INT_STATUS, ?WORD_MAX}, {write, 0, Vector}])};
%% The download's clock released, then HT requested (if_bwfm_sdio.c:548, 645, 433;
%% brcmfmac sdio.c:3421, 4246).
begin_op(ht, _Facts) ->
    Clock = [{read, 1, ?ERX_BWFM_F1_CHIP_CLOCK}],
    {change, #wait{name = ht, poll = Clock, until = {all, ?ERX_BWFM_CLOCK_HT_AVAILABLE}},
     [{write, 1, ?ERX_BWFM_F1_CHIP_CLOCK, 0}, {write, 1, ?ERX_BWFM_F1_CHIP_CLOCK, ?ERX_BWFM_CLOCK_HT_REQUEST}
      | Clock]};
%% HT forced, the host's protocol version in the mailbox's data word, then function 2
%% (if_bwfm_sdio.c:436-446).
begin_op(f2, #{ht := Clock, cores := #{sdio := #{base := Sdio}}}) ->
    Ready = [{read, 0, ?ERX_SDIO_CCCR_IO_READY}],
    {change, #wait{name = f2_ready, poll = Ready, until = {all, ?FN_BIT(2)}},
     [{write, 1, ?ERX_BWFM_F1_CHIP_CLOCK, Clock bor ?ERX_BWFM_CLOCK_FORCE_HT}
      | backplane([{write, Sdio + ?ERX_BWFM_SDIO_TO_CHIP_MAILBOX_DATA,
                    ?ERX_BWFM_SDPCM_VERSION bsl ?ERX_BWFM_SDPCM_VERSION_SHIFT}])]
     ++ [{write, 0, ?ERX_SDIO_CCCR_IO_ENABLE, ?FN_BIT(1) bor ?FN_BIT(2)} | Ready]};
begin_op(interrupts, #{cores := #{sdio := #{base := Sdio}}}) ->
    {list, backplane([{write, Sdio + ?ERX_BWFM_SDIO_HOST_INT_MASK, ?ERX_BWFM_INT_HOST_MASK bor ?ERX_BWFM_INT_CHIP_ACTIVE}])
           ++ [{write, 1, ?ERX_BWFM_F1_WATERMARK, ?ERX_BWFM_WATERMARK},
               {write, 0, ?ERX_SDIO_CCCR_INT_ENABLE, ?MASTER_BIT bor ?FN_BIT(1) bor ?FN_BIT(2)}]};
%% Save-and-restore where the chip reports it: the wake waits for HT, CMD14 enabled and HT
%% forced; otherwise the clock as the HT wait read it (if_bwfm_sdio.c:452-464).
begin_op(save_restore, #{save_restore := true, wake := Wake}) ->
    {list, [{write, 1, ?ERX_BWFM_F1_WAKE_CTL, Wake bor ?ERX_BWFM_WAKE_HT_WAIT},
            {write, 0, ?ERX_BWFM_CCCR_CARD_CAP, ?ERX_BWFM_CARD_CAP_CMD14 bor ?ERX_BWFM_CARD_CAP_CMD14_EXT},
            {write, 1, ?ERX_BWFM_F1_CHIP_CLOCK, ?ERX_BWFM_CLOCK_FORCE_HT}]};
begin_op(save_restore, #{save_restore := false, ht := Clock}) ->
    {list, [{write, 1, ?ERX_BWFM_F1_CHIP_CLOCK, Clock}]};
%% A core's disable and reset, OpenBSD's bwfm_chip_ai_disable and bwfm_chip_ai_reset
%% (bwfm.c:1062-1125): the reset asserted only on a core out of reset, then awaited.
begin_op({reset, Core, PreReset, Reset, PostReset}, Facts) ->
    {then, [{disable, Core, PreReset, Reset}, {release, Core}, {io_ctl, Core, PostReset bor ?ERX_BWFM_AGENT_CLOCK}],
     Facts};
begin_op({disable, Core, _PreReset, _Reset}, Facts) ->
    {list, backplane([{read, reset_ctl(core(Core, Facts))}])};
begin_op({assert_reset, Core, PreReset}, Facts) ->
    #{wrapper := Wrapper} = core(Core, Facts),
    Read = backplane([{read, reset_ctl(Wrapper)}]),
    {change, #wait{name = core_reset, poll = Read, until = {equal, ?ERX_BWFM_AGENT_RESET}},
     backplane([{write, io_ctl(Wrapper), PreReset bor gated()}, {read, io_ctl(Wrapper)},
                {write, reset_ctl(Wrapper), ?ERX_BWFM_AGENT_RESET}, {read, reset_ctl(Wrapper)}])};
begin_op({release, Core}, Facts) ->
    #{wrapper := Wrapper} = core(Core, Facts),
    Release = backplane([{write, reset_ctl(Wrapper), 0}, {read, reset_ctl(Wrapper)}]),
    {change, #wait{name = core_release, poll = Release, until = {clear, ?ERX_BWFM_AGENT_RESET}}, Release};
begin_op({io_ctl, Core, Value}, Facts) ->
    #{wrapper := Wrapper} = core(Core, Facts),
    {list, backplane([{write, io_ctl(Wrapper), Value}, {read, io_ctl(Wrapper)}])}.

%%% What each list's values tell

take(identity, [<<Word:32/little>>, <<Capabilities:32/little>>, <<Extended:32/little>>,
                <<Pointer:32/little>>], Facts) ->
    Id = Word band ?ERX_BWFM_CHIP_ID_MASK,
    Rev = (Word bsr ?ERX_BWFM_CHIP_REV_SHIFT) band ?ERX_BWFM_CHIP_REV_MASK,
    Id =:= ?ERX_BWFM_CHIP_43455 andalso Rev =/= ?ERX_BWFM_CHIP_43456_REV orelse throw({chip, Id, Rev}),
    {[], Facts#{id => Id, rev => Rev, capabilities => Capabilities, extended => Extended,
                rom => chip(erx_bwfm_chip:rom_read(Pointer))}};
take(rom, Parts, #{extended := Extended} = Facts) ->
    Cores = chip(erx_bwfm_chip:cores(iolist_to_binary(Parts))),
    {[], Facts#{cores => Cores, pmu => pmu(Cores, Extended)}};
take(pmu_revision, [<<PmuCapabilities:32/little>>], Facts) ->
    {[], Facts#{pmu_revision => PmuCapabilities band ?ERX_BWFM_PMU_REVISION_MASK}};
take(halt, [<<IoCtl:32/little>>], #{cores := Cores} = Facts) ->
    Halt = ?ERX_BWFM_AGENT_CPU_HALT,
    Disable = [{disable, ieee80211, ?ERX_BWFM_AGENT_PHY_RESET bor ?ERX_BWFM_AGENT_PHY_CLOCK, ?ERX_BWFM_AGENT_PHY_CLOCK}
               || is_map_key(ieee80211, Cores)],
    {[{reset, arm_cr4, IoCtl band Halt, Halt, Halt} | Disable], Facts};
take(activate, [], Facts) ->
    Halt = ?ERX_BWFM_AGENT_CPU_HALT,
    {[{reset, arm_cr4, Halt, 0, 0}], Facts};
take(card_reset, [Control, <<PmuControl:32/little>>], Facts) ->
    {[{card_reset, Control, PmuControl}], Facts};
take(ram, [<<Cap:32/little>>], Facts) ->
    {[{banks, Cap}], Facts};
take({banks, Cap}, Infos, Facts) ->
    {[], Facts#{ram => erx_bwfm_chip:ram_size(Cap, [Info || <<Info:32/little>> <- Infos])}};
take(save_restore_read, [<<Control:32/little>>, Wake], Facts) ->
    {[], Facts#{save_restore => Control band ?ERX_BWFM_PMU_SR_ENABLED =/= 0, wake => Wake}};
take({verify, Pieces}, Read, Facts) ->
    iolist_to_binary(Read) =:= iolist_to_binary([Chunk || {_Address, Chunk} <- Pieces]) orelse throw(readback),
    {[], Facts};
take({disable, Core, PreReset, Reset}, [<<ResetCtl:32/little>>], Facts) ->
    Assert = [{assert_reset, Core, PreReset} || ResetCtl band ?ERX_BWFM_AGENT_RESET =:= 0],
    {Assert ++ [{io_ctl, Core, Reset bor gated()}], Facts};
%% The lists whose reads only flush their writes, and those that read nothing.
take({io_ctl, _Core, _Value}, [_IoCtl], Facts) -> {[], Facts};
take({assert_reset, _Core, _PreReset}, _Values, Facts) -> {[], Facts};
take(Op, [], Facts) when element(1, Op) =:= card_reset; element(1, Op) =:= write;
                         Op =:= interrupts; Op =:= save_restore -> {[], Facts}.

chip({ok, Value}) -> Value;
chip({error, {chip, Reason}}) -> throw({erom, Reason}).

%% The PMU's registers are the common core's, or from its revision 35 with the AOB bit
%% the PMU core's (bwfm.c:1027-1040).
pmu(#{common := #{revision := Revision, base := Common}} = Cores, Extended) ->
    case Cores of
        #{pmu := #{base := Pmu}} when Revision >= ?ERX_BWFM_CHIP_AOB_REVISION,
                                      Extended band ?ERX_BWFM_CHIP_AOB =/= 0 -> Pmu;
        _ -> Common
    end.

%% The files placed, once they fit: the firmware, its tail padded to 4 bytes as OpenBSD
%% pads it, at the RAM's base and the converted NVRAM, a whole number of words, at its top,
%% both inside the RAM the chip reported.
placed(#{files := {Firmware, Text}, ram := Ram} = Facts) ->
    {Image, Mac} = case erx_bwfm_nvram:convert(Text) of
                       {ok, Converted, Address} -> {Converted, Address};
                       {error, Reason} -> throw(Reason)
                   end,
    byte_size(Firmware) >= 4 orelse throw({firmware, short}),
    Padded = <<Firmware/binary, 0:((-byte_size(Firmware)) band 3)/unit:8>>,
    byte_size(Padded) + byte_size(Image) =< Ram orelse throw(too_large),
    Top = ?ERX_BWFM_CR4_RAM_BASE + Ram,
    maps:remove(files, Facts#{firmware => {?ERX_BWFM_CR4_RAM_BASE, Padded},
                              nvram => {Top - byte_size(Image), Image}, mac => Mac}).

%% Bytes at Address cut at each backplane window's end, and the pieces two to a list.
windows({Address, Bytes}) ->
    windows(Address, Bytes).

windows(_Address, <<>>) ->
    [];
windows(Address, Bytes) ->
    Length = min(byte_size(Bytes), ?ERX_BWFM_WINDOW_BYTES - (Address band ?ERX_BWFM_WINDOW_OFFSET_MASK)),
    <<Chunk:Length/binary, Rest/binary>> = Bytes,
    [{Address, Chunk} | windows(Address + Length, Rest)].

pairs([First, Second | Rest]) -> [[First, Second] | pairs(Rest)];
pairs(Last) -> [Last || Last =/= []].

core(Name, #{cores := Cores}) -> maps:get(Name, Cores).

io_ctl(#{wrapper := Wrapper}) -> io_ctl(Wrapper);
io_ctl(Wrapper) -> Wrapper + ?ERX_BWFM_AGENT_IO_CTL.

reset_ctl(#{wrapper := Wrapper}) -> reset_ctl(Wrapper);
reset_ctl(Wrapper) -> Wrapper + ?ERX_BWFM_AGENT_RESET_CTL.

gated() -> ?ERX_BWFM_AGENT_FORCE_GATED_CLOCK bor ?ERX_BWFM_AGENT_CLOCK.

%%% The backplane through function 1's window

%% Each access's steps, the window written before the first access and whenever an access
%% lies in another window than the one before it: a word read or written, or bytes read or
%% written within one window. The window is its address's bit 15 as bit 7 of the low
%% register, bits 23:16 and bits 31:24, and an access is its offset in the window with bit
%% 15 set for the 4-byte access (if_bwfm_sdio.c:768-781, 912-950).
backplane(Accesses) ->
    backplane(Accesses, none).

backplane([], _Window) ->
    [];
backplane([Access | Rest], Window) ->
    Address = element(2, Access),
    Base = ?WINDOW_BASE(Address),
    Offset = (Address band ?ERX_BWFM_WINDOW_OFFSET_MASK) bor ?ERX_BWFM_WINDOW_ACCESS_4B,
    window(Base, Window) ++ access(Access, Offset) ++ backplane(Rest, Base).

window(Window, Window) ->
    [];
window(Base, _Other) ->
    [{write, 1, ?ERX_BWFM_F1_WINDOW_LOW, (Base bsr 8) band 16#80},
     {write, 1, ?ERX_BWFM_F1_WINDOW_MID, (Base bsr 16) band 16#FF},
     {write, 1, ?ERX_BWFM_F1_WINDOW_HIGH, (Base bsr 24) band 16#FF}].

access({read, _Address}, Offset) ->
    [{read, 1, Offset, 4, incr}];
access({write, _Address, Word}, Offset) when is_integer(Word) ->
    [{write, 1, Offset, <<Word:32/little>>, incr}];
access({read, _Address, Length}, Offset) ->
    [{read, 1, At, Part, incr} || {At, Part} <- transfers(Offset, Length)];
access({write, _Address, Bytes}, Offset) ->
    [{write, 1, At, binary:part(Bytes, At - Offset, Part), incr} || {At, Part} <- transfers(Offset, byte_size(Bytes))].

%% A window's bytes as at most two CMD53s: whole blocks of function 1, at most the
%% command's count of them, then the rest, at most one block, in byte mode.
transfers(Offset, Length) ->
    Blocked = min(Length div ?BLOCK, ?ERX_SDIO_CMD53_ARGUMENT_ARGUMENT_COUNT_MAX) * ?BLOCK,
    [{At, Part} || {At, Part} <- [{Offset, Blocked}, {Offset + Blocked, Length - Blocked}], Part > 0].

%%% The firmware's conversation

-doc """
The conversation that takes a running firmware to the chip's description
(docs/design-wifi.md, "Bring-up", "The CLM blob", "The address", "Settings"):
`ver`; `cur_etheraddr`, set to the random address when the answer could not be
this board's own; the CLM blob in `clmload` chunks of at most 1,400 bytes, the
first flagged as the beginning and the last as the end, and after a refused
chunk one read of `clmload_status`, then the end; `clmver`, `cap` and `mfp`; the
13 settings but `up`, made at once, the event mask extended when `cap` names
`sae_ext`; and, once every setting is answered, the description. Every request
but `mfp` must be answered with status 0; `mfp` answered at all is the chip's PMF.

talk/3 starts it over the chip the bring-up reported, the CLM's bytes and six
random bytes; heard/3 takes each reply. Each answers what the chip process does,
in order: a request to make, a line of the firmware's text for the log, the
address and its source, the description, or the end.
""".
-spec talk(chip(), binary(), <<_:48>>) -> {[said()], talk()}.
talk(Chip, Clm, <<First, Rest:5/binary>>) when is_binary(Clm) ->
    %% Unicast and locally administered: the first byte's two low bits 10.
    Random = <<((First band 16#FC) bor 16#02), Rest/binary>>,
    {[{ask, get, ver, <<0:(?ERX_BWFM_TEXT_BYTES * 8)>>}],
     #talk{chip = Chip, clm = Clm, random = Random, doing = ver}}.

-doc "What follows the reply Answer to the request Name.".
-spec heard(atom(), erx_bwfm_bus:answer(), talk()) -> {[said()], talk()}.
heard(Name, Answer, #talk{doing = Doing} = Talk) ->
    try
        said(Doing, Name, Answer, Talk)
    catch
        throw:Why -> {[{fail, Why}], Talk#talk{doing = done}}
    end.

said(ver, ver, {ok, Value}, Talk) ->
    Text = text(ver, Value),
    {[{text, <<"firmware ver ">>, Text}, {ask, get, cur_etheraddr, <<0:48>>}],
     known(firmware, Text, Talk#talk{doing = address})};
said(address, cur_etheraddr, {ok, Answer}, #talk{chip = #{mac := Nvram}, random = Random} = Talk) ->
    case own(Answer, Nvram) of
        {ok, Mac} ->
            clm([{address, chip, Mac}], known(address, {chip, Mac}, Talk));
        other ->
            {[{address, random, Random}, {ask, set, cur_etheraddr, Random}],
             known(address, {random, Random}, Talk#talk{doing = set_address})}
    end;
said(set_address, cur_etheraddr, {ok, _}, Talk) ->
    clm([], Talk);
said({clm, _Chunk}, clmload, {ok, _}, Talk) ->
    clm([], Talk);
said({clm, Chunk}, clmload, {error, Status}, Talk) ->
    {[{ask, get, clmload_status, <<0:32>>}], Talk#talk{doing = {clm_refused, Chunk, Status}}};
said({clm_refused, Chunk, Status}, clmload_status, Answer, _Talk) ->
    throw({clmload, Chunk, Status, clm_status(Answer)});
said(clmver, clmver, {ok, Value}, Talk) ->
    Text = text(clmver, Value),
    {[{text, <<"firmware clmver ">>, Text}, {ask, get, cap, <<0:(?ERX_BWFM_CAP_BYTES * 8)>>}],
     known(clm, Text, Talk#talk{doing = cap})};
said(cap, cap, {ok, Value}, Talk) ->
    Text = text(cap, Value),
    Words = binary:split(Text, <<" ">>, [global, trim_all]),
    {[{text, <<"firmware cap ">>, Text}, {ask, get, mfp, <<0:32>>}], known(cap, Words, Talk#talk{doing = mfp})};
said(mfp, mfp, Answer, #talk{said = #{cap := Words}} = Talk) ->
    Settings = settings(lists:member(<<"sae_ext">>, Words)),
    {[{ask, Kind, Name, Buffer} || {Kind, Name, Buffer} <- Settings],
     known(mfp, element(1, Answer) =:= ok, Talk#talk{doing = {settings, [Name || {_, Name, _} <- Settings]}})};
said({settings, Left}, Name, {ok, _}, #talk{chip = #{id := Id, rev := Rev}, said = Said} = Talk) ->
    case lists:member(Name, Left) of
        true when Left =:= [Name] -> {[{chip, Said#{id => Id, rev => Rev}}], Talk#talk{doing = done}};
        true -> {[], Talk#talk{doing = {settings, lists:delete(Name, Left)}}};
        false -> throw({control, Name, unexpected})
    end;
said(_Doing, Name, {error, Status}, _Talk) ->
    throw({control, Name, Status});
said(_Doing, Name, _Answer, _Talk) ->
    throw({control, Name, unexpected}).

%% The next CLM chunk, after Said, or `clmver` once the blob is loaded.
clm(Said, #talk{clm = <<>>} = Talk) ->
    {Said ++ [{ask, get, clmver, <<0:(?ERX_BWFM_TEXT_BYTES * 8)>>}], Talk#talk{doing = clmver}};
clm(Said, #talk{clm = Clm, chunk = Sent} = Talk) ->
    Size = min(byte_size(Clm), ?ERX_BWFM_DLOAD_MAX),
    <<Chunk:Size/binary, Rest/binary>> = Clm,
    Flags = ?ERX_BWFM_DLOAD_HANDLER_1
        bor case Sent of 0 -> ?ERX_BWFM_DLOAD_BEGIN; _ -> 0 end
        bor case Rest of <<>> -> ?ERX_BWFM_DLOAD_END; _ -> 0 end,
    Header = erx_abi_layout:encode(bwfm_dload, #{flags => Flags, type => ?ERX_BWFM_DLOAD_TYPE_CLM,
                                                 length => Size, crc => 0}),
    {Said ++ [{ask, set, clmload, <<Header/binary, Chunk/binary>>}],
     Talk#talk{clm = Rest, chunk = Sent + 1, doing = {clm, Sent + 1}}}.

%% The settings of OpenBSD's bwfm_init but `up` (bwfm.c:435-578), and `roam_off`.
settings(Extended) ->
    Off = <<0:32/little>>,
    On = <<1:32/little>>,
    Events = case Extended of
                 true -> {set, event_msgs_ext, erx_bwfm_event:mask(extended)};
                 false -> {set, event_msgs, erx_bwfm_event:mask(plain)}
             end,
    [Events,
     {{set, ?ERX_BWFM_COMMAND_SET_PM}, pm, <<?ERX_BWFM_PM_FAST_PS:32/little>>},
     {set, join_pref, <<?ERX_BWFM_JOIN_PREF_RSSI_DELTA, 2, ?ERX_BWFM_JOIN_PREF_RSSI_BOOST, ?ERX_BWFM_JOIN_PREF_BAND_5G,
                        ?ERX_BWFM_JOIN_PREF_RSSI, 2, 0, 0>>},
     {set, mpc, On}, {set, txbf, On},
     {{set, ?ERX_BWFM_COMMAND_SET_INFRA}, infra, On}, {{set, ?ERX_BWFM_COMMAND_SET_AP}, ap, Off},
     {set, arp_ol, Off}, {set, arpoe, Off}, {set, ndoe, Off}, {set, toe, Off},
     {set, sup_wpa, Off}, {set, roam_off, On}].

%% A text answer's bytes before its first NUL; one without a NUL ends the conversation.
text(Name, Value) ->
    case erx_bwfm_bcdc:text(Value) of
        {ok, Text} -> Text;
        {drop, Reason} -> throw({control, Name, Reason})
    end.

own(<<Mac:6/binary, _/binary>>, Nvram) ->
    case binary:first(Mac) band 1 =:= 0 andalso not lists:member(Mac, [<<0:48>>, ?BROADCOM_DEFAULT, Nvram]) of
        true -> {ok, Mac};
        false -> other
    end;
own(_Short, _Nvram) ->
    other.

clm_status({ok, <<Status:32/little-signed, _/binary>>}) -> Status;
clm_status(Answer) -> {unread, Answer}.

known(Key, Value, #talk{said = Said} = Talk) ->
    Talk#talk{said = Said#{Key => Value}}.

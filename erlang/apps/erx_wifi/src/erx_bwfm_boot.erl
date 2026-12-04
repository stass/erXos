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
run, a wait before the next poll, the chip up, the chip identified where no
firmware is configured, or the bring-up failed. The process
feeds back each list's answer as erx_sdio:run/3 gave it, or `waited` once a wait
has passed, with the monotonic time in ms.

The plan is a list of operations taken in order; an operation is one list whose
answer it takes, a wait of the table, or a step that only decides (the size check)
or expands into further operations (a core's reset). Every wait is a row of
`erx_abi_waits:wifi/0`: the list that makes the change ends with a read of the
register unless the row's first read waits for the first poll, each poll runs the
row's list every `wifi_wait_poll_ms` as a timer between lists, the last timer cut to
what is left of the bound so the last poll is read at it, and a wait whose
timer or poll answer comes past its bound, counted from the answer of the
list that made the change, fails the bring-up as `{wait, Name}` whatever that
answer reads, so a late timer or a slow card cannot stretch the bound. There is no second outcome: a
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

-export([start/1, next/3]).

-export_type([boot/0, action/0, reason/0, files/0, chip/0]).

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
-type action() :: {run, [erx_sdio:step()]} | {wait, pos_integer()} | {up, chip()}
                | {identified, #{id := ?ERX_BWFM_CHIP_43455, rev := 0..?ERX_BWFM_CHIP_REV_MASK}} | {fail, reason()}.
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

%% The bring-up in order (docs/design-wifi.md, "Bring-up").
%% Its first operations identify the chip, and are all the bring-up takes with no files.
-define(IDENTIFY, [f1, alp, identity]).
-define(PLAN, ?IDENTIFY ++ [rom, halt, ram, pmu_revision, kso, card_reset, files, download_clock,
                            {load, firmware}, {check, firmware}, {load, nvram}, {check, nvram}, activate,
                            ht, f2, interrupts, save_restore_read, save_restore]).

-doc """
The first action, once the card is attached, over the caller's files; with `none`, no
firmware configured, the bring-up only identifies the chip and ends there.
""".
-spec start(files() | none) -> {action(), boot()}.
start(#{firmware := Firmware, nvram := Nvram}) when is_binary(Firmware), is_binary(Nvram) ->
    advance(#boot{todo = ?PLAN, facts = #{files => {Firmware, Nvram}}, doing = none});
start(none) ->
    advance(#boot{todo = ?IDENTIFY, facts = #{files => none}, doing = none}).

-doc "The action after Event, at Now ms.".
-spec next(event(), integer(), boot()) -> {action(), boot()} | {action(), done}.
next({error, {Index, Why}, _Results}, _Now, _Boot) ->
    fail({step, Index, Why});
next({error, Why}, _Now, _Boot) ->
    fail(Why);
next(waited, Now, #boot{doing = {sleeping, #wait{name = Name, poll = Steps} = Wait, Deadline}} = Boot) ->
    case past(Now, Deadline) of
        true -> fail({wait, Name});
        false -> {{run, Steps}, Boot#boot{doing = {{poll, Wait, Deadline}, Steps}}}
    end;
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
%% A state read past the bound fails the wait even where it reached the state: the bound
%% holds for when the card answered, not for when the poll was issued. One short of the
%% state sleeps a poll period, or what is left of the bound if less, so the last poll is
%% read at the bound; one at the bound sleeps 1 ms, and its timer, past it, fails the wait.
took({poll, #wait{name = Name, until = Until} = Wait, Deadline}, Values, Now, #boot{facts = Facts} = Boot) ->
    case {past(Now, Deadline), reached(Until, Values)} of
        {true, _Reached} -> fail({wait, Name});
        {false, {true, Value}} -> advance(Boot#boot{facts = Facts#{Name => Value}});
        {false, false} ->
            Sleep = max(1, min(?ERX_WIFI_WAIT_POLL_MS, Deadline - Now)),
            {{wait, Sleep}, Boot#boot{doing = {sleeping, Wait, Deadline}}}
    end.

%% Whether an answer or a timer at Now comes past a wait's bound, Deadline: the one
%% judgement of the bound, for the poll's answer and for the timer before it alike.
past(Now, Deadline) ->
    Now > Deadline.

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
advance(#boot{todo = [], facts = #{files := none} = Facts}) ->
    {{identified, maps:with([id, rev], Facts)}, done};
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
    {then, [{write, Pieces} || Pieces <- lists_of(maps:get(File, Facts))], Facts};
begin_op({check, File}, Facts) ->
    {then, [{verify, Pieces} || Pieces <- lists_of(maps:get(File, Facts))], Facts};
begin_op({write, Pieces}, _Facts) ->
    {list, backplane([{write, Address, Chunk} || {Address, Chunk} <- Pieces])};
begin_op({verify, Pieces}, _Facts) ->
    {list, backplane([{read, Address, byte_size(Chunk)} || {Address, Chunk} <- Pieces])};
%% The SDIO core's interrupts cleared and the reset vector at address 0, then the CR4
%% reset with its halt released (if_bwfm_sdio.c:1045-1053; bwfm.c:1275-1285).
begin_op(activate, #{cores := #{sdio := #{base := Sdio}}, firmware := [{_Base, <<Vector:32/little, _/binary>>} | _]}) ->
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
%% both inside the RAM the chip reported, each as the regions its bytes fill.
placed(#{files := {Firmware, Text}, ram := Ram} = Facts) ->
    {Image, Mac} = case erx_bwfm_nvram:convert(Text) of
                       {ok, Converted, Address} -> {Converted, Address};
                       {error, Reason} -> throw(Reason)
                   end,
    byte_size(Firmware) >= 4 orelse throw({firmware, short}),
    Placed = 4 * ((byte_size(Firmware) + 3) div 4),
    Placed + byte_size(Image) =< Ram orelse throw(too_large),
    Top = ?ERX_BWFM_CR4_RAM_BASE + Ram,
    maps:remove(files, Facts#{firmware => regions(?ERX_BWFM_CR4_RAM_BASE, Firmware),
                              nvram => [{Top - byte_size(Image), Image}], mac => Mac}).

%% The firmware at Base as regions of the file's own bytes, never copied, but for a
%% firmware that needs padding: its whole blocks, then its last part block with the
%% padding, at most 64 bytes, the one binary built for the load.
regions(Base, Firmware) when byte_size(Firmware) rem 4 =:= 0 ->
    [{Base, Firmware}];
regions(Base, Firmware) ->
    Whole = byte_size(Firmware) - byte_size(Firmware) rem ?BLOCK,
    <<Body:Whole/binary, Tail/binary>> = Firmware,
    Padded = <<Tail/binary, 0:((-byte_size(Tail)) band 3)/unit:8>>,
    [{Address, Bytes} || {Address, Bytes} <- [{Base, Body}, {Base + Whole, Padded}], Bytes =/= <<>>].

%% A file's step lists: its regions cut at each backplane window's end, the pieces in one
%% window together, two windows to a list.
lists_of(Regions) ->
    Pieces = lists:append([windows(Address, Bytes) || {Address, Bytes} <- Regions]),
    [lists:append(Pair) || Pair <- pairs(by_window(Pieces))].

by_window([]) ->
    [];
by_window([{First, _} | _] = Pieces) ->
    {Same, Rest} = lists:splitwith(fun({Address, _}) -> ?WINDOW_BASE(Address) =:= ?WINDOW_BASE(First) end, Pieces),
    [Same | by_window(Rest)].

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

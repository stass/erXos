%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_blk_sd_probe).
-moduledoc """
The SD controller's board probe (docs/design-storage.md, "The board probe"),
its read-only part: a development tool, off unless the storage domain's
start arguments give `-erx_blk sd_probe true`, which no checked-in manifest
does. It makes no write request and no register write of its own; its reads
of the card go through erx_blk's read path, whose commands write the
controller's command registers as every read does.

With the setting on, the device process (erx_blk_sd) calls registers/2 on
the opened record before its start writes any register, so the line shows
the state the firmware left, and again once its start has finished; then
after_start/0 runs in a process of its own, as a client of erx_blk, once the
boot's own traffic has had ?SETTLE_MS to pass: it reports the unpartitioned
range at the card's end, which no partition reaches now or after the first
boot's growth of /data, and times a read of the card's first sectors.

Between the two, at the end of its start and before it serves any request,
the device process runs the steps that need the controller to themselves
(erx_blk_sd:probe_controller/1): a deliberate data timeout at each counter
value of timeout_counters/0 at the start's card clock, and one at counter 0
at the 400 kHz identification clock, so the lines show whether the timeout
clock follows the card clock, each timed from the issue to the controller's
Data Timeout Error, which timeouts/1 turns into the timeout clock's rate; and
the same slow_blocks/0 single-block reads of the card's first sectors at the
400 kHz identification clock and at the start's clock, which slow_read/1
turns into the base clock's rate. Neither writes the card: the timeout is
CMD13 issued as a read (erx_blk_write:sd_probe_timeout_plan/1), and the
reads are CMD17.

Every value a line prints is an integer the controller or the card gave,
printed as a number, or a fixed atom of this module's or of the cores': never
text from the card, so the lines need no escaping.

The pure parts, free_end/3, data_timeout/1, timeout_clock_hz/2 and
base_clock_hz/1, are the probe's decisions.
""".

-export([enabled/0, registers/2, after_start/0, timeout_counters/0, timeout_wait_ms/0, slow_blocks/0,
         timeouts/1,
         slow_read/1]).
-export([free_end/3, data_timeout/1, timeout_clock_hz/2, base_clock_hz/1]).

-define(SECTOR, 512).
-define(DEPTH, 8).
%% The register words a line records, as erx_device names them (hw/svd/sdhci/sdhci.svd).
-define(REGISTERS, [slotisr_ver, capabilities, capabilities1, present, control0, control1,
                    control2, interrupt, irpt_mask, irpt_en, blksizecnt]).
-define(CAPABILITY_FIELDS, [timeout_clk, timeout_clk_unit, base_clock, max_block, can_do_8bitbus,
                            can_do_adma2, can_do_hispd, can_do_dma, can_do_suspend, can_vdd_330,
                            can_vdd_300, can_vdd_180, can_do_64bit, can_async_intr, slot_type]).
%% The timed read: this many sectors from sector 0, in requests of the device's limit.
-define(TIMED_SECTORS, 8192).
%% How long after the start the steps that read the card wait, so that the boot's own reads
%% (the table, the first boot's growth, the mounts) are done before the timed read.
-define(SETTLE_MS, 60000).
%% A data timeout counter value C gives 2^(13 + C) periods of the timeout clock (Host
%% Controller 4.20, 2.2.16, p.73); 0xE, the value the driver sets, gives 2^27.
-define(TIMEOUT_BASE_EXPONENT, 13).
-define(TIMEOUT_EXPONENT, (?TIMEOUT_BASE_EXPONENT + 14)).
%% The deliberate timeouts' counter values: each doubles the one before, so the times show
%% the counter's law as well as the clock; the law is measured (research-sd-board-probe.md),
%% so counter 0 alone is timed now. Each is awaited ?TIMEOUT_WAIT_MS, 120 times the 164 ms
%% counter 0 gives at the 50 kHz the capabilities word names, so a clock 100 times slower
%% still shows; with the one at the identification clock the waits hold the start at most
%% 40 s.
-define(TIMEOUT_COUNTERS, [0]).
-define(TIMEOUT_WAIT_MS, 20000).
%% The slow read: this many single-block reads, sectors 0 up, at each of the two clocks.
-define(SLOW_BLOCKS, 32).
%% The card clock periods one single-block read holds on a 4-bit bus: CMD17 and its R1, 48
%% bits each (Physical Layer 4.7.2 and 4.9.1), and the block, a start bit, 1,024 clocks of
%% data, 16 of CRC and an end bit. The gaps between them (the response's 2 to 64 clocks,
%% the card's access time) are left out: what is clock in them makes the rate below a
%% little low, and what is time cancels between the two runs.
-define(READ_CYCLES, (48 + 48 + 1 + 1024 + 16 + 1)).

-doc "Whether the storage domain's start arguments turn the probe on.".
-spec enabled() -> boolean().
enabled() ->
    application:get_env(erx_blk, sd_probe, false) =:= true.

-doc """
Logs every register word of ?REGISTERS of the opened SD record Dev, read
once each, then the capabilities word's fields and the data timeout that
0xE gives, under the label When. Reads only.
""".
-spec registers(erx_device:device(), firmware | started) -> ok.
registers(Dev, When) ->
    Words = [{Name, erx_device:read(Dev, Name)} || Name <- ?REGISTERS],
    log("~s registers: ~s", [When, [io_lib:format(" ~s=16#~8.16.0B", [N, W]) || {N, W} <- Words]]),
    Caps = proplists:get_value(capabilities, Words),
    Fields = [{F, erx_device:field(Dev, capabilities, F, Caps)} || F <- ?CAPABILITY_FIELDS],
    log("~s capabilities: ~s", [When, [io_lib:format(" ~s=~b", [F, V]) || {F, V} <- Fields]]),
    log("~s data timeout at 0xE: ~p", [When, data_timeout(maps:from_list(Fields))]).

-doc """
The data timeout that counter value 0xE gives, from the capabilities
fields: 2^27 periods of the timeout clock, whose frequency field counts
kHz, or MHz with the unit bit set. A field of 0 gives no frequency. Pure.
""".
-spec data_timeout(#{timeout_clk := non_neg_integer(), timeout_clk_unit := 0..1, _ => _}) ->
          {ok, #{clock_khz := pos_integer(), timeout_us := pos_integer()}} | {error, no_timeout_clock}.
data_timeout(#{timeout_clk := 0}) ->
    {error, no_timeout_clock};
data_timeout(#{timeout_clk := Mhz, timeout_clk_unit := 1}) ->
    timeout_at(Mhz * 1000);
data_timeout(#{timeout_clk := Khz, timeout_clk_unit := 0}) ->
    timeout_at(Khz).

timeout_at(Khz) ->
    {ok, #{clock_khz => Khz, timeout_us => (1 bsl ?TIMEOUT_EXPONENT) * 1000 div Khz}}.

-doc "The data timeout counter values the device process times a deliberate timeout at.".
-spec timeout_counters() -> [0..14].
timeout_counters() ->
    ?TIMEOUT_COUNTERS.

-doc "How long the device process awaits each deliberate data timeout.".
-spec timeout_wait_ms() -> pos_integer().
timeout_wait_ms() ->
    ?TIMEOUT_WAIT_MS.

-doc "How many single-block reads the slow read makes at each clock.".
-spec slow_blocks() -> pos_integer().
slow_blocks() ->
    ?SLOW_BLOCKS.

-doc """
The timeout clock's rate, in Hz, that a data timeout Us microseconds after
the issue at counter value Counter implies: 2^(13 + Counter) periods in Us.
The time from the issue includes the command and its response, microseconds
at the start's clock, so the rate is a little low. Pure.
""".
-spec timeout_clock_hz(0..14, pos_integer()) -> non_neg_integer().
timeout_clock_hz(Counter, Us) ->
    (1 bsl (?TIMEOUT_BASE_EXPONENT + Counter)) * 1000000 div Us.

-doc """
The base clock, in Hz, that the slow read implies: Blocks single-block reads
took SlowUs at the base clock divided by SlowDivisor and FastUs divided by
FastDivisor. What is not the card clock (the device process, the card's
access time) is the same in both runs and cancels, so
SlowUs - FastUs = Blocks x ?READ_CYCLES x (SlowDivisor - FastDivisor) / Base.
A slow run no slower than the fast one implies nothing. Pure.
""".
-spec base_clock_hz(#{blocks := pos_integer(), slow_divisor := pos_integer(),
                      fast_divisor := pos_integer(), slow_us := integer(), fast_us := integer()}) ->
          {ok, pos_integer()} | {error, not_slower}.
base_clock_hz(#{blocks := Blocks, slow_divisor := Ds, fast_divisor := Df, slow_us := Ts, fast_us := Tf})
  when Ds > Df, Ts > Tf ->
    {ok, Blocks * ?READ_CYCLES * (Ds - Df) * 1000000 div (Ts - Tf)};
base_clock_hz(_Run) ->
    {error, not_slower}.

-doc """
Logs each deliberate data timeout, {CardHz, Counter, Event, Us, Status},
made at card clock CardHz: the event
the command's wait ended with, Us from the issue, and Status, the answer of
the plain CMD13 that follows the data line's reset. A data timeout alone is
the expected event, and its line gives the timeout clock it implies.
""".
-spec timeouts([{pos_integer(), 0..14, term(), integer(), term()}]) -> ok.
timeouts(Results) ->
    lists:foreach(fun timeout_line/1, Results).

timeout_line({CardHz, Counter, {error, {interrupt, [data_timeout]}}, Us, Status}) when Us > 0 ->
    log("card clock ~b Hz: data timeout at counter ~b after ~b us: timeout clock ~b Hz; "
        "then CMD13 ~0P", [CardHz, Counter, Us, timeout_clock_hz(Counter, Us), Status, ?DEPTH]);
timeout_line({CardHz, Counter, Event, Us, Status}) ->
    log("card clock ~b Hz, counter ~b: no data timeout but ~p after ~b us; then CMD13 ~0P",
        [CardHz, Counter, shape(Event), Us, Status, ?DEPTH]).

%% An event other than the data timeout, as its shape alone: a block a card sent, which it
%% should not, never reaches the log.
shape({data, _R1, Bytes}) -> {data, byte_size(Bytes)};
shape({error, {deadline, Awaited}}) -> {deadline, Awaited};
shape({error, {interrupt, Names}}) -> {interrupt, Names};
shape({error, _}) -> error;
shape(_Event) -> other.

-doc """
Logs the slow read: the two runs' clocks, divisors and times, whether they
read the same bytes, and the base clock base_clock_hz/1 derives from them.
""".
-spec slow_read(#{blocks := pos_integer(), slow_divisor := pos_integer(), fast_divisor := pos_integer(),
                  slow_us := integer(), fast_us := integer(), same := boolean()}) -> ok.
slow_read(#{blocks := Blocks, slow_divisor := Ds, fast_divisor := Df, slow_us := Ts, fast_us := Tf,
            same := Same} = Run) ->
    log("slow read: ~b single-block reads, divisor ~b in ~b us, divisor ~b in ~b us, same bytes ~p: "
        "base clock ~p", [Blocks, Ds, Ts, Df, Tf, Same, base_clock_hz(Run)]).

-doc """
The unpartitioned range at the card's end: from the later of Floor and the
end of the master boot record's furthest partition entry, the extended
partition's included, so every logical partition inside it is below, to the
card's last sector. Mbr is sector 0, Sectors the card's capacity, Floor
where the first boot grows the data partition to (erx_blk_table:grown_end/1),
so the range holds whether or not the growth has happened yet. An empty
range, a table with no entry, a missing signature and an entry past the
card's end are errors: the range is never guessed. Pure.
""".
-spec free_end(binary(), pos_integer(), non_neg_integer()) ->
          {ok, #{first := non_neg_integer(), sectors := pos_integer()}}
        | {error, no_signature | no_partitions | {past_end, pos_integer()} | none_free}.
free_end(<<_:446/binary, Entries:64/binary, 16#55, 16#AA>>, Sectors, Floor) ->
    Used = [{Start, Count} || <<_:4/binary, Type, _:3/binary, Start:32/little, Count:32/little>>
                                  <= Entries, Type =/= 0, Count > 0],
    case Used of
        [] -> {error, no_partitions};
        _ -> after_last(max(Floor, lists:max([Start + Count || {Start, Count} <- Used])), Sectors)
    end;
free_end(_Mbr, _Sectors, _Floor) ->
    {error, no_signature}.

after_last(End, Sectors) when End > Sectors -> {error, {past_end, End}};
after_last(End, Sectors) when End =:= Sectors -> {error, none_free};
after_last(End, Sectors) -> {ok, #{first => End, sectors => Sectors - End}}.

-doc """
The probe's steps that read the card, run in a process of their own once the
boot has settled: the card's facts, the free range at its end and the timed
read. Reads only; a failure is one line naming its class.
""".
-spec after_start() -> ok.
after_start() ->
    ok = timer:sleep(?SETTLE_MS),
    try
        {ok, #{capacity := Sectors, max_sectors := Max, detail := Detail}} = erx_blk:info(),
        log("card: ~b sectors, limit ~b sectors, clock ~b Hz, cache ~p",
            [Sectors, Max, maps:get(clock, Detail), maps:get(cache, Detail)]),
        {ok, Mbr} = erx_blk:read(0, 1),
        Floor = erx_blk_table:grown_end(Sectors),
        log("free range at the card's end, grown end ~b: ~p", [Floor, free_end(Mbr, Sectors, Floor)]),
        timed_read(min(?TIMED_SECTORS, Sectors), Max)
    catch
        Class:_ -> log("the steps after the start stopped: ~p", [Class])
    end.

timed_read(Count, Max) ->
    Start = erlang:monotonic_time(microsecond),
    ok = read_all(0, Count, Max),
    Us = erlang:monotonic_time(microsecond) - Start,
    log("timed read: ~b sectors from sector 0 in requests of ~b, ~b us, ~b KiB/s",
        [Count, Max, Us, Count * ?SECTOR * 1000000 div (1024 * max(Us, 1))]).

read_all(Sector, Count, _Max) when Sector >= Count ->
    ok;
read_all(Sector, Count, Max) ->
    N = min(Max, Count - Sector),
    {ok, _Data} = erx_blk:read(Sector, N),
    read_all(Sector + N, Count, Max).

log(Format, Arguments) ->
    _ = erx_log:debug(["erx_blk sd probe: ", io_lib:format(Format, Arguments)]),
    ok.

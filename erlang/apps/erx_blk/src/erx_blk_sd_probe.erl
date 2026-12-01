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

Every value a line prints is an integer the controller or the card gave,
printed as a number, or a fixed atom of this module's or of the cores': never
text from the card, so the lines need no escaping.

The pure parts, free_end/3 and data_timeout/1, are the probe's decisions.
""".

-export([enabled/0, registers/2, after_start/0]).
-export([free_end/3, data_timeout/1]).

-define(SECTOR, 512).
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
%% 0xE, the data timeout counter value the driver sets: 2^(13+14) periods of the timeout clock
%% (SD Host Controller Simplified Specification 2.2.15).
-define(TIMEOUT_EXPONENT, 27).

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

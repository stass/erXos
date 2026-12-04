%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_wifi_records_tests).
-moduledoc """
The collector of `/proc/wifi`, erx_wifi_records, its source the station, erx_wifi_station,
and the supervisor's order (docs/design-wifi.md, "Control and inspection", "The chip's
description"): each status a value can have, what a scoped reader sees, and the
firmware's texts as bytes in the record and escaped by the `/proc` sink.
""".

-include_lib("eunit/include/eunit.hrl").
-include("generated/erx_abi.hrl").

-define(WAIT, (?ERX_INSPECT_AGENT_WAIT div 3)).
-define(CHIP_KEYS, [chip, revision, firmware, clm, cap, mfp, address, address_source]).

%% Before the description has come every chip attribute is unknown, the country is unset
%% and the radio is down for no country; nothing made up stands in for any of them.
before_the_description_test() ->
    #{attrs := Attrs} = record(view(none), {ok, {self(), #{}}}),
    ?assertEqual([unknown], lists:usort([Value || Key <- ?CHIP_KEYS, {runtime, Value} <- [maps:get(Key, Attrs)]])),
    ?assertEqual({runtime, {error, unset}}, maps:get(country, Attrs)),
    ?assertEqual({runtime, {ok, down}}, maps:get(radio, Attrs)),
    ?assertEqual({runtime, {ok, no_country}}, maps:get(radio_reason, Attrs)),
    ?assertEqual({runtime, {ok, []}}, maps:get(counts, Attrs)),
    ?assertEqual({runtime, {ok, erx_inspector:proc_id(self())}}, maps:get(keeper, Attrs)).

%% The description gives each chip attribute, the address in its colon form with its source.
the_description_test() ->
    #{attrs := Attrs} = record(view(description(<<"wl0: 7.45.0">>)), {ok, {self(), #{}}}),
    ?assertEqual(#{chip => {ok, 16#4345}, revision => {ok, 6}, firmware => {ok, <<"wl0: 7.45.0">>},
                   clm => {ok, <<"clm 1">>}, cap => {ok, <<"sta mfp">>}, mfp => {ok, true},
                   address => {ok, <<"02:0a:0b:0c:0d:fe">>}, address_source => {ok, random}},
                 maps:from_list([{Key, Value} || Key <- ?CHIP_KEYS, {runtime, Value} <- [maps:get(Key, Attrs)]])).

%% A source that misses its wait gives {timeout, Wait}, one not running gives unknown, each
%% for its own attributes only.
missed_sources_test() ->
    #{attrs := Late} = record({timeout, 166}, {ok, {self(), #{ready => 1}}}),
    ?assertEqual([{timeout, 166}],
                 lists:usort([V || Key <- [country, radio, radio_reason | ?CHIP_KEYS], {runtime, V} <- [maps:get(Key, Late)]])),
    ?assertEqual({runtime, {ok, [{<<"ready">>, 1}]}}, maps:get(counts, Late)),
    #{attrs := Gone} = record(view(none), unknown),
    ?assertEqual({runtime, unknown}, maps:get(counts, Gone)),
    ?assertEqual({runtime, unknown}, maps:get(keeper, Gone)),
    #{attrs := Slow} = record(view(none), {timeout, 166}),
    ?assertEqual({runtime, {timeout, 166}}, maps:get(counts, Slow)).

%% Each count is its tagged reason's words with its count, in the words' order.
counts_are_named_by_their_words_test() ->
    #{attrs := #{counts := Counts}} =
        record(view(none), {ok, {self(), #{{sdpcm, checksum} => 3, ready => 1, {ether, port_closed} => 2}}}),
    ?assertEqual({runtime, {ok, [{<<"ether port_closed">>, 2}, {<<"ready">>, 1}, {<<"sdpcm checksum">>, 3}]}}, Counts).

%% A scoped reader reaches `[wifi]` and sees every attribute but the hardware address with
%% its source, a per-device identifier, and the counts; the machine-wide scope reads them all.
a_scoped_reader_sees_only_the_public_attributes_test() ->
    Record = record(view(description(<<"wl0">>)), {ok, {self(), #{ready => 1}}}),
    ?assertEqual({ok, machine}, erx_inspector:declared_reachable([wifi], erx_schema:resolve([wifi]), [7])),
    #{attrs := Scoped} = erx_inspector:scoped(Record, machine, [7]),
    #{attrs := All} = erx_inspector:scoped(Record, machine, all),
    ?assertEqual([address, address_source, counts, keeper], lists:sort(maps:keys(All) -- maps:keys(Scoped))),
    ?assertMatch(#{address := {runtime, {ok, <<"02:0a:0b:0c:0d:fe">>}},
                   address_source := {runtime, {ok, random}}}, All),
    ?assert(maps:is_key(chip, Scoped)).

%% The firmware's text reaches the record as the bytes it sent, controls included, and the
%% `/proc` sink escapes them: no byte of its status file is a control but tab and newline.
firmware_text_is_bytes_until_the_sink_test() ->
    Text = <<"wl0: ", 27, "]8;;http://x", 7, "x", 16#9b, "2J", 16#ff>>,
    #{attrs := #{firmware := Firmware}} = Record = record(view(description(Text)), {ok, {self(), #{}}}),
    ?assertEqual({runtime, {ok, Text}}, Firmware),
    Status = erx_procfs_core:status({ok, Record}, development),
    ?assertEqual([], [B || <<B>> <= Status, B < 32, B =/= $\t, B =/= $\n]),
    ?assertEqual([], [B || <<B>> <= Status, B >= 16#7f]),
    ?assertNotEqual(nomatch, binary:match(Status, <<"firmware">>)).

%% collect/1 asks the processes: with no station and no chip process running both are
%% unknown; a station that holds the description gives it; one that does not answer within
%% the wait gives {timeout, Wait}.
collect_asks_the_processes_test_() ->
    {timeout, 30, fun() ->
        {ok, #{attrs := Absent}} = erx_wifi_records:collect([wifi]),
        ?assertEqual({runtime, unknown}, maps:get(chip, Absent)),
        ?assertEqual({runtime, unknown}, maps:get(counts, Absent)),
        process_flag(trap_exit, true),
        {ok, Station} = erx_wifi_station:start_link(#{chip => self()}),
        {ok, #{attrs := Before}} = erx_wifi_records:collect([wifi]),
        ?assertEqual({runtime, unknown}, maps:get(chip, Before)),
        ?assertEqual({runtime, {ok, down}}, maps:get(radio, Before)),
        Station ! {chip, description(<<"wl0">>)},
        {ok, #{attrs := After}} = erx_wifi_records:collect([wifi]),
        ?assertEqual({runtime, {ok, 16#4345}}, maps:get(chip, After)),
        unlink(Station),
        Watch = monitor(process, Station),
        exit(Station, kill),
        receive {'DOWN', Watch, process, Station, killed} -> ok end,
        Mute = spawn(fun() -> receive never -> ok end end),
        true = register(erx_wifi_station, Mute),
        {ok, #{attrs := Late}} = erx_wifi_records:collect([wifi]),
        ?assertEqual({runtime, {timeout, ?WAIT}}, maps:get(chip, Late)),
        exit(Mute, kill)
    end}.

%% The supervisor starts the station before the chip process, which sends it the
%% description: a chip process first would find no station.
the_station_starts_before_the_chip_test() ->
    {ok, {_Flags, Children}} = erx_wifi_sup:init([]),
    ?assertEqual([erx_wifi_station, erx_bwfm], [Id || #{id := Id} <- Children]).

%% Every description the driver accepts fits /proc's rows: `cap` as the most words its
%% buffer holds, one byte and a space each, or one word as long as the buffer, shown as
%% the words with one space between them, and texts as long as theirs; none of them is
%% refused as invalid.
the_largest_answers_fit_test() ->
    Words = [<<"w">> || _ <- lists:seq(1, (?ERX_BWFM_CAP_BYTES + 1) div 2)],
    Long = binary:copy(<<"c">>, ?ERX_BWFM_CAP_BYTES),
    Text = binary:copy(<<"t">>, ?ERX_BWFM_TEXT_BYTES),
    [?assertMatch(#{attrs := #{cap := {runtime, {ok, Shown}}}},
                  record(view((description(Text))#{cap := Cap, clm := Text}), {ok, {self(), #{}}}))
     || {Cap, Shown} <- [{Words, iolist_to_binary(lists:join(<<" ">>, Words))}, {[Long], Long}]].

%% With no firmware configured the radio is down for it.
no_firmware_test() ->
    #{attrs := Attrs} = record({ok, #{chip => none, country => none, radio => {down, no_firmware}}},
                               {ok, {self(), #{}}}),
    ?assertEqual({runtime, {ok, no_firmware}}, maps:get(radio_reason, Attrs)).

%% The radio while its start is in flight, after a refused country, and up with the
%% country the firmware took, which has no reason.
the_radio_through_its_start_test() ->
    Attrs = fun(Country, Radio) ->
                    #{attrs := A} = record({ok, #{chip => none, country => Country, radio => Radio}}, {ok, {self(), #{}}}),
                    maps:with([country, radio, radio_reason], A)
            end,
    ?assertEqual(#{country => {runtime, {error, unset}}, radio => {runtime, {ok, down}},
                   radio_reason => {runtime, {ok, starting}}}, Attrs(none, {down, starting})),
    ?assertEqual(#{country => {runtime, {error, unset}}, radio => {runtime, {ok, down}},
                   radio_reason => {runtime, {ok, country_refused}}}, Attrs(none, {down, country_refused})),
    ?assertEqual(#{country => {runtime, {ok, <<"DE">>}}, radio => {runtime, {ok, up}},
                   radio_reason => {runtime, {error, unset}}}, Attrs(<<"DE">>, up)).

%%% Helpers

record(Station, Counts) ->
    {ok, Record} = erx_wifi_records:wifi(Station, Counts),
    Record.

view(Chip) ->
    {ok, #{chip => Chip, country => none, radio => {down, no_country}}}.

description(Firmware) ->
    #{id => 16#4345, rev => 6, firmware => Firmware, clm => <<"clm 1">>, cap => [<<"sta">>, <<"mfp">>], mfp => true,
      address => {random, <<2, 10, 11, 12, 13, 254>>}}.

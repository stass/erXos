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
-define(JOINED_KEYS, [ssid, bssid, channel, akm, pmf, signal]).

%% Before the description has come every chip attribute is unknown, the country is left
%% out and the radio is down for no country; nothing made up stands in for any of them.
before_the_description_test() ->
    #{attrs := Attrs} = record(view(none), {ok, {self(), counts(#{})}}),
    ?assertEqual([unknown], lists:usort([Value || Key <- ?CHIP_KEYS, {runtime, Value} <- [maps:get(Key, Attrs)]])),
    ?assertNot(maps:is_key(country, Attrs)),
    ?assertEqual({runtime, {ok, down}}, maps:get(radio, Attrs)),
    ?assertEqual({runtime, {ok, no_country}}, maps:get(radio_reason, Attrs)),
    ?assertEqual({runtime, {ok, []}}, maps:get(counts, Attrs)),
    ?assertEqual({runtime, {ok, erx_inspector:proc_id(self())}}, maps:get(keeper, Attrs)).

%% The description gives each chip attribute, the address in its colon form with its source.
the_description_test() ->
    #{attrs := Attrs} = record(view(description(<<"wl0: 7.45.0">>)), {ok, {self(), counts(#{})}}),
    ?assertEqual(#{chip => {ok, 16#4345}, revision => {ok, 6}, firmware => {ok, <<"wl0: 7.45.0">>},
                   clm => {ok, <<"clm 1">>}, cap => {ok, <<"sta mfp">>}, mfp => {ok, true},
                   address => {ok, <<"02:0a:0b:0c:0d:fe">>}, address_source => {ok, random}},
                 maps:from_list([{Key, Value} || Key <- ?CHIP_KEYS, {runtime, Value} <- [maps:get(Key, Attrs)]])).

%% A source that misses its wait gives {timeout, Wait}, one not running gives unknown, each
%% for its own attributes only; the counts, which both sources give, are the station's
%% status when it misses, and the chip process stays their keeper.
missed_sources_test() ->
    #{attrs := Late} = record({timeout, 166}, {ok, {self(), counts(#{ready => 1})}}),
    ?assertEqual([{timeout, 166}],
                 lists:usort([V || Key <- [country, radio, radio_reason, want | ?CHIP_KEYS], {runtime, V} <- [maps:get(Key, Late)]])),
    ?assertEqual({runtime, {timeout, 166}}, maps:get(counts, Late)),
    ?assertEqual({runtime, {ok, erx_inspector:proc_id(self())}}, maps:get(keeper, Late)),
    #{attrs := Gone} = record(view(none), unknown),
    ?assertEqual({runtime, unknown}, maps:get(counts, Gone)),
    ?assertEqual({runtime, unknown}, maps:get(keeper, Gone)),
    #{attrs := Slow} = record(view(none), {timeout, 166}),
    ?assertEqual({runtime, {timeout, 166}}, maps:get(counts, Slow)).

%% Each count is its reason with its count, in the reasons' order.
counts_are_named_by_their_reasons_test() ->
    #{attrs := #{counts := Counts}} =
        record(view(none), {ok, {self(), counts(#{sdpcm_checksum => 3, ready => 1, ether_port_closed => 2})}}),
    ?assertEqual({runtime, {ok, [{ether_port_closed, 2}, {ready, 1}, {sdpcm_checksum, 3}]}}, Counts).

%% Every reason a producer counts is a member of wifi_count_reason and every member is
%% one a producer counts, so /proc/wifi's counts, keyed by the reasons, stay within the
%% list's bound, the declaration's size. The producers are erx_wifi's modules, as its
%% .app.src lists them, so a module that starts counting is checked without a list to
%% update. A producer's reasons are the atoms it counts by
%% name (its count wrapper's or erx_wifi_counts's first argument), drops a frame by
%% (`{drop, Reason}`) and answers from its reason/1 or from a function whose answer it
%% counts; erx_bwfm_mlme's reason/1 also names
%% each firmware status escan_status_ and its name in bwfm_event_status.
every_counted_reason_is_declared_test() ->
    {ok, {atoms, Declared}} = erx_schema:type(wifi_count_reason),
    Statuses = [list_to_atom("escan_status_" ++ atom_to_list(Name)) || {Name, _} <- ?ERX_BWFM_EVENT_STATUS_MEMBERS],
    Counted = lists:usort(Statuses ++ lists:flatmap(fun counted/1, producers())),
    ?assertEqual({[], []}, {Declared -- Counted, Counted -- Declared}).

%% A scoped reader reaches `[wifi]` and sees every attribute but the hardware address with
%% its source, a per-device identifier, the counts, the configuration's refusal and the
%% last join's end; the machine-wide scope reads them all.
a_scoped_reader_sees_only_the_public_attributes_test() ->
    Record = record(station(#{chip => description(<<"wl0">>), conf_refused => {read, eacces},
                              last_end => {bss, {disconnected, ap, 7}}}), {ok, {self(), counts(#{ready => 1})}}),
    ?assertEqual({ok, machine}, erx_inspector:declared_reachable([wifi], erx_schema:resolve([wifi]), [7])),
    #{attrs := Scoped} = erx_inspector:scoped(Record, machine, [7]),
    #{attrs := All} = erx_inspector:scoped(Record, machine, all),
    ?assertEqual([address, address_source, config, counts, keeper, last_end],
                 lists:sort(maps:keys(All) -- maps:keys(Scoped))),
    ?assertMatch(#{address := {runtime, {ok, <<"02:0a:0b:0c:0d:fe">>}},
                   address_source := {runtime, {ok, random}}}, All),
    ?assert(maps:is_key(chip, Scoped)).

%% The firmware's text reaches the record as the bytes it sent, controls included, and the
%% `/proc` sink escapes them: no byte of its status file is a control but tab and newline.
firmware_text_is_bytes_until_the_sink_test() ->
    Text = <<"wl0: ", 27, "]8;;http://x", 7, "x", 16#9b, "2J", 16#ff>>,
    #{attrs := #{firmware := Firmware}} = Record = record(view(description(Text)), {ok, {self(), counts(#{})}}),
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
        {ok, Station} = erx_wifi_station:start_link(#{chip => self(), conf => fun() -> {error, enoent} end}),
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
        try
            true = register(erx_wifi_station, Mute),
            {ok, #{attrs := Late}} = erx_wifi_records:collect([wifi]),
            ?assertEqual({runtime, {timeout, ?WAIT}}, maps:get(chip, Late))
        after
            ended(Mute)
        end
    end}.

%% The supervisor starts the station before the chip process, which sends it the
%% description: a chip process first would find no station.
the_station_starts_before_the_chip_test() ->
    {ok, {_Flags, Children}} = erx_wifi_sup:init(#{}),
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
                  record(view((description(Text))#{cap := Cap, clm := Text}), {ok, {self(), counts(#{})}}))
     || {Cap, Shown} <- [{Words, iolist_to_binary(lists:join(<<" ">>, Words))}, {[Long], Long}]].

%% With no firmware configured the radio is down for it.
no_firmware_test() ->
    #{attrs := Attrs} = record(station(#{radio => {down, no_firmware}}), {ok, {self(), counts(#{})}}),
    ?assertEqual({runtime, {ok, no_firmware}}, maps:get(radio_reason, Attrs)).

%% The radio while its start is in flight, after a refused country, and up with the
%% country the firmware took, which has no reason; an unset country is left out.
the_radio_through_its_start_test() ->
    Attrs = fun(Country, Radio) ->
                    #{attrs := A} = record(station(#{country => Country, radio => Radio}), {ok, {self(), counts(#{})}}),
                    maps:with([country, radio, radio_reason], A)
            end,
    ?assertEqual(#{radio => {runtime, {ok, down}}, radio_reason => {runtime, {ok, starting}}},
                 Attrs(none, {down, starting})),
    ?assertEqual(#{radio => {runtime, {ok, down}}, radio_reason => {runtime, {ok, country_refused}}},
                 Attrs(none, {down, country_refused})),
    ?assertEqual(#{country => {runtime, {ok, <<"DE">>}}, radio => {runtime, {ok, up}}}, Attrs(<<"DE">>, up)).

%% `want` is shown as it is: any, none, or the one network as `only` or `open` and its
%% SSID's bytes, which the sinks escape.
want_is_shown_as_it_is_test() ->
    Want = fun(W) ->
                   #{attrs := #{want := Shown}} = record(station(#{want => W}), {ok, {self(), counts(#{})}}),
                   Shown
           end,
    ?assertEqual({runtime, {ok, <<"any">>}}, Want(any)),
    ?assertEqual({runtime, {ok, <<"none">>}}, Want(none)),
    ?assertEqual({runtime, {ok, <<"only home">>}}, Want({only, <<"home">>})),
    Longest = binary:copy(<<255>>, 32),
    ?assertEqual({runtime, {ok, <<"open ", Longest/binary>>}}, Want({open, Longest})).

%% The counts are the chip process's and the station's in one list, `bss_dropped` among
%% them.
the_counts_hold_the_station_s_test() ->
    #{attrs := #{counts := Counts}} =
        record(station(#{counts => counts(#{bss_dropped => 936})}), {ok, {self(), counts(#{ind_dropped_scan_result => 4})}}),
    ?assertEqual({runtime, {ok, [{bss_dropped, 936}, {ind_dropped_scan_result, 4}]}}, Counts).

%% The seam's core counts a firmware status by its name; /proc/wifi shows the names.
a_firmware_status_count_reads_as_its_name_test() ->
    Chip = counts(#{escan_status_no_ack => 1, escan_refused => 2, escan_status_other => 3}),
    #{attrs := #{counts := Counts}} = record(station(#{counts => counts(#{})}), {ok, {self(), Chip}}),
    ?assertEqual({runtime, {ok, [{escan_refused, 2}, {escan_status_no_ack, 1}, {escan_status_other, 3}]}}, Counts).

%% However many distinct statuses the firmware sends, in events and in refusals, the
%% seam's core keeps few enough count keys for /proc/wifi's list to hold them all.
any_firmware_statuses_fit_the_wifi_record_test() ->
    Refusals = [[{request, {scan, make_ref(), #{ssids => []}}}, {reply, {error, -Status}}]
                || Status <- lists:seq(1, 100)],
    Events = [{escan_result, Status, {101, []}} || Status <- lists:seq(9, 200)],
    Inputs = [{request, {credit, ?ERX_WIFI_IND_CREDIT}}] ++ lists:append(Refusals)
             ++ [{request, {scan, make_ref(), #{ssids => []}}}, {reply, {ok, <<>>}} | Events],
    Mlme = lists:foldl(fun(Input, M) -> {_, done, Next} = erx_bwfm_mlme:next(Input, 0, M), Next end,
                       erx_bwfm_mlme:new(), Inputs),
    #{attrs := #{counts := Counts}} =
        record(station(#{counts => counts(#{})}), {ok, {self(), erx_bwfm_mlme:counts(Mlme)}}),
    ?assertMatch({runtime, {ok, [_ | _]}}, Counts).

%% The complete counter list, one count for every declared reason, `PREFIX@ENUM`'s
%% expansions among them, passes /proc/wifi's record check: the list's bound is the
%% number of reasons the declaration names, not the number of words it is written in.
every_declared_reason_fits_the_wifi_record_test() ->
    {ok, {atoms, Declared}} = erx_schema:type(wifi_count_reason),
    All = counts(maps:from_keys(Declared, 1)),
    #{attrs := #{counts := Counts}} = record(station(#{counts => counts(#{})}), {ok, {self(), All}}),
    ?assertEqual({runtime, {ok, [{Reason, 1} || Reason <- lists:sort(Declared)]}}, Counts).

%% Before the first scan `wifi scan` is an empty listing.
an_empty_listing_before_a_scan_test() ->
    ?assertEqual([], scan_records([])),
    {ok, Listing} = erx_inspector:listing([wifi, scan], {ok, scan_records([])}),
    ?assertMatch(#{kind := listing, children := []}, Listing).

%% After a scan, one record a BSS keyed by its address in colon form, in the table's
%% order, with the fields as the station holds them and the verdict as its words.
one_record_a_bss_after_a_scan_test() ->
    Table = [{bss(1, <<"cafe">>, <<0, 4, "cafe">>), {candidate, sae, required}},
             {bss(2, <<"home">>, <<>>), {held, secret_failed, 1000}},
             {bss(3, <<"lab">>, <<>>), {refused, no_secret}}],
    [First | _] = Records = scan_records(Table),
    ?assertEqual([<<"02:11:22:33:44:01">>, <<"02:11:22:33:44:02">>, <<"02:11:22:33:44:03">>],
                 [Id || #{id := Id} <- Records]),
    ?assertMatch(#{kind := wifi_bss, path := [wifi, scan, <<"02:11:22:33:44:01">>]}, First),
    #{attrs := Attrs} = First,
    ?assertEqual(#{bssid => {ok, <<"02:11:22:33:44:01">>}, ssid => {ok, <<"cafe">>}, channel => {ok, 6},
                   signal => {ok, -41}, noise => {ok, -92}, beacon => {ok, 100}, capability => {ok, 16#0431},
                   rates => {ok, [16#82, 16#84, 16#8b, 16#96, 12, 18, 24, 36]}, elements => {ok, <<0, 4, "cafe">>},
                   verdict => {ok, <<"candidate sae required">>}},
                 #{Key => Value || Key := {runtime, Value} <- Attrs}),
    ?assertEqual([<<"candidate sae required">>, <<"held secret_failed">>, <<"refused no_secret">>],
                 [V || #{attrs := #{verdict := {runtime, {ok, V}}}} <- Records]),
    {ok, Listing} = erx_inspector:listing([wifi, scan], {ok, Records}),
    ?assertEqual([Id || #{id := Id} <- Records], maps:get(children, Listing)).

%% A scoped reader reaches the listing and each BSS and sees every attribute but the
%% verdict, which tells which networks the machine has secrets for.
a_scoped_reader_sees_no_verdict_test() ->
    [Record] = scan_records([{bss(1, <<"cafe">>, <<>>), unknown}]),
    Id = <<"02:11:22:33:44:01">>,
    [?assertEqual({ok, machine}, erx_inspector:declared_reachable(Path, erx_schema:resolve(Path), [7]))
     || Path <- [[wifi, scan], [wifi, scan, Id]]],
    #{attrs := Scoped} = erx_inspector:scoped(Record, machine, [7]),
    #{attrs := All} = erx_inspector:scoped(Record, machine, all),
    ?assertEqual([verdict], maps:keys(All) -- maps:keys(Scoped)),
    ?assertEqual({runtime, {ok, <<"unknown">>}}, maps:get(verdict, All)).

%% The configuration's refusal is shown as its line and key, or the read's failure, and a
%% taken configuration has none: nothing stands in for a refusal there is not.
the_configuration_s_refusal_test() ->
    Config = fun(Refused) ->
                 #{attrs := Attrs} = record(station(#{conf_refused => Refused}), {ok, {self(), counts(#{})}}),
                 case Attrs of
                     #{config := {runtime, Value}} -> Value;
                     #{} -> left_out
                 end
             end,
    ?assertEqual(left_out, Config(none)),
    ?assertEqual({ok, <<"line 3 key_mgmt">>}, Config({config, 3, <<"key_mgmt">>})),
    ?assertEqual({ok, <<"line 7 secret_in_file">>}, Config({config, 7, secret_in_file})),
    ?assertEqual({ok, <<"read eacces">>}, Config({read, eacces})),
    Longest = {config, ?ERX_WIFI_CONF_MAX, too_many_networks},
    ?assertMatch({ok, _}, Config(Longest)).

%% The known networks while the names are unavailable: the configuration's blocks, one
%% record each by SSID with its priority, an SSID's bytes as the file gave them, known at
%% least by a block, its secrets and mark unavailable, never made up; the listing is
%% partial, since a network known only by a secret not held is missing from it, and so is
%% one with no view. The path is the machine-wide scope's alone.
the_known_networks_test() ->
    Block = fun(Priority) -> #{key_mgmt => [psk], ieee80211w => 1, priority => Priority, scan_ssid => 0} end,
    Ssid = <<"a/b", 0, 255>>,
    {partial, Records} = erx_wifi_records:networks(station(#{blocks => #{<<"home">> => Block(5), Ssid => Block(-1)}}), 0),
    ?assertEqual(lists:sort([Ssid, <<"home">>]), [Id || #{id := Id} <- Records]),
    ?assertEqual(#{ssid => {ok, <<"home">>}, known => {partial, block}, priority => {ok, 5},
                   secrets => {error, unavailable}, sae_only => {error, unavailable}},
                 network_attrs(<<"home">>, Records)),
    {partial, Held} = erx_wifi_records:networks(station(#{secret_holds => #{<<"lab">> => 5_000}}), 1_000),
    ?assertEqual({partial, []}, erx_wifi_records:networks(station(#{}), 0)),
    ?assertEqual(#{ssid => {ok, <<"lab">>}, known => {partial, secret},
                   secrets => {error, unavailable}, sae_only => {error, unavailable}, hold => {ok, 4}},
                 network_attrs(<<"lab">>, Held)),
    ?assertEqual({partial, []}, erx_wifi_records:networks(unknown, 0)),
    ?assertEqual([#{} || _ <- Records], [Attrs || #{attrs := Attrs} <- [erx_inspector:scoped(R, machine, [7]) || R <- Records]]),
    [?assertEqual(error, erx_inspector:declared_reachable(Path, erx_schema:resolve(Path), [7]))
     || Path <- [[wifi, networks], [wifi, networks, <<"home">>]]].

%% With the holder's names, a network is known by its block, its secret or both; the
%% names give the kinds of secret and the SAE-only mark, never a secret; a held secret
%% shows the whole seconds left, rounded up, and one whose hold has passed none.
the_known_networks_with_names_and_holds_test() ->
    Block = #{key_mgmt => [psk], ieee80211w => 1, priority => 2, scan_ssid => 0},
    Names = {ok, #{<<"home">> => #{psk => true, sae => false, mark => none},
                   <<"lab">> => #{psk => true, sae => true, mark => kept}}},
    Now = 1_000_000,
    View = station(#{blocks => #{<<"home">> => Block, <<"cafe">> => Block}, names => Names,
                     secret_holds => #{<<"lab">> => Now + 299_001, <<"home">> => Now}}),
    {ok, Records} = erx_wifi_records:networks(View, Now),
    ?assertEqual([<<"cafe">>, <<"home">>, <<"lab">>], [Id || #{id := Id} <- Records]),
    ?assertEqual(#{ssid => {ok, <<"cafe">>}, known => {ok, block}, priority => {ok, 2}, secrets => {ok, []},
                   sae_only => {ok, none}}, network_attrs(<<"cafe">>, Records)),
    ?assertMatch(#{known := {ok, both}, secrets := {ok, [psk]}}, network_attrs(<<"home">>, Records)),
    ?assertNot(maps:is_key(hold, network_attrs(<<"home">>, Records))),
    ?assertEqual(#{ssid => {ok, <<"lab">>}, known => {ok, secret},
                   secrets => {ok, [psk, sae]}, sae_only => {ok, kept}, hold => {ok, 300}},
                 network_attrs(<<"lab">>, Records)).

%% The joined BSS, as every session reads it, and how the last join ended, as only the
%% machine-wide scope does: left out while no BSS is joined and before any join has ended.
the_join_and_its_end_test() ->
    Bss = bss(7, <<"home">>, <<>>),
    Joined = record(station(#{join => open, joined => #{bss => Bss, akm => none, pmf => none},
                              last_end => {bss, {disconnected, ap, 7}}}), {ok, {self(), counts(#{})}}),
    #{attrs := Scoped} = erx_inspector:scoped(Joined, machine, [7]),
    ?assertEqual(#{join => {ok, open}, ssid => {ok, <<"home">>}, bssid => {ok, <<"02:11:22:33:44:07">>},
                   channel => {ok, 6}, akm => {ok, none}, pmf => {ok, none}, signal => {ok, -47}},
                 maps:with([join, ssid, bssid, channel, akm, pmf, signal], #{K => V || K := {runtime, V} <- Scoped})),
    ?assertNot(maps:is_key(last_end, Scoped)),
    #{attrs := #{last_end := LastEnd}} = erx_inspector:scoped(Joined, machine, all),
    ?assertEqual({runtime, {ok, <<"bss disconnected ap 7">>}}, LastEnd),
    #{attrs := Idle} = record(station(#{}), {ok, {self(), counts(#{})}}),
    ?assertEqual(#{join => {ok, idle}},
                 maps:with([join, last_end | ?JOINED_KEYS], #{K => V || K := {runtime, V} <- Idle})),
    #{attrs := Missed} = record(unknown, {ok, {self(), counts(#{})}}),
    ?assertEqual({runtime, unknown}, maps:get(bssid, Missed)).

%% After a clean join of an open network nothing has failed, so the `/proc` status file a
%% machine-wide reader gets has no status line: an up radio's reason, the end of a join
%% before any has ended and the refusal of a taken configuration have no value to give and
%% are left out of the record, while the joined BSS and an open network's AKM are values.
a_clean_join_has_no_status_line_test() ->
    Joined = #{bss => bss(7, <<"home">>, <<>>), akm => none, pmf => none},
    Record = record(station(#{chip => description(<<"wl0: 7.45.0">>), country => <<"DE">>, radio => up,
                              join => open, joined => Joined}), {ok, {self(), counts(#{})}}),
    Status = erx_procfs_core:status({ok, Record}, development),
    ?assertEqual(nomatch, binary:match(Status, <<"[error]">>)),
    #{attrs := Attrs} = Record,
    ?assertEqual([], [Key || Key := {_Reporter, Value} <- Attrs, not is_tuple(Value) orelse element(1, Value) =/= ok]),
    ?assertEqual([], [Key || Key <- [radio_reason, last_end, config], maps:is_key(Key, Attrs)]),
    Lines = binary:split(Status, <<"\n">>, [global, trim_all]),
    ?assertEqual({runtime, {ok, none}}, maps:get(akm, Attrs)),
    ?assertMatch([_], [Line || <<"ssid\thome\t", _/binary>> = Line <- Lines]).

%% A joined SSID's control bytes reach the record as the air sent them, and the `/proc`
%% sink escapes them.
a_joined_ssid_reaches_the_sink_escaped_test() ->
    Ssid = <<27, "]8;;x", 7, 16#9b, "\n">>,
    Record = record(station(#{join => joining, joined => #{bss => bss(1, Ssid, <<>>), akm => none, pmf => none}}),
                    {ok, {self(), counts(#{})}}),
    ?assertMatch(#{attrs := #{ssid := {runtime, {ok, Ssid}}}}, Record),
    Status = erx_procfs_core:status({ok, Record}, development),
    ?assertEqual([], [B || <<B>> <= Status, B < 32, B =/= $\t, B =/= $\n]),
    ?assertEqual([], [B || <<B>> <= Status, B >= 16#7f]).

network_attrs(Ssid, Records) ->
    [#{kind := wifi_network, attrs := Attrs}] = [R || #{id := Id} = R <- Records, Id =:= Ssid],
    #{Key => Value || Key := {runtime, Value} <- Attrs}.

%% An SSID and element bytes reach the record as the access point sent them, controls,
%% escapes and a bidirectional override included, and the `/proc` sink escapes them.
ssid_and_elements_reach_the_sink_escaped_test() ->
    Ssid = <<27, "]8;;x", 7, 16#e2, 16#80, 16#ae, "\n", 16#9b>>,
    Elements = <<0, (byte_size(Ssid)), Ssid/binary, 221, 3, 27, "[2J">>,
    [#{attrs := Attrs} = Record] = scan_records([{bss(1, Ssid, Elements), unknown}]),
    ?assertEqual({runtime, {ok, Ssid}}, maps:get(ssid, Attrs)),
    ?assertEqual({runtime, {ok, Elements}}, maps:get(elements, Attrs)),
    Status = erx_procfs_core:status({ok, Record}, development),
    ?assertEqual([], [B || <<B>> <= Status, B < 32, B =/= $\t, B =/= $\n]),
    ?assertEqual([], [B || <<B>> <= Status, B >= 16#7f]),
    ?assertEqual(10, length(binary:split(Status, <<"\n">>, [global, trim_all]))).

%% The largest BSS the station keeps fits its record: an SSID of 32 bytes, 16 rates,
%% elements of a whole BSS record's bytes, the weakest signal and the widest fields; so
%% does every verdict the choice gives.
the_largest_bss_fits_test() ->
    Largest = (bss(255, binary:copy(<<255>>, 32), binary:copy(<<221>>, ?ERX_BWFM_BSS_INFO_MAX)))#{
                 signal := -16#8000, noise := -16#80, channel := 255, beacon := 16#ffff, capability := 16#ffff,
                 rates := binary:copy(<<255>>, 16)},
    Verdicts = [joined, unknown, {held, bss, 0}, {held, secret_failed, -5}]
               ++ [{candidate, Akm, Pmf} || Akm <- [psk, psk_sha256, sae, none], Pmf <- [none, capable, required]]
               ++ [{refused, Reason} || Reason <- [not_wanted, no_secret, keys_unavailable, sae_only, no_sae_ext,
                                                     no_h2e, pmf_required, pmf_unavailable, akm_unsupported,
                                                     cipher_unsupported, not_open]],
    ?assertEqual(length(Verdicts), length(scan_records([{Largest, Verdict} || Verdict <- Verdicts]))).

%% A read of `wifi scan`, of one of its BSSs or of `wifi` asks the station once; a BSS
%% the table does not hold is out of scope. A station that does not answer leaves the
%% listing partial and empty and a BSS of it failed, statuses the inspection worker
%% takes (erx_inspect_worker:check/3). Each stand-in ends whatever the case's outcome.
a_read_asks_the_station_once_test_() ->
    {timeout, 30, fun() ->
        Station = standin_station(element(2, station(#{table => [{bss(1, <<"cafe">>, <<>>), unknown}]}))),
        try
            ?assertMatch({ok, #{kind := listing, children := [<<"02:11:22:33:44:01">>]}},
                         erx_wifi_records:collect([wifi, scan])),
            ?assertEqual(1, asked()),
            ?assertMatch({ok, #{kind := wifi_bss, id := <<"02:11:22:33:44:01">>}},
                         erx_wifi_records:collect([wifi, scan, <<"02:11:22:33:44:01">>])),
            ?assertEqual(1, asked()),
            ?assertEqual({error, scope}, erx_wifi_records:collect([wifi, scan, <<"02:11:22:33:44:09">>])),
            ?assertEqual(1, asked()),
            {ok, _} = erx_wifi_records:collect([wifi]),
            ?assertEqual(1, asked())
        after
            ended(Station)
        end,
        Mute = spawn(fun() -> receive never -> ok end end),
        try
            true = register(erx_wifi_station, Mute),
            {ok, Listing} = erx_wifi_records:collect([wifi, scan]),
            ?assertMatch(#{kind := listing, children := {partial, []}}, Listing),
            ?assertEqual({partial, []}, erx_wifi_records:entries([wifi, scan])),
            Failed = erx_wifi_records:collect([wifi, scan, <<"02:11:22:33:44:01">>]),
            ?assertEqual({error, failed}, Failed),
            [?assertEqual({ok, Answer}, erx_inspect_worker:check(Query, 9, Answer))
             || {Query, Answer} <- [{{inspect, [wifi, scan], #{}}, {ok, Listing}},
                                    {{inspect, [wifi, scan, <<"02:11:22:33:44:01">>], #{}}, Failed}]]
        after
            ended(Mute)
        end
    end}.

%%% Helpers

record(Station, Counts) ->
    {ok, Record} = erx_wifi_records:wifi(Station, Counts),
    Record.

view(Chip) ->
    station(#{chip => Chip}).

%% The station's view: no chip, no country, wanting any network, no scan yet, no counts,
%% no names, no holds and no join, with Fields in place of those.
station(Fields) ->
    {ok, maps:merge(#{chip => none, country => none, radio => {down, no_country}, want => any, table => [],
                      counts => counts(#{}), blocks => #{}, conf_refused => none, names => unavailable,
                      secret_holds => #{}, join => idle, joined => none, last_end => none}, Fields)}.

%% The counts of each reason in Map, as a producer holds them.
counts(Map) ->
    maps:fold(fun erx_wifi_counts:add/3, erx_wifi_counts:new(), Map).

scan_records(Table) ->
    {ok, Records} = erx_wifi_records:scan(station(#{table => Table})),
    Records.

bss(Last, Ssid, Elements) ->
    #{bssid => <<16#02, 16#11, 16#22, 16#33, 16#44, Last>>, ssid => Ssid, signal => -40 - Last, noise => -92,
      channel => 6, beacon => 100, capability => 16#0431, rates => <<16#82, 16#84, 16#8b, 16#96, 12, 18, 24, 36>>,
      elements => Elements, security => open, h2e => false}.

%% A stand-in station, registered under the station's name, that answers each view call
%% with View and tells the test of each call.
standin_station(View) ->
    Test = self(),
    Pid = spawn(fun Loop() ->
                        receive
                            {'$gen_call', From, view} ->
                                Test ! view_asked,
                                gen_server:reply(From, View),
                                Loop()
                        end
                end),
    true = register(erx_wifi_station, Pid),
    Pid.

%% Pid killed and gone, its registered name with it.
ended(Pid) ->
    Watch = monitor(process, Pid),
    exit(Pid, kill),
    receive {'DOWN', Watch, process, Pid, _} -> ok end.

%% How many view calls the stand-in has answered since the last count.
asked() ->
    receive view_asked -> 1 + asked()
    after 0 -> 0
    end.

description(Firmware) ->
    #{id => 16#4345, rev => 6, firmware => Firmware, clm => <<"clm 1">>, cap => [<<"sta">>, <<"mfp">>], mfp => true,
      address => {random, <<2, 10, 11, 12, 13, 254>>}}.

%% The modules of erx_wifi, as its application file lists them: the runner puts the
%% .app.src beside the beams as erx_wifi.app.
producers() ->
    _ = application:load(erx_wifi),
    {ok, Modules} = application:get_key(erx_wifi, modules),
    Modules.

%% The reasons Module counts, read from its compiled forms.
counted(Module) ->
    {ok, {Module, [{abstract_code, {raw_abstract_v1, Forms}}]}} = beam_lib:chunks(code:which(Module), [abstract_code]),
    {Reasons, Through} = lists:partition(fun is_atom/1, reasons(Forms)),
    Reasons ++ answers([Clauses || {function, _, Name, 1, Clauses} <- Forms, lists:member({through, Name}, Through)]).

%% The atoms Forms count by name, and {through, F} for a local F/1 whose answer is counted.
reasons({call, _, {atom, _, count}, [{atom, _, Reason} | Rest]}) ->
    [Reason | reasons(Rest)];
reasons({call, _, {atom, _, count}, [{call, _, {atom, _, Through}, [_]} | Rest]}) ->
    [{through, Through} | reasons(Rest)];
reasons({call, _, {remote, _, {atom, _, erx_wifi_counts}, _}, [{atom, _, Reason} | Rest]}) ->
    [Reason | reasons(Rest)];
reasons({tuple, _, [{atom, _, drop}, {atom, _, Reason}]}) ->
    [Reason];
reasons({function, _, reason, 1, Clauses}) ->
    answers(Clauses);
reasons(Form) when is_tuple(Form) ->
    reasons(tuple_to_list(Form));
reasons(Forms) when is_list(Forms) ->
    lists:flatmap(fun reasons/1, Forms);
reasons(_Leaf) ->
    [].

%% The atoms a function answers: the last expression of each of its clauses, a case's
%% within them included, that is an atom.
answers({clause, _, _, _, Body}) ->
    [Reason || {atom, _, Reason} <- [lists:last(Body)]] ++ answers(Body);
answers(Form) when is_tuple(Form) ->
    answers(tuple_to_list(Form));
answers(Forms) when is_list(Forms) ->
    lists:flatmap(fun answers/1, Forms);
answers(_Leaf) ->
    [].

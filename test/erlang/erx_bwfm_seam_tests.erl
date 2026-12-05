%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% EUnit cases of the chip process running the seam to the station (docs/design-wifi.md,
%% "The seam to the station", "A scan always ends", "Performance" and "Verification")
%% over the fake chip and its air (erx_bwfm_fake): the radio's start and a scan through
%% the station, a refused country, a scan the firmware never ends, timed out on a clock
%% the test runs ahead rather than in 10 s, a flood within the credit, the card gone in
%% a scan, and the scan's counts. Where a case needs to see each indication, the test
%% plays the station; the end-to-end cases run erx_wifi_station.

-module(erx_bwfm_seam_tests).
-include_lib("eunit/include/eunit.hrl").
-include("generated/erx_abi.hrl").

-define(T, erx_bwfm_tests).
-define(AHEAD, {?MODULE, ahead}).
-define(WAIT, 10000).
%% wlan0's address: the fake's `cur_etheraddr`.
-define(OWN, <<2, 0, 0, 0, 0, 1>>).

%%% Through the station

%% The station describes the chip, a country starts the radio, the station's first scan
%% runs at radio up, and a `scan` write is answered at a scan's end with the air's BSSs
%% in the table (which the lifecycle core replaces once a scan, at its end, a case of its
%% own: the station is sensitive, so no call count reaches it).
start_then_scan_through_the_station_test_() ->
    {timeout, 60, fun() ->
        Air = [record(1, -50), record(2, -70)],
        {Card, Host, Chip, Station} = with_station(#{air => Air}),
        try
            ?assertEqual(ok, erx_wifi_station:ctl({country, <<"DE">>})),
            ?assertEqual(ok, erx_wifi_station:ctl(scan)),
            #{radio := up, country := <<"DE">>, table := Table} = erx_wifi_station:view(?WAIT),
            ?assertEqual([bssid(1), bssid(2)], [Bssid || {#{bssid := Bssid}, _Verdict} <- Table]),
            Scans = length([Id || {set, <<"escan">>, <<_:48, Id:16/little, _/binary>>} <- erx_bwfm_fake:log(Card)]),
            ?assert(Scans >= 1)
        after
            stop_all([Chip, Station, Host])
        end
    end}.

%% A country the firmware refuses is answered einval and leaves the radio down, and the
%% chip process runs on: only the bring-up's own refusals end it.
a_refused_country_leaves_the_radio_down_test_() ->
    {timeout, 60, fun() ->
        {_Card, Host, Chip, Station} = with_station(#{plan => [{{control, <<"country">>}, {error, -20}}]}),
        try
            ?assertEqual({error, einval}, erx_wifi_station:ctl({country, <<"XX">>})),
            ?assertMatch(#{radio := {down, country_refused}}, erx_wifi_station:view(?WAIT)),
            ?assert(is_process_alive(Chip))
        after
            stop_all([Chip, Station, Host])
        end
    end}.

%%% The test as the station

%% A scan the firmware never ends ends `timeout` once the chip process's clock reaches
%% wifi_scan_ms, with the results found kept by the station; the firmware is asked to
%% abort it under sync id 0, and nothing more is sent. The process arms a timer for the
%% deadline, wifi_scan_ms ahead, which the test fires once it has run the clock ahead.
a_scan_never_ended_times_out_with_its_results_test_() ->
    station_test(#{air => [record(1, -50), record(2, -60)], plan => [{scan_end, silent}]}, fun(Card, Chip) ->
        Ref = make_ref(),
        Chip ! {scan, Ref, #{ssids => []}},
        Armed = receive {armed, Ms, deadline} -> Ms after ?WAIT -> none end,
        ?assert(is_integer(Armed) andalso Armed =< ?ERX_WIFI_SCAN_MS andalso Armed > ?ERX_WIFI_SCAN_MS - 1000),
        ?assertMatch([{scan_result, Ref, #{bssid := <<2, 0, 0, 0, 0, 1>>}}, {scan_result, Ref, _}], indications(2)),
        ?assertEqual(none, indication(200)),
        ahead(?ERX_WIFI_SCAN_MS),
        Chip ! {timeout, make_ref(), deadline},
        ?assertEqual({scan_end, Ref, timeout}, indication(?WAIT)),
        ?assertMatch([<<_:48, 1:16/little, _/binary>>, <<_:48, 0:16/little, _:60/binary, 1:32/little, 16#ffff:16/little>>],
                     escans(Card, 2))
    end).

%% The chip process's formatted status, its logged events among it, names no key of a
%% `set_keys` it received, though the keys pass through its queue and its log in the
%% clear (design, "Untrusted input"). sys:get_status also returns sys's own debug
%% options unformatted, the raw log among them once an operator turns it on; that part
%% is OTP's, not the process's, so the case reads the formatted part a crash report
%% also prints.
the_status_shows_no_key_test_() ->
    station_test(#{}, fun(_Card, Chip) ->
        Key = <<"key-in-the-clear">>,
        Ref = make_ref(),
        ok = sys:log(Chip, {true, 10}),
        Chip ! {connect, Ref, #{bssid => <<2, 0, 0, 0, 0, 1>>, ssid => <<"home">>, signal => -50, noise => -90,
                                channel => 6, beacon => 100, capability => 0, rates => <<>>, elements => <<>>,
                                security => open, h2e => false}, none, none, #{rsn => none, rsnxe => none}},
        Chip ! {set_keys, Ref, 1, [#{slot => pairwise, key => Key, rsc => 0}, #{slot => {gtk, 1}, key => Key, rsc => 0}]},
        {status, Chip, _Module, [_Dictionary, _SysState, _Parent, _Debug, Formatted]} = sys:get_status(Chip),
        ?assertEqual(nomatch, binary:match(term_to_binary(Formatted), Key))
    end).

%% The connection's EAPOL frames pass both ways through the chip process: one from its
%% BSS before the confirmation is held and follows it, later ones go to the station
%% within its credit, the rest counted, and one from another address is counted; the
%% station's own frame leaves for the BSS from wlan0's address. Its order against a
%% request already queued is the unit cases' (erx_bwfm_mlme_connect_tests's message 4
%% case, erx_bwfm_bus_tests's frame and request order): here the frame has left before
%% the station's set_keys arrives. The fake holds the join's end until the early frame
%% is on its way.
the_connections_eapol_passes_both_ways_test_() ->
    station_test(#{join => held}, fun(Card, Chip) ->
        Ap = bssid(9),
        Ref = make_ref(),
        Chip ! {connect, Ref, bss(Ap), none, none, #{rsn => none, rsnxe => none}},
        Ap = erx_bwfm_fake:held(Card),
        ok = erx_bwfm_fake:data(Card, eapol(Ap, <<"early">>)),
        ok = erx_bwfm_fake:confirm(Card),
        ?assertMatch([{connect_confirm, Ref, {ok, _}}, {eapol, Ref, <<"early">>}], indications(2)),
        ok = erx_bwfm_fake:data(Card, eapol(bssid(8), <<"other">>)),
        ?assertEqual(1, ?T:await_count(unexpected_eapol, 1, 100)),
        Chip ! {eapol, Ref, <<"message 4">>},
        Chip ! {set_keys, Ref, 1, [#{slot => pairwise, key => <<0:128>>, rsc => 0}]},
        ?assertEqual({set_keys_confirm, Ref, 1, ok}, indication(?WAIT)),
        ?assertEqual([eapol(Ap, ?OWN, <<"message 4">>)], erx_bwfm_fake:sent(Card)),
        Order = [What || {What, _} <- erx_bwfm_fake:log(Card), What =:= data orelse What =:= {control, <<"wsec_key">>}],
        ?assertEqual([data, {control, <<"wsec_key">>}], Order),
        Credit = ?ERX_WIFI_IND_CREDIT - 1,
        ok = erx_bwfm_fake:glom(Card, [{data, eapol(Ap, <<N>>)} || N <- lists:seq(0, Credit)]),
        ?assertEqual([{eapol, Ref, <<N>>} || N <- lists:seq(0, Credit - 1)], indications(Credit)),
        ?assertEqual(1, ?T:await_count(ind_dropped_eapol, 1, 100))
    end).

%% A frame of the station's that waits for a window the firmware holds shut and outlives
%% its connection never reaches the chip: the station's leaving forgets it at the bus,
%% counted `stale`. The access point's message 1, read behind the frame that shuts the
%% window, is the barrier that the window is shut; a scan asked after it reopens is the
%% barrier that everything queued before the scan has left.
a_frame_waiting_past_its_connections_end_never_leaves_test_() ->
    station_test(#{}, fun(Card, Chip) ->
        Ap = bssid(9),
        Ref = make_ref(),
        Chip ! {connect, Ref, bss(Ap), none, none, #{rsn => none, rsnxe => none}},
        ?assertMatch({connect_confirm, Ref, {ok, _}}, indication(?WAIT)),
        ok = erx_bwfm_fake:configure(Card, window, 0),
        ok = erx_bwfm_fake:data(Card, eapol(Ap, <<"message 1">>)),
        ?assertEqual({eapol, Ref, <<"message 1">>}, indication(?WAIT)),
        Chip ! {eapol, Ref, <<"message 2">>},
        Chip ! {disconnect, Ref, auth_leave},
        ?assertEqual(1, ?T:await_count(stale, 1, 100)),
        ok = erx_bwfm_fake:configure(Card, window, 8),
        Scan = make_ref(),
        Chip ! {scan, Scan, #{ssids => []}},
        ?assertEqual({scan_end, Scan, ok}, indication(?WAIT)),
        ?assertEqual([], erx_bwfm_fake:sent(Card))
    end).

%% A flood of 1,000 records while the station returns none of its credit: the credit's
%% 32 reach the station, the rest are dropped and counted, and the scan still ends.
a_flood_passes_within_the_credit_test_() ->
    Air = [record(N, -40 - N rem 50) || N <- lists:seq(1, 1000)],
    station_test(#{air => Air}, fun(_Card, Chip) ->
        Ref = make_ref(),
        Chip ! {scan, Ref, #{ssids => []}},
        ?assertEqual(?ERX_WIFI_IND_CREDIT, length(indications(?ERX_WIFI_IND_CREDIT))),
        ?assertEqual({scan_end, Ref, ok}, indication(?WAIT)),
        ?assertEqual(none, indication(200)),
        ?assertEqual(1000 - ?ERX_WIFI_IND_CREDIT, erx_wifi_counts:count(ind_dropped_scan_result, erx_bwfm:counts()))
    end).

%% The card gone in the middle of a scan ends the chip process, and with it the domain.
gone_in_a_scan_ends_the_chip_process_test_() ->
    station_test(#{air => [record(1, -50)], plan => [{scan_end, gone}]}, fun(_Card, Chip) ->
        MRef = monitor(process, Chip),
        Chip ! {scan, make_ref(), #{ssids => []}},
        ?assertMatch({shutdown, _}, ?T:down(MRef, Chip))
    end).

%% An escan result erx_bwfm_bss refuses is counted by its check's name, `bss_` first.
a_refused_escan_result_is_counted_by_its_check_test_() ->
    station_test(#{air => [record(1, -50), erx_bwfm_bss_tests:record(#{version => 108})]}, fun(_Card, Chip) ->
        Ref = make_ref(),
        Chip ! {scan, Ref, #{ssids => []}},
        ?assertMatch([{scan_result, Ref, _}], indications(1)),
        ?assertEqual({scan_end, Ref, ok}, indication(?WAIT)),
        ?assertEqual(1, erx_wifi_counts:count(bss_version, erx_bwfm:counts()))
    end).

%%% The scan's counts (docs/design-wifi.md, "Performance")

%% The start is two requests, `country` and `up`; a scan the firmware ends is one escan,
%% and one it never ends two, the second the abort; each of N BSSs reported twice is 2N
%% indications; and every kept element binary is its own, not a part of a frame.
the_scan_costs_what_the_design_states_test_() ->
    Air = [record(N, -50) || N <- lists:seq(1, 4)],
    station_test(#{air => Air ++ Air}, fun(Card, Chip) ->
        ?assertEqual([<<"country">>, ?ERX_BWFM_COMMAND_UP], seam_requests(Card)),
        Ref = make_ref(),
        Chip ! {scan, Ref, #{ssids => []}},
        Results = indications(8),
        ?assertEqual({scan_end, Ref, ok}, indication(?WAIT)),
        ?assertEqual(8, length([R || {scan_result, R, _} <- Results, R =:= Ref])),
        ?assertEqual([], [Bssid || {scan_result, _, #{bssid := Bssid, elements := Elements}} <- Results,
                                   binary:referenced_byte_size(Elements) =/= byte_size(Elements)]),
        ?assertEqual(1, length(escans(Card))),
        erx_bwfm_fake:configure(Card, rule, {scan_end, silent}),
        Silent = make_ref(),
        Chip ! {scan, Silent, #{ssids => []}},
        _ = indications(8),
        ahead(?ERX_WIFI_SCAN_MS),
        Chip ! {timeout, make_ref(), deadline},
        ?assertEqual({scan_end, Silent, timeout}, indication(?WAIT)),
        ?assertMatch([_, <<_:48, 2:16/little, _/binary>>, <<_:48, 0:16/little, _/binary>>], escans(Card, 3)),
        ?assertEqual([<<"country">>, ?ERX_BWFM_COMMAND_UP, <<"escan">>, <<"escan">>, <<"escan">>], seam_requests(Card))
    end).

%%% Helpers

%% Test run over a chip process past its conversation with the test as the station: the
%% credit granted at the description and the radio started.
station_test(Firmware, Test) ->
    {timeout, 60, fun() ->
        ?T:capture_log(),
        persistent_term:put(?AHEAD, 0),
        Card = ?T:cyw43455(Firmware),
        Host = ?T:host(Card),
        Chip = chip(self()),
        try
            receive {chip, _Description} -> ok after ?WAIT -> error(no_description) end,
            Chip ! {credit, ?ERX_WIFI_IND_CREDIT},
            Chip ! {start, <<"DE">>},
            ?assertEqual(started, indication(?WAIT)),
            Test(Card, Chip)
        after
            stop_all([Chip, Host])
        end
    end}.

%% The station, the host and the chip process, its description reaching the station.
with_station(Firmware) ->
    ?T:capture_log(),
    persistent_term:put(?AHEAD, 0),
    _ = [?T:stop(Left) || Left <- [whereis(erx_wifi_station)], is_pid(Left)],
    Card = ?T:cyw43455(Firmware),
    Host = ?T:host(Card),
    {ok, Station} = erx_wifi_station:start_link(#{conf => fun() -> {error, enoent} end}),
    unlink(Station),
    Chip = chip(erx_wifi_station),
    described(?WAIT div 20),
    {Card, Host, Chip, Station}.

described(0) -> error(no_description);
described(Tries) ->
    case erx_wifi_station:view(?WAIT) of
        #{chip := none} -> timer:sleep(20), described(Tries - 1);
        #{} -> ok
    end.

chip(Station) ->
    process_flag(trap_exit, true),
    Test = self(),
    {ok, Chip} = erx_bwfm:start_link(#{facet => fun() -> {ok, ?T:facet(Test)} end,
                                       files => fun() -> {ok, ?T:files(70000)} end, pace => {20, 80},
                                       lend => fun() -> undefined end, station => Station,
                                       entropy => fun(6) -> <<1, 2, 3, 4, 5, 6>> end, clock => fun clock/0,
                                       timer => fun(Ms, Message) -> Test ! {armed, Ms, Message}, make_ref() end}),
    Chip.

%% The chip process's clock: the monotonic time, run ahead by what the test adds.
clock() ->
    erlang:monotonic_time(millisecond) + persistent_term:get(?AHEAD, 0).

ahead(Ms) ->
    persistent_term:put(?AHEAD, persistent_term:get(?AHEAD) + Ms).

%% The next indication to the station, or `none` within Ms; log lines, the stand-in
%% facet's notes and the card's interrupt notices are skipped.
indication(Ms) ->
    receive
        {erx_log_debug, _} -> indication(Ms);
        {erx_sdio, _, _} -> indication(Ms);
        {attach, _} -> indication(Ms);
        {armed, _, _} -> indication(Ms);
        {'EXIT', _, _} -> indication(Ms);
        Indication -> Indication
    after Ms -> none
    end.

indications(0) -> [];
indications(N) ->
    case indication(?WAIT) of
        none -> error({indications_missing, N});
        Indication -> [Indication | indications(N - 1)]
    end.

%% The seam's control requests the fake took, by name: those after the conversation's
%% last setting, `roam_off`.
seam_requests(Card) ->
    Names = [Name || {{control, Name}, _} <- erx_bwfm_fake:log(Card)],
    tl(lists:dropwhile(fun(Name) -> Name =/= <<"roam_off">> end, Names)).

%% The escan parameters the fake took, oldest first.
escans(Card) ->
    [Params || {set, <<"escan">>, Params} <- erx_bwfm_fake:log(Card)].

%% The escan parameters once the fake has taken at least N, the abort the chip process
%% sends as it answers `timeout` among them; more than N are returned for the case to see.
escans(Card, N) ->
    escans(Card, N, 100).

escans(Card, _N, 0) -> escans(Card);
escans(Card, N, Tries) ->
    case escans(Card) of
        Taken when length(Taken) >= N -> Taken;
        _Fewer -> timer:sleep(20), escans(Card, N, Tries - 1)
    end.

%% A BSS record of address N and Signal, with elements long enough that the emulator
%% shares them rather than copy them: a vendor element of 200 bytes after the SSID.
record(N, Signal) ->
    erx_bwfm_bss_tests:record(#{bssid => bssid(N), rssi => Signal,
                                elements => <<0, 4, "home", 221, 200, 0:(200 * 8)>>}).

bssid(N) ->
    <<2, 0, 0, 0, N:16>>.

%% An open BSS at Address on channel 6.
bss(Address) ->
    #{bssid => Address, ssid => <<"home">>, signal => -50, noise => -90, channel => 6, beacon => 100,
      capability => 0, rates => <<>>, elements => <<>>, security => open, h2e => false}.

%% An EAPOL frame of Body from Source to wlan0, and from Source to Destination.
eapol(Source, Body) ->
    eapol(?OWN, Source, Body).

eapol(Destination, Source, Body) ->
    <<Destination/binary, Source/binary, ?ERX_WIFI_ETHERTYPE_EAPOL:16, Body/binary>>.

stop_all(Pids) ->
    _ = [?T:stop(Pid) || Pid <- Pids, is_process_alive(Pid)],
    ok.

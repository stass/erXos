%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% erx_wifi_sta's lifecycle (docs/design-wifi.md, "Scanning and the lifecycle", "The
%% country" and "Verification"), as scenarios over the pure step with a scripted time:
%% the radio down until the chip process answers a country, `ctl`'s answers, one scan
%% in flight, the table merged per BSSID and bounded while the scan runs, the backoff,
%% the credit and the verdicts with the names unavailable.
-module(erx_wifi_sta_tests).

-include_lib("eunit/include/eunit.hrl").
-include("generated/erx_abi.hrl").

-define(CC, <<"DE">>).

description() ->
    #{id => 16#4345, rev => 6, firmware => <<"fw">>, clm => <<"clm">>, cap => [<<"sta">>], mfp => true,
      address => {chip, <<2, 0, 0, 0, 0, 1>>}}.

writer(Tag) -> {self(), Tag}.

step(State, Event) -> step(State, Event, 0).
step(State, Event, Now) -> step(State, Event, Now, unavailable).

%% One step as erx_wifi_station takes it: a request for the key holder's names answered
%% at once with Names, its actions in the request's place.
step(State, Event, Now, Names) ->
    {Next, Actions} = erx_wifi_sta:step(State, Event, #{now => Now, ref => make_ref(), random => <<0:256>>}),
    lists:foldl(fun({names, For}, {Current, Done}) ->
                        {Answered, More} = step(Current, {names, For, Names}, Now, Names),
                        {Answered, Done ++ More};
                   (Action, {Current, Done}) ->
                        {Current, Done ++ [Action]}
                end, {Next, []}, Actions).

%% Steps State through Events, ignoring the actions.
steps(State, Events) ->
    lists:foldl(fun(Event, S) -> element(1, step(S, Event)) end, State, Events).

scan_ref(Actions) ->
    [Ref] = [Ref || {chip, {scan, Ref, #{ssids := []}}} <- Actions],
    Ref.

%% A station with the radio up and its first scan in flight, and that scan's reference.
up() ->
    Described = steps(erx_wifi_sta:new(), [{chip, description()}, {ctl, writer(country), {country, ?CC}}]),
    {Up, Actions} = step(Described, started),
    {Up, scan_ref(Actions)}.

rsn() ->
    {rsn, #{akms => [psk], pairwise => [ccmp], group => ccmp, mfpc => false, mfpr => false}}.

bss(Id, Signal) -> bss(Id, Signal, <<>>).
bss(Id, Signal, Elements) ->
    #{bssid => <<Id:48>>, ssid => <<"net">>, signal => Signal, noise => -95, channel => 6, beacon => 100,
      capability => 16#11, rates => <<>>, elements => Elements, security => rsn(), h2e => false}.

table(State) -> [Bss || {Bss, _} <- maps:get(table, erx_wifi_sta:view(State))].

radio(State) -> maps:get(radio, erx_wifi_sta:view(State)).

no_scan_before_a_country_test() ->
    {Described, Granted} = step(erx_wifi_sta:new(), {chip, description()}),
    ?assertEqual([{chip, {credit, 32}}], Granted),
    ?assertEqual({down, no_country}, radio(Described)),
    ?assertEqual({Described, [{reply, writer(s), {error, enxio}}]}, step(Described, {ctl, writer(s), scan})),
    ?assertEqual({Described, []}, step(Described, {deadline, scan})).

a_country_is_answered_when_the_chip_process_answers_test() ->
    Described = steps(erx_wifi_sta:new(), [{chip, description()}]),
    {Starting, Start} = step(Described, {ctl, writer(c), {country, ?CC}}),
    ?assertEqual([{chip, {start, ?CC}}], Start),
    ?assertMatch(#{radio := {down, starting}, country := none}, erx_wifi_sta:view(Starting)),
    ?assertEqual({Starting, [{reply, writer(s), {error, enxio}}]}, step(Starting, {ctl, writer(s), scan})),
    ?assertEqual({Starting, []}, step(Starting, {deadline, scan})),
    ?assertEqual({Starting, [{reply, writer(f), {error, ebusy}}]},
                 step(Starting, {ctl, writer(f), {country, <<"FR">>}})),
    {Up, Started} = step(Starting, started),
    ?assertMatch([{reply, {_, c}, ok}, {chip, {scan, _, #{ssids := []}}}], Started),
    ?assertMatch(#{radio := up, country := ?CC}, erx_wifi_sta:view(Up)),
    ?assertEqual({Up, [{reply, writer(f), {error, ebusy}}]}, step(Up, {ctl, writer(f), {country, <<"FR">>}})).

a_country_written_before_the_chip_is_described_is_handed_once_it_is_test() ->
    {Starting, Waiting} = step(erx_wifi_sta:new(), {ctl, writer(c), {country, ?CC}}),
    ?assertEqual([{timer, chip, ?ERX_WIFI_DESCRIBE_MS}], Waiting),
    ?assertEqual({down, starting}, radio(Starting)),
    {Described, Actions} = step(Starting, {chip, description()}),
    ?assertEqual([{chip, {credit, 32}}, {chip, {start, ?CC}}], Actions),
    ?assertMatch({_, []}, step(Described, {chip, description()})),
    ?assertEqual({Described, []}, step(Described, {deadline, chip})).

%% A chip that does not describe itself within `wifi_describe_ms` refuses the
%% write `etimedout`, a definite answer, since no country reached the chip process, and
%% leaves the radio as it was, so the next `country` starts afresh instead of `ebusy`.
a_country_waits_for_the_chip_within_a_deadline_test() ->
    {Starting, _} = step(erx_wifi_sta:new(), {ctl, writer(c), {country, ?CC}}),
    {Free, Actions} = step(Starting, {deadline, chip}),
    ?assertEqual([{reply, writer(c), {error, etimedout}}], Actions),
    ?assertEqual(erx_wifi_sta:new(), Free),
    ?assertEqual({Free, []}, step(Free, {deadline, chip})),
    ?assertMatch({_, [{timer, chip, _}]}, step(Free, {ctl, writer(d), {country, ?CC}})).

a_refused_country_leaves_the_radio_down_test() ->
    Starting = steps(erx_wifi_sta:new(), [{chip, description()}, {ctl, writer(c), {country, ?CC}}]),
    {Refused, Actions} = step(Starting, {start_refused, -20}),
    ?assertEqual([{log, {start_refused, -20}}, {reply, writer(c), {error, einval}}], Actions),
    ?assertMatch(#{radio := {down, country_refused}, country := none}, erx_wifi_sta:view(Refused)),
    ?assertMatch({_, [{reply, _, {error, enxio}}]}, step(Refused, {ctl, writer(s), scan})),
    ?assertMatch({_, [{chip, {start, <<"FR">>}}]}, step(Refused, {ctl, writer(c), {country, <<"FR">>}})).

%% With no firmware configured the station refuses a country definitely, `enxio` as for
%% `scan` while the radio is down, never `eio`, which a `ctl` writer reads as an outcome
%% not known.
no_firmware_refuses_a_country_test() ->
    Starting = steps(erx_wifi_sta:new(), [{ctl, writer(c), {country, ?CC}}]),
    {None, Actions} = step(Starting, {radio, {down, no_firmware}}),
    ?assertEqual([{reply, writer(c), {error, enxio}}], Actions),
    ?assertEqual({None, [{reply, writer(d), {error, enxio}}]}, step(None, {ctl, writer(d), {country, ?CC}})).

a_second_scan_waits_for_the_one_in_flight_test() ->
    {Up, Ref} = up(),
    {Waiting, []} = step(Up, {ctl, writer(a), scan}),
    {Both, []} = step(Waiting, {ctl, writer(b), scan}),
    {Ended, Actions} = step(Both, {scan_end, Ref, ok}),
    ?assertEqual([], [Scan || {chip, {scan, _, _}} = Scan <- Actions]),
    ?assertEqual(lists:sort([writer(a), writer(b)]), lists:sort([From || {reply, From, ok} <- Actions])),
    {_, Again} = step(Ended, {ctl, writer(c), scan}),
    ?assertMatch([{chip, {scan, _, _}}], Again).

a_scan_end_replaces_the_table_with_what_it_found_test() ->
    {Up, Ref} = up(),
    Found = steps(Up, [{scan_result, Ref, bss(1, -60)}, {scan_result, Ref, bss(2, -50)}]),
    {TimedOut, _} = step(Found, {scan_end, Ref, timeout}),
    ?assertEqual([bss(2, -50), bss(1, -60)], table(TimedOut)),
    {Scanning, Actions} = step(TimedOut, {ctl, writer(s), scan}),
    Next = scan_ref(Actions),
    {Aborted, _} = step(steps(Scanning, [{scan_result, Next, bss(3, -70)}]), {scan_end, Next, aborted}),
    ?assertEqual([bss(3, -70)], table(Aborted)).

a_bss_reported_twice_is_kept_once_as_its_stronger_report_test() ->
    {Up, Ref} = up(),
    %% The table is replaced once a scan, at its end, never at a result: one table/1 call.
    _ = erlang:trace_pattern({erx_wifi_sta, table, 1}, true, [call_count]),
    {Merged, Ended} =
        try
            M = steps(Up, [{scan_result, Ref, bss(1, -70, <<"a">>)}, {scan_result, Ref, bss(1, -50, <<"b">>)},
                           {scan_result, Ref, bss(1, -50, <<"c">>)}, {scan_result, Ref, bss(1, -80, <<"d">>)}]),
            ?assertEqual({call_count, 0}, erlang:trace_info({erx_wifi_sta, table, 1}, call_count)),
            {E, _} = step(M, {scan_end, Ref, ok}),
            ?assertEqual({call_count, 1}, erlang:trace_info({erx_wifi_sta, table, 1}, call_count)),
            {M, E}
        after
            erlang:trace_pattern({erx_wifi_sta, table, 1}, false, [call_count])
        end,
    ?assertEqual([], maps:get(table, erx_wifi_sta:view(Merged))),
    ?assertEqual([bss(1, -50, <<"b">>)], table(Ended)),
    ?assertEqual([], erx_wifi_counts:to_list(maps:get(counts, erx_wifi_sta:view(Ended)))).

a_thousand_bsss_leave_the_strongest_64_test() ->
    {Up, Ref} = up(),
    rand:seed(exsss, {1, 2, 3}),
    Ids = [Id || {_, Id} <- lists:sort([{rand:uniform(), Id} || Id <- lists:seq(1, 1000)])],
    %% The bound holds while the scan runs, so the case reads the scan's working set,
    %% which the view does not show until the end.
    Scanned = lists:foldl(fun(Id, State) ->
                                  {Next, _} = step(State, {scan_result, Ref, bss(Id, -Id)}),
                                  #{scan := #{found := Found}} = Next,
                                  ?assert(map_size(Found) =< 64),
                                  Next
                          end, Up, Ids),
    %% A newcomer as strong as the weakest kept, -64, takes no place.
    {Ended, _} = step(steps(Scanned, [{scan_result, Ref, bss(2000, -64)}]), {scan_end, Ref, ok}),
    ?assertEqual([bss(Id, -Id) || Id <- lists:seq(1, 64)], table(Ended)),
    ?assertEqual([{bss_dropped, 937}], erx_wifi_counts:to_list(maps:get(counts, erx_wifi_sta:view(Ended)))).

the_backoff_doubles_from_1_s_to_60_s_test() ->
    {Up, Ref} = up(),
    {_, _, Intervals} =
        lists:foldl(fun(_, {State, Scan, Acc}) ->
                            {Ended, Ending} = step(State, {scan_end, Scan, ok}),
                            [Ms] = [Ms || {timer, scan, Ms} <- Ending],
                            {Due, Scanning} = step(Ended, {deadline, scan}),
                            {Due, scan_ref(Scanning), [Ms | Acc]}
                    end, {Up, Ref, []}, lists:seq(1, 9)),
    ?assertEqual([1000, 2000, 4000, 8000, 16000, 32000, 60000, 60000, 60000], lists:reverse(Intervals)).

a_deadline_finds_the_scan_in_flight_test() ->
    {Up, _Ref} = up(),
    ?assertEqual({Up, []}, step(Up, {deadline, scan})).

every_result_returns_its_credit_test() ->
    {Up, Ref} = up(),
    {Found, Taken} = step(Up, {scan_result, Ref, bss(1, -60)}),
    ?assertEqual([{chip, {credit, 1}}], Taken),
    {Stale, Late} = step(Found, {scan_result, make_ref(), bss(2, -40)}),
    ?assertEqual([{chip, {credit, 1}}], Late),
    ?assertEqual(Found, Stale),
    ?assertEqual({Found, []}, step(Found, {scan_end, make_ref(), ok})),
    {_, Ending} = step(Found, {scan_end, Ref, ok}),
    ?assertEqual([], [Credit || {chip, {credit, _}} = Credit <- Ending]).

with_the_names_unavailable_every_protected_bss_is_keys_unavailable_test() ->
    {Up, Ref} = up(),
    Protected = [bss(1, -40), (bss(2, -50))#{security := legacy}],
    {Ended, _} = step(steps(Up, [{scan_result, Ref, Bss} || Bss <- Protected]), {scan_end, Ref, ok}),
    ?assertEqual([{Bss, {refused, keys_unavailable}} || Bss <- Protected], maps:get(table, erx_wifi_sta:view(Ended))).

%% The configuration (docs/design-wifi.md, "Configuration, credentials and control").
conf(Lines) -> {ok, iolist_to_binary([[Line, "\n"] || Line <- Lines])}.

blocks(State) -> maps:get(blocks, erx_wifi_sta:view(State)).

refused(State) -> maps:get(conf_refused, erx_wifi_sta:view(State)).

%% No file is the empty configuration: no country, so the radio stays down, and no blocks.
no_file_is_no_country_and_no_blocks_test() ->
    {Read, []} = step(erx_wifi_sta:new(), {conf, start, {error, enoent}}),
    ?assertEqual({down, no_country}, radio(Read)),
    ?assertEqual(#{}, blocks(Read)),
    ?assertEqual(none, refused(Read)).

%% A scan probes for the SSIDs of the blocks with scan_ssid=1 and for no other, so a hidden
%% network answers; with no such block it is passive.
a_scan_probes_for_the_blocks_with_scan_ssid_test() ->
    Conf = conf(["country=DE", "network={", "ssid=\"open\"", "key_mgmt=NONE", "}",
                 "network={", "ssid=\"hidden\"", "key_mgmt=NONE", "scan_ssid=1", "}",
                 "network={", "ssid=\"also\"", "key_mgmt=NONE", "scan_ssid=1", "}"]),
    Described = steps(erx_wifi_sta:new(), [{conf, start, Conf}, {chip, description()}]),
    {_, Actions} = step(Described, started),
    ?assertEqual([#{ssids => [<<"also">>, <<"hidden">>]}], [Spec || {chip, {scan, _, Spec}} <- Actions]),
    {_, Passive} = step(steps(erx_wifi_sta:new(), [{chip, description()}, {ctl, writer(country), {country, ?CC}}]),
                        started),
    ?assertEqual([#{ssids => []}], [Spec || {chip, {scan, _, Spec}} <- Passive]),
    %% A configuration of wifi_networks_max blocks, each with scan_ssid=1, probes for all
    %% of them: the most a scan's Spec names, which the seam's core takes whole.
    Full = conf(["country=DE" | lists:append([["network={", "ssid=\"n" ++ integer_to_list(N) ++ "\"",
                                                "key_mgmt=NONE", "scan_ssid=1", "}"]
                                               || N <- lists:seq(1, ?ERX_WIFI_NETWORKS_MAX)])]),
    {_, FullActions} = step(steps(erx_wifi_sta:new(), [{conf, start, Full}, {chip, description()}]), started),
    [#{ssids := Probed}] = [Spec || {chip, {scan, _, Spec}} <- FullActions],
    ?assertEqual(?ERX_WIFI_NETWORKS_MAX, length(Probed)),
    Mlme = element(3, erx_bwfm_mlme:next({request, {credit, 1}}, 0, erx_bwfm_mlme:new())),
    ?assertMatch({[{request, set, escan, _}, {deadline, _}], done, _},
                 erx_bwfm_mlme:next({request, {scan, make_ref(), #{ssids => Probed}}}, 0, Mlme)).

%% A configured country starts the radio once the chip has described itself, as a country
%% write does, but with no writer and no deadline; it is handed exactly once.
a_configured_country_is_handed_once_the_chip_is_described_test() ->
    {Read, []} = step(erx_wifi_sta:new(), {conf, start, conf(["country=DE", "network={", "ssid=\"home\"", "}"])}),
    ?assertEqual({down, starting}, radio(Read)),
    ?assertMatch(#{<<"home">> := #{priority := 0}}, blocks(Read)),
    {Described, Actions} = step(Read, {chip, description()}),
    ?assertEqual([{chip, {credit, 32}}, {chip, {start, ?CC}}], Actions),
    {Up, UpActions} = step(Described, started),
    ?assertEqual(up, radio(Up)),
    ?assertEqual([], [Reply || {reply, _, _} = Reply <- UpActions]),
    ?assertEqual({Up, []}, step(Up, {chip, description()})),
    %% Read after the description, the start is handed at once.
    {_, Late} = step(steps(erx_wifi_sta:new(), [{chip, description()}]), {conf, start, conf(["country=DE"])}),
    ?assertEqual([{chip, {start, ?CC}}], Late).

%% A refused file keeps the configuration the station had, logs the refusal, shows it and
%% fails the reconfigure; a taken one clears the refusal and is answered ok.
a_refused_file_keeps_the_old_configuration_test() ->
    Good = conf(["network={", "ssid=\"home\"", "}"]),
    {Old, _} = step(erx_wifi_sta:new(), {conf, start, Good}),
    {Asked, [{read_conf, From}]} = step(Old, {ctl, writer(r), reconfigure}),
    {Kept, Refusing} = step(Asked, {conf, From, conf(["network={", "ssid=\"lab\"", "psk=\"x\"", "}"])}),
    ?assertEqual(blocks(Old), blocks(Kept)),
    ?assertEqual({config, 3, secret_in_file}, refused(Kept)),
    ?assertEqual([{log, {conf_refused, {config, 3, secret_in_file}}}, {reply, writer(r), {error, einval}}], Refusing),
    {Unreadable, [_, {reply, _, {error, einval}}]} = step(Kept, {conf, writer(u), {error, eio}}),
    ?assertEqual({read, eio}, refused(Unreadable)),
    ?assertEqual(blocks(Old), blocks(Unreadable)),
    T = writer(t),
    {Taken, [{reply, T, ok}]} = step(Unreadable, {conf, T, {error, enoent}}),
    ?assertEqual({#{}, none}, {blocks(Taken), refused(Taken)}),
    %% Refused at the start, nothing was had: no country, no blocks.
    {Start, [{log, _}]} = step(erx_wifi_sta:new(), {conf, start, conf(["country=de"])}),
    ?assertEqual({#{}, {down, no_country}}, {blocks(Start), radio(Start)}).

%% A changed country read while the radio is up is kept for the next start: nothing is
%% handed to the chip process (F20), and the radio stays up with its country.
a_changed_country_while_up_is_kept_for_the_next_start_test() ->
    {Up, _} = up(),
    {Asked, [{read_conf, From}]} = step(Up, {ctl, writer(r), reconfigure}),
    {Read, Actions} = step(Asked, {conf, From, conf(["country=FR"])}),
    ?assertEqual([{reply, writer(r), ok}], Actions),
    ?assertEqual(up, radio(Read)),
    ?assertEqual(?CC, maps:get(country, erx_wifi_sta:view(Read))).

%% A reconfigure clears the failure memory and wants every known network again.
a_reconfigure_wants_any_and_forgets_test() ->
    {Up, _} = up(),
    Wanting = maps:merge(Up, #{want => none, memory => remembered}),
    {Asked, [{read_conf, From}]} = step(Wanting, {ctl, writer(r), reconfigure}),
    {Read, _} = step(Asked, {conf, From, {error, enoent}}),
    ?assertEqual(any, maps:get(want, erx_wifi_sta:view(Read))),
    ?assertEqual(erx_wifi_memory:new(), maps:get(memory, Read)).

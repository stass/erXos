%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% erx_wifi_station, the process around erx_wifi_sta (docs/design-wifi.md, "The
%% station"): with the test standing in for the chip process, a country written to
%% `ctl` is answered when the chip process answers, the scan's results return their
%% credit, the view shows the table, and the backoff's timer starts the next scan.
-module(erx_wifi_station_tests).

-include_lib("eunit/include/eunit.hrl").
-include("generated/erx_abi.hrl").

%% The first message that matches Pattern, the others left queued.
-define(EXPECT(Pattern), (fun() -> receive (Pattern) = Got -> Got after 5000 -> error({timeout, ??Pattern}) end end)()).

bss() ->
    #{bssid => <<2, 0, 0, 0, 0, 9>>, ssid => <<"net">>, signal => -50, noise => -95, channel => 6,
      beacon => 100, capability => 16#1, rates => <<>>, elements => <<>>, security => open, h2e => false}.

%% The configuration is read to at most wifi_conf_max + 1 bytes, enough for erx_wpa_conf
%% to refuse a larger file as too_large, however large the file is; a shorter file is read
%% whole, a missing one is enoent.
read_conf_reads_at_most_one_byte_past_the_limit_test() ->
    Dir = filename:join(filename:basedir(user_cache, "erx_wifi_station_tests"), integer_to_list(erlang:unique_integer([positive]))),
    ok = filelib:ensure_path(Dir),
    try
        Large = filename:join(Dir, "large"),
        ok = file:write_file(Large, binary:copy(<<"#\n">>, ?ERX_WIFI_CONF_MAX)),
        {ok, Read} = erx_wifi_station:read_conf(Large),
        ?assertEqual(?ERX_WIFI_CONF_MAX + 1, byte_size(Read)),
        ?assertMatch({error, {config, _, too_large}}, erx_wpa_conf:parse(Read)),
        Small = filename:join(Dir, "small"),
        ok = file:write_file(Small, <<"country=DE\n">>),
        ?assertEqual({ok, <<"country=DE\n">>}, erx_wifi_station:read_conf(Small)),
        ?assertEqual({error, enoent}, erx_wifi_station:read_conf(filename:join(Dir, "none")))
    after
        _ = file:del_dir_r(Dir)
    end.

%% The station reads the configuration as it starts and again for each reconfigure,
%% through the reader it was given.
the_station_reads_the_configuration_at_start_and_reconfigure_test() ->
    process_flag(trap_exit, true),
    Test = self(),
    Reader = fun() -> Test ! read, {ok, <<"network={\nssid=\"home\"\n}\n">>} end,
    {ok, Station} = erx_wifi_station:start_link(#{chip => self(), conf => Reader}),
    try
        ?EXPECT(read),
        ?assertMatch(#{blocks := #{<<"home">> := _}}, erx_wifi_station:view(1000)),
        ?assertEqual(ok, erx_wifi_station:ctl(reconfigure)),
        ?EXPECT(read)
    after
        unlink(Station),
        exit(Station, kill)
    end.

the_station_performs_its_steps_test_() ->
    {timeout, 20, fun() ->
        process_flag(trap_exit, true),
        {ok, Station} = erx_wifi_station:start_link(#{chip => self(), conf => fun() -> {error, enoent} end}),
        try
            Station ! {chip, #{id => 16#4345, rev => 6, firmware => <<"fw">>, clm => <<"clm">>, cap => [],
                               mfp => false, address => {chip, <<2, 0, 0, 0, 0, 1>>}}},
            ?EXPECT({credit, 32}),
            Test = self(),
            spawn_link(fun() -> Test ! {answer, erx_wifi_station:ctl({country, <<"DE">>})} end),
            ?EXPECT({start, <<"DE">>}),
            Station ! started,
            {scan, Ref, _} = ?EXPECT({scan, _, #{ssids := []}}),
            ?EXPECT({answer, ok}),
            Station ! {scan_result, Ref, bss()},
            ?EXPECT({credit, 1}),
            Station ! {scan_end, Ref, ok},
            ?assertMatch(#{radio := up, country := <<"DE">>, table := [{#{signal := -50}, _}]},
                         erx_wifi_station:view(1000)),
            ?EXPECT({scan, _, #{ssids := []}})
        after
            gen_server:stop(Station)
        end
    end}.

%% The station draws random bytes only for an EAPOL frame, the one event whose step may
%% answer message 1 with message 2 and its SNonce; the steps of a description, a country
%% and a view call crypto for none.
the_station_draws_a_nonce_only_for_eapol_test_() ->
    {timeout, 20, fun() ->
        process_flag(trap_exit, true),
        {ok, Station} = erx_wifi_station:start_link(#{chip => self(), conf => fun() -> {error, enoent} end}),
        Drawing = {crypto, strong_rand_bytes, 1},
        try
            %% A pattern reaches only a loaded module, and the station no longer loads crypto.
            {module, crypto} = code:ensure_loaded(crypto),
            1 = erlang:trace_pattern(Drawing, true, [global]),
            1 = erlang:trace(Station, true, [call]),
            Station ! {chip, #{id => 16#4345, rev => 6, firmware => <<"fw">>, clm => <<"clm">>, cap => [],
                               mfp => false, address => {chip, <<2, 0, 0, 0, 0, 1>>}}},
            ?EXPECT({credit, 32}),
            _ = erx_wifi_station:view(1000),
            ?assertEqual(0, drawn(Station)),
            Station ! {eapol, make_ref(), <<"frame">>},
            _ = erx_wifi_station:view(1000),
            ?assertEqual(1, drawn(Station))
        after
            erlang:trace_pattern(Drawing, false, [global]),
            gen_server:stop(Station)
        end
    end}.

%% How many times Station has called crypto:strong_rand_bytes/1 since the last count,
%% once every trace message it sent has been delivered.
drawn(Station) ->
    Delivered = erlang:trace_delivered(Station),
    receive {trace_delivered, Station, Delivered} -> ok end,
    drawn(Station, 0).

drawn(Station, N) ->
    receive {trace, Station, call, {crypto, strong_rand_bytes, _}} -> drawn(Station, N + 1)
    after 0 -> N
    end.

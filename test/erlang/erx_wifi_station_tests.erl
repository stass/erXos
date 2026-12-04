%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% erx_wifi_station, the process around erx_wifi_sta (docs/design-wifi.md, "The
%% station"): with the test standing in for the chip process, a country written to
%% `ctl` is answered when the chip process answers, the scan's results return their
%% credit, the view shows the table, and the backoff's timer starts the next scan.
-module(erx_wifi_station_tests).

-include_lib("eunit/include/eunit.hrl").

%% The first message that matches Pattern, the others left queued.
-define(EXPECT(Pattern), (fun() -> receive (Pattern) = Got -> Got after 5000 -> error({timeout, ??Pattern}) end end)()).

bss() ->
    #{bssid => <<2, 0, 0, 0, 0, 9>>, ssid => <<"net">>, signal => -50, noise => -95, channel => 6,
      beacon => 100, capability => 16#1, rates => <<>>, elements => <<>>, security => open, h2e => false}.

the_station_performs_its_steps_test_() ->
    {timeout, 20, fun() ->
        process_flag(trap_exit, true),
        {ok, Station} = erx_wifi_station:start_link(#{chip => self()}),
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

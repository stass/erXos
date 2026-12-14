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
%% The station's address, the access point's, and PSK's AKM suite type.
-define(SPA, <<2, 0, 0, 0, 0, 1>>).
-define(AA, <<2, 0, 0, 0, 0, 9>>).
-define(PSK, 2).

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

%% The station is sensitive from its init on (docs/design-wifi.md, "What diagnostics
%% carry"): process_info/2 reads none of its dictionary, which proc_lib fills for any
%% other process. Its SNonce comes from crypto's strong random bytes unless a test
%% gives it another source.
the_station_is_sensitive_test() ->
    process_flag(trap_exit, true),
    {ok, Station} = erx_wifi_station:start_link(#{chip => self(), conf => fun() -> {error, enoent} end}),
    try
        ?assertEqual({dictionary, []}, process_info(Station, dictionary)),
        ?assertEqual(fun crypto:strong_rand_bytes/1, maps:get(entropy, sys:get_state(Station)))
    after
        gen_server:stop(Station)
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
%% and a view draw none.
the_station_draws_a_nonce_only_for_eapol_test_() ->
    {timeout, 20, fun() ->
        process_flag(trap_exit, true),
        Test = self(),
        Entropy = fun(Size) -> Test ! {drawn, Size}, binary:copy(<<1>>, Size) end,
        {ok, Station} = erx_wifi_station:start_link(#{chip => self(), conf => fun() -> {error, enoent} end,
                                                      entropy => Entropy}),
        try
            Station ! {chip, #{id => 16#4345, rev => 6, firmware => <<"fw">>, clm => <<"clm">>, cap => [],
                               mfp => false, address => {chip, <<2, 0, 0, 0, 0, 1>>}}},
            ?EXPECT({credit, 32}),
            _ = erx_wifi_station:view(1000),
            ?assertEqual([], drawn()),
            Station ! {eapol, make_ref(), <<"frame">>},
            _ = erx_wifi_station:view(1000),
            ?assertEqual([{drawn, 32}], drawn())
        after
            gen_server:stop(Station)
        end
    end}.

%% A configured WPA2 network joins with its key from the key holder (docs/design-wifi.md,
%% "Credentials", "The names"): with the development holder running over a `keys` file
%% that holds the network's PMK, and the station on its default names and requests, the
%% scan's protected BSS is joined with the station's own RSN element, and message 1 of
%% the 4-way handshake is answered by a message 2 whose MIC is under the PTK of that PMK,
%% which only the holder holds.
a_configured_network_joins_with_its_key_from_the_holder_test_() ->
    {timeout, 20, fun() ->
        process_flag(trap_exit, true),
        Ssid = <<"net">>,
        Pmk = binary:copy(<<16#5a>>, ?ERX_WPA_PMK_SIZE),
        {Dir, Path} = keys_file(Ssid, Pmk),
        {ok, Holder} = erx_wifi_keys_dev:start_link(Path),
        Conf = <<"network={\n\tssid=\"net\"\n\tkey_mgmt=WPA-PSK\n}\n">>,
        {ok, Station} = erx_wifi_station:start_link(#{chip => self(), conf => fun() -> {ok, Conf} end,
                                                      entropy => fun(Size) -> binary:copy(<<7>>, Size) end}),
        try
            Station ! {chip, #{id => 16#4345, rev => 6, firmware => <<"fw">>, clm => <<"clm">>, cap => [],
                               mfp => false, address => {chip, ?SPA}}},
            ?EXPECT({credit, 32}),
            Test = self(),
            spawn_link(fun() -> Test ! {answer, erx_wifi_station:ctl({country, <<"DE">>})} end),
            ?EXPECT({start, <<"DE">>}),
            Station ! started,
            {scan, Scan, _} = ?EXPECT({scan, _, #{ssids := []}}),
            Station ! {scan_result, Scan, (bss())#{bssid := ?AA, capability := 16#11, elements := ap_rsn(),
                                                      security := rsn()}},
            Station ! {scan_end, Scan, ok},
            Own = erx_wifi_elements:station_rsn(psk, none),
            {connect, Ref, _Bss, psk, none, #{rsn := Own}} = ?EXPECT({connect, _, #{bssid := ?AA}, _, _, _}),
            Station ! {connect_confirm, Ref, {ok, #{rsn => Own, rsnxe => none}}},
            ANonce = binary:copy(<<3>>, ?ERX_WPA_NONCE_SIZE),
            Station ! {eapol, Ref, message_1(ANonce)},
            {eapol, Ref, Message2} = ?EXPECT({eapol, Ref, _}),
            {ok, #{nonce := SNonce, mic := Mic} = Key} = erx_wpa_key:decode(Message2),
            #{kck := Kck} = erx_wpa_kdf:ptk(?PSK, Pmk, ?AA, ?SPA, ANonce, SNonce),
            ?assert(erx_wpa_kdf:check_mic(?PSK, Kck, erx_wpa_key:mic_input(Key), Mic))
        after
            gen_server:stop(Station),
            gen_server:stop(Holder),
            _ = file:del_dir_r(Dir)
        end
    end}.

%% A holder that does not answer within its deadline, `wifi_holder_call_ms`, gives the station's names
%% `timeout`, which `ctl names` answers `etimedout`, apart from one that is not running,
%% `unavailable`; a join's request reads either as `unavailable` ("Concurrency and
%% ordering").
the_holder_deadline_is_a_timeout_not_unavailable_test_() ->
    {timeout, 20, fun() ->
        Request = erx_wifi_keys:ptk(<<"net">>, psk, ?AA, ?SPA, <<1:256>>, <<2:256>>),
        ?assertEqual(unavailable, erx_wifi_keys:names()),
        ?assertEqual({error, unavailable}, erx_wifi_keys:ask(Request)),
        Silent = spawn(fun() -> receive stop -> ok end end),
        true = register(erx_wifi_keys_dev, Silent),
        try
            ?assertEqual(timeout, erx_wifi_keys:names()),
            ?assertEqual({error, unavailable}, erx_wifi_keys:ask(Request))
        after
            Watch = monitor(process, Silent),
            Silent ! stop,
            receive {'DOWN', Watch, process, Silent, _} -> ok end
        end
    end}.

%% A new directory under the working directory holding the development holder's `keys`
%% file with Ssid's PMK, as the holder's own `set` writes it; the directory and the path.
keys_file(Ssid, Pmk) ->
    {ok, Work} = file:get_cwd(),
    Dir = filename:join(Work, "wifi_keys_" ++ integer_to_list(erlang:unique_integer([positive]))),
    ok = file:make_dir(Dir),
    {ok, Empty} = erx_wpa_holder:loaded(absent),
    {publish, Bytes, _Pending} = erx_wpa_holder:request({wpa_admin, {set, #{ssid => Ssid, pmk => Pmk, sae => none}}}, Empty),
    Path = filename:join(Dir, "keys"),
    ok = file:write_file(Path, Bytes),
    {Dir, Path}.

rsn() ->
    {rsn, #{akms => [psk], pairwise => [ccmp], group => ccmp, mfpc => false, mfpr => false}}.

%% The access point's RSN element: CCMP, one AKM, PSK, no capabilities.
ap_rsn() ->
    <<48, 20, 1:16/little, 0, 16#0f, 16#ac, 4, 1:16/little, 0, 16#0f, 16#ac, 4, 1:16/little,
      0, 16#0f, 16#ac, ?PSK, 0, 0>>.

%% Message 1 of the 4-way handshake for PSK, replay counter 1: no MIC, no key data.
message_1(ANonce) ->
    Info = ?ERX_WPA_KEY_INFO_PAIRWISE bor ?ERX_WPA_KEY_INFO_ACK bor erx_abi_translations:wpa_akm_key_version(?PSK),
    erx_abi_packed:encode(erx_eapol_key,
                          #{version => ?ERX_EAPOL_VERSION, type => ?ERX_EAPOL_TYPE_KEY,
                            body_length => ?ERX_EAPOL_KEY_SIZE - ?ERX_EAPOL_KEY_OFF_DESCRIPTOR,
                            descriptor => ?ERX_EAPOL_KEY_DESCRIPTOR_RSN, key_info => Info, key_length => 16,
                            replay_counter => 1, nonce => ANonce, iv => <<0:128>>, rsc => <<0:64>>,
                            reserved => <<0:64>>, mic => <<0:128>>, data_length => 0}).

%% The draws the station has asked its entropy for since the last look.
drawn() ->
    receive {drawn, _} = Drawn -> [Drawn | drawn()] after 0 -> [] end.

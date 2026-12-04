%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_cmd_ifconfig_wifi_tests).
-moduledoc """
EUnit cases of ifconfig's WiFi parameters (erx_cmd_ifconfig; docs/design-wifi.md,
"Control and inspection", "`ifconfig`"): golden lines of `list scan` for synthetic BSS
records, each line written out from FreeBSD's format strings
(sbin/ifconfig/ifieee80211.c:4024-4054) with its padding counted by hand, a header only
before a first BSS, partial listings, wlan0's country line, `scan` over a stand-in station
(a fun) and `country` for each answer, and whole command lines through the shell
in a session without the tree, which the host's `/svc` is.
""".

-include_lib("eunit/include/eunit.hrl").
-include("generated/erx_abi.hrl").

-define(FAILURE, 1).

%% Spaces, N of them.
sp(N) -> lists:duplicate(N, $\s).

%% A BSS record as /proc's `wifi scan` lists one, every attribute reported by the runtime.
bss(Attrs) ->
    Defaults = #{ssid => <<"lab">>, bssid => <<"02:00:00:00:00:01">>, channel => 6, signal => -45, noise => -95,
                 beacon => 100, capability => 16#0001, rates => [], elements => <<>>, verdict => <<"unknown">>},
    #{kind => wifi_bss, id => maps:get(bssid, maps:merge(Defaults, Attrs)),
      attrs => #{Key => {runtime, {ok, Value}} || Key := Value <- maps:merge(Defaults, Attrs)}, children => []}.

listed(Records) ->
    {Status, Lines} = erx_cmd_ifconfig:list_scan({ok, Records}),
    {Status, iolist_to_binary(Lines)}.

%% "%-32.32s  %-17.17s  %4s %4s   %-7s  %3s %4s\n"
header() ->
    iolist_to_binary(["SSID/MESH ID", sp(22), "BSSID", sp(14), "CHAN RATE", sp(4), "S:N", sp(5), "INT CAPS\n"]).

%% An element: its id, length and body.
ie(Id, Body) -> <<Id, (byte_size(Body)), Body/binary>>.

%% The golden rows
%% ---------------------------------------------------------------------------

a_hidden_ssid_on_2_4_ghz_test() ->
    Rsn = ie(48, <<1:16/little, 16#000fac04:32, 1:16/little, 16#000fac04:32, 1:16/little, 16#000fac02:32>>),
    WmeParam = ie(221, <<16#0050f202:32, 1, 1, 0:16>>),
    Bss = bss(#{ssid => <<>>, rates => [16#82, 16#84, 16#8b, 16#96, 16#24, 16#30, 16#48, 16#6c],
                capability => 16#0411, elements => <<(ie(0, <<>>))/binary, Rsn/binary, (ie(45, <<0:16>>))/binary,
                                                     WmeParam/binary>>}),
    Row = [sp(32), "  02:00:00:00:00:01", sp(4), "6", sp(3), "54M  -45:-95   100 EPs  RSN HTCAP WME\n"],
    ?assertEqual({ok, <<(header())/binary, (iolist_to_binary(Row))/binary>>}, listed([Bss])).

a_32_byte_ssid_on_5_ghz_with_caps_past_their_column_test() ->
    Ssid = <<"abcdefghijklmnopqrstuvwxyz012345">>,
    Bss = bss(#{ssid => Ssid, bssid => <<"02:00:00:00:00:02">>, channel => 149, signal => -60, noise => -92,
                rates => [16#8c, 16#12, 16#98], capability => 16#0c35,
                elements => <<(ie(191, <<0:96>>))/binary, (ie(255, <<35, 0:16>>))/binary,
                              (ie(244, <<16#20>>))/binary>>}),
    Row = [Ssid, "  02:00:00:00:00:02  149   12M  -60:-92   100 EcPS VHTCAP HECAP RSNXE\n"],
    ?assertEqual({ok, <<(header())/binary, (iolist_to_binary(Row))/binary>>}, listed([Bss])).

an_ssid_with_a_control_byte_is_written_whole_in_hex_test() ->
    Bss = bss(#{ssid => <<"ab\ncd">>, bssid => <<"02:00:00:00:00:03">>, channel => 1, signal => -100, noise => -100,
                beacon => 102, capability => 0}),
    Row = ["0x61620a6364", sp(20), "  02:00:00:00:00:03    1    0M -100:-100  102     \n"],
    ?assertEqual({ok, <<(header())/binary, (iolist_to_binary(Row))/binary>>}, listed([Bss])).

a_long_hex_ssid_is_cut_to_its_column_and_vendor_elements_are_named_by_oui_test() ->
    Elements = <<(ie(221, <<16#0050f201:32, 1:16/little>>))/binary,   % WPA
                 (ie(221, <<16#0050f204:32>>))/binary,                % WPS
                 (ie(221, <<16#0050f202:32, 2, 1>>))/binary,          % WME of no named subtype
                 (ie(221, <<16#0050f202:32, 0>>))/binary,             % WME info too short
                 (ie(221, <<0, 16#50, 16#f2>>))/binary,               % too short for an OUI and type
                 (ie(221, <<16#00037f01:32>>))/binary,                % ATH
                 (ie(221, <<16#00037f02:32, 0:64>>))/binary,          % TDMA
                 (ie(221, <<16#00100018:32>>))/binary,                % another vendor's
                 (ie(11, <<0:40>>))/binary,                           % BSSLOAD
                 (ie(255, <<33>>))/binary,                            % SAE's, not named
                 (ie(255, <<>>))/binary,                              % no extension id
                 (ie(255, <<36>>))/binary, (ie(255, <<38>>))/binary,  % HEOPER, MU_EDCA_PARAM_SET
                 (ie(61, <<0:176>>))/binary>>,                        % HTINFO, -v only
    Bss = bss(#{ssid => list_to_binary(lists:seq(0, 19)), signal => -9, noise => -100, rates => [16#82],
                elements => Elements}),
    Row = ["0x000102030405060708090a0b0c0...  02:00:00:00:00:01", sp(4), "6", sp(4),
           "1M   -9:-100  100 E    WPA WPS ATH TDMA BSSLOAD HEOPER MU_EDCA_PARAM_SET\n"],
    ?assertEqual({ok, <<(header())/binary, (iolist_to_binary(Row))/binary>>}, listed([Bss])).

each_capability_letter_in_getcaps_order_test() ->
    Caps = fun(Capability) ->
                   {ok, Lines} = listed([bss(#{capability => Capability})]),
                   [_Header, Row, <<>>] = binary:split(Lines, <<"\n">>, [global]),
                   binary:part(Row, byte_size(Row) - 4, 4)
           end,
    ?assertEqual([<<"EIcC">>, <<"PSBA">>, <<"sRD ">>],
                 [Caps(16#000f), Caps(16#00f0), Caps(16#2c00)]).

a_wps_device_name_is_never_written_test() ->
    %% A WPS element whose Device Name attribute (0x1011) holds an escape sequence: without
    %% -v printwpsie writes the tag alone (ifieee80211.c:3419-3423).
    Name = <<27, "]0;owned", 7>>,
    Wps = ie(221, <<16#0050f204:32, 16#1011:16, (byte_size(Name)):16, Name/binary>>),
    {ok, Lines} = listed([bss(#{elements => Wps})]),
    ?assertEqual({nomatch, nomatch}, {binary:match(Lines, <<27>>), binary:match(Lines, <<"owned">>)}),
    ?assertMatch({_, _}, binary:match(Lines, <<"E    WPS\n">>)).

elements_that_do_not_walk_name_none_test() ->
    Bss = bss(#{elements => <<48, 10, 1, 0>>}),
    {ok, Lines} = listed([Bss]),
    ?assertEqual(nomatch, binary:match(Lines, <<"RSN">>)).

a_bssid_is_written_through_the_field_escape_test() ->
    {ok, Lines} = listed([bss(#{bssid => <<"02:00:00:00:00:0", 27>>})]),
    ?assertEqual(nomatch, binary:match(Lines, <<27>>)).

%% The listing's own status
%% ---------------------------------------------------------------------------

no_results_print_no_header_test() ->
    ?assertEqual({ok, <<>>}, listed([])).

a_partial_listing_or_a_short_record_is_partial_test() ->
    {partial, Lines} = erx_cmd_ifconfig:list_scan({partial, [bss(#{})]}),
    ?assertMatch(<<"SSID/MESH ID", _/binary>>, iolist_to_binary(Lines)),
    Short = maps:update_with(attrs, fun(Attrs) -> Attrs#{ssid := {runtime, {error, scope}}} end, bss(#{})),
    {partial, ShortLines} = erx_cmd_ifconfig:list_scan({ok, [Short]}),
    ?assertEqual(<<>>, iolist_to_binary(ShortLines)),
    ?assertEqual({error, no_facet}, erx_cmd_ifconfig:list_scan({error, no_facet})).

%% wlan0's 802.11 lines
%% ---------------------------------------------------------------------------

the_country_line_while_one_is_set_test() ->
    Wifi = fun(Country) -> {ok, #{kind => wifi, id => wifi, attrs => #{country => {runtime, Country}}}} end,
    ?assertEqual(<<"\tcountry US\n">>, iolist_to_binary(erx_cmd_ifconfig:ieee80211_status(Wifi({ok, <<"US">>})))),
    ?assertEqual(<<>>, iolist_to_binary(erx_cmd_ifconfig:ieee80211_status(Wifi({error, unset})))),
    ?assertEqual(<<>>, iolist_to_binary(erx_cmd_ifconfig:ieee80211_status({error, no_facet}))).

the_802_11_lines_stand_before_the_status_line_test() ->
    Wlan = #{name => <<"wlan0">>, lladdr => <<2, 0, 0, 0, 0, 1>>, mtu => 1500, link => down, config => dhcp,
             addrs => []},
    ?assertEqual(<<"wlan0: flags=8843<UP,BROADCAST,RUNNING,SIMPLEX,MULTICAST> metric 0 mtu 1500\n"
                   "\tether 02:00:00:00:00:01\n\tcountry US\n\tstatus: no carrier\n">>,
                 iolist_to_binary(erx_cmd_ifconfig:interface(Wlan, <<"\tcountry US\n">>))).

%% scan and country over a stub ctl
%% ---------------------------------------------------------------------------

ctx() ->
    #{name => <<"ifconfig">>, cwd => <<"/">>, env => #{}, stdin => null,
      stdout => sink(out), stderr => sink(err), facets => #{net => grant}}.

%% Fun's answer while /proc's `wifi scan` answers one BSS.
with_listing(Fun) ->
    persistent_term:put(erx_inspector_entries, fun([wifi, scan]) -> {ok, [bss(#{})]} end),
    try Fun()
    after persistent_term:erase(erx_inspector_entries)
    end.

%% The status, standard output and standard error of scan/2 over Command, a stand-in for
%% erx_svc_client:command/3 on the tree's `ctl`, and the lines and waits it was given.
scan(Command) ->
    Me = self(),
    Status = with_listing(fun() ->
                                  erx_cmd_ifconfig:scan(fun(Line, Wait) ->
                                                                Me ! {commanded, Line, Wait},
                                                                Command(Wait)
                                                        end, ctx())
                          end),
    {status(Status), shown(out), shown(err), commanded([])}.

%% A station that answers Answer.
answers(Answer) -> fun(_Wait) -> Answer end.

%% A station that never answers, as the command sees it: a finite wait ends in `unknown`,
%% as erx_svc_client:command/3 answers at its deadline (erx_svc_client_tests time that
%% out); a wait without a deadline would never end, so the case fails instead.
never_answers(Wait) when is_integer(Wait) -> unknown;
never_answers(Wait) -> error({waits_forever, Wait}).

commanded(Acc) ->
    receive {commanded, Line, Wait} -> commanded([{Line, Wait} | Acc])
    after 0 -> lists:reverse(Acc)
    end.

a_scan_is_written_and_then_listed_test() ->
    {Status, Out, Err, Commanded} = scan(answers(ok)),
    ?assertEqual({0, <<>>}, {Status, Err}),
    ?assertMatch(<<"SSID/MESH ID", _/binary>>, Out),
    ?assertMatch([{<<"scan\n">>, _}], Commanded).

a_busy_scan_lists_the_last_results_test() ->
    {Status, Out, Err, _} = scan(answers({error, ebusy})),
    ?assertEqual({0, <<>>}, {Status, Err}),
    ?assertMatch(<<"SSID/MESH ID", _/binary>>, Out).

a_radio_down_reports_its_reason_and_lists_nothing_test() ->
    {Status, Out, Err, _} = scan(answers({error, enxio})),
    ?assertEqual({?FAILURE, <<>>}, {Status, Out}),
    ?assertEqual(<<"ifconfig: wlan0: scan: no such device or address\n">>, Err).

%% A read-only grant refuses the write `erofs` before the server (docs/design-app-trees.md).
a_session_that_may_not_write_lists_without_scanning_test() ->
    ?assertMatch({0, <<"SSID/MESH ID", _/binary>>, <<>>, _}, scan(answers({error, erofs}))).

%% The write waits the station's answer bound for a scan, wifi_scan_answer_ms, within
%% the longest any command waits, svc_command_max; a station that never answers is then
%% an outcome unknown.
a_stuck_station_is_an_outcome_unknown_after_the_scan_deadline_test() ->
    {Status, Out, Err, [{<<"scan\n">>, Wait}]} = scan(fun never_answers/1),
    ?assert(is_integer(Wait) andalso Wait >= ?ERX_WIFI_SCAN_ANSWER_MS andalso Wait =< ?ERX_SVC_COMMAND_MAX),
    ?assertEqual({?FAILURE, <<>>, <<"ifconfig: wlan0: scan: outcome unknown\n">>}, {Status, Out, Err}).

a_country_answered_is_quiet_and_each_failure_is_reported_test() ->
    Country = fun(Answer) -> {erx_cmd_ifconfig:country(Answer, ctx()), shown(out), shown(err)} end,
    Failed = {error, {reported, <<"1">>}},
    ?assertEqual({ok, <<>>, <<>>}, Country(ok)),
    ?assertEqual({Failed, <<>>, <<"ifconfig: wlan0: country: file busy\n">>}, Country({error, ebusy})),
    ?assertEqual({Failed, <<>>, <<"ifconfig: wlan0: country: outcome unknown\n">>}, Country(unknown)),
    ?assertEqual({Failed, <<>>, <<"ifconfig: wlan0: country: wifi not running?\n">>}, Country(not_serving)).

a_country_without_the_tree_is_told_so_test() ->
    ?assertEqual({<<"1">>, <<>>, <<"ifconfig: wlan0: country: wifi not running?\n">>},
                 run_line(<<"ifconfig wlan0 country US">>)).

%% Whole command lines through the shell, in a session without the tree
%% ---------------------------------------------------------------------------

run_line(Source) ->
    {Table, []} = erx_shell_namespace:build([{erx_cmd_ifconfig, erx_cmd_ifconfig:module_info(attributes),
                                              erx_cmd_ifconfig:module_info(exports)}]),
    State = erx_shell_runner:state(#{cwd => <<"/">>, fds => #{0 => null, 1 => sink(out), 2 => sink(err)},
                                     table => Table, facets => fun() -> #{net => grant} end}),
    Shell = erx_shell_eval:new(#{}, erx_shell_runner:runner(), State),
    {ok, Done} = erx_shell_eval:run_source(Source, Shell),
    {erx_shell_eval:status(Done), shown(out), shown(err)}.

a_session_without_the_tree_lists_without_scanning_test() ->
    ?assertMatch({<<>>, <<"SSID/MESH ID", _/binary>>, <<>>},
                 with_listing(fun() -> run_line(<<"ifconfig wlan0 scan">>) end)).

list_scan_lists_and_other_parameters_are_usage_errors_test() ->
    {_, Out, _} = with_listing(fun() -> run_line(<<"ifconfig wlan0 list scan">>) end),
    ?assertMatch(<<"SSID/MESH ID", _/binary>>, Out),
    ?assertMatch({_, <<>>, <<"usage: ", _/binary>>}, run_line(<<"ifconfig wlan0 scan now">>)),
    ?assertMatch({_, <<>>, <<"usage: ", _/binary>>}, run_line(<<"ifconfig eth0 scan">>)).

%% Helpers
%% ---------------------------------------------------------------------------

status(ok) -> 0;
status({error, {reported, <<"1">>}}) -> ?FAILURE.

sink(Stream) ->
    Me = self(),
    {tty, fun(Bytes) -> Me ! {Stream, iolist_to_binary(Bytes)}, ok end}.

shown(Stream) -> shown(Stream, []).

shown(Stream, Acc) ->
    receive {Stream, Bytes} -> shown(Stream, [Acc, Bytes])
    after 0 -> iolist_to_binary(Acc)
    end.

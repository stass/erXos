%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% The WiFi domain end to end in hosted mode (docs/design-wifi.md, "Verification", "The
%% fake chip and its air"): the domain's supervisor, erx_wifi_sup, runs the station and
%% the chip process over the fake chip (erx_bwfm_fake) behind the stand-in card; the
%% station reads FreeBSD's wpa_supplicant.conf from a stand-in of the `wifi_etc` tree, a
%% directory the case writes; and the test plays the network domain: its `wlan0` facet,
%% which lends the link to the test as the link's driver. The fake ends a join in the
%% order the Pi 4's firmware did (history commit 6bf17ff). Each case runs the domain from
%% its start: the country from the file, the radio up, a scan, the open join and the
%% port, then what the case is about. A restart of the domain is what the domain service
%% does: the supervisor started again, over a card powered afresh.

-module(erx_wifi_hosted_tests).
-include_lib("eunit/include/eunit.hrl").
-include("generated/erx_abi.hrl").

-export([log/2]).

-define(T, erx_bwfm_tests).
-define(WAIT, 10000).
-define(SSID, <<"p8-home">>).
%% wlan0's address, the fake's `cur_etheraddr`, and the access points'.
-define(OWN, <<2, 0, 0, 0, 0, 1>>).
-define(AP, <<2, 0, 0, 0, 0, 9>>).
-define(AP2, <<2, 0, 0, 0, 0, 10>>).
-define(BROADCAST, <<16#ff:48>>).

%%% Cases

%% The configuration comes from the stand-in `wifi_etc`: the station holds the file's
%% country and its one network, and the chip took the file's country. A file one byte
%% past `wifi_conf_max`, whose first `wifi_conf_max` bytes are a whole configuration of
%% another country, is refused at a `reconfigure` (einval) and changes nothing.
the_configuration_is_read_from_wifi_etc_test_() ->
    domain_test(#{}, fun(#{card := Card, etc := Etc}) ->
        #{country := Country, blocks := Blocks} = erx_wifi_station:view(?WAIT),
        ?assertEqual(<<"DE">>, Country),
        ?assertEqual([?SSID], maps:keys(Blocks)),
        ?assertMatch([<<"DE", _/binary>> | _], countries(Card)),
        Whole = conf(<<"FR">>),
        Past = [Whole, pad(?ERX_WIFI_CONF_MAX - byte_size(Whole)), $\n],
        ok = file:write_file(filename:join(Etc, "wpa_supplicant.conf"), Past),
        ?assertEqual({error, einval}, erx_wifi_station:ctl(reconfigure)),
        #{country := Kept, conf_refused := Refused} = erx_wifi_station:view(?WAIT),
        ?assertEqual(<<"DE">>, Kept),
        ?assertNotEqual(none, Refused)
    end).

%% The country starts the radio and the first scan finds the air's access point, which
%% the station's table holds; a `scan` write once the port is open finds the access point
%% that has come on the air since.
the_country_starts_the_radio_and_a_scan_finds_the_air_test_() ->
    domain_test(#{}, fun(#{card := Card}) ->
        #{radio := Radio, table := Table} = erx_wifi_station:view(?WAIT),
        ?assertEqual(up, Radio),
        ?assertEqual([?AP], [Bssid || {#{bssid := Bssid}, _Verdict} <- Table]),
        ok = erx_bwfm_fake:configure(Card, air, [open(?AP, -50), open(?AP2, -70)]),
        ?assertEqual(ok, erx_wifi_station:ctl(scan)),
        #{table := Scanned} = erx_wifi_station:view(?WAIT),
        ?assertEqual([?AP, ?AP2], lists:sort([Bssid || {#{bssid := Bssid}, _Verdict} <- Scanned]))
    end).

%% The open join: while the fake holds the join's end, the link is down and a frame each
%% way is dropped, the driver's credit returned and the chip's frame counted; once the
%% join ends, the link is up and a frame passes each way. The chip's frame is queued ahead
%% of the join's events, so the link's coming up marks that it was taken.
an_open_join_opens_the_port_to_frames_both_ways_test_() ->
    domain_test(#{join => held}, fun(#{card := Card, ref := Ref}) ->
        ?AP = erx_bwfm_fake:held(Card),
        Chip = whereis(erx_bwfm),
        Chip ! {erx_origin, 3, {erx_ether, Ref, frames, [ipv4(?OWN, ?AP, <<"out, closed">>)]}},
        ?assertEqual({erx_ether, Ref, credit, 1}, from_chip(Ref)),
        ok = erx_bwfm_fake:data(Card, ipv4(?AP, ?OWN, <<"in, closed">>)),
        ok = erx_bwfm_fake:confirm(Card),
        ?assertEqual({erx_ether, Ref, link, up}, from_chip(Ref)),
        ?assertEqual(1, erx_wifi_counts:count(port_closed, erx_bwfm:counts())),
        ?assertMatch(#{joined := #{bss := #{bssid := ?AP}}}, erx_wifi_station:view(?WAIT)),
        Chip ! {erx_origin, 3, {erx_ether, Ref, frames, [ipv4(?OWN, ?AP, <<"out, open">>)]}},
        ?assertEqual({erx_ether, Ref, credit, 1}, from_chip(Ref)),
        ok = erx_bwfm_fake:data(Card, ipv4(?AP, ?OWN, <<"in, open">>)),
        ?assertEqual({erx_ether, Ref, frames, [ipv4(?AP, ?OWN, <<"in, open">>)]}, from_chip(Ref)),
        ?assertEqual([ipv4(?OWN, ?AP, <<"out, open">>)], erx_bwfm_fake:sent(Card))
    end).

%% The air's access point answers a DHCP discover with an offer, which reaches the
%% network domain's driver whole.
a_dhcp_offer_comes_through_the_air_test_() ->
    domain_test(#{}, fun(#{card := Card, ref := Ref}) ->
        ok = erx_bwfm_fake:configure(Card, peer, fun dhcp_server/1),
        whereis(erx_bwfm) ! {erx_origin, 3, {erx_ether, Ref, frames, [dhcp(?OWN, ?BROADCAST, 1, 16#5EED)]}},
        ?assertEqual({erx_ether, Ref, credit, 1}, from_chip(Ref)),
        ?assertEqual({erx_ether, Ref, frames, [dhcp(?AP, ?OWN, 2, 16#5EED)]}, from_chip(Ref))
    end).

%% The access point deauthenticates the station soon after the join: the link goes down,
%% the BSS is held as a short link, and the station joins the network's other access
%% point at once, the link up again.
the_access_points_deauth_ends_the_link_and_the_station_rejoins_test_() ->
    domain_test(#{air => [open(?AP, -50), open(?AP2, -70)]}, fun(#{card := Card, ref := Ref}) ->
        ok = erx_bwfm_fake:deauth(Card, 3),
        ?assertEqual({erx_ether, Ref, link, down}, from_chip(Ref)),
        ?assertEqual({erx_ether, Ref, link, up}, from_chip(Ref)),
        ?assertMatch(#{joined := #{bss := #{bssid := ?AP2}}}, erx_wifi_station:view(?WAIT))
    end).

%% The domain restarted, as the domain service restarts it over a card powered afresh:
%% the station reads the file again, so the country written since is the one the chip
%% takes, and the station joins again with a new link.
a_restarted_domain_reads_the_configuration_again_and_rejoins_test_() ->
    domain_test(#{}, fun(#{sup := Sup, etc := Etc} = Domain) ->
        ok = file:write_file(filename:join(Etc, "wpa_supplicant.conf"), conf(<<"FR">>)),
        Again = restart(Domain, fun() -> ?T:stop(Sup) end),
        ?assertMatch([<<"FR", _/binary>> | _], countries(maps:get(card, Again))),
        ?assertEqual(<<"FR">>, maps:get(country, erx_wifi_station:view(?WAIT))),
        ?assertMatch(#{joined := #{bss := #{bssid := ?AP}}}, erx_wifi_station:view(?WAIT)),
        stop(Again)
    end).

%% An exception in the event path ends the domain: the key holder's stand-in raises once
%% as the station's step of a scan's end asks it for the choice's names, and the
%% supervisor ends the chip process with the station. The domain restarts and joins
%% again, and the reports the crash logged, through the report filter the domain's
%% runtime takes at boot, are summaries of names alone (docs/design-log.md, "Reports
%% carry no term"): no state, last message or term of the station's, not the network's name,
%% not the BSS. The supervisor reports the one child it saw end, then its own end: it
%% restarted nothing.
an_exception_in_the_event_path_restarts_the_domain_without_state_in_its_report_test_() ->
    domain_test(#{}, fun(#{sup := Sup} = Domain) ->
        Reports = logged(whereis(erx_wifi_station), fun() ->
            persistent_term:put({?MODULE, names}, raise),
            Monitor = monitor(process, Sup),
            ok = erx_wifi_station:ctl(scan),
            receive {'DOWN', Monitor, process, Sup, _} -> ok after ?WAIT -> error(no_crash) end
        end),
        Again = restart(Domain, fun() -> ok end),
        ?assertMatch(#{joined := #{bss := #{bssid := ?AP}}}, erx_wifi_station:view(?WAIT)),
        stop(Again),
        ?assertEqual([{supervisor, child_terminated}, {supervisor, shutdown}],
                     [Label || #{msg := {report, #{label := {supervisor, _} = Label}}} <- Reports]),
        ?assertEqual([], [Msg || #{msg := Msg} <- Reports, not summary(Msg)]),
        Printed = iolist_to_binary(io_lib:format("~p", [Reports])),
        ?assertEqual(nomatch, binary:match(Printed, [?SSID, <<"p8">>])),
        ?assertEqual(nomatch, binary:match(Printed, <<"<<2,0,0,0,0,9>>">>))
    end).

%%% The domain and the network domain's stand-in

%% Test run over a domain started from a stand-in `wifi_etc` holding the configuration,
%% the air of Options (one open access point by default), and the test as wlan0's driver
%% once the link is up; the case gets the card, the supervisor and the link's reference.
domain_test(Options, Test) ->
    {timeout, 60, fun() ->
        Etc = etc(),
        process_flag(trap_exit, true),
        Domain = start(Options#{etc => Etc}),
        try
            Test(Domain)
        after
            stop(Domain),
            _ = file:del_dir_r(Etc),
            persistent_term:erase({?MODULE, names})
        end
    end}.

%% A new directory under the working directory, the runner's own for this run.
etc() ->
    {ok, Work} = file:get_cwd(),
    Etc = filename:join(Work, "wifi_etc_" ++ integer_to_list(erlang:unique_integer([positive]))),
    ok = file:make_dir(Etc),
    ok = file:write_file(filename:join(Etc, "wpa_supplicant.conf"), conf(<<"DE">>)),
    Etc.

%% The configuration of Country and the open network.
conf(Country) ->
    <<"country=", Country/binary, "\nnetwork={\n\tssid=\"", ?SSID/binary, "\"\n\tkey_mgmt=NONE\n}\n">>.

%% Comment lines of Bytes bytes in all, at most 64 each, the last an empty line where one byte is left.
pad(0) -> [];
pad(1) -> [$\n];
pad(Bytes) ->
    Line = min(Bytes, 64),
    [$#, binary:copy(<<"x">>, Line - 2), $\n | pad(Bytes - Line)].

%% The storage domain's card and host, the network domain's facet, and the WiFi domain's
%% supervisor, its station and chip process over them; once the link is lent and up.
start(#{etc := Etc} = Options) ->
    ?T:capture_log(),
    _ = [?T:stop(Left) || Left <- [whereis(erx_wifi_sup), whereis(erx_sdio_host)], is_pid(Left)],
    Test = self(),
    Card = ?T:cyw43455(#{air => maps:get(air, Options, [open(?AP, -50)]), join => maps:get(join, Options, played)}),
    Host = ?T:host(Card),
    Net = spawn_link(fun() -> net_facet(Test) end),
    Conf = filename:join(Etc, "wpa_supplicant.conf"),
    {ok, Sup} = erx_wifi_sup:start_link(
                  #{station => #{conf => fun() -> erx_wifi_station:read_conf(Conf) end, names => fun names/0},
                    chip => #{facet => fun() -> {ok, ?T:facet(Test)} end, files => fun() -> {ok, ?T:files(70000)} end,
                              pace => {20, 80}, lend => fun() -> Net end,
                              entropy => fun(6) -> <<1, 2, 3, 4, 5, 6>> end}}),
    Ref = receive {lent, Lent} -> Lent after ?WAIT -> error(not_lent) end,
    {erx_ether, Ref, link, down} = from_chip(Ref),
    Domain = Options#{card => Card, host => Host, net => Net, sup => Sup, ref => Ref},
    case Options of
        #{join := held} -> Domain;
        #{} -> {erx_ether, Ref, link, up} = from_chip(Ref), Domain
    end.

%% The domain ended by End and started again, as the domain service restarts it, over a
%% card powered afresh: the old card and its host stopped.
restart(#{host := Host, net := Net} = Domain, End) ->
    End(),
    ?T:stop(Host),
    unlink(Net),
    exit(Net, kill),
    start(maps:without([join], Domain)).

stop(#{sup := Sup, host := Host, net := Net}) ->
    _ = [?T:stop(Pid) || Pid <- [Sup, Host, Net], is_process_alive(Pid)],
    ok.

%% The key holder's stand-in: `unavailable`, but an exception once where the case
%% planted one.
names() ->
    case persistent_term:get({?MODULE, names}, unavailable) of
        unavailable -> unavailable;
        %% A reason and an argument that hold the network's name and BSS, as a parser's would.
        raise -> persistent_term:erase({?MODULE, names}), error({hosted_fault, ?SSID, ?AP}, [?SSID, ?AP])
    end.

%% Whether a logged message is the report filter's summary: a report of names alone.
summary({report, Report}) when is_map(Report) ->
    [] =:= maps:keys(Report) -- [label, process, name, class, reason, stack]
        andalso is_atom(maps:get(reason, Report, none))
        andalso lists:all(fun({M, F, A}) -> is_atom(M) andalso is_atom(F) andalso is_integer(A);
                             (_Frame) -> false
                          end, maps:get(stack, Report, []));
summary(_Msg) ->
    false.

%% The network domain's wlan0 facet: each offer answered with a new link whose driver is
%% the test, told the link's reference.
net_facet(Test) ->
    receive
        {'$gen_call', From, {offer, _Offer}} ->
            Ref = make_ref(),
            Test ! {lent, Ref},
            gen_server:reply(From, {ok, #{driver => Test, ref => Ref, credit => ?ERX_WIFI_ETHER_CREDIT}}),
            net_facet(Test)
    end.

%% The chip process's next message to wlan0's driver on the link Ref; the log lines, the
%% stand-in facet's notes and the card's notices skipped.
from_chip(Ref) ->
    receive
        {erx_ether, Ref, _, _} = Message -> Message
    after ?WAIT -> error(nothing_from_the_chip)
    end.

%% The values of `country` the fake took, oldest first.
countries(Card) ->
    [Value || {set, <<"country">>, Value} <- erx_bwfm_fake:log(Card)].

%% The OTP reports logged while Run runs, through the report filter as the domain's
%% runtime takes it at boot (docs/design-log.md, "Reports carry no term"), until Crashed's
%% crash report has come, in whichever form the filter left it; the default handler off
%% meanwhile, so EUnit's output shows none. Reports logged by a process whose end Run
%% waits for, as the supervisor's, come before that end, so they are all here.
logged(Crashed, Run) ->
    {ok, #{module := Default} = Shown} = logger:get_handler_config(default),
    ok = logger:remove_handler(default),
    ok = logger:add_primary_filter(erx_report, {fun erx_report:filter/2, []}),
    ok = logger:add_handler(hosted_capture, ?MODULE, #{config => #{to => self()}}),
    try
        Run(),
        receive
            {logged, #{msg := {report, #{label := {proc_lib, crash}}}, meta := #{pid := Crashed}} = Crash} ->
                [Crash | reports()]
        after ?WAIT -> error(no_crash_report)
        end
    after
        ok = logger:remove_handler(hosted_capture),
        ok = logger:remove_primary_filter(erx_report),
        ok = logger:add_handler(default, Default, Shown)
    end.

reports() ->
    receive {logged, Event} -> [Event | reports()] after 0 -> [] end.

%% The capture handler: each event to the test.
log(Event, #{config := #{to := To}}) ->
    To ! {logged, Event},
    ok.

%%% The air

%% An open BSS of the network at Bssid and Signal on channel 36.
open(Bssid, Signal) ->
    erx_bwfm_bss_tests:record(#{bssid => Bssid, rssi => Signal, ssid => ?SSID, capability => 16#0401,
                                elements => <<0, (byte_size(?SSID)), ?SSID/binary>>}).

%% An IPv4 frame from Source to Destination carrying Body.
ipv4(Source, Destination, Body) ->
    <<Destination/binary, Source/binary, ?ERX_WIFI_ETHERTYPE_IPV4:16, Body/binary>>.

%% A BOOTP message of Op (1, a discover; 2, an offer of 192.168.1.50) and Xid in a UDP
%% datagram from port 68 or 67, behind an IPv4 header of its length; only the fields a
%% client and the server here read, the rest zero.
dhcp(Source, Destination, Op, Xid) ->
    {From, To, Offered} = case Op of 1 -> {68, 67, 0}; 2 -> {67, 68, 16#C0A80132} end,
    Bootp = <<Op, 1, 6, 0, Xid:32, 0:64, Offered:32, 0:64, ?OWN/binary, 0:(202 * 8), 99, 130, 83, 99, 255>>,
    Udp = <<From:16, To:16, (8 + byte_size(Bootp)):16, 0:16, Bootp/binary>>,
    ipv4(Source, Destination, <<16#45, 0, (20 + byte_size(Udp)):16, 0:32, 64, 17, 0:16, 0:32, 16#ffffffff:32,
                                Udp/binary>>).

%% The access point's DHCP server: an offer for each discover, to wlan0's address.
dhcp_server(<<_:12/binary, 16#0800:16, 16#45, _:8/binary, 17, _:10/binary, 68:16, 67:16, _:4/binary,
              1, _:3/binary, Xid:32, _/binary>>) ->
    [dhcp(?AP, ?OWN, 2, Xid)];
dhcp_server(_Frame) ->
    [].

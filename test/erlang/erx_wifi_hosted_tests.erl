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
-include("erx_arp_wire.hrl").
-include("erx_dhcp4_wire.hrl").
-include("erx_icmp4_wire.hrl").
-include("erx_ip4_wire.hrl").
-include("erx_udp_wire.hrl").

-behaviour(supervisor).

-export([log/2, init/1]).

-define(T, erx_bwfm_tests).
-define(WAIT, 10000).
-define(SSID, <<"p8-home">>).
%% wlan0's address, the fake's `cur_etheraddr`, and the access points'.
-define(OWN, <<2, 0, 0, 0, 0, 1>>).
-define(AP, <<2, 0, 0, 0, 0, 9>>).
-define(AP2, <<2, 0, 0, 0, 0, 10>>).
-define(AP3, <<2, 0, 0, 0, 0, 11>>).
-define(AP4, <<2, 0, 0, 0, 0, 12>>).
-define(BROADCAST, <<16#ff:48>>).
%% The network behind the air's access points (erx_wifi_air_net): the access point's
%% address, the one lease its DHCP server gives, a DHCP transaction's id, IPv4 broadcast.
-define(HOST, <<192, 168, 1, 1>>).
-define(LEASE, <<192, 168, 1, 50>>).
-define(XID, 16#5EED).
-define(BROADCAST_IP, <<255, 255, 255, 255>>).
-define(IPPROTO_ICMP, 1).
-define(IPPROTO_UDP, 17).
%% A test passphrase, never a real one.
-define(PASSPHRASE, <<"correct horse battery">>).
%% Another test passphrase, an access point's that the key holder does not hold.
-define(OTHER, <<"staple battery horse">>).
%% What the station's mailbox may hold past the chip's credit while it waits on the key
%% holder: the answers to its requests in flight and its timers.
-define(IN_FLIGHT, 4).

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

%% The air's access point answers on its network itself (erx_wifi_air_net), each answer
%% reaching the network domain's driver whole: a DHCP discover is offered the lease and
%% a request for it acknowledged, an ARP request for the access point's address
%% answered, and a ping and a UDP echo come back with what they carried.
the_air_answers_dhcp_arp_ping_and_udp_echo_test_() ->
    Scenario = #{aps => [#{ssid => ?SSID, bssid => ?AP, channel => 36, signal => -50, security => open}],
                 station => ?OWN},
    domain_test(#{scenario => Scenario}, fun(#{ref := Ref}) ->
        Offer = exchange(Ref, dhcp(#{message_type => discover})),
        ?assertMatch({?BROADCAST_IP, {ok, #dhcp4{op = reply, xid = ?XID, yiaddr = ?LEASE,
                                                 options = #{message_type := offer, server_id := ?HOST}}}},
                     dhcp_of(Offer)),
        Ack = exchange(Ref, dhcp(#{message_type => request, requested_ip => ?LEASE, server_id => ?HOST})),
        ?assertMatch({?BROADCAST_IP, {ok, #dhcp4{yiaddr = ?LEASE, options = #{message_type := ack, lease_time := 3600,
                                                                             routers := [?HOST]}}}},
                     dhcp_of(Ack)),
        Request = #arp{hrd = ?ARPHRD_ETHER, op = ?ARPOP_REQUEST, sha = ?OWN, spa = ?LEASE, tha = <<0:48>>, tpa = ?HOST},
        Reply = body_of(?ERX_WIFI_ETHERTYPE_ARP, exchange(Ref, <<?BROADCAST/binary, ?OWN/binary, ?ERX_WIFI_ETHERTYPE_ARP:16,
                            (erx_arp_wire:encode(Request))/binary>>)),
        ?assertMatch({ok, #arp{op = ?ARPOP_REPLY, sha = ?AP, spa = ?HOST, tha = ?OWN, tpa = ?LEASE}, _},
                     erx_arp_wire:decode(Reply)),
        Echo = #icmp4{type = ?ICMP_ECHO, code = 0, msg = {echo, 16#77, 3}},
        ?assertEqual({ok, #icmp4{type = ?ICMP_ECHOREPLY, code = 0, msg = {echo, 16#77, 3}}, <<"ping">>},
                     erx_icmp4_wire:decode(ip_of(?IPPROTO_ICMP, exchange(Ref, ip(?IPPROTO_ICMP, erx_icmp4_wire:encode(Echo, <<"ping">>)))))),
        Datagram = ip(?IPPROTO_UDP, erx_udp_wire:encode(#udp{sport = 5555, dport = 7}, <<"echo">>,
                                                       erx_ip4_wire:pseudo_sum(?LEASE, ?HOST, 0, ?IPPROTO_UDP))),
        Back = ip_of(?IPPROTO_UDP, exchange(Ref, Datagram)),
        ?assertEqual({ok, #udp{sport = 7, dport = 5555}, <<"echo">>},
                     erx_udp_wire:decode(inet, erx_ip4_wire:pseudo_sum(?HOST, ?LEASE, byte_size(Back), ?IPPROTO_UDP), Back))
    end).

%% A WPA2 join over the scripted air: its authenticator plays the access point under the
%% passphrase the key holder holds. The 4-way handshake ends with one message 2 and one
%% message 4, the pairwise key and the GTK are each installed once, and the port opens.
a_wpa2_join_opens_the_port_after_the_4_way_handshake_test_() ->
    domain_test(#{scenario => wpa2(#{retransmit => 1000}), conf => conf(<<"DE">>, <<"WPA-PSK">>)},
                fun(#{card := Card, aps := Air}) ->
        ?assertMatch(#{joined := #{bss := #{bssid := ?AP}}}, erx_wifi_station:view(?WAIT)),
        ?assertEqual([{message_2, ?AP}, {message_4, ?AP}], seen(Air, 2)),
        ?assertEqual(2, length(installs(Card)))
    end).

%% WPA2 with message 4 dropped twice, the chip's confirmation of the first install 600 ms
%% late and the access point sending message 3 again every 400 ms: the retransmission at
%% 400 ms arrives before the chip confirms the install, the one at 800 ms after it. Each is
%% answered with message 4 again, each key is installed once, and the port opens. The
%% installs are counted a retransmission's wait after the last message 4, so an install
%% the last message 3 asked for has reached the chip.
message_4_dropped_is_sent_again_and_each_key_installed_once_test_() ->
    Scenario = wpa2(#{rules => [{drop, message_4, 2}], retransmit => 400,
                      chip => [{{control, <<"wsec_key">>}, {late, 600}}]}),
    domain_test(#{scenario => Scenario, conf => conf(<<"DE">>, <<"WPA-PSK">>)},
                fun(#{card := Card, aps := Air}) ->
        ?assertEqual([{message_2, ?AP}, {message_4, ?AP}, {message_4, ?AP}, {message_4, ?AP}], seen(Air, 4)),
        timer:sleep(400),
        ?assertEqual(2, length(installs(Card))),
        ?assertMatch(#{joined := #{bss := #{bssid := ?AP}}}, erx_wifi_station:view(?WAIT))
    end).

%% WPA2 at four access points of the network, whose passphrase is not the one the key
%% holder holds: each join's message 2 fails the access point's MIC check, so it sends
%% message 1 again until it deauthenticates the station (reason 15), and the join ends
%% `secret`. After the third such join, at the third access point, the network's secret
%% is held: the fourth is `secret_failed`, never joined. `wlankey set` with the access
%% points' passphrase, the holder's `set` and then `ctl names`, forgets the hold, and the
%% fourth is joined at once.
a_wrong_passphrase_is_secret_failed_after_the_third_join_test_() ->
    Scenario = #{aps => [wpa2_ap(Bssid, Signal, ?OTHER) || {Bssid, Signal} <- [{?AP, -50}, {?AP2, -55}, {?AP3, -60}, {?AP4, -65}]],
                 holder => #{?SSID => ?PASSPHRASE}, station => ?OWN},
    domain_test(#{scenario => Scenario, conf => conf(<<"DE">>, <<"WPA-PSK">>), up => false},
                fun(#{ref := Ref, aps := Air}) ->
        ?assertMatch({held, secret_failed, _}, verdict(?AP4, fun({held, secret_failed, _}) -> true; (_) -> false end)),
        ?assertEqual([?AP, ?AP2, ?AP3], lists:uniq([Bssid || {message_2, Bssid} <- erx_wifi_air:seen(Air)])),
        {ok, Pmk} = erx_wpa_secret:pmk(?OTHER, ?SSID),
        ok = gen_server:call(erx_wifi_keys_dev, {wpa_admin, {set, #{ssid => ?SSID, pmk => Pmk, sae => none}}}),
        ok = erx_wifi_station:ctl(names),
        ?assertEqual({erx_ether, Ref, link, up}, from_chip(Ref)),
        ?assertMatch(#{joined := #{bss := #{bssid := ?AP4}}}, erx_wifi_station:view(?WAIT))
    end).

%% Two WPA2 access points of the network, the stronger refusing the station's
%% authentication: the first choice picks it and its join fails, the failure memory
%% holds it, and the second choice joins the weaker, the only one the station saw a
%% handshake with.
the_weaker_twin_is_joined_when_the_stronger_refuses_test_() ->
    Scenario = wpa2(#{aps => [(wpa2_ap(?AP, -50, ?PASSPHRASE))#{refuses => true}, wpa2_ap(?AP2, -70, ?PASSPHRASE)]}),
    domain_test(#{scenario => Scenario, conf => conf(<<"DE">>, <<"WPA-PSK">>)}, fun(#{aps := Air}) ->
        ?assertMatch(#{joined := #{bss := #{bssid := ?AP2}}}, erx_wifi_station:view(?WAIT)),
        ?assertMatch({held, bss, _}, verdict(?AP, fun(_) -> true end)),
        ?assertEqual([{message_2, ?AP2}, {message_4, ?AP2}], seen(Air, 2))
    end).

%% A network the configuration does not name, whose secret only the key holder could
%% know, while the holder is unavailable (the scenario starts none, so the station cannot
%% tell whether it keeps one), and an open impostor of its SSID: the impostor is refused
%% as `keys_unavailable` and no open join follows within 500 ms of `ssid NAME`. The
%% verdict holds before the `ctl` too; the row seed, names read as an empty list, turns
%% it `unknown`, and the window guards `ssid NAME` against a join of the open network.
an_open_impostor_is_refused_while_the_holder_is_unavailable_test_() ->
    Scenario = #{aps => [#{ssid => ?SSID, bssid => ?AP, channel => 36, signal => -50, security => open}], station => ?OWN},
    domain_test(#{scenario => Scenario, conf => <<"country=DE\n">>, up => false}, fun(#{ref := Ref}) ->
        ok = erx_wifi_station:ctl({ssid, ?SSID}),
        ?assertEqual({refused, keys_unavailable}, verdict(?AP, fun(V) -> V =/= none end)),
        ?assertEqual(nothing, receive {erx_ether, Ref, link, up} -> joined after 500 -> nothing end),
        ?assertMatch(#{joined := none}, erx_wifi_station:view(?WAIT))
    end).

%% A WPA3 join over the scripted air: the station's SAE commit and confirm, through the
%% firmware's external authentication, each answered by the access point's, then the
%% 4-way handshake under the exchange's PMK, the pairwise key, the GTK and the IGTK each
%% installed once (indexes 0, 1 and 4), and the port open. PMF is required: the chip's
%% `mfp` is set to required and the station's RSN element offers MFPC and MFPR.
a_wpa3_join_opens_the_port_after_sae_and_the_4_way_handshake_test_() ->
    domain_test(#{scenario => wpa3(#{retransmit => 1000}), conf => conf(<<"DE">>, <<"SAE">>)},
                fun(#{card := Card, aps := Air}) ->
        ?assertMatch(#{joined := #{bss := #{bssid := ?AP}}}, erx_wifi_station:view(?WAIT)),
        ?assertEqual([{commit, ?AP}, {confirm, ?AP}, {message_2, ?AP}, {message_4, ?AP}], seen(Air, 4)),
        ?assertEqual([0, 1, 4], lists:sort([Index || <<Index:32/little, _/binary>> <- installs(Card)])),
        Log = erx_bwfm_fake:log(Card),
        ?assert(lists:member({set, <<"mfp">>, <<?ERX_BWFM_MFP_REQUIRED:32/little>>}, Log)),
        [<<_:18/binary, Caps:16/little>>] = [Rsn || {set, <<"wpaie">>, <<48, 20, Rsn/binary>>} <- Log],
        Pmf = ?ERX_IEEE80211_RSN_CAP_MFPC bor ?ERX_IEEE80211_RSN_CAP_MFPR,
        ?assertEqual(Pmf, Caps band Pmf)
    end).

%% WPA3 at four access points of the network, each an impostor that answers the
%% station's SAE commit and is silent after its confirm: each exchange ends `secret` at
%% its deadline, since the confirm tested a guess of the secret, and after the third, at
%% the third access point, the network's secret is held: the fourth is `secret_failed`,
%% never tried, and each of the three saw one exchange.
a_silent_sae_impostor_is_secret_failed_after_the_third_exchange_test_() ->
    Aps = [(wpa3_ap(Bssid, Signal))#{silent => confirm} || {Bssid, Signal} <- [{?AP, -50}, {?AP2, -55}, {?AP3, -60}, {?AP4, -65}]],
    domain_test(#{scenario => wpa3(#{aps => Aps}), conf => conf(<<"DE">>, <<"SAE">>), up => false},
                fun(#{aps := Air}) ->
        ?assertMatch({held, secret_failed, _},
                     verdict(?AP4, fun({held, secret_failed, _}) -> true; (_) -> false end, 2000)),
        ?assertEqual([?AP, ?AP2, ?AP3], [Bssid || {commit, Bssid} <- erx_wifi_air:seen(Air)])
    end).

%% A block that allows both SAE and PSK, at three transition access points of the
%% network, each an impostor under another passphrase that fails the station's SAE
%% exchange: the station takes SAE at each, since failure never changes admission, and
%% after the third the network's secret is held; no PSK join follows, so no 4-way
%% handshake begins. The scenario is wpa3/1's for its holder and station, with the
%% transition access points in place of its own.
an_sae_impostor_brings_no_psk_join_on_a_block_that_allows_both_test_() ->
    Aps = [transition_ap(Bssid, Signal, <<"not the network's">>) || {Bssid, Signal} <- [{?AP, -50}, {?AP2, -55}, {?AP3, -60}]],
    domain_test(#{scenario => wpa3(#{aps => Aps}), conf => conf(<<"DE">>, <<"SAE WPA-PSK">>), up => false},
                fun(#{aps := Air}) ->
        ?assertMatch({held, secret_failed, _},
                     verdict(?AP, fun({held, secret_failed, _}) -> true; (_) -> false end, 2000)),
        Seen = erx_wifi_air:seen(Air),
        ?assertEqual([?AP, ?AP2, ?AP3], [Bssid || {commit, Bssid} <- Seen]),
        ?assertEqual([], [Kind || {Kind, _Bssid} <- Seen, Kind =/= commit, Kind =/= confirm])
    end).

%% Row 5: a transition access point that disables its transition in message 3, a key
%% holder whose every write is refused (its file replaced by a directory), so its mark stays
%% `pending`, and a PSK-only impostor of the network: the station joins with SAE, the
%% names show the mark `pending`, and the impostor is refused `sae_only` at the next
%% choice. The WiFi domain then restarts, the holder running on as the vault's purpose
%% does outside it ("Where the holder runs"): the station's own marks are gone, and the
%% first choice refuses the impostor `sae_only` by the holder's names alone.
a_transition_disable_mark_refuses_a_psk_impostor_across_a_restart_test_() ->
    Aps = [(transition_ap(?AP, -50, ?PASSPHRASE))#{transition_disable => true}, wpa2_ap(?AP2, -60, ?PASSPHRASE)],
    domain_test(#{scenario => wpa3(#{aps => Aps, store => refused}), conf => conf(<<"DE">>, <<"SAE WPA-PSK">>)},
                fun(#{sup := Sup} = Domain) ->
        ?assertMatch(#{joined := #{bss := #{bssid := ?AP}, akm := sae}}, erx_wifi_station:view(?WAIT)),
        ?assertEqual(pending, mark(fun(Mark) -> Mark =:= pending end)),
        ok = erx_wifi_station:ctl(scan),
        ?assertEqual({refused, sae_only}, verdict(?AP2, fun(Verdict) -> Verdict =:= {refused, sae_only} end)),
        Again = restart_keeping_holder(Domain, fun() -> ?T:stop(Sup) end),
        ?assertEqual({refused, sae_only}, verdict(?AP2, fun(Verdict) -> Verdict =/= none end)),
        stop(Again)
    end).

%% Row 5 with the holder unable to take the mark: a transition access point that
%% disables its transition in message 3, a key holder whose `mark` answers
%% `unavailable`, and a PSK-only impostor of the network. The station joins with SAE,
%% and the impostor is refused `sae_only` at the next choice by the station's own mark
%% alone, the one the join's indication made.
a_transition_disable_mark_the_holder_cannot_take_is_kept_by_the_station_test_() ->
    Aps = [(transition_ap(?AP, -50, ?PASSPHRASE))#{transition_disable => true}, wpa2_ap(?AP2, -60, ?PASSPHRASE)],
    domain_test(#{scenario => wpa3(#{aps => Aps}), conf => conf(<<"DE">>, <<"SAE WPA-PSK">>), mark => unavailable},
                fun(_Domain) ->
        ?assertMatch(#{joined := #{bss := #{bssid := ?AP}, akm := sae}}, erx_wifi_station:view(?WAIT)),
        ok = erx_wifi_station:ctl(scan),
        ?assertEqual({refused, sae_only}, verdict(?AP2, fun(Verdict) -> Verdict =:= {refused, sae_only} end))
    end).

%% WPA3 at one access point that deauthenticates the station 3 s after each port opens:
%% the link goes down, and the BSS is held as a short link, its port open less than
%% `wifi_short_link`.
a_wpa3_link_deauthenticated_3_s_after_the_port_opens_is_held_as_short_test_() ->
    domain_test(#{scenario => wpa3(#{rules => [{deauth, 3000}], retransmit => 1000}), conf => conf(<<"DE">>, <<"SAE">>)},
                fun(#{ref := Ref}) ->
        ?assertEqual({erx_ether, Ref, link, down}, from_chip(Ref)),
        ?assertMatch({held, bss, _}, verdict(?AP, fun({held, _, _}) -> true; (_) -> false end))
    end).

%% Row 9: a flooding chip and a stalled key holder. Each scan plays 1,000 BSSs, the
%% network's WPA3 access point the strongest: the station's table keeps `wifi_bss_max` of
%% them and counts the rest dropped. The firmware holds the join; the holder is suspended
%% as it is played, so the station waits in the holder's call for the SAE commit, and for
%% three quarters of the call's deadline, `wifi_holder_call_ms`, the chip floods the access
%% point's SAE frames, EAPOL-Key frames and events: the station's mailbox stays within the
%% credit and the requests in flight, the chip process counts what it dropped, and once
%% the holder answers the exchange and the 4-way handshake complete at the first attempt.
%% A scan the firmware then never ends is ended by the chip process at `wifi_scan_ms`, and
%% `ctl scan` answers.
a_stalled_holder_under_a_flood_keeps_the_station_bounded_and_joins_test_() ->
    Flood = [#{ssid => <<"flood">>, bssid => <<2, 1, N:32>>, channel => 36, signal => -90, security => open}
             || N <- lists:seq(1, 999)],
    Scenario = wpa3(#{aps => [wpa3_ap(?AP, -50) | Flood], retransmit => 1000}),
    domain_test(#{scenario => Scenario, conf => conf(<<"DE">>, <<"SAE">>), join => held},
                fun(#{card := Card, ref := Ref, holder := Holder, aps := Air}) ->
        ?assertEqual(?AP, erx_bwfm_fake:held(Card)),
        #{table := Table, counts := Counts} = erx_wifi_station:view(?WAIT),
        ?assert(length(Table) =< ?ERX_WIFI_BSS_MAX),
        ?assert(erx_wifi_counts:count(bss_dropped, Counts) > 0),
        ok = sys:suspend(Holder),
        ok = erx_bwfm_fake:confirm(Card),
        Stall = ?ERX_WIFI_HOLDER_CALL_MS * 3 div 4,
        Most = flood(Card, whereis(erx_wifi_station), erlang:monotonic_time(millisecond) + Stall, 0, 0),
        ok = sys:resume(Holder),
        ?assertEqual({erx_ether, Ref, link, up}, from_chip(Ref)),
        ?assertEqual([{commit, ?AP}, {confirm, ?AP}, {message_2, ?AP}, {message_4, ?AP}], seen(Air, 4)),
        ?assert(Most =< ?ERX_WIFI_IND_CREDIT + ?IN_FLIGHT),
        Dropped = [N || {Reason, N} <- erx_wifi_counts:to_list(erx_bwfm:counts()),
                        lists:member(Reason, [ind_dropped_auth_frame, ind_dropped_eapol])],
        ?assert(lists:sum(Dropped) > 0),
        ok = erx_bwfm_fake:configure(Card, rule, {scan_end, silent}),
        Test = self(),
        Started = erlang:monotonic_time(millisecond),
        _ = spawn_link(fun() -> Test ! {scanned, erx_wifi_station:ctl(scan)} end),
        ?assertEqual(ok, receive {scanned, Answer} -> Answer after ?ERX_WIFI_SCAN_ANSWER_MS -> no_answer end),
        ?assert(erlang:monotonic_time(millisecond) - Started >= ?ERX_WIFI_SCAN_MS)
    end).

%% Row 11: joined under WPA2 and under WPA3 with PMF, the stack stopped by its
%% supervisor: the chip process leaves the network, one BWFM_C_DISASSOC of reason 3 to
%% the BSS's address reaching the firmware before the process ends, within
%% `wifi_leave_ms` of the stop (erx_bwfm_leave_tests holds the leave's bounds over an
%% open network).
a_supervisors_stop_leaves_a_protected_network_test_() ->
    [domain_test(#{scenario => Scenario, conf => conf(<<"DE">>, KeyMgmt)}, fun(#{card := Card, sup := Sup}) ->
         ?assertMatch(#{joined := #{bss := #{bssid := ?AP}}}, erx_wifi_station:view(?WAIT)),
         Chip = monitor(process, erx_bwfm),
         Start = erlang:monotonic_time(millisecond),
         exit(Sup, shutdown),
         receive {'DOWN', Chip, process, _, _} -> ok after ?WAIT -> error(not_stopped) end,
         ?assert(erlang:monotonic_time(millisecond) - Start < ?ERX_WIFI_LEAVE_MS),
         ?assertEqual([{3, ?AP}], erx_bwfm_fake:leaves(Card))
     end)
     || {Scenario, KeyMgmt} <- [{wpa2(#{retransmit => 1000}), <<"WPA-PSK">>}, {wpa3(#{retransmit => 1000}), <<"SAE">>}]].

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
        unmarked(Reports)
    end).

%% Row 10: a parser's exception during a WPA2 handshake ends the domain. The key
%% operation's stand-in raises once, as the station's step of message 1 asks for the
%% PTK, with a reason and an argument that hold the network's name, the BSS and the
%% handshake's request, as a parser's would. The domain restarts and joins at its first
%% attempt, and its reports, through the report filter, carry none of it.
a_parsers_exception_during_a_handshake_restarts_the_domain_without_state_in_its_report_test_() ->
    domain_test(#{scenario => wpa2(#{retransmit => 1000}), conf => conf(<<"DE">>, <<"WPA-PSK">>), join => held},
                fun(#{card := Card, sup := Sup} = Domain) ->
        ?assertEqual(?AP, erx_bwfm_fake:held(Card)),
        Reports = logged(whereis(erx_wifi_station), fun() ->
            persistent_term:put({?MODULE, keys}, raise),
            Monitor = monitor(process, Sup),
            ok = erx_bwfm_fake:confirm(Card),
            receive {'DOWN', Monitor, process, Sup, _} -> ok after ?WAIT -> error(no_crash) end
        end),
        Again = restart(Domain, fun() -> ok end),
        ?assertMatch(#{joined := #{bss := #{bssid := ?AP}}}, erx_wifi_station:view(?WAIT)),
        ?assertEqual([{message_2, ?AP}, {message_4, ?AP}], seen(maps:get(aps, Again), 2)),
        stop(Again),
        unmarked(Reports)
    end).

%% The storage domain's grants reach the WiFi domain after its start, as they do when the
%% data partition mounts seconds after the domain starts: the
%% stack's start (erx_wifi_top:start_stack/1) waits in the registry for `wifi_etc` and
%% `wifi_state`, starting nothing before, and once both are installed mounts them, starts
%% the key holder over `/data/wifi/keys` with `wifi_state` served, and the station, which
%% reads the file through the grant, takes its country and joins with no command. A read
%% before the grant answers eio, as a facet entry the registry holds no grant for does
%% (erx_ns), so a start that did not wait would leave the radio down with no country.
%% Each grant not held at once is logged as awaited before the wait begins, so a boot
%% whose storage domain grants neither shows both (docs/design-recovery.md, "WiFi").
a_late_grant_is_waited_for_and_the_station_joins_from_the_file_test_() ->
    {timeout, 60, fun() ->
        Etc = etc(conf(<<"DE">>)),
        process_flag(trap_exit, true),
        registry(fun() ->
            Test = self(),
            ?T:capture_log(),
            {ok, Top} = supervisor:start_link(?MODULE, top),
            Card = ?T:cyw43455(#{air => [open(?AP, -50)], join => played}),
            Host = ?T:host(Card),
            Net = spawn_link(fun() -> net_facet(Test) end),
            Conf = fun() -> through(wifi_etc, fun() -> erx_wifi_station:read_conf(filename:join(Etc, "wpa_supplicant.conf")) end) end,
            Options = #{top => Top, stack => stack(Test, Conf, Net),
                        mount => fun(Source, Point, Rights) -> Test ! {mounted, Source, Point, Rights}, ok end,
                        holder => fun(Path) -> Test ! {holder, Path, erx_facets:find(wifi_state)},
                                               {ok, spawn_link(fun() -> receive never -> ok end end)} end},
            Files = spawn_link(fun() -> receive never -> ok end end),
            ok = logger:add_handler(hosted_capture, ?MODULE, #{config => #{to => Test}}),
            Starter = spawn_link(fun() -> Test ! {started, erx_wifi_top:start_stack(Options)} end),
            try
                ?assertEqual(waiting, receive {started, _} -> started after 300 -> waiting end),
                ?assertEqual([wifi_etc, wifi_state], awaited_grants()),
                ?assertEqual([undefined, undefined], [whereis(Name) || Name <- [erx_wifi_station, erx_bwfm]]),
                erx_facets:install(#{Name => {?ERX_SERVICE_FILES, erx_facets:files({Files, 1}, atom_to_binary(Name), Rights)}
                                     || {Name, Rights} <- [{wifi_etc, ro}, {wifi_state, rw}]}),
                ?assertEqual({started, ok}, receive {started, _} = Started -> Started after ?WAIT -> none end),
                ?assertEqual([{{facet, wifi_etc}, <<"/etc">>, [ro]}, {{facet, wifi_state}, <<"/data/wifi">>, [rw]}],
                             [receive {mounted, S, P, R} -> {S, P, R} after 0 -> none end || _ <- [1, 2]]),
                ?assertMatch({holder, <<"/data/wifi/keys">>, Pid} when is_pid(Pid),
                             receive {holder, _, _} = Holder -> Holder after ?WAIT -> none end),
                Ref = receive {lent, Lent} -> Lent after ?WAIT -> error(not_lent) end,
                {erx_ether, Ref, link, down} = from_chip(Ref),
                {erx_ether, Ref, link, up} = from_chip(Ref),
                ?assertMatch([<<"DE", _/binary>> | _], countries(Card)),
                ?assertMatch(#{country := <<"DE">>, joined := #{bss := #{bssid := ?AP}}}, erx_wifi_station:view(?WAIT))
            after
                _ = logger:remove_handler(hosted_capture),
                _ = [?T:stop(Pid) || Pid <- [Starter, Top, Host, Net, Files], is_process_alive(Pid)],
                _ = file:del_dir_r(Etc)
            end
        end)
    end}.

%%% The domain and the network domain's stand-in

%% Test run over a domain started from a stand-in `wifi_etc` holding the configuration,
%% the air of Options (one open access point by default, or a scripted air's `scenario`
%% with the configuration `conf`), and the test as wlan0's driver once the link is up,
%% or at once with `up => false`;
%% the case gets the card, the supervisor, the link's reference and the scripted air's
%% access points (`aps`).
domain_test(Options, Test) ->
    {timeout, 60, fun() ->
        Etc = etc(maps:get(conf, Options, conf(<<"DE">>))),
        process_flag(trap_exit, true),
        try
            _ = [persistent_term:put({?MODULE, mark}, Answer) || #{mark := Answer} <- [Options]],
            Domain = start(Options#{etc => Etc}),
            try Test(Domain) after stop(Domain) end
        after
            _ = file:del_dir_r(Etc),
            persistent_term:erase({?MODULE, names}),
            persistent_term:erase({?MODULE, keys}),
            persistent_term:erase({?MODULE, mark})
        end
    end}.

%% A new directory under the working directory, the runner's own for this run, holding
%% the configuration Conf.
etc(Conf) ->
    {ok, Work} = file:get_cwd(),
    Etc = filename:join(Work, "wifi_etc_" ++ integer_to_list(erlang:unique_integer([positive]))),
    ok = file:make_dir(Etc),
    ok = file:write_file(filename:join(Etc, "wpa_supplicant.conf"), Conf),
    Etc.

%% The configuration of Country and the open network.
conf(Country) ->
    conf(Country, <<"NONE">>).

%% The configuration of Country and the network under KeyMgmt, its key the holder's.
conf(Country, KeyMgmt) ->
    <<"country=", Country/binary, "\nnetwork={\n\tssid=\"", ?SSID/binary, "\"\n\tkey_mgmt=", KeyMgmt/binary, "\n}\n">>.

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
    Kept = case Options of #{scenario := #{holder := kept}} -> []; #{} -> [whereis(erx_wifi_keys_dev)] end,
    _ = [?T:stop(Left) || Left <- [whereis(erx_wifi_sup), whereis(erx_sdio_host) | Kept], is_pid(Left)],
    Test = self(),
    {Records, Plan, Vars} = case Options of
                                #{scenario := Scenario} ->
                                    {erx_wifi_air:records(Scenario), erx_wifi_air:plan(Scenario), erx_wifi_air:vars(Scenario)};
                                #{} -> {maps:get(air, Options, [open(?AP, -50)]), [], #{}}
                            end,
    Card = ?T:cyw43455(#{air => Records, plan => Plan, vars => Vars, join => maps:get(join, Options, played)}),
    {Air, Holder, Names} = case Options of
                               #{scenario := Played} ->
                                   {erx_wifi_air:start(Card, Played), erx_wifi_air:holder(Played, Etc),
                                    fun erx_wifi_keys:names/0};
                               #{} -> {none, none, fun names/0}
                           end,
    Host = ?T:host(Card),
    Net = spawn_link(fun() -> net_facet(Test) end),
    Conf = filename:join(Etc, "wpa_supplicant.conf"),
    {ok, Sup} = erx_wifi_sup:start_link(stack(Test, fun() -> erx_wifi_station:read_conf(Conf) end, Net, Names)),
    Ref = receive {lent, Lent} -> Lent after ?WAIT -> error(not_lent) end,
    {erx_ether, Ref, link, down} = from_chip(Ref),
    Domain = Options#{card => Card, host => Host, net => Net, sup => Sup, ref => Ref, aps => Air, holder => Holder},
    case Options of
        #{join := held} -> Domain;
        #{up := false} -> Domain;
        #{} -> {erx_ether, Ref, link, up} = from_chip(Ref), Domain
    end.

%% erx_wifi_sup's options: the station reads its configuration with Conf and asks the key
%% holder's stand-in, or the scripted air's holder through Names, its key operations
%% through keys/1 and its `mark` through holder_mark/1; the chip process runs
%% over the test's card and lends wlan0 to Net.
stack(Test, Conf, Net) ->
    stack(Test, Conf, Net, fun names/0).

stack(Test, Conf, Net, Names) ->
    #{station => #{conf => Conf, names => Names, keys => fun keys/1, mark => fun holder_mark/1},
      chip => #{facet => fun() -> {ok, ?T:facet(Test)} end, files => fun() -> {ok, ?T:files(70000)} end,
                pace => {20, 80}, lend => fun() -> Net end,
                entropy => fun(6) -> <<1, 2, 3, 4, 5, 6>> end}}.

%% The domain ended by End and started again, as the domain service restarts it, over a
%% card powered afresh: the old card and its host stopped.
restart(#{host := Host, net := Net} = Domain, End) ->
    End(),
    ?T:stop(Host),
    unlink(Net),
    exit(Net, kill),
    stop_air(Domain),
    start(maps:without([join], Domain)).

%% The domain restarted as restart/2 does, its key holder running on with what it holds
%% in memory, as the release's holder, a purpose of the vault, runs outside the domain.
restart_keeping_holder(#{scenario := Scenario} = Domain, End) ->
    restart(maps:remove(holder, Domain#{scenario := Scenario#{holder := kept}}), End).

stop(#{sup := Sup, host := Host, net := Net} = Domain) ->
    _ = [?T:stop(Pid) || Pid <- [Sup, Host, Net], is_process_alive(Pid)],
    stop_air(Domain).

%% The scripted air's access points and key holder, where the case has them.
stop_air(Domain) ->
    _ = [erx_wifi_air:stop(Air) || #{aps := Air} <- [Domain], is_pid(Air)],
    _ = [?T:stop(Holder) || #{holder := Holder} <- [Domain], is_pid(Holder), is_process_alive(Holder)],
    ok.

%% Runs Case over a registry of facets as erx_facets keeps it before any install, and a
%% stand-in for the connection agent, which answers a changed/1 request once an
%% installation has followed the generation it names; both undone whatever Case does.
registry(Case) ->
    persistent_term:put({erx, facets}, erx_facets:value(0, #{})),
    Agent = spawn(fun connection_agent/0),
    true = register(erx_connections, Agent),
    try Case()
    after
        ?T:stop(Agent),
        persistent_term:erase({erx, facets})
    end.

connection_agent() ->
    receive
        {'$gen_call', From, {changed, Generation}} ->
            spawn(fun() -> changed_after(From, Generation) end),
            connection_agent()
    end.

changed_after(From, Generation) ->
    case erx_facets:generation() > Generation of
        true -> gen:reply(From, ok);
        false -> timer:sleep(5), changed_after(From, Generation)
    end.

%% Read as a path under a facet's mount resolves: eio while the registry holds no grant
%% of Name, as erx_ns answers an entry whose facet is not installed.
through(Name, Read) ->
    case erx_facets:find(Name) of
        Grant when is_pid(Grant) -> Read();
        _None -> {error, eio}
    end.

%% The test's supervisor in the place of erx_wifi_top, which the stack's start starts its
%% children below: one_for_all and intensity 0, as the domain's.
init(top) ->
    {ok, {#{strategy => one_for_all, intensity => 0, period => 1}, []}}.

%% The key holder's stand-in: `unavailable`, but an exception once where the case
%% planted one.
names() ->
    case persistent_term:get({?MODULE, names}, unavailable) of
        unavailable -> unavailable;
        %% A reason and an argument that hold the network's name and BSS, as a parser's would.
        raise -> persistent_term:erase({?MODULE, names}), error({hosted_fault, ?SSID, ?AP}, [?SSID, ?AP])
    end.

%% The key operations: the holder's, but an exception once where the case planted one,
%% its reason and argument holding the network's name, the BSS and the request.
keys(Request) ->
    case persistent_term:get({?MODULE, keys}, pass) of
        pass -> erx_wifi_keys:ask(Request);
        raise -> persistent_term:erase({?MODULE, keys}), error({hosted_fault, ?SSID, ?AP}, [Request])
    end.

%% The holder's `mark`, or the answer a case's `mark` option planted in its place.
holder_mark(Ssid) ->
    case persistent_term:get({?MODULE, mark}, pass) of
        pass -> erx_wifi_keys:mark(Ssid);
        Answer -> Answer
    end.

%% The reports of a crash and the domain's end, as the report filter leaves them: the
%% supervisor's report of the one child it saw end, then of its own end, restarting
%% nothing; every report a summary of names alone (docs/design-log.md, "Reports carry no
%% term"), so neither the network's name nor the BSS appears, in any form ~p prints it:
%% whitespace removed, as ~p breaks a long binary across lines, and as the BSS's text.
unmarked(Reports) ->
    ?assertEqual([{supervisor, child_terminated}, {supervisor, shutdown}],
                 [Label || #{msg := {report, #{label := {supervisor, _} = Label}}} <- Reports]),
    ?assertEqual([], [Msg || #{msg := Msg} <- Reports, not summary(Msg)]),
    Printed = re:replace(io_lib:format("~p", [Reports]), "\\s+", "", [global, {return, binary}]),
    Marks = [?SSID, <<"p8">>, <<"2,0,0,0,0,9">>, <<"02:00:00:00:00:09">>],
    ?assertEqual(nomatch, binary:match(Printed, Marks)).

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

%% The grants the stack's start has logged as awaited, in the order logged.
awaited_grants() ->
    receive
        {logged, #{msg := {"wifi: waiting for the ~ts grant", [Name]}}} -> [Name | awaited_grants()]
    after 0 -> []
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

%% What the air's network leaves unanswered, its answer/2 alone: a request for another
%% address is refused with a NAK and one that chose another server is not answered, nor
%% an ARP for another address, a ping to the broadcast address or another host, a UDP
%% echo from port 7, a fragment, or bytes that are no frame.
the_air_network_answers_only_what_it_serves_test() ->
    Net = erx_wifi_air_net:new(?AP),
    Other = <<192, 168, 1, 2>>,
    [Nak] = erx_wifi_air_net:answer(dhcp(#{message_type => request, requested_ip => <<192, 168, 1, 77>>}), Net),
    ?assertMatch({_, {ok, #dhcp4{yiaddr = <<0:32>>, options = #{message_type := nak}}}}, dhcp_of(Nak)),
    ?assertEqual([], erx_wifi_air_net:answer(dhcp(#{message_type => request, requested_ip => ?LEASE,
                                                    server_id => Other}), Net)),
    Arp = #arp{hrd = ?ARPHRD_ETHER, op = ?ARPOP_REQUEST, sha = ?OWN, spa = ?LEASE, tha = <<0:48>>, tpa = Other},
    ?assertEqual([], erx_wifi_air_net:answer(<<?BROADCAST/binary, ?OWN/binary, ?ERX_WIFI_ETHERTYPE_ARP:16,
                                               (erx_arp_wire:encode(Arp))/binary>>, Net)),
    Ping = iolist_to_binary(erx_icmp4_wire:encode(#icmp4{type = ?ICMP_ECHO, code = 0, msg = {echo, 1, 1}}, <<>>)),
    ?assertEqual([], erx_wifi_air_net:answer(frame(?BROADCAST, ?LEASE, ?BROADCAST_IP, ?IPPROTO_ICMP, Ping), Net)),
    ?assertEqual([], erx_wifi_air_net:answer(frame(?AP, ?LEASE, Other, ?IPPROTO_ICMP, Ping), Net)),
    FromEcho = iolist_to_binary(erx_udp_wire:encode(#udp{sport = 7, dport = 7}, <<"loop">>,
                                                    erx_ip4_wire:pseudo_sum(?LEASE, ?HOST, 0, ?IPPROTO_UDP))),
    ?assertEqual([], erx_wifi_air_net:answer(frame(?AP, ?LEASE, ?HOST, ?IPPROTO_UDP, FromEcho), Net)),
    Fragment = erx_ip4_wire:encode(#ip4{len = 20 + byte_size(Ping), mf = 1, ttl = 64, p = ?IPPROTO_ICMP,
                                        src = ?LEASE, dst = ?HOST}),
    ?assertEqual([], erx_wifi_air_net:answer(<<?AP/binary, ?OWN/binary, ?ERX_WIFI_ETHERTYPE_IPV4:16,
                                               Fragment/binary, Ping/binary>>, Net)),
    ?assertEqual([], erx_wifi_air_net:answer(<<"not a frame">>, Net)).

%% Frame sent as the network domain's driver, its credit back, and the one frame the air
%% answers it with.
exchange(Ref, Frame) ->
    whereis(erx_bwfm) ! {erx_origin, 3, {erx_ether, Ref, frames, [Frame]}},
    {erx_ether, Ref, credit, 1} = receive {erx_ether, Ref, credit, _} = Credit -> Credit after ?WAIT -> error(no_credit) end,
    receive {erx_ether, Ref, frames, [Answer]} -> Answer after ?WAIT -> error(no_answer) end.

%% A DHCP client message of Options and ?XID from wlan0, broadcast from no address. The
%% UDP encoder takes the pseudo-header's sum with its length zero, the decoder with it.
dhcp(Options) ->
    Bytes = erx_dhcp4_wire:encode(#dhcp4{op = request, xid = ?XID, chaddr = ?OWN, options = Options}),
    Udp = iolist_to_binary(erx_udp_wire:encode(#udp{sport = 68, dport = 67}, Bytes,
                                               erx_ip4_wire:pseudo_sum(<<0:32>>, ?BROADCAST_IP, 0, ?IPPROTO_UDP))),
    frame(?BROADCAST, <<0:32>>, ?BROADCAST_IP, ?IPPROTO_UDP, Udp).

%% The IPv4 destination of a frame to wlan0 and the DHCP message it carries.
dhcp_of(Frame) ->
    Packet = body_of(?ERX_WIFI_ETHERTYPE_IPV4, Frame),
    {ok, #ip4{p = ?IPPROTO_UDP, src = ?HOST, dst = To}, Udp} = erx_ip4_wire:decode(Packet),
    {ok, #udp{sport = 67, dport = 68}, Bytes} = erx_udp_wire:decode(inet, erx_ip4_wire:pseudo_sum(?HOST, To, byte_size(Udp), ?IPPROTO_UDP), Udp),
    {To, erx_dhcp4_wire:decode(Bytes)}.

%% A packet of Protocol from the lease to the access point's address.
ip(Protocol, Payload) ->
    frame(?AP, ?LEASE, ?HOST, Protocol, iolist_to_binary(Payload)).

%% The payload of a packet of Protocol from the access point's address to the lease.
ip_of(Protocol, Frame) ->
    Packet = body_of(?ERX_WIFI_ETHERTYPE_IPV4, Frame),
    {ok, #ip4{p = Protocol, src = ?HOST, dst = ?LEASE}, Payload} = erx_ip4_wire:decode(Packet),
    Payload.

%% The body of a frame of Type from the access point to wlan0.
body_of(Type, Frame) ->
    {Header, Body} = split_binary(Frame, 14),
    ?assertEqual(<<?OWN/binary, ?AP/binary, Type:16>>, Header),
    Body.

frame(Destination, From, To, Protocol, Payload) ->
    Header = erx_ip4_wire:encode(#ip4{len = 20 + byte_size(Payload), ttl = 64, p = Protocol, src = From, dst = To}),
    <<Destination/binary, ?OWN/binary, ?ERX_WIFI_ETHERTYPE_IPV4:16, Header/binary, Payload/binary>>.

%% A scenario of one WPA2 access point of the network at ?AP, its passphrase the one the
%% key holder holds, over Over.
wpa2(Over) ->
    maps:merge(#{aps => [wpa2_ap(?AP, -50, ?PASSPHRASE)], holder => #{?SSID => ?PASSPHRASE}, station => ?OWN}, Over).

%% A WPA2 access point of the network at Bssid and Signal under Passphrase.
wpa2_ap(Bssid, Signal, Passphrase) ->
    #{ssid => ?SSID, bssid => Bssid, channel => 36, signal => Signal, security => wpa2, passphrase => Passphrase}.

%% A scenario of one WPA3 access point of the network at ?AP, its passphrase the one the
%% key holder holds, over Over.
wpa3(Over) ->
    maps:merge(#{aps => [wpa3_ap(?AP, -50)], holder => #{?SSID => ?PASSPHRASE}, station => ?OWN}, Over).

%% A WPA3 access point of the network at Bssid and Signal under the holder's passphrase.
wpa3_ap(Bssid, Signal) ->
    #{ssid => ?SSID, bssid => Bssid, channel => 36, signal => Signal, security => wpa3, passphrase => ?PASSPHRASE}.

%% A transition access point of the network, PSK and SAE in one RSN element with PMF
%% capable, at Bssid and Signal under Passphrase.
transition_ap(Bssid, Signal, Passphrase) ->
    #{ssid => ?SSID, bssid => Bssid, channel => 36, signal => Signal, security => transition, passphrase => Passphrase}.

%% The chip flooded until Until, every 100 ms with 20 Authentication frames of the SAE
%% exchange's access point, 20 EAPOL-Key frames to the station, malformed, and 20 events
%% no request asked for; the most messages Station's mailbox held, sampled every 10 ms.
flood(Card, Station, Until, Tick, Most) ->
    case erlang:monotonic_time(millisecond) >= Until of
        true -> Most;
        false ->
            _ = [flood_round(Card) || Tick rem 10 =:= 0],
            {message_queue_len, Length} = process_info(Station, message_queue_len),
            timer:sleep(10),
            flood(Card, Station, Until, Tick + 1, max(Most, Length))
    end.

flood_round(Card) ->
    Eapol = <<?OWN/binary, ?AP/binary, ?ERX_WIFI_ETHERTYPE_EAPOL:16, 2, 3, 0, 4, 0:32>>,
    Twenty = lists:seq(1, 20),
    _ = [ok = erx_bwfm_fake:auth_frame(Card, <<3:16/little, 1:16/little, 0:16>>) || _ <- Twenty],
    _ = [ok = erx_bwfm_fake:data(Card, Eapol) || _ <- Twenty],
    ok = erx_bwfm_fake:events(Card, [#{type => 75, address => ?AP} || _ <- Twenty]).

%% The verdict of the last choice for the BSS at Bssid once Wanted takes it, polled
%% within ?WAIT; the last one seen otherwise.
verdict(Bssid, Wanted) ->
    verdict(Bssid, Wanted, ?WAIT div 20).

verdict(Bssid, Wanted, Tries) ->
    #{table := Table} = erx_wifi_station:view(?WAIT),
    Verdict = case [V || {#{bssid := B}, V} <- Table, B =:= Bssid] of [Found | _] -> Found; [] -> none end,
    case Wanted(Verdict) orelse Tries =:= 0 of
        true -> Verdict;
        false -> timer:sleep(20), verdict(Bssid, Wanted, Tries - 1)
    end.

%% The mark of the network in the station's names once Wanted takes it, polled within
%% ?WAIT; the last one seen otherwise, `none` while the names list no entry.
mark(Wanted) ->
    mark(Wanted, ?WAIT div 20).

mark(Wanted, Tries) ->
    Mark = case erx_wifi_station:view(?WAIT) of
               #{names := {ok, #{?SSID := #{mark := Found}}}} -> Found;
               #{} -> none
           end,
    case Wanted(Mark) orelse Tries =:= 0 of
        true -> Mark;
        false -> timer:sleep(20), mark(Wanted, Tries - 1)
    end.

%% The station's SAE and EAPOL-Key frames the air has seen once it has seen Count of them.
seen(Air, Count) ->
    seen(Air, Count, 100).

seen(Air, Count, Tries) ->
    case erx_wifi_air:seen(Air) of
        Seen when length(Seen) >= Count; Tries =:= 0 -> Seen;
        _Fewer -> timer:sleep(20), seen(Air, Count, Tries - 1)
    end.

%% The keys the chip took, one `wsec_key` each, oldest first.
installs(Card) ->
    [Value || {set, <<"wsec_key">>, Value} <- erx_bwfm_fake:log(Card)].

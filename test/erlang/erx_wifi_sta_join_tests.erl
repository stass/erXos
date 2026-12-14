%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% erx_wifi_sta's join branch (docs/design-wifi.md, "Scanning and the lifecycle",
%% "Joining" and "Failure memory"), over the pure step with a scripted time: a scan's
%% choice joins its pick, the port opens at an open network's confirmation, every end
%% closes it, goes to the memory and scans; the recovery ladder of a failing BSS (an
%% immediate scan, a hold of 10 s doubling, the backoff), each rung with the fault that
%% drives it; and every event in every state of the lifecycle, and a seeded walk over
%% them, against the lifecycle's invariants.
-module(erx_wifi_sta_join_tests).

-include_lib("eunit/include/eunit.hrl").
-include("generated/erx_abi.hrl").

-define(HOME, <<"home">>).
-define(CONF, <<"country=DE\nnetwork={\n\tssid=\"home\"\n\tkey_mgmt=NONE\n}\n">>).

description() ->
    #{id => 16#4345, rev => 6, firmware => <<"fw">>, clm => <<"clm">>, cap => [<<"sta">>], mfp => true,
      address => {chip, <<2, 0, 0, 0, 0, 1>>}}.

writer(Tag) -> {self(), Tag}.

bss(Id, Signal) -> bss(Id, Signal, ?HOME).
bss(Id, Signal, Ssid) ->
    #{bssid => <<Id:48>>, ssid => Ssid, signal => Signal, noise => -95, channel => 6, beacon => 100,
      capability => 16#01, rates => <<>>, elements => <<>>, security => open, h2e => false}.

%% One step as erx_wifi_station takes it: a request for the key holder's names answered
%% at once with Names, its actions in the request's place, and a `mark` answered at once
%% with Marked, its actions after the request's.
step(State, Event, Now) -> step(State, Event, Now, unavailable).
step(State, Event, Now, Names) -> step(State, Event, Now, Names, unavailable).
step(State, Event, Now, Names, Marked) ->
    {Next, Actions} = erx_wifi_sta:step(State, Event, #{now => Now, ref => make_ref(), random => <<0:256>>}),
    lists:foldl(fun({names, For}, {Current, Done}) ->
                        {Answered, More} = step(Current, {names, For, Names}, Now, Names, Marked),
                        {Answered, Done ++ More};
                   ({mark, Ssid} = Ask, {Current, Done}) ->
                        {Answered, More} = step(Current, {marked, Ssid, Marked}, Now, Names, Marked),
                        {Answered, Done ++ [Ask | More]};
                   (Action, {Current, Done}) ->
                        {Current, Done ++ [Action]}
                end, {Next, []}, Actions).

scans(Actions) -> [Ref || {chip, {scan, Ref, _}} <- Actions].
connects(Actions) -> [{Ref, Bssid} || {chip, {connect, Ref, #{bssid := Bssid}, none, _, _}} <- Actions].
view(State, Key) -> maps:get(Key, erx_wifi_sta:view(State)).
verdict(State, Id) -> hd([Verdict || {#{bssid := <<I:48>>}, Verdict} <- view(State, table), I =:= Id]).

%% A station configured with Conf, its radio up at time 0 and its first scan in flight.
up(Conf) ->
    {Read, []} = step(erx_wifi_sta:new(), {conf, start, {ok, Conf}}, 0),
    {Described, _} = step(Read, {chip, description()}, 0),
    {Up, Actions} = step(Described, started, 0),
    {Up, hd(scans(Actions))}.

%% The scan Ref ending at Now with Bsss found.
scanned(State, Ref, Bsss, Now) -> scanned(State, Ref, Bsss, Now, unavailable).
scanned(State, Ref, Bsss, Now, Names) -> scanned(State, Ref, Bsss, Now, Names, unavailable).
scanned(State, Ref, Bsss, Now, Names, Marked) ->
    Found = lists:foldl(fun(Bss, S) -> element(1, step(S, {scan_result, Ref, Bss}, Now)) end, State, Bsss),
    step(Found, {scan_end, Ref, ok}, Now, Names, Marked).

%% A station joined to BSS 1 of `home` at time 0, its port open, and the join's reference.
open() ->
    {Up, Scan} = up(?CONF),
    {Joining, Actions} = scanned(Up, Scan, [bss(1, -50)], 0),
    [{Join, <<1:48>>}] = connects(Actions),
    {Open, Opened} = step(Joining, {connect_confirm, Join, {ok, not_requested}}, 0),
    ?assertEqual([{chip, {port, Join, open}}], Opened),
    {Open, Join}.

%% ---- Scenarios ----

an_open_block_in_range_is_joined_and_its_port_opened_test() ->
    {Up, Scan} = up(?CONF),
    {Joining, Actions} = scanned(Up, Scan, [bss(1, -50)], 0),
    [{Join, <<1:48>>}] = connects(Actions),
    ?assert(lists:member({timer, join, ?ERX_WIFI_CONNECT_MS}, Actions)),
    ?assertEqual(joining, view(Joining, join)),
    {Open, _} = step(Joining, {connect_confirm, Join, {ok, not_requested}}, 0),
    ?assertEqual(open, view(Open, join)),
    ?assertMatch(#{bss := #{bssid := <<1:48>>}, akm := none}, view(Open, joined)).

leave_closes_the_port_and_rejoins_nothing_test() ->
    {Open, Join} = open(),
    {Left, Actions} = step(Open, {ctl, writer(l), leave}, 100),
    ?assertMatch([{reply, _, ok}, {chip, {port, Join, closed}}, {chip, {disconnect, Join, auth_leave}}], Actions),
    {Scanning, Scan} = step(Left, {ctl, writer(s), scan}, 150),
    {Ended, More} = scanned(Scanning, hd(scans(Scan)), [bss(1, -50)], 200),
    ?assertEqual([], connects(More)),
    ?assertEqual([], [T || {timer, scan, _} = T <- More]),
    ?assertEqual({none, left}, view(Ended, last_end)).

an_ap_deauth_after_a_long_link_rejoins_at_once_test() ->
    {Open, Join} = open(),
    Later = ?ERX_WIFI_SHORT_LINK_MS + 1,
    {Ended, Actions} = step(Open, {disconnected, Join, ap, 3}, Later),
    ?assertMatch([{chip, {port, Join, closed}}, {chip, {scan, _, _}}], Actions),
    ?assertEqual({none, {disconnected, ap, 3}}, view(Ended, last_end)),
    {_, More} = scanned(Ended, hd(scans(Actions)), [bss(1, -50)], Later),
    ?assertMatch([{_, <<1:48>>}], connects(More)).

%% A port that stayed open `wifi_short_link` forgets its BSS's records: the next
%% failure holds it 10 s again, not 20 s.
a_long_link_forgets_the_bss_records_test() ->
    {Open, Join} = open(),
    {Ended, Actions} = step(Open, {disconnected, Join, ap, 3}, 1000),
    {Held, _} = scanned(Ended, hd(scans(Actions)), [bss(1, -50)], 1000),
    {Due, Scanning} = step(Held, {deadline, scan}, 11_000),
    {Joining, Joins} = scanned(Due, hd(scans(Scanning)), [bss(1, -50)], 11_000),
    [{Join2, _}] = connects(Joins),
    {Reopened, _} = step(Joining, {connect_confirm, Join2, {ok, not_requested}}, 11_000),
    Long = 11_000 + ?ERX_WIFI_SHORT_LINK_MS,
    {Again, Ending} = step(Reopened, {disconnected, Join2, ap, 3}, Long),
    {Joining3, Joins3} = scanned(Again, hd(scans(Ending)), [bss(1, -50)], Long),
    [{Join3, _}] = connects(Joins3),
    {Refused, Refusing} = step(Joining3, {connect_confirm, Join3, {failed, 1}}, Long),
    {Held3, _} = scanned(Refused, hd(scans(Refusing)), [bss(1, -50)], Long),
    ?assertEqual({held, bss, Long + 10_000}, verdict(Held3, 1)).

an_ap_deauth_within_the_short_link_holds_the_bss_10_s_test() ->
    {Open, Join} = open(),
    {Ended, Actions} = step(Open, {disconnected, Join, ap, 3}, 1000),
    ?assertEqual({bss, {disconnected, ap, 3}}, view(Ended, last_end)),
    {Held, More} = scanned(Ended, hd(scans(Actions)), [bss(1, -50)], 1000),
    ?assertEqual([], connects(More)),
    ?assertEqual({held, bss, 11_000}, verdict(Held, 1)),
    ?assert(lists:member({timer, scan, ?ERX_WIFI_SCAN_MIN}, More)),
    {Again, Scanning} = step(Held, {deadline, scan}, 11_000),
    {_, Joined} = scanned(Again, hd(scans(Scanning)), [bss(1, -50)], 11_000),
    ?assertMatch([{_, <<1:48>>}], connects(Joined)).

the_weaker_bss_is_joined_when_the_stronger_refuses_test() ->
    {Up, Scan} = up(?CONF),
    Both = [bss(1, -50), bss(2, -70)],
    {Joining, Actions} = scanned(Up, Scan, Both, 0),
    [{Join, <<1:48>>}] = connects(Actions),
    {Refused, Ending} = step(Joining, {connect_confirm, Join, {failed, 1}}, 10),
    ?assertMatch([{chip, {disconnect, Join, unspecified}}, {chip, {scan, _, _}}], Ending),
    {_, More} = scanned(Refused, hd(scans(Ending)), Both, 20),
    ?assertMatch([{_, <<2:48>>}], connects(More)).

a_scan_during_a_join_is_ebusy_and_none_is_sent_test() ->
    {Up, Scan} = up(?CONF),
    {Joining, _} = scanned(Up, Scan, [bss(1, -50)], 0),
    ?assertEqual({Joining, [{reply, writer(s), {error, ebusy}}]}, step(Joining, {ctl, writer(s), scan}, 10)),
    ?assertEqual({Joining, []}, step(Joining, {deadline, scan}, ?ERX_WIFI_SCAN_MIN)).

the_connect_deadline_ends_the_join_and_holds_the_bss_test() ->
    {Up, Scan} = up(?CONF),
    {Joining, Actions} = scanned(Up, Scan, [bss(1, -50)], 0),
    [{Join, _}] = connects(Actions),
    ?assertEqual({Joining, []}, step(Joining, {deadline, join}, ?ERX_WIFI_CONNECT_MS - 1)),
    {Ended, Ending} = step(Joining, {deadline, join}, ?ERX_WIFI_CONNECT_MS),
    ?assertMatch([{chip, {disconnect, Join, unspecified}}, {chip, {scan, _, _}}], Ending),
    ?assertEqual({bss, {deadline, joining}}, view(Ended, last_end)),
    {Held, _} = scanned(Ended, hd(scans(Ending)), [bss(1, -50)], ?ERX_WIFI_CONNECT_MS),
    ?assertEqual({held, bss, ?ERX_WIFI_CONNECT_MS + 10_000}, verdict(Held, 1)).

%% The recovery ladder of a BSS that always refuses: every end scans at once; the hold
%% doubles from 10 s, so the attempts are paced and never stop; with nothing admitted
%% the next scan is the backoff's or the hold's end, whichever is sooner.
a_bss_that_keeps_refusing_is_tried_at_each_hold_end_test() ->
    {Up, Scan} = up(?CONF),
    Holds = lists:foldl(fun(_, {State, Ref, Now, Seen}) ->
                                {Joining, Actions} = scanned(State, Ref, [bss(1, -50)], Now),
                                [{Join, _}] = connects(Actions),
                                {Ended, Ending} = step(Joining, {connect_confirm, Join, {failed, 1}}, Now),
                                {Held, Timers} = scanned(Ended, hd(scans(Ending)), [bss(1, -50)], Now),
                                {held, bss, Until} = verdict(Held, 1),
                                [Ms] = [Ms || {timer, scan, Ms} <- Timers],
                                ?assert(Ms =< Until - Now),
                                {Due, Scanning} = step(Held, {deadline, scan}, Until),
                                {Due, hd(scans(Scanning)), Until, [Until - Now | Seen]}
                        end, {Up, Scan, 0, []}, lists:seq(1, 7)),
    ?assertEqual([10_000, 20_000, 40_000, 80_000, 160_000, 300_000, 300_000], lists:reverse(element(4, Holds))).

%% While the only BSS is held, the backoff doubles from 1 s, and the next scan comes at
%% the hold's end once that is sooner than the backoff.
the_next_scan_comes_at_the_hold_end_when_sooner_test() ->
    {Up, Scan} = up(?CONF),
    {Joining, Actions} = scanned(Up, Scan, [bss(1, -50)], 0),
    [{Join, _}] = connects(Actions),
    {Ended, Ending} = step(Joining, {connect_confirm, Join, {failed, 1}}, 0),
    Timers = lists:foldl(fun(Now, {State, Ref, Seen}) ->
                                 {Held, Chosen} = scanned(State, Ref, [bss(1, -50)], Now),
                                 [Ms] = [Ms || {timer, scan, Ms} <- Chosen],
                                 {Due, Scanning} = step(Held, {deadline, scan}, Now + Ms),
                                 {Due, hd(scans(Scanning)), [Ms | Seen]}
                         end, {Ended, hd(scans(Ending)), []}, [0, 1000, 3000, 7000]),
    ?assertEqual([1000, 2000, 4000, 3000], lists:reverse(element(3, Timers))).

%% An open BSS of an SSID no block names is `keys_unavailable` while the names are, and
%% `unknown` once the names list no secret for it; either way it is joined only once a
%% statement, `ssid_open`, names it ("Choosing a network").
an_open_bss_is_joined_only_on_a_statement_test() ->
    {Up, Scan} = up(<<"country=DE\n">>),
    Stranger = bss(1, -50, <<"cafe">>),
    {Unavailable, None} = scanned(Up, Scan, [Stranger], 0),
    ?assertEqual([], connects(None)),
    ?assertEqual({refused, keys_unavailable}, verdict(Unavailable, 1)),
    {Listed, Scanning} = step(Unavailable, {ctl, writer(n), names}, 10, {ok, #{}}),
    ?assertEqual({reply, writer(n), ok}, hd(Scanning)),
    {Unknown, Nothing} = scanned(Listed, hd(scans(Scanning)), [Stranger], 20, {ok, #{}}),
    ?assertEqual([], connects(Nothing)),
    ?assertEqual(unknown, verdict(Unknown, 1)),
    {Stated, Stating} = step(Unknown, {ctl, writer(o), {ssid_open, <<"cafe">>}}, 30),
    ?assertEqual({reply, writer(o), ok}, hd(Stating)),
    {_, Joined} = scanned(Stated, hd(scans(Stating)), [Stranger], 40),
    ?assertMatch([{_, <<1:48>>}], connects(Joined)).

%% ---- Probes: the SSIDs a scan sends on the air ----

%% The SSIDs each scan of Actions probes for, [] for a passive one.
probes(Actions) -> [Ssids || {chip, {scan, _, #{ssids := Ssids}}} <- Actions].

%% A hidden network's beacon carries an empty SSID, so a passive pass misses the network
%% an `ssid` command names; a second pass probes for it, its answer names the BSS, and the
%% BSS is joined. The beacon, though stronger, does not take the name the answer gave,
%% whether its SSID is empty or zero bytes.
a_hidden_network_a_command_names_is_probed_after_a_passive_miss_and_joined_test() ->
    {Up, Scan} = up(<<"country=DE\n">>),
    {Idle, _} = scanned(Up, Scan, [], 0),
    {Stated, Stating} = step(Idle, {ctl, writer(o), {ssid_open, <<"hidden">>}}, 10),
    ?assertEqual([[]], probes(Stating)),
    {Missed, Probing} = scanned(Stated, hd(scans(Stating)), [bss(1, -48, <<>>), bss(2, -60, <<"cafe">>)], 20),
    ?assertEqual([], connects(Probing)),
    ?assertEqual([[<<"hidden">>]], probes(Probing)),
    {Joining, Joined} = scanned(Missed, hd(scans(Probing)), [bss(1, -50, <<"hidden">>)], 30),
    ?assertMatch([{_, <<1:48>>}], connects(Joined)),
    ?assertEqual([], probes(Joined)),
    ?assertEqual([<<"hidden">>, <<"cafe">>], [Ssid || {#{ssid := Ssid}, _} <- view(Joining, table)]),
    %% `ssid NAME` names a network no block names: its probe is the command's too.
    {Zeroed, _} = scanned(Missed, hd(scans(Probing)), [bss(1, -40, <<0, 0, 0, 0, 0, 0>>), bss(1, -50, <<"hidden">>)], 30),
    ?assertEqual([<<"hidden">>, <<"cafe">>], [Ssid || {#{ssid := Ssid}, _} <- view(Zeroed, table)]),
    {Only, Onlying} = step(Idle, {ctl, writer(n), {ssid, <<"secret">>}}, 10),
    {_, OnlyProbing} = scanned(Only, hd(scans(Onlying)), [bss(1, -48, <<>>)], 20),
    ?assertEqual([[<<"secret">>]], probes(OnlyProbing)).

%% A network the command names that a passive pass finds is joined with no probe sent,
%% and a second pass that misses it too ends the scan: the next waits for the backoff.
a_visible_network_a_command_names_is_joined_with_no_probe_test() ->
    {Up, Scan} = up(<<"country=DE\n">>),
    {Idle, _} = scanned(Up, Scan, [], 0),
    {Stated, Stating} = step(Idle, {ctl, writer(o), {ssid_open, <<"cafe">>}}, 10),
    {_, Joined} = scanned(Stated, hd(scans(Stating)), [bss(1, -50, <<"cafe">>)], 20),
    ?assertMatch([{_, <<1:48>>}], connects(Joined)),
    ?assertEqual([[]], probes(Stating) ++ probes(Joined)),
    {Missed, Probing} = scanned(Stated, hd(scans(Stating)), [], 20),
    ?assertEqual([[<<"cafe">>]], probes(Probing)),
    {_, Ended} = scanned(Missed, hd(scans(Probing)), [], 30),
    ?assertEqual([], probes(Ended)),
    ?assertMatch([{timer, scan, _}], [Timer || {timer, scan, _} = Timer <- Ended]).

%% A block of the file probes as its scan_ssid says: with scan_ssid=0 never, whether
%% every network is wanted or `ssid NAME` names it, however often a pass misses it.
a_file_block_without_scan_ssid_is_never_probed_test() ->
    {Up, Scan} = up(?CONF),
    {Idle, Missing} = scanned(Up, Scan, [bss(1, -48, <<>>)], 0),
    ?assertEqual([], probes(Missing)),
    {Named, Naming} = step(Idle, {ctl, writer(n), {ssid, ?HOME}}, 10),
    {_, Missed} = scanned(Named, hd(scans(Naming)), [bss(1, -48, <<>>)], 20),
    ?assertEqual([[]], probes(Naming) ++ probes(Missed)),
    {Due, Scanning} = step(Idle, {deadline, scan}, 1000),
    {_, Again} = scanned(Due, hd(scans(Scanning)), [], 1000),
    ?assertEqual([[]], probes(Scanning) ++ probes(Again)).

a_join_the_view_no_longer_admits_is_left_test() ->
    {Open, Join} = open(),
    {Narrowed, Actions} = step(Open, {ctl, writer(w), {ssid, <<"other">>}}, 100),
    ?assertMatch([{reply, _, ok}, {chip, {port, Join, closed}}, {chip, {disconnect, Join, auth_leave}},
                  {chip, {scan, _, _}}], Actions),
    ?assertEqual(idle, view(Narrowed, join)),
    {Open2, Join2} = open(),
    {Asked, [{read_conf, From}]} = step(Open2, {ctl, writer(r), reconfigure}, 100),
    {_, Reread} = step(Asked, {conf, From, {ok, <<"country=DE\n">>}}, 100),
    ?assertMatch([{chip, {port, Join2, closed}}, {chip, {disconnect, Join2, auth_leave}}, {chip, {scan, _, _}},
                  {reply, From, ok}], Reread),
    {Kept, Scanning} = step(Open2, {ctl, writer(k), ssid_any}, 100),
    ?assertEqual(open, view(Kept, join)),
    ?assertEqual([], [Port || {chip, {port, _, _}} = Port <- Scanning]).

%% A protected join outlives names the key holder cannot give ("Failure handling": a port
%% already open stays until its next rekey asks for a PTK): a choice that reads the names
%% `unavailable` leaves no join, while names that no longer list its secret leave it.
a_protected_join_outlives_names_the_holder_cannot_give_test() ->
    Psk = (bss(1, -50))#{capability := 16#11,
                         security := {rsn, #{akms => [psk], pairwise => [ccmp], group => ccmp,
                                             mfpc => false, mfpr => false}}},
    Listed = {ok, #{?HOME => #{psk => true, sae => false, identifier => none, mark => none}}},
    {Up, Scan} = up(<<"country=DE\nnetwork={\n\tssid=\"home\"\n\tkey_mgmt=WPA-PSK\n}\n">>),
    {Joining, Actions} = scanned(Up, Scan, [Psk], 0, Listed),
    [Join] = [Ref || {chip, {connect, Ref, #{bssid := <<1:48>>}, psk, _, _}} <- Actions],
    Own = erx_wifi_elements:station_rsn(psk, none),
    {Joined, _} = step(Joining, {connect_confirm, Join, {ok, #{rsn => Own, rsnxe => none}}}, 0),
    ?assertNotEqual(idle, view(Joined, join)),
    {Kept, Rechecked} = step(Joined, {names, {choose, [Psk]}, unavailable}, 100),
    ?assertEqual([], [Leave || {chip, {disconnect, _, _}} = Leave <- Rechecked]),
    ?assertNotEqual(idle, view(Kept, join)),
    {Left, Forgotten} = step(Joined, {names, {choose, [Psk]}, {ok, #{}}}, 100),
    ?assertMatch([{chip, {disconnect, Join, auth_leave}}], [Leave || {chip, {disconnect, _, _}} = Leave <- Forgotten]),
    ?assertEqual(idle, view(Left, join)).

names_answers_eagain_etimedout_or_ok_test() ->
    {Up, Scan} = up(?CONF),
    {Idle, _} = scanned(Up, Scan, [], 0),
    ?assertEqual({Idle, [{reply, writer(n), {error, eagain}}]}, step(Idle, {ctl, writer(n), names}, 10, unavailable)),
    ?assertEqual({Idle, [{reply, writer(n), {error, etimedout}}]}, step(Idle, {ctl, writer(n), names}, 10, timeout)),
    {Listed, Actions} = step(Idle, {ctl, writer(n), names}, 10, {ok, #{}}),
    ?assertMatch([{reply, _, ok}, {chip, {scan, _, _}}], Actions),
    ?assertEqual({ok, #{}}, view(Listed, names)).

%% A Transition Disable mark (WF14, "The SAE-only mark"), the station's own as the step
%% that takes the join's indication leaves it, refuses a PSK-only impostor while the
%% holder answers names that lack it, and is asked of the holder before each choice until
%% the names show it `kept`: an `unavailable` answer is logged `mark_not_recorded`, a
%% `pending` one `mark_pending`, and once `kept` no `mark` is sent. A station started
%% afresh, as after a restart of the WiFi domain, has no marks of its own, and the
%% holder's names, the mark `pending`, refuse the impostor alone. The indication reaches
%% the marks end to end in the scripted air's row 5 (erx_wifi_hosted_tests).
a_transition_disable_mark_refuses_a_psk_impostor_until_kept_test() ->
    Impostor = (bss(2, -40))#{capability := 16#11,
                              security := {rsn, #{akms => [psk], pairwise => [ccmp], group => ccmp,
                                                  mfpc => false, mfpr => false}}},
    Names = fun(Mark) -> {ok, #{?HOME => #{psk => true, sae => true, identifier => none, mark => Mark}}} end,
    Conf = <<"country=DE\nnetwork={\n\tssid=\"home\"\n\tkey_mgmt=SAE WPA-PSK\n}\n">>,
    Asks = fun(Actions) -> [Action || {mark, _} = Action <- Actions] end,
    Logs = fun(Actions) -> [Log || {log, {Kind, _}} = Log <- Actions, Kind =:= mark_pending orelse Kind =:= mark_not_recorded] end,
    {Up, Scan} = up(Conf),
    {Unrecorded, First} = scanned(Up#{marks := [?HOME]}, Scan, [Impostor], 0, Names(none), unavailable),
    ?assertEqual({[{mark, ?HOME}], [{log, {mark_not_recorded, ?HOME}}]}, {Asks(First), Logs(First)}),
    ?assertEqual({refused, sae_only}, verdict(Unrecorded, 2)),
    ?assertEqual([], [Connect || {chip, {connect, _, _, _, _, _}} = Connect <- First]),
    Rescanned = fun(State, Now, Listed, Marked) ->
                        {Due, Scanning} = step(State, {deadline, scan}, Now),
                        scanned(Due, hd(scans(Scanning)), [Impostor], Now, Listed, Marked)
                end,
    {Pending, Second} = Rescanned(Unrecorded, 1000, Names(pending), Names(pending)),
    ?assertEqual({[{mark, ?HOME}], [{log, {mark_pending, ?HOME}}]}, {Asks(Second), Logs(Second)}),
    ?assertEqual({refused, sae_only}, verdict(Pending, 2)),
    {Kept, Third} = Rescanned(Pending, 3000, Names(kept), Names(kept)),
    ?assertEqual({[{mark, ?HOME}], []}, {Asks(Third), Logs(Third)}),
    {_, Fourth} = Rescanned(Kept, 7000, Names(kept), Names(kept)),
    ?assertEqual([], Asks(Fourth)),
    {Restarted, Scan2} = up(Conf),
    {Afresh, Fifth} = scanned(Restarted, Scan2, [Impostor], 0, Names(pending), unavailable),
    ?assertEqual([], Asks(Fifth)),
    ?assertEqual({refused, sae_only}, verdict(Afresh, 2)).

a_stale_join_event_is_counted_not_acted_on_test() ->
    {Open, _Join} = open(),
    {Counted, []} = step(Open, {disconnected, make_ref(), ap, 3}, 100),
    ?assertEqual(open, view(Counted, join)),
    ?assertEqual(1, erx_wifi_counts:count(stale, view(Counted, counts))).

%% ---- Every event in every state ----

%% The lifecycle's states the join branch reaches with an open network, each with the
%% references its events name: idle with and without a scan in flight, joining, and
%% open with and without one.
configurations() ->
    {Up, Scan} = up(?CONF),
    {Idle, _} = scanned(Up, Scan, [], 0),
    {Joining, Actions} = scanned(Up, Scan, [bss(1, -50)], 0),
    [{Join, _}] = connects(Actions),
    {Open, _} = step(Joining, {connect_confirm, Join, {ok, not_requested}}, 0),
    {OpenScanning, Scanning} = step(Open, {ctl, writer(s), scan}, 0),
    [{idle_scanning, Up, Scan, none}, {idle, Idle, none, none}, {joining, Joining, none, Join},
     {open, Open, none, Join}, {open_scanning, OpenScanning, hd(scans(Scanning)), Join}].

events(Scan, Join) ->
    Bsss = [bss(1, -50), bss(2, -70), bss(3, -40, <<"cafe">>)],
    [{scan_result, Scan, Bss} || Bss <- Bsss] ++
        [{scan_end, Scan, ok}, {connect_confirm, Join, {ok, not_requested}}, {connect_confirm, Join, {failed, 1}},
         {disconnected, Join, ap, 3}, {disconnected, Join, firmware, 0}, {disconnected, make_ref(), ap, 3},
         {deadline, join}, {deadline, scan}, {ctl, writer(make_ref()), scan}, {ctl, writer(make_ref()), leave},
         {ctl, writer(make_ref()), {ssid, ?HOME}}, {ctl, writer(make_ref()), {ssid, <<"cafe">>}}, {ctl, writer(make_ref()), {ssid_open, <<"cafe">>}},
         {ctl, writer(make_ref()), ssid_any}, {ctl, writer(make_ref()), names}, {ctl, writer(make_ref()), {country, <<"DE">>}}].

every_event_in_every_state_keeps_the_invariants_test() ->
    [begin
         {Next, Actions} = step(State, Event, Now),
         invariants(Name, Event, State, Next, Actions)
     end
     || {Name, State, Scan, Join} <- configurations(), Event <- events(Scan, Join),
        Now <- [100, ?ERX_WIFI_CONNECT_MS, ?ERX_WIFI_SHORT_LINK_MS + 1]].

%% What no step may do: scan while the join machine has the radio or with a scan in
%% flight; connect more than once, or but from idle; leave a port open past the join's
%% end, or open one but for the join; answer a writer twice.
invariants(Name, Event, Before, After, Actions) ->
    Where = {Name, Event},
    JoinAfter = view(After, join),
    case {scans(Actions), Event, maps:get(scan, Before)} of
        {[], _, _} -> ok;
        %% A scan's second pass starts at its first pass's end, in its place.
        {[_], {scan_end, Ref, _}, #{ref := Ref}} -> ?assert(lists:member(JoinAfter, [idle, open]), Where);
        {[_], _, InFlight} -> ?assert(lists:member(JoinAfter, [idle, open]), Where),
                              ?assertEqual(none, InFlight, Where)
    end,
    %% The radio is the join's while it joins, and an open port looks for nothing better.
    lists:member(JoinAfter, [idle, open]) orelse ?assertEqual(none, maps:get(scan, After), Where),
    case {Event, view(Before, join)} of
        {{deadline, scan}, open} -> ?assertEqual([], scans(Actions), Where);
        _ -> ok
    end,
    case connects(Actions) of
        [] -> ok;
        [_] -> ?assertEqual(joining, JoinAfter, Where)
    end,
    Ports = [{Ref, Port} || {chip, {port, Ref, Port}} <- Actions],
    WasOpen = lists:member(view(Before, join), [open, rekey]),
    IsOpen = lists:member(JoinAfter, [open, rekey]),
    case {WasOpen, IsOpen} of
        {true, false} -> ?assertMatch([{_, closed}], Ports, Where);
        {false, true} -> ?assertMatch([{_, open}], Ports, Where);
        {Same, Same} -> ?assertEqual([], Ports, Where)
    end,
    Replies = [From || {reply, From, _} <- Actions],
    ?assertEqual(lists:usort(Replies), lists:sort(Replies), Where).

%% A seeded walk over the same events, the time moving on by up to 15 s a step, the
%% invariants checked at every step, the port's opens and closes alternating; the walks
%% reach every state of the join machine an open network has.
a_seeded_walk_keeps_the_invariants_test() ->
    rand:seed(exsss, {16#e7, 16#05, 16#06}),
    Start = element(2, hd(configurations())),
    Reached = lists:usort(lists:append([walk(Start, 0, 60, []) || _ <- lists:seq(1, 200)])),
    ?assertEqual([idle, joining, open], Reached).

walk(_State, _Now, 0, Reached) ->
    Reached;
walk(State, Now, Left, Reached) ->
    Scan = case maps:get(scan, State) of #{ref := Ref} -> Ref; none -> make_ref() end,
    Join = case maps:get(join, State) of #{ref := none} -> make_ref(); #{ref := Ref2} -> Ref2 end,
    Events = events(Scan, Join),
    Event = lists:nth(rand:uniform(length(Events)), Events),
    Later = Now + rand:uniform(15_000),
    {Next, Actions} = step(State, Event, Later),
    invariants(walk, Event, State, Next, Actions),
    walk(Next, Later, Left - 1, [view(Next, join) | Reached]).

%% A choice whose recheck leaves the join starts a scan with the end, and joins nothing
%% until that scan ends: the radio has one task at a time. No command reaches this with
%% an open join (each change of `want` rechecks at once), so `want` is set directly.
a_choice_after_its_recheck_leaves_waits_for_the_scan_test() ->
    {Open, Join} = open(),
    Narrowed = Open#{want := {only, <<"cafe">>}},
    {Chosen, Actions} = step(Narrowed, {names, {choose, [bss(2, -40, <<"cafe">>)]}, unavailable}, 100),
    ?assertMatch([{chip, {port, Join, closed}}, {chip, {disconnect, Join, auth_leave}}, {chip, {scan, _, _}}],
                 [Action || {chip, _} = Action <- Actions]),
    ?assertEqual([], connects(Actions)),
    ?assertEqual(idle, view(Chosen, join)).

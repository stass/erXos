%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% Host tests of erx_bwfm_mlme's join (docs/design-wifi.md, "The seam to the station",
%% "One connection, and what tags an event", "An early EAPOL frame" and "Verification"):
%% the connect's requests byte for byte, its one confirmation, the ending events, the
%% station's own leaving, the keys, the EAPOL frames both ways and the redaction of keys.
%% Events reach the core as erx_bwfm_event decodes them, so the cases build the records.
%%
%% Random sequences of connects to two BSSs, disconnects, the firmware's events from
%% those and a third address, and replies keep the seam's rules:
%%
%% * each connect takes at most one `connect_confirm`, `ok` only after a `set_ssid`
%%   success from its BSS that followed it;
%% * each connection takes at most one `disconnected`, only after an event from its BSS
%%   or its `join` refused once confirmed, and nothing after it or after its `disconnect`;
%% * no indication names a reference never connected.
%%
%% The connects are open joins; the protected join, keys and EAPOL frames have cases
%% of their own.

-module(erx_bwfm_mlme_connect_tests).

-include_lib("eunit/include/eunit.hrl").
-include("generated/erx_abi.hrl").

-define(X, <<16#02, 0, 0, 0, 0, 16#0a>>).
-define(Y, <<16#02, 0, 0, 0, 0, 16#0b>>).
-define(Z, <<16#02, 0, 0, 0, 0, 16#0c>>).
-define(OK, {reply, {ok, <<>>}}).
-define(SUCCESS, ?ERX_BWFM_EVENT_STATUS_SUCCESS).
-define(KEY, <<"0123456789abcdef">>).
-define(RSN, <<48, 20, 1, 0, 0, 16#0f, 16#ac, 4, 1, 0, 0, 16#0f, 16#ac, 4, 1, 0, 0, 16#0f, 16#ac, 2, 0, 0>>).

%%% An open join

%% Six control requests, `wpaie` empty first, then `join`; no association reads; the
%% `set_ssid` success from the BSS confirms `not_requested` (design, "Costs").
an_open_join_is_six_requests_and_one_confirmation_test() ->
    Ref = make_ref(),
    {Requests, M1} = settled({request, {connect, Ref, bss(?X, 6), none, none, none_elements()}}, granted()),
    ?assertEqual([{set, wpaie, <<>>}, {set, wpa_auth, <<0:32>>}, {set, wsec, <<0:32>>}, {set, auth, <<0:32>>},
                  {set, mfp, <<0:32>>}], lists:droplast(Requests)),
    {set, join, Join} = lists:last(Requests),
    ?assertEqual(<<4:32/little, "home", 0:(28 * 8), 16#ff, 0:24, 16:32/little, 320:32/little, 400:32/little,
                   -1:32/little-signed, ?X/binary, 0:16, 1:32/little, 16#1006:16/little, 0:16>>, Join),
    ?assertEqual([{indicate, {connect_confirm, Ref, {ok, not_requested}}}],
                 effects(next(event(set_ssid, ?SUCCESS, ?X), M1))).

%% A 5 GHz channel takes the 5 GHz band's bits in the chanspec.
a_5_ghz_join_names_its_band_test() ->
    {Requests, _} = settled({request, {connect, make_ref(), bss(?X, 36), none, none, none_elements()}}, granted()),
    {set, join, <<_:68/binary, Chanspec:16/little, _/binary>>} = lists:last(Requests),
    ?assertEqual(16#d024, Chanspec).

%% A refused `join` fails the connect with its status, once, and nothing else is sent.
a_refused_join_fails_the_connect_test() ->
    Ref = make_ref(),
    {_, M1} = next({request, {connect, Ref, bss(?X, 6), none, none, none_elements()}}, granted()),
    M5 = lists:foldl(fun(_, M) -> element(2, next(?OK, M)) end, M1, lists:seq(1, 5)),
    ?assertEqual([{indicate, {connect_confirm, Ref, {failed, -30}}}], effects(next({reply, {error, -30}}, M5))).

%% Every phase a protected connect passes before its confirmation, by the number of its
%% six requests taken before a `set_ssid` arrives early, against every one of its later
%% requests refused: the connect fails with the refusal's status, its one confirmation,
%% whatever the reads that follow answer.
a_refusal_before_the_confirmation_fails_the_connect_in_every_phase_test() ->
    Cases = [{Taken, Refused} || Taken <- lists:seq(0, 5), Refused <- lists:seq(Taken + 1, 6)],
    lists:foreach(fun({Taken, Refused}) ->
        Ref = make_ref(),
        {First, M1} = next({request, {connect, Ref, bss(?X, 6), psk, capable, #{rsn => ?RSN, rsnxe => none}}},
                           granted()),
        Inputs = lists:duplicate(Taken, ?OK) ++ [event(set_ssid, ?SUCCESS, ?X)]
                     ++ lists:duplicate(Refused - Taken - 1, ?OK),
        {Before, M2} = lists:foldl(fun(Input, {Seen, M}) -> {More, Next} = next(Input, M), {Seen ++ More, Next} end,
                                   {First, M1}, Inputs),
        {AtRefusal, M3} = next({reply, {error, -30}}, M2),
        Confirms = [Confirm || {indicate, {connect_confirm, _, _}} = Confirm
                                   <- Before ++ AtRefusal ++ read_on(AtRefusal, M3)],
        ?assertEqual({Taken, Refused, [{indicate, {connect_confirm, Ref, {failed, -30}}}]},
                     {Taken, Refused, Confirms})
    end, Cases).

%% The effects of answering, as the firmware would, the request Effects sent and each that
%% follows it, the association reads with what a protected join sent.
read_on(Effects, M) ->
    case [Name || {request, _Kind, Name, _Buffer} <- Effects] of
        [] -> [];
        [Name | _] ->
            Info = <<(byte_size(?RSN) + ?ERX_BWFM_ASSOC_REQ_FIXED):32/little, 0:32>>,
            Answer = #{assoc_info => {reply, {ok, Info}}, assoc_req_ies => {reply, {ok, ?RSN}}},
            {More, Next} = next(maps:get(Name, Answer, ?OK), M),
            More ++ read_on(More, Next)
    end.

%% A refused setting withdraws the requests behind it.
a_refused_setting_withdraws_the_rest_test() ->
    Ref = make_ref(),
    {_, M1} = next({request, {connect, Ref, bss(?X, 6), none, none, none_elements()}}, granted()),
    {Failed, M2} = next({reply, {error, -2}}, M1),
    ?assertEqual([{indicate, {connect_confirm, Ref, {failed, -2}}}], Failed),
    ?assertEqual({[], [{unexpected_event, 1}]}, counted(next(event(set_ssid, ?SUCCESS, ?X), M2))).

%% `set_ssid` then `link` with no_networks: the first confirms, the second ends nothing.
set_ssid_then_no_networks_confirms_once_test() ->
    {Ref, M1} = joining(),
    {Confirmed, M2} = next(event(set_ssid, ?SUCCESS, ?X), M1),
    ?assertEqual([{indicate, {connect_confirm, Ref, {ok, not_requested}}}], Confirmed),
    ?assertMatch({[], _}, next(event(link, ?ERX_BWFM_EVENT_STATUS_NO_NETWORKS, ?X, true), M2)).

%% While pending, a failed `set_ssid` from any address fails the connect; `link` with
%% no_networks too; `auth` and `assoc` failures are counted and never confirm.
failures_while_pending_test() ->
    {Ref, M1} = joining(),
    ?assertEqual([{indicate, {connect_confirm, Ref, {failed, 1}}}], effects(next(event(set_ssid, 1, ?Z), M1))),
    ?assertEqual([{indicate, {connect_confirm, Ref, {failed, 3}}}],
                 effects(next(event(link, ?ERX_BWFM_EVENT_STATUS_NO_NETWORKS, ?X, false), M1))),
    {[{log, _, _}], M2} = next(event(auth, 1, ?X), M1),
    {[{log, _, _}], M3} = next(event(assoc, 2, ?X), M2),
    ?assertEqual([{assoc_failed, 1}, {auth_failed, 1}], erx_wifi_counts:to_list(erx_bwfm_mlme:counts(M3))).

%% A connect the access point refused for now, 802.11 status 30 (assoc rejected
%% temporarily) in a failed `auth` or `assoc` event's reason, or never answered, the
%% firmware's timeout, fails with that cause rather than the firmware's status, so the
%% station tries the BSS again soon (design, "Failure memory"). The connect's latest
%% such event names the cause; any other failure leaves the firmware's status.
temporary_failures_name_their_cause_test() ->
    Failed = fun(Events, Ender) ->
                     {Ref, M1} = joining(),
                     Mn = lists:foldl(fun(Event, M) -> element(2, next(Event, M)) end, M1, Events),
                     [{indicate, {connect_confirm, Ref, Result}}] = effects(next(Ender, Mn)),
                     Result
             end,
    SetSsid = event(set_ssid, 1, ?X),
    ?assertEqual({failed, refused_temporarily}, Failed([event(auth, 1, ?X, false, 30)], SetSsid)),
    ?assertEqual({failed, refused_temporarily}, Failed([event(assoc, 1, ?X, false, 30)], event(set_ssid, 1, ?Z))),
    ?assertEqual({failed, no_answer}, Failed([event(auth, 2, ?X, false, 0)], SetSsid)),
    ?assertEqual({failed, no_answer},
                 Failed([event(auth, 2, ?X, false, 0)], event(link, ?ERX_BWFM_EVENT_STATUS_NO_NETWORKS, ?X, false))),
    ?assertEqual({failed, no_answer}, Failed([event(auth, 1, ?X, false, 30), event(assoc, 2, ?X, false, 0)], SetSsid)),
    ?assertEqual({failed, 1}, Failed([event(auth, 1, ?X, false, 17)], SetSsid)),
    ?assertEqual({failed, 1}, Failed([event(auth, 2, ?X, false, 0), event(auth, 1, ?X, false, 17)], SetSsid)),
    ?assertEqual({failed, 1}, Failed([event(auth, 2, ?Y, false, 0)], SetSsid)),
    ?assertEqual({failed, 1}, Failed([], SetSsid)).

%% Each `auth` or `assoc` failure from the BSS while the connect is pending is logged
%% with the event's status and reason, the BSS's address and the join's channel, so a
%% board run tells a BSS that never answered (status 2, F22) from another failure; once
%% the connect is confirmed such an event is counted and not logged.
auth_and_assoc_failures_are_logged_test() ->
    {_Ref, M1} = joining(),
    {[{log, Auth, AuthArguments}], M2} = next(event(auth, 2, ?X, false, 0), M1),
    ?assertEqual("auth failed from 02:00:00:00:00:0a on channel 6: status 2, reason 0",
                 lists:flatten(io_lib:format(Auth, AuthArguments))),
    {[{log, Assoc, AssocArguments}], _M3} = next(event(assoc, 1, ?X, false, 30), M2),
    ?assertEqual("assoc failed from 02:00:00:00:00:0a on channel 6: status 1, reason 30",
                 lists:flatten(io_lib:format(Assoc, AssocArguments))),
    {_, Confirmed} = next(event(set_ssid, ?SUCCESS, ?X), M1),
    ?assertEqual({[], [{auth_failed, 1}]}, counted(next(event(auth, 2, ?X), Confirmed))).

%%% The link's end

%% Each ending event from the BSS gives one `disconnected`, after which the connection is
%% forgotten: a second ending event is unexpected.
each_ending_event_ends_the_connection_once_test() ->
    [begin
         {Ref, M1} = connected(),
         {Ended, M2} = next(Event, M1),
         ?assertEqual([{indicate, {disconnected, Ref, By, 7}}, {forget, Ref}], Ended),
         {[], M3} = next(event(deauth, 0, ?X), M2),
         ?assertEqual([{unexpected_event, 1}], erx_wifi_counts:to_list(erx_bwfm_mlme:counts(M3)))
     end || {Event, By} <- [{event(deauth, 0, ?X, false, 7), firmware}, {event(deauth_ind, 0, ?X, false, 7), ap},
                            {event(disassoc_ind, 0, ?X, false, 7), ap}, {event(link, 0, ?X, false, 7), firmware}]].

%% A link event with the link bit, and OpenBSD's disassoc, end nothing.
link_up_and_disassoc_end_nothing_test() ->
    {_Ref, M1} = connected(),
    {[], M2} = next(event(link, 0, ?X, true), M1),
    {[], M3} = next(event(disassoc, 0, ?X), M2),
    ?assertEqual([], erx_wifi_counts:to_list(erx_bwfm_mlme:counts(M3))).

%% Events of another address raise nothing and are counted.
another_address_ends_nothing_test() ->
    {_Ref, M1} = connected(),
    {[], M2} = next(event(deauth_ind, 0, ?Y, false, 3), M1),
    {[], M3} = next(event(set_ssid, ?SUCCESS, ?Y), M2),
    ?assertEqual([{unexpected_event, 2}], erx_wifi_counts:to_list(erx_bwfm_mlme:counts(M3))).

%% The station's own leaving: BWFM_C_DISASSOC with the reason's number and the BSS's
%% address; the connection is forgotten, so the events it raises indicate nothing.
disconnect_sends_disassoc_and_forgets_test() ->
    {Ref, M1} = connected(),
    {Sent, M2} = settled({request, {disconnect, Ref, auth_leave}}, M1),
    ?assertEqual([{{set, ?ERX_BWFM_COMMAND_DISASSOC}, disassoc, <<3:32/little, ?X/binary, 0:16>>}], Sent),
    ?assertEqual({[], [{unexpected_event, 1}]}, counted(next(event(deauth, 0, ?X), M2))),
    ?assertEqual({[], [{stale, 1}]}, counted(next({request, {disconnect, Ref, auth_leave}}, M2))).

%% A late `set_ssid` of an earlier connection to the same BSS confirms the new connect
%% once, and the earlier reference never.
a_late_set_ssid_confirms_only_the_new_connect_once_test() ->
    {Old, M1} = joining(),
    {_, M2} = settled({request, {disconnect, Old, auth_leave}}, M1),
    New = make_ref(),
    {_, M3} = settled({request, {connect, New, bss(?X, 6), none, none, none_elements()}}, M2),
    {Confirmed, M4} = next(event(set_ssid, ?SUCCESS, ?X), M3),
    ?assertEqual([{indicate, {connect_confirm, New, {ok, not_requested}}}], Confirmed),
    ?assertMatch({[], _}, next(event(set_ssid, ?SUCCESS, ?X), M4)).

%%% A protected join

%% The station's RSN element in `wpaie` first; the confirmation waits for the two
%% association reads and carries what they name.
a_protected_join_reads_what_it_sent_test() ->
    Ref = make_ref(),
    {Requests, M1} = settled({request, {connect, Ref, bss(?X, 6), psk, capable, #{rsn => ?RSN, rsnxe => none}}},
                             granted()),
    ?assertEqual({set, wpaie, ?RSN}, hd(Requests)),
    ?assertEqual(6, length(Requests)),
    {[{request, get, assoc_info, _}], M2} = next(event(set_ssid, ?SUCCESS, ?X), M1),
    Info = <<(byte_size(?RSN) + ?ERX_BWFM_ASSOC_REQ_FIXED):32/little, 0:32>>,
    {[{request, get, assoc_req_ies, _}], M3} = next({reply, {ok, Info}}, M2),
    ?assertEqual([{indicate, {connect_confirm, Ref, {ok, #{rsn => ?RSN, rsnxe => none}}}}],
                 effects(next({reply, {ok, ?RSN}}, M3))),
    {Malformed, M4} = next({reply, {ok, <<48, 99>>}}, M3),
    ?assertEqual([{indicate, {connect_confirm, Ref, {failed, malformed}}}], Malformed),
    ?assertEqual([{assoc_req_len, 1}], erx_wifi_counts:to_list(erx_bwfm_mlme:counts(M4))).

%% One `set_keys_confirm` per install id, `ok` after its last `wsec_key`; a refused one
%% answers `refused` at once and withdraws the rest of its id.
one_confirmation_per_install_id_test() ->
    {Ref, M1} = connected(),
    Keys = [#{slot => pairwise, key => ?KEY, rsc => 0}, #{slot => {gtk, 1}, key => ?KEY, rsc => 5}],
    {[{request, set, wsec_key, _}], M2} = next({request, {set_keys, Ref, 7, Keys}}, M1),
    {[{request, set, wsec_key, _}], M3} = next(?OK, M2),
    ?assertEqual([{indicate, {set_keys_confirm, Ref, 7, ok}}], effects(next(?OK, M3))),
    ?assertEqual([{indicate, {set_keys_confirm, Ref, 7, refused}}], effects(next({reply, {error, -1}}, M2))),
    ?assertEqual({[], [{stale, 1}]}, counted(next({request, {set_keys, make_ref(), 8, Keys}}, M1))).

%% delete_keys clears what was installed, the pairwise key and GTK 0 sharing index 0.
delete_keys_clears_the_installed_test() ->
    {Ref, M1} = connected(),
    {_, M2} = settled({request, {set_keys, Ref, 1, [#{slot => {gtk, 2}, key => ?KEY, rsc => 0}]}}, M1),
    {Deleted, _} = settled({request, {delete_keys, Ref}}, M2),
    ?assertEqual([{set, wsec_key, hd(erx_bwfm_rsn:deletions([{gtk, 2}]))}], Deleted).

%% The station's message 4 reaches the bus before the `wsec_key` of the install it sends
%% after it, though a request of an earlier install is in flight.
message_4_before_the_following_wsec_key_test() ->
    {Ref, M1} = connected(),
    Two = [#{slot => pairwise, key => ?KEY, rsc => 0}, #{slot => {gtk, 1}, key => ?KEY, rsc => 0}],
    {_, M2} = next({request, {set_keys, Ref, 1, Two}}, M1),
    {[], M3} = next({request, {eapol, Ref, <<"message 4">>}}, M2),
    {[], M4} = next({request, {set_keys, Ref, 2, [#{slot => {gtk, 2}, key => ?KEY, rsc => 0}]}}, M3),
    {[{request, set, wsec_key, _}], M5} = next(?OK, M4),
    {Out, _} = next(?OK, M5),
    ?assertMatch([{indicate, {set_keys_confirm, Ref, 1, ok}}, {eapol, Ref, ?X, <<"message 4">>},
                  {request, set, wsec_key, _}], Out).

%%% Received EAPOL frames

%% Before the confirmation the newest frame from the BSS is held, then indicated right
%% after the confirmation; afterwards each frame spends a unit of credit.
an_early_eapol_frame_follows_the_confirmation_test() ->
    Ref = make_ref(),
    {_, M1} = settled({request, {connect, Ref, bss(?X, 6), psk, none, #{rsn => ?RSN, rsnxe => none}}}, granted()),
    {[], M2} = next({eapol, ?X, <<"old">>}, M1),
    {[], M3} = next({eapol, ?X, <<"new">>}, M2),
    {_, M4} = next(event(set_ssid, ?SUCCESS, ?X), M3),
    {_, M5} = next({reply, {ok, <<(byte_size(?RSN) + ?ERX_BWFM_ASSOC_REQ_FIXED):32/little, 0:32>>}}, M4),
    {Confirmed, M6} = next({reply, {ok, ?RSN}}, M5),
    ?assertMatch([{indicate, {connect_confirm, Ref, {ok, _}}}, {indicate, {eapol, Ref, <<"new">>}}], Confirmed),
    ?assertEqual([{indicate, {eapol, Ref, <<"next">>}}], effects(next({eapol, ?X, <<"next">>}, M6))),
    ?assertEqual({[], [{unexpected_eapol, 1}]}, counted(next({eapol, ?Y, <<"other">>}, M6))).

%% A held frame belongs to its connection: when that connection ends unconfirmed, the
%% next connection's confirmation brings no frame of it.
a_held_frame_ends_with_its_connection_test() ->
    {Old, M1} = joining(),
    {[], M2} = next({eapol, ?X, <<"old">>}, M1),
    {_, M3} = settled({request, {disconnect, Old, auth_leave}}, M2),
    New = make_ref(),
    {_, M4} = settled({request, {connect, New, bss(?X, 6), none, none, none_elements()}}, M3),
    ?assertEqual([{indicate, {connect_confirm, New, {ok, not_requested}}}],
                 effects(next(event(set_ssid, ?SUCCESS, ?X), M4))).

%% Without credit a received frame is dropped and counted.
eapol_frames_pass_only_within_the_credit_test() ->
    {Ref, M1} = connected(erx_bwfm_mlme:new()),
    ?assertEqual({[], [{ind_dropped_eapol, 1}]}, counted(next({eapol, ?X, <<"m1">>}, M1))),
    _ = Ref.

%% A connection's end withdraws its requests not yet sent: no key of it reaches the
%% firmware after its link ended, and no confirmation follows.
an_end_withdraws_the_connections_keys_test() ->
    {Ref, M1} = connected(),
    Two = [#{slot => pairwise, key => ?KEY, rsc => 0}, #{slot => {gtk, 1}, key => ?KEY, rsc => 0}],
    {[{request, set, wsec_key, _}], M2} = next({request, {set_keys, Ref, 1, Two}}, M1),
    {[{indicate, {disconnected, Ref, ap, 1}}, {forget, Ref}], M3} = next(event(deauth_ind, 0, ?X, false, 1), M2),
    ?assertMatch({[], _}, next(?OK, M3)).

%% A late `set_ssid` of an earlier join confirms the new connect before its `join` is
%% answered; a refused `join` then ends the connection.
a_join_refused_after_its_confirmation_ends_the_connection_test() ->
    Ref = make_ref(),
    {_, M1} = next({request, {connect, Ref, bss(?X, 6), none, none, none_elements()}}, granted()),
    M5 = lists:foldl(fun(_, M) -> element(2, next(?OK, M)) end, M1, lists:seq(1, 5)),
    {[{indicate, {connect_confirm, Ref, {ok, not_requested}}}], M6} = next(event(set_ssid, ?SUCCESS, ?X), M5),
    ?assertEqual([{indicate, {disconnected, Ref, firmware, 0}}, {forget, Ref}], effects(next({reply, {error, -1}}, M6))).

%% The station's EAPOL frames go to the data path under their connection's reference, and
%% every end of the connection, the station's own leaving and another connect among them,
%% has the data path forget those still waiting for the window, before anything else.
a_connections_end_forgets_its_frames_at_the_data_path_test() ->
    {Ref, M1} = connected(),
    ?assertEqual([{eapol, Ref, ?X, <<"message 2">>}], effects(next({request, {eapol, Ref, <<"message 2">>}}, M1))),
    ?assertMatch([{forget, Ref}, {request, _, disassoc, _}],
                 effects(next({request, {disconnect, Ref, auth_leave}}, M1))),
    ?assertMatch([{forget, Ref}, {request, _, _, _}],
                 effects(next({request, {connect, make_ref(), bss(?Y, 6), none, none, none_elements()}}, M1))).

%%% SAE through the firmware's external authentication (docs/design-wifi.md, "SAE and
%%% protected management frames"; abi/formats/bwfm.txt): the variables' bytes built by
%%% hand, little-endian, from FreeBSD 15.1.0 brcmfmac's cyw/fwil_types.h:39-84.

-define(SAE_RSN, <<48, 20, 1, 0, 0, 16#0f, 16#ac, 4, 1, 0, 0, 16#0f, 16#ac, 4, 1, 0, 0, 16#0f, 16#ac, 8, 16#c0, 0>>).
-define(BODY, <<3:16/little, 1:16/little, 0:16/little, "commit">>).

%% An SAE connect to X on channel 6, its settings sent, awaiting the firmware's request.
sae_joining() ->
    Ref = make_ref(),
    {Requests, M} = settled({request, {connect, Ref, bss(?X, 6), sae, required, #{rsn => ?SAE_RSN, rsnxe => none}}},
                            granted()),
    {Ref, Requests, M}.

tx_status(Kind, Status, Id) ->
    {event, #{kind => Kind, status => Status, reason => 0, address => ?Z, link => false, data => <<Id:32/little>>,
              packet_id => Id}}.

%% wpa_auth WPA3-SAE and auth 3 (brcmu_wifi.h:234; cfg80211.c:2027-2032, 2066-2068),
%% AES and mfp required, the RSN element first and `join` last.
an_sae_connect_sets_sae_and_joins_test() ->
    {_Ref, Requests, _M} = sae_joining(),
    ?assertMatch([{set, wpaie, ?SAE_RSN}, {set, wpa_auth, <<16#40000:32/little>>}, {set, wsec, <<4:32/little>>},
                  {set, auth, <<3:32/little>>}, {set, mfp, <<2:32/little>>}, {set, join, _}], Requests).

the_firmwares_request_from_the_bss_asks_the_station_test() ->
    {Ref, _, M} = sae_joining(),
    ?assertEqual([{indicate, {auth_request, Ref}}], effects(next(event(ext_auth_req, ?SUCCESS, ?X), M))),
    ?assertEqual({[], [{unexpected_event, 1}]}, counted(next(event(ext_auth_req, ?SUCCESS, ?Y), M))),
    {_, Asked} = next(event(ext_auth_req, ?SUCCESS, ?X), M),
    ?assertEqual({[], [{unexpected_event, 1}]}, counted(next(event(ext_auth_req, ?SUCCESS, ?X), Asked))),
    {_, Confirmed} = connected(),
    ?assertEqual({[], [{unexpected_event, 1}]}, counted(next(event(ext_auth_req, ?SUCCESS, ?X), Confirmed))).

%% The station's frame goes out as mgmt_frame: version 0, 4000 ms, the body's length,
%% an Authentication frame's control, the join's channel, X as destination and BSS, a
%% packet id fresh for each frame, then the body (cyw/core.c:134-171).
an_auth_frame_is_sent_as_mgmt_frame_with_a_fresh_packet_id_test() ->
    {Ref, _, M} = sae_joining(),
    Expect = fun(Id) -> <<0:32, 4000:32/little, (byte_size(?BODY)):16/little, 16#b0, 0, 6:16/little,
                          ?X/binary, ?X/binary, 0:16, Id:32/little, ?BODY/binary>> end,
    {[{request, set, mgmt_frame, First}], M1} = next({request, {auth_frame, Ref, ?BODY}}, M),
    ?assertEqual(Expect(1), First),
    {[], M2} = next(?OK, M1),
    {[{request, set, mgmt_frame, Second}], _} = next({request, {auth_frame, Ref, ?BODY}}, M2),
    ?assertEqual(Expect(2), Second),
    ?assertEqual({[], [{stale, 1}]}, counted(next({request, {auth_frame, make_ref(), ?BODY}}, M))).

%% Event 189 success is an acknowledged frame, any other status or 190 is not
%% (cyw/core.c:341-348); only the kept packet id's first status is indicated.
the_kept_packet_ids_status_is_indicated_once_test() ->
    {Ref, _, M} = sae_joining(),
    {_, M1} = next({request, {auth_frame, Ref, ?BODY}}, M),
    {[], Sent} = next(?OK, M1),
    Status = fun(Event) -> effects(next(Event, Sent)) end,
    ?assertEqual([{indicate, {auth_tx, Ref, ok}}], Status(tx_status(mgmt_frame_txs, ?SUCCESS, 1))),
    ?assertEqual([{indicate, {auth_tx, Ref, failed}}], Status(tx_status(mgmt_frame_txs, 1, 1))),
    ?assertEqual([{indicate, {auth_tx, Ref, failed}}], Status(tx_status(mgmt_frame_txs_oc, ?SUCCESS, 1))),
    ?assertEqual({[], [{unexpected_event, 1}]}, counted(next(tx_status(mgmt_frame_txs, ?SUCCESS, 2), Sent))),
    {_, Once} = next(tx_status(mgmt_frame_txs, ?SUCCESS, 1), Sent),
    ?assertEqual({[], [{unexpected_event, 1}]}, counted(next(tx_status(mgmt_frame_txs_oc, ?SUCCESS, 1), Once))).

a_refused_mgmt_frame_is_a_failed_transmission_test() ->
    {Ref, _, M} = sae_joining(),
    {_, M1} = next({request, {auth_frame, Ref, ?BODY}}, M),
    {Refused, M2} = next({reply, {error, -23}}, M1),
    ?assertEqual([{indicate, {auth_tx, Ref, failed}}], Refused),
    ?assertEqual({[], [{unexpected_event, 1}]}, counted(next(tx_status(mgmt_frame_txs, ?SUCCESS, 1), M2))).

%% The peer's frame from the BSS reaches the station within the credit, as an EAPOL frame does.
the_peers_frame_from_the_bss_reaches_the_station_within_the_credit_test() ->
    {Ref, _, M} = sae_joining(),
    Frame = fun(Address) -> {event, #{kind => ext_auth_frame_rx, status => 0, reason => 0, address => Address,
                                      link => false, data => ?BODY}} end,
    ?assertEqual([{indicate, {auth_frame, Ref, ?BODY}}], effects(next(Frame(?X), M))),
    ?assertEqual({[], [{unexpected_event, 1}]}, counted(next(Frame(?Y), M))),
    Spent = lists:foldl(fun(_, Mi) -> element(2, next(Frame(?X), Mi)) end, M, lists:seq(1, ?ERX_WIFI_IND_CREDIT)),
    ?assertEqual({[], [{ind_dropped_auth_frame, 1}]}, counted(next(Frame(?X), Spent))).

%% The verdict goes to auth_status: flags 4 or 3, X, the SSID's length and its 32 bytes,
%% a zero PMKID (cyw/core.c:197-230).
the_verdict_is_set_in_auth_status_test() ->
    {Ref, _, M} = sae_joining(),
    Expect = fun(Flags) -> <<Flags:16/little, ?X/binary, 4:32/little, "home", 0:(28 * 8), 0:128>> end,
    ?assertEqual([{request, set, auth_status, Expect(4)}], effects(next({request, {auth_result, Ref, ok}}, M))),
    ?assertEqual([{request, set, auth_status, Expect(3)}], effects(next({request, {auth_result, Ref, failed}}, M))),
    ?assertEqual({[], [{stale, 1}]}, counted(next({request, {auth_result, make_ref(), ok}}, M))).

%% The verdict is not withdrawn with its connection: a failed exchange's verdict,
%% waiting behind a frame, reaches the firmware before the station's disassociation.
the_verdict_goes_before_the_disassociation_test() ->
    {Ref, _, M} = sae_joining(),
    {_, M1} = next({request, {auth_frame, Ref, ?BODY}}, M),
    {[], M2} = next({request, {auth_result, Ref, failed}}, M1),
    {_, M3} = next({request, {disconnect, Ref, auth_leave}}, M2),
    {[{request, set, auth_status, _}], M4} = next(?OK, M3),
    ?assertMatch([{request, _, disassoc, _}], effects(next(?OK, M4))).

%% A new connect forgets the old one's frame: the old packet id's late status reaches
%% no connection, and the new connection's first frame takes the next id.
a_late_status_of_a_replaced_connection_reaches_none_test() ->
    {Ref, _, M} = sae_joining(),
    {_, M1} = next({request, {auth_frame, Ref, ?BODY}}, M),
    {[], M2} = next(?OK, M1),
    New = make_ref(),
    {_, M3} = settled({request, {connect, New, bss(?X, 6), sae, required, #{rsn => ?SAE_RSN, rsnxe => none}}}, M2),
    ?assertEqual({[], [{unexpected_event, 1}]}, counted(next(tx_status(mgmt_frame_txs, ?SUCCESS, 1), M3))),
    {[{request, set, mgmt_frame, <<_:28/binary, 2:32/little, _/binary>>}], _} =
        next({request, {auth_frame, New, ?BODY}}, M3).

%%% Random sequences

random_sequences_keep_the_seams_rules_test_() ->
    {timeout, 120, fun() ->
        rand:seed(exsss, {4, 12, 2026}),
        [check(run(lists:map(fun(_) -> input() end, lists:seq(1, 14)))) || _ <- lists:seq(1, 4000)]
    end}.

%% Each input as the core took it, with what it produced.
run(Inputs) ->
    {Trace, _, _, _} = lists:foldl(fun step/2, {[], #{}, false, granted()}, Inputs),
    lists:reverse(Trace).

%% A reply is handed over only while one of the core's requests is on the bus, as the
%% bus does.
step({reply, _}, {_Trace, _Refs, false, _M} = Skipped) ->
    Skipped;
step(Input, {Trace, Refs, Asked, M}) ->
    {Real, Refs1} = real(Input, Refs),
    {Effects, _, M1} = erx_bwfm_mlme:next(Real, 0, M),
    Sent = [request || {request, _, _, _} <- Effects] =/= [],
    Answered = element(1, Input) =:= reply,
    {[{Real, Effects} | Trace], Refs1, Sent orelse (Asked andalso not Answered), M1}.

real({connect, Name, Bssid}, Refs) ->
    Ref = make_ref(),
    {{request, {connect, Ref, bss(Bssid, 1), none, none, none_elements()}}, Refs#{Name => Ref}};
real({disconnect, Name}, Refs) ->
    {{request, {disconnect, maps:get(Name, Refs, make_ref()), unspecified}}, Refs};
real(Input, Refs) ->
    {Input, Refs}.

input() ->
    case rand:uniform(6) of
        1 -> {connect, rand:uniform(3), pick([?X, ?Y])};
        2 -> {disconnect, rand:uniform(3)};
        3 -> pick([?OK, {reply, {error, -1}}]);
        _ -> event(pick([set_ssid, link, deauth, deauth_ind, disassoc_ind, auth, assoc, disassoc]),
                   pick([?SUCCESS, 1, ?ERX_BWFM_EVENT_STATUS_NO_NETWORKS]), pick([?X, ?Y, ?Z]),
                   pick([true, false]), 3)
    end.

%% Walks the trace keeping, by reference, each connect's BSS, whether it was confirmed,
%% ended or left, and checks each indication against them.
check(Trace) ->
    lists:foldl(fun({Input, Effects}, Seen) ->
                        lists:foldl(fun(Effect, S) -> effect(Effect, Input, S) end, took(Input, Seen), Effects)
                end, #{}, Trace).

took({request, {connect, Ref, #{bssid := Bssid}, _, _, _}}, Seen) ->
    Seen#{Ref => #{bssid => Bssid, confirmed => false, ended => false}};
took({request, {disconnect, Ref, _}}, Seen) when is_map_key(Ref, Seen) ->
    Seen#{Ref := (maps:get(Ref, Seen))#{ended := true}};
took(_Input, Seen) ->
    Seen.

effect({indicate, Indication}, Input, Seen) ->
    Ref = element(2, Indication),
    is_map_key(Ref, Seen) orelse error({unknown_reference, Input, Indication}),
    Seen#{Ref := indicated(Indication, Input, maps:get(Ref, Seen))};
effect(_Request, _Input, Seen) ->
    Seen.

indicated({connect_confirm, _, Result}, Input, #{bssid := Bssid, confirmed := false, ended := false} = Entry) ->
    case {Result, Input} of
        {{ok, _}, {event, #{kind := set_ssid, status := ?SUCCESS, address := Bssid}}} -> ok;
        {{failed, _}, _} -> ok;
        _ -> error({confirmed_by, Input, Result})
    end,
    Entry#{confirmed := true};
indicated({disconnected, _, _, _}, {event, #{address := Bssid}}, #{bssid := Bssid, ended := false} = Entry) ->
    Entry#{ended := true};
%% A `join` refused after a late `set_ssid` confirmed the connect ends it.
indicated({disconnected, _, firmware, 0}, {reply, {error, _}}, #{confirmed := true, ended := false} = Entry) ->
    Entry#{ended := true};
indicated(Indication, Input, Entry) ->
    error({not_allowed, Indication, Input, Entry}).

%%% Helpers

granted() ->
    {[], _, M} = erx_bwfm_mlme:next({request, {credit, ?ERX_WIFI_IND_CREDIT}}, 0, erx_bwfm_mlme:new()),
    M.

next(Input, M) ->
    {Effects, done, Next} = erx_bwfm_mlme:next(Input, 0, M),
    {Effects, Next}.

effects({Effects, _M}) -> Effects.

counted({Effects, M}) -> {Effects, erx_wifi_counts:to_list(erx_bwfm_mlme:counts(M))}.

%% Input, then every control request answered ok in turn: the requests sent, without
%% their kind's tag, and the core after them.
settled(Input, M) ->
    {Effects, M1} = next(Input, M),
    settle(Effects, [], M1).

settle([], Sent, M) ->
    {lists:reverse(Sent), M};
settle(Effects, Sent, M) ->
    Requests = [{Kind, Name, Buffer} || {request, Kind, Name, Buffer} <- Effects],
    case Requests of
        [] -> {lists:reverse(Sent), M};
        [{set, Name, Buffer}] -> {Next, M1} = next(?OK, M), settle(Next, [{set, Name, Buffer} | Sent], M1);
        [{Kind, Name, Buffer}] -> {Next, M1} = next(?OK, M), settle(Next, [{Kind, Name, Buffer} | Sent], M1)
    end.

%% An open connect to X, its settings sent, awaiting its outcome.
joining() ->
    Ref = make_ref(),
    {_, M} = settled({request, {connect, Ref, bss(?X, 6), none, none, none_elements()}}, granted()),
    {Ref, M}.

connected() ->
    connected(granted()).

connected(M0) ->
    Ref = make_ref(),
    {_, M1} = settled({request, {connect, Ref, bss(?X, 6), none, none, none_elements()}}, M0),
    {_, M2} = next(event(set_ssid, ?SUCCESS, ?X), M1),
    {Ref, M2}.

bss(Bssid, Channel) ->
    #{bssid => Bssid, ssid => <<"home">>, signal => -50, noise => -90, channel => Channel, beacon => 100,
      capability => 0, rates => <<>>, elements => <<>>, security => open, h2e => false}.

none_elements() -> #{rsn => none, rsnxe => none}.

event(Kind, Status, Address) ->
    event(Kind, Status, Address, false, 0).

event(Kind, Status, Address, Link) ->
    event(Kind, Status, Address, Link, 0).

event(Kind, Status, Address, Link, Reason) ->
    {event, #{kind => Kind, status => Status, reason => Reason, address => Address, link => Link, data => <<>>}}.

pick(List) ->
    lists:nth(rand:uniform(length(List)), List).

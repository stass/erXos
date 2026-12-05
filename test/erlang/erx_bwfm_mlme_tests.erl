%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% Host tests of erx_bwfm_mlme, the seam's start and scan as a pure core
%% (docs/design-wifi.md, "The seam to the station", "The country" and "Verification").
%% The escan's data reaches the core decoded, as erx_bwfm_bss hands it over, so the
%% cases build the decoded records and never the firmware's bytes; the requests the core
%% makes are checked byte by byte against OpenBSD's (bwfm.c:2138-2192, 2265-2288).
%%
%% Every sequence of four inputs after the radio's start, and random longer ones, keep
%% the core's invariants, driven by a model station and bus that predicts each scan's
%% sync id itself:
%%
%% * at most one of the core's requests is on the bus, and the next goes only once the
%%   last is answered;
%% * a `scan_result` comes only from an event carrying the sync id of the scan in flight,
%%   names that scan, and spends a unit of the credit the model station holds back, which
%%   never goes below zero;
%% * each scan ends exactly once: `ok` only by a success event of its sync id, `aborted`
%%   only by an abort event of its sync id or the refusal of its own escan, `timeout`
%%   only at or after its deadline; never by another status;
%% * a timed-out scan whose escan was sent is aborted once, under sync id 0 with the one
%%   chanspec 0xffff, and no other request uses sync id 0;
%% * the start is answered at most once, and the process ends only on a refused `up`.

-module(erx_bwfm_mlme_tests).

-include_lib("eunit/include/eunit.hrl").
-include("generated/erx_abi.hrl").

-define(SCAN_MS, ?ERX_WIFI_SCAN_MS).
-define(CREDIT, ?ERX_WIFI_IND_CREDIT).
-define(SUCCESS, ?ERX_BWFM_EVENT_STATUS_SUCCESS).
-define(ABORT, ?ERX_BWFM_EVENT_STATUS_ABORT).
-define(PARTIAL, ?ERX_BWFM_EVENT_STATUS_PARTIAL).
-define(OK, {reply, {ok, <<>>}}).

%%% The start

start_sets_the_country_then_up_and_answers_started_test() ->
    {Country, M1} = next({request, {start, <<"DE">>}}, granted()),
    ?assertEqual([{request, set, country, <<"DE", 0, 0, 0:32, "DE", 0, 0>>}], Country),
    {Up, M2} = next(?OK, M1),
    ?assertEqual([{request, {set, ?ERX_BWFM_COMMAND_UP}, up, <<1:32/little>>}], Up),
    ?assertMatch({[{indicate, started}], _}, next(?OK, M2)).

%% A refused country is answered with the firmware's status and no `up`; the station may
%% then start again with another country.
a_refused_country_is_answered_start_refused_test() ->
    {_, M1} = next({request, {start, <<"XX">>}}, granted()),
    {Refused, M2} = next({reply, {error, -20}}, M1),
    ?assertEqual([{indicate, {start_refused, -20}}], Refused),
    {Again, _} = next({request, {start, <<"US">>}}, M2),
    ?assertMatch([{request, set, country, <<"US", _/binary>>}], Again).

a_refused_up_ends_the_process_test() ->
    {_, M1} = next({request, {start, <<"DE">>}}, granted()),
    {_, M2} = next(?OK, M1),
    ?assertMatch({[], {stop, {control, up, -1}}, _}, erx_bwfm_mlme:next({reply, {error, -1}}, 0, M2)).

%%% The escan request

%% Version 0's parameters as the firmware took them on the board (the event tests'
%% bytes), under sync id 1, passive, with no channel and no SSID; the deadline armed
%% wifi_scan_ms after the request.
a_scan_without_ssids_is_one_passive_escan_test() ->
    ?assertMatch({[{request, set, escan, _}, {deadline, 500 + ?SCAN_MS}], done, _},
                 erx_bwfm_mlme:next({request, {scan, make_ref(), #{ssids => []}}}, 500, granted())),
    {[{request, set, escan, Escan} | _], _} = next({request, {scan, make_ref(), #{ssids => []}}}, granted()),
    ?assertEqual(params(1, ?ERX_BWFM_SCAN_TYPE_PASSIVE, 0, 0), Escan).

a_scan_naming_ssids_is_active_and_probes_for_them_test() ->
    {[{request, set, escan, Escan} | _], _} =
        next({request, {scan, make_ref(), #{ssids => [<<"home">>, <<"cafe">>]}}}, granted()),
    ?assertEqual(<<(params(1, ?ERX_BWFM_SCAN_TYPE_ACTIVE, 0, 2))/binary,
                   4:32/little, "home", 0:(28 * 8), 4:32/little, "cafe", 0:(28 * 8)>>, Escan).

%% A Spec of more SSIDs than wifi_networks_max, the blocks a configuration holds, is answered aborted at once, with no
%% escan, and counted; one of wifi_networks_max is one escan.
a_scan_of_too_many_ssids_ends_aborted_at_once_test() ->
    Ref = make_ref(),
    Ssids = [<<"ssid", (integer_to_binary(N))/binary>> || N <- lists:seq(1, ?ERX_WIFI_NETWORKS_MAX)],
    {Over, M1} = next({request, {scan, Ref, #{ssids => [<<"one more">> | Ssids]}}}, granted()),
    ?assertEqual([{indicate, {scan_end, Ref, aborted}}], Over),
    ?assertEqual([{scan_ssids, 1}], erx_wifi_counts:to_list(erx_bwfm_mlme:counts(M1))),
    {[{request, set, escan, Escan}, {deadline, _}], _} = next({request, {scan, make_ref(), #{ssids => Ssids}}}, M1),
    ?assertEqual(72 + 36 * ?ERX_WIFI_NETWORKS_MAX, byte_size(Escan)).

%%% The scan's results and end

%% An event of a kind the core serves no request for is counted, never indicated.
an_event_of_another_kind_is_unexpected_test() ->
    {_Ref, M1} = scanning(),
    {[], M2} = next({event, #{kind => link, status => 0, reason => 0, address => <<1:48>>, link => true,
                              data => <<>>}}, M1),
    ?assertEqual([{unexpected_event, 1}], erx_wifi_counts:to_list(erx_bwfm_mlme:counts(M2))).

%% Results of the kept sync id reach the scan's Ref in order; success ends it `ok` and
%% forgets the id, so a second end event of the same id is dropped.
the_firmwares_success_ends_the_scan_once_test() ->
    {Ref, M1} = scanning(),
    {Partial, M2} = next({escan_result, ?PARTIAL, {1, [bss(1), bss(2)]}}, M1),
    ?assertEqual([{indicate, {scan_result, Ref, bss(1)}}, {indicate, {scan_result, Ref, bss(2)}}], Partial),
    {Ended, M3} = next({escan_result, ?SUCCESS, {1, []}}, M2),
    ?assertEqual([{indicate, {scan_end, Ref, ok}}], Ended),
    {Again, M4} = next({escan_result, ?SUCCESS, {1, [bss(3)]}}, M3),
    ?assertEqual([], Again),
    ?assertEqual([{unexpected_event, 1}], erx_wifi_counts:to_list(erx_bwfm_mlme:counts(M4))).

the_firmwares_abort_ends_the_scan_aborted_test() ->
    {Ref, M1} = scanning(),
    ?assertMatch({[{indicate, {scan_end, Ref, aborted}}], _}, next({escan_result, ?ABORT, {1, []}}, M1)).

%% A status that is neither success, partial nor abort is no evidence of an end: its
%% records pass, it is counted by its name, and the scan goes on.
an_unknown_status_is_counted_and_the_scan_goes_on_test() ->
    {Ref, M1} = scanning(),
    {Other, M2} = next({escan_result, 5, {1, [bss(1)]}}, M1),
    ?assertEqual([{indicate, {scan_result, Ref, bss(1)}}], Other),
    ?assertEqual([{escan_status_no_ack, 1}], erx_wifi_counts:to_list(erx_bwfm_mlme:counts(M2))),
    ?assertMatch({[{indicate, {scan_end, Ref, ok}}], _}, next({escan_result, ?SUCCESS, {1, []}}, M2)).

%% A firmware that sends arbitrary statuses cannot grow the counts: a status bwfm.txt
%% does not name is counted as `other`, and a refusal by its request alone.
unnamed_statuses_are_counted_as_other_test() ->
    {_Ref, M1} = scanning(),
    {_, M2} = feed_all([{escan_result, Status, {1, []}} || Status <- [14, 17, 255, 16#ffffffff]], M1),
    ?assertEqual([{escan_status_other, 4}], erx_wifi_counts:to_list(erx_bwfm_mlme:counts(M2))),
    {_, M3} = feed_all([{escan_result, ?SUCCESS, {1, []}}, {request, {scan, make_ref(), #{ssids => []}}},
                        {reply, {error, -16#7fffffff}}], M2),
    ?assertEqual(1, erx_wifi_counts:count(escan_refused, erx_bwfm_mlme:counts(M3))).

%% Another sync id's results and data the decoder refused reach no scan.
other_sync_ids_and_refused_data_are_dropped_test() ->
    {_Ref, M1} = scanning(),
    {Effects, M2} = feed_all([{escan_result, ?PARTIAL, {2, [bss(1)]}}, {escan_result, ?SUCCESS, {0, []}},
                              {escan_result, ?SUCCESS, {drop, bss_length}}], M1),
    ?assertEqual([], Effects),
    ?assertEqual([{bss_length, 1}, {unexpected_event, 2}], erx_wifi_counts:to_list(erx_bwfm_mlme:counts(M2))).

%% A refused escan ends its scan `aborted` at once; its deadline later ends nothing.
a_refused_escan_ends_the_scan_aborted_at_once_test() ->
    Ref = make_ref(),
    {_, M1} = next({request, {scan, Ref, #{ssids => []}}}, granted()),
    {Refused, M2} = next({reply, {error, -4}}, M1),
    ?assertEqual([{indicate, {scan_end, Ref, aborted}}], Refused),
    ?assertEqual({[], done, M2}, erx_bwfm_mlme:next(deadline, ?SCAN_MS, M2)),
    ?assertEqual([{escan_refused, 1}], erx_wifi_counts:to_list(erx_bwfm_mlme:counts(M2))).

%%% The deadline

%% At its deadline a scan is aborted in the firmware under sync id 0 with the one chanspec
%% 0xffff, then answered `timeout`; the abort's echo and a late result of the scan are
%% dropped.
the_deadline_aborts_under_id_0_then_answers_timeout_test() ->
    {Ref, M1} = scanning(),
    {_, M2} = next({escan_result, ?PARTIAL, {1, [bss(1)]}}, M1),
    {TimedOut, done, M3} = erx_bwfm_mlme:next(deadline, ?SCAN_MS, M2),
    ?assertEqual([{request, set, escan, abort()}, {indicate, {scan_end, Ref, timeout}}], TimedOut),
    {Late, M4} = feed_all([?OK, {escan_result, ?ABORT, {0, []}}, {escan_result, ?PARTIAL, {1, [bss(2)]}},
                           {escan_result, ?SUCCESS, {1, []}}, deadline], M3),
    ?assertEqual([], Late),
    ?assertEqual([{unexpected_event, 3}], erx_wifi_counts:to_list(erx_bwfm_mlme:counts(M4))).

%% An input handed over at the deadline, its timer still queued behind it, finds the scan
%% already timed out: a result cannot stretch a scan past its deadline.
a_result_handed_over_at_the_deadline_is_late_test() ->
    {Ref, M1} = scanning(),
    {Effects, done, M2} = erx_bwfm_mlme:next({escan_result, ?PARTIAL, {1, [bss(1)]}}, ?SCAN_MS, M1),
    ?assertEqual([{request, set, escan, abort()}, {indicate, {scan_end, Ref, timeout}}], Effects),
    ?assertEqual([{unexpected_event, 1}], erx_wifi_counts:to_list(erx_bwfm_mlme:counts(M2))).

%% The scan the station starts on hearing a timeout takes the next sync id, and its escan
%% waits for the abort's reply; the first scan's late results never reach it.
a_second_scans_results_never_reach_the_first_test() ->
    {_Ref1, M1} = scanning(),
    {_, done, M2} = erx_bwfm_mlme:next(deadline, ?SCAN_MS, M1),
    Ref2 = make_ref(),
    {Waiting, done, M3} = erx_bwfm_mlme:next({request, {scan, Ref2, #{ssids => []}}}, ?SCAN_MS, M2),
    ?assertEqual([{deadline, 2 * ?SCAN_MS}], Waiting),
    {Sent, M4} = next(?OK, M3),
    ?assertEqual([{request, set, escan, params(2, ?ERX_BWFM_SCAN_TYPE_PASSIVE, 0, 0)}], Sent),
    {_, M5} = next(?OK, M4),
    {Late, M6} = next({escan_result, ?PARTIAL, {1, [bss(1)]}}, M5),
    ?assertEqual([], Late),
    ?assertMatch({[{indicate, {scan_result, Ref2, _}}], _}, next({escan_result, ?PARTIAL, {2, [bss(2)]}}, M6)).

%% A scan whose escan still waits behind the last abort when its deadline passes is
%% withdrawn, not sent and then aborted: it times out with no request of its own.
an_escan_never_sent_is_withdrawn_at_the_deadline_test() ->
    {_Ref1, M1} = scanning(),
    {_, done, M2} = erx_bwfm_mlme:next(deadline, ?SCAN_MS, M1),
    Ref2 = make_ref(),
    {_, done, M3} = erx_bwfm_mlme:next({request, {scan, Ref2, #{ssids => []}}}, ?SCAN_MS, M2),
    {TimedOut, done, M4} = erx_bwfm_mlme:next(deadline, 2 * ?SCAN_MS, M3),
    ?assertEqual([{indicate, {scan_end, Ref2, timeout}}], TimedOut),
    ?assertMatch({[], _}, next(?OK, M4)).

%% Sync ids are taken in turn from 1 to 65,535 and then from 1 again, never 0.
sync_ids_wrap_past_65535_without_0_test() ->
    {Ids, _} = lists:mapfoldl(fun(_, M) ->
                                      {[{request, set, escan, <<_:6/binary, Id:16/little, _/binary>>} | _], Scanning} =
                                          next({request, {scan, make_ref(), #{ssids => []}}}, M),
                                      {_, Ended} = feed_all([?OK, {escan_result, ?SUCCESS, {Id, []}}], Scanning),
                                      {Id, Ended}
                              end, granted(), lists:seq(1, 16#ffff + 2)),
    ?assertEqual(lists:seq(1, 16#ffff) ++ [1, 2], Ids).

%%% The credit

%% The core holds no credit until the station grants it: a result before is dropped.
the_core_starts_with_no_credit_test() ->
    Ref = make_ref(),
    {_, M1} = next({request, {scan, Ref, #{ssids => []}}}, erx_bwfm_mlme:new()),
    {_, M2} = next(?OK, M1),
    {[], M3} = next({escan_result, ?PARTIAL, {1, [bss(1)]}}, M2),
    ?assertEqual([{ind_dropped_scan_result, 1}], erx_wifi_counts:to_list(erx_bwfm_mlme:counts(M3))).

%% 32 results pass and the rest are dropped and counted; the units the station returns let
%% as many more pass; units past the grant are dropped and counted.
results_pass_only_within_the_credit_test() ->
    {_Ref, M1} = scanning(),
    {Flood, M2} = next({escan_result, ?PARTIAL, {1, [bss(N) || N <- lists:seq(1, 40)]}}, M1),
    ?assertEqual(?CREDIT, length(Flood)),
    ?assertEqual([{ind_dropped_scan_result, 40 - ?CREDIT}], erx_wifi_counts:to_list(erx_bwfm_mlme:counts(M2))),
    {[], M3} = next({request, {credit, 10}}, M2),
    {More, M4} = next({escan_result, ?PARTIAL, {1, [bss(N) || N <- lists:seq(1, 12)]}}, M3),
    ?assertEqual(10, length(More)),
    {[], M5} = next({request, {credit, ?CREDIT + 1}}, M4),
    ?assertEqual([{ind_dropped_scan_result, 10}, {over_credit, 1}], erx_wifi_counts:to_list(erx_bwfm_mlme:counts(M5))),
    {Capped, _} = next({escan_result, ?PARTIAL, {1, [bss(N) || N <- lists:seq(1, 40)]}}, M5),
    ?assertEqual(?CREDIT, length(Capped)).

%%% The invariants, exhaustively and at random

-define(INPUTS, [start, scan, credit, over_credit, reply_ok, reply_error, partial, partial_stale, echo, success,
                 abort, other_status, dropped, deadline, tick]).

%% The model station and bus: the radio; the request on the bus and the one being
%% answered; the scan in flight with the sync id the model predicts for it, the last such
%% id, the ids whose escan went and the refs ended; the credit the station holds back; the
%% aborts owed and made; and the time.
-record(model, {
    mlme = granted() :: erx_bwfm_mlme:mlme(),
    radio = down :: down | starting | up,
    asked = none :: none | {atom(), binary()},
    answering = none :: none | binary(),
    scan = none :: none | {reference(), pos_integer(), integer()},
    last_id = 0 :: non_neg_integer(),
    sent = [] :: [pos_integer()],
    ended = [] :: [reference()],
    credit = ?CREDIT :: integer(),
    spent = 0 :: non_neg_integer(),
    owed = 0 :: non_neg_integer(),
    aborts = 0 :: non_neg_integer(),
    timeouts = 0 :: non_neg_integer(),
    stopped = false :: boolean(),
    now = 0 :: integer()
}).

every_sequence_of_four_inputs_keeps_the_invariants_test_() ->
    {timeout, 120, fun() ->
        Runs = [run(Inputs) || Inputs <- sequences(4)],
        ?assertEqual(round(math:pow(length(?INPUTS), 4)), length(Runs))
    end}.

random_sequences_keep_the_invariants_test_() ->
    {timeout, 120, fun() ->
        _ = rand:seed(exsss, {3, 5, 7}),
        Inputs = list_to_tuple(?INPUTS),
        Runs = [run([element(rand:uniform(tuple_size(Inputs)), Inputs) || _ <- lists:seq(1, 30)])
                || _ <- lists:seq(1, 3000)],
        %% The runs reach every end: the firmware's, a refusal and the deadline.
        ?assert(lists:sum([length(Ended) || #model{ended = Ended} <- Runs]) > 3000),
        ?assert(lists:sum([Timeouts || #model{timeouts = Timeouts} <- Runs]) > 300),
        ?assert(lists:sum([Aborts || #model{aborts = Aborts} <- Runs]) > 300)
    end}.

sequences(0) -> [[]];
sequences(N) -> [[Input | Rest] || Input <- ?INPUTS, Rest <- sequences(N - 1)].

%% The radio started, the inputs, then the drain: every request answered, and a scan still
%% in flight taken to its deadline; then every scan has ended exactly once and every
%% timed-out scan whose escan went has been aborted once.
run(Inputs) ->
    Model = lists:foldl(fun input/2, #model{}, [start, reply_ok, reply_ok | Inputs]),
    Drained = drain(Model),
    case Drained of
        #model{stopped = true} -> ok;
        #model{scan = none, asked = none, owed = Owed, aborts = Aborts, ended = Ended} ->
            ?assertEqual(Owed, Aborts),
            ?assertEqual(length(Ended), length(lists:usort(Ended)))
    end,
    Drained.

drain(#model{stopped = true} = Model) -> Model;
drain(#model{asked = {_, _}} = Model) -> drain(input(reply_ok, Model));
drain(#model{scan = {_, _, _}} = Model) -> drain(input(deadline, Model));
drain(Model) -> Model.

input(_Input, #model{stopped = true} = Model) ->
    Model;
input(start, #model{radio = down} = Model) ->
    feed({request, {start, <<"DE">>}}, Model#model{radio = starting});
input(scan, #model{radio = up, scan = none, last_id = Last, now = Now} = Model) ->
    Ref = make_ref(),
    Id = Last rem 16#ffff + 1,
    feed({request, {scan, Ref, #{ssids => []}}}, Model#model{scan = {Ref, Id, Now + ?SCAN_MS}, last_id = Id});
input(credit, #model{spent = Spent} = Model) when Spent > 0 ->
    feed({request, {credit, Spent}}, Model#model{credit = Model#model.credit + Spent, spent = 0});
input(over_credit, #model{spent = Spent} = Model) ->
    feed({request, {credit, Spent + 3}}, Model#model{credit = ?CREDIT, spent = 0});
input(reply_ok, #model{asked = {_, Buffer}} = Model) ->
    feed(?OK, Model#model{asked = none, answering = Buffer});
input(reply_error, #model{asked = {Name, Buffer}} = Model) ->
    feed({reply, {error, -7}}, Model#model{asked = none, answering = Buffer, stopped = Name =:= up});
input(partial, #model{scan = {_, Id, _}} = Model) ->
    feed({escan_result, ?PARTIAL, {Id, [bss(1), bss(2)]}}, Model);
input(partial_stale, #model{last_id = Last} = Model) when Last > 1 ->
    feed({escan_result, ?PARTIAL, {Last - 1, [bss(1)]}}, Model);
input(echo, Model) ->
    feed({escan_result, ?ABORT, {0, []}}, Model);
input(success, #model{scan = {_, Id, _}} = Model) ->
    feed({escan_result, ?SUCCESS, {Id, [bss(3)]}}, Model);
input(abort, #model{scan = {_, Id, _}} = Model) ->
    feed({escan_result, ?ABORT, {Id, []}}, Model);
input(other_status, #model{scan = {_, Id, _}} = Model) ->
    feed({escan_result, 6, {Id, [bss(4)]}}, Model);
input(dropped, Model) ->
    feed({escan_result, ?SUCCESS, {drop, bss_length}}, Model);
input(deadline, #model{scan = {_, _, Due}, now = Now} = Model) ->
    feed(deadline, Model#model{now = max(Now, Due)});
input(deadline, Model) ->
    feed(deadline, Model);
input(tick, #model{now = Now} = Model) ->
    feed({escan_result, 3, {drop, bss_chanspec}}, Model#model{now = Now + ?SCAN_MS div 3});
input(_NotNow, Model) ->
    Model.

%% One input to the core, its effects checked one by one against the model.
feed(Input, #model{mlme = Mlme, now = Now, stopped = Stopping} = Model) ->
    case erx_bwfm_mlme:next(Input, Now, Mlme) of
        {[], {stop, Why}, _} ->
            ?assert(Stopping),
            ?assertMatch({control, up, _}, Why),
            Model;
        {Effects, done, Next} ->
            ?assertNot(Stopping),
            Fed = lists:foldl(fun(Effect, M) -> effect(Effect, Input, M) end, Model#model{mlme = Next}, Effects),
            Fed#model{answering = none}
    end.

effect({request, Kind, Name, Buffer}, _Input, #model{asked = none} = Model) ->
    escan(Kind, Name, Buffer, Model#model{asked = {Name, Buffer}});
effect({indicate, started}, _Input, #model{radio = starting} = Model) ->
    Model#model{radio = up};
effect({indicate, {start_refused, _}}, _Input, #model{radio = starting} = Model) ->
    Model#model{radio = down};
effect({deadline, Due}, {request, {scan, Ref, _}}, #model{scan = {Ref, _, Due}} = Model) ->
    Model;
effect({indicate, {scan_result, Ref, _}}, {escan_result, _, {Id, _}},
       #model{scan = {Ref, Id, _}, credit = Credit, spent = Spent} = Model) ->
    ?assert(Credit > 0),
    Model#model{credit = Credit - 1, spent = Spent + 1};
effect({indicate, {scan_end, Ref, End}}, Input, #model{scan = {Ref, Id, Due}, ended = Ended} = Model) ->
    ?assert(ends(End, Input, Id, Due, Model)),
    ?assertNot(lists:member(Ref, Ended)),
    TimedOut = case End of timeout -> 1; _ -> 0 end,
    Owed = case End =:= timeout andalso lists:member(Id, Model#model.sent) of
               true -> 1;
               false -> 0
           end,
    Model#model{scan = none, ended = [Ref | Ended], owed = Model#model.owed + Owed,
                timeouts = Model#model.timeouts + TimedOut}.

%% Whether End may end the scan of sync id Id on Input.
ends(ok, {escan_result, ?SUCCESS, {Id, _}}, Id, _Due, _Model) -> true;
ends(aborted, {escan_result, ?ABORT, {Id, _}}, Id, _Due, _Model) -> true;
ends(aborted, {reply, {error, _}}, Id, _Due, #model{answering = <<_:6/binary, Id:16/little, _/binary>>}) -> true;
ends(timeout, _Input, _Id, Due, #model{now = Now}) -> Now >= Due;
ends(_End, _Input, _Id, _Due, _Model) -> false.

%% A request's escan: sync id 0 only for the abort, with the one chanspec 0xffff; every
%% other one records its sync id as sent.
escan(set, escan, Buffer, #model{aborts = Aborts, sent = Sent} = Model) ->
    case Buffer of
        <<_:6/binary, 0:16, _:(68 - 8)/binary, 1:16/little, 0:16, 16#ffff:16/little>> ->
            Model#model{aborts = Aborts + 1};
        <<_:6/binary, Id:16/little, _/binary>> ->
            ?assertNotEqual(0, Id),
            Model#model{sent = [Id | Sent]}
    end;
escan(_Kind, _Name, _Buffer, Model) ->
    Model.

%%% Helpers

%% A core whose credit the station has granted, as it does at the chip's first description.
granted() ->
    {[], done, Mlme} = erx_bwfm_mlme:next({request, {credit, ?CREDIT}}, 0, erx_bwfm_mlme:new()),
    Mlme.

next(Input, Mlme) ->
    {Effects, done, Next} = erx_bwfm_mlme:next(Input, 0, Mlme),
    {Effects, Next}.

feed_all(Inputs, Mlme) ->
    lists:foldl(fun(Input, {Seen, M}) -> {More, Next} = next(Input, M), {Seen ++ More, Next} end, {[], Mlme}, Inputs).

%% A scan of sync id 1 started at 0, its escan answered.
scanning() ->
    Ref = make_ref(),
    {_, M1} = next({request, {scan, Ref, #{ssids => []}}}, granted()),
    {[], M2} = next(?OK, M1),
    {Ref, M2}.

%% The escan's fixed part under sync id Id, of Type, with Channels and Ssids counted.
params(Id, Type, Channels, Ssids) ->
    <<1:32/little, 1:16/little, Id:16/little, 0:(36 * 8), 16#ffffffffffff:48, 2, Type,
      16#ffffffff:32, 16#ffffffff:32, 16#ffffffff:32, 16#ffffffff:32, Channels:16/little, Ssids:16/little>>.

%% OpenBSD's abort: the fixed part and the one chanspec, 74 bytes (bwfm.c:2265-2288).
abort() ->
    <<(params(0, ?ERX_BWFM_SCAN_TYPE_PASSIVE, 1, 0))/binary, 16#ffff:16/little>>.

bss(N) ->
    #{bssid => <<2, 0, 0, 0, 0, N>>, ssid => <<"net">>, signal => -40 - N, noise => -90, channel => 6,
      beacon => 100, capability => 16#0401, rates => <<16#82, 16#84>>, elements => <<0, 3, "net">>,
      security => open, h2e => false}.

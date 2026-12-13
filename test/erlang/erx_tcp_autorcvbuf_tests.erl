%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause
%%
%% Receive-buffer autosizing (erx_tcp_autorcvbuf), against a literal model of FreeBSD's
%% tcp_autorcvbuf (tcp_input.c:1465-1487), the period output starts (tcp_output.c:852-855)
%% and sbreserve's bound (uipc_sockbuf.c:659), with its bounds exact, the grant's answers
%% through the step, and the grant's `buffers` limit.

-module(erx_tcp_autorcvbuf_tests).

-include_lib("eunit/include/eunit.hrl").
-include("erx_tcp.hrl").
-include("erx_tcp_wire.hrl").

-define(T0, 1000000000).
-define(ISS, 1000).
%% FreeBSD's defaults: sb_max_adj for sb_max 2 MiB (uipc_sockbuf.c:66-69) and
%% tcp_autorcvbuf_max (tcp_input.c:222).
-define(SB_MAX_ADJ_DEFAULT, 1864135).
-define(AUTORCVBUF_MAX, 8388608).
%% The receive buffer an accepted connection starts with (tcp_recvspace) and the largest
%% autosizing reaches from it: the last growth by half at or under sb_max_adj.
-define(RECVSPACE, 65536).
-define(LARGEST, 1679616).

ctx(Ms) -> #tcp_ctx{now = ?T0 + Ms * 1000, credit = 64, mtu = 1500, loopback = false}.

%% A connection whose receive buffer is Hiwat and whose smoothed RTT is RttMs, none for 0.
tcb(Hiwat) -> tcb(Hiwat, 10).
tcb(Hiwat, RttMs) ->
    T = erx_tcp_user:new(#{family => inet, local => {<<10, 0, 0, 1>>, 4000},
                           remote => {<<10, 0, 0, 2>>, 80}, iss => ?ISS, ts_offset => 7,
                           cc => erx_tcp_cc_newreno, loss => erx_tcp_loss_dupack,
                           snd_hiwat => 32768, rcv_hiwat => Hiwat,
                           gen => erx_net_rand:new(<<0:128>>), now => ?T0}),
    Rtt = case RttMs of
              0 -> erx_tcp_rtt:new();
              _ -> erx_tcp_rtt:sample(erx_tcp_rtt:new(), RttMs, 0)
          end,
    T#tcb{rtt = Rtt}.

sent(T, Ms) -> erx_tcp_autorcvbuf:sent(T, ctx(Ms)).
recv(T, Ms, Len) -> erx_tcp_autorcvbuf:received(Len, T, ctx(Ms)).

%% One period: a segment sent at 0 ms, Bytes arriving at 1 ms, and an empty segment at
%% EndMs, which ends the period when EndMs is past half the smoothed RTT.
period(T, Bytes, EndMs) ->
    {T1, []} = recv(sent(T, 0), 1, Bytes),
    recv(T1, EndMs, 0).

asks(T, Bytes, EndMs) ->
    case period(T, Bytes, EndMs) of
        {_, [{reserve_buffer, rcv, Size}]} -> Size;
        {_, []} -> none
    end.

%% A bulk period: the whole buffer arrived within it.
bulk(#tcb{rcv_hiwat = Hiwat} = T) -> period(T, Hiwat, 6).

%% --- The rule's bounds, each exact ---

%% tcp_input.c:1474: more than 3/8 of the buffer arrived; the buffer grows by half.
grows_past_three_eighths_test() ->
    ?assertEqual(?RECVSPACE * 3 div 2, asks(tcb(?RECVSPACE), 24577, 6)),
    ?assertEqual(none, asks(tcb(?RECVSPACE), 24576, 6)).

%% tcp_input.c:1472-1473: the period ends only after more than half the smoothed RTT; the
%% segment that ends it does not count in it.
period_lasts_past_half_the_srtt_test() ->
    ?assertEqual(none, asks(tcb(?RECVSPACE, 10), 30000, 5)),
    ?assertEqual(98304, asks(tcb(?RECVSPACE, 10), 30000, 6)),
    {T, []} = period(tcb(?RECVSPACE, 10), 24576, 5),
    ?assertMatch({_, []}, recv(T, 6, 1)),
    {T1, []} = recv(T, 5, 1),
    ?assertMatch({_, [{reserve_buffer, rcv, 98304}]}, recv(T1, 6, 0)).

%% No smoothed RTT, or no segment sent to start a period, makes no decision: the bytes only
%% count, and those that arrived before the period started count in it.
no_decision_without_srtt_or_period_test() ->
    ?assertEqual(none, asks(tcb(?RECVSPACE, 0), 65536, 1000)),
    {T1, []} = recv(tcb(?RECVSPACE), 0, 30000),
    ?assertMatch({_, []}, recv(T1, 1000, 0)),
    ?assertMatch({_, [{reserve_buffer, rcv, 98304}]}, recv(sent(T1, 1), 7, 0)).

%% A segment sent while a period runs does not restart it.
sent_keeps_a_running_period_test() ->
    {T, []} = recv(sent(tcb(?RECVSPACE), 0), 1, 30000),
    ?assertMatch({_, [{reserve_buffer, rcv, 98304}]}, recv(sent(T, 4), 6, 0)).

%% A decision starts afresh: the next period counts from zero and waits for a segment sent.
decision_starts_a_new_period_test() ->
    {T, [_]} = bulk(tcb(?RECVSPACE)),
    ?assertMatch({_, []}, recv(T, 100, 30000)),
    ?assertEqual(none, asks(T#tcb{rcv_hiwat = 98304}, 36864, 6)),
    ?assertEqual(147456, asks(T#tcb{rcv_hiwat = 98304}, 36865, 6)).

%% sbreserve refuses past sb_max_adj (uipc_sockbuf.c:659), which turns autosizing off: the
%% largest buffer is the last growth at or under it, and nothing is asked after.
stops_at_the_largest_buffer_test() ->
    ?assertEqual(?LARGEST, asks(tcb(?LARGEST * 2 div 3), ?LARGEST, 6)),
    {T, []} = bulk(tcb(?LARGEST)),
    ?assertEqual(none, asks(T#tcb{rcv_hiwat = ?RECVSPACE}, ?RECVSPACE, 6)).

%% tcp_input.c:1475: a buffer at tcp_autorcvbuf_max grows no more, and autosizing stays on.
nothing_past_the_autosizing_max_test() ->
    {T, []} = bulk(tcb(?AUTORCVBUF_MAX)),
    ?assertEqual(98304, asks(T#tcb{rcv_hiwat = ?RECVSPACE}, ?RECVSPACE, 6)).

%% A connection that can receive no more asks nothing, and autosizing stays on.
nothing_once_receiving_is_shut_test() ->
    {T, []} = bulk((tcb(?RECVSPACE))#tcb{rcv_closed = true}),
    ?assertEqual(98304, asks(T#tcb{rcv_closed = false}, ?RECVSPACE, 6)).

%% Growth only grows: every size asked is above the buffer and at most sb_max_adj.
never_shrinks_test() ->
    Asked = [{H, asks(tcb(H), H, 6)} || H <- [2, 8, 1000, 33304, ?RECVSPACE, 66608, 1 bsl 20, 1119744]],
    ?assertEqual([], [{H, A} || {H, A} <- Asked, not (A > H andalso A =< ?SB_MAX_ADJ_DEFAULT)]).

%% --- Through the step ---

est(Hiwat) ->
    (tcb(Hiwat))#tcb{state = established, irs = 5000, rcv_nxt = 5001, rcv_adv = 5001 + Hiwat,
                     last_ack_sent = 5001, rcv_wnd = Hiwat, snd_una = ?ISS + 1,
                     snd_nxt = ?ISS + 1, snd_max = ?ISS + 1, wscale = {6, 6}, ts = off,
                     sack = off, sendlog = erx_tcp_sendlog:new(?ISS + 1)}.

%% N full-size in-order segments from Seq.
data(Seq, N) ->
    [{#tcp{sport = 80, dport = 4000, seq = erx_tcp_seq:wire(Seq + I * 1448),
           ack = erx_tcp_seq:wire(?ISS + 1), flags = ?TH_ACK, win = 1000, urp = 0,
           opts = #tcp_opts{}}, binary:copy(<<"x">>, 1448), 0, unicast}
     || I <- lists:seq(0, N - 1)].

%% In-order data on the fast path ends the period its ACK started and asks the grant; the
%% grant's answer sets the buffer and its step advertises the larger window, and a refusal
%% turns autosizing off.
the_fast_path_asks_and_the_answer_is_stepped_test() ->
    {T1, A1} = erx_tcp:step({segments, data(5001, 20)}, est(?RECVSPACE), ctx(0)),
    ?assertMatch([_ | _], [S || {transmit, S} <- A1]),
    ?assertEqual([], [R || {reserve_buffer, _, _} = R <- A1]),
    {T2, A2} = erx_tcp:step({segments, data(5001 + 20 * 1448, 1)}, T1, ctx(6)),
    ?assertEqual([{reserve_buffer, rcv, 98304}], [R || {reserve_buffer, _, _} = R <- A2]),
    {T3, A3} = erx_tcp:step({buffer, rcv, 98304}, T2, ctx(6)),
    ?assertEqual(98304, T3#tcb.rcv_hiwat),
    [{#tcp{win = Win}, _, _} | _] = lists:append([S || {transmit, S} <- A3]),
    ?assert(Win bsl 6 >= 98304 - 21 * 1448),
    {T4, _} = erx_tcp:step({buffer, rcv, refused}, T2, ctx(6)),
    ?assertEqual(?RECVSPACE, T4#tcb.rcv_hiwat),
    ?assertEqual(none, asks(T4, ?RECVSPACE, 6)).

%% --- The grant's `buffers` limit (erx_net_grant_core) ---

%% Grows connection Socket's receive buffer, one bulk period at a time, while it asks;
%% each size asked is reserved at the grant first, and a refusal is stepped as the
%% connection steps it. Returns the connection, the sizes reserved and the grant.
grow(T, Socket, Token, Sockets) -> grow(T, Socket, Token, Sockets, []).
grow(T0, Socket, Token, Sockets0, Sizes) ->
    case bulk(T0) of
        {T, []} ->
            {T, lists:reverse(Sizes), Sockets0};
        {T, [{reserve_buffer, rcv, Bytes}]} ->
            case erx_net_grant_core:reserve(Socket, Token, rcv, Bytes, Sockets0) of
                {ok, Sockets} ->
                    grow(T#tcb{rcv_hiwat = Bytes}, Socket, Token, Sockets, [Bytes | Sizes]);
                {error, enobufs} ->
                    %% Refused, the connection asks no more.
                    {T1, _} = erx_tcp:step({buffer, rcv, refused}, T, ctx(6)),
                    {T2, []} = bulk(T1),
                    {T2, lists:reverse(Sizes), Sockets0}
            end
    end.

open_sockets(N, Sockets0) -> open_sockets(N, 1, Sockets0).

%% N connections opened at the initial buffers, numbered from First.
open_sockets(N, First, Sockets0) ->
    lists:foldl(fun(I, {Tokens, S0}) ->
                        Token = make_ref(),
                        {ok, S} = erx_net_grant_core:open(I, Token, #{snd => 32768, rcv => ?RECVSPACE, heap => 0}, S0),
                        {Tokens#{I => Token}, S}
                end, {#{}, Sockets0}, lists:seq(First, First + N - 1)).

%% A connection alone grows through every step to the largest buffer, each reserved.
one_connection_reaches_the_largest_buffer_test() ->
    {ok, S0} = erx_net_grant_core:new(#{}),
    {#{1 := Token}, S1} = open_sockets(1, S0),
    {T, Sizes, S} = grow(tcb(?RECVSPACE), 1, Token, S1),
    ?assertEqual([98304, 147456, 221184, 331776, 497664, 746496, 1119744, ?LARGEST], Sizes),
    ?assertEqual(?LARGEST, T#tcb.rcv_hiwat),
    ?assertEqual(16777216 - 32768 - ?LARGEST, erx_net_grant_core:room(S)).

%% httpd's 64 connections at their initial buffers fit the default 16 MiB, and growth may
%% take half of it: five grow to the largest buffer, the sixth is refused partway and stops
%% asking, and the half kept for opens is still free.
grant_limit_bounds_growth_across_connections_test() ->
    {ok, S0} = erx_net_grant_core:new(#{}),
    {Tokens, S1} = open_sockets(64, S0),
    ?assertEqual(16777216 - 64 * (32768 + ?RECVSPACE), erx_net_grant_core:room(S1)),
    {Ends, S} = lists:mapfoldl(fun(I, Sk0) ->
                                       {T, _, Sk} = grow(tcb(?RECVSPACE), I, maps:get(I, Tokens), Sk0),
                                       {T#tcb.rcv_hiwat, Sk}
                               end, S1, lists:seq(1, 8)),
    ?assertEqual(lists:duplicate(5, ?LARGEST), lists:sublist(Ends, 5)),
    ?assert(lists:all(fun(H) -> H < ?LARGEST end, lists:nthtail(5, Ends))),
    ?assert(erx_net_grant_core:room(S) >= 16777216 - 64 * (32768 + ?RECVSPACE) - 16777216 div 2).

%% Connection I's send buffer grown by send autosizing, one step at a time while it asks,
%% each size reserved at the grant first; a refusal is stepped and ends it.
grow_send(Hiwat, I, Token, Sockets0) ->
    Big = binary:copy(<<"x">>, ?SB_MAX_ADJ_DEFAULT),
    T0 = tcb(?RECVSPACE),
    #tcb{ccv = Ccv} = T0,
    T = T0#tcb{state = established, snd_una = ?ISS + 1, snd_nxt = ?ISS + 1, snd_max = ?ISS + 1,
               snd_wnd = 4 * ?SB_MAX_ADJ_DEFAULT, max_sndwnd = 4 * ?SB_MAX_ADJ_DEFAULT,
               ccv = Ccv#ccv{cwnd = 4 * ?SB_MAX_ADJ_DEFAULT}, snd_hiwat = Hiwat,
               sndbuf = erx_tcp_sndbuf:append(erx_tcp_sndbuf:new(), binary:part(Big, 0, Hiwat))},
    case erx_tcp_output:sndbuf_autoscale(T, ctx(0)) of
        {_, []} ->
            {Hiwat, Sockets0};
        {_, [{reserve_buffer, snd, Bytes}]} ->
            case erx_net_grant_core:reserve(I, Token, snd, Bytes, Sockets0) of
                {ok, Sockets} -> grow_send(Bytes, I, Token, Sockets);
                {error, enobufs} -> {Hiwat, Sockets0}
            end
    end.

%% Ten connections grown both ways by remote peers, as far as the grant lets them, leave
%% the half of the default 16 MiB kept for opens: 75 more connections at the initial
%% buffers still open, where without the half the grown ten would have filled the grant.
grown_connections_leave_room_for_opens_test() ->
    {ok, S0} = erx_net_grant_core:new(#{}),
    {Tokens, S1} = open_sockets(10, S0),
    S2 = lists:foldl(fun(I, Sk0) ->
                             Token = maps:get(I, Tokens),
                             {_, _, Sk1} = grow(tcb(?RECVSPACE), I, Token, Sk0),
                             {_, Sk} = grow_send(32768, I, Token, Sk1),
                             Sk
                     end, S1, lists:seq(1, 10)),
    ?assert(erx_net_grant_core:room(S2) < 16777216 - 10 * (32768 + ?RECVSPACE) - 16777216 div 2 + ?LARGEST),
    {_, S3} = open_sockets(75, 100, S2),
    ?assert(erx_net_grant_core:room(S3) >= 0).

%% --- Property: the module against a literal model of FreeBSD's rule ---

-define(ROUNDS, 300).
-define(EVENTS, 400).

model_agrees_test_() ->
    {timeout, 60, fun() -> [property(Seed) || Seed <- lists:seq(1, ?ROUNDS)] end}.

%% FreeBSD's state: SB_AUTOSIZE, rfbuf_ts (0 while no period runs), rfbuf_cnt, sb_hiwat and
%% SBS_CANTRCVMORE.
-record(m, {auto = true, ts = 0, cnt = 0, hiwat, closed = false}).

property(Seed) ->
    _ = rand:seed(exsss, {Seed, 16#a5, 16#3c}),
    Hiwat = pick([2, 1000, 33304, ?RECVSPACE, 66608, 1119744, ?LARGEST, ?AUTORCVBUF_MAX]),
    RttMs = pick([0, 1, 2, 10, 37]),
    Events = events(?EVENTS, 1, []),
    %% The grant's answers, taken in order by each size asked of it.
    Answers = [rand:uniform(16) > 1 || _ <- lists:seq(1, ?EVENTS)],
    T0 = tcb(Hiwat, RttMs),
    Srtt = erx_tcp_rtt:srtt(T0#tcb.rtt),
    Model = run_model(Events, #m{hiwat = Hiwat}, Srtt, Answers, []),
    Module = run_module(Events, T0, Answers, []),
    ?assertEqual({Seed, Model}, {Seed, Module}).

pick(List) -> lists:nth(rand:uniform(length(List)), List).

%% Events at non-decreasing times from 1 ms: a segment sent, data received, or receiving
%% shut (rarely).
events(0, _, Acc) ->
    lists:reverse(Acc);
events(N, Ms0, Acc) ->
    Ms = Ms0 + rand:uniform(8) - 1,
    Event = case rand:uniform(100) of
                R when R =< 30 -> {sent, Ms};
                R when R =< 99 -> {recv, Ms, rand:uniform(65536) - 1};
                _ -> {shut, Ms}
            end,
    events(N - 1, Ms, [Event | Acc]).

%% The trace both give: per event, the size asked of the grant (none when nothing is) and
%% the buffer after the answer.
run_model([], _, _, _, Trace) ->
    lists:reverse(Trace);
run_model([{sent, Ms} | Rest], #m{auto = Auto, ts = Ts} = M, Srtt, Answers, Trace) ->
    M1 = case Auto andalso Ts =:= 0 of
             true -> M#m{ts = Ms};
             false -> M
         end,
    run_model(Rest, M1, Srtt, Answers, [{none, M1#m.hiwat} | Trace]);
run_model([{shut, _} | Rest], M, Srtt, Answers, Trace) ->
    run_model(Rest, M#m{closed = true}, Srtt, Answers, [{none, M#m.hiwat} | Trace]);
run_model([{recv, Ms, Len} | Rest], #m{auto = Auto, ts = Ts, cnt = Cnt, hiwat = Hiwat} = M,
          Srtt, Answers, Trace) ->
    {NewSize, M1} =
        case Auto andalso Srtt =/= 0 andalso Ts =/= 0 andalso Ms - Ts > (Srtt bsr 5) div 2 of
            true ->
                Size = case Cnt > Hiwat div 2 div 4 * 3 andalso Hiwat < ?AUTORCVBUF_MAX of
                           true -> min(Hiwat + Hiwat div 2, ?AUTORCVBUF_MAX);
                           false -> 0
                       end,
                {Size, M#m{ts = 0, cnt = 0}};
            false ->
                {0, M#m{cnt = Cnt + Len}}
        end,
    %% sbreserve_locked: refused past sb_max_adj before the grant is asked.
    {Asked, M2, Answers1} =
        if
            M1#m.closed; NewSize =:= 0 -> {none, M1, Answers};
            NewSize > ?SB_MAX_ADJ_DEFAULT -> {none, M1#m{auto = false}, Answers};
            hd(Answers) -> {NewSize, M1#m{hiwat = NewSize}, tl(Answers)};
            true -> {NewSize, M1#m{auto = false}, tl(Answers)}
        end,
    run_model(Rest, M2, Srtt, Answers1, [{Asked, M2#m.hiwat} | Trace]).

run_module([], _, _, Trace) ->
    lists:reverse(Trace);
run_module([{sent, Ms} | Rest], T0, Answers, Trace) ->
    T = sent(T0, Ms),
    run_module(Rest, T, Answers, [{none, T#tcb.rcv_hiwat} | Trace]);
run_module([{shut, _} | Rest], T, Answers, Trace) ->
    run_module(Rest, T#tcb{rcv_closed = true}, Answers, [{none, T#tcb.rcv_hiwat} | Trace]);
run_module([{recv, Ms, Len} | Rest], T0, Answers, Trace) ->
    case recv(T0, Ms, Len) of
        {T, []} ->
            run_module(Rest, T, Answers, [{none, T#tcb.rcv_hiwat} | Trace]);
        {T, [{reserve_buffer, rcv, Bytes}]} ->
            %% The grant's answer as erx_tcp dispatches it, without the step's output, which
            %% the model leaves out.
            T1 = case hd(Answers) of
                     true -> T#tcb{rcv_hiwat = Bytes};
                     false -> erx_tcp_autorcvbuf:refused(T)
                 end,
            run_module(Rest, T1, tl(Answers), [{Bytes, T1#tcb.rcv_hiwat} | Trace])
    end.

%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_tcp_send_credit_tests).
-moduledoc """
Send credit (docs/design-network-stack.md, "Send credit"), both sides.

The socket process's side is a protocol state machine, so it is explored exhaustively:
from a fresh erx_gen_tcp_core every event the protocol allows (a send call, a grant of
credit, a send's deadline, `shutdown(S, write)`, `close/1`, the socket's end and the
reply to a request in flight) is applied in every order, every reachable pair of core
and model state once, and after each event the model checks that the pieces stay within
the credit granted, that no byte follows the write side's shutdown or the close, that
each caller is answered once, and that the stream holds exactly the bytes each caller
was told went: all of a send answered `ok`, none of the `Rest` of a send answered
`{error, {timeout, Rest}}`.

The connection's side is erx_tcp's grant rule: its whole high watermark at once, again
at half of it, at once when nothing will free room, never past the buffer, and a piece
past the credit or after the write side's shutdown aborting the connection.
""".

-include_lib("eunit/include/eunit.hrl").
-include("erx_tcp.hrl").
-include("erx_tcp_wire.hrl").

-define(SOCK, {'$inet', erx_gen_tcp, self()}).
-define(T0, 1000000000).

%% --- The socket process, exhaustively ------------------------------------------------

%% What the connection has seen and each caller was told. `stream` is the bytes in the
%% order the pieces went; `granted` the credit given; `callers` the sends called, in call
%% order, each `{From, Data}`; `answers` the answer each caller got.
-record(model, {stream = <<>> :: binary(),
                granted = 0 :: non_neg_integer(),
                shut = false :: boolean(),
                callers = [] :: [{atom(), binary()}],
                answers = #{} :: #{term() => term()},
                timers = [] :: [atom()],
                pending = [] :: [non_neg_integer()],
                grants = 0 :: non_neg_integer(),
                shutdown = false :: boolean(),
                closed = false :: boolean(),
                ended = false :: boolean(),
                stopped = false :: boolean()}).

%% Two sends, each of its own byte so the stream says whose bytes it holds.
-define(SENDS, [{s1, <<"aaaa">>}, {s2, <<"bbb">>}]).
-define(GRANTS, [1, 3]).
-define(MAX_GRANTS, 3).

exhaustive_test_() ->
    {timeout, 300,
     [{"deadline answers the rest", fun() -> explore(false) end},
      {"deadline closes the socket", fun() -> explore(true) end}]}.

explore(Close) ->
    {ok, Own, []} = erx_gen_tcp_core:options([binary, {active, false}, {send_timeout, 1000},
                                              {send_timeout_close, Close}]),
    {Core, _ReceiveCredit} = erx_gen_tcp_core:new(?SOCK, Own),
    Seen = walk([{Core, #model{}}], #{}),
    %% The walk reached the states that matter: every caller answered `ok`, a send timed
    %% out with part of it sent, and a send closed behind its first byte.
    Models = [M || {_, M} <- maps:keys(Seen)],
    ?assert(lists:any(fun(#model{answers = A}) -> map_get(s1, A, x) =:= ok andalso map_get(s2, A, x) =:= ok end,
                      Models)),
    ?assert(lists:any(fun(#model{stream = S, answers = A}) ->
                              S =:= <<"a">> andalso map_get(s1, A, x) =/= x
                      end, Models)).

map_get(Key, Map, Default) -> maps:get(Key, Map, Default).

walk([], Seen) ->
    Seen;
walk([State | Rest], Seen) when is_map_key(State, Seen) ->
    walk(Rest, Seen);
walk([{Core, Model} = State | Rest], Seen) ->
    Next = [apply_event(Event, Core, Model) || Event <- events(Model)],
    walk(Next ++ Rest, Seen#{State => true}).

events(#model{stopped = true}) ->
    [];
events(#model{callers = Callers, timers = Timers, pending = Pending, grants = Grants,
              shutdown = Shutdown, closed = Closed, ended = Ended}) ->
    [{call, From, {send, Data}} || {From, Data} <- lists:sublist(lists:nthtail(length(Callers), ?SENDS), 1)]
        ++ [{push, {ok, {credit, G}}} || G <- ?GRANTS, Grants < ?MAX_GRANTS]
        ++ [{send_timeout, From} || From <- Timers]
        ++ [{call, shut, {shutdown, write}} || not Shutdown]
        ++ [{call, closer, close} || not Closed]
        ++ [{push, {ok, {error, econnreset}}} || not Ended]
        ++ [{push, {ok, {reply, N, ok}}} || N <- Pending].

apply_event(Event, Core0, Model0) ->
    Model1 = event_seen(Event, Model0),
    {Core, Actions} = erx_gen_tcp_core:step(Event, Core0),
    Model = lists:foldl(fun(Action, M) -> act(Action, Event, M) end, Model1, Actions),
    check(Event, Model),
    {Core, Model}.

event_seen({call, From, {send, Data}}, #model{callers = C} = M) -> M#model{callers = C ++ [{From, Data}]};
event_seen({push, {ok, {credit, G}}}, #model{granted = Gr, grants = N} = M) -> M#model{granted = Gr + G, grants = N + 1};
event_seen({send_timeout, From}, #model{timers = T} = M) -> M#model{timers = T -- [From]};
event_seen({call, shut, _}, M) -> M#model{shutdown = true};
event_seen({call, closer, close}, M) -> M#model{closed = true};
event_seen({push, {ok, {error, _}}}, M) -> M#model{ended = true};
event_seen({push, {ok, {reply, N, _}}}, #model{pending = P} = M) -> M#model{pending = P -- [N]}.

act({send, Piece}, Event, #model{stream = S, shut = Shut} = M) ->
    ?assertEqual({Event, false}, {Event, Shut}),
    M#model{stream = <<S/binary, Piece/binary>>};
act({request, N, {shutdown, _}}, _Event, #model{pending = P} = M) ->
    M#model{shut = true, pending = P ++ [N]};
act({request, _N, close}, _Event, M) ->
    M#model{shut = true};
act({request, _N, Request}, Event, _M) ->
    erlang:error({unexpected_request, Event, Request});
act({reply, From, Answer}, Event, #model{answers = A} = M) ->
    ?assertEqual({Event, From, none}, {Event, From, maps:get(From, A, none)}),
    M#model{answers = A#{From => Answer}};
act({send_timer, From, cancel}, _Event, #model{timers = T} = M) ->
    M#model{timers = T -- [From]};
act({send_timer, From, _Ms}, _Event, #model{timers = T} = M) ->
    M#model{timers = T ++ [From]};
act({stop, _}, _Event, M) ->
    M#model{stopped = true};
act(_Other, _Event, M) ->
    M.

%% The stream is, caller by caller in call order, a prefix of each one's data: all of it
%% for a send answered `ok`, all but `Rest` for one answered `{error, {timeout, Rest}}`,
%% and a caller's bytes follow a shorter prefix of the one before only once that one was
%% answered otherwise.
check(Event, #model{stream = Stream, granted = Granted, callers = Callers, answers = Answers}) ->
    ?assert(byte_size(Stream) =< Granted, {Event, credit_exceeded, Stream, Granted}),
    Left = lists:foldl(fun({From, Data}, Rest) ->
                               <<Byte, _/binary>> = Data,
                               Len = run(Byte, Rest),
                               ?assert(Len =< byte_size(Data), {Event, From, too_many}),
                               case maps:get(From, Answers, none) of
                                   ok ->
                                       ?assertEqual({Event, From, byte_size(Data)}, {Event, From, Len});
                                   {error, {timeout, Unsent}} ->
                                       ?assertEqual({Event, From, Data},
                                                    {Event, From, <<(binary:part(Data, 0, Len))/binary, Unsent/binary>>});
                                   _ ->
                                       ok
                               end,
                               binary:part(Rest, Len, byte_size(Rest) - Len)
                       end, Stream, Callers),
    ?assertEqual({Event, <<>>}, {Event, Left}).

run(Byte, <<Byte, Rest/binary>>) -> 1 + run(Byte, Rest);
run(_Byte, _) -> 0.

%% A grant that takes the credit outstanding past 2 MiB breaks the protocol: the socket
%% process aborts the socket rather than keep a count without end.
credit_past_two_mib_aborts_test() ->
    {ok, Own, []} = erx_gen_tcp_core:options([binary, {active, false}]),
    {C0, _} = erx_gen_tcp_core:new(?SOCK, Own),
    {C1, []} = erx_gen_tcp_core:step({push, {ok, {credit, 2097152}}}, C0),
    {_, Actions} = erx_gen_tcp_core:step({push, {ok, {credit, 1}}}, C1),
    ?assert(lists:member({count, credit}, Actions)),
    ?assertMatch([{request, _, close}], [A || {request, _, _} = A <- Actions]).

%% A send whose credit covers it is answered after its pieces, with no reply from the
%% connection; one past the credit waits with the rest, and nothing past the credit goes.
a_slow_reader_blocks_the_sender_test() ->
    {ok, Own, []} = erx_gen_tcp_core:options([binary, {active, false}]),
    {C0, _} = erx_gen_tcp_core:new(?SOCK, Own),
    {C1, []} = erx_gen_tcp_core:step({push, {ok, {credit, 4}}}, C0),
    {C2, A2} = erx_gen_tcp_core:step({call, f1, {send, <<"abcdef">>}}, C1),
    ?assertEqual([{send, <<"abcd">>}], A2),
    {C3, A3} = erx_gen_tcp_core:step({call, f2, {send, <<"g">>}}, C2),
    ?assertEqual([], A3),
    {_, A4} = erx_gen_tcp_core:step({push, {ok, {credit, 3}}}, C3),
    ?assertEqual([{send, <<"ef">>}, {reply, f1, ok}, {send, <<"g">>}, {reply, f2, ok}], A4).

%% --- The connection's grant ----------------------------------------------------------

ctx(Now) -> #tcp_ctx{now = Now, credit = 64, mtu = 1500, loopback = false}.

established() ->
    T = erx_tcp_user:new(#{family => inet, local => {<<10, 0, 0, 1>>, 4000},
                           remote => {<<10, 0, 0, 2>>, 80}, iss => 1000, ts_offset => 7,
                           cc => erx_tcp_cc_newreno, loss => erx_tcp_loss_dupack,
                           snd_hiwat => 100, rcv_hiwat => 65536,
                           gen => erx_net_rand:new(<<0:128>>), now => ?T0}),
    Open = T#tcb{state = established, irs = 5000, rcv_nxt = 5001, rcv_adv = 5001 + 65536,
                 snd_una = 1001, snd_nxt = 1001, snd_max = 1001, snd_wnd = 65535,
                 max_sndwnd = 65535, snd_autosize = false,
                 sendlog = erx_tcp_sendlog:new(1001), wscale = {0, 0}, ts = off, sack = off},
    Open#tcb{ccv = (Open#tcb.ccv)#ccv{cwnd = 65535}}.

step(Event, Tcb) -> erx_tcp:step(Event, Tcb, ctx(?T0)).

grants(Actions) -> [B || {grant, B} <- Actions].

ack(Ack, Win) ->
    {segments, [{#tcp{sport = 80, dport = 4000, seq = 5001, ack = Ack, flags = ?TH_ACK, win = Win,
                      urp = 0, opts = #tcp_opts{}}, <<>>, 0, unicast}]}.

%% A fresh connection grants its whole high watermark; bytes within it go into the send
%% buffer and out, and no more is granted until the peer acknowledges half the buffer.
grant_at_half_the_buffer_test() ->
    {T1, A1} = step({user, {rcvd, 0}}, established()),
    ?assertEqual({[100], 100}, {grants(A1), T1#tcb.snd_credit}),
    {T2, A2} = step({user, {send, binary:copy(<<"a">>, 100)}}, T1),
    ?assertEqual({[], 0, 100}, {grants(A2), T2#tcb.snd_credit, erx_tcp_sndbuf:size(T2#tcb.sndbuf)}),
    %% A slow reader: a third acknowledged frees too little, and nothing is granted.
    {T3, A3} = step(ack(1031, 65535), T2),
    ?assertEqual({[], 0}, {grants(A3), T3#tcb.snd_credit}),
    {T4, A4} = step(ack(1051, 65535), T3),
    ?assertEqual({[50], 50}, {grants(A4), T4#tcb.snd_credit}).

%% With no credit outstanding a peer that offers a zero window, or that has acknowledged
%% everything sent, will free no room: whatever room the buffer has is granted.
grant_when_nothing_will_free_room_test() ->
    Held = (established())#tcb{sndbuf = erx_tcp_sndbuf:append(erx_tcp_sndbuf:new(), binary:copy(<<"h">>, 80)),
                               snd_una = 1001, snd_nxt = 1081, snd_max = 1081,
                               sendlog = erx_tcp_sendlog:new(1001)},
    {_, Open} = step({user, {rcvd, 0}}, Held),
    ?assertEqual([], grants(Open)),
    {T, Zero} = step({user, {rcvd, 0}}, Held#tcb{snd_wnd = 0}),
    ?assertEqual({[20], 20}, {grants(Zero), T#tcb.snd_credit}),
    %% Credit outstanding: the room is granted when a piece spends it or at half.
    ?assertEqual([], grants(element(2, step({user, {rcvd, 0}}, T)))).

%% A piece past the credit, or after the write side's shutdown, breaks the protocol: the
%% connection counts the break, aborts with a RST and pushes econnaborted.
over_hand_aborts_test() ->
    {T1, _} = step({user, {rcvd, 0}}, established()),
    {_, A2} = step({user, {send, binary:copy(<<"a">>, 101)}}, T1),
    ?assert(lists:member({count, send_credit}, A2)),
    ?assert(lists:member({notify, {error, econnaborted}}, A2)),
    ?assertEqual(finish, lists:last(A2)),
    ?assertMatch([_], [R || {transmit, [{#tcp{flags = F}, _, _}]} = R <- A2, F band ?TH_RST =/= 0]).

send_after_shutdown_aborts_test() ->
    {T1, _} = step({user, {rcvd, 0}}, established()),
    {T2, _} = step({user, {shutdown, {call, 1}, write}}, T1),
    {_, A3} = step({user, {send, <<"a">>}}, T2),
    ?assert(lists:member({count, send_credit}, A3)),
    ?assert(lists:member({notify, {error, econnaborted}}, A3)).

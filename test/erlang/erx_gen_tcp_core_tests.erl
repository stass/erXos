%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_gen_tcp_core_tests).
-moduledoc """
The socket protocol's pure parts (docs/design-network-stack.md, "The socket process",
"Message sizes", "Requests in flight"): erx_gen_tcp_core's step, and the checks of each
side, erx_sock_admit:push/4 and result/2 for the socket process and
erx_net_admit:request/4 for the connection. The core is driven with events and its
actions read back: a send is cut into pieces sent one at a time and in order, a second
send waits for the first, at most 64 requests are in flight, credit is granted at half
the target and at once for a recv that needs it, and a push past the credit or a reply
to no request aborts the socket.
""".

-include_lib("eunit/include/eunit.hrl").

-define(PIECE, 65536).
-define(SOCK, {'$inet', erx_gen_tcp, self()}).

new(Own) ->
    {Core, Actions} = erx_gen_tcp_core:new(?SOCK, maps:merge(own(), Own)),
    ?assertEqual([{credit, 65536}], Actions),
    Core.

%% A passive binary socket's options, the rest stock's defaults.
own() ->
    {ok, Own, []} = erx_gen_tcp_core:options([binary, {active, false}]),
    Own.

step(Event, Core) -> erx_gen_tcp_core:step(Event, Core).

call(From, Call, Core) -> step({call, From, Call}, Core).

reply(N, Result, Core) -> step({push, {ok, {reply, N, Result}}}, Core).

data(Bytes, Core) -> step({push, {ok, {data, [binary:copy(<<"d">>, Bytes)]}}}, Core).

requests(Actions) -> [{N, R} || {request, N, R} <- Actions].

credit(Bytes, Core) -> step({push, {ok, {credit, Bytes}}}, Core).

sends(Actions) -> [Piece || {send, Piece} <- Actions].

core_test_() ->
    [{"a send goes in pieces within the send credit", fun send_in_pieces/0},
     {"a second send waits for the first", fun second_send_waits/0},
     {"the end answers the send in progress, curated, and closes the rest", fun send_error/0},
     {"at most 64 requests are in flight", fun in_flight_bound/0},
     {"credit is granted again at half the target", fun credit_at_half_target/0},
     {"a waiting recv longer than the target is granted at once", fun recv_raises_target/0},
     {"a push past the credit aborts the socket", fun push_past_credit/0},
     {"a reply to no request aborts the socket", fun reply_to_nothing/0},
     {"a reply off its type aborts the socket", fun reply_off_type/0},
     {"active once and a count of one present one push", fun active_once/0},
     {"a recv that times out leaves what is held", fun recv_timeout_keeps/0},
     {"eof in active mode presents, closes and answers", fun eof_active/0},
     {"eof in active mode at exit_on_close false ends only the read side", fun eof_active_kept/0},
     {"the socket's exit is econnaborted", fun socket_down/0},
     {"after eof a passive socket sends until a recv meets the end", fun eof_passive/0},
     {"a recv meeting eof at exit_on_close false ends only the read side", fun eof_passive_kept/0},
     {"every recv waiting at a kept FIN is answered, a partial packet dropped", fun eof_waiting_kept/0},
     {"an error after once ran out waits for the owner to re-arm", fun once_spent_error/0},
     {"the socket's exit after a count ran out waits for the owner", fun count_spent_exit/0},
     {"an abort after once ran out waits for the owner", fun once_spent_abort/0},
     {"eof then closed after once ran out is one tcp_closed", fun once_spent_eof_closed/0},
     {"an error in passive mode waits for a recv", fun passive_error_recv/0},
     {"a waiting recv is answered einval when the socket turns active", fun recv_then_active/0},
     {"a recv timeout past the longest timer is einval", fun recv_timeout_bound/0},
     {"a delivery within one piece shares it, not a copy", fun one_piece_shared/0},
     {"a delivery across pieces joins them in order", fun pieces_joined/0},
     {"getstat counts pushes and sends and leaves out what it does not measure", fun getstat_counts/0}].

%% Each push of data is one delivery received and each send one sent, as each read and
%% each send is on stock's driver; a send counts when taken, before the connection
%% answers it. `recv_dvi` and `send_pend` are not measured, so not answered.
getstat_counts() ->
    Stats = fun(Core) -> {_, [{reply, f, {ok, S}}]} = call(f, {getstat, inet:stats()}, Core), S end,
    C0 = new(#{}),
    ?assertEqual([{recv_oct, 0}, {recv_cnt, 0}, {recv_max, 0}, {recv_avg, 0},
                  {send_oct, 0}, {send_cnt, 0}, {send_max, 0}, {send_avg, 0}], Stats(C0)),
    {C1, _} = data(10, C0),
    {C2, _} = data(5, C1),
    {C3, _} = call(f1, {send, <<"one">>}, C2),
    {C4, _} = call(f2, {send, <<"three">>}, C3),
    ?assertEqual([{recv_oct, 15}, {recv_cnt, 2}, {recv_max, 10}, {recv_avg, 7},
                  {send_oct, 8}, {send_cnt, 2}, {send_max, 5}, {send_avg, 4}], Stats(C4)).

send_in_pieces() ->
    {C0, []} = credit(2 * ?PIECE + 5, new(#{})),
    Data = binary:copy(<<"s">>, 2 * ?PIECE + 10),
    {C1, A1} = call(f1, {send, Data}, C0),
    %% Pieces of at most 64 KiB, cut also where the credit ends; the rest waits for credit.
    ?assertEqual([{send, binary:part(Data, 0, ?PIECE)}, {send, binary:part(Data, ?PIECE, ?PIECE)},
                  {send, binary:part(Data, 2 * ?PIECE, 5)}], A1),
    {_, A2} = credit(5, C1),
    ?assertEqual([{send, binary:part(Data, 2 * ?PIECE + 5, 5)}, {reply, f1, ok}], A2).

second_send_waits() ->
    {C1, []} = call(f1, {send, <<"one">>}, new(#{})),
    {C2, A2} = call(f2, {send, <<"two">>}, C1),
    ?assertEqual([], A2),
    %% Other calls are not held behind a waiting send.
    {C3, A3} = call(f3, peername, C2),
    ?assertEqual([{0, peername}], requests(A3)),
    {_, A4} = credit(6, C3),
    ?assertEqual([{send, <<"one">>}, {reply, f1, ok}, {send, <<"two">>}, {reply, f2, ok}], A4).

send_error() ->
    {C1, _} = call(f1, {send, <<"one">>}, new(#{})),
    {C2, _} = call(f2, {send, <<"next">>}, C1),
    {_, A} = step({push, {ok, {error, etimedout}}}, C2),
    ?assertEqual([{reply, f1, {error, etimedout}}, {request, 0, close}, {reply, f2, {error, closed}}], A),
    %% A reset is shown as closed, as gen_tcp_socket shows it without show_econnreset.
    {_, R} = step({push, {ok, {error, econnreset}}}, C2),
    ?assertMatch([{reply, f1, {error, closed}} | _], R).

in_flight_bound() ->
    C0 = new(#{}),
    {C1, A1} = lists:foldl(fun(I, {C, Acc}) -> {C2, A} = call({f, I}, sockname, C), {C2, Acc ++ A} end,
                           {C0, []}, lists:seq(1, 65)),
    ?assertEqual(lists:seq(0, 63), [N || {N, _} <- requests(A1)]),
    {_, A2} = reply(7, {ok, {{10, 0, 2, 15}, 4000}}, C1),
    ?assertEqual([{reply, {f, 8}, {ok, {{10, 0, 2, 15}, 4000}}}, {request, 64, sockname}], A2).

%% In active mode every push is presented at once; once the pushes reach half the target
%% the shortfall is granted, one credit message per half target.
credit_at_half_target() ->
    C0 = new(#{active => true}),
    {C1, A1} = data(30000, C0),
    ?assertEqual([], [A || {credit, _} = A <- A1]),
    ?assertMatch([{tell, {tcp, _, _}}], A1),
    {_, A2} = data(3000, C1),
    ?assertEqual([{credit, 33000}], [A || {credit, _} = A <- A2]).

recv_raises_target() ->
    C0 = new(#{}),
    {_, A} = call(f1, {recv, 200000, infinity}, C0),
    ?assertEqual([{credit, 200000 - 65536}], [A1 || {credit, _} = A1 <- A]),
    ?assertEqual({error, enomem}, element(3, hd(element(2, call(f2, {recv, 67108865, 0}, C0))))).

push_past_credit() ->
    C0 = new(#{active => true}),
    {C1, A} = data(65537, C0),
    ?assertMatch([{count, credit}, {tell, {tcp_error, _, econnaborted}}, {tell, {tcp_closed, _}},
                  {request, 0, close}], A),
    ?assertEqual({error, closed}, element(3, hd(element(2, call(f1, {send, <<"x">>}, C1))))).

reply_to_nothing() ->
    {_, A} = reply(5, ok, new(#{})),
    ?assertMatch([{count, reply} | _], A).

reply_off_type() ->
    {C1, _} = call(f1, peername, new(#{})),
    {_, A} = reply(0, {ok, {{10, 0, 2, 256}, 1}}, C1),
    ?assertMatch([{count, shape} | _], A),
    ?assert(lists:member({reply, f1, {error, closed}}, A)).

%% `once` goes passive without a word, as stock does; a count of 1 ends in
%% `{tcp_passive, S}`.
active_once() ->
    {_, N1} = data(100, new(#{active => 1})),
    ?assertMatch([{tell, {tcp, _, <<_:100/binary>>}}, {tell, {tcp_passive, _}}], N1),
    {C1, A1} = data(100, new(#{active => once})),
    ?assertMatch([{tell, {tcp, _, <<_:100/binary>>}}], A1),
    {C2, A2} = data(50, C1),
    ?assertEqual([], A2),
    {_, A3} = call(f1, {recv, 0, infinity}, C2),
    ?assertMatch([{reply, f1, {ok, <<_:50/binary>>}} | _], A3).

recv_timeout_keeps() ->
    {C1, A1} = call(f1, {recv, 100, 1000}, new(#{})),
    ?assertEqual([{recv_timer, 1000}], A1),
    {C2, _} = data(60, C1),
    {C3, A3} = step(recv_timeout, C2),
    ?assertEqual([{reply, f1, {error, timeout}}], A3),
    {_, A4} = call(f2, {recv, 0, 0}, C3),
    ?assertMatch([{reply, f2, {ok, <<_:60/binary>>}} | _], A4).

eof_active() ->
    {C1, _} = call(f1, {send, <<"x">>}, new(#{active => true})),
    {_, A} = step({push, {ok, eof}}, C1),
    ?assertMatch([{tell, {tcp_closed, _}}, {request, 0, close}, {reply, f1, {error, closed}}], A).

%% Under `{exit_on_close, false}` the FIN shown stops only reading, as inet_drv's
%% desc_close_read: the send in progress and later ones go on, a recv is answered
%% `{error, closed}`, and the connection's later end closes the socket unshown.
eof_active_kept() ->
    {C1, _} = call(f1, {send, <<"x">>}, new(#{active => true, exit_on_close => false})),
    {C2, A2} = step({push, {ok, eof}}, C1),
    ?assertMatch([{tell, {tcp_closed, _}}], A2),
    {C3, A3} = call(f2, {send, <<"y">>}, C2),
    ?assertEqual([], [R || {reply, _, _} = R <- A3]),
    {C4, _} = setopts(f3, [{active, false}], C3),
    ?assertMatch({_, [{reply, f4, {error, closed}}]}, call(f4, {recv, 0, infinity}, C4)),
    {C5, _} = setopts(f5, [{active, true}], C4),
    {_, A5} = step({push, {ok, {error, econnreset}}}, C5),
    ?assertEqual([], tells(A5)),
    ?assertMatch([{request, _, close}, {reply, _, {error, closed}}, {reply, _, {error, closed}}],
                 [A || A <- A5, element(1, A) =:= request orelse element(1, A) =:= reply]).

socket_down() ->
    {C1, _} = call(f1, {recv, 10, infinity}, new(#{})),
    {_, A} = step(socket_down, C1),
    ?assertMatch([{reply, f1, {error, econnaborted}} | _], A).

setopts(From, Opts, Core) -> call(From, {setopts, Opts}, Core).

tells(Actions) -> [Message || {tell, Message} <- Actions].

%% Once the count runs out, a push of 10 bytes presented and 5 more held.
spent(Active) ->
    {C1, A1} = data(10, new(#{active => Active})),
    ?assertMatch([{tcp, _, <<_:10/binary>>} | _], tells(A1)),
    {C2, A2} = data(5, C1),
    ?assertEqual([], tells(A2)),
    C2.

%% Stock's passive inet driver meets the peer's FIN only on a read: sends go on, a recv
%% takes what is held, the recv after it is answered `{error, closed}`, every recv after
%% that `{error, enotconn}`, and a send `{error, closed}` (inet_drv's tcp_recv_closed).
eof_passive() ->
    {C1, _} = data(3, new(#{})),
    {C2, A2} = step({push, {ok, eof}}, C1),
    ?assertEqual([], A2),
    {C3, A3} = call(f1, {send, <<"x">>}, C2),
    ?assertEqual([], A3),
    {C4, A4} = call(f2, {recv, 0, infinity}, C3),
    ?assertMatch([{reply, f2, {ok, <<_:3/binary>>}} | _], A4),
    {C5, A5} = call(f3, {recv, 0, infinity}, C4),
    ?assertMatch([{reply, f3, {error, closed}}, {recv_timer, cancel}, {request, 0, close},
                  {reply, f1, {error, closed}}], A5),
    ?assertEqual({error, enotconn}, element(3, hd(element(2, call(f4, {recv, 0, 0}, C5))))),
    ?assertEqual({error, closed}, element(3, hd(element(2, call(f5, {send, <<"y">>}, C5))))).

%% Passive under `{exit_on_close, false}`: the recv that meets the FIN is answered
%% `{error, closed}`, as is every recv after it, and sends go on.
eof_passive_kept() ->
    {C1, _} = step({push, {ok, eof}}, new(#{exit_on_close => false})),
    {C2, A2} = call(f1, {recv, 0, infinity}, C1),
    ?assertEqual([{reply, f1, {error, closed}}, {recv_timer, cancel}], A2),
    ?assertMatch({_, [{reply, f2, {error, closed}}]}, call(f2, {recv, 0, 0}, C2)),
    {_, A3} = call(f3, {send, <<"x">>}, C2),
    ?assertEqual([], [R || {reply, _, _} = R <- A3]),
    %% A push after the FIN breaks the protocol: the socket closes and shows nothing more.
    {_, A4} = data(1, C2),
    ?assertMatch([{count, order} | _], A4),
    ?assertEqual([], tells(A4)).

%% Every recv waiting at the FIN is answered, and a partial packet held is dropped.
eof_waiting_kept() ->
    {C1, _} = data(3, new(#{exit_on_close => false, packet => 4})),
    {C2, _} = call(r1, {recv, 0, infinity}, C1),
    {C3, _} = call(r2, {recv, 0, 5000}, C2),
    {C4, A4} = step({push, {ok, eof}}, C3),
    ?assertEqual([{reply, r1, {error, closed}}, {recv_timer, cancel}, {reply, r2, {error, closed}}], A4),
    {C5, A5} = setopts(r3, [{packet, raw}], C4),
    ?assertEqual([{reply, r3, ok}], [R || {reply, _, _} = R <- A5]),
    ?assertMatch({_, [{reply, r4, {error, closed}}]}, call(r4, {recv, 0, 0}, C5)).

%% The held bytes, the error and the close wait until the owner turns active again.
once_spent_error() ->
    {C1, A1} = step({push, {ok, {error, econnreset}}}, spent(once)),
    ?assertEqual([], tells(A1)),
    {_, A2} = setopts(f1, [{active, true}], C1),
    ?assertMatch([{reply, f1, ok}, {tell, {tcp, _, <<_:5/binary>>}}, {tell, {tcp_error, _, econnreset}},
                  {tell, {tcp_closed, _}}], [A || A <- A2, element(1, A) =/= request]).

count_spent_exit() ->
    {C1, A1} = step(socket_down, spent(1)),
    ?assertEqual([], tells(A1)),
    {_, A2} = setopts(f1, [{active, 2}], C1),
    ?assertMatch([{tcp, _, <<_:5/binary>>}, {tcp_error, _, econnaborted}, {tcp_closed, _}], tells(A2)).

once_spent_abort() ->
    {C1, A1} = reply(9, ok, spent(once)),
    ?assertMatch([{count, reply} | _], A1),
    ?assertEqual([], tells(A1)),
    {C2, A2} = setopts(f1, [{active, once}], C1),
    ?assertMatch([{tcp, _, <<_:5/binary>>}], tells(A2)),
    {_, A3} = setopts(f2, [{active, once}], C2),
    ?assertMatch([{tcp_error, _, econnaborted}, {tcp_closed, _}], tells(A3)).

%% The connection's `{error, closed}` after eof ends nothing the owner has not seen: one
%% `{tcp_closed, S}`, no `tcp_error`.
once_spent_eof_closed() ->
    {C1, _} = step({push, {ok, eof}}, spent(once)),
    {C2, A2} = step({push, {ok, {error, closed}}}, C1),
    ?assertEqual([], tells(A2)),
    {_, A3} = setopts(f1, [{active, true}], C2),
    ?assertMatch([{tcp, _, <<_:5/binary>>}, {tcp_closed, _}], tells(A3)),
    {_, A4} = call(f2, {recv, 0, infinity}, C2),
    ?assertMatch([{reply, f2, {ok, <<_:5/binary>>}}], A4).

passive_error_recv() ->
    {C1, _} = data(4, new(#{})),
    {C2, A2} = step({push, {ok, {error, etimedout}}}, C1),
    ?assertEqual([], tells(A2)),
    {C3, A3} = call(f1, {recv, 0, infinity}, C2),
    ?assertMatch([{reply, f1, {ok, <<_:4/binary>>}}], A3),
    {_, A4} = call(f2, {recv, 0, infinity}, C3),
    ?assertMatch([{reply, f2, {error, etimedout}}], A4).

recv_then_active() ->
    {C1, _} = call(f1, {recv, 10, infinity}, new(#{})),
    {C2, _} = call(f2, {recv, 10, infinity}, C1),
    {_, A} = setopts(f3, [{active, true}], C2),
    ?assertEqual([{reply, f1, {error, einval}}, {recv_timer, cancel}, {reply, f2, {error, einval}},
                  {reply, f3, ok}], [X || X <- A, element(1, X) =/= credit]).

%% --- The socket process's check of a push ----------------------------------------------

push_test_() ->
    Sock = spawn(fun() -> ok end),
    Other = spawn(fun() -> ok end),
    [{"a local socket's bare push is taken",
      ?_assertEqual({ok, eof}, erx_sock_admit:push(tcp, local, Sock, {erx_net, Sock, eof}))},
     {"another process's push is unknown",
      ?_assertEqual(unknown, erx_sock_admit:push(tcp, local, Sock, {erx_net, Other, eof}))},
     {"the grant's domain's envelope is taken",
      ?_assertEqual({ok, eof}, erx_sock_admit:push(tcp, 7, Sock, {erx_origin, 7, {erx_net, Sock, eof}}))},
     {"another domain's envelope is unknown",
      ?_assertEqual(unknown, erx_sock_admit:push(tcp, 7, Sock, {erx_origin, 8, {erx_net, Sock, eof}}))},
     {"a bare push from a remote socket is unknown",
      ?_assertEqual(unknown, erx_sock_admit:push(tcp, 7, Sock, {erx_net, Sock, eof}))},
     {"data of 64 binaries and a piece is taken",
      ?_assertMatch({ok, {data, _}},
                    erx_sock_admit:push(tcp, local, Sock, {erx_net, Sock, {data, lists:duplicate(64, <<0:8192>>)}}))},
     {"data of 65 binaries is refused",
      ?_assertEqual({refused, push},
                    erx_sock_admit:push(tcp, local, Sock, {erx_net, Sock, {data, lists:duplicate(65, <<0>>)}}))},
     {"data past a piece is refused",
      ?_assertEqual({refused, push},
                    erx_sock_admit:push(tcp, local, Sock, {erx_net, Sock, {data, [<<0:524288>>, <<0>>]}}))},
     {"empty, improper or non-binary data is refused",
      [?_assertEqual({refused, push}, erx_sock_admit:push(tcp, local, Sock, {erx_net, Sock, {data, D}}))
       || D <- [[], [<<>>], [<<1>> | <<2>>], [<<1>>, "2"], <<1>>]]},
     {"an ICMP parameter problem's enoprotoopt ends a socket and answers a request",
      [?_assertEqual({ok, {error, enoprotoopt}},
                     erx_sock_admit:push(tcp, local, Sock, {erx_net, Sock, {error, enoprotoopt}})),
       ?_assertEqual({ok, {error, enoprotoopt}}, erx_sock_admit:result(shutdown, {error, enoprotoopt}))]},
     {"send credit of 1 byte to 2 MiB is admitted, and no more",
      [?_assertEqual({ok, {credit, 2097152}}, erx_sock_admit:push(tcp, local, Sock, {erx_net, Sock, {credit, 2097152}})),
       ?_assertEqual({refused, push}, erx_sock_admit:push(tcp, local, Sock, {erx_net, Sock, {credit, 2097153}})),
       ?_assertEqual({refused, push}, erx_sock_admit:push(tcp, local, Sock, {erx_net, Sock, {credit, 0}}))]},
     {"an end reason off the list is refused",
      ?_assertEqual({refused, push}, erx_sock_admit:push(tcp, local, Sock, {erx_net, Sock, {error, made_up}}))},
     {"a reply's result is checked against its request",
      [?_assertEqual({ok, ok}, erx_sock_admit:result(shutdown, ok)),
       ?_assertEqual({refused, shape}, erx_sock_admit:result(peername, ok)),
       ?_assertEqual({refused, reason}, erx_sock_admit:result(shutdown, {error, made_up})),
       ?_assertEqual({refused, shape}, erx_sock_admit:result(getopts, {ok, [{active, true}]}))]}].

%% --- The connection's check of a request ----------------------------------------------

request_test_() ->
    SockProc = spawn(fun() -> ok end),
    Req = {erx_net, SockProc, {call, 3, peername}},
    [{"a local socket process's bare request is taken",
      ?_assertEqual({ok, {call, 3, peername}}, erx_net_admit:request(tcp, local, SockProc, Req))},
     {"the grantee's envelope is taken",
      ?_assertEqual({ok, {call, 3, peername}}, erx_net_admit:request(tcp, 7, SockProc, {erx_origin, 7, Req}))},
     {"another domain's envelope is unknown",
      ?_assertEqual(unknown, erx_net_admit:request(tcp, 7, SockProc, {erx_origin, 8, Req}))},
     {"an envelope to a local grantee is unknown",
      ?_assertEqual(unknown, erx_net_admit:request(tcp, local, SockProc, {erx_origin, 8, Req}))},
     {"another process's request is unknown",
      ?_assertEqual(unknown, erx_net_admit:request(tcp, local, self(), Req))},
     {"no request is taken once the socket process is gone",
      ?_assertEqual(unknown, erx_net_admit:request(tcp, local, none, Req))},
     {"a send past a piece, a credit past 64 MiB and other shapes are refused",
      [?_assertEqual({refused, shape}, erx_net_admit:request(tcp, local, SockProc, {erx_net, SockProc, Body}))
       || Body <- [{call, 1, {send, <<0:524296>>}}, {credit, 67108865}, {credit, 0},
                   {call, -1, close}, {call, 1, {setopts, [{active, true}]}}, {call, 1, recv}]]}].

%% A timeout past the longest timer the runtime arms is refused, not armed: armed, it
%% would crash the socket process.
recv_timeout_bound() ->
    ?assertEqual([{reply, f1, {error, einval}}], element(2, call(f1, {recv, 10, 4294967296}, new(#{})))),
    ?assertEqual([{recv_timer, 4294967295}], element(2, call(f2, {recv, 10, 4294967295}, new(#{})))).

pieces(Pieces, Core) -> step({push, {ok, {data, Pieces}}}, Core).

recv(From, Length, Core) ->
    {Core1, [{reply, From, {ok, Data}} | _]} = call(From, {recv, Length, infinity}, Core),
    {Data, Core1}.

%% A merged segment's payload is a sub-binary of its frame (docs/design-network-stack.md,
%% "Copies"). A delivery that lies within one piece is a sub-binary of that piece, still
%% sharing the frame, not a copy; a copy would reference only its own bytes.
one_piece_shared() ->
    Frame = binary:copy(<<"f">>, 1500),
    Piece = binary:part(Frame, 40, 1400),
    {C1, _} = pieces([Piece], new(#{})),
    {Whole, _} = recv(f1, 0, C1),
    ?assertEqual(Piece, Whole),
    ?assertEqual(1500, binary:referenced_byte_size(Whole)),
    {Head, C2} = recv(f1, 100, C1),
    {Rest, _} = recv(f2, 0, C2),
    ?assertEqual(Piece, <<Head/binary, Rest/binary>>),
    ?assertEqual([1500, 1500], [binary:referenced_byte_size(B) || B <- [Head, Rest]]),
    {_, [{tell, {tcp, _, Told}}]} = pieces([Piece], new(#{active => true})),
    ?assertEqual(1500, binary:referenced_byte_size(Told)),
    {C3, _} = pieces([Piece, binary:copy(<<"g">>, 200)], new(#{})),
    {Shared, _} = recv(f1, 100, C3),
    ?assertEqual(1500, binary:referenced_byte_size(Shared)),
    {C4, _} = pieces([Piece], new(#{mode => list})),
    ?assertEqual(binary_to_list(Piece), element(1, recv(f1, 0, C4))).

%% Pieces held from several pushes are delivered oldest first, whatever bytes a recv
%% takes and whatever is pushed between recvs, in either mode. A delivery across pieces
%% is the join of its own bytes only, and leaves the rest of the last piece shared.
pieces_joined() ->
    Core = lists:foldl(fun(Push, C) -> element(1, pieces(Push, C)) end, new(#{}),
                       [[<<"ab">>, <<"cd">>], [<<"ef">>]]),
    {A, C1} = recv(f1, 1, Core),
    {BCD, C2} = recv(f2, 3, C1),
    {C3, _} = pieces([<<"gh">>], C2),
    {EFG, C4} = recv(f3, 3, C3),
    {H, _} = recv(f4, 0, C4),
    ?assertEqual([<<"a">>, <<"bcd">>, <<"efg">>, <<"h">>], [A, BCD, EFG, H]),
    ?assertEqual(<<"abcdef">>, element(1, recv(f1, 0, Core))),
    Frame = binary:copy(<<"f">>, 1500),
    {J1, _} = pieces([binary:part(Frame, 0, 100), binary:part(Frame, 100, 1400)], new(#{})),
    {Joined, J2} = recv(f1, 200, J1),
    {Left, _} = recv(f2, 0, J2),
    ?assertEqual([200, 1500], [binary:referenced_byte_size(B) || B <- [Joined, Left]]),
    {L1, _} = pieces([<<"ab">>, <<"cd">>], new(#{mode => list})),
    ?assertEqual("abc", element(1, recv(f1, 3, L1))).

%% --- Options, a listening socket and a transfer's hold ----------------------------------

%% ssl connects and sets its socket with these values (tls_socket:internal_inet_values/1),
%% `{header, 0}` among them, which is stock's default, so a TLS client's connect must take
%% them all; a header of any other length stays refused.
ssl_socket_options_test() ->
    Inet = tls_socket:internal_inet_values(gen_tcp),
    ?assert(lists:member({header, 0}, Inet)),
    ?assertMatch({ok, #{mode := binary, active := false, packet := raw, packet_size := 0}, []},
                 erx_gen_tcp_core:options([inet | Inet])),
    ?assertEqual({error, einval}, erx_gen_tcp_core:options([{header, 2}])),
    %% ssl's upgrade of a connected socket reads it back (ssl_config:emulated_options/4).
    ?assertEqual([{reply, f1, {ok, [{header, 0}, {packet, 0}]}}],
                 element(2, call(f1, {getopts, [header, packet]}, new(#{})))).

%% An option given twice is forwarded once, the last value: the socket admits one `nodelay`
%% in a `setopts`, and refuses a request of two without an answer.
options_forwarded_once_test() ->
    Own = #{mode => binary, active => false},
    ?assertEqual({ok, Own, [{nodelay, false}]}, erx_gen_tcp_core:options([{nodelay, true}, {nodelay, false}], Own)).

%% ssl adds its transport options to every TLS connect over gen_tcp and to a handshake's
%% setopts, both of which go through options/2; one refused fails every TLS connect
%% einval. The list is read from ssl itself, the oracle's copy, which matches the tree's
%% unmodified otp/lib/ssl. `{header, 0}` is among them, and only a header of 0 is taken.
ssl_transport_options_test() ->
    Opts = tls_socket:internal_inet_values(gen_tcp),
    ?assertMatch({ok, #{mode := binary, active := false, packet := raw, packet_size := 0}, []},
                 erx_gen_tcp_core:options(Opts)),
    ?assertMatch({ok, _, []}, erx_gen_tcp_core:options(Opts, own())),
    ?assertEqual({error, einval}, erx_gen_tcp_core:options([binary, {header, 4}])).

listen_options_test() ->
    %% The listener's `reuseaddr` is shown by its sockets too; it forwards no buffer size or TOS.
    ?assertEqual({ok, (own())#{active => true, reuseaddr => true}, [{backlog, 8}, {reuseaddr, true}, {nodelay, true}]},
                 erx_gen_tcp_core:listen_options([{backlog, 8}, binary, {nodelay, true}, {reuseaddr, true}])),
    ?assertMatch({ok, #{keepalive := true}, []}, erx_gen_tcp_core:listen_options([{keepalive, true}])),
    ?assertEqual({error, einval}, erx_gen_tcp_core:listen_options([{recbuf, 4096}])),
    ?assertEqual({error, einval}, erx_gen_tcp_core:listen_options([{keepalive, 1}])).

%% The local address of a listen or an open, in every spelling stock's inet takes
%% (inet:translate_ip/2): `any` and `{0, 0, 0, 0}` are the wildcard, `loopback` is
%% 127.0.0.1, under `ip` or `ifaddr`, the last one given; inets' httpd passes `{ip, any}`
%% when it has no bind_address. Another family, by name or by the last address given, is
%% eafnosupport, never einval; a tuple that is no address stays for the options to refuse.
local_test_() ->
    Ip = {10, 0, 2, 15},
    [?_assertEqual({ok, any, [binary]}, erx_gen_tcp_core:local([binary])),
     ?_assertEqual({ok, any, [binary]}, erx_gen_tcp_core:local([inet, {ip, any}, binary])),
     ?_assertEqual({ok, any, []}, erx_gen_tcp_core:local([{ifaddr, any}])),
     ?_assertEqual({ok, any, []}, erx_gen_tcp_core:local([{ip, {0, 0, 0, 0}}])),
     ?_assertEqual({ok, {127, 0, 0, 1}, []}, erx_gen_tcp_core:local([{ip, loopback}])),
     ?_assertEqual({ok, Ip, []}, erx_gen_tcp_core:local([{ifaddr, Ip}])),
     ?_assertEqual({ok, any, []}, erx_gen_tcp_core:local([{ip, Ip}, {ip, any}])),
     ?_assertEqual({ok, Ip, []}, erx_gen_tcp_core:local([{ip, any}, {ip, Ip}])),
     ?_assertEqual({ok, any, []}, erx_gen_tcp_core:local([{ip, {0, 0, 0, 0, 0, 0, 0, 0}}, {ip, any}])),
     ?_assertEqual({ok, any, [{ip, {256, 0, 0, 0}}]}, erx_gen_tcp_core:local([{ip, {256, 0, 0, 0}}])),
     ?_assertEqual({error, eafnosupport}, erx_gen_tcp_core:local([inet6, {ip, any}])),
     ?_assertEqual({error, eafnosupport}, erx_gen_tcp_core:local([{ip, {0, 0, 0, 0, 0, 0, 0, 0}}])),
     ?_assertEqual({error, eafnosupport}, erx_gen_tcp_core:local([{ifaddr, {local, "/tmp/s"}}]))].

listener(Own) ->
    erx_gen_tcp_core:listener(?SOCK, maps:merge(own(), Own),
                              #{nodelay => false, node => node()}).

listener_test_() ->
    [{"an accepted connection is handed over with the listening socket's options", fun accept_hands_over/0},
     {"an accept answered with an error ends its socket process", fun accept_error_discards/0},
     {"an accepted connection of another node aborts the listening socket", fun accept_other_node/0},
     {"the listener's exit answers every accept closed", fun listener_down/0},
     {"a listening socket answers what only a connection answers enotconn", fun listener_enotconn/0},
     {"a listening socket keeps its options and forwards nodelay", fun listener_options/0},
     {"an accept's reply type", fun accept_result/0}].

accept_hands_over() ->
    {C1, A1} = call(f1, {accept, sp1, infinity}, listener(#{active => once})),
    ?assertEqual([{request, 0, {accept, sp1, infinity}}], A1),
    {_, A2} = reply(0, {ok, self()}, C1),
    ?assertEqual([{hand_over, f1, sp1, self(), (own())#{active => once}}], A2).

accept_error_discards() ->
    {C1, _} = call(f1, {accept, sp1, 10}, listener(#{})),
    ?assertEqual([{reply, f1, {error, timeout}}, {discard, sp1}], element(2, reply(0, {error, timeout}, C1))),
    ?assertEqual([{reply, f2, {error, einval}}, {discard, sp2}], element(2, call(f2, {accept, sp2, -1}, C1))).

accept_other_node() ->
    {C1, _} = call(f1, {accept, sp1, infinity}, listener(#{})),
    {C2, A2} = reply(0, {ok, remote_pid()}, C1),
    ?assertEqual([{count, socket}, {request, 1, close}, {reply, f1, {error, closed}}, {discard, sp1}], A2),
    ?assertEqual([{reply, f2, {error, closed}}, {discard, sp2}], element(2, call(f2, {accept, sp2, infinity}, C2))).

listener_down() ->
    {C1, _} = call(f1, {accept, sp1, infinity}, listener(#{})),
    {C2, _} = call(f2, {accept, sp2, 100}, C1),
    {C3, A3} = step(socket_down, C2),
    ?assertEqual([{request, 2, close}, {reply, f1, {error, closed}}, {reply, f2, {error, closed}},
                  {discard, sp1}, {discard, sp2}], A3),
    ?assertEqual([{reply, f3, ok}, {stop, normal}], element(2, call(f3, close, C3))).

listener_enotconn() ->
    C = listener(#{}),
    [?assertEqual([{reply, f1, {error, enotconn}}], element(2, call(f1, Call, C)))
     || Call <- [{send, <<"x">>}, {recv, 0, 0}, {shutdown, write}, peername]],
    ?assertEqual([{reply, f1, {error, einval}}], element(2, call(f1, {no_such_call}, C))).

listener_options() ->
    {C1, A1} = call(f1, {setopts, [{active, true}, {nodelay, true}]}, listener(#{})),
    ?assertEqual([{request, 0, {setopts, [{nodelay, true}]}}], A1),
    ?assertEqual([{reply, f1, ok}], element(2, reply(0, ok, C1))),
    ?assertEqual([{reply, f2, {ok, [{active, true}, {nodelay, true}, {mode, binary}, {packet, 0}]}}],
                 element(2, call(f2, {getopts, [active, nodelay, mode, packet]}, C1))),
    ?assertEqual([{reply, f3, {error, einval}}], element(2, call(f3, {setopts, [{backlog, 5}]}, C1))),
    ?assertEqual([{request, 1, sockname}], element(2, call(f4, sockname, C1))).

accept_result() ->
    ?assertEqual({ok, {ok, self()}}, erx_sock_admit:result({accept, node()}, {ok, self()})),
    ?assertEqual({refused, socket}, erx_sock_admit:result({accept, node()}, {ok, remote_pid()})),
    ?assertEqual({refused, socket}, erx_sock_admit:result({accept, node()}, {ok, erx_net_grant})),
    ?assertEqual({ok, {error, econnaborted}}, erx_sock_admit:result({accept, node()}, {error, econnaborted})),
    ?assertEqual({refused, reason}, erx_sock_admit:result({accept, node()}, {error, eperm})).

%% --- Packet modes -----------------------------------------------------------------------

packet_test_() ->
    [{"ssh's hello: getopts buffer, line mode for the banner, raw for the rest", fun ssh_hello/0},
     {"getopts answers buffer, packet_size, packet and header as stock's defaults", fun packet_defaults/0},
     {"a line split across pushes is one packet", fun line_across_pushes/0},
     {"a line over packet_size in active mode is emsgsize and closes", fun line_over_size_active/0},
     {"a line over packet_size in passive mode is emsgsize, then enotconn", fun line_over_size_passive/0},
     {"a line longer than the buffer is cut at the buffer", fun line_cut_at_buffer/0},
     {"a partial line waiting for its end gets credit at once", fun partial_line_credit/0},
     {"a packet's header raises the target to the whole packet", fun header_raises_target/0},
     {"active once presents one packet and holds the rest", fun once_one_packet/0},
     {"a recv of a length in a packet mode is einval", fun packet_recv_length/0},
     {"a send in a length mode gets its header", fun packet_send_header/0},
     {"buffer and packet_size take stock's values and refuse others", fun packet_option_values/0},
     {"a listener hands its packet options to the sockets it accepts", fun listener_packet_options/0},
     {"a push of 65536 empty packets is presented in linear time", {timeout, 2, fun many_packets/0}},
     {"a line split into one-byte pushes is framed once it ends", fun line_byte_by_byte/0},
     {"a line of 16384 one-byte pushes is framed in linear time", {timeout, 2, fun line_many_pushes/0}},
     {"a packet within the oldest piece held is framed without a join", fun packet_in_oldest_piece/0},
     {"a partial line pushed a byte at a time is granted what it needs", fun line_byte_by_byte_credit/0},
     {"a closed socket's recv of a length in a packet mode is einval until the end is met", fun closed_packet_recv_length/0},
     {"the longest packet is packet_size, 64 MiB for 0 or more", fun longest_packet/0}].

%% One message per packet; the actions built newest first, so a peer's burst of tiny
%% packets costs time in their number, not its square.
many_packets() ->
    {C1, _} = setopts(f0, [{packet, 1}, {active, true}], new(#{})),
    {_, A} = push(binary:copy(<<0>>, 65536), C1),
    ?assertEqual(65536, length(tells(A))).

line_byte_by_byte() ->
    {C1, _} = setopts(f0, [{packet, line}], new(#{})),
    {C2, _} = call(f1, {recv, 0, infinity}, C1),
    {C3, A3} = lists:foldl(fun(Byte, {C, _}) -> push(<<Byte>>, C) end, {C2, []}, binary_to_list(<<"abc">>)),
    ?assertEqual([], [R || {reply, _, _} = R <- A3]),
    {_, A4} = push(<<"\n">>, C3),
    ?assertEqual([{reply, f1, {ok, <<"abc\n">>}}], [R || {reply, _, _} = R <- A4]).

%% A peer that trickles a line a byte per segment: each push is looked at once, so the
%% line costs time in its pushes, not their square.
line_many_pushes() ->
    {C1, _} = setopts(f0, [{packet, line}, {active, true}], new(#{})),
    Line = binary:copy(<<"a">>, 16384),
    C2 = lists:foldl(fun(Byte, C) -> element(1, push(<<Byte>>, C)) end, C1, binary_to_list(Line)),
    {_, A} = push(<<"\n">>, C2),
    ?assertEqual([{tcp, ?SOCK, <<Line/binary, $\n>>}], tells(A)).

%% A megabyte of short lines held, and a push between two recvs: each line is framed from
%% the piece it arrived in, so it references that piece, not a join of all that is held,
%% and the push costs no copy of the megabyte.
packet_in_oldest_piece() ->
    {C1, _} = setopts(f0, [{packet, line}, {buffer, 1048576}], new(#{})),
    Piece = binary:copy(<<(binary:copy(<<"a">>, 99))/binary, $\n>>, 655),
    C2 = lists:foldl(fun(_, C) -> element(1, push(Piece, C)) end, C1, lists:seq(1, 16)),
    {First, C3} = recv(f1, 0, C2),
    {C4, _} = push(<<"x">>, C3),
    {Second, _} = recv(f2, 0, C4),
    ?assertEqual([100, 100], [byte_size(First), byte_size(Second)]),
    ?assertEqual([byte_size(Piece), byte_size(Piece)],
                 [binary:referenced_byte_size(First), binary:referenced_byte_size(Second)]).

%% With a buffer of 10 and its whole credit pushed a byte at a time, a partial line of 8
%% bytes after a whole one must be granted the rest at once: the line waits for a byte
%% the connection may not push otherwise.
line_byte_by_byte_credit() ->
    {ok, Own, []} = erx_gen_tcp_core:options([binary, {packet, line}, {buffer, 10}, {active, true}]),
    {C0, [{credit, 10}]} = erx_gen_tcp_core:new(?SOCK, Own),
    {C1, _} = lists:foldl(fun(Byte, {C, _}) -> push(<<Byte>>, C) end, {C0, []}, binary_to_list(<<"x\nabcdefg">>)),
    {_, A} = push(<<"h">>, C1),
    ?assertEqual([{credit, 2}], [X || {credit, _} = X <- A]).

closed_packet_recv_length() ->
    {C1, _} = setopts(f0, [{packet, 2}], new(#{})),
    {C2, _} = push(<<0, 3, "abc">>, C1),
    {C3, _} = step({push, {ok, {error, econnreset}}}, C2),
    ?assertEqual([{reply, f1, {error, einval}}], element(2, call(f1, {recv, 7, infinity}, C3))),
    {Packet, C4} = recv(f2, 0, C3),
    ?assertEqual(<<"abc">>, Packet),
    %% As the stock oracle answers: the end met in passive mode, then enotconn whatever the
    %% length; the end shown in active mode, then closed.
    {C5, _} = call(f3, {recv, 0, infinity}, C4),
    ?assertEqual([{reply, f4, {error, enotconn}}], element(2, call(f4, {recv, 7, infinity}, C5))),
    {A1, _} = setopts(f0, [{packet, line}, {active, true}], new(#{})),
    {A2, _} = push(<<"ab\n">>, A1),
    {A3, _} = step({push, {ok, eof}}, A2),
    ?assertEqual([{reply, f1, {error, closed}}], element(2, call(f1, {recv, 7, infinity}, A3))).

%% stock's driver frames up to any packet_size; the socket process holds at most 64 MiB, so
%% a length past that is emsgsize, whatever packet_size, 0 included.
longest_packet() ->
    [begin
         {C1, _} = setopts(f0, [{packet, 4}, {packet_size, Size}], new(#{})),
         {C2, _} = push(<<Length:32>>, C1),
         {_, A3} = call(f1, {recv, 0, infinity}, C2),
         ?assertEqual(Replies, [R || {reply, _, _} = R <- A3])
     end || {Size, Length, Replies} <- [{0, 67108864, []}, {16#ffffffff, 67108864, []},
                                        {0, 67108865, [{reply, f1, {error, emsgsize}}]},
                                        {16#ffffffff, 67108865, [{reply, f1, {error, emsgsize}}]}]].

push(Bin, Core) -> pieces([Bin], Core).

%% OTP's ssh, after its banner (ssh_connection_handler.erl:617-638 and 655-666): it reads
%% the buffer size, reads the peer's banner as one line, then reads the rest raw with the
%% buffer it read; bytes after the banner that came with it are presented raw.
ssh_hello() ->
    C0 = new(#{active => false}),
    {C1, A1} = call(f1, {getopts, [buffer]}, C0),
    ?assertEqual([{reply, f1, {ok, [{buffer, 65536}]}}], A1),
    {C2, A2} = setopts(f2, [{packet, line}, {active, once}, {buffer, 255}, {packet_size, 255}, {nodelay, true}], C1),
    ?assertEqual([{0, {setopts, [{nodelay, true}]}}], requests(A2)),
    {C3, A3} = reply(0, ok, C2),
    ?assertEqual([{reply, f2, ok}], A3),
    {C4, A4} = push(<<"SSH-2.0-peer\r\n", "kexinit">>, C3),
    ?assertEqual([{tcp, ?SOCK, <<"SSH-2.0-peer\r\n">>}], tells(A4)),
    {_, A5} = setopts(f3, [{packet, 0}, {mode, binary}, {active, once}, {buffer, 65536}, {packet_size, 0}], C4),
    ?assertEqual([{tcp, ?SOCK, <<"kexinit">>}], tells(A5)).

packet_defaults() ->
    ?assertEqual([{reply, f1, {ok, [{buffer, 65536}, {packet_size, 0}, {packet, 0}, {header, 0}]}}],
                 element(2, call(f1, {getopts, [buffer, packet_size, packet, header]}, new(#{})))),
    {C1, _} = setopts(f1, [{packet, line}, {packet_size, 100}, {buffer, 300}], new(#{})),
    ?assertEqual([{reply, f2, {ok, [{packet, line}, {packet_size, 100}, {buffer, 300}]}}],
                 element(2, call(f2, {getopts, [packet, packet_size, buffer]}, C1))).

line_across_pushes() ->
    {C1, _} = setopts(f0, [{packet, line}], new(#{})),
    {C2, A2} = call(f1, {recv, 0, infinity}, C1),
    ?assertEqual([], [R || {reply, _, _} = R <- A2]),
    {C3, A3} = push(<<"ab">>, C2),
    ?assertEqual([], [R || {reply, _, _} = R <- A3]),
    {C4, A4} = push(<<"c\nde">>, C3),
    ?assertEqual([{reply, f1, {ok, <<"abc\n">>}}], [R || {reply, _, _} = R <- A4]),
    {C5, _} = push(<<"f\n">>, C4),
    ?assertEqual(<<"def\n">>, element(1, recv(f2, 0, C5))),
    {L1, _} = setopts(f0, [{packet, line}, list], new(#{})),
    {L2, _} = push(<<"ab\ncd\n">>, L1),
    {Line, L3} = recv(f1, 0, L2),
    ?assertEqual(["ab\n", "cd\n"], [Line, element(1, recv(f2, 0, L3))]).

line_over_size_active() ->
    {C1, _} = setopts(f0, [{packet, line}, {packet_size, 4}], new(#{active => true})),
    {C2, A2} = push(<<"abc\nabcdef\n">>, C1),
    ?assertEqual([{tcp, ?SOCK, <<"abc\n">>}, {tcp_error, ?SOCK, emsgsize}, {tcp_closed, ?SOCK}], tells(A2)),
    ?assertMatch([{_, close}], requests(A2)),
    ?assertEqual({error, closed}, element(3, hd(element(2, call(f1, {send, <<"x">>}, C2))))).

line_over_size_passive() ->
    {C1, _} = setopts(f0, [{packet, line}, {packet_size, 4}], new(#{})),
    {C2, _} = push(<<"abcd\n">>, C1),
    {C3, A3} = call(f1, {recv, 0, infinity}, C2),
    ?assertMatch([{reply, f1, {error, emsgsize}} | _], A3),
    ?assertMatch([{_, close}], requests(A3)),
    ?assertEqual({error, enotconn}, element(3, hd(element(2, call(f2, {recv, 0, 0}, C3))))),
    %% No newline yet, but more than packet_size held: the line can only be too long.
    {N1, _} = setopts(f0, [{packet, line}, {packet_size, 4}], new(#{})),
    {N2, _} = push(<<"abcde">>, N1),
    ?assertMatch([{reply, f1, {error, emsgsize}} | _], element(2, call(f1, {recv, 0, infinity}, N2))).

line_cut_at_buffer() ->
    {C1, _} = setopts(f0, [{packet, line}, {buffer, 8}, {packet_size, 20}], new(#{})),
    {C2, _} = push(<<"abcdefghijklmn\nxy\n">>, C1),
    {First, C3} = recv(f1, 0, C2),
    {Second, C4} = recv(f2, 0, C3),
    ?assertEqual([<<"abcdefgh">>, <<"ijklmn\n">>, <<"xy\n">>], [First, Second, element(1, recv(f3, 0, C4))]).

%% A line of 30000 bytes taken from a push of the whole target leaves a partial line of
%% 35536 bytes and nothing outstanding: below half the target, the shortfall is granted
%% at once, since the line cannot end without more bytes.
partial_line_credit() ->
    {C1, _} = setopts(f0, [{packet, line}], new(#{})),
    {C2, _} = push(<<(binary:copy(<<"a">>, 29999))/binary, $\n, (binary:copy(<<"b">>, 35536))/binary>>, C1),
    {Line, C3} = recv(f1, 0, C2),
    ?assertEqual(30000, byte_size(Line)),
    {_, A4} = call(f2, {recv, 0, infinity}, C3),
    ?assertEqual([{credit, 30000}], [A || {credit, _} = A <- A4]).

header_raises_target() ->
    {C1, _} = setopts(f0, [{packet, 4}], new(#{})),
    {C2, A2} = call(f1, {recv, 0, infinity}, C1),
    ?assertEqual([], [A || {credit, _} = A <- A2]),
    {C3, A3} = push(<<100000:32, 0:8>>, C2),
    ?assertEqual([{credit, 100004 - 65536}], [A || {credit, _} = A <- A3]),
    {C4, _} = push(binary:copy(<<"p">>, 65531), C3),
    {_, A5} = push(binary:copy(<<"p">>, 34468), C4),
    ?assertMatch([{reply, f1, {ok, <<0, _:99999/binary>>}} | _], A5).

once_one_packet() ->
    {C1, _} = setopts(f0, [{packet, 2}, {active, once}], new(#{})),
    {C2, A2} = push(<<0, 3, "abc", 0, 0, 0, 1, "x">>, C1),
    ?assertEqual([{tcp, ?SOCK, <<"abc">>}], tells(A2)),
    {C3, A3} = setopts(f1, [{active, 2}], C2),
    ?assertEqual([{tcp, ?SOCK, <<>>}, {tcp, ?SOCK, <<"x">>}, {tcp_passive, ?SOCK}], tells(A3)),
    {_, A4} = push(<<0, 4, "ab">>, C3),
    ?assertEqual([], tells(A4)).

packet_recv_length() ->
    {C1, _} = setopts(f0, [{packet, line}], new(#{})),
    ?assertEqual([{reply, f1, {error, einval}}], element(2, call(f1, {recv, 3, infinity}, C1))).

packet_send_header() ->
    Sent = fun(Packet, Data) ->
                   {C1, _} = setopts(f0, [{packet, Packet}], new(#{})),
                   {C2, []} = credit(1000, C1),
                   sends(element(2, call(f1, {send, Data}, C2)))
           end,
    ?assertEqual([<<0, 3, "hey">>], Sent(2, <<"hey">>)),
    %% stock writes the length's low bits, whatever the length (gen_tcp_socket's ?header).
    ?assertMatch([<<44, _:300/binary>>], Sent(1, binary:copy(<<"x">>, 300))),
    ?assertEqual([<<"hey">>], Sent(line, <<"hey">>)).

packet_option_values() ->
    Own = fun(Opts) -> {ok, O, []} = erx_gen_tcp_core:options(Opts), maps:with([buffer, packet_size, packet], O) end,
    ?assertEqual(#{buffer => 1, packet_size => 0, packet => raw}, Own([{buffer, 0}])),
    ?assertEqual(#{buffer => 67108864, packet_size => 16#ffffffff, packet => 4},
                 Own([{buffer, 1 bsl 40}, {packet_size, 16#ffffffff}, {packet, 4}])),
    ?assertEqual(#{buffer => 65536, packet_size => 0, packet => raw}, Own([{packet, 0}])),
    [?assertEqual({error, einval}, erx_gen_tcp_core:options([Bad]))
     || Bad <- [{buffer, x}, {packet_size, -1}, {packet_size, 1 bsl 32}, {packet, 3}, {packet, http}]].

listener_packet_options() ->
    {C1, _} = call(f1, {setopts, [{packet, line}, {packet_size, 255}]}, listener(#{})),
    {C2, _} = call(f2, {accept, sp1, infinity}, C1),
    {_, [{hand_over, f2, sp1, _, Own}]} = reply(0, {ok, self()}, C2),
    ?assertMatch(#{packet := line, packet_size := 255, buffer := 65536}, Own).

hold_test_() ->
    [{"a held socket presents nothing until its release", fun hold_then_release/0},
     {"a held socket takes no more than its credit", fun hold_within_credit/0},
     {"a socket that has shown its end cannot be moved", fun hold_after_end/0}].

hold_then_release() ->
    {ok, C1} = erx_gen_tcp_core:hold(new(#{active => true})),
    {C2, A2} = data(10, C1),
    {C3, A3} = step({push, {ok, eof}}, C2),
    ?assertEqual([], [T || {tell, _} = T <- A2 ++ A3]),
    {_, A4} = erx_gen_tcp_core:release(C3),
    ?assertEqual([{tcp, ?SOCK, binary:copy(<<"d">>, 10)}, {tcp_closed, ?SOCK}], [M || {tell, M} <- A4]).

hold_within_credit() ->
    {ok, C1} = erx_gen_tcp_core:hold(new(#{active => true})),
    {C2, A2} = data(?PIECE, C1),
    ?assertEqual([], [A || {Kind, _} = A <- A2, Kind =:= credit orelse Kind =:= tell]),
    ?assertMatch({_, [{count, credit} | _]}, data(1, C2)).

hold_after_end() ->
    {C1, _} = step({push, {ok, eof}}, new(#{active => true})),
    ?assertEqual({error, closed}, erx_gen_tcp_core:hold(C1)),
    {C2, _} = step({push, {ok, eof}}, new(#{})),
    ?assertMatch({ok, _}, erx_gen_tcp_core:hold(C2)),
    %% A passive recv that met the end leaves stock's port open, so the socket still moves.
    {C3, _} = call(f1, {recv, 0, infinity}, C2),
    ?assertMatch({ok, _}, erx_gen_tcp_core:hold(C3)).

%% A pid of the node 'erx_other@nowhere', from its external form (NEW_PID_EXT with a
%% SMALL_ATOM_UTF8_EXT node name).
remote_pid() ->
    Node = <<"erx_other@nowhere">>,
    binary_to_term(<<131, 88, 119, (byte_size(Node)), Node/binary, 1:32, 0:32, 1:32>>).

%% --- A send's deadline ----------------------------------------------------------------

%% `send_timeout` and `send_timeout_close` are the socket process's own, as on stock: a
%% listener takes them for its accepted sockets, getopts answers them, and a value stock
%% refuses is refused.
send_timeout_options_test() ->
    {ok, Own, Listener} = erx_gen_tcp_core:listen_options([binary, {active, false}, {reuseaddr, true}, {backlog, 1},
                                                           {nodelay, true}, {send_timeout, 10000},
                                                           {send_timeout_close, true}]),
    ?assertMatch(#{send_timeout := 10000, send_timeout_close := true}, Own),
    ?assertEqual([{reuseaddr, true}, {backlog, 1}, {nodelay, true}], Listener),
    ?assertMatch({ok, #{send_timeout := infinity, send_timeout_close := false}, []}, erx_gen_tcp_core:options([])),
    ?assertEqual({error, einval}, erx_gen_tcp_core:options([{send_timeout, -1}])),
    ?assertEqual({error, einval}, erx_gen_tcp_core:options([{send_timeout_close, 1}])),
    ?assertEqual([{reply, f1, {ok, [{send_timeout, 500}, {send_timeout_close, false}]}}],
                 element(2, call(f1, {getopts, [send_timeout, send_timeout_close]},
                                 new(#{send_timeout => 500})))).

send_deadline_test_() ->
    [{"a timed send arms its deadline and an answered one cancels it", fun send_deadline_armed/0},
     {"a deadline that passes answers exactly the bytes not sent", fun send_deadline_rest/0},
     {"a waiting send's deadline counts from its own call", fun send_deadline_waiting/0},
     {"a send with no credit is all rest, its header included", fun send_deadline_unissued/0},
     {"under send_timeout_close the send is timeout and the socket closes", fun send_deadline_close/0},
     {"a deadline of a send already answered changes nothing", fun send_deadline_stale/0}].

send_deadline_armed() ->
    {C0, []} = credit(3, new(#{send_timeout => 1000})),
    {_, A1} = call(f1, {send, <<"one">>}, C0),
    ?assertEqual([{send_timer, f1, 1000}, {send, <<"one">>}, {reply, f1, ok}, {send_timer, f1, cancel}], A1),
    %% No deadline, no timer.
    {_, A2} = call(f1, {send, <<"one">>}, element(1, credit(3, new(#{})))),
    ?assertEqual([{send, <<"one">>}, {reply, f1, ok}], A2).

send_deadline_rest() ->
    C0 = new(#{send_timeout => 1000}),
    Data = binary:copy(<<"s">>, 2 * ?PIECE + 10),
    {C1, _} = call(f1, {send, Data}, element(1, credit(?PIECE + 5, C0))),
    {C2, A2} = step({send_timeout, f1}, C1),
    %% Exactly the bytes not sent: no piece is ever in flight.
    ?assertEqual([{reply, f1, {error, {timeout, binary:part(Data, ?PIECE + 5, ?PIECE + 5)}}}], A2),
    %% The next send goes as soon as credit comes.
    {C3, A3} = call(f2, {send, <<"next">>}, C2),
    ?assertEqual([{send_timer, f2, 1000}], A3),
    {_, A4} = credit(4, C3),
    ?assertEqual([{send, <<"next">>}, {reply, f2, ok}, {send_timer, f2, cancel}], A4).

send_deadline_waiting() ->
    {C1, _} = call(f1, {send, <<"one">>}, new(#{send_timeout => 1000})),
    {C2, A2} = call(f2, {send, <<"two">>}, C1),
    ?assertEqual([{send_timer, f2, 1000}], A2),
    {C3, A3} = step({send_timeout, f2}, C2),
    ?assertEqual([{reply, f2, {error, {timeout, <<"two">>}}}], A3),
    {_, A4} = credit(3, C3),
    ?assertEqual([{send, <<"one">>}, {reply, f1, ok}, {send_timer, f1, cancel}], A4).

%% With 64 requests in flight the send's first piece waits for a place: it never went, so
%% the rest is the whole send, its header included, and it never goes.
send_deadline_unissued() ->
    {C1, A1} = call(f1, {send, <<"two">>}, new(#{send_timeout => 1000, packet => 2})),
    ?assertEqual([{send_timer, f1, 1000}], A1),
    {_, A2} = step({send_timeout, f1}, C1),
    ?assertEqual([{reply, f1, {error, {timeout, <<0, 3, "two">>}}}], A2).

send_deadline_close() ->
    C0 = new(#{send_timeout => 1000, send_timeout_close => true}),
    {C1, _} = call(f1, {send, binary:copy(<<"s">>, ?PIECE + 1)}, element(1, credit(10, C0))),
    {C2, _} = call(f2, {send, <<"two">>}, C1),
    {C3, A3} = step({send_timeout, f1}, C2),
    ?assertEqual([{reply, f1, {error, timeout}}, {request, 0, close}, {reply, f2, {error, closed}},
                  {send_timer, f2, cancel}], A3),
    ?assertEqual({error, closed}, element(3, hd(element(2, call(f3, {send, <<"x">>}, C3))))).

send_deadline_stale() ->
    {C1, _} = call(f1, {send, <<"one">>}, element(1, credit(3, new(#{send_timeout => 1000})))),
    ?assertEqual({C1, []}, step({send_timeout, f1}, C1)).

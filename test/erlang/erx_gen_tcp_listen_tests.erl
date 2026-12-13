%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_gen_tcp_listen_tests).
-moduledoc """
`listen/2`, `accept/2` and `controlling_process/2` of erx_gen_tcp against stock's gen_tcp
(docs/design-network-stack.md, "The backend", "The socket process", **Accepting** and
**controlling_process**). One scenario runs twice: on stock's own gen_tcp over the host's
loopback, and on erx_gen_tcp over the stack's `lo0`, started here with no other
interface; each step's result must be the same on both. Only `listen` and `connect`
name the backend, as on stock OTP, whose inet knows no `erx` backend; every other call
goes through gen_tcp and inet, which reach erx_gen_tcp through the dispatch they already
have.

The steps: a listening socket's options and its answers to what only a connection
answers; an accept that times out; an accepted socket that starts with the listening
socket's options at the time of the accept; controlling_process's answers to its owner,
another process, a dead process and the new owner's messages, which move with it; the new
owner's exit closing the socket; a listening socket moved to another owner; an accept
waiting when its listening socket closes, and the calls after the close; and the
listen-time answers of a port another listener holds, a local address, a bad port and the
defaults; what `listen` and `connect` raise for an option stock does not know and for
a value it does not take; and an acceptor that is not the listening socket's owner
echoing a passive connection until the peer's FIN, then closing; an active connection
shown the peer's FIN, closed by default and kept open for sends at `{exit_on_close,
false}`, as inets' request handler arms its socket; and the statistics `inet:getstat/2` answers for a listener, for
the sender of two framed sends and for their receiver once it has read them, among them
the one ssh's rekeying check asks for, `send_oct`; and the options OTP's applications in
the tree set or ask for that only stock's inet driver acts on: the watermarks, `priority`,
`delay_send` and `deliver`, kept and shown as stock shows them, and `{deliver, port}`'s
delivery.

A port held only by a loopback connection in TIME-WAIT is a case of its own, against
FreeBSD's rule: free 20 ms after the close, where macOS holds it for the full 2MSL, so
stock is its oracle on a FreeBSD host only.
""".

-include_lib("eunit/include/eunit.hrl").

-define(WAIT, 5000).
-define(LOOPBACK, {127, 0, 0, 1}).

differential_test_() ->
    {setup, fun start_stack/0, fun stop_stack/1,
     {timeout, 60,
      fun() ->
              Stock = scenario(#{listen => fun gen_tcp:listen/2, connect => connect(gen_tcp)}),
              Erx = scenario(#{listen => fun erx_gen_tcp:listen/2, connect => connect(erx_gen_tcp)}),
              ?assertEqual(length(Stock), length(Erx)),
              [?assertEqual(Expected, Got) || {Expected, Got} <- lists:zip(Stock, Erx)]
      end}}.

connect(Module) ->
    fun(Port, Opts) -> Module:connect(?LOOPBACK, Port, Opts, ?WAIT) end.

%% Each step as `{Name, Result}`, with no socket, port or pid in a result, so that the two
%% runs compare.
scenario(#{listen := Listen, connect := Connect}) ->
    {ok, L} = Listen(0, [binary, {active, false}]),
    {ok, {_, Port}} = inet:sockname(L),
    Listening =
        [{listen_opts, inet:getopts(L, [active, mode, nodelay])},
         {accept_times_out, gen_tcp:accept(L, 0)},
         {send_on_listener, gen_tcp:send(L, <<"x">>)},
         {recv_on_listener, gen_tcp:recv(L, 0, 0)},
         {peername_on_listener, inet:peername(L)},
         {shutdown_on_listener, gen_tcp:shutdown(L, write)},
         {setopts_on_listener, inet:setopts(L, [{active, once}, {nodelay, true}])},
         {bad_setopts_on_listener, inet:setopts(L, [{no_such_option, true}])},
         {listen_opts_after_setopts, inet:getopts(L, [active, mode, nodelay])}],
    {ok, C} = Connect(Port, [binary, {active, false}]),
    ok = gen_tcp:send(C, <<"hello">>),
    {ok, A} = gen_tcp:accept(L, ?WAIT),
    Accepted =
        [{first_message, receive {tcp, A, Data} -> Data after ?WAIT -> none end},
         {accepted_opts, inet:getopts(A, [active, mode, nodelay])},
         {accept_on_connection, gen_tcp:accept(A, 0)},
         {cp_to_its_owner, gen_tcp:controlling_process(A, self())},
         {cp_by_another_process, elsewhere(fun() -> gen_tcp:controlling_process(A, self()) end)},
         {cp_to_a_dead_process, gen_tcp:controlling_process(A, dead_pid())}],
    ok = inet:setopts(A, [{active, true}]),
    ok = gen_tcp:send(C, <<"moved">>),
    Queued = queued(A),
    NewOwner = spawn(fun() -> receive {report, To} -> To ! {moved, receive M -> M after ?WAIT -> none end} end,
                                   receive exit -> ok end end),
    Moved =
        [{message_queued, Queued},
         {cp_to_another_process, gen_tcp:controlling_process(A, NewOwner)},
         {moved_message, (fun() -> NewOwner ! {report, self()},
                                   receive {moved, {tcp, A, D}} -> {tcp, D}; {moved, M} -> M end end)()},
         {cp_after_giving_it_away, gen_tcp:controlling_process(A, self())},
         {new_owner_exit_closes, (fun() -> NewOwner ! exit, gen_tcp:recv(C, 0, ?WAIT) end)()}],
    Other = spawn(fun() -> receive stop -> ok end end),
    MovedListener =
        [{cp_of_the_listener, gen_tcp:controlling_process(L, Other)},
         {accept_by_former_owner, gen_tcp:accept(L, 0)}],
    Other ! stop,
    {ok, L2} = Listen(0, []),
    Test = self(),
    spawn(fun() -> Test ! {pending, gen_tcp:accept(L2, ?WAIT)} end),
    timer:sleep(200),
    ok = gen_tcp:close(L2),
    Closed =
        [{waiting_accept_at_close, receive {pending, Pending} -> Pending after ?WAIT -> none end},
         {accept_after_close, gen_tcp:accept(L2, 0)},
         {cp_after_close, gen_tcp:controlling_process(L2, self())}],
    %% The port of a listener still open: the port L had is held now only by the accepted
    %% connection's TIME-WAIT, whose length differs between hosts (time_wait_test_/0).
    {ok, L4} = Listen(0, []),
    {ok, {_, Port4}} = inet:sockname(L4),
    ListenTime =
        [{port_in_use, Listen(Port4, [])},
         {local_address, address(Listen(0, [{ip, ?LOOPBACK}]))},
         %% The wildcard in each spelling stock takes; inets' httpd passes `{ip, any}`
         %% when it has no bind_address.
         {local_loopback_name, address(Listen(0, [{ip, loopback}]))},
         {wildcard_any, address(Listen(0, [inet, {ip, any}]))},
         {wildcard_ifaddr_any, address(Listen(0, [{ifaddr, any}]))},
         {wildcard_zeros, address(Listen(0, [{ip, {0, 0, 0, 0}}]))},
         {bad_port, try Listen(70000, []) catch exit:Reason -> {exit, Reason} end},
         {unknown_option, raised(fun() -> Listen(0, [no_such_option]) end)},
         {unknown_pair_option, raised(fun() -> Listen(0, [{no_such_option, true}]) end)},
         {bad_option_value, raised(fun() -> Listen(0, [{nodelay, 2}]) end)},
         {connect_unknown_option, raised(fun() -> Connect(Port4, [no_such_option]) end)},
         {connect_unknown_pair_option, raised(fun() -> Connect(Port4, [{no_such_option, true}]) end)},
         {connect_bad_option_value, raised(fun() -> Connect(Port4, [{nodelay, 2}]) end)},
         {default_opts, (fun() -> {ok, L3} = Listen(0, []), inet:getopts(L3, [active, mode]) end)()}],
    %% An acceptor that is not the listener's owner echoes a passive connection until the
    %% peer's FIN, then closes: the peer reads its bytes back and then the end.
    {ok, L5} = Listen(0, [binary, {active, false}]),
    {ok, {_, Port5}} = inet:sockname(L5),
    spawn(fun() -> Test ! {echoed, echo(L5)} end),
    {ok, C5} = Connect(Port5, [binary, {active, false}]),
    ok = gen_tcp:send(C5, <<"echo me">>),
    ok = gen_tcp:shutdown(C5, write),
    HalfClosed =
        [{echo_after_the_peers_fin, read_to_end(C5, <<>>)},
         {acceptor_after_the_peers_fin, receive {echoed, Echoed} -> Echoed after ?WAIT -> none end}],
    %% Two sends of 3 and 1000 bytes in `{packet, 2}`, counted with their headers: 1007
    %% bytes, and a mean of 503.5 that stock reports truncated.
    {ok, L6} = Listen(0, [binary, {active, false}]),
    {ok, {_, Port6}} = inet:sockname(L6),
    {ok, C6} = Connect(Port6, [binary, {active, false}, {packet, 2}]),
    {ok, A6} = gen_tcp:accept(L6, ?WAIT),
    ok = gen_tcp:send(C6, <<"abc">>),
    ok = gen_tcp:send(C6, binary:copy(<<"z">>, 1000)),
    {ok, _} = gen_tcp:recv(A6, 1007, ?WAIT),
    Stats =
        [{listener_stats, inet:getstat(L6, [recv_oct, send_oct, send_cnt, send_max])},
         {rekey_check, inet:getstat(C6, [send_oct])},
         {sender_stats, inet:getstat(C6, [send_cnt, send_max, send_avg, recv_oct, recv_cnt])},
         {receiver_stats, inet:getstat(A6, [recv_oct, send_oct, send_cnt])},
         {no_names, inet:getstat(C6, [])},
         {unknown_name, inet:getstat(C6, [send_oct, no_such_stat])}],
    %% An active socket shown the peer's FIN: closed by default, so a send after the end
    %% is refused; at `{exit_on_close, false}`, as inets' request handler arms its socket,
    %% still open for the answer to a request the peer half closed after.
    {ok, L7} = Listen(0, [binary, {active, false}]),
    {ok, {_, Port7}} = inet:sockname(L7),
    Ended = fun(Opts) ->
                    {ok, C7} = Connect(Port7, [binary, {active, false}]),
                    {ok, A7} = gen_tcp:accept(L7, ?WAIT),
                    Set = inet:setopts(A7, Opts),
                    Read = inet:getopts(A7, [exit_on_close]),
                    ok = gen_tcp:send(C7, <<"request">>),
                    ok = gen_tcp:shutdown(C7, write),
                    Steps = [{setopts, Set}, {read_back, Read},
                             {request, receive {tcp, A7, R} -> R after ?WAIT -> none end},
                             {end_shown, receive {tcp_closed, A7} -> tcp_closed after ?WAIT -> none end},
                             {answer_after_the_end, gen_tcp:send(A7, <<"answer">>)},
                             {closed, gen_tcp:close(A7)},
                             {answer_read, read_to_end(C7, <<>>)}],
                    ok = gen_tcp:close(C7),
                    Steps
            end,
    OnClose =
        [{exit_on_close_default, Ended([{active, 16}])},
         {exit_on_close_false, Ended([{exit_on_close, false}, {active, 16}])},
         {exit_on_close_bad_value, inet:setopts(L7, [{exit_on_close, 1}])}],
    %% The options OTP's applications in the tree set or ask for that only stock's inet
    %% driver acts on, each taken and shown as stock shows it: kernel's distribution sets
    %% `{deliver, port}` (inet_tcp_dist.erl), ssh asks for `delay_send` to tell a TCP
    %% socket (ssh.erl, is_tcp_socket/1), inets asks for `priority` (http_transport.erl,
    %% getopts/2), and ssl hands a user's watermarks to inet (tls_socket.erl).
    Kept = [high_watermark, low_watermark, priority, deliver, delay_send],
    Marks = [high_watermark, low_watermark],
    Each = [{high_watermark, 65536}, {low_watermark, 32768}, {priority, 3}, {delay_send, true},
            {deliver, term}],
    {ok, L8} = Listen(0, [binary, {active, false}]),
    {ok, {_, Port8}} = inet:sockname(L8),
    Taken = [{Opt, inet:setopts(L8, [Opt])} || Opt <- Each],
    {ok, C8} = Connect(Port8, [binary, {active, false}]),
    {ok, A8} = gen_tcp:accept(L8, ?WAIT),
    SetMarks = fun(Opts) -> {inet:setopts(C8, Opts), inet:getopts(C8, Marks)} end,
    Otp = [{each_taken, Taken},
           {kept_listener, inet:getopts(L8, Kept)},
           {kept_accepted, inet:getopts(A8, Kept)},
           {kept_defaults, inet:getopts(C8, Kept)},
           {low_above_high, SetMarks([{low_watermark, 100000}])},
           {high_below_low, SetMarks([{high_watermark, 10}])},
           {negative_watermark, SetMarks([{high_watermark, -5}])},
           {watermark_past_32_bits, SetMarks([{low_watermark, 16#100000000 + 7000}])},
           {watermark_bad_value, inet:setopts(C8, [{high_watermark, big}])},
           {priority_set, {inet:setopts(C8, [{priority, 6}]), inet:getopts(C8, [priority])}},
           {deliver_bad_value, inet:setopts(C8, [{deliver, foo}])},
           {delay_send_bad_value, inet:setopts(C8, [{delay_send, 1}])}],
    DeliverPort = [inet:setopts(A8, [{deliver, port}, {active, once}]), gen_tcp:send(C8, <<"dist">>),
            receive {A8, {data, Dist}} -> Dist after ?WAIT -> none end],
    %% Port deliveries in a packet mode under `{active, 2}`, moved to a new owner with the
    %% data, which controlling_process/2 moves as stock does (the passive notice it leaves).
    Self = self(),
    Helper = spawn(fun() -> receive go -> Self ! {port_moved, collect(A8, 2)} end end),
    PortMoved = [inet:setopts(A8, [{packet, 2}]), gen_tcp:send(C8, <<0, 2, "ab", 0, 1, "c">>),
                 inet:setopts(A8, [{active, 2}]), queued(A8), gen_tcp:controlling_process(A8, Helper),
                 begin Helper ! go, receive {port_moved, MovedMsgs} -> MovedMsgs after ?WAIT -> none end end],
    PortSteps = [{deliver_port, DeliverPort}, {deliver_port_moved, PortMoved}],
    %% Every option stock answers on a connection, each asked alone over inet:options/0, so
    %% that a name answered on one side and left out on the other fails; what the host's
    %% kernel picks is shown as its kind (sized/1). Then the connection's own options as ssh and
    %% inets set and ask them: the buffers, `tos` and `keepalive`, with stock's answers to
    %% a value past 32 bits, below one and of no kind, and an answer in the order asked.
    %% A `tos` past 255 or with its ECN bits set is answered by the host's kernel, not by
    %% stock's driver, so FreeBSD's rule for it is tos_ecn_test_'s.
    {ok, L9} = Listen(0, [binary, {active, false}]),
    {ok, {_, Port9}} = inet:sockname(L9),
    {ok, C9} = Connect(Port9, [binary, {active, false}]),
    {ok, A9} = gen_tcp:accept(L9, ?WAIT),
    Answers = fun(Side, S) -> [{{Side, Name}, sized(inet:getopts(S, [Name]))} || Name <- inet:options()] end,
    SetGet = fun(Opts, Names) -> {inet:setopts(A9, Opts), inet:getopts(A9, Names)} end,
    Conn = Answers(accepted, A9) ++ Answers(connected, C9) ++
           [{buffers_set, SetGet([{recbuf, 10000}, {sndbuf, 20000}], [sndbuf, recbuf])},
            {buffer_past_32_bits, SetGet([{recbuf, 16#100000000 + 12000}], [recbuf])},
            {buffer_below_one, SetGet([{recbuf, 0}, {sndbuf, -5}], [recbuf, sndbuf])},
            {buffer_bad_value, inet:setopts(A9, [{recbuf, big}])},
            {tos_set, SetGet([{tos, 16#10}], [tos])},
            {tos_negative, SetGet([{tos, -132}], [tos])},
            {tos_past_32_bits, SetGet([{tos, 16#100000000 + 8}], [tos])},
            {keepalive_set, SetGet([{keepalive, true}], [keepalive])},
            {keepalive_bad_value, inet:setopts(A9, [{keepalive, 1}])},
            {asked_order, inet:getopts(A9, [tos, active, recbuf, nodelay, keepalive, sndbuf])},
            %% The stream still carries data both ways at the sizes set.
            {data_after, [gen_tcp:send(C9, <<"ping">>), gen_tcp:recv(A9, 4, ?WAIT),
                          gen_tcp:send(A9, <<"pong">>), gen_tcp:recv(C9, 4, ?WAIT)]}],
    _ = [gen_tcp:close(S) || S <- [C, L, L4, C5, L5, C6, A6, L6, L7, C8, A8, L8, C9, A9, L9]],
    lists:append([Listening, Accepted, Moved, MovedListener, Closed, ListenTime, HalfClosed, Stats, OnClose, Otp,
                  PortSteps, Conn]).

%% A getopts answer with what the host's kernel picks shown as its kind: a buffer's size as
%% `size`, and the multicast interface, which macOS shows as 0.0.0.0 or 0.0.0.1, as `address`.
sized({ok, [{Name, N}]}) when (Name =:= recbuf orelse Name =:= sndbuf orelse Name =:= buffer),
                              is_integer(N), N > 0 ->
    {ok, [{Name, size}]};
sized({ok, [{multicast_if, Ip}]}) ->
    {ok, [{multicast_if, case inet:is_ipv4_address(Ip) of true -> address; false -> Ip end}]};
sized(Answer) ->
    Answer.

%% The next N messages of S under `{deliver, port}`, with no socket in them.
collect(_S, 0) -> [];
collect(S, N) ->
    receive
        {S, {data, Data}} -> [{data, Data} | collect(S, N - 1)];
        {tcp_passive, S} -> [tcp_passive | collect(S, N - 1)]
    after ?WAIT -> [timeout]
    end.

%% Accepts one connection on L and sends back what each recv takes until the peer's end;
%% answers the bytes echoed and the close's answer, or the first call that failed.
echo(L) ->
    maybe
        {ok, A} ?= tagged(accept, gen_tcp:accept(L, ?WAIT)),
        {ok, N} ?= echo(A, 0),
        {ok, N, gen_tcp:close(A)}
    end.

echo(A, N) ->
    case gen_tcp:recv(A, 0, ?WAIT) of
        {ok, B} ->
            maybe
                ok ?= tagged(send, gen_tcp:send(A, B)),
                echo(A, N + byte_size(B))
            end;
        {error, closed} -> {ok, N};
        Error -> {recv, Error}
    end.

tagged(_Step, ok) -> ok;
tagged(_Step, {ok, _} = Ok) -> Ok;
tagged(Step, Error) -> {Step, Error}.

read_to_end(S, Acc) ->
    case gen_tcp:recv(S, 0, ?WAIT) of
        {ok, B} -> read_to_end(S, <<Acc/binary, B/binary>>);
        End -> {Acc, End}
    end.

%% A port that only a connection in TIME-WAIT holds, its peer one of the machine's own
%% addresses, is free once 2 * TCPTV_MSL_LOCAL, 20 ms, has passed (tcp_eff_msl and
%% tcp_twstart, sys/netinet/tcp_timewait.c:115-135 and :147-186; tcp_timer.h:77), so a
%% listen on it without reuseaddr answers ok, as in_pcbbind_avail finds nothing on the port
%% (in_pcb.c:958-998). Each side closes first once: the accepted connection, whose TIME-WAIT
%% holds the listening port, and the connecting one, whose TIME-WAIT holds its ephemeral
%% port. Stock answers the same on a FreeBSD host; on macOS it is refused for longer than
%% this waits (an MSL, net.inet.tcp.msl, of 15 s and no local one as a sysctl), so stock is
%% compared on FreeBSD only.
%% erXos's own bounds on the connection's buffers, which stock's kernel draws elsewhere: a
%% size past sb_max (FreeBSD's 2 MiB less the mbuf share, 1,864,135 bytes) leaves the buffer
%% as it was and answers `ok`, as stock's driver answers over a failed setsockopt; a size
%% within it is taken, larger or smaller, and the stream still carries data at it; and a
%% listener, which keeps no size or TOS for its connections, refuses to show or set one.
buffer_bound_test_() ->
    {setup, fun start_stack/0, fun stop_stack/1,
     fun() ->
             {ok, L} = erx_gen_tcp:listen(0, [binary, {active, false}]),
             {ok, {_, Port}} = inet:sockname(L),
             {ok, C} = erx_gen_tcp:connect(?LOOPBACK, Port, [binary, {active, false}], ?WAIT),
             {ok, A} = gen_tcp:accept(L, ?WAIT),
             {ok, [{recbuf, Initial}, {buffer, Buffer}]} = inet:getopts(A, [recbuf, buffer]),
             ?assertEqual({ok, [{recbuf, Initial}]},
                          (fun() -> ok = inet:setopts(A, [{recbuf, 1864136}]), inet:getopts(A, [recbuf]) end)()),
             ?assertEqual({ok, [{recbuf, 1864135}, {sndbuf, 1048576}]},
                          (fun() -> ok = inet:setopts(A, [{recbuf, 1864135}, {sndbuf, 1048576}]),
                                    inet:getopts(A, [recbuf, sndbuf]) end)()),
             ?assertEqual({ok, [{recbuf, 4096}]},
                          (fun() -> ok = inet:setopts(A, [{recbuf, 4096}]), inet:getopts(A, [recbuf]) end)()),
             %% Unlike stock, `recbuf` leaves `buffer` as it was (the design's "Options").
             ?assertEqual({ok, [{buffer, Buffer}]}, inet:getopts(A, [buffer])),
             %% A connect's sizes and TOS are set before its SYN, and the rounding to whole
             %% segments that follows takes no buffer past sb_max.
             {ok, C2} = erx_gen_tcp:connect(?LOOPBACK, Port, [binary, {active, false}, {sndbuf, 1864135},
                                                              {recbuf, 8192}, {tos, 16}], ?WAIT),
             {ok, A2} = gen_tcp:accept(L, ?WAIT),
             {ok, [{sndbuf, Snd2}, {recbuf, Rcv2}, {tos, 16}]} = inet:getopts(C2, [sndbuf, recbuf, tos]),
             ?assert(Snd2 =< 1864135 andalso Rcv2 >= 8192 andalso Rcv2 < Initial),
             ok = gen_tcp:send(C2, <<"syn">>),
             ?assertEqual({ok, <<"syn">>}, gen_tcp:recv(A2, 3, ?WAIT)),
             Data = binary:copy(<<"x">>, 100000),
             ok = gen_tcp:send(C, Data),
             ?assertEqual({ok, Data}, gen_tcp:recv(A, byte_size(Data), ?WAIT)),
             ?assertEqual({error, enotsup}, inet:getopts(L, [active, recbuf])),
             ?assertEqual({error, einval}, inet:setopts(L, [{sndbuf, 4096}])),
             ?assertEqual({error, einval}, erx_gen_tcp:listen(0, [{tos, 16}])),
             _ = [gen_tcp:close(S) || S <- [C, A, C2, A2, L]]
     end}.

%% FreeBSD's rule for `tos`: ip_ctloutput takes any int, checking only its size
%% (sooptcopyin, ip_output.c:1184-1205 at release/15.1.0), and keeps its low byte
%% (inp_ip_tos = optval, :1207-1208, inp_ip_tos a u_char, in_pcb.h:205); TCP then clears
%% the ECN field (inp_ip_tos &= ~IPTOS_ECN_MASK, sys/netinet/tcp_usrreq.c:1705-1707;
%% IPTOS_ECN_MASK 0x03, ip.h:133), and getopts answers what is kept. Stock's answer is its
%% host kernel's (stock on macOS is observed, not read from source, to keep the ECN bits
%% and refuse a value past 255 with einval), so the scenario sets only values both rules
%% take alike and this states FreeBSD's. The cases: ECN bits set at connect, both ECN bits set by
%% setopts, a negative value whose low byte (16#7f) has them set, the ECN field alone, and
%% values past 255, taken as their low byte.
tos_ecn_test_() ->
    {setup, fun start_stack/0, fun stop_stack/1,
     fun() ->
             {ok, L} = erx_gen_tcp:listen(0, [binary, {active, false}]),
             {ok, {_, Port}} = inet:sockname(L),
             {ok, C} = erx_gen_tcp:connect(?LOOPBACK, Port, [binary, {active, false}, {tos, 16#13}], ?WAIT),
             {ok, A} = gen_tcp:accept(L, ?WAIT),
             SetGet = fun(Tos) -> ok = inet:setopts(A, [{tos, Tos}]), inet:getopts(A, [tos]) end,
             ?assertEqual({ok, [{tos, 16#10}]}, inet:getopts(C, [tos])),
             ?assertEqual({ok, [{tos, 16#b8}]}, SetGet(16#bb)),
             ?assertEqual({ok, [{tos, 124}]}, SetGet(-129)),
             ?assertEqual({ok, [{tos, 0}]}, SetGet(3)),
             ?assertEqual({ok, [{tos, 16#a0}]}, SetGet(16#1a3)),
             ?assertEqual({ok, [{tos, 0}]}, SetGet(256)),
             _ = [gen_tcp:close(S) || S <- [C, A, L]]
     end}.

time_wait_test_() ->
    {setup, fun start_stack/0, fun stop_stack/1,
     {timeout, 60,
      fun() ->
              Erx = time_wait(fun erx_gen_tcp:listen/2, connect(erx_gen_tcp)),
              ?assertEqual([{accepted_closes_first, ok}, {connecting_closes_first, ok}], Erx),
              case os:type() of
                  {unix, freebsd} ->
                      ?assertEqual(Erx, time_wait(fun gen_tcp:listen/2, connect(gen_tcp)));
                  _ ->
                      ok
              end
      end}}.

time_wait(Listen, Connect) ->
    [{accepted_closes_first, closed_first(accepted, Listen, Connect)},
     {connecting_closes_first, closed_first(connecting, Listen, Connect)}].

%% Whether the port of the side that closes first takes a listener again within ?WAIT ms:
%% ok, or the last refusal.
closed_first(Side, Listen, Connect) ->
    {ok, L} = Listen(0, [{active, false}]),
    {ok, {_, Port}} = inet:sockname(L),
    {ok, C} = Connect(Port, [{active, false}]),
    {ok, A} = gen_tcp:accept(L, ?WAIT),
    ok = gen_tcp:close(L),
    {First, Second} = case Side of
                          accepted -> {A, C};
                          connecting -> {C, A}
                      end,
    {ok, {_, Held}} = inet:sockname(First),
    ok = gen_tcp:close(First),
    {error, closed} = gen_tcp:recv(Second, 0, ?WAIT),
    ok = gen_tcp:close(Second),
    relisten(Listen, Held, erlang:monotonic_time(millisecond) + ?WAIT).

relisten(Listen, Port, Deadline) ->
    case Listen(Port, []) of
        {ok, S} ->
            gen_tcp:close(S);
        {error, _} = Refused ->
            case erlang:monotonic_time(millisecond) < Deadline of
                true -> timer:sleep(20), relisten(Listen, Port, Deadline);
                false -> Refused
            end
    end.

%% What F raises, as `{Class, Reason}`, or what it answers.
raised(F) ->
    try F() catch Class:Reason -> {Class, Reason} end.

%% What F answers in a process of its own.
elsewhere(F) ->
    Test = self(),
    Pid = spawn(fun() -> Test ! {self(), F()} end),
    receive {Pid, Result} -> Result after ?WAIT -> none end.

dead_pid() ->
    {Pid, Ref} = spawn_monitor(fun() -> ok end),
    receive {'DOWN', Ref, process, Pid, _} -> Pid end.

%% Whether a `{tcp, S, _}` message reaches the test's mailbox, left there.
queued(S) ->
    queued(S, erlang:monotonic_time(millisecond) + ?WAIT).

queued(S, Deadline) ->
    {messages, Messages} = process_info(self(), messages),
    case [M || M <- Messages, element(1, M) =:= tcp andalso element(2, M) =:= S orelse element(1, M) =:= S] of
        [_ | _] -> true;
        [] ->
            case erlang:monotonic_time(millisecond) < Deadline of
                true -> timer:sleep(20), queued(S, Deadline);
                false -> false
            end
    end.

address({ok, S}) ->
    {ok, {Ip, _Port}} = inet:sockname(S),
    ok = gen_tcp:close(S),
    Ip;
address(Error) ->
    Error.

%% The stack with lo0 alone, unlinked so that its end fails the case rather than ending it.
%% The node runs its own stack, so the client finds the grant erx_net minted for it.
start_stack() ->
    ok = application:set_env(erx_net_client, grant, {erx_net, local_grant, []}),
    {ok, Stack} = erx_net_sup:start_link(#{interfaces => []}),
    unlink(Stack),
    Stack.

stop_stack(Stack) ->
    proc_lib:stop(Stack, shutdown, infinity),
    ok = application:unset_env(erx_net_client, grant).

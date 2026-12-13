%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_tcp_conn_heap_tests).
-moduledoc """
The garbage collections a connection makes on a keep-alive exchange
(docs/design-network-stack.md, "The connection's heap"): a connected pair over the stack's
`lo0`, both ends erx_tcp_conn processes, trades answers shaped as the httpd benchmark's
(a request of 46 bytes, an answer of a header and a 1 KiB body sent apart, nodelay on),
and each connection's collections are counted by tracing it while it serves them. At its
heap floor a connection's heap holds what lives across answers and what one answer
allocates, so it collects less than once an answer (under 1.5 is required, a margin for a
loaded host); without the floor it collects about three times an answer. In TIME-WAIT,
out of its grant's sockets, the connection gives the floor up and holds less than it.
""".

-include_lib("eunit/include/eunit.hrl").

-define(WAIT, 5000).
%% erx_tcp_conn's HEAP_FLOOR, in words.
-define(FLOOR, 6772).
-define(LOOPBACK, {127, 0, 0, 1}).
%% Answers before the count, so that both connections have reached their steady heaps.
-define(WARM, 100).
-define(ANSWERS, 400).
-define(REQUEST, <<"GET /body HTTP/1.1\r\nHost: 10.0.2.15:8080\r\n\r\n">>).
-define(HEADER, <<"HTTP/1.1 200 OK\r\nDate: Sat, 12 Dec 2026 10:00:00 GMT\r\n"
                  "Server: erx-bench\r\nContent-Length: 1024\r\n\r\n">>).

keep_alive_test_() ->
    {setup, fun start_stack/0, fun stop_stack/1, {timeout, 60, fun keep_alive/0}}.

keep_alive() ->
    {ok, L} = erx_gen_tcp:listen(0, [binary, {active, false}, {nodelay, true}]),
    {ok, Port} = inet:port(L),
    {ok, C} = erx_gen_tcp:connect(?LOOPBACK, Port, [binary, {active, false}, {nodelay, true}],
                                  ?WAIT),
    {ok, A} = gen_tcp:accept(L, ?WAIT),
    Conns = conns(),
    ?assertEqual([accepted, connected], lists:sort([Kind || {Kind, _} <- Conns])),
    Body = binary:copy(<<"0123456789abcdef">>, 64),
    ok = exchange(C, A, Body, ?WARM),
    Tracer = trace(Conns),
    ok = exchange(C, A, Body, ?ANSWERS),
    Collections = untrace(Tracer, Conns),
    %% A failure names the end that collected too often and its collections an answer.
    PerAnswer = [{Kind, maps:get(Pid, Collections, 0) / ?ANSWERS} || {Kind, Pid} <- Conns],
    ?assertEqual([], [Rate || {_, PerConn} = Rate <- PerAnswer, PerConn >= 1.5]),
    %% The accepted end closes first, so its connection is the one left in TIME-WAIT, out of
    %% its grant's sockets: there it gives the floor up and collects to what it still holds.
    {accepted, Server} = lists:keyfind(accepted, 1, Conns),
    ok = gen_tcp:close(A),
    ok = gen_tcp:close(C),
    {min_heap_size, Least} = erlang:system_info(min_heap_size),
    ok = floor_given_up(Server, Least, ?WAIT div 10),
    {total_heap_size, Held} = process_info(Server, total_heap_size),
    ?assert(Held < ?FLOOR).

%% Waits, in steps of 10 ms, for the connection's floor to fall back to the system's least.
floor_given_up(_Pid, _Least, 0) ->
    timeout;
floor_given_up(Pid, Least, Steps) ->
    {garbage_collection, GC} = process_info(Pid, garbage_collection),
    case proplists:get_value(min_heap_size, GC) of
        Least -> ok;
        _ -> receive after 10 -> floor_given_up(Pid, Least, Steps - 1) end
    end.

%% One request and its answer, N times, over the same connection.
exchange(_C, _A, _Body, 0) ->
    ok;
exchange(C, A, Body, N) ->
    ok = gen_tcp:send(C, ?REQUEST),
    {ok, _} = gen_tcp:recv(A, byte_size(?REQUEST), ?WAIT),
    ok = gen_tcp:send(A, ?HEADER),
    ok = gen_tcp:send(A, Body),
    {ok, _} = gen_tcp:recv(C, byte_size(?HEADER) + byte_size(Body), ?WAIT),
    exchange(C, A, Body, N - 1).

%% The pair's two connections, by the start each was spawned at.
conns() ->
    [{kind(F), P} || P <- processes(), {erx_tcp_conn, F, _} <- [proc_lib:initial_call(P)]].

kind(init) -> connected;
kind(accepted) -> accepted.

%% A process that counts each connection's collections, minor and major, as they start.
trace(Conns) ->
    Tracer = spawn_link(fun() -> count(#{}) end),
    [1 = erlang:trace(Pid, true, [garbage_collection, {tracer, Tracer}]) || {_, Pid} <- Conns],
    Tracer.

untrace(Tracer, Conns) ->
    [begin
         1 = erlang:trace(Pid, false, [garbage_collection]),
         Ref = erlang:trace_delivered(Pid),
         receive {trace_delivered, Pid, Ref} -> ok end
     end || {_, Pid} <- Conns],
    Tracer ! {done, self()},
    receive {counts, Tracer, Counts} -> Counts end.

count(Counts) ->
    receive
        {trace, Pid, Start, _Info} when Start =:= gc_minor_start; Start =:= gc_major_start ->
            count(maps:update_with(Pid, fun(N) -> N + 1 end, 1, Counts));
        {trace, _Pid, _End, _Info} ->
            count(Counts);
        {done, From} ->
            From ! {counts, self(), Counts}
    end.

start_stack() ->
    ok = application:set_env(erx_net_client, grant, {erx_net, local_grant, []}),
    {ok, Stack} = erx_net_sup:start_link(#{interfaces => []}),
    unlink(Stack),
    Stack.

stop_stack(Stack) ->
    proc_lib:stop(Stack, shutdown, infinity),
    ok = application:unset_env(erx_net_client, grant).

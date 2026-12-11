%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% EUnit cases of the wire rows' server (bench/erx_wire_bench.erl) on stock OTP over
%% the host's loopback, against a stand-in of the Mac client that does what each act's
%% byte names, with faults the cases ask for. test/host/erx_wire_bench_test.rb writes
%% the generator's inputs into the working directory first (inputs/block, inputs/body
%% and inputs/wire.config, the pattern's length and CRC-32 and the body's digest); its
%% seeded runs replace the server's source.

-module(erx_wire_bench_tests).

-include_lib("eunit/include/eunit.hrl").

-define(CLOCK, #{clock => <<"monotonic">>, frequency_hz => 1000000000}).
-define(LOOPBACK, {{127, 0, 0, 1}, {255, 0, 0, 0}}).
-define(SLOW, 120).

streams_are_measured_test_() ->
    {timeout, ?SLOW, fun() ->
        [In, Out] = run([<<"stream-in">>, <<"stream-out">>], #{}, #{}),
        ?assertMatch(#{status := <<"measured">>, samples := 2}, In),
        ?assertMatch(#{status := <<"measured">>, samples := 2}, Out)
    end}.

%% A stand-in that drops one 64 KiB write in a hundred delivers less than the pattern.
a_dropped_write_fails_stream_in_test_() ->
    {timeout, ?SLOW, fun() ->
        [In] = run([<<"stream-in">>], #{}, #{drop => true}),
        #{pattern_bytes := Bytes} = config(),
        Reason = iolist_to_binary(["stream-in count ", integer_to_list(Bytes - 65536),
                                   ", expected ", integer_to_list(Bytes)]),
        ?assertEqual(#{status => <<"failed">>, reason => Reason}, maps:with([status, reason], In))
    end}.

httpd_counts_its_windows_test_() ->
    {timeout, ?SLOW, fun() ->
        [Http] = run([<<"httpd">>], #{windows => 3}, #{}),
        ?assertMatch(#{status := <<"measured">>, samples := 3, windows := [[0, 0, _], [1, 0, _], [2, 0, _]]}, Http),
        #{windows := Windows} = Http,
        Counted = lists:sum([N || [_, _, N] <- Windows]),
        Received = receive {answers, 200, Got} -> Got after 0 -> 0 end,
        ?assert(lists:all(fun([_, _, N]) -> N > 0 end, Windows)),
        ?assert(Counted =< Received)
    end}.

%% A stand-in that asks for /other once in a hundred makes 404s, which fail the cell.
answers_other_than_200_fail_httpd_test_() ->
    {timeout, ?SLOW, fun() ->
        [Http] = run([<<"httpd">>], #{windows => 3}, #{other => true}),
        ?assertMatch(#{status := <<"failed">>, reason := <<"httpd made ", _/binary>>}, Http),
        ?assertEqual(<<" answers other than 200">>, binary:part(maps:get(reason, Http), {byte_size(maps:get(reason, Http)), -23}))
    end}.

%% A load that stops in window 3 of 5 leaves the plan unended.
a_load_that_stops_early_is_partial_test_() ->
    {timeout, ?SLOW, fun() ->
        [Http] = run([<<"httpd">>], #{windows => 5}, #{stop_ms => 1000 + 3 * 500 + 250}),
        ?assertEqual(#{status => <<"partial">>, reason => <<"load ended in window 3">>},
                     maps:with([status, reason], Http))
    end}.

%% An httpd cell that names one scheduler serves with one online, as erl-start's node runs,
%% and the node has its own count back after it; the cell without one serves at the
%% node's own.
httpd_serves_at_its_cells_schedulers_test_() ->
    {timeout, ?SLOW, fun() ->
        Own = erlang:system_info(schedulers_online),
        ?assert(Own > 1),
        Cells = [#{operation => <<"httpd">>, parameters => #{}},
                 #{operation => <<"httpd">>, parameters => #{'schedulers-online' => 1}}],
        ok = unseen_online(),
        Measured = run([], #{windows => 2, cells => Cells}, #{}),
        ?assertEqual([<<"measured">>, <<"measured">>], [maps:get(status, Cell) || Cell <- Measured]),
        ?assertEqual([Own, 1], [receive {online, N} -> N after 0 -> none end || _ <- Cells]),
        ?assertEqual(Own, erlang:system_info(schedulers_online))
    end}.

%% Drops what earlier cases' stand-ins said: the cases share this process's mailbox.
unseen_online() ->
    receive {online, _} -> unseen_online() after 0 -> ok end.

%% A scheduler count above the node's fails its cell and leaves the node's own.
more_schedulers_than_the_node_has_fail_httpd_test_() ->
    {timeout, ?SLOW, fun() ->
        Own = erlang:system_info(schedulers_online),
        Over = erlang:system_info(schedulers) + 1,
        [Http] = run([], #{cells => [#{operation => <<"httpd">>, parameters => #{'schedulers-online' => Over}}]}, #{}),
        Reason = <<"the node has fewer than ", (integer_to_binary(Over))/binary, " schedulers">>,
        ?assertEqual(#{status => <<"failed">>, reason => Reason}, maps:with([status, reason], Http)),
        ?assertEqual(Own, erlang:system_info(schedulers_online))
    end}.

%% A peer outside the link's subnet: its stream connection is closed unread, its request
%% is answered 403, and the cell is failed.
a_peer_off_the_link_is_refused_test_() ->
    {timeout, ?SLOW, fun() ->
        [In] = run([<<"stream-in">>], #{link => {{0, 0, 0, 0}, {255, 255, 255, 255}}}, #{off_link => true}),
        ?assertEqual(#{status => <<"failed">>, reason => <<"a peer off the wired link">>},
                     maps:with([status, reason], In)),
        ?assertEqual(403, receive {refused, Code} -> Code after 0 -> none end)
    end}.

%% No address on the wired interface within the wait: every cell is unsupported, and
%% nothing listens.
no_address_is_unsupported_test() ->
    Arguments = maps:remove(link, arguments([<<"stream-in">>, <<"httpd">>], #{})),
    Started = erlang:monotonic_time(millisecond),
    Cells = erx_wire_bench:cells(Arguments#{interface => "erx-no-such-interface", address_ms => 600},
                                 ?CLOCK),
    ?assert(erlang:monotonic_time(millisecond) - Started >= 600),
    ?assertEqual([#{status => <<"unsupported">>, reason => <<"no address">>}],
                 lists:usort([maps:with([status, reason], Cell) || Cell <- Cells])).

%% A rate cell's lines are its WINDOW lines and then its BENCH line.
rate_cell_lines_test() ->
    Cell = #{status => <<"measured">>, samples => 2, windows => [[0, 0, 5], [1, 0, 7]]},
    [W0, W1, Bench] = [Line || {_, _} = G <- [{x, y}], Line <- lines(Cell, G)],
    ?assertMatch(<<"WINDOW {", _/binary>>, W0),
    ?assertMatch(<<"WINDOW {", _/binary>>, W1),
    ?assertMatch(<<"BENCH {", _/binary>>, Bench),
    ?assertEqual(nomatch, binary:match(Bench, <<"windows">>)).

lines(Cell, _) ->
    [erx_bench_hist:window_line(W) || W <- maps:get(windows, Cell)]
        ++ [erx_bench_hist:cell_line(maps:remove(windows, Cell))].

%% The server's cells for Operations, with a stand-in peer of Faults running beside it.
run(Operations, Given, Faults) ->
    Arguments = arguments(Operations, Given),
    Test = self(),
    {Peer, Watch} = spawn_monitor(fun() -> peer(Arguments, Faults, Test) end),
    try
        erx_wire_bench:cells(Arguments, ?CLOCK)
    after
        exit(Peer, kill),
        receive {'DOWN', Watch, process, Peer, _} -> ok end
    end.

arguments(Operations, Given) ->
    #{pattern_bytes := Bytes, pattern_crc := Crc, body_md5 := Md5} = config(),
    Base = #{benchmark => <<"wire">>, warmup => 1, samples => 2, windows => 3, window_ms => 500,
             cells => [#{operation => Op, parameters => #{}} || Op <- Operations],
             stream_port => free_port(), http_port => free_port(), tmp => <<".">>,
             block => <<"inputs/block">>, pattern_bytes => Bytes, pattern_crc => Crc,
             body => <<"inputs/body">>, body_md5 => Md5, link => ?LOOPBACK},
    maps:merge(Base, Given).

config() -> maps:from_list(element(2, file:consult("inputs/wire.config"))).

free_port() ->
    {ok, Socket} = gen_tcp:listen(0, [{ip, {127, 0, 0, 1}}]),
    {ok, Port} = inet:port(Socket),
    ok = gen_tcp:close(Socket),
    Port.

%% The stand-in Mac client: connects, reads the act's byte, does the act, again; at
%% each H it tells Test the schedulers online while the server serves.
peer(#{stream_port := Port} = Arguments, Faults, Test) ->
    case gen_tcp:connect({127, 0, 0, 1}, Port, [binary, {active, false}, {exit_on_close, false}], 1000) of
        {ok, Socket} ->
            act(gen_tcp:recv(Socket, 1, 60000), Socket, Arguments, Faults, Test),
            peer(Arguments, Faults, Test);
        {error, _} ->
            timer:sleep(20),
            peer(Arguments, Faults, Test)
    end.

act({ok, <<"I">>}, Socket, #{pattern_bytes := Bytes}, Faults, _Test) ->
    {ok, Block} = file:read_file("inputs/block"),
    Dropped = maps:get(drop, Faults, false),
    [ok = gen_tcp:send(Socket, Block) || N <- lists:seq(1, Bytes div 65536), not (Dropped andalso N rem 100 =:= 99)],
    ok = gen_tcp:shutdown(Socket, write),
    _ = gen_tcp:recv(Socket, 0, 10000),
    gen_tcp:close(Socket);
act({ok, <<"O">>}, Socket, _Arguments, _Faults, _Test) ->
    {Count, Crc} = drained(Socket, 0, 0),
    ok = gen_tcp:send(Socket, <<Count:64, Crc:32>>),
    gen_tcp:close(Socket);
act({ok, <<"H">>}, Socket, Arguments, Faults, Test) ->
    {ok, <<Seconds>>} = gen_tcp:recv(Socket, 1, 10000),
    Test ! {online, erlang:system_info(schedulers_online)},
    ok = gen_tcp:close(Socket),
    Ms = min(Seconds * 1000, maps:get(stop_ms, Faults, Seconds * 1000)),
    load(Arguments, Faults, Test, Ms);
act({ok, <<"E">>}, Socket, _Arguments, _Faults, _Test) ->
    gen_tcp:close(Socket),
    receive never -> ok end;
act({error, closed}, Socket, #{http_port := Http}, #{off_link := true}, Test) ->
    gen_tcp:close(Socket),
    {ok, Get} = gen_tcp:connect({127, 0, 0, 1}, Http, [binary, {active, false}, {packet, http_bin}]),
    {Code, _} = got(Get, <<"/body">>),
    Test ! {refused, Code},
    gen_tcp:close(Get);
act(_Other, Socket, _Arguments, _Faults, _Test) ->
    gen_tcp:close(Socket).

drained(Socket, Count, Crc) ->
    case gen_tcp:recv(Socket, 0, 10000) of
        {ok, Data} -> drained(Socket, Count + byte_size(Data), erlang:crc32(Crc, Data));
        {error, closed} -> {Count, Crc}
    end.

%% Four connections asking for /body for Ms from the first answer, keep-alive; the
%% 200s received are sent to Test.
load(#{http_port := Http}, Faults, Test, Ms) ->
    Self = self(),
    Until = erlang:monotonic_time(millisecond) + Ms,
    Workers = [spawn_link(fun() -> Self ! {done, worker(Http, Faults, Until, 0, 0)} end) || _ <- lists:seq(1, 4)],
    Got = lists:sum([receive {done, N} -> N end || _ <- Workers]),
    Test ! {answers, 200, Got}.

worker(Http, Faults, Until, Asked, Got) ->
    {ok, Socket} = gen_tcp:connect({127, 0, 0, 1}, Http, [binary, {active, false}, {packet, http_bin}]),
    asking(Socket, Faults, Until, Asked, Got).

asking(Socket, Faults, Until, Asked, Got) ->
    case erlang:monotonic_time(millisecond) >= Until of
        true -> gen_tcp:close(Socket), Got;
        false ->
            Path = case maps:get(other, Faults, false) andalso Asked rem 100 =:= 99 of
                       true -> <<"/other">>;
                       false -> <<"/body">>
                   end,
            {Code, _} = got(Socket, Path),
            asking(Socket, Faults, Until, Asked + 1, Got + case Code of 200 -> 1; _ -> 0 end)
    end.

%% One GET of Path on a keep-alive connection: its status and body.
got(Socket, Path) ->
    ok = inet:setopts(Socket, [{packet, http_bin}]),
    ok = gen_tcp:send(Socket, [<<"GET ">>, Path, <<" HTTP/1.1\r\nHost: erx\r\n\r\n">>]),
    {ok, {http_response, _, Code, _}} = gen_tcp:recv(Socket, 0, 10000),
    Length = headers(Socket, 0),
    ok = inet:setopts(Socket, [{packet, raw}]),
    Body = case Length of
               0 -> <<>>;
               _ -> {ok, Bytes} = gen_tcp:recv(Socket, Length, 10000), Bytes
           end,
    {Code, Body}.

headers(Socket, Length) ->
    case gen_tcp:recv(Socket, 0, 10000) of
        {ok, {http_header, _, 'Content-Length', _, Value}} -> headers(Socket, binary_to_integer(Value));
        {ok, {http_header, _, _, _, _}} -> headers(Socket, Length);
        {ok, http_eoh} -> Length
    end.

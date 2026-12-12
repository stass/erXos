%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(httpd_handler_tests).
-moduledoc """
inets' request handler keeps its socket at `{active, N}` and re-arms it at the passive
notice, so an answer costs no `setopts` (docs/design-runtime.md, edit 91). Each client
below talks to httpd on the loopback twice: first with stock's handler and httpd_socket,
then with the tree's (test/host/httpd_handler_test.rb compiles them into tree/, off the code
path), and the
two byte streams, Date lines aside, must be the same: pipelined requests in one write and
in many, a chunked upload and a Content-Length body split across writes, each followed by
pipelined requests, and pipelined requests followed by the client's half close. The tree's
handler must also make at most one `setopts` for each N deliveries, where stock makes one
an answer, and with either handler an answer that closes the socket must end its handler.
""".

-include_lib("eunit/include/eunit.hrl").
-include_lib("inets/include/httpd.hrl").

-export([do/1]).

-define(ANSWERS, 300).

handler_test_() ->
    {setup, fun started/0, fun stopped/1,
     fun(Port) ->
         {timeout, 120, [{"answers are stock's, in order, with fewer setopts",
                          fun() -> answers_as_stock(Port) end}]}
     end}.

started() ->
    {ok, _} = application:ensure_all_started(inets),
    {ok, Root} = file:get_cwd(),
    {ok, Pid} = inets:start(httpd, [{port, 0}, {bind_address, {127, 0, 0, 1}}, {ipfamily, inet},
                                    {server_name, "erx-test"}, {server_root, Root},
                                    {document_root, Root}, {modules, [?MODULE]},
                                    {max_keep_alive_request, 10 * ?ANSWERS}]),
    [{port, Port}] = httpd:info(Pid, [port]),
    Port.

stopped(_Port) ->
    application:stop(inets).

answers_as_stock(Port) ->
    {module, httpd_request_handler} = code:ensure_loaded(httpd_request_handler),
    Stock = [run(Port, Client) || Client <- clients()],
    ?assertEqual(0, handlers_after_closing_answer(Port)),
    {ok, Work} = file:get_cwd(),
    {module, httpd_socket} = code:ensure_loaded(httpd_socket),
    [begin
         true = code:soft_purge(M),
         {module, M} = code:load_abs(filename:join([Work, "tree", M]))
     end || M <- [httpd_request_handler, httpd_socket]],
    Tree = [run(Port, Client) || Client <- clients()],
    ?assertEqual(0, handlers_after_closing_answer(Port)),
    ?assertEqual([S || {S, _} <- Stock], [T || {T, _} <- Tree]),
    %% A client that waits for each answer makes one delivery a request: stock re-arms for
    %% each, the tree arms once and re-arms every N.
    [{_, {StockCalls, Answers}} | _] = Stock,
    [{_, {TreeCalls, Answers}} | _] = Tree,
    ?assert(StockCalls >= Answers),
    ?assert(TreeCalls =< Answers div active_n() + 1).

%% Each client is how it writes (each write after the answer to the one before, or all at
%% once), its writes, and the number of answers it reads before the server closes.
clients() ->
    Gets = [get(N) || N <- lists:seq(1, ?ANSWERS - 1)] ++ [last()],
    Chunked = [<<"POST /up HTTP/1.1\r\nHost: t\r\nTransfer-Encoding: chunked\r\n\r\n">>]
        ++ [[integer_to_binary(byte_size(C), 16), "\r\n", C, "\r\n"] || C <- pieces()]
        ++ [<<"0\r\n\r\n">>, get(1), get(2), last()],
    Body = iolist_to_binary(pieces()),
    Sized = [[<<"POST /sized HTTP/1.1\r\nHost: t\r\nContent-Length: ">>,
              integer_to_binary(byte_size(Body)), "\r\n\r\n"]]
        ++ pieces() ++ [get(1), last()],
    [{lockstep, Gets, ?ANSWERS}, {burst, [iolist_to_binary(Gets)], ?ANSWERS}, {burst, Gets, ?ANSWERS},
     {burst, Chunked, 4}, {burst, Sized, 3},
     {half_close, [iolist_to_binary(lists:sublist(Gets, 5))], 5}].

get(N) -> iolist_to_binary(["GET /n/", integer_to_list(N), " HTTP/1.1\r\nHost: t\r\n\r\n"]).
last() -> <<"GET /last HTTP/1.1\r\nHost: t\r\nConnection: close\r\n\r\n">>.
pieces() -> [binary:copy(<<(C + $a)>>, 7 * C + 1) || C <- lists:seq(0, 20)].

%% The answers' bytes, Date lines dropped, and the server's setopts calls and the answers.
run(Port, {How, Writes, Answers}) ->
    {module, http_transport} = code:ensure_loaded(http_transport),
    1 = erlang:trace_pattern({http_transport, setopts, 3}, true, [call_count]),
    {ok, Socket} = gen_tcp:connect({127, 0, 0, 1}, Port, [binary, {active, false}, {nodelay, true}]),
    Bytes = case How of
                burst ->
                    [ok = gen_tcp:send(Socket, W) || W <- Writes],
                    received(Socket, <<>>);
                half_close ->
                    [ok = gen_tcp:send(Socket, W) || W <- Writes],
                    ok = gen_tcp:shutdown(Socket, write),
                    received(Socket, <<>>);
                lockstep ->
                    iolist_to_binary([begin ok = gen_tcp:send(Socket, W), answer(Socket, <<>>) end
                                      || W <- Writes])
            end,
    {call_count, Calls} = erlang:trace_info({http_transport, setopts, 3}, call_count),
    erlang:trace_pattern({http_transport, setopts, 3}, false, [call_count]),
    ?assertEqual(Answers, length(binary:matches(Bytes, <<"HTTP/1.1 200 OK\r\n">>))),
    {re:replace(Bytes, <<"\r\nDate: [^\r]*">>, <<>>, [global, {return, binary}]), {Calls, Answers}}.

%% One whole answer: its head, then its Content-Length of body.
answer(Socket, Acc) ->
    case binary:split(Acc, <<"\r\n\r\n">>) of
        [Head, Body] ->
            {match, [Length]} = re:run(Head, <<"\r\nContent-Length: ([0-9]+)">>,
                                       [caseless, {capture, all_but_first, binary}]),
            case byte_size(Body) >= binary_to_integer(Length) of
                true -> Acc;
                false -> answer(Socket, more(Socket, Acc))
            end;
        [_] ->
            answer(Socket, more(Socket, Acc))
    end.

more(Socket, Acc) ->
    {ok, Data} = gen_tcp:recv(Socket, 0, 10000),
    <<Acc/binary, Data/binary>>.

received(Socket, Acc) ->
    case gen_tcp:recv(Socket, 0, 10000) of
        {ok, Data} -> received(Socket, <<Acc/binary, Data/binary>>);
        {error, closed} -> Acc
    end.

%% An answer that closes the socket itself (a body of nobody) on a keep-alive connection:
%% the handler must stop at once, not wait out its keep-alive timeout. Returns the handlers
%% still running two seconds after the server closed.
handlers_after_closing_answer(Port) ->
    {ok, Socket} = gen_tcp:connect({127, 0, 0, 1}, Port, [binary, {active, false}]),
    ok = gen_tcp:send(Socket, <<"GET /nobody HTTP/1.1\r\nHost: t\r\n\r\n">>),
    <<"HTTP/1.1 200 OK", _/binary>> = received(Socket, <<>>),
    ok = gen_tcp:close(Socket),
    handlers(20).

handlers(Tries) ->
    case [P || P <- processes(), {httpd_request_handler, _, _} <- [proc_lib:initial_call(P)]] of
        [] -> 0;
        Running when Tries =:= 0 -> length(Running);
        _ -> timer:sleep(100), handlers(Tries - 1)
    end.

%% The handler's N, which the host test sets with -DHTTPD_ACTIVE_N for the tree's build.
active_n() -> list_to_integer(os:getenv("HTTPD_ACTIVE_N", "16")).

%% Every answer names its request and holds the body it was sent, so a reordered,
%% lost or merged request changes the bytes.
do(#mod{request_uri = "/nobody"}) ->
    {break, [{response, {response, [{code, 200}, {content_length, "0"}], nobody}}]};
do(#mod{method = Method, request_uri = Uri, entity_body = Body}) ->
    Answer = iolist_to_binary([Method, " ", Uri, " ", Body]),
    {break, [{response, {response, [{code, 200}, {content_length, integer_to_list(byte_size(Answer))}],
                         Answer}}]}.

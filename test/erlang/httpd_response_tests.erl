%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(httpd_response_tests).
-moduledoc """
inets' httpd answers a module's `{response, Header, Body}` with one `gen_tcp:send` of the
head and the body together, where stock sends them in two (docs/design-runtime.md, edit
88). The server runs on the loopback with this module as its one module, and every
`gen_tcp:send` is traced.
""".

-include_lib("eunit/include/eunit.hrl").
-include_lib("inets/include/httpd.hrl").

-export([do/1]).

-define(BODY, <<"hello, one send">>).

httpd_test_() ->
    {setup, fun started/0, fun stopped/1,
     fun(Port) ->
         [{"a body answer is one send of head and body", fun() -> one_send(Port) end}]
     end}.

started() ->
    {ok, _} = application:ensure_all_started(inets),
    {ok, Root} = file:get_cwd(),
    {ok, Pid} = inets:start(httpd, [{port, 0}, {bind_address, {127, 0, 0, 1}}, {ipfamily, inet},
                                    {server_name, "erx-test"}, {server_root, Root},
                                    {document_root, Root}, {modules, [?MODULE]}]),
    [{port, Port}] = httpd:info(Pid, [port]),
    Port.

stopped(_Port) ->
    application:stop(inets).

one_send(Port) ->
    1 = erlang:trace_pattern({gen_tcp, send, 2}, true, [global]),
    _ = erlang:trace(all, true, [call]),
    {ok, Socket} = gen_tcp:connect({127, 0, 0, 1}, Port, [binary, {active, false}]),
    ok = gen_tcp:send(Socket, <<"GET /x HTTP/1.1\r\nHost: t\r\nConnection: close\r\n\r\n">>),
    Answer = received(Socket, <<>>),
    _ = erlang:trace(all, false, [call]),
    Sends = [iolist_to_binary(Data) || {trace, _, call, {gen_tcp, send, [S, Data]}} <- traced(), S =/= Socket],
    ?assertMatch(<<"HTTP/1.1 200 ", _/binary>>, Answer),
    ?assertEqual([Answer], Sends),
    ?assertEqual(?BODY, binary:part(Answer, byte_size(Answer), -byte_size(?BODY))).

received(Socket, Acc) ->
    case gen_tcp:recv(Socket, 0, 5000) of
        {ok, Data} -> received(Socket, <<Acc/binary, Data/binary>>);
        {error, closed} -> Acc
    end.

traced() ->
    receive {trace, _, call, _} = T -> [T | traced()] after 200 -> [] end.

do(#mod{}) ->
    {break, [{response, {response, [{code, 200}, {content_length, integer_to_list(byte_size(?BODY))}], ?BODY}}]}.

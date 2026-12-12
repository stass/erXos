%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(httpd_trailer_tests).
-moduledoc """
A chunked message's trailer never sets a header field inets interprets
(docs/design-runtime.md, edit 92): `http_chunk:handle_headers/2` takes the
decoded body's length from the decoder, and a trailer field that names one of
the header record's fields (`content-length`, `transfer-encoding`, `host`,
`location` and the rest) is dropped, where stock merges it over the header
section; `warning`, which mod_esi sends as a trailer, is the one kept.
The end-to-end case pipelines a chunked POST whose trailer says
`Content-Length: 1` and a GET on one connection to an httpd on the loopback
whose one module echoes each request: stock answers the POST with a one-byte
body and parses the rest of the chunk data as the next request.
""".

-include_lib("eunit/include/eunit.hrl").
-include_lib("inets/include/httpd.hrl").
-include("http_internal.hrl").

-export([do/1]).

httpd_test_() ->
    {setup, fun started/0, fun stopped/1,
     fun(Port) ->
         [{"a trailer Content-Length does not split a pipelined stream", fun() -> pipelined(Port) end}]
     end}.

request_trailer_test() ->
    Decoded = decoded(<<"Content-Length: 1\r\nHost: evil\r\nTransfer-Encoding: gzip\r\nX-Sum: 7\r\n">>),
    Headers = http_chunk:handle_headers(#http_request_h{'transfer-encoding' = "chunked", host = "t",
                                                        warning = "199 head", other = [{"x-a", "1"}]},
                                        Decoded),
    ?assertMatch(#http_request_h{'content-length' = "8", 'transfer-encoding' = undefined, host = "t",
                                 warning = "199 head"}, Headers),
    ?assertEqual([{"x-sum", "7"}, {"x-a", "1"}], Headers#http_request_h.other).

response_trailer_test() ->
    Decoded = decoded(<<"Content-Length: 1\r\nLocation: /evil\r\nConnection: close\r\nWarning: 199 late\r\n"
                        "X-Sum: 7\r\n">>),
    Headers = http_chunk:handle_headers(#http_response_h{'transfer-encoding' = "chunked"}, Decoded),
    ?assertMatch(#http_response_h{'content-length' = "8", 'transfer-encoding' = undefined,
                                  location = undefined, connection = undefined, warning = "199 late"}, Headers),
    ?assertEqual([{"x-sum", "7"}], Headers#http_response_h.other).

decoded(Trailer) ->
    {ok, {Lines, <<"GET /x H">>}} =
        http_chunk:decode(<<"8\r\nGET /x H\r\n0\r\n", Trailer/binary, "\r\n">>, nolimit, nolimit),
    Lines.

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

pipelined(Port) ->
    {ok, Socket} = gen_tcp:connect({127, 0, 0, 1}, Port, [binary, {active, false}]),
    ok = gen_tcp:send(Socket, <<"POST /a HTTP/1.1\r\nHost: t\r\nTransfer-Encoding: chunked\r\n\r\n"
                                "8\r\nGET /x H\r\n0\r\nContent-Length: 1\r\n\r\n"
                                "GET /b HTTP/1.1\r\nHost: t\r\nConnection: close\r\n\r\n">>),
    Answers = binary:split(received(Socket, <<>>), <<"HTTP/1.1 ">>, [global, trim_all]),
    ?assertEqual([{200, <<"POST /a GET /x H">>}, {200, <<"GET /b ">>}], [answer(A) || A <- Answers]).

answer(<<Code:3/binary, _/binary>> = Answer) ->
    [_Head, Body] = binary:split(Answer, <<"\r\n\r\n">>),
    {binary_to_integer(Code), Body}.

received(Socket, Acc) ->
    case gen_tcp:recv(Socket, 0, 5000) of
        {ok, Data} -> received(Socket, <<Acc/binary, Data/binary>>);
        {error, closed} -> Acc
    end.

do(#mod{method = Method, request_uri = Uri, entity_body = Body}) ->
    Echo = list_to_binary([Method, " ", Uri, " ", Body]),
    {break, [{response, {response, [{code, 200}, {content_length, integer_to_list(byte_size(Echo))}], Echo}}]}.

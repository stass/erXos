%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(httpd_request_tests).
-moduledoc """
inets' request parsing (docs/design-runtime.md, edit 90) against stock's: the tree's
`httpd_request` and `http_request` run beside stock's own source compiled as
`httpd_request_stock` and `http_request_stock` (test/host/httpd_request_test.rb). A
request target that is already normal skips `uri_string:normalize/1`, the method and the
target are not stripped, and a field value loses only its SP and HTAB at either end.
Every request target and every header line of the enumerated sets parses as stock parses
it; the one difference is a field value that starts or ends in VT, FF, CR, LF or byte
0x85, which stock also trims. `uri_string`, `httpd_util` and both copies are the tree's,
so the normal-path check is held to the tree's normalization.
""".

-include_lib("eunit/include/eunit.hrl").

-define(OPTIONS, [{max_uri, nolimit}, {max_header, nolimit}, {max_version, 8},
                  {max_method, 8}, {max_content_length, 100000000},
                  {customize, httpd_custom}]).

%% The bytes stock's string:trim/1 takes for white space beyond SP and HTAB. A request's
%% header line ends at LF, but a chunked body's trailer line ends at CRLF and may hold one.
-define(NOT_OWS, [$\n, $\v, $\f, $\r, 16#85]).

parse_test_() ->
    [{"a plain request parses without normalize, strip or trim", fun plain_request_is_cheap/0},
     {"every enumerated request target validates as stock", fun targets_validate_as_stock/0},
     {"every enumerated header line splits as stock", fun header_lines_split_as_stock/0},
     {"a value loses only SP and HTAB at its ends", fun value_keeps_other_white_space/0},
     {"enumerated requests parse as stock", fun requests_parse_as_stock/0}].

%% The calls the profile priced: one normalize, two strips and three trims an answer.
plain_request_is_cheap() ->
    Request = <<"GET /a/b-c_d~e/index.html HTTP/1.1\r\nHost: t\r\nAccept: */*\r\n\r\n">>,
    Counted = [{uri_string, normalize, 1}, {string, strip, 1}, {string, trim, 1},
               {string, trim, 2}, {string, trim, 3}],
    [{module, M} = code:ensure_loaded(M) || {M, _, _} <- Counted],
    %% Only the parsing process's calls are traced, so no other process's call counts.
    [1 = erlang:trace_pattern(MFA, true, [local]) || MFA <- Counted],
    Parent = self(),
    Parser = spawn_link(fun() ->
                                receive go -> ok end,
                                {ok, {Method, Uri, Version, _, <<>>}} = httpd_request:parse([Request, ?OPTIONS]),
                                Parent ! {parsed, httpd_request:validate(Method, Uri, Version)}
                        end),
    1 = erlang:trace(Parser, true, [call, {tracer, self()}]),
    Parser ! go,
    {ok, Uri} = receive {parsed, Parsed} -> Parsed end,
    Delivered = erlang:trace_delivered(Parser),
    receive {trace_delivered, _, Delivered} -> ok end,
    [erlang:trace_pattern(MFA, false, [local]) || MFA <- Counted],
    Calls = traced_calls(),
    Counts = [{MFA, length([C || C <- Calls, C =:= MFA])} || MFA <- Counted],
    ?assertEqual("/a/b-c_d~e/index.html", Uri),
    %% The version keeps its strip: it ends at CRLF, not at a space.
    ?assertEqual([{{uri_string, normalize, 1}, 0}, {{string, strip, 1}, 1},
                  {{string, trim, 1}, 0}, {{string, trim, 2}, 0}, {{string, trim, 3}, 0}],
                 Counts).

traced_calls() ->
    receive {trace, _, call, {M, F, Args}} -> [{M, F, length(Args)} | traced_calls()]
    after 0 -> []
    end.

%% Every target up to five characters over an alphabet holding each character the
%% normal-path check treats apart (unreserved letters, ".", "/", "%" with hex digits)
%% and ones it refuses (reserved, white space, a byte above 127).
targets_validate_as_stock() ->
    Alphabet = "/.a~%2F?:@ \t" ++ [16#e9],
    Differ = [T || T <- strings(Alphabet, 5),
                   httpd_request:validate("GET", T, "HTTP/1.1")
                       =/= httpd_request_stock:validate("GET", T, "HTTP/1.1")],
    ?assertEqual([], Differ).

%% Every line up to six characters over a name, the colon and every byte stock trims.
header_lines_split_as_stock() ->
    Alphabet = "aB: \t" ++ ?NOT_OWS,
    Differ = [L || L <- strings(Alphabet, 6), not split_as_stock(L)],
    ?assertEqual([], Differ),
    %% And every byte, beside the colon and at a value's ends.
    Bytes = [[B, $:, $a] || B <- lists:seq(0, 255)] ++ [[$a, B, $:, $a] || B <- lists:seq(0, 255)]
        ++ [[$a, $:, B, $a, B] || B <- lists:seq(0, 255)],
    ?assertEqual([], [L || L <- Bytes, not split_as_stock(L)]).

%% A line splits as stock's does, the field name and whether the line is refused or
%% skipped always, and the value too unless they differ only in that the tree's is the
%% raw value trimmed of SP and HTAB alone.
split_as_stock(Line) ->
    case {http_request:key_value(Line), http_request_stock:key_value(Line)} of
        {Same, Same} -> true;
        {{Name, Value}, {Name, _}} ->
            [_ | Raw] = lists:dropwhile(fun(C) -> C =/= $: end, Line),
            Value =:= string:trim(Raw, both, " \t");
        _ -> false
    end.

value_keeps_other_white_space() ->
    ?assertEqual({"x", "a b"}, http_request:key_value("X: \t a b \t ")),
    ?assertEqual({"x", "a"}, http_request_stock:key_value("X: a\v")),
    ?assertEqual({"x", "a\v"}, http_request:key_value("X: a\v")),
    ?assertEqual({"x", "\fa\r"}, http_request:key_value("X: \fa\r")),
    ?assertEqual({"x", "a\v"}, http_request:key_value("X: a\v ")),
    ?assertEqual({"x", "\v a"}, http_request:key_value("X: \v a")),
    %% 0x85 is obs-text, a valid field-value byte (RFC 9110 5.5) that stock drops.
    ?assertEqual({"x", [16#85, $a, 16#85]}, http_request:key_value([$X, $:, 16#85, $a, 16#85])),
    ?assertEqual({"x", "a"}, http_request_stock:key_value([$X, $:, 16#85, $a, 16#85])),
    %% White space before the colon is refused as stock refuses it, any of stock's.
    [?assertEqual({error, whitespace_before_colon}, http_request:key_value([$X, C, $:, $a]))
     || C <- " \t" ++ ?NOT_OWS].

requests_parse_as_stock() ->
    Lines = ["GET / HTTP/1.1", "GET  / HTTP/1.1", "GET /a  HTTP/1.1", "GET /a HTTP/1.1 ",
             "GET /a\tb HTTP/1.1", "\tGET /a HTTP/1.1", "GET /./a/../b HTTP/1.1",
             "POST //x//y HTTP/1.0", "GET http://H/a//b HTTP/1.1", "GET /%7e?q=%41 HTTP/1.1"],
    Headers = ["Host: t\r\n", "Host: t\r\nContent-Length:  5 \t\r\n",
               "Transfer-Encoding:\tchunked\r\n", "Host :t\r\n", "Bad\r\nHost: t\r\n",
               "Content-Length: 5\r\nContent-Length: 5\r\n",
               "Content-Length: 5\r\nTransfer-Encoding: chunked\r\n"],
    Differ = [R || Line <- Lines, Header <- Headers,
                   R <- [iolist_to_binary([Line, "\r\n", Header, "\r\nbody"])],
                   parsed(httpd_request, R) =/= parsed(httpd_request_stock, R)],
    ?assertEqual([], Differ).

parsed(Module, Request) ->
    case Module:parse([Request, ?OPTIONS]) of
        {ok, {Method, Uri, Version, _, _} = Parsed} ->
            {Parsed, Module:validate(Method, Uri, Version)};
        Other ->
            Other
    end.

strings(_, 0) -> [[]];
strings(Alphabet, N) -> [[]] ++ [[C | S] || C <- Alphabet, S <- strings(Alphabet, N - 1)].

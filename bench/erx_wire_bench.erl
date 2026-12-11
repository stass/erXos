%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_wire_bench).
-moduledoc """
The wire rows' server (docs/design-bench.md, "Workloads: real work and the
wire"): the board's half of a bulk stream each way and of an HTTP server under
load, with the development Mac as the wire's far end. The board leads: for each
act it accepts one connection on its stream port and writes the act's byte, and
the Mac client (tools/erx bench wire-peer) does what the byte names:

  I        the Mac writes the stream pattern and half-closes; the server reads
           to the end, taking the count and CRC-32 as the bytes arrive, timed
           from the first byte read to the end of the stream (stream-in)
  O        the server writes the pattern in 64 KiB sends and half-closes; the
           Mac answers its count and CRC-32 in twelve bytes, big-endian, timed
           from the first send to the answer's last byte (stream-out)
  H, D     the Mac runs its load generator for D seconds against /body on the
           HTTP port, then connects again (httpd)
  E        the run is over

Every expected value is the generator's: the pattern is the generator's 64 KiB
block repeated to its length, whose count and CRC-32 the harness gives, and the
body is checked against its digest once when it is loaded. httpd's one module is
this one (do/1): it answers a GET of /body with the body from memory as a 200, a
peer off the wired link with 403 and anything else with 404, and counts each
answer in the window of the rate plan the node's counter is in when it is made,
so httpd is a rate cell of one copy, the server: its WINDOW lines precede its
BENCH line. An httpd cell whose parameters name schedulers-online serves with
that many of the node's schedulers online (erlang:system_flag/2), the others
suspended, and puts back the count online before it; a count above the node's
schedulers, or one that is not a count, fails the cell.

What reaches the server (the section's "What reaches the wire run"): both
listeners bind to the wired interface's own address and open just before the
READY line, which names that address, and close when the run ends; a stream
connection from a peer outside the link's subnet is closed unread and fails its
act; the stream server serves one connection at a time, reads at most the
pattern's length, fails an act on which no byte moves for 10 s and one whose
connection does not come within 30 s; httpd's clients, its keep-alive and its
request's sizes are bounded below. No peer's bytes reach a line: a reason is one
of this module's fixed forms with numbers in it.

No IPv4 address and netmask on the wired interface within 30 s of the run's start,
which a run typed at the shell before DHCP has bound waits out, makes every cell
unsupported (no address); inets out of the code path makes httpd's (inets not in the code
path).
""".

-export([main/1, cells/2, do/1]).

-include_lib("inets/include/httpd.hrl").

-define(CHUNK, 65536).
-define(ACCEPT_MS, 30000).
-define(IDLE_MS, 10000).
-define(WARMUP_MS, 1000).
-define(LOAD_END_MS, 5000).
-define(LOAD_MARGIN_S, 3).
-define(LOAD_MAX_S, 120).
-define(POLL_MS, 50).
-define(ADDRESS_MS, 30000).
-define(ADDRESS_POLL_MS, 250).
-define(TABLE, erx_wire_bench).
%% httpd's bounds: the clients wrk opens, its keep-alive, and the least a GET of
%% /body needs of a request's header, URI and body.
-define(HTTPD_BOUNDS, [{max_clients, 64}, {keep_alive, true}, {keep_alive_timeout, 5},
                       {max_header_size, 256}, {max_uri_size, 64}, {max_body_size, 1},
                       {max_content_length, 1}]).

-type link() :: {inet:ip4_address(), inet:ip4_address()}.
-type arguments() :: #{benchmark := binary(), warmup := non_neg_integer(), samples := pos_integer(),
                       windows := pos_integer(), window_ms := pos_integer(),
                       cells := [#{operation := binary(), parameters := map()}],
                       stream_port := inet:port_number(), http_port := inet:port_number(),
                       tmp := binary(), block := binary(), pattern_bytes := pos_integer(),
                       pattern_crc := non_neg_integer(), body := binary(), body_md5 := binary(),
                       interface => string(), link => link(), address_ms => non_neg_integer()}.

-doc """
A typed board run (docs/design-bench.md, "The program rows on the board"): this
module's cells as the image's plan gives them, with Words, the benchmark and the
boot's name as the walk typed them (erx_bench_hist:typed/2).
""".
-spec main([string()]) -> ok.
main(Words) -> erx_bench_hist:typed(?MODULE, Words).

-doc """
The cells for Arguments: the benchmark's name, the expensive profile's Warmup and
Samples for the streams and the rate profile's windows and window_ms for httpd,
each Declared cell, the two ports, the scratch directory httpd's roots are made in,
the generator's inputs (block, the pattern's 64 KiB block; pattern_bytes and
pattern_crc, the pattern's length and CRC-32; body and body_md5, the body's file and
its digest) and the wired link: interface, whose IPv4 address and netmask
inet:getifaddrs/0 gives, or the link itself. Clock is erx_bench_hist's calibration.
""".
-spec cells(arguments(), map()) -> [map()].
cells(#{cells := Declared} = Arguments, Clock) ->
    Outcomes = case wired(Arguments) of
                   {ok, Link} -> served(Declared, Link, Arguments);
                   none -> [{unsupported, <<"no address">>, []} || _ <- Declared]
               end,
    [summary(Cell, Arguments, Clock, Outcome) || {Cell, Outcome} <- lists:zip(Declared, Outcomes)].

%% The wired interface's IPv4 address and netmask, waited for up to address_ms
%% (?ADDRESS_MS unless a test gives it), or none.
wired(#{link := Link}) -> {ok, Link};
wired(#{interface := Name} = Arguments) ->
    Wait = maps:get(address_ms, Arguments, ?ADDRESS_MS),
    addressed(Name, erlang:monotonic_time(millisecond) + Wait);
wired(_Arguments) -> none.

addressed(Name, Deadline) ->
    case address(Name) of
        {ok, Link} ->
            {ok, Link};
        none ->
            case erlang:monotonic_time(millisecond) < Deadline of
                true -> timer:sleep(?ADDRESS_POLL_MS), addressed(Name, Deadline);
                false -> none
            end
    end.

address(Name) ->
    case inet:getifaddrs() of
        {ok, Interfaces} ->
            Options = proplists:get_value(Name, Interfaces, []),
            case [{A, M} || {addr, A} <- Options, tuple_size(A) =:= 4,
                            {netmask, M} <- Options, tuple_size(M) =:= 4] of
                [Link | _] -> {ok, Link};
                [] -> none
            end;
        {error, _} -> none
    end.

%% Every cell's outcome once both listeners are open and the READY line is out; each
%% listener closes once opened, whatever follows it. A stream port that cannot open
%% fails every cell.
served(Declared, {Address, _} = Link, Arguments) ->
    try
        Inputs = inputs(Arguments),
        Listen = ok(gen_tcp:listen(maps:get(stream_port, Arguments), listen_options(Address)),
                    "the stream port did not open"),
        try
            Http = httpd_started(Link, Inputs, Arguments),
            try
                ok = io:put_chars([erx_bench_hist:ready_line(#{address => list_to_binary(inet:ntoa(Address))}), $\n]),
                Outcomes = [outcome(Cell, Listen, Link, Http, Inputs, Arguments) || Cell <- Declared],
                ended(Listen, Link),
                Outcomes
            after
                httpd_stopped(Http)
            end
        after
            gen_tcp:close(Listen)
        end
    catch
        throw:{failed, Why} -> [{failed, Why, []} || _ <- Declared]
    end.

listen_options(Address) ->
    [binary, {active, false}, {ip, Address}, {reuseaddr, true}, {backlog, 1}, {nodelay, true},
     {send_timeout, ?IDLE_MS}, {send_timeout_close, true}].

%% The pattern's block, which must divide its length, and the body or why it is unfit.
inputs(#{block := BlockFile, pattern_bytes := Bytes, body := BodyFile, body_md5 := Md5}) ->
    Block = ok(file:read_file(BlockFile), "the pattern's block was not read"),
    byte_size(Block) =:= ?CHUNK andalso Bytes rem ?CHUNK =:= 0
        orelse throw({failed, <<"the pattern is not whole 64 KiB blocks">>}),
    Body = case file:read_file(BodyFile) of
               {ok, Read} ->
                   case binary:encode_hex(erlang:md5(Read), lowercase) of
                       Md5 -> {ok, Read};
                       _ -> {failed, <<"the body differs from its digest">>}
                   end;
               {error, _} -> {failed, <<"the body was not read">>}
           end,
    #{block => Block, body => Body}.

outcome(#{operation := <<"stream-in">>}, Listen, Link, _Http, _Inputs, Arguments) ->
    sampled(fun() -> stream_in(connected(Listen, Link), Arguments) end, Arguments);
outcome(#{operation := <<"stream-out">>}, Listen, Link, _Http, #{block := Block}, Arguments) ->
    sampled(fun() -> stream_out(connected(Listen, Link), Block, Arguments) end, Arguments);
outcome(#{operation := <<"httpd">>, parameters := Parameters}, Listen, Link, Http, _Inputs, Arguments) ->
    try online(maps:get('schedulers-online', Parameters, all), fun() -> loaded(Http, Listen, Link, Arguments) end)
    catch throw:{Status, Why} -> {Status, Why, []}
    end;
outcome(#{operation := Operation}, _Listen, _Link, _Http, _Inputs, _Arguments) ->
    {failed, erx_bench_hist:reason("no such operation", Operation), []}.

%% Run's result with Schedulers online, and the count online before it put back after
%% it; all leaves the count as it is. A count the node does not have fails the cell.
online(all, Run) -> Run();
online(Schedulers, Run) when is_integer(Schedulers), Schedulers >= 1 ->
    Schedulers =< erlang:system_info(schedulers)
        orelse throw({failed, <<"the node has fewer than ", (integer_to_binary(Schedulers))/binary, " schedulers">>}),
    Was = erlang:system_flag(schedulers_online, Schedulers),
    try Run() after erlang:system_flag(schedulers_online, Was) end;
online(Other, _Run) ->
    throw({failed, erx_bench_hist:reason("not a scheduler count", Other)}).

%% A stream cell's ticks, its Warmup acts untimed and dropped.
sampled(Act, #{warmup := Warmup, samples := Samples}) ->
    try [Act() || _ <- lists:seq(1, Warmup + Samples)] of
        Taken -> {measured, <<>>, lists:nthtail(Warmup, Taken)}
    catch
        throw:{Status, Why} -> {Status, Why, []}
    end.

%% The next act's connection, from a peer on the wired link; any other is closed unread.
connected(Listen, {Address, Mask}) ->
    case gen_tcp:accept(Listen, ?ACCEPT_MS) of
        {ok, Socket} ->
            case inet:peername(Socket) of
                {ok, {Peer, _Port}} when tuple_size(Peer) =:= 4 ->
                    on_link(Peer, Address, Mask) orelse closed(Socket, <<"a peer off the wired link">>),
                    Socket;
                _ -> closed(Socket, <<"a peer with no IPv4 address">>)
            end;
        {error, timeout} -> throw({failed, <<"no connection within 30 s">>});
        {error, Why} -> throw({failed, erx_bench_hist:reason("accept failed", Why)})
    end.

closed(Socket, Why) ->
    ok = gen_tcp:close(Socket),
    throw({failed, Why}).

on_link(Peer, Address, Mask) -> masked(Peer, Mask) =:= masked(Address, Mask).

masked(Address, Mask) -> [A band M || {A, M} <- lists:zip(tuple_to_list(Address), tuple_to_list(Mask))].

%% stream-in's act: I written, then the stream read to its end, at most the pattern.
stream_in(Socket, #{pattern_bytes := Bytes, pattern_crc := Crc}) ->
    try
        ok = sent(gen_tcp:send(Socket, <<"I">>)),
        First = received(gen_tcp:recv(Socket, 0, ?IDLE_MS), <<>>),
        Start = erlang:monotonic_time(),
        {Count, Sum} = drained(Socket, byte_size(First), erlang:crc32(First), Bytes),
        Ticks = erlang:monotonic_time() - Start,
        ok = expected(<<"stream-in">>, Count, Bytes, Sum, Crc),
        Ticks
    after
        gen_tcp:close(Socket)
    end.

drained(_Socket, Count, _Sum, Bytes) when Count > Bytes ->
    throw({failed, <<"stream-in more than the pattern">>});
drained(Socket, Count, Sum, Bytes) ->
    case received(gen_tcp:recv(Socket, 0, ?IDLE_MS), closed) of
        closed -> {Count, Sum};
        Data -> drained(Socket, Count + byte_size(Data), erlang:crc32(Sum, Data), Bytes)
    end.

%% A read's bytes, or AtEnd at the stream's end.
received({ok, Data}, _AtEnd) -> Data;
received({error, closed}, AtEnd) -> AtEnd;
received({error, timeout}, _AtEnd) -> throw({failed, <<"no byte moved for 10 s">>});
received({error, Why}, _AtEnd) -> throw({failed, erx_bench_hist:reason("the stream failed", Why)}).

sent(ok) -> ok;
sent({error, timeout}) -> throw({failed, <<"no byte moved for 10 s">>});
sent({error, Why}) -> throw({failed, erx_bench_hist:reason("the stream failed", Why)}).

%% stream-out's act: O written, the pattern sent and the write side shut, then the
%% Mac's twelve-byte answer, its count and CRC-32.
stream_out(Socket, Block, #{pattern_bytes := Bytes, pattern_crc := Crc}) ->
    try
        ok = sent(gen_tcp:send(Socket, <<"O">>)),
        Start = erlang:monotonic_time(),
        [ok = sent(gen_tcp:send(Socket, Block)) || _ <- lists:seq(1, Bytes div ?CHUNK)],
        ok = sent(gen_tcp:shutdown(Socket, write)),
        Answer = received(gen_tcp:recv(Socket, 12, ?IDLE_MS), <<>>),
        Ticks = erlang:monotonic_time() - Start,
        case Answer of
            <<Count:64, Sum:32>> -> ok = expected(<<"stream-out">>, Count, Bytes, Sum, Crc);
            _ -> throw({failed, <<"stream-out had no answer">>})
        end,
        Ticks
    after
        gen_tcp:close(Socket)
    end.

expected(_Row, Count, Count, Sum, Sum) -> ok;
expected(Row, Count, Bytes, Sum, Crc) when Count =:= Bytes ->
    throw({failed, iolist_to_binary([Row, " crc32 ", hex(Sum), ", expected ", hex(Crc)])});
expected(Row, Count, Bytes, _Sum, _Crc) ->
    throw({failed, iolist_to_binary([Row, " count ", integer_to_binary(Count), ", expected ",
                                     integer_to_binary(Bytes)])}).

hex(Crc) -> binary:encode_hex(<<Crc:32>>, lowercase).

%% httpd: inets' httpd bound to the link's address with this module alone, its roots an
%% empty directory; the answers' table holds the link, the body and the plan's counts.
%% Its sockets are nodelay: stock httpd writes an answer's header and its body in two
%% sends (erXos's in one, edit 88 of docs/design-runtime.md),
%% and under Nagle's algorithm the body waits for the client's delayed ACK of the
%% header, which holds each connection to one answer per delayed-ACK interval.
httpd_started({Address, Mask}, #{body := Body}, #{http_port := Port, tmp := Tmp}) ->
    case code:ensure_loaded(httpd) of
        {module, httpd} ->
            Root = binary_to_list(<<Tmp/binary, "/erx-bench-wire">>),
            _ = file:del_dir_r(Root),
            case file:make_dir(Root) of
                ok -> httpd_served(Root, {Address, Mask}, Body, Port);
                Refused -> #{failed => erx_bench_hist:reason("httpd's root was not made", Refused)}
            end;
        _ -> #{unsupported => <<"inets not in the code path">>}
    end.

%% The answers' table, which a run cut off mid-cell may have left behind, made afresh.
httpd_served(Root, {Address, Mask}, Body, Port) ->
    _ = ets:info(?TABLE) =/= undefined andalso ets:delete(?TABLE),
    _ = ets:new(?TABLE, [named_table, public, {write_concurrency, true}, {read_concurrency, true}]),
    true = ets:insert(?TABLE, [{link, Address, Mask}, {body, body(Body)}]),
    _ = application:ensure_all_started(inets),
    Config = [{port, Port}, {bind_address, Address}, {ipfamily, inet}, {server_name, "erx-bench"},
              {server_root, Root}, {document_root, Root}, {modules, [?MODULE]},
              {socket_type, {ip_comm, [{nodelay, true}]}} | ?HTTPD_BOUNDS],
    case inets:start(httpd, Config) of
        {ok, Pid} -> #{pid => Pid, root => Root, body => Body};
        Refused -> #{failed => erx_bench_hist:reason("httpd did not start", Refused), root => Root}
    end.

body({ok, Body}) -> Body;
body({failed, _}) -> <<>>.

httpd_stopped(#{root := Root} = Http) ->
    _ = maps:is_key(pid, Http) andalso inets:stop(httpd, maps:get(pid, Http)),
    _ = ets:info(?TABLE) =/= undefined andalso ets:delete(?TABLE),
    _ = file:del_dir_r(Root),
    ok;
httpd_stopped(_Http) -> ok.

%% httpd's cell: H and the load's length written, then the plan run from the first 200:
%% a warm-up, then the windows; it ends at the first 200 past the last window.
loaded(#{unsupported := Why}, _Listen, _Link, _Arguments) -> throw({unsupported, Why});
loaded(#{failed := Why}, _Listen, _Link, _Arguments) -> throw({failed, Why});
loaded(#{body := {failed, Why}}, _Listen, _Link, _Arguments) -> throw({failed, Why});
loaded(#{pid := _}, Listen, Link, #{windows := Windows, window_ms := WindowMs}) ->
    Seconds = (?WARMUP_MS + Windows * WindowMs + 999) div 1000 + ?LOAD_MARGIN_S,
    Seconds =< ?LOAD_MAX_S orelse throw({failed, <<"the load would last over 120 s">>}),
    Socket = connected(Listen, Link),
    ok = try sent(gen_tcp:send(Socket, <<"H", Seconds>>)) after gen_tcp:close(Socket) end,
    [true = ets:delete(?TABLE, Key) || Key <- [start, ended, other | [{window, K} || K <- lists:seq(0, Windows - 1)]]],
    true = ets:insert(?TABLE, {plan, ticks(?WARMUP_MS), ticks(WindowMs), Windows}),
    Start = started(erlang:monotonic_time() + ticks(?ACCEPT_MS)),
    End = Start + ticks(?WARMUP_MS + Windows * WindowMs),
    Ended = ended_by(End + ticks(?LOAD_END_MS)),
    true = ets:delete(?TABLE, plan),
    Counts = [count({window, K}) || K <- lists:seq(0, Windows - 1)],
    Lines = [[K, 0, N] || {K, N} <- lists:enumerate(0, Counts)],
    case {count(other), Ended, lists:sum(Counts)} of
        {0, true, Sum} when Sum > 0 -> {measured, <<>>, {windows, Lines}};
        {0, _, 0} -> {partial, <<"copy 0 completed no pass">>, {windows, Lines}};
        {0, false, _} ->
            Last = lists:max([K || [K, _, N] <- Lines, N > 0]),
            {partial, <<"load ended in window ", (integer_to_binary(Last))/binary>>, {windows, Lines}};
        {Other, _, _} ->
            {failed, <<"httpd made ", (integer_to_binary(Other))/binary, " answers other than 200">>, []}
    end.

ticks(Ms) -> erlang:convert_time_unit(Ms, millisecond, native).

%% The plan's start, the first 200, waited for until Deadline.
started(Deadline) ->
    case ets:lookup(?TABLE, start) of
        [{start, Start}] -> Start;
        [] ->
            erlang:monotonic_time() < Deadline orelse throw({failed, <<"no load within 30 s">>}),
            timer:sleep(?POLL_MS),
            started(Deadline)
    end.

%% Whether a 200 came past the last window before Deadline.
ended_by(Deadline) ->
    Ended = ets:member(?TABLE, ended),
    Past = erlang:monotonic_time() >= Deadline,
    if
        Ended -> true;
        Past -> false;
        true ->
            timer:sleep(?POLL_MS),
            ended_by(Deadline)
    end.

count(Key) ->
    case ets:lookup(?TABLE, Key) of
        [{Key, N}] -> N;
        [] -> 0
    end.

%% The run's end: E to the Mac when it connects within the bound, else nothing.
ended(Listen, Link) ->
    try connected(Listen, Link) of
        Socket ->
            _ = gen_tcp:send(Socket, <<"E">>),
            gen_tcp:close(Socket)
    catch
        throw:{failed, _} -> ok
    end.

-doc """
httpd's module: a GET of /body from a peer on the wired link answered with the body
as a 200, a peer off the link with 403 and anything else with 404, each answer
counted against the plan the table holds while the httpd cell runs.
""".
-spec do(#mod{}) -> {break, list()}.
do(#mod{method = Method, request_uri = Uri, init_data = #init_data{peername = {_, Peer}}}) ->
    Now = erlang:monotonic_time(),
    [{link, Address, Mask}] = ets:lookup(?TABLE, link),
    {Code, Body} = case inet:parse_ipv4strict_address(Peer) of
                       {ok, Ip} ->
                           case on_link(Ip, Address, Mask) of
                               false -> {403, <<>>};
                               true when Method =:= "GET", Uri =:= "/body" -> {200, ets:lookup_element(?TABLE, body, 2)};
                               true -> {404, <<>>}
                           end;
                       {error, _} -> {403, <<>>}
                   end,
    counted(Code, Now),
    {break, [{response, {response, [{code, Code}, {content_length, integer_to_list(byte_size(Body))}], Body}}]}.

%% An answer counted in the window Now falls in: the first 200 starts the plan, a 200
%% in the warm-up counts nowhere, the first past the last window ends it; any other
%% answer is counted apart. Without a plan nothing is counted.
counted(Code, Now) ->
    case ets:lookup(?TABLE, plan) of
        [{plan, Warmup, Window, Windows}] when Code =:= 200 ->
            _ = ets:insert_new(?TABLE, {start, Now}),
            Since = Now - ets:lookup_element(?TABLE, start, 2) - Warmup,
            if
                Since < 0 -> ok;
                Since div Window >= Windows -> _ = ets:insert_new(?TABLE, {ended, Now}), ok;
                true -> _ = ets:update_counter(?TABLE, {window, Since div Window}, 1, {{window, 0}, 0}), ok
            end;
        [{plan, _, _, _}] -> _ = ets:update_counter(?TABLE, other, 1, {other, 0}), ok;
        [] -> ok
    end.

ok(ok, _Text) -> ok;
ok({ok, Value}, _Text) -> Value;
ok(Answer, Text) -> throw({failed, erx_bench_hist:reason(Text, Answer)}).

%% A stream cell's summary is erx_bench_hist's; httpd's is a rate cell's, whose samples
%% are its windows and whose windows are the WINDOW lines erx_bench_hist writes before it.
summary(#{operation := Operation, parameters := Parameters}, #{benchmark := Benchmark}, Clock, {Status, Why, Taken}) ->
    Said = case Why of
               <<>> -> #{};
               _ -> #{reason => Why}
           end,
    Conditions = #{load => <<"idle">>, placement => <<"runtime">>, clock => maps:get(clock, Clock),
                   batch => 1, parameters => Parameters},
    Fields = maps:merge(#{benchmark => Benchmark, operation => Operation, conditions => Conditions,
                          frequency_hz => maps:get(frequency_hz, Clock), status => atom_to_binary(Status),
                          counts => #{lost => 0, early => 0, missed => 0}}, Said),
    case Taken of
        {windows, Lines} -> Fields#{samples => length(Lines), windows => Lines};
        _ when Operation =:= <<"httpd">> -> Fields#{samples => 0, windows => []};
        _ -> erx_bench_hist:cell(Fields#{raw => Taken}, Taken)
    end.

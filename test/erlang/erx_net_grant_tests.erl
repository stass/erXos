%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_net_grant_tests).
-moduledoc """
The grant's admission (docs/design-network-stack.md, "The grant's contract"):
erx_net_admit:request/2 and mint/2 as pure checks, and a grant process that acts only on
what they admit. A domain's pid is made with the creation the domain id names, as the
external term format carries it, so a call of another domain, or one whose reply would go
to a third domain, is built here without that domain.
""".

-include_lib("eunit/include/eunit.hrl").
-include("generated/erx_abi.hrl").

%% The stack's runtime seam and the export table, stood in for by the mint cases.
-export([serve/1, start_grant/2, export/3]).

-define(GRANTEE, 7).
-define(OTHER, 9).
-define(SYSTEM, 4).
-define(WAIT, 3000).
-define(QUIET, 200).

%% --- erx_net_admit:request/2 -----------------------------------------------------------

request_test_() ->
    [{"a bare call of a local grantee from its node is admitted", fun local_admitted/0},
     {"an enveloped call of the grantee from its domain is admitted", fun grantee_admitted/0},
     {"a call of another domain is unknown", fun other_domain_unknown/0},
     {"a reply target of a third domain is unknown", fun third_domain_unknown/0},
     {"a reply alias of a third domain, or no alias, is unknown", fun third_domain_alias_unknown/0},
     {"a bare call of a remote grantee's grant is unknown", fun bare_call_of_remote_grantee/0},
     {"arguments past their bounds are refused", fun bounds_refused/0},
     {"the stack's own calls are admitted only bare and from its node", fun own_calls/0},
     {"a message that is no call is unknown", fun not_a_call/0}].

local_admitted() ->
    From = {self(), make_ref()},
    [?assertEqual({ok, Request, From}, erx_net_admit:request({'$gen_call', From, Request}, local))
     || Request <- [{tcp_connect, inet, {192, 0, 2, 1}, 80, [binary], 1000}, {udp_open, inet, any, 0, []},
                    {icmp_open, inet, any}, {icmp_open, inet, {10, 0, 2, 15}}, interfaces, resolver,
                    watch_resolver, {route, {8, 8, 8, 8}}, {route, {0, 0, 0, 0}}]].

grantee_admitted() ->
    From = {pid_of(?GRANTEE), [alias | ref_of(?GRANTEE)]},
    Message = {erx_origin, ?GRANTEE, {'$gen_call', From, {icmp_open, inet, any}}},
    ?assertEqual({ok, {icmp_open, inet, any}, From}, erx_net_admit:request(Message, ?GRANTEE)).

other_domain_unknown() ->
    From = {pid_of(?OTHER), make_ref()},
    ?assertEqual(unknown, erx_net_admit:request({erx_origin, ?OTHER, {'$gen_call', From, interfaces}}, ?GRANTEE)),
    ?assertEqual(unknown, erx_net_admit:request({erx_origin, ?OTHER, {'$gen_call', From, interfaces}}, local)).

%% The owner of what a connect opens is the call's caller: one of a third domain is
%% refused, so no domain makes a socket that talks to another's process.
third_domain_unknown() ->
    From = {pid_of(?OTHER), [alias | ref_of(?GRANTEE)]},
    Connect = {tcp_connect, inet, {192, 0, 2, 1}, 80, [], infinity},
    ?assertEqual(unknown, erx_net_admit:request({erx_origin, ?GRANTEE, {'$gen_call', From, Connect}}, ?GRANTEE)),
    Local = {self(), [alias | ref_of(?GRANTEE)]},
    ?assertEqual(unknown, erx_net_admit:request({erx_origin, ?GRANTEE, {'$gen_call', Local, Connect}}, ?GRANTEE)).

%% gen:reply/2 sends to the alias, not to the pid, so an alias of a third domain would
%% take the reply there: domain A could answer domain C's own pending call.
third_domain_alias_unknown() ->
    Connect = {tcp_connect, inet, {192, 0, 2, 1}, 80, [], infinity},
    [?assertEqual(unknown, erx_net_admit:request({erx_origin, ?GRANTEE, {'$gen_call', From, Connect}}, ?GRANTEE))
     || From <- [{pid_of(?GRANTEE), [alias | ref_of(?OTHER)]}, {pid_of(?GRANTEE), [alias | make_ref()]},
                 {pid_of(?GRANTEE), ref_of(?GRANTEE)}, {pid_of(?GRANTEE), [[alias | ref_of(?GRANTEE)] | x]}]].

bare_call_of_remote_grantee() ->
    ?assertEqual(unknown, erx_net_admit:request({'$gen_call', {self(), make_ref()}, interfaces}, ?GRANTEE)).

bounds_refused() ->
    From = {self(), make_ref()},
    Ip = {192, 0, 2, 1},
    Long = lists:duplicate(65, binary),
    [?assertEqual({refused, shape, From}, erx_net_admit:request({'$gen_call', From, Request}, local))
     || Request <- [{tcp_connect, inet, Ip, 80, Long, 1000},
                    {tcp_connect, inet, Ip, 80, [binary | binary], 1000},
                    {tcp_connect, inet, Ip, 80, [], 4294967296},
                    {tcp_connect, inet, Ip, 0, [], 1000},
                    {tcp_connect, inet, {256, 0, 0, 1}, 80, [], 1000},
                    {tcp_connect, inet6, Ip, 80, [], 1000},
                    {udp_open, inet, any, 65536, []},
                    {udp_open, inet, any, 0, Long},
                    {udp_open, inet, {1, 2, 3}, 0, []},
                    {icmp_open, inet6},
                    {icmp_open, inet},
                    {icmp_open, inet, {1, 2, 3}},
                    {route, {1, 2, 3}}, {route, {256, 0, 0, 1}}, {route, {0, 0, 0, 0, 0, 0, 0, 1}},
                    {route, <<8, 8, 8, 8>>}, {route, "8.8.8.8"}, {route}, {route, {8, 8, 8, 8}, en0},
                    {reserve_buffer, make_ref(), snd, -1},
                    {spawn, erlang, halt}]],
    ?assertMatch({ok, _, From}, erx_net_admit:request({'$gen_call', From, {tcp_connect, inet, Ip, 80,
                                                                             lists:duplicate(64, binary),
                                                                             4294967295}}, local)).

own_calls() ->
    Token = make_ref(),
    Local = {self(), make_ref()},
    Remote = {pid_of(?GRANTEE), [alias | ref_of(?GRANTEE)]},
    ?assertEqual({ok, {reserve_buffer, Token, snd, 8192}, Local},
                 erx_net_admit:request({'$gen_call', Local, {reserve_buffer, Token, snd, 8192}}, ?GRANTEE)),
    ?assertEqual({ok, counts, Local}, erx_net_admit:request({'$gen_call', Local, counts}, ?GRANTEE)),
    ?assertEqual({refused, shape, Remote},
                 erx_net_admit:request({erx_origin, ?GRANTEE, {'$gen_call', Remote, {release_buffers, Token}}}, ?GRANTEE)),
    ?assertEqual({refused, shape, Remote},
                 erx_net_admit:request({erx_origin, ?GRANTEE, {'$gen_call', Remote, counts}}, ?GRANTEE)).

not_a_call() ->
    [?assertEqual(unknown, erx_net_admit:request(Message, ?GRANTEE))
     || Message <- [interfaces, {erx_origin, ?GRANTEE, interfaces}, {erx_origin, ?GRANTEE, {'$gen_call', self(), interfaces}},
                    {erx_origin, ?GRANTEE, {'$gen_call', {grant, node()}, interfaces}},
                    {erx_origin, ?GRANTEE, {'$gen_cast', interfaces}}, {erx_origin, ?GRANTEE}]].

%% --- erx_net_admit:mint/2 --------------------------------------------------------------

mint_test() ->
    Request = {erx_facet_mint, 3, net, ?GRANTEE, <<"user">>, #{}},
    ?assertEqual({ok, 3, ?GRANTEE, #{}}, erx_net_admit:mint(?SYSTEM, {erx_origin, ?SYSTEM, Request})),
    %% A manifest's port sets become one-port ranges; the grant takes an element that is not
    %% a port, and a list that is not proper, as no port; every other limit passes as it is.
    Sets = #{ports => [22, 2222], listen => [22], sockets => 80},
    ?assertEqual({ok, 3, ?GRANTEE, #{ports => [{22, 22}, {2222, 2222}], listen => [{22, 22}], sockets => 80}},
                 erx_net_admit:mint(?SYSTEM, {erx_origin, ?SYSTEM, setelement(6, Request, Sets)})),
    Malformed = #{ports => [0, x, 65536, 23, {1, 2}], listen => [1 | 2]},
    {ok, 3, ?GRANTEE, Taken} = erx_net_admit:mint(?SYSTEM, {erx_origin, ?SYSTEM, setelement(6, Request, Malformed)}),
    ?assertEqual({ok, [{23, 23}]}, erx_net_grant_core:bind_ports(udp, any, Taken)),
    ?assertEqual({ok, []}, erx_net_grant_core:bind_ports(tcp_listen, any, Taken)),
    ?assertEqual({refused, eperm, 3},
                 erx_net_admit:mint(?SYSTEM, {erx_origin, ?SYSTEM, {erx_facet_mint, 3, net, ?SYSTEM, <<"system">>, #{}}})),
    From = {self(), make_ref()},
    ?assertEqual({counts, From}, erx_net_admit:mint(?SYSTEM, {'$gen_call', From, counts})),
    ?assertEqual(unknown, erx_net_admit:mint(?SYSTEM, {erx_origin, ?SYSTEM, {'$gen_call', From, counts}})),
    [?assertEqual(unknown, erx_net_admit:mint(?SYSTEM, Message))
     || Message <- [Request, {erx_origin, ?OTHER, Request},
                    {erx_origin, ?SYSTEM, {erx_facet_mint, 3, storage, ?GRANTEE, <<"user">>, #{}}},
                    {erx_origin, ?SYSTEM, {erx_facet_mint, 0, net, ?GRANTEE, <<"user">>, #{}}},
                    {erx_origin, ?SYSTEM, {erx_facet_mint, 3, net, local, <<"user">>, #{}}},
                    {erx_origin, ?SYSTEM, {erx_facet_mint, 3, net, ?GRANTEE, <<"user">>, []}},
                    {erx_origin, ?SYSTEM, {erx_facet_mint, 3, net, ?GRANTEE, user, #{}}},
                    {erx_origin, ?SYSTEM, {erx_facet_mint, 3, net, ?GRANTEE, #{}}}]].

domain_test() ->
    ?assertEqual(?GRANTEE, erx_net_admit:domain(pid_of(?GRANTEE))),
    ?assertEqual(16#12345678, erx_net_admit:domain(pid_of(16#12345678))),
    ?assertEqual(?GRANTEE, erx_net_admit:domain(ref_of(?GRANTEE))),
    LongNode = unicode:characters_to_binary(lists:duplicate(100, 16#20ac) ++ "@x"),
    ?assertEqual(?OTHER, erx_net_admit:domain(binary_to_term(<<131, 88, 118, (byte_size(LongNode)):16, LongNode/binary, 1:32, 0:32, ?OTHER:32>>))),
    ?assertEqual(?OTHER, erx_net_admit:domain(binary_to_term(<<131, 90, 1:16, 118, (byte_size(LongNode)):16, LongNode/binary, ?OTHER:32, 5:32>>))).

%% --- The grant process -----------------------------------------------------------------

grant_test_() ->
    {foreach, fun setup/0, fun cleanup/1,
     [{"a call of another domain gets no answer and is counted", fun remote_other_domain_dropped/0},
      {"a call whose owner is of another domain gets no answer", fun remote_foreign_owner_dropped/0},
      {"a call of the grantee past its bounds is answered badarg", fun remote_bounds_refused/0},
      {"a local process's call of a remote grant is left out", fun remote_bare_dropped/0},
      {"the interfaces pass the client's check", fun interfaces_checked/0},
      {"route get answers the route and passes the client's check; a malformed one is badarg",
       fun route_checked/0},
      {"an echo socket is its caller's, and ends with it", fun icmp_open_owned/0},
      {"an echo socket bound to an address of the machine sends from it; another is refused",
       fun icmp_open_bound/0},
      {"a listener is its caller's, holds its key, and ends with it", fun tcp_listen_owned/0},
      {"a listen with an option the listener does not take is refused einval",
       fun tcp_listen_option_refused/0},
      {"a listen the grant's listen or addresses limit does not allow is refused eacces",
       fun tcp_listen_limits/0},
      {"a listener binds only a port a manifest's ports and listen both list",
       fun tcp_listen_ports/0},
      {"at its sockets limit the grant refuses every open emfile, whatever kind it holds, until it ends",
       fun sockets_limit/0},
      {"each connection reserves its heap floor with its buffers, refused enobufs past the limit",
       fun heap_reserved/0},
      {"an 'EXIT' naming no process of this node is left out, and the grant serves on",
       fun forged_exit_left_out/0},
      {"a malformed sockets or buffers limit refuses the grant's start", fun malformed_limits_refused/0}]}.

remote_other_domain_dropped() ->
    {ok, Grant} = remote_grant(),
    Tag = make_ref(),
    Grant ! {erx_origin, ?OTHER, {'$gen_call', {pid_of(?OTHER), Tag}, interfaces}},
    Grant ! {erx_origin, ?OTHER, {'$gen_call', {self(), Tag}, interfaces}},
    ?assertEqual(#{unknown => 2, refused => 0}, erx_net_grant:counts(Grant)),
    nothing(Tag).

remote_foreign_owner_dropped() ->
    {ok, Grant} = remote_grant(),
    Tag = make_ref(),
    Grant ! {erx_origin, ?GRANTEE, {'$gen_call', {pid_of(?OTHER), Tag}, {icmp_open, inet, any}}},
    Grant ! {erx_origin, ?GRANTEE, {'$gen_call', {self(), Tag}, {tcp_connect, inet, {10, 0, 2, 2}, 80, [], infinity}}},
    ?assertEqual(#{unknown => 2, refused => 0}, erx_net_grant:counts(Grant)),
    nothing(Tag).

%% The reply goes to the grantee's caller, which the test cannot be; the count shows it
%% was refused rather than left out.
remote_bounds_refused() ->
    {ok, Grant} = remote_grant(),
    Caller = {pid_of(?GRANTEE), [alias | ref_of(?GRANTEE)]},
    Grant ! {erx_origin, ?GRANTEE, {'$gen_call', Caller, {udp_open, inet, any, 0, lists:duplicate(65, binary)}}},
    Grant ! {erx_origin, ?GRANTEE, {'$gen_call', Caller, {release_buffers, make_ref()}}},
    ?assertEqual(#{unknown => 0, refused => 2}, erx_net_grant:counts(Grant)).

remote_bare_dropped() ->
    {ok, Grant} = remote_grant(),
    Request = gen_server:send_request(Grant, interfaces),
    ?assertEqual(timeout, gen_server:wait_response(Request, ?QUIET)),
    ?assertEqual(#{unknown => 1, refused => 0}, erx_net_grant:counts(Grant)).

%% route get answers from the configuration snapshot, the interface named as the
%% interfaces operation names it, and calls no interface: the stand-in answers only
%% `status`, and none reaches it.
route_checked() ->
    Grant = whereis(erx_net_grant),
    [{en0, Me, _}] = ets:lookup(erx_net_ifs, en0),
    true = ets:insert(erx_net_ifs, {en0, Me, #{name => en0, pid => Me, link => ethernet,
                                               lladdr => <<2, 0, 0, 0, 0, 1>>, mtu => 1500, mtu6 => 1500,
                                               hlim => 64, finish => none, driver => Me}}),
    true = ets:insert(erx_net_addrs, {{Me, <<10, 0, 2, 15>>}, Me, 0,
                                      #{addr => <<10, 0, 2, 15>>, plen => 24, ifname => en0, flags => []}}),
    ok = erx_net_tables:publish_routes(Me, [#{prefix => <<10, 0, 2, 0>>, plen => 24, ifname => en0,
                                              gateway => none, metric => 0, source => connected},
                                            #{prefix => <<0:32>>, plen => 0, ifname => en0,
                                              gateway => <<10, 0, 2, 2>>, metric => 0, source => dhcp}]),
    erlang:trace(Me, true, ['receive']),
    Answer = gen_server:call(Grant, {route, {8, 8, 8, 8}}),
    ?assertEqual({ok, #{prefix => {0, 0, 0, 0}, plen => 0, gateway => {10, 0, 2, 2}, ifname => <<"en0">>,
                        source => dhcp}}, Answer),
    ?assertEqual({ok, Answer}, erx_sock_admit:answer(route, Grant, Answer)),
    ?assertEqual({error, badarg}, gen_server:call(Grant, {route, {10, 0, 2}})),
    ?assertEqual(#{unknown => 0, refused => 1}, erx_net_grant:counts(Grant)),
    erlang:trace(Me, false, ['receive']),
    %% The trace flag off, a trace message still on its way arrives before this reply.
    _ = erlang:trace_delivered(Me),
    receive {trace_delivered, Me, _} -> ok end,
    receive {trace, Me, 'receive', Message} -> ?assertEqual(none, Message) after 0 -> ok end.

interfaces_checked() ->
    Answer = gen_server:call(erx_net_grant, interfaces),
    ?assertMatch({ok, [#{name := <<"en0">>, mtu := 1500, link := up, config := dhcp}]}, Answer),
    %% netstat -rn reads the routes from this answer, as erx_net:interfaces/0 gives them.
    {ok, [#{routes := Routes}]} = Answer,
    ?assertMatch({ok, [#{routes := Routes}]}, erx_net:interfaces()),
    ?assertNotEqual([], Routes),
    ?assertEqual({ok, Answer}, erx_sock_admit:answer(interfaces, whereis(erx_net_grant), Answer)),
    ?assertEqual(#{unknown => 0, refused => 0}, erx_net_grant:counts(whereis(erx_net_grant))).

icmp_open_owned() ->
    Self = self(),
    Owner = spawn(fun() -> Self ! {opened, gen_server:call(erx_net_grant, {icmp_open, inet, any})},
                           receive stop -> ok end
                  end),
    Sock = receive {opened, {ok, S}} -> S after ?WAIT -> error(no_open) end,
    ?assertEqual({ok, {ok, Sock}}, erx_sock_admit:answer(icmp_open, whereis(erx_net_grant), {ok, Sock})),
    Ref = monitor(process, Sock),
    Owner ! stop,
    receive {'DOWN', Ref, process, Sock, _} -> ok after ?WAIT -> error(socket_outlived_owner) end.

%% An echo socket bound to a source, as FreeBSD's ping -S binds its raw socket
%% (sbin/ping/ping.c:554-576, sys/netinet/raw_ip.c:951-962): its requests leave from that
%% address, here the second of en0's, the one the path would not choose; an address the
%% machine does not hold is refused eaddrnotavail, and one the grant's addresses limit does
%% not list eacces, while an unbound echo socket stays allowed under that limit.
icmp_open_bound() ->
    routed(),
    [{en0, Me, Iface}] = ets:lookup(erx_net_ifs, en0),
    true = ets:insert(erx_net_ifs, {en0, Me, Iface#{driver := self()}}),
    true = ets:insert(erx_net_addrs, {{Me, <<10, 0, 2, 16>>}, Me, 0,
                                      #{addr => <<10, 0, 2, 16>>, plen => 24, ifname => en0, flags => [],
                                        broadcast => <<10, 0, 2, 255>>}}),
    _ = ets:update_counter(erx_net_gen, gen, 1),
    ?assertEqual({error, eaddrnotavail}, gen_server:call(erx_net_grant, {icmp_open, inet, {10, 0, 2, 99}})),
    {ok, Sock} = gen_server:call(erx_net_grant, {icmp_open, inet, {10, 0, 2, 16}}),
    ?assertEqual(ok, call(Sock, {echo_send, {10, 0, 2, 2}, 7, default, <<"x">>})),
    Frame = receive {transmit, [F]} -> iolist_to_binary(F) after ?WAIT -> error(no_frame) end,
    ?assertMatch(<<_:12/binary, 16#0800:16, _:12/binary, 10, 0, 2, 16, 10, 0, 2, 2, _/binary>>, Frame),
    ok = gen_server:stop(erx_net_grant),
    {ok, Narrow} = erx_net_grant:start_link(local, #{addresses => [{10, 0, 2, 15}]}),
    try
        ?assertEqual({error, eacces}, gen_server:call(Narrow, {icmp_open, inet, {10, 0, 2, 16}})),
        ?assertMatch({ok, _}, gen_server:call(Narrow, {icmp_open, inet, {10, 0, 2, 15}})),
        ?assertMatch({ok, _}, gen_server:call(Narrow, {icmp_open, inet, any}))
    after
        ok = gen_server:stop(Narrow)
    end.

%% A listen on port 0 from a socket process of its own: the grant answers the listener,
%% whose key the bind claimed for the grant with the listener's entry, and whose sockname
%% is the port bound. The owner's end ends the listener and frees its key.
tcp_listen_owned() ->
    Self = self(),
    Owner = spawn(fun() ->
                          {ok, L} = Reply = gen_server:call(erx_net_grant, {tcp_listen, inet, any, 0, [{backlog, 2}]}),
                          Self ! {listening, Reply},
                          Self ! {sockname, call(L, sockname)},
                          receive stop -> ok end
                  end),
    L = receive {listening, {ok, P}} -> P after ?WAIT -> error(no_listener) end,
    ?assertEqual({ok, {ok, L}}, erx_sock_admit:answer(tcp_listen, whereis(erx_net_grant), {ok, L})),
    Port = receive {sockname, {ok, {{0, 0, 0, 0}, N}}} -> N after ?WAIT -> error(no_sockname) end,
    Grant = whereis(erx_net_grant),
    ?assertMatch([#{pid := L, grant := Grant, origin := local, listener := #{rcv_buf := 65536},
                    accept := #{nodelay := false, snd_hiwat := 32768, rcv_hiwat := 65536}}],
                 erx_net_tables:demux({tcp_listen, inet, any, Port})),
    Ref = monitor(process, L),
    Owner ! stop,
    receive {'DOWN', Ref, process, L, normal} -> ok after ?WAIT -> error(listener_outlived_owner) end,
    ?assertEqual([], erx_net_tables:demux({tcp_listen, inet, any, Port})).

tcp_listen_option_refused() ->
    ?assertEqual({error, einval}, gen_server:call(erx_net_grant, {tcp_listen, inet, any, 0, [{active, true}]})),
    ?assertEqual({error, einval}, gen_server:call(erx_net_grant, {tcp_listen, inet, any, 0, [{backlog, x}]})).

%% A grant whose listen limit is false refuses every listen; one whose addresses limit lists
%% an address refuses another and the wildcard alike, for a listener and a datagram socket.
tcp_listen_limits() ->
    ok = gen_server:stop(erx_net_grant),
    {ok, NoListen} = erx_net_grant:start_link(local, #{listen => false}),
    ?assertEqual({error, eacces}, gen_server:call(NoListen, {tcp_listen, inet, any, 0, []})),
    ok = gen_server:stop(NoListen),
    {ok, Narrow} = erx_net_grant:start_link(local, #{addresses => [{10, 0, 2, 15}]}),
    try
        ?assertEqual({error, eacces}, gen_server:call(Narrow, {tcp_listen, inet, any, 0, []})),
        ?assertEqual({error, eacces}, gen_server:call(Narrow, {tcp_listen, inet, {10, 0, 2, 16}, 0, []})),
        ?assertEqual({error, eacces}, gen_server:call(Narrow, {udp_open, inet, any, 0, []}))
    after
        ok = gen_server:stop(Narrow)
    end.

%% A grant minted from a manifest row's sets, ports 1022 and 2222 and listen 2222
%% (erx_net_admit:mint/2): a listener binds 2222, but neither its other port, a privileged
%% one, nor a default port the stated ports replace; a datagram socket binds either port.
tcp_listen_ports() ->
    ok = gen_server:stop(erx_net_grant),
    Sets = #{ports => [1022, 2222], listen => [2222]},
    {ok, 3, ?GRANTEE, Limits} =
        erx_net_admit:mint(?SYSTEM, {erx_origin, ?SYSTEM, {erx_facet_mint, 3, net, ?GRANTEE, <<"user">>, Sets}}),
    {ok, Grant} = erx_net_grant:start_link(local, Limits),
    try
        ?assertEqual({error, eacces}, gen_server:call(Grant, {tcp_listen, inet, any, 1022, []})),
        ?assertEqual({error, eacces}, gen_server:call(Grant, {tcp_listen, inet, any, 5000, []})),
        ?assertMatch({ok, _}, gen_server:call(Grant, {tcp_listen, inet, any, 2222, []})),
        ?assertMatch({ok, _}, gen_server:call(Grant, {udp_open, inet, any, 1022, []}))
    after
        ok = gen_server:stop(Grant)
    end.

%% A grant whose sockets limit is 1, the limit's boundary, holds one socket of each kind in
%% turn: a listener, a connection, a datagram socket, an echo socket and an adopted
%% connection. While it holds one, every open and an adoption are refused emfile, so a kind
%% the grant opens without counting it is caught; the socket's end gives its place back.
sockets_limit() ->
    ok = gen_server:stop(erx_net_grant),
    routed(),
    Opens = [{tcp_listen, inet, any, 0, []}, {tcp_connect, inet, {10, 0, 2, 2}, 80, [], infinity},
             {udp_open, inet, any, 0, []}, {icmp_open, inet, any}],
    lists:foreach(fun(Kind) -> holds_one(Kind, Opens) end, [adopt | Opens]).

holds_one(Kind, Opens) ->
    {ok, Grant} = erx_net_grant:start_link(local, #{sockets => 1}),
    try
        Holder = hold(Grant, Kind),
        [?assertEqual({Kind, {error, emfile}}, {Kind, gen_server:call(Grant, Open)}) || Open <- Opens],
        ?assertEqual({Kind, {error, emfile}}, {Kind, adopted(Grant)}),
        exit(Holder, kill),
        reopens(Grant, ?WAIT div 10)
    after
        ok = gen_server:stop(Grant)
    end.

%% A process that opens one socket of Kind at Grant, or is the connection Grant adopts, and
%% holds it until it is killed. It answers once the grant has acted on its request, which
%% it knows from the grant's answer to its next call, since the grant takes one caller's
%% messages in order.
hold(Grant, Kind) ->
    Self = self(),
    Request = case Kind of
                  adopt -> {adopt, #{snd => 1, rcv => 1}};
                  Open -> Open
              end,
    Holder = spawn(fun() ->
                           _ = gen_server:send_request(Grant, Request),
                           #{} = erx_net_grant:counts(Grant),
                           Self ! {holding, self()},
                           receive after infinity -> ok end
                   end),
    receive {holding, Holder} -> Holder after ?WAIT -> error({no_holder, Kind}) end.

%% Grant's answer to the adoption of a process of its own, which ends at once.
adopted(Grant) ->
    Self = self(),
    Pid = spawn(fun() -> Self ! {adopted, self(), erx_net_grant:adopt(Grant, #{snd => 1, rcv => 1})} end),
    receive {adopted, Pid, Reply} -> Reply after ?WAIT -> error(no_adoption) end.

%% Grant opens a datagram socket once the socket it held has ended and its exit has reached
%% the grant, within Tries tries 10 ms apart; the socket is closed again.
reopens(Grant, Tries) ->
    case gen_server:call(Grant, {udp_open, inet, any, 0, []}) of
        {ok, Sock} ->
            Ref = monitor(process, Sock),
            exit(Sock, kill),
            receive {'DOWN', Ref, process, Sock, _} -> ok end;
        {error, emfile} when Tries > 0 ->
            timer:sleep(10),
            reopens(Grant, Tries - 1)
    end.

%% A route to 10.0.2.0/24 and a neighbour row for 10.0.2.2 over the stand-in interface, so a
%% connect starts and its SYN goes out to the stand-in, which keeps it.
routed() ->
    [{en0, Me, _}] = ets:lookup(erx_net_ifs, en0),
    Iface = #{name => en0, pid => Me, link => ethernet, lladdr => <<2, 0, 0, 0, 0, 1>>,
              mtu => 1500, mtu6 => 1500, hlim => 64, finish => none,
              driver => Me, driver_credit => erx_net_credit:new(256),
              rx_credit => erx_net_credit:new(256), credit => erx_net_credit:new(256)},
    true = ets:insert(erx_net_ifs, {en0, Me, Iface}),
    true = ets:insert(erx_net_addrs, {{Me, <<10, 0, 2, 15>>}, Me, 0,
                                      #{addr => <<10, 0, 2, 15>>, plen => 24, ifname => en0, flags => [],
                                        broadcast => <<10, 0, 2, 255>>}}),
    true = ets:insert(erx_net_routes, {{Me, <<10, 0, 2, 0>>, 24}, Me, 0,
                                       #{prefix => <<10, 0, 2, 0>>, plen => 24, gateway => none,
                                         ifname => en0, metric => 0, source => static}}),
    true = ets:insert(erx_net_neigh, {{Me, <<10, 0, 2, 2>>}, <<2, 0, 0, 0, 0, 2>>, fresh, 0}),
    _ = ets:update_counter(erx_net_gen, gen, 1),
    ok.

%% An 'EXIT' message naming no process of this node is no exit signal: the grant admits it
%% as any other message, leaves it out and counts it, and goes on serving.
forged_exit_left_out() ->
    Grant = whereis(erx_net_grant),
    Grant ! {'EXIT', not_a_pid, killed},
    Grant ! {'EXIT', pid_of(?OTHER), killed},
    ?assertEqual(#{unknown => 2, refused => 0}, erx_net_grant:counts(Grant)).

%% Each connection the grant counts reserves its heap floor beside its buffers, so a grant
%% whose `buffers` limit holds two connections of one-byte buffers and their heaps adopts
%% two and refuses a third enobufs, as a buffer that does not fit, while a socket that
%% holds no heap floor, a datagram socket, still opens; and a grant with room for a
%% connect's initial buffers but not its heap refuses the connect enobufs.
heap_reserved() ->
    ok = gen_server:stop(erx_net_grant),
    routed(),
    Heap = erx_tcp_conn:heap_floor(),
    {ok, Grant} = erx_net_grant:start_link(local, #{buffers => 2 * (Heap + 2)}),
    try
        _ = [hold(Grant, adopt) || _ <- [1, 2]],
        ?assertEqual({error, enobufs}, adopted(Grant)),
        ?assertMatch({ok, _}, gen_server:call(Grant, {udp_open, inet, any, 0, []}))
    after
        ok = gen_server:stop(Grant)
    end,
    {ok, Connects} = erx_net_grant:start_link(local, #{buffers => 32768 + 65536 + Heap - 1}),
    try
        ?assertEqual({error, enobufs},
                     gen_server:call(Connects, {tcp_connect, inet, {10, 0, 2, 2}, 80, [], infinity}))
    after
        ok = gen_server:stop(Connects)
    end.

%% A grant whose sockets or buffers limit is not a non-negative integer is refused at its
%% start, and leaves no process behind.
malformed_limits_refused() ->
    ok = gen_server:stop(erx_net_grant),
    [?assertEqual({error, badarg}, erx_net_grant:start_link(local, Limits))
     || Limits <- [#{sockets => -1}, #{buffers => infinity}]],
    ?assertEqual(undefined, whereis(erx_net_grant)).

%% A socket protocol call of a socket from its socket process, the caller.
call(Sock, Request) ->
    Sock ! {erx_net, self(), {call, 1, Request}},
    receive {erx_net, Sock, {reply, 1, Reply}} -> Reply after ?WAIT -> error({no_reply, Request}) end.

%% --- erx_net:mint_grant/4 --------------------------------------------------------------
%%
%% The grants supervisor runs as in the stack, with this module as the runtime, whose
%% start_grant/2 starts the grant as erXos's does, and as the export table, whose export/3
%% tells the test what it was asked and whether the grant was alive then, and answers what
%% the case set under {?MODULE, export}: an answer, or {close, Connection, Answer}, the
%% connection ending during the export.

mint_grant_test_() ->
    {foreach, fun mint_setup/0, fun mint_cleanup/1,
     [{"a minted grant is exported to its grantee, send alone, before it is answered", fun minted_exported/0},
      {"a refused export ends the grant and answers the refusal", fun refused_export_ends_grant/0},
      {"a connection that ends during the mint leaves the refusal and no grant", fun connection_ends_during_mint/0},
      {"the grantee's call of a minted grant is served, a third domain's is not", fun minted_serves_grantee_only/0},
      {"a minted grant ends when its connection to the grantee ends", fun grant_ends_with_connection/0}]}.

minted_exported() ->
    {ok, Grant} = mint(connection()),
    receive
        {exported, Exported, Rights, Peer, Alive} ->
            ?assertEqual({Grant, [send], ?GRANTEE, true}, {Exported, Rights, Peer, Alive})
    after 0 ->
            error(answered_before_export)
    end,
    ?assertEqual([Grant], grants()).

refused_export_ends_grant() ->
    persistent_term:put({?MODULE, export}, {error, noconnection}),
    ?assertEqual({error, noconnection}, mint(connection())),
    receive {exported, Grant, _, _, true} -> ?assertNot(is_process_alive(Grant)) after 0 -> error(not_exported) end,
    ?assertEqual([], grants()).

connection_ends_during_mint() ->
    Connection = connection(),
    persistent_term:put({?MODULE, export}, {close, Connection, {error, noconnection}}),
    ?assertEqual({error, noconnection}, mint(Connection)),
    ?assertEqual([], grants()).

minted_serves_grantee_only() ->
    {ok, Grant} = mint(connection()),
    Grant ! {erx_origin, ?GRANTEE, {'$gen_call', {pid_of(?GRANTEE), [alias | ref_of(?GRANTEE)]}, interfaces}},
    Grant ! {erx_origin, ?OTHER, {'$gen_call', {pid_of(?OTHER), [alias | ref_of(?OTHER)]}, interfaces}},
    ?assertEqual(#{unknown => 1, refused => 0}, erx_net_grant:counts(Grant)).

grant_ends_with_connection() ->
    Connection = connection(),
    {ok, Grant} = mint(Connection),
    Ref = monitor(process, Grant),
    true = port_close(Connection),
    receive {'DOWN', Ref, process, Grant, Reason} -> ?assertEqual({shutdown, connection_ended}, Reason)
    after ?WAIT -> error(grant_outlived_connection)
    end,
    %% The supervisor's 'EXIT' may reach it after the 'DOWN' reaches the test.
    dropped(Grant, ?WAIT).

mint_setup() ->
    ok = persistent_term:put({erx_net_sup, runtime}, ?MODULE),
    persistent_term:put({?MODULE, export}, ok),
    {ok, Tables} = erx_net_tables:start_link(),
    unlink(Tables),
    {ok, Grants} = supervisor:start_link({local, erx_net_grants}, erx_net_sup, grants),
    unlink(Grants),
    {Tables, Grants}.

mint_cleanup({Tables, Grants}) ->
    [begin Ref = monitor(process, P), exit(P, kill), receive {'DOWN', Ref, _, _, _} -> ok end end
     || P <- [Grants, Tables]],
    persistent_term:erase({?MODULE, export}),
    persistent_term:erase({?MODULE, test}),
    ok.

%% Mints the grantee's grant over Connection, with this module as the export table, which
%% tells the calling test what it was asked.
mint(Connection) ->
    persistent_term:put({?MODULE, test}, self()),
    erx_net:mint_grant(?GRANTEE, Connection, #{}, ?MODULE).

grants() ->
    [Pid|| {_, Pid, _, _} <- supervisor:which_children(erx_net_grants)].

-doc false.
serve(_MaxRequest) ->
    ok.

-doc false.
start_grant(Grantee, Limits) ->
    erx_net_grant:start_link(Grantee, Limits).

-doc false.
export(Name, Rights, Peer) ->
    persistent_term:get({?MODULE, test}) ! {exported, Name, Rights, Peer, is_process_alive(Name)},
    case persistent_term:get({?MODULE, export}) of
        {close, Connection, Answer} ->
            true = port_close(Connection),
            ended(Name),
            Answer;
        Answer ->
            Answer
    end.

%% Waits for the grant's end after its connection's, and for the grants supervisor to drop
%% it, whose 'EXIT' may reach it after the 'DOWN' reaches the test, so the export's answer
%% meets a grant that is gone; nothing to wait for when the export runs in the grant itself.
ended(Grant) when Grant =:= self() ->
    ok;
ended(Grant) ->
    Ref = monitor(process, Grant),
    receive {'DOWN', Ref, process, Grant, _} -> ok after ?WAIT -> error(grant_outlived_connection) end,
    dropped(Grant, ?WAIT).

dropped(Grant, Left) ->
    case lists:member(Grant, grants()) of
        false -> ok;
        true when Left > 0 -> timer:sleep(10), dropped(Grant, Left - 10);
        true -> error(grant_kept)
    end.

%% --- erx_net_client_erxos:grant/0 ------------------------------------------------------

client_grant_test() ->
    Grant = pid_of(?OTHER),
    Net = {?ERX_SERVICE_NET, Grant},
    with_erx(#{net => Net}, fun() -> ?assertEqual({ok, Grant, ?OTHER}, erx_net_client_erxos:grant()) end),
    with_erx(#{echo => Net}, fun() -> ?assertEqual({error, eacces}, erx_net_client_erxos:grant()) end).

%% Runs Fun with a stand-in of erx loaded: the facets this domain holds, read from the
%% registry's persistent term as erx:cap/1 reads it, and owner/1, the domain id a name's
%% creation carries, as erx_dist:owner/1 answers it.
with_erx(Facets, Fun) ->
    Text = ["-module(erx).", "-export([cap/1, owner/1]).",
            "cap(Name) ->"
            " case maps:get(Name, element(2, persistent_term:get({erx, facets}, {0, #{}})), undefined) of"
            " {_Interface, Facet} -> Facet; undefined -> undefined end.",
            "owner(Name) -> erx_net_admit:domain(Name)."],
    Forms = [begin {ok, Tokens, _} = erl_scan:string(Form), {ok, Parsed} = erl_parse:parse_form(Tokens), Parsed end
             || Form <- Text],
    {ok, erx, Beam} = compile:forms(Forms),
    {module, erx} = code:load_binary(erx, "erx.erl", Beam),
    persistent_term:put({erx, facets}, {1, Facets}),
    try Fun()
    after
        persistent_term:erase({erx, facets}),
        code:purge(erx),
        code:delete(erx)
    end.

%% --- Set-up ----------------------------------------------------------------------------

setup() ->
    ok = persistent_term:put({erx_net_sup, runtime}, erx_net_local),
    {ok, Tables} = erx_net_tables:start_link(),
    unlink(Tables),
    Me = interface(),
    true = ets:insert(erx_net_ifs, {en0, Me, #{name => en0, pid => Me}}),
    {ok, Grant} = erx_net_grant:start_link(local, #{}),
    unlink(Grant),
    {Tables, Grant, Me}.

%% A stand-in interface that answers the status request.
interface() ->
    spawn(fun() ->
                  Status = #{name => en0, lladdr => <<2, 0, 0, 0, 0, 1>>, mtu => 1500, link => up, config => dhcp,
                             addrs => [#{addr => <<10, 0, 2, 15>>, plen => 24, broadcast => <<10, 0, 2, 255>>}],
                             routes => [#{prefix => <<10, 0, 2, 0>>, plen => 24, ifname => en0, gateway => none,
                                          metric => 0, source => connected},
                                        #{prefix => <<0:32>>, plen => 0, ifname => en0, gateway => <<10, 0, 2, 2>>,
                                          metric => 0, source => dhcp},
                                        #{prefix => <<16#fe80:16, 0:112>>, plen => 64, ifname => en0,
                                          gateway => none, metric => 0, source => ra}],
                             dns => [], search => []},
                  interface_loop(Status)
          end).

interface_loop(Status) ->
    receive
        {'$gen_call', From, {admin, status}} ->
            gen_server:reply(From, {ok, Status}),
            interface_loop(Status);
        stop ->
            ok
    end.

cleanup({Tables, Grant, Me}) ->
    [begin Ref = monitor(process, P), exit(P, kill), receive {'DOWN', Ref, _, _, _} -> ok end end
     || P <- [Grant, Me, Tables]],
    ok.

%% No reply under Tag arrives.
nothing(Tag) ->
    receive
        {Tag, Reply} -> error({answered, Reply})
    after ?QUIET ->
        ok
    end.

%% A stand-in of the network domain's connection to the grantee: a port, whose end is the
%% connection's end, as the lane driver's port of an introduced connection is.
connection() ->
    open_port({spawn, "cat"}, [binary]).

%% A grant of ?GRANTEE over a connection of its own, exported through this module's
%% stand-in of the export table.
remote_grant() ->
    persistent_term:put({?MODULE, export}, ok),
    persistent_term:put({?MODULE, test}, self()),
    erx_net_grant:start_link({?GRANTEE, connection(), ?MODULE}, #{}).

%% A pid of domain Domain, as another domain's process arrives here: its node's creation is
%% the domain id.
%% A reference made in the domain `Domain`, as NEWER_REFERENCE_EXT carries it.
ref_of(Domain) ->
    Node = <<"erx_other@nowhere">>,
    binary_to_term(<<131, 90, 3:16, 119, (byte_size(Node)), Node/binary, Domain:32, 1:32, 2:32, 3:32>>).

pid_of(Domain) ->
    Node = <<"erx_other@nowhere">>,
    binary_to_term(<<131, 88, 119, (byte_size(Node)), Node/binary, 1:32, 0:32, Domain:32>>).

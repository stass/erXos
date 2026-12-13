%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

-module(erx_cmd_route_tests).
-moduledoc """
EUnit cases of the command shell's `route` and `netstat -rn` (erx_cmd_route,
erx_cmd_netstat; docs/design-network-stack.md, "Routes root adds"): each command form and
the line it writes to the network tree's `ctl`, route(8)'s line for each answer and its
status, the refusals of a command line, `route get`'s layout, an `unknown` answer
written once, the three round trips of `route add` through the file client, and
`netstat -rn`'s table in FreeBSD's columns.
""".

-include_lib("eunit/include/eunit.hrl").

-export([open/2, write/2, close/1, read_file_info/2]).

%% --- the command line and the ctl line ---------------------------------------------

line(Args) ->
    {ok, Request} = erx_cmd_route:parse(Args),
    erx_cmd_route:ctl_line(Request).

ctl_lines_test_() ->
    [?_assertEqual(<<"add 1.1.1.1/32 192.168.9.1\n">>,
                   line([<<"add">>, <<"-host">>, <<"1.1.1.1">>, <<"192.168.9.1">>])),
     ?_assertEqual(<<"add 1.1.1.1/32 192.168.9.1\n">>, line([<<"add">>, <<"1.1.1.1">>, <<"192.168.9.1">>])),
     ?_assertEqual(<<"add 0.0.0.0/0 192.168.9.1\n">>, line([<<"add">>, <<"default">>, <<"192.168.9.1">>])),
     ?_assertEqual(<<"add 0.0.0.0/0 192.168.9.1\n">>,
                   line([<<"add">>, <<"-net">>, <<"default">>, <<"192.168.9.1">>])),
     %% Host bits past the length are cleared, as FreeBSD's table clears them.
     ?_assertEqual(<<"add 10.1.0.0/16 10.0.2.2\n">>,
                   line([<<"add">>, <<"-net">>, <<"10.1.2.3/16">>, <<"10.0.2.2">>])),
     ?_assertEqual(<<"add 1.1.1.1/32 10.0.2.2\n">>, line([<<"add">>, <<"1.1.1.1/32">>, <<"10.0.2.2">>])),
     ?_assertEqual(<<"delete 0.0.0.0/0\n">>, line([<<"delete">>, <<"default">>])),
     ?_assertEqual(<<"delete 1.1.1.1/32 192.168.9.1\n">>,
                   line([<<"delete">>, <<"1.1.1.1">>, <<"192.168.9.1">>])),
     ?_assertEqual(<<"delete 1.1.1.1/32\n">>, line([<<"-n">>, <<"delete">>, <<"-host">>, <<"1.1.1.1">>]))].

parse_get_test_() ->
    [?_assertEqual({ok, {get, {8, 8, 8, 8}, #{numeric => false}}}, erx_cmd_route:parse([<<"get">>, <<"8.8.8.8">>])),
     ?_assertEqual({ok, {get, {8, 8, 8, 8}, #{numeric => true}}},
                   erx_cmd_route:parse([<<"-n">>, <<"show">>, <<"8.8.8.8">>])),
     ?_assertEqual({ok, {get, {0, 0, 0, 0}, #{numeric => false}}}, erx_cmd_route:parse([<<"get">>, <<"default">>]))].

refusals_test_() ->
    Parse = fun erx_cmd_route:parse/1,
    [?_assertEqual({error, {bad_address, <<"10.1">>}}, Parse([<<"add">>, <<"10.1">>, <<"10.0.2.2">>])),
     ?_assertEqual({error, {bad_address, <<"example.com">>}}, Parse([<<"get">>, <<"example.com">>])),
     ?_assertEqual({error, {bad_address, <<"gw">>}}, Parse([<<"add">>, <<"1.1.1.1">>, <<"gw">>])),
     ?_assertEqual({error, {bad_address, <<"default">>}}, Parse([<<"add">>, <<"1.1.1.1">>, <<"default">>])),
     ?_assertEqual({error, {bad_mask, <<"33">>}}, Parse([<<"add">>, <<"10.0.0.0/33">>, <<"10.0.2.2">>])),
     ?_assertEqual({error, {bad_mask, <<"x">>}}, Parse([<<"add">>, <<"10.0.0.0/x">>, <<"10.0.2.2">>])),
     %% The address is judged before the length, as route(8) judges them.
     ?_assertEqual({error, {bad_address, <<"10.1">>}}, Parse([<<"add">>, <<"10.1/40">>, <<"10.0.2.2">>])),
     ?_assertEqual({error, {unsupported, <<"-q">>}}, Parse([<<"-q">>, <<"add">>, <<"1.1.1.1">>, <<"10.0.2.2">>])),
     ?_assertEqual({error, {unsupported, <<"-iface">>}}, Parse([<<"add">>, <<"1.1.1.1">>, <<"-iface">>, <<"wlan0">>])),
     ?_assertEqual({error, {unsupported, <<"-inet6">>}}, Parse([<<"add">>, <<"-inet6">>, <<"::1">>, <<"::2">>])),
     ?_assertEqual({error, {unsupported, <<"flush">>}}, Parse([<<"flush">>])),
     ?_assertEqual({error, {unsupported, <<"change">>}}, Parse([<<"change">>, <<"1.1.1.1">>, <<"10.0.2.2">>])),
     ?_assertEqual({error, usage}, Parse([])),
     ?_assertEqual({error, usage}, Parse([<<"add">>, <<"1.1.1.1">>])),
     ?_assertEqual({error, usage}, Parse([<<"get">>])),
     ?_assertEqual({error, usage}, Parse([<<"frob">>])),
     ?_assertEqual({error, usage}, Parse([<<"add">>, <<"-net">>, <<"10.0.0.0">>, <<"10.0.2.2">>])),
     ?_assertEqual({error, usage}, Parse([<<"add">>, <<"-host">>, <<"10.0.0.0/8">>, <<"10.0.2.2">>])),
     ?_assertEqual({error, usage}, Parse([<<"add">>, <<"-host">>, <<"default">>, <<"10.0.2.2">>])),
     ?_assertEqual({error, usage}, Parse([<<"add">>, <<"-host">>, <<"-net">>, <<"1.1.1.1">>, <<"10.0.2.2">>]))].

%% --- run/3 over a stand-in ctl and grant ---------------------------------------------

ctx() ->
    #{name => <<"route">>, cwd => <<"/">>, env => #{}, stdin => null,
      stdout => sink(out), stderr => sink(err), facets => #{net => grant, network => tree}}.

sink(Stream) ->
    Me = self(),
    {tty, fun(Bytes) -> Me ! {Stream, iolist_to_binary(Bytes)}, ok end}.

shown(Stream) -> shown(Stream, []).

shown(Stream, Acc) ->
    receive {Stream, Bytes} -> shown(Stream, [Acc, Bytes])
    after 0 -> iolist_to_binary(Acc)
    end.

%% route's status, standard output and standard error for Args when the tree's ctl
%% answers Answer and the grant Route, and the lines written to ctl.
route(Args, Answer, Route) ->
    Me = self(),
    Effects = #{write => fun(Line) -> Me ! {ctl, Line}, Answer end, call => fun({route, _}) -> Route end},
    Status = erx_cmd_route:run(Args, ctx(), Effects),
    {Status, shown(out), shown(err), shown(ctl)}.

shown_ctl() -> shown(ctl).

add_host_test() ->
    ?assertEqual({ok, <<"add host 1.1.1.1: gateway 192.168.9.1\n">>, <<>>, <<"add 1.1.1.1/32 192.168.9.1\n">>},
                 route([<<"add">>, <<"-host">>, <<"1.1.1.1">>, <<"192.168.9.1">>], ok, none)).

add_net_names_the_destination_as_route8_cuts_it_test() ->
    ?assertEqual({ok, <<"add net 10.1.0.0: gateway 10.0.2.2\n">>, <<>>, <<"add 10.1.0.0/16 10.0.2.2\n">>},
                 route([<<"add">>, <<"10.1.0.0/16">>, <<"10.0.2.2">>], ok, none)),
    ?assertEqual({ok, <<"add net default: gateway 192.168.9.1\n">>, <<>>, <<"add 0.0.0.0/0 192.168.9.1\n">>},
                 route([<<"add">>, <<"default">>, <<"192.168.9.1">>], ok, none)).

delete_test() ->
    ?assertEqual({ok, <<"delete net default\n">>, <<>>, <<"delete 0.0.0.0/0\n">>},
                 route([<<"delete">>, <<"default">>], ok, none)).

%% Each answer of the tree, route(8)'s line, reason and status 1 (route.c:1115-1140).
refused_answers_test_() ->
    Add = [<<"add">>, <<"-host">>, <<"1.1.1.1">>, <<"192.168.9.1">>],
    Failed = {error, {reported, <<"1">>}},
    Prefix = <<"add host 1.1.1.1: gateway 192.168.9.1: ">>,
    [?_assertEqual({Failed, <<Prefix/binary, Reason/binary, "\n">>, <<>>, <<"add 1.1.1.1/32 192.168.9.1\n">>},
                   route(Add, Answer, none))
     || {Answer, Reason} <- [{{error, enetunreach}, <<"Network is unreachable">>},
                             {{error, einval}, <<"Invalid argument">>},
                             {{error, eexist}, <<"route already in table">>},
                             {{error, esrch}, <<"not in table">>},
                             {{error, ebusy}, <<"entry in use">>},
                             {{error, enospc}, <<"No space left on device">>},
                             {unknown, <<"outcome unknown">>}]].

not_serving_test() ->
    ?assertEqual({{error, {reported, <<"1">>}}, <<>>, <<"route: /svc/network/ctl: not served in this session\n">>,
                  <<"delete 1.1.1.1/32\n">>},
                 route([<<"delete">>, <<"1.1.1.1">>], not_serving, none)).

%% An answer that is not known is never written again: the add may have taken effect.
unknown_is_written_once_test() ->
    Me = self(),
    Effects = #{write => fun(Line) -> Me ! {ctl, Line}, unknown end, call => fun(_) -> error(called) end},
    ?assertEqual({error, {reported, <<"1">>}},
                 erx_cmd_route:run([<<"add">>, <<"1.1.1.1">>, <<"192.168.9.1">>], ctx(), Effects)),
    ?assertEqual(<<"add 1.1.1.1/32 192.168.9.1\n">>, shown_ctl()),
    ?assertEqual(<<"add host 1.1.1.1: gateway 192.168.9.1: outcome unknown\n">>, shown(out)).

command_line_refusals_test_() ->
    [?_assertEqual({{error, {reported, <<"68">>}}, <<>>, <<"route: bad address: 10.1\n">>, <<>>},
                   route([<<"add">>, <<"10.1">>, <<"10.0.2.2">>], ok, none)),
     ?_assertEqual({{error, {reported, <<"68">>}}, <<>>, <<"route: bad mask length: 40\n">>, <<>>},
                   route([<<"add">>, <<"10.0.0.0/40">>, <<"10.0.2.2">>], ok, none)),
     ?_assertEqual({{error, {reported, <<"64">>}}, <<>>, <<"route: -iface: not supported\n">>, <<>>},
                   route([<<"add">>, <<"-iface">>, <<"1.1.1.1">>, <<"wlan0">>], ok, none)),
     ?_assertEqual({{error, usage}, <<>>, <<>>, <<>>}, route([<<"add">>], ok, none))].

lo0() -> #{prefix => {10, 0, 2, 15}, plen => 32, gateway => none, ifname => <<"lo0">>, source => connected}.

get_test_() ->
    Manual = #{prefix => {1, 1, 1, 1}, plen => 32, gateway => {192, 168, 9, 1}, ifname => <<"wlan0">>,
               source => manual},
    Default = #{prefix => {0, 0, 0, 0}, plen => 0, gateway => {10, 0, 2, 2}, ifname => <<"vtnet0">>, source => dhcp},
    Subnet = #{prefix => {192, 168, 9, 0}, plen => 24, gateway => none, ifname => <<"wlan0">>, source => connected},
    [?_assertEqual({ok, <<"   route to: 1.1.1.1\ndestination: 1.1.1.1\n    gateway: 192.168.9.1\n"
                          "  interface: wlan0\n      flags: <UP,GATEWAY,HOST,DONE,STATIC>\n">>, <<>>},
                   get([<<"get">>, <<"1.1.1.1">>], {ok, Manual})),
     ?_assertEqual({ok, <<"   route to: 8.8.8.8\ndestination: default\n       mask: default\n    gateway: 10.0.2.2\n"
                          "  interface: vtnet0\n      flags: <UP,GATEWAY,DONE>\n">>, <<>>},
                   get([<<"get">>, <<"8.8.8.8">>], {ok, Default})),
     ?_assertEqual({ok, <<"   route to: 8.8.8.8\ndestination: 0.0.0.0\n       mask: 0.0.0.0\n    gateway: 10.0.2.2\n"
                          "  interface: vtnet0\n      flags: <UP,GATEWAY,DONE>\n">>, <<>>},
                   get([<<"-n">>, <<"get">>, <<"8.8.8.8">>], {ok, Default})),
     ?_assertEqual({ok, <<"   route to: 192.168.9.7\ndestination: 192.168.9.0\n       mask: 255.255.255.0\n"
                          "  interface: wlan0\n      flags: <UP,DONE>\n">>, <<>>},
                   get([<<"get">>, <<"192.168.9.7">>], {ok, Subnet})),
     %% A stack address answers its host route on the loopback interface.
     ?_assertEqual({ok, <<"   route to: 10.0.2.15\ndestination: 10.0.2.15\n  interface: lo0\n"
                          "      flags: <UP,HOST,DONE>\n">>, <<>>},
                   get([<<"get">>, <<"10.0.2.15">>], {ok, lo0()})),
     ?_assertEqual({{error, {reported, <<"255">>}}, <<>>, <<"route: route has not been found\n">>},
                   get([<<"get">>, <<"10.9.9.9">>], {error, enetunreach})),
     ?_assertEqual({{error, {reported, <<"255">>}}, <<>>,
                    <<"route: network stack: ", (erx_cmd:format_error(enotconn))/binary, "\n">>},
                   get([<<"get">>, <<"10.9.9.9">>], {error, enotconn}))].

get(Args, Answer) ->
    {Status, Out, Err, <<>>} = route(Args, {error, written}, Answer),
    {Status, Out, Err}.

%% --- route add's round trips through the file client ---------------------------------

%% The file client's calls, counted: this module stands in for its file module.
open(Path, _Modes) -> counted({open, Path}, {ok, fd}).
write(fd, Line) -> counted({write, Line}, ok).
close(fd) -> counted(close, ok).
read_file_info(Path, _Opts) -> counted({read_file_info, Path}, {error, enoent}).

counted(Call, Answer) ->
    persistent_term:get({?MODULE, counter}) ! {file_call, Call},
    Answer.

%% `route add` takes three round trips to the network domain: the open, the write and the
%% close of the tree's ctl (docs/design-network-stack.md, "Cost").
route_add_takes_three_round_trips_test() ->
    persistent_term:put({?MODULE, counter}, self()),
    Write = fun(Line) -> erx_svc_client:command(?MODULE, <<"network">>, Line, 2000) end,
    try
        ?assertEqual(ok, erx_cmd_route:run([<<"add">>, <<"-host">>, <<"1.1.1.1">>, <<"192.168.9.1">>], ctx(),
                                           #{write => Write, call => fun(_) -> error(called) end})),
        ?assertEqual([{open, <<"/svc/network/ctl">>}, {write, <<"add 1.1.1.1/32 192.168.9.1\n">>}, close],
                     file_calls([]))
    after
        persistent_term:erase({?MODULE, counter})
    end.

file_calls(Acc) ->
    receive {file_call, Call} -> file_calls([Call | Acc])
    after 0 -> lists:reverse(Acc)
    end.

%% --- netstat -rn ---------------------------------------------------------------------

route_row(Prefix, Plen, Gateway, Source) ->
    #{prefix => Prefix, plen => Plen, gateway => Gateway, metric => 0, source => Source}.

interface(Name, Routes) ->
    #{name => Name, lladdr => none, mtu => 1500, link => up, config => static, addrs => [], routes => Routes}.

%% FreeBSD's printf columns (usr.bin/netstat/route.c:197-224): destination and gateway
%% left in 18, flags left in 6, the interface right in 12, each followed by a space.
row(Dst, Gw, Flags, If) ->
    io_lib:format("~-18s ~-18s ~-6s ~12s~n", [Dst, Gw, Flags, If]).

netstat_lists_every_interfaces_routes_test() ->
    Interfaces = [interface(<<"lo0">>, [route_row({127, 0, 0, 0}, 8, none, connected)]),
                  interface(<<"wlan0">>, [route_row({192, 168, 9, 0}, 24, none, connected),
                                          route_row({1, 1, 1, 1}, 32, {192, 168, 9, 1}, manual),
                                          route_row({0, 0, 0, 0}, 0, {192, 168, 9, 1}, dhcp),
                                          route_row({10, 1, 2, 3}, 16, {192, 168, 9, 1}, static)])],
    ?assertEqual(iolist_to_binary(["Routing tables\n\nInternet:\n",
                                   "Destination        Gateway            Flags         Netif Expire\n",
                                   row("default", "192.168.9.1", "UG", "wlan0"),
                                   row("1.1.1.1", "192.168.9.1", "UGHS", "wlan0"),
                                   row("10.1.0.0/16", "192.168.9.1", "UGS", "wlan0"),
                                   row("127.0.0.0/8", "link#lo0", "U", "lo0"),
                                   row("192.168.9.0/24", "link#wlan0", "U", "wlan0")]),
                 iolist_to_binary(erx_cmd_netstat:lines(Interfaces))).

%% A gateway wider than its column pushes the flags right and narrows them, and an
%% interface name past 12 bytes is cut (p_sockaddr's protrusion, route.c:366-397).
netstat_wide_columns_test() ->
    Interfaces = [interface(<<"abcdefghijklmno">>, [route_row({10, 0, 0, 0}, 8, none, connected)])],
    ?assertEqual(<<"Routing tables\n\nInternet:\n"
                   "Destination        Gateway            Flags         Netif Expire\n"
                   "10.0.0.0/8         link#abcdefghijklmno U    abcdefghijkl\n">>,
                 iolist_to_binary(erx_cmd_netstat:lines(Interfaces))).

netstat_ipv6_section_test() ->
    Interfaces = [interface(<<"wlan0">>, [route_row({16#fe80, 0, 0, 0, 0, 0, 0, 0}, 64, none, connected),
                                          route_row({0, 0, 0, 0, 0, 0, 0, 0}, 0, {16#fe80, 0, 0, 0, 0, 0, 0, 1}, ra)])],
    ?assertEqual(iolist_to_binary(["Routing tables\n\nInternet6:\n",
                                   io_lib:format("~-33s ~-29s ~-6s ~12s ~6s~n",
                                                 ["Destination", "Gateway", "Flags", "Netif", "Expire"]),
                                   io_lib:format("~-33s ~-29s ~-6s ~12s~n", ["default", "fe80::1", "UG", "wlan0"]),
                                   io_lib:format("~-33s ~-29s ~-6s ~12s~n", ["fe80::/64", "link#wlan0", "U", "wlan0"])]),
                 iolist_to_binary(erx_cmd_netstat:lines(Interfaces))).

netstat_without_routes_test() ->
    ?assertEqual(<<"Routing tables\n">>, iolist_to_binary(erx_cmd_netstat:lines([interface(<<"lo0">>, [])]))).

netstat_usage_test_() ->
    [?_assertEqual({error, usage}, erx_cmd_netstat:run(Args, ctx())) || Args <- [[], [<<"-a">>], [<<"-n">>],
                                                                                [<<"-r">>, <<"x">>]]].

%% --- the shell, in a session without the network tree ---------------------------------

%% route declares net with -erx_needs and the network tree with -erx_needs_some
%% (docs/design-shell.md, "Interfaces"), so in a session that holds net and not the tree,
%% a user's, the shell runs it: get asks the grant, here a domain's without one, whose
%% eacces is the network stack's reason with status 255, and add's write reaches no tree
%% under /svc, the host's included, and route reports that itself, status 1.
route_runs_in_a_session_without_the_network_tree_test() ->
    Me = self(),
    Err = {tty, fun(Bytes) -> Me ! {err, iolist_to_binary(Bytes)}, ok end},
    {Table, []} = erx_shell_namespace:build(
                    [{erx_cmd_route, erx_cmd_route:module_info(attributes), erx_cmd_route:module_info(exports)}]),
    Session = erx_shell_runner:state(#{cwd => <<"/">>, fds => #{0 => null, 1 => null, 2 => Err},
                                       table => Table, facets => fun() -> #{net => self()} end}),
    Run = fun(Argv) -> {Status, _} = (erx_shell_runner:runner())({run, Argv, #{}}, Session), Status end,
    ?assertEqual(<<"255">>, Run([<<"route">>, <<"get">>, <<"1.1.1.1">>])),
    ?assertMatch(<<"route: network stack: ", _/binary>>, shown(err)),
    ?assertEqual(<<"1">>, Run([<<"route">>, <<"add">>, <<"10.0.0.0/8">>, <<"10.0.2.2">>])),
    ?assertEqual(<<"route: /svc/network/ctl: not served in this session\n">>, shown(err)).

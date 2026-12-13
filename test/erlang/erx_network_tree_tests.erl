%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause
%%
%% EUnit cases of the network domain's `network` tree, erx_network_tree
%% (docs/design-network-stack.md, "Routes root adds", "The control path", "Refusals"):
%% the ctl grammar, and writes of ctl over the stack's tables with wlan0 and genet0 each
%% holding a leased default, their interfaces stand-ins that answer erx_net_if:route/2
%% and tell the test each request, so a write is counted at one interface call and a
%% refused line at none.

-module(erx_network_tree_tests).

-include_lib("eunit/include/eunit.hrl").
-include("generated/erx_abi.hrl").

-define(WLAN_ADDR, <<192, 168, 1, 20>>).
-define(GENET_ADDR, <<10, 0, 0, 20>>).
-define(WLAN_GW, <<192, 168, 1, 1>>).
-define(GENET_GW, <<10, 0, 0, 1>>).

%% --- The grammar ---------------------------------------------------------------

each_command_parses_test() ->
    ?assertEqual({ok, {add, {1, 1, 1, 1}, 32, {192, 168, 9, 1}}}, parse(<<"add 1.1.1.1/32 192.168.9.1">>)),
    ?assertEqual({ok, {add, {0, 0, 0, 0}, 0, {10, 0, 2, 2}}}, parse(<<"add 0.0.0.0/0 10.0.2.2\n">>)),
    ?assertEqual({ok, {add, {10, 1, 0, 0}, 16, {10, 0, 2, 2}}}, parse(<<"\tadd  10.1.0.0/16\t10.0.2.2 ">>)),
    ?assertEqual({ok, {delete, {0, 0, 0, 0}, 0, any}}, parse(<<"delete 0.0.0.0/0">>)),
    ?assertEqual({ok, {delete, {1, 1, 1, 1}, 32, {192, 168, 9, 1}}},
                 parse(<<"delete 1.1.1.1/32 192.168.9.1\n">>)),
    ?assertEqual({ok, {add, {255, 255, 255, 255}, 32, {255, 0, 10, 100}}},
                 parse(<<"add 255.255.255.255/32 255.0.10.100">>)).

malformed_lines_are_einval_test() ->
    Lines = [<<>>, <<"\n">>, <<"add">>, <<"add 1.1.1.1/32">>, <<"add 1.1.1.1 192.168.9.1">>,
             <<"add 1.1.1.1/32 192.168.9.1 extra">>, <<"delete">>, <<"delete 1.1.1.1/32 a b">>,
             <<"change 1.1.1.1/32 192.168.9.1">>, <<"ADD 1.1.1.1/32 192.168.9.1">>,
             <<"flush">>, <<"add 1.1.1.0/24 192.168.9.1\nadd 2.2.2.0/24 192.168.9.1">>,
             %% Prefix lengths: past 32, signed, with a leading zero, empty, two slashes.
             <<"add 1.1.1.1/33 192.168.9.1">>, <<"add 1.1.1.1/-1 192.168.9.1">>,
             <<"add 1.1.1.1/032 192.168.9.1">>, <<"add 1.1.1.1/ 192.168.9.1">>,
             <<"add 1.1.1.1/32/32 192.168.9.1">>, <<"add 1.1.1.1/+3 192.168.9.1">>,
             %% A bit set past the length.
             <<"add 1.1.1.1/24 192.168.9.1">>, <<"delete 10.0.0.1/8">>, <<"add 0.0.0.1/0 192.168.9.1">>,
             %% Addresses: classful shorthand, names, parts past 255, leading zeros, hex,
             %% five parts, IPv6, empty parts, signs and spaces.
             <<"add 10.1/16 192.168.9.1">>, <<"add 1.1.1.1/32 gateway">>, <<"add 1.1.1.1/32 192.168.9.256">>,
             <<"add 1.1.1.1/32 192.168.09.1">>, <<"add 01.1.1.1/32 192.168.9.1">>,
             <<"add 1.1.1.1/32 0x7f.0.0.1">>, <<"add 1.1.1.1.1/32 192.168.9.1">>,
             <<"add ::1/128 192.168.9.1">>, <<"add 1..1.1/32 192.168.9.1">>, <<"add 1.1.1.1/32 192.168.9.">>,
             <<"add 1.1.1.1/32 +1.2.3.4">>, <<"add 1.1.1.1/32 1234.1.1.1">>,
             <<"add 1.1.1.1/32 192.168.9.1", 0>>, <<"add 1.1.1.1/32 192.168.9.1\r">>],
    [?assertEqual({{error, einval}, Line}, {parse(Line), Line}) || Line <- Lines].

a_write_off_offset_0_or_past_svc_ctl_max_is_einval_test() ->
    ?assertEqual({error, einval}, erx_network_tree:parse(1, <<"delete 0.0.0.0/0">>)),
    Long = <<"delete 0.0.0.0/0", (binary:copy(<<" ">>, ?ERX_SVC_CTL_MAX))/binary>>,
    ?assertEqual({error, einval}, parse(Long)).

parse(Line) -> erx_network_tree:parse(0, Line).

%% --- Writes of ctl ---------------------------------------------------------------

%% A command reaches the interface whose subnet holds the gateway, once, and the write
%% succeeds with the bytes written once that interface answers ok.
an_add_asks_the_gateways_interface_once_test() ->
    with_leases(fun(_) -> ok end, fun() ->
        Line = <<"add 1.1.1.1/32 192.168.1.1\n">>,
        ?assertEqual({ok, byte_size(Line), 0}, write(Line)),
        ?assertEqual([{wlan0, {add, #{prefix => <<1, 1, 1, 1>>, plen => 32, gateway => ?WLAN_GW}}}], asked())
    end).

a_delete_asks_the_rows_interface_once_test() ->
    with_leases(fun(_) -> ok end, fun() ->
        ?assertMatch({ok, _, 0}, write(<<"delete 0.0.0.0/0">>)),
        ?assertEqual([{genet0, {delete, #{prefix => <<0:32>>, plen => 0, gateway => ?GENET_GW}}}], asked()),
        ?assertMatch({ok, _, 0}, write(<<"delete 0.0.0.0/0 192.168.1.1">>)),
        ?assertEqual([{wlan0, {delete, #{prefix => <<0:32>>, plen => 0, gateway => ?WLAN_GW}}}], asked())
    end).

%% The refusals the stack decides on its snapshot reach no interface.
refusals_on_the_snapshot_ask_no_interface_test() ->
    with_leases(fun(_) -> ok end, fun() ->
        ?assertEqual({error, eexist}, write(<<"add 10.0.0.0/24 192.168.1.1">>)),
        ?assertEqual({error, enetunreach}, write(<<"add 1.1.1.1/32 8.8.4.4">>)),
        ?assertEqual({error, esrch}, write(<<"delete 1.1.1.0/24">>)),
        ?assertEqual({error, esrch}, write(<<"delete 0.0.0.0/0 192.168.1.9">>)),
        ?assertEqual({error, einval}, write(<<"add 1.1.1.1/24 192.168.1.1">>)),
        ?assertEqual({error, einval}, write(<<"route add 1.1.1.1/32 192.168.1.1">>)),
        ?assertEqual([], asked())
    end).

%% The interface's own refusal is the write's answer.
the_interfaces_refusal_is_the_answer_test() ->
    [with_leases(fun(_) -> {error, Errno} end, fun() ->
         ?assertEqual({error, Errno}, write(<<"add 1.1.1.1/32 192.168.1.1">>)),
         ?assertMatch([{wlan0, _}], asked())
     end) || Errno <- [eexist, enospc, einval, enetunreach, ebusy, esrch]].

%% An answer outside the design's refusals is no errno the write passes on: eio.
an_unknown_answer_is_eio_test() ->
    [with_leases(fun(_) -> Answer end, fun() ->
         ?assertEqual({error, eio}, write(<<"add 1.1.1.1/32 192.168.1.1">>))
     end) || Answer <- [{error, enotsup}, {error, eperm}, other, {ok, 1}]].

%% An interface that ends while it is asked answers enetunreach, its rows ending with it.
an_interface_that_ends_is_enetunreach_test() ->
    with_leases(fun(_) -> die end, fun() ->
        ?assertEqual({error, enetunreach}, write(<<"add 1.1.1.1/32 10.0.0.1">>)),
        ?assertMatch([{genet0, _}], asked())
    end).

%% Without the stack's tables, as while the network domain restarts, nothing is asked and
%% the write fails with an errno of the file protocol.
no_tables_is_eio_test() ->
    ?assertEqual({error, eio}, write(<<"add 1.1.1.1/32 10.0.0.1">>)).

%% ctl opens for writing only, and the tree lists it alone.
ctl_opens_for_writing_only_test() ->
    ?assertEqual({ok, ctl}, erx_network_tree:open(ctl, ?ERX_P9_O_WRONLY, none)),
    ?assertEqual({error, eacces}, erx_network_tree:open(ctl, 0, none)),
    ?assertEqual({error, eacces}, erx_network_tree:open(ctl, ?ERX_P9_O_RDWR, none)),
    ?assertEqual({error, enoent}, erx_network_tree:walk(root, <<"status">>, none)),
    ?assertEqual({error, ebadf}, erx_network_tree:write(root, 0, <<"delete 0.0.0.0/0">>, none)).

write(Line) -> erx_network_tree:write(ctl, 0, Line, none).

%% --- Fixtures --------------------------------------------------------------------

%% Tables, and wlan0 and genet0 each holding a leased default, genet0's bound first.
with_leases(Answer, Test) ->
    ok = persistent_term:put({erx_net_sup, runtime}, erx_net_local),
    {ok, Tables} = erx_net_tables:start_link(),
    unlink(Tables),
    Self = self(),
    Wlan = answering(wlan0, Self, Answer),
    Genet = answering(genet0, Self, Answer),
    try
        interface(wlan0, Wlan, ?WLAN_ADDR),
        interface(genet0, Genet, ?GENET_ADDR),
        ok = erx_net_tables:publish_routes(Genet, lease(genet0, ?GENET_ADDR, ?GENET_GW)),
        ok = erx_net_tables:publish_routes(Wlan, lease(wlan0, ?WLAN_ADDR, ?WLAN_GW)),
        Test()
    after
        [exit(P, kill) || P <- [Tables, Wlan, Genet]],
        await_down(Tables),
        persistent_term:erase({erx_net_sup, runtime})
    end.

await_down(Pid) ->
    Ref = monitor(process, Pid),
    receive {'DOWN', Ref, process, Pid, _} -> ok end.

answering(Name, Test, Answer) ->
    spawn(fun Loop() ->
                  receive
                      {'$gen_call', From, {route, Request}} ->
                          Test ! {asked, Name, Request},
                          case Answer(Request) of
                              die -> exit(gone);
                              Reply -> gen_server:reply(From, Reply), Loop()
                          end
                  end
          end).

interface(Name, Pid, Addr) ->
    Iface = #{name => Name, pid => Pid, link => ethernet, lladdr => <<2, 0, 0, 0, 0, 1>>,
              mtu => 1500, mtu6 => 1500, hlim => 64, finish => none, driver => Pid},
    true = ets:insert(erx_net_ifs, {Name, Pid, Iface}),
    true = ets:insert(erx_net_addrs, {{Pid, Addr}, Pid, 0,
                                      #{addr => Addr, plen => 24, ifname => Name, flags => []}}).

lease(Name, Addr, Router) ->
    [#{prefix => erx_net_addr:masked(Addr, 24), plen => 24, ifname => Name, gateway => none,
       metric => 0, source => connected},
     #{prefix => <<0:32>>, plen => 0, ifname => Name, gateway => Router, metric => 0,
       source => dhcp}].

%% Every request the interfaces were asked since the last call, oldest first.
asked() ->
    receive
        {asked, Name, Request} -> [{Name, Request} | asked()]
    after 0 -> []
    end.

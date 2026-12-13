%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause
%%
%% EUnit cases of erx_net_tables' route rows and erx_net's route operations over them
%% (docs/design-network-stack.md, "Routes root adds", and
%% "Addresses and routes"): two interfaces on DHCP, each with a default route at
%% one metric, and the configuration's path to a remote host leaving through the
%% interface that installed its default route first, as the first DHCP interface
%% to bind keeps the default route on FreeBSD (dhclient-script's
%% is_default_interface).

-module(erx_net_tables_tests).

-include_lib("eunit/include/eunit.hrl").

-define(WLAN_ADDR, <<192, 168, 1, 20>>).
-define(GENET_ADDR, <<10, 0, 0, 20>>).
-define(REMOTE, <<8, 8, 8, 8>>).

first_default_route_carries_the_traffic_test() ->
    ok = persistent_term:put({erx_net_sup, runtime}, erx_net_local),
    {ok, Tables} = erx_net_tables:start_link(),
    unlink(Tables),
    Wlan = idle(),
    Genet = idle(),
    try
        interface(wlan0, Wlan, ?WLAN_ADDR),
        interface(genet0, Genet, ?GENET_ADDR),
        %% wlan0 binds first, then genet0, whose name sorts first.
        ok = erx_net_tables:publish_routes(Wlan, lease(wlan0, ?WLAN_ADDR, <<192, 168, 1, 1>>)),
        ok = erx_net_tables:publish_routes(Genet, lease(genet0, ?GENET_ADDR, <<10, 0, 0, 1>>)),
        ?assertEqual(?WLAN_ADDR, source()),
        %% A renewal naming another router keeps wlan0's place.
        ok = erx_net_tables:publish_routes(Wlan, lease(wlan0, ?WLAN_ADDR, <<192, 168, 1, 254>>)),
        ?assertEqual(?WLAN_ADDR, source()),
        %% wlan0's lease ends: genet0's default route takes over, and keeps it when
        %% wlan0 binds again.
        ok = erx_net_tables:publish_routes(Wlan, []),
        ?assertEqual(?GENET_ADDR, source()),
        ok = erx_net_tables:publish_routes(Wlan, lease(wlan0, ?WLAN_ADDR, <<192, 168, 1, 1>>)),
        ?assertEqual(?GENET_ADDR, source())
    after
        [exit(P, kill) || P <- [Tables, Wlan, Genet]]
    end.

%% The source of the configuration's path to the remote host: the address of the
%% interface the path leaves through.
source() -> source(?REMOTE).

%% An interface's row and its /24 address.
interface(Name, Pid, Addr) ->
    Iface = #{name => Name, pid => Pid, link => ethernet, lladdr => <<2, 0, 0, 0, 0, 1>>,
              mtu => 1500, mtu6 => 1500, hlim => 64, finish => none, driver => Pid},
    true = ets:insert(erx_net_ifs, {Name, Pid, Iface}),
    true = ets:insert(erx_net_addrs, {{Pid, Addr}, Pid, 0,
                                      #{addr => Addr, plen => 24, ifname => Name, flags => []}}).

%% A lease's routes as the interface core configures them: the subnet on the link and
%% a default route to the router.
lease(Name, Addr, Router) ->
    [#{prefix => erx_net_addr:masked(Addr, 24), plen => 24, ifname => Name, gateway => none,
       metric => 0, source => connected},
     #{prefix => <<0:32>>, plen => 0, ifname => Name, gateway => Router, metric => 0,
       source => dhcp}].

idle() ->
    spawn(fun() -> receive stop -> ok end end).

%% --- The routes root adds ------------------------------------------------------

-define(WLAN_GW, <<192, 168, 1, 1>>).
-define(GENET_GW, <<10, 0, 0, 1>>).

%% Tables, and wlan0 and genet0 each holding a leased default, genet0's bound first.
%% Each interface is a stand-in that answers erx_net_if:route/2 with Answer(Request)
%% and tells the test what it was asked.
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
        Test(Wlan, Genet)
    after
        [exit(P, kill) || P <- [Tables, Wlan, Genet]]
    end.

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

manual(Name, Prefix, Plen, Gateway) ->
    #{prefix => Prefix, plen => Plen, ifname => Name, gateway => Gateway, metric => 0,
      source => manual}.

%% The address the configuration's path to Dst leaves from.
source(Dst) ->
    {_Gen, Snap} = erx_net_tables:configuration(),
    {ok, #{src := Src}} = erx_net_frame:path(Dst, #{}, Snap),
    Src.

%% A manual row's key is its prefix alone: of two interfaces claiming one prefix, one
%% wins, and the row it wrote sits beside its own leased row of that prefix and ranks
%% ahead of both leases; dropping it gives the default back to the first lease.
a_manual_default_wins_over_both_leases_test() ->
    with_leases(fun(_) -> ok end, fun(Wlan, Genet) ->
        ?assertEqual(?GENET_ADDR, source()),
        Manual = manual(wlan0, <<0:32>>, 0, <<192, 168, 1, 2>>),
        ?assert(erx_net_tables:claim_route(Wlan, Manual)),
        ?assertNot(erx_net_tables:claim_route(Genet, manual(genet0, <<0:32>>, 0, ?GENET_GW))),
        ?assertNot(erx_net_tables:claim_route(Wlan, Manual)),
        ok = erx_net_tables:publish_routes(Wlan, lease(wlan0, ?WLAN_ADDR, ?WLAN_GW) ++ [Manual]),
        ?assertEqual(3, length(ets:match(erx_net_routes, {'_', Wlan, '_', '_'}))),
        ?assertEqual(?WLAN_ADDR, source()),
        %% A renewal of genet0's lease leaves the manual route first.
        ok = erx_net_tables:publish_routes(Genet, lease(genet0, ?GENET_ADDR, ?GENET_GW)),
        ?assertEqual(?WLAN_ADDR, source()),
        ok = erx_net_tables:publish_routes(Wlan, lease(wlan0, ?WLAN_ADDR, ?WLAN_GW)),
        ?assertEqual(?GENET_ADDR, source()),
        ?assert(erx_net_tables:claim_route(Genet, manual(genet0, <<0:32>>, 0, ?GENET_GW)))
    end).

%% A subnet route ranks ahead of a manual route of its prefix, which a stale choice of
%% interface may have let in.
a_subnet_route_ranks_ahead_of_a_manual_route_test() ->
    with_leases(fun(_) -> ok end, fun(Wlan, _Genet) ->
        Manual = manual(wlan0, <<10, 0, 0, 0>>, 24, ?WLAN_GW),
        ?assert(erx_net_tables:claim_route(Wlan, Manual)),
        ok = erx_net_tables:publish_routes(Wlan, lease(wlan0, ?WLAN_ADDR, ?WLAN_GW) ++ [Manual]),
        ?assertEqual(?GENET_ADDR, source(<<10, 0, 0, 9>>))
    end).

%% erx_net:add_route/3 asks the interface whose subnet holds the gateway, which masks
%% the destination; another interface's subnet prefix is eexist and a gateway no
%% subnet holds enetunreach, neither asking any interface.
add_route_asks_the_gateways_interface_test() ->
    with_leases(fun(_) -> ok end, fun(_Wlan, _Genet) ->
        ?assertEqual(ok, erx_net:add_route({1, 1, 1, 7}, 24, {192, 168, 1, 1})),
        ?assertEqual({asked, wlan0, {add, #{prefix => <<1, 1, 1, 7>>, plen => 24,
                                             gateway => ?WLAN_GW}}}, asked()),
        ?assertEqual({error, eexist}, erx_net:add_route({10, 0, 0, 0}, 24, {192, 168, 1, 1})),
        ?assertEqual({error, enetunreach}, erx_net:add_route({1, 1, 1, 1}, 32, {8, 8, 4, 4})),
        ?assertEqual({error, einval}, erx_net:add_route({1, 1, 1, 1}, 33, {192, 168, 1, 1})),
        ?assertEqual({error, einval}, erx_net:add_route({1, 1, 1}, 32, {192, 168, 1, 1})),
        ?assertEqual({error, einval}, erx_net:add_route({1, 1, 1, 1}, 32, {0, 0, 0, 0, 0, 0, 0, 1})),
        ?assertEqual(none, asked())
    end).

%% delete_route/2 asks the interface of the row the lookup ranks first, delete_route/3
%% the one of the row through the gateway; a prefix no row holds is esrch.
delete_route_asks_the_rows_interface_test() ->
    with_leases(fun(_) -> ok end, fun(_Wlan, _Genet) ->
        ?assertEqual(ok, erx_net:delete_route({0, 0, 0, 0}, 0)),
        ?assertEqual({asked, genet0, {delete, #{prefix => <<0:32>>, plen => 0,
                                                 gateway => ?GENET_GW}}}, asked()),
        ?assertEqual(ok, erx_net:delete_route({0, 0, 0, 0}, 0, {192, 168, 1, 1})),
        ?assertEqual({asked, wlan0, {delete, #{prefix => <<0:32>>, plen => 0,
                                                gateway => ?WLAN_GW}}}, asked()),
        ?assertEqual({error, esrch}, erx_net:delete_route({1, 1, 1, 0}, 24)),
        ?assertEqual({error, esrch}, erx_net:delete_route({0, 0, 0, 0}, 0, {192, 168, 1, 9})),
        ?assertEqual({error, einval}, erx_net:delete_route({0, 0, 0, 0}, -1)),
        ?assertEqual(none, asked())
    end).

%% An interface that ends during the command answers enetunreach, its rows ending with it.
an_interface_that_ends_is_enetunreach_test() ->
    with_leases(fun(_) -> die end, fun(_Wlan, _Genet) ->
        ?assertEqual({error, enetunreach}, erx_net:add_route({1, 1, 1, 1}, 32, {10, 0, 0, 1})),
        ?assertMatch({asked, genet0, _}, asked()),
        ?assertEqual({error, enetunreach}, erx_net:delete_route({0, 0, 0, 0}, 0, {192, 168, 1, 1})),
        ?assertMatch({asked, wlan0, _}, asked())
    end).

asked() ->
    receive
        {asked, _, _} = Asked -> Asked
    after 0 -> none
    end.

%% A lease's default route on the link (option 121 through 0.0.0.0) ranks as learnt: root's
%% default goes ahead of it whether the lease came first or after, through a renewal, and
%% gives the default back when deleted; the lease's row does not make root's add eexist.
a_leases_on_link_default_ranks_behind_roots_test() ->
    with_leases(fun(_) -> ok end, fun(Wlan, Genet) ->
        OnLink = #{prefix => <<0:32>>, plen => 0, ifname => genet0, gateway => none, metric => 0,
                   source => dhcp},
        Leased = [hd(lease(genet0, ?GENET_ADDR, ?GENET_GW)), OnLink],
        ok = erx_net_tables:publish_routes(Genet, Leased),
        ?assertEqual(?GENET_ADDR, source()),
        ?assertEqual(ok, erx_net:add_route({0, 0, 0, 0}, 0, {192, 168, 1, 1})),
        ?assertMatch({asked, wlan0, {add, _}}, asked()),
        Manual = manual(wlan0, <<0:32>>, 0, ?WLAN_GW),
        ?assert(erx_net_tables:claim_route(Wlan, Manual)),
        ok = erx_net_tables:publish_routes(Wlan, lease(wlan0, ?WLAN_ADDR, ?WLAN_GW) ++ [Manual]),
        ?assertEqual(?WLAN_ADDR, source()),
        ok = erx_net_tables:publish_routes(Genet, Leased),
        ?assertEqual(?WLAN_ADDR, source()),
        %% A delete without a gateway takes the manual row, which ranks first.
        ?assertEqual(ok, erx_net:delete_route({0, 0, 0, 0}, 0)),
        ?assertEqual({asked, wlan0, {delete, #{prefix => <<0:32>>, plen => 0,
                                                gateway => ?WLAN_GW}}}, asked()),
        ok = erx_net_tables:publish_routes(Wlan, lease(wlan0, ?WLAN_ADDR, ?WLAN_GW)),
        ?assertEqual(?GENET_ADDR, source()),
        %% The lease's on-link default first, then root's manual one.
        ok = erx_net_tables:publish_routes(Genet, []),
        ?assert(erx_net_tables:claim_route(Wlan, Manual)),
        ok = erx_net_tables:publish_routes(Wlan, lease(wlan0, ?WLAN_ADDR, ?WLAN_GW) ++ [Manual]),
        ok = erx_net_tables:publish_routes(Genet, Leased),
        ?assertEqual(?WLAN_ADDR, source())
    end).

%% The gateway's interface is the one whose address's subnet holds it, the most specific
%% mask winning, never one a lease's on-link host route reaches it through.
the_gateways_interface_is_the_most_specific_address_test() ->
    with_leases(fun(_) -> ok end, fun(_Wlan, Genet) ->
        true = ets:insert(erx_net_addrs, {{Genet, <<192, 168, 200, 1>>}, Genet, 1,
                                          #{addr => <<192, 168, 200, 1>>, plen => 16,
                                            ifname => genet0, flags => []}}),
        Host = #{prefix => <<192, 168, 1, 1>>, plen => 32, ifname => genet0, gateway => none,
                 metric => 0, source => dhcp},
        ok = erx_net_tables:publish_routes(Genet, lease(genet0, ?GENET_ADDR, ?GENET_GW) ++ [Host]),
        ?assertEqual(ok, erx_net:add_route({1, 1, 1, 1}, 32, {192, 168, 1, 1})),
        ?assertMatch({asked, wlan0, _}, asked()),
        ?assertEqual(ok, erx_net:add_route({1, 1, 1, 1}, 32, {192, 168, 2, 1})),
        ?assertMatch({asked, genet0, _}, asked()),
        ?assertEqual({error, enetunreach}, erx_net:add_route({1, 1, 1, 1}, 32, {172, 16, 0, 1}))
    end).

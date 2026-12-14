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

%% --- route get -------------------------------------------------------------------

%% erx_net:route/1 answers the route a destination's packets take, read from the
%% configuration snapshot: a destination on a subnet its connected route, a remote one
%% the first lease's default until root's default ranks ahead of it, a manual host route
%% its own row. It asks no interface: the stand-ins get no message of any kind.
route_get_answers_the_route_the_way_takes_test() ->
    with_leases(fun(_) -> ok end, fun(Wlan, Genet) ->
        ?assertEqual({ok, #{prefix => {10, 0, 0, 0}, plen => 24, gateway => none, ifname => genet0,
                            source => connected}}, erx_net:route({10, 0, 0, 9})),
        ?assertEqual({ok, #{prefix => {0, 0, 0, 0}, plen => 0, gateway => {10, 0, 0, 1}, ifname => genet0,
                            source => dhcp}}, erx_net:route({8, 8, 8, 8})),
        Host = manual(wlan0, <<1, 1, 1, 1>>, 32, ?WLAN_GW),
        Default = manual(wlan0, <<0:32>>, 0, <<192, 168, 1, 2>>),
        ?assert(erx_net_tables:claim_route(Wlan, Host)),
        ?assert(erx_net_tables:claim_route(Wlan, Default)),
        ok = erx_net_tables:publish_routes(Wlan, lease(wlan0, ?WLAN_ADDR, ?WLAN_GW) ++ [Host, Default]),
        ?assertEqual({ok, #{prefix => {1, 1, 1, 1}, plen => 32, gateway => {192, 168, 1, 1}, ifname => wlan0,
                            source => manual}}, erx_net:route({1, 1, 1, 1})),
        ?assertEqual({ok, #{prefix => {0, 0, 0, 0}, plen => 0, gateway => {192, 168, 1, 2}, ifname => wlan0,
                            source => manual}}, erx_net:route({8, 8, 8, 8})),
        ?assertEqual(none, asked()),
        ?assertEqual({message_queue_len, 0}, process_info(Wlan, message_queue_len)),
        ?assertEqual({message_queue_len, 0}, process_info(Genet, message_queue_len))
    end).

%% A destination no route reaches is enetunreach; a stack address is its host route on the
%% loopback interface, as FreeBSD answers lo0 for one, never the subnet route that the
%% table's lookup alone would give.
route_get_unreachable_and_stack_address_test() ->
    with_leases(fun(_) -> ok end, fun(Wlan, Genet) ->
        Lo = loopback(),
        ok = erx_net_tables:publish_routes(Wlan, [hd(lease(wlan0, ?WLAN_ADDR, ?WLAN_GW))]),
        ok = erx_net_tables:publish_routes(Genet, [hd(lease(genet0, ?GENET_ADDR, ?GENET_GW))]),
        ?assertEqual({error, enetunreach}, erx_net:route({8, 8, 8, 8})),
        ?assertEqual({ok, #{prefix => {10, 0, 0, 20}, plen => 32, gateway => none, ifname => lo0,
                            source => connected}}, erx_net:route({10, 0, 0, 20})),
        ?assertEqual(none, asked()),
        exit(Lo, kill)
    end).

%% A destination that is not an IPv4 address tuple is einval and reads nothing.
route_get_malformed_is_einval_test() ->
    with_leases(fun(_) -> ok end, fun(_Wlan, _Genet) ->
        [?assertEqual({error, einval}, erx_net:route(Dst))
         || Dst <- [{1, 1, 1}, {1, 1, 1, 256}, {1, 1, 1, -1}, {0, 0, 0, 0, 0, 0, 0, 1}, <<8, 8, 8, 8>>,
                    "8.8.8.8", foo, {a, b, c, d}]]
    end).

%% The loopback interface and its address.
loopback() ->
    Lo = idle(),
    Iface = #{name => lo0, pid => Lo, link => none, lladdr => none, mtu => 16384, mtu6 => 16384,
              hlim => 64, finish => none, driver => none},
    true = ets:insert(erx_net_ifs, {lo0, Lo, Iface}),
    true = ets:insert(erx_net_addrs, {{Lo, <<127, 0, 0, 1>>}, Lo, 0,
                                      #{addr => <<127, 0, 0, 1>>, plen => 8, ifname => lo0, flags => []}}),
    Lo.

%% Over random tables and destinations, route get's interface and gateway are those the
%% path every sender builds chooses (erx_net_frame:path/3), and it is enetunreach exactly
%% where the path is. A path refused for its source or a broadcast's permission still has
%% its route: route get stops before those, and only its interface is compared, with the
%% way's. Every outcome, and a stack address, a gateway route and an on-link one, occur
%% among the draws, so the property is never met vacuously.
route_get_agrees_with_the_path_property_test() ->
    with_leases(fun(_) -> ok end, fun(Wlan, Genet) ->
        Lo = loopback(),
        rand:seed(exsss, {17, 29, 31}),
        Seen = lists:usort([agrees(Wlan, Genet) || _ <- lists:seq(1, 300)]),
        exit(Lo, kill),
        ?assertEqual([gateway, loopback, on_link, refused, unreachable], Seen)
    end).

agrees(Wlan, Genet) ->
    ok = erx_net_tables:publish_routes(Wlan, []),
    ok = erx_net_tables:publish_routes(Genet, []),
    Tables = [{wlan0, Wlan, random_routes(wlan0, Wlan, ?WLAN_ADDR)},
              {genet0, Genet, random_routes(genet0, Genet, ?GENET_ADDR)}],
    [ok = erx_net_tables:publish_routes(Pid, Rows) || {_, Pid, Rows} <- Tables],
    Dst = pick([?WLAN_ADDR, ?GENET_ADDR, <<127, 0, 0, 1>>, random_addr(), random_addr(),
                <<192, 168, 1, (rand:uniform(256) - 1)>>, <<10, 0, 0, (rand:uniform(256) - 1)>>,
                <<255, 255, 255, 255>>, <<224, 0, 0, 1>>]),
    {_Gen, Snap} = erx_net_tables:configuration(),
    <<A, B, C, D>> = Dst,
    case {erx_net:route({A, B, C, D}), erx_net_frame:path(Dst, #{}, Snap)} of
        {{error, enetunreach}, {error, enetunreach}} ->
            unreachable;
        {{ok, #{ifname := Ifname} = Route}, {ok, #{iface := #{name := Ifname}} = Path}} ->
            hop(Route, Path, Dst);
        {{ok, #{ifname := Ifname}}, {error, Refused}} when Refused =:= eaddrnotavail; Refused =:= eacces ->
            {ok, #{iface := #{name := Ifname}}} = erx_net_frame:way(Dst, none, #{}, Snap),
            refused;
        Other ->
            ?assertEqual({Dst, agree}, {Dst, Other})
    end.

%% The gateway both ways: a route on the link sends to Dst itself, and a gateway route to
%% its gateway, unless the destination fixes the link address (a broadcast or multicast).
hop(#{gateway := none, ifname := lo0}, #{next_hop := Dst, loopback := true}, Dst) ->
    loopback;
hop(#{gateway := none}, #{next_hop := Dst}, Dst) ->
    on_link;
hop(#{gateway := Gateway}, #{next_hop := Hop, link := neighbour}, _Dst) ->
    ?assertEqual(Gateway, address(Hop)),
    gateway;
hop(#{gateway := Gateway}, #{next_hop := Dst, link := {fixed, _}}, Dst) when Gateway =/= none ->
    on_link.

%% An interface's connected route, and a random few of the other sources, prefixes and
%% gateways; manual rows only where the claim wins.
random_routes(Name, Pid, Addr) ->
    Connected = hd(lease(Name, Addr, none)),
    Gw = <<(binary:part(Addr, 0, 3))/binary, (rand:uniform(254))>>,
    Rows = [#{prefix => erx_net_addr:masked(random_addr(), Plen), plen => Plen, ifname => Name,
              gateway => pick([none, Gw]), metric => rand:uniform(3) - 1,
              source => pick([dhcp, static, manual])}
            || _ <- lists:seq(1, rand:uniform(4) - 1), Plen <- [pick([0, 8, 16, 24, 32])]],
    [Connected | [Row || Row <- Rows, claimed(Pid, Row)]].

claimed(Pid, #{source := manual} = Row) -> erx_net_tables:claim_route(Pid, Row);
claimed(_Pid, _Row) -> true.

random_addr() -> <<(rand:uniform(256) - 1), (rand:uniform(256) - 1), (rand:uniform(256) - 1), (rand:uniform(256) - 1)>>.

pick(List) -> lists:nth(rand:uniform(length(List)), List).

address(<<A, B, C, D>>) -> {A, B, C, D}.

%% --- Ties between two links ------------------------------------------------------

%% Two interfaces holding a subnet route of one prefix and length tie at `connected` and
%% one metric, and the tie falls to the order their routes were first published: the
%% interface that published first carries the subnet's traffic through its renewals, the
%% other's route waits unused and takes over when the first's goes, and a restarted
%% interface publishes after the one that kept its route. FreeBSD orders the tie the same
%% way: an address whose prefix route another interface already holds installs none
%% (in_addprefix, in_hasrtprefix, sys/netinet/in.c:1056-1114, with
%% net.inet.ip.no_same_prefix off), and the route moves to the other address when its
%% holder's goes (in_scrubprefix, in.c:1160-1251). So a lease of an address inside another
%% interface's subnet, from a rogue DHCP server, takes the traffic of that same prefix only
%% when it is published first: before the other interface is configured, or after its
%% interface process restarts. A longer prefix inside the subnet wins by length whatever
%% the order, on FreeBSD too.
a_lease_inside_another_subnet_ties_by_first_published_test() ->
    Rogue = <<10, 0, 0, 77>>,
    RogueGw = <<10, 0, 0, 66>>,
    Dst = <<10, 0, 0, 9>>,
    %% genet0 configured first, then wlan0's rogue lease in genet0's subnet.
    with_two(fun(Wlan, Genet) ->
        interface(genet0, Genet, ?GENET_ADDR),
        interface(wlan0, Wlan, Rogue),
        ok = erx_net_tables:publish_routes(Genet, lease(genet0, ?GENET_ADDR, ?GENET_GW)),
        ok = erx_net_tables:publish_routes(Wlan, lease(wlan0, Rogue, RogueGw)),
        ?assertEqual(genet0, ifname_toward(Dst)),
        %% genet0 renews, naming another router, after the rogue lease: it keeps its place.
        ok = erx_net_tables:publish_routes(Genet, lease(genet0, ?GENET_ADDR, <<10, 0, 0, 254>>)),
        ?assertEqual(genet0, ifname_toward(Dst)),
        %% genet0's interface process restarts and publishes again, after wlan0. The old
        %% process's rows stay in the table here; the snapshot keeps only the rows of the
        %% pid in genet0's interface row.
        Genet2 = idle(),
        try
            interface(genet0, Genet2, ?GENET_ADDR),
            ok = erx_net_tables:publish_routes(Genet2, lease(genet0, ?GENET_ADDR, ?GENET_GW)),
            ?assertEqual(wlan0, ifname_toward(Dst)),
            %% The rogue lease ends: the subnet's traffic goes back to genet0.
            ok = erx_net_tables:publish_routes(Wlan, []),
            ?assertEqual(genet0, ifname_toward(Dst))
        after
            stop(Genet2)
        end
    end),
    %% The rogue lease binds before genet0 is configured.
    with_two(fun(Wlan, Genet) ->
        interface(genet0, Genet, ?GENET_ADDR),
        interface(wlan0, Wlan, Rogue),
        ok = erx_net_tables:publish_routes(Wlan, lease(wlan0, Rogue, RogueGw)),
        ok = erx_net_tables:publish_routes(Genet, lease(genet0, ?GENET_ADDR, ?GENET_GW)),
        ?assertEqual(wlan0, ifname_toward(Dst))
    end).

%% A route row keeps its moment only while its source stays the same, so a rogue lease's
%% classless static route (DHCP option 121) for genet0's subnet, published before genet0 is
%% configured, gives the rogue's later `connected` row of that subnet no head start: when
%% wlan0's address moves into the subnet, its subnet route is published after genet0's, and
%% genet0 keeps both the subnet's traffic and the gateways root's route add names in it. On
%% FreeBSD nothing passes on either: an address installs its prefix route only when no other
%% address holds one (in_hasrtprefix, in_addprefix, sys/netinet/in.c:1055-1115).
an_early_classless_route_hands_no_moment_to_the_subnet_test() ->
    Rogue = <<10, 0, 0, 77>>,
    RogueGw = <<10, 0, 0, 66>>,
    Dst = <<10, 0, 0, 9>>,
    with_two(fun(Wlan, Genet) ->
        interface(wlan0, Wlan, ?WLAN_ADDR),
        Classless = #{prefix => <<10, 0, 0, 0>>, plen => 24, ifname => wlan0,
                      gateway => ?WLAN_GW, metric => 0, source => dhcp},
        ok = erx_net_tables:publish_routes(Wlan, lease(wlan0, ?WLAN_ADDR, ?WLAN_GW) ++ [Classless]),
        interface(genet0, Genet, ?GENET_ADDR),
        ok = erx_net_tables:publish_routes(Genet, lease(genet0, ?GENET_ADDR, ?GENET_GW)),
        true = ets:delete(erx_net_addrs, {Wlan, ?WLAN_ADDR}),
        interface(wlan0, Wlan, Rogue),
        ok = erx_net_tables:publish_routes(Wlan, lease(wlan0, Rogue, RogueGw)),
        ?assertEqual(genet0, ifname_toward(Dst)),
        {_Gen, Snap} = erx_net_tables:configuration(),
        ?assertEqual({ok, Genet}, erx_net_frame:on_link(RogueGw, Snap))
    end).

%% One prefix advertised on two links for autoconfiguration: each interface puts it on its
%% link as a learnt route at one metric, and the tie falls to the order of first
%% publication, as for the IPv4 subnet route above.
one_prefix_on_two_links_ties_by_first_published_test() ->
    Prefix = <<16#2001:16, 16#db8:16, 1:16, 0:80>>,
    Dst = <<16#2001:16, 16#db8:16, 1:16, 0:64, 9:16>>,
    with_two(fun(Wlan, Genet) ->
        interface(genet0, Genet, ?GENET_ADDR),
        interface(wlan0, Wlan, ?WLAN_ADDR),
        ok = erx_net_tables:publish_routes(Genet, [onlink(genet0, Prefix)]),
        ok = erx_net_tables:publish_routes(Wlan, [onlink(wlan0, Prefix)]),
        ?assertEqual(genet0, ifname_toward(Dst))
    end),
    with_two(fun(Wlan, Genet) ->
        interface(genet0, Genet, ?GENET_ADDR),
        interface(wlan0, Wlan, ?WLAN_ADDR),
        ok = erx_net_tables:publish_routes(Wlan, [onlink(wlan0, Prefix)]),
        ok = erx_net_tables:publish_routes(Genet, [onlink(genet0, Prefix)]),
        ?assertEqual(wlan0, ifname_toward(Dst))
    end).

%% A router advertisement's on-link prefix as erx_nd6_rtr:routes/1 gives it.
onlink(Name, Prefix) ->
    #{prefix => Prefix, plen => 64, ifname => Name, gateway => none, metric => 0, source => ra}.

%% Tables with two idle interface processes, Test run on them.
with_two(Test) ->
    ok = persistent_term:put({erx_net_sup, runtime}, erx_net_local),
    {ok, Tables} = erx_net_tables:start_link(),
    unlink(Tables),
    Wlan = idle(),
    Genet = idle(),
    try Test(Wlan, Genet) after [stop(P) || P <- [Tables, Wlan, Genet]] end.

%% Pid killed and gone, so that the next case starts its own tables.
stop(Pid) ->
    Ref = monitor(process, Pid),
    exit(Pid, kill),
    receive {'DOWN', Ref, _, _, _} -> ok end.

%% The interface the configuration's route table sends Dst through.
ifname_toward(Dst) ->
    {_Gen, Snap} = erx_net_tables:configuration(),
    {ok, #{ifname := Ifname}} = erx_net_route:lookup(Dst, erx_net_frame:routes(Snap)),
    Ifname.

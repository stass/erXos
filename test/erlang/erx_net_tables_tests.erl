%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause
%%
%% EUnit cases of erx_net_tables' route rows (docs/design-network-stack.md,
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
source() ->
    {_Gen, Snap} = erx_net_tables:configuration(),
    {ok, #{src := Src}} = erx_net_frame:path(?REMOTE, #{}, Snap),
    Src.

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
       metric => 0, source => dhcp},
     #{prefix => <<0:32>>, plen => 0, ifname => Name, gateway => Router, metric => 0,
       source => dhcp}].

idle() ->
    spawn(fun() -> receive stop -> ok end end).

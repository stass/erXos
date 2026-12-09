%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause
-module(erx_inet_tests).
-moduledoc """
inet:getifaddrs/0's answer on erXos, built by erx_inet:ifaddrs/1 from the grant's
`interfaces` records (docs/design-runtime.md, edit 54): each interface by its name as a
string, its flags, each address with its netmask (and broadcast address where the record
has one), and its link-layer address last, in the shape stock's getifaddrs/0 gives.
""".

-include_lib("eunit/include/eunit.hrl").

genet0() ->
    #{name => <<"genet0">>, lladdr => <<16#dc, 16#a6, 16#32, 1, 2, 3>>, mtu => 1500, link => up, config => dhcp,
      addrs => [#{addr => {192, 168, 2, 2}, plen => 24, broadcast => {192, 168, 2, 255}}]}.

lo0() ->
    #{name => <<"lo0">>, lladdr => none, mtu => 16384, link => up, config => static,
      addrs => [#{addr => {127, 0, 0, 1}, plen => 8}, #{addr => {0, 0, 0, 0, 0, 0, 0, 1}, plen => 128}]}.

an_ethernet_interface_test() ->
    ?assertEqual([{"genet0", [{flags, [up, broadcast, running, multicast]},
                              {addr, {192, 168, 2, 2}}, {netmask, {255, 255, 255, 0}}, {broadaddr, {192, 168, 2, 255}},
                              {hwaddr, [16#dc, 16#a6, 16#32, 1, 2, 3]}]}],
                 erx_inet:ifaddrs([genet0()])).

the_loopback_interface_has_no_link_layer_address_test() ->
    ?assertEqual([{"lo0", [{flags, [up, loopback, running]},
                           {addr, {127, 0, 0, 1}}, {netmask, {255, 0, 0, 0}},
                           {addr, {0, 0, 0, 0, 0, 0, 0, 1}}, {netmask, {16#ffff, 16#ffff, 16#ffff, 16#ffff,
                                                                      16#ffff, 16#ffff, 16#ffff, 16#ffff}}]}],
                 erx_inet:ifaddrs([lo0()])).

a_link_that_is_down_is_not_running_test() ->
    [{"genet0", [{flags, Flags} | _]}] = erx_inet:ifaddrs([(genet0())#{link := down, addrs := []}]),
    ?assertEqual([up, broadcast, multicast], Flags).

an_odd_prefix_length_test() ->
    [{"genet0", [_, {addr, _}, {netmask, Mask} | _]}] =
        erx_inet:ifaddrs([(genet0())#{addrs := [#{addr => {10, 0, 0, 1}, plen => 20}]}]),
    ?assertEqual({255, 255, 240, 0}, Mask).

%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% EUnit cases of the routes root adds in the interface core, erx_net_if_core
%% (docs/design-network-stack.md, "Routes root adds"): the admission of an `add`, each of
%% its refusals, deletes, and every address change judging the manual routes again in the
%% step that makes it: a renewal keeps them, and the lease's end, a move off the
%% gateway's subnet, the address becoming the gateway and a mask widened to the route's
%% own prefix drop them. An exhaustive walk over short event sequences checks the manual
%% list against a model of the rules after every step.
-module(erx_net_if_core_route_tests).

-include_lib("eunit/include/eunit.hrl").

-define(MINE, <<2, 0, 0, 0, 0, 1>>).
-define(NOW, 1000000000).
-define(ME, <<192, 168, 9, 2>>).
-define(GW, <<192, 168, 9, 1>>).
-define(MASK24, <<255, 255, 255, 0>>).
-define(MASK16, <<255, 255, 0, 0>>).
-define(HOST, <<1, 1, 1, 1>>).

%% --- Fixtures --------------------------------------------------------------------

link() -> #{link => ethernet, lladdr => ?MINE, mtu => 1500, state => up, tx_limit => 16,
            finish => none}.

new(Config) ->
    erx_net_if_core:new(#{name => wlan0, link => link(), gen => erx_net_rand:new(<<9:128>>),
                          config => Config}).

step(Event, Core) -> erx_net_if_core:step(Event, Core, #{now => ?NOW}).

lease(Addr, Mask) -> lease(Addr, Mask, #{}).
lease(Addr, Mask, Extra) ->
    maps:merge(#{addr => Addr, mask => Mask, mtu => 1500, dns => [], search => [],
                 server => ?GW, routes => [#{prefix => <<0:32>>, plen => 0, gateway => ?GW}]},
               Extra).

%% A DHCP interface bound to Addr/Mask.
bound(Addr, Mask) ->
    {Core, _} = step({dhcp, {configure, lease(Addr, Mask)}}, new(#{ip4 => dhcp})),
    Core.

bound() -> bound(?ME, ?MASK24).

route(Prefix, Plen, Gateway) -> #{prefix => Prefix, plen => Plen, gateway => Gateway}.

host_route() -> route(?HOST, 32, ?GW).

%% An event stepped as the interface steps it: an add the core admits asks for the
%% table's claim of its prefix and changes nothing until the claim's answer, here won.
settle(Event, Core0) ->
    case step(Event, Core0) of
        {Core0, [{claim, Route, From}]} -> step({claimed, Route, From, true}, Core0);
        Stepped -> Stepped
    end.

%% An add answered ok, with the publication before the answer.
added(Route, Core0) ->
    {Core, [{publish, _}, {reply, f, ok}]} = settle({route, {add, Route}, f}, Core0),
    Core.

%% The answer to an add that is refused: the core unchanged and nothing published.
refused(Route, Core) ->
    {Core1, Actions} = step({route, {add, Route}, f}, Core),
    ?assertEqual(Core, Core1),
    [{reply, f, {error, Errno}}] = Actions,
    Errno.

deleted(Spec, Core0) ->
    step({route, {delete, Spec}, f}, Core0).

%% The manual routes the interface publishes, as {prefix, plen, gateway}.
manual(Core) ->
    {_, [{reply, f, {ok, #{routes := Routes}}}]} = step({admin, status, f}, Core),
    [{P, L, G} || #{prefix := P, plen := L, gateway := G, source := manual} <- Routes].

published_manual(Actions) ->
    [{publish, #{routes := Routes}}] = [A || {publish, _} = A <- Actions],
    [{P, L, G} || #{prefix := P, plen := L, gateway := G, source := manual} <- Routes].

dropped(Actions) ->
    [{P, L, G, Reason} || {route_log, {dropped, #{prefix := P, plen := L, gateway := G}, Reason}} <- Actions].

%% --- Adds ------------------------------------------------------------------------

add_publishes_a_manual_row_and_answers_after_test() ->
    {Core, [{publish, #{routes := Routes}}, {reply, f, ok}]} =
        settle({route, {add, host_route()}, f}, bound()),
    ?assert(lists:member(#{prefix => ?HOST, plen => 32, gateway => ?GW, ifname => wlan0,
                           metric => 0, source => manual}, Routes)),
    %% The learnt rows keep their source.
    ?assertEqual([connected, dhcp, manual], [S || #{source := S} <- Routes]),
    ?assertEqual([{?HOST, 32, ?GW}], manual(Core)).

%% An add whose claim another interface's manual route of the prefix won first, between
%% the choice of this interface and its step, is eexist and changes nothing.
a_claim_lost_is_already_in_the_table_test() ->
    Core0 = bound(),
    {Core0, [{claim, Route, f}]} = step({route, {add, host_route()}, f}, Core0),
    ?assertMatch(#{prefix := ?HOST, plen := 32, gateway := ?GW, ifname := wlan0,
                   source := manual}, Route),
    ?assertEqual({Core0, [{reply, f, {error, eexist}}]},
                 step({claimed, Route, f, false}, Core0)).

add_stores_the_destination_masked_test() ->
    Core = added(route(<<10, 1, 2, 3>>, 16, ?GW), bound()),
    ?assertEqual([{<<10, 1, 0, 0>>, 16, ?GW}], manual(Core)).

add_on_a_static_interface_test() ->
    {Core, _} = step(start, new(#{ip4 => #{addr => ?ME, plen => 24}})),
    {_, [{publish, #{routes := Routes}}, {reply, f, ok}]} =
        settle({route, {add, host_route()}, f}, Core),
    ?assertEqual([connected, manual], [S || #{source := S} <- Routes]).

the_default_may_be_added_test() ->
    ?assertEqual([{<<0:32>>, 0, ?GW}], manual(added(route(<<0:32>>, 0, ?GW), bound()))).

off_link_gateway_is_unreachable_test() ->
    ?assertEqual(enetunreach, refused(route(?HOST, 32, <<192, 168, 10, 1>>), bound())),
    ?assertEqual(enetunreach, refused(host_route(), new(#{ip4 => dhcp}))).

local_gateway_is_invalid_test() ->
    ?assertEqual(einval, refused(route(?HOST, 32, ?ME), bound())).

forbidden_destinations_are_invalid_test() ->
    [?assertEqual(einval, refused(route(P, L, ?GW), bound()))
     || {P, L} <- [{<<127, 0, 0, 1>>, 32}, {<<0, 1, 0, 0>>, 16}, {<<224, 0, 0, 0>>, 4},
                   {<<239, 1, 1, 1>>, 32}, {<<255, 255, 255, 255>>, 32}]].

the_subnets_prefix_is_already_in_the_table_test() ->
    ?assertEqual(eexist, refused(route(<<192, 168, 9, 0>>, 24, ?GW), bound())),
    ?assertEqual(eexist, refused(route(<<192, 168, 9, 77>>, 24, ?GW), bound())).

a_held_prefix_is_already_in_the_table_test() ->
    Core = added(host_route(), bound()),
    ?assertEqual(eexist, refused(route(?HOST, 32, <<192, 168, 9, 3>>), Core)),
    ?assertEqual(eexist, refused(host_route(), Core)).

a_learnt_prefix_may_be_added_test() ->
    ?assertEqual([{<<0:32>>, 0, <<192, 168, 9, 3>>}],
                 manual(added(route(<<0:32>>, 0, <<192, 168, 9, 3>>), bound()))).

malformed_requests_are_invalid_test() ->
    [?assertEqual(einval, refused(R, bound()))
     || R <- [route(?HOST, 33, ?GW), route(<<1, 1, 1>>, 24, ?GW), route(?HOST, 32, none),
              #{prefix => ?HOST, plen => 32}, nonsense]].

sixty_four_routes_and_no_more_test() ->
    Core = lists:foldl(fun(N, C) -> added(route(<<10, 0, N, 0>>, 24, ?GW), C) end,
                       bound(), lists:seq(1, 64)),
    ?assertEqual(64, length(manual(Core))),
    {Core, [{route_log, Full}, {reply, f, {error, enospc}}]} =
        step({route, {add, route(<<10, 0, 65, 0>>, 24, ?GW)}, f}, Core),
    ?assertEqual("route: refused 10.0.65.0/24 via 192.168.9.1 on wlan0: 64 manual routes held",
                 erx_net_if_core:route_line(Full)),
    %% A delete frees its place.
    {Freed, [_, {reply, f, ok}]} = deleted(#{prefix => <<10, 0, 1, 0>>, plen => 24}, Core),
    ?assertEqual(64, length(manual(added(route(<<10, 0, 65, 0>>, 24, ?GW), Freed)))).

%% --- Deletes ---------------------------------------------------------------------

delete_removes_the_manual_route_test() ->
    {Core, [{publish, #{routes := Routes}}, {reply, f, ok}]} =
        deleted(#{prefix => ?HOST, plen => 32}, added(host_route(), bound())),
    ?assertEqual([], manual(Core)),
    ?assertEqual([connected, dhcp], [S || #{source := S} <- Routes]).

delete_with_a_gateway_takes_only_that_route_test() ->
    Core = added(host_route(), bound()),
    ?assertMatch({Core, [{reply, f, {error, esrch}}]},
                 deleted(#{prefix => ?HOST, plen => 32, gateway => <<192, 168, 9, 3>>}, Core)),
    ?assertMatch({_, [_, {reply, f, ok}]},
                 deleted(#{prefix => ?HOST, plen => 32, gateway => ?GW}, Core)).

delete_of_a_route_not_in_the_table_is_esrch_test() ->
    Core = added(host_route(), bound()),
    %% Never a longer match: 1.1.1.0/24 holds 1.1.1.1/32's destination.
    ?assertMatch({Core, [{reply, f, {error, esrch}}]},
                 deleted(#{prefix => <<1, 1, 1, 0>>, plen => 24}, Core)),
    ?assertMatch({_, [{reply, f, {error, esrch}}]},
                 deleted(#{prefix => <<1, 1, 1, 1>>, plen => 32}, bound())).

malformed_deletes_are_invalid_test() ->
    Core = added(host_route(), bound()),
    [?assertMatch({Core, [{reply, f, {error, einval}}]}, deleted(Spec, Core))
     || Spec <- [#{prefix => ?HOST, plen => 32, gateway => <<1, 2, 3>>}, #{prefix => ?HOST, plen => 33},
                 #{prefix => <<1, 1, 1>>, plen => 24}, #{plen => 32}, [?HOST, 32]]].

delete_of_the_subnet_route_is_busy_test() ->
    Core = bound(),
    ?assertMatch({Core, [{reply, f, {error, ebusy}}]},
                 deleted(#{prefix => <<192, 168, 9, 0>>, plen => 24}, Core)).

delete_without_a_gateway_takes_the_manual_route_first_test() ->
    Core0 = added(route(<<0:32>>, 0, <<192, 168, 9, 3>>), bound()),
    {Core1, [_, {reply, f, ok}]} = deleted(#{prefix => <<0:32>>, plen => 0}, Core0),
    ?assertEqual([], manual(Core1)),
    %% Then the learnt default goes, and comes back with the next lease.
    {Core2, [{publish, #{routes := Routes}}, {reply, f, ok}]} =
        deleted(#{prefix => <<0:32>>, plen => 0}, Core1),
    ?assertEqual([{<<192, 168, 9, 0>>, 24}], [{P, L} || #{prefix := P, plen := L} <- Routes]),
    {_, [{publish, #{routes := Back}} | _]} = step({dhcp, {configure, lease(?ME, ?MASK24)}}, Core2),
    ?assertEqual(2, length(Back)).

%% --- Address changes ------------------------------------------------------------

an_unchanged_renewal_keeps_it_test() ->
    Core0 = added(host_route(), bound()),
    {Core, Actions} = step({dhcp, {configure, lease(?ME, ?MASK24)}}, Core0),
    ?assertEqual([], dropped(Actions)),
    ?assertEqual([{?HOST, 32, ?GW}], published_manual(Actions)),
    ?assertEqual([{?HOST, 32, ?GW}], manual(Core)).

a_renewal_with_new_options_in_the_subnet_keeps_it_test() ->
    Core0 = added(host_route(), bound()),
    Lease = lease(?ME, ?MASK24, #{mtu => 1400, dns => [<<192, 168, 9, 53>>],
                                  routes => [#{prefix => <<0:32>>, plen => 0,
                                               gateway => <<192, 168, 9, 254>>}]}),
    {Core, Actions} = step({dhcp, {configure, Lease}}, Core0),
    ?assertEqual([], dropped(Actions)),
    ?assertEqual([{?HOST, 32, ?GW}], manual(Core)).

a_link_that_goes_down_keeps_it_test() ->
    {Core, _} = step({link, down}, added(host_route(), bound())),
    ?assertEqual([{?HOST, 32, ?GW}], manual(Core)).

the_leases_end_drops_it_test() ->
    {Core, Actions} = step({dhcp, unconfigure}, added(host_route(), bound())),
    ?assertEqual([{?HOST, 32, ?GW, gateway_off_link}], dropped(Actions)),
    ?assertEqual([], published_manual(Actions)),
    ?assertEqual([], manual(Core)).

a_move_off_the_gateways_subnet_drops_it_test() ->
    {Core, Actions} = step({dhcp, {configure, lease(<<192, 168, 10, 2>>, ?MASK24)}},
                           added(host_route(), bound())),
    ?assertEqual([{?HOST, 32, ?GW, gateway_off_link}], dropped(Actions)),
    ?assertEqual([], manual(Core)).

the_address_becoming_the_gateway_drops_it_test() ->
    {Core, Actions} = step({dhcp, {configure, lease(?GW, ?MASK24)}}, added(host_route(), bound())),
    ?assertEqual([{?HOST, 32, ?GW, gateway_local}], dropped(Actions)),
    ?assertEqual([], manual(Core)).

a_mask_widened_to_the_routes_prefix_drops_it_test() ->
    Core0 = added(route(<<192, 168, 0, 0>>, 16, ?GW), bound()),
    {Core, Actions} = step({dhcp, {configure, lease(?ME, ?MASK16)}}, Core0),
    ?assertEqual([{<<192, 168, 0, 0>>, 16, ?GW, subnet}], dropped(Actions)),
    ?assertEqual([], manual(Core)).

%% One publication per address change, holding exactly the routes kept, and only the
%% refused routes dropped.
the_drop_is_in_the_one_publication_of_the_change_test() ->
    Core0 = added(route(<<10, 9, 0, 0>>, 16, <<192, 168, 9, 3>>), added(host_route(), bound())),
    {_, Actions} = step({dhcp, {configure, lease(?GW, ?MASK24)}}, Core0),
    ?assertEqual(1, length([A || {publish, _} = A <- Actions])),
    ?assertEqual([{<<10, 9, 0, 0>>, 16, <<192, 168, 9, 3>>}], published_manual(Actions)),
    ?assertEqual([{?HOST, 32, ?GW, gateway_local}], dropped(Actions)).

%% --- The exhaustive walk -----------------------------------------------------------

%% Every sequence of four events, and so every shorter one as its prefix, over two
%% addresses, a widened mask, a move off the subnet, the lease's end, and adds and deletes
%% of three routes, checked after each step against a model: a route is held while it was
%% admitted when added and every address since admits it.
every_sequence_keeps_exactly_the_admitted_routes_test_() ->
    {timeout, 120, fun() ->
        Alphabet = events(),
        Sequences = sequences(Alphabet, 4),
        lists:foreach(fun(Seq) -> walk(Seq, bound(), {{?ME, 24}, []}) end, Sequences)
    end}.

events() ->
    Routes = [host_route(), route(<<192, 168, 0, 0>>, 16, ?GW),
              route(<<10, 9, 0, 0>>, 16, <<192, 168, 9, 3>>)],
    [{configure, ?ME, ?MASK24}, {configure, ?ME, ?MASK16}, {configure, ?GW, ?MASK24},
     {configure, <<192, 168, 10, 2>>, ?MASK24}, unconfigure]
        ++ [{add, R} || R <- Routes]
        ++ [{delete, maps:remove(gateway, R)} || R <- Routes].

sequences(_Alphabet, 0) -> [[]];
sequences(Alphabet, N) ->
    [[E | Rest] || E <- Alphabet, Rest <- sequences(Alphabet, N - 1)].

walk([], _Core, _Model) ->
    ok;
walk([Event | Rest], Core0, Model0) ->
    {Core, _} = settle(core_event(Event), Core0),
    Model = model(Event, Model0),
    ?assertEqual(lists:sort(element(2, Model)), lists:sort(manual(Core)), {Event, Model0}),
    walk(Rest, Core, Model).

core_event({configure, Addr, Mask}) -> {dhcp, {configure, lease(Addr, Mask)}};
core_event(unconfigure) -> {dhcp, unconfigure};
core_event({add, Route}) -> {route, {add, Route}, f};
core_event({delete, Spec}) -> {route, {delete, Spec}, f}.

%% The model: the address as {Addr, Plen} or none, and the routes held.
model({configure, Addr, <<M:32>>}, {_, Held}) ->
    Address = {Addr, 32 - trailing_zeros(M)},
    {Address, [R || R <- Held, carries(Address, R)]};
model(unconfigure, {_, _}) ->
    {none, []};
model({add, #{prefix := P, plen := L, gateway := G}}, {Address, Held}) ->
    Route = {P, L, G},
    New = carries(Address, Route) andalso not lists:any(fun({P1, L1, _}) -> {P1, L1} =:= {P, L} end, Held),
    {Address, Held ++ [Route || New]};
model({delete, #{prefix := P, plen := L}}, {Address, Held}) ->
    {Address, [R || {P1, L1, _} = R <- Held, {P1, L1} =/= {P, L}]}.

%% Written apart from the core: the gateway inside the address's subnet and not the
%% address, and the prefix not the subnet's. Only routes with allowed destinations are
%% in the alphabet.
carries(none, _Route) ->
    false;
carries({<<A:32>>, Plen}, {<<P:32>>, L, <<G:32>>}) ->
    Shift = 32 - Plen,
    G bsr Shift =:= A bsr Shift andalso G =/= A
        andalso not (L =:= Plen andalso P bsr Shift =:= A bsr Shift).

trailing_zeros(M) -> length(lists:takewhile(fun(B) -> M band (1 bsl B) =:= 0 end, lists:seq(0, 31))).

%% --- The log line ------------------------------------------------------------------

the_dropped_line_names_the_route_and_why_test() ->
    {_, Actions} = step({dhcp, unconfigure}, added(host_route(), bound())),
    [{route_log, {dropped, Row, Reason} = Log}] = [A || {route_log, _} = A <- Actions],
    ?assertEqual("route: dropped 1.1.1.1/32 via 192.168.9.1 on wlan0: gateway off-link",
                 erx_net_if_core:route_line(Log)),
    ?assertEqual("route: dropped 192.168.0.0/16 via 192.168.9.1 on wlan0: prefix is the subnet's",
                 erx_net_if_core:route_line({dropped, Row#{prefix := <<192, 168, 0, 0>>, plen := 16}, subnet})),
    ?assertEqual("route: dropped 1.1.1.1/32 via 192.168.9.1 on wlan0: gateway is a local address",
                 erx_net_if_core:route_line({dropped, Row, gateway_local})),
    ?assertEqual(gateway_off_link, Reason).

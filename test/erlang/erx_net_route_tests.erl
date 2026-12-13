%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause
%%
%% EUnit cases of erx_net_route and erx_net_addr (docs/design-network-stack.md,
%% "Addresses and routes", "Routes root adds"): the longest-prefix lookup against a
%% linear scan of the rows, the ranking of the rows of one prefix over every pair of
%% their states, the generation, and the address checks.

-module(erx_net_route_tests).

-include_lib("eunit/include/eunit.hrl").

-define(GW1, <<10, 0, 0, 1>>).
-define(DST, <<8, 8, 8, 8>>).

%% --- erx_net_route against a linear scan ------------------------------------

ip4_lookup_matches_linear_scan_test() -> property(4, 1).
ip6_lookup_matches_linear_scan_test() -> property(16, 2).

%% Random puts and deletes over a few prefixes that nest and overlap, with
%% every lookup (global and per interface) checked against the model.
property(Size, Seed) ->
    _ = rand:seed(exsss, {Seed, 16#40, 16#7e}),
    lists:foldl(fun(_, {T, Model}) -> step(Size, T, Model) end,
                {erx_net_route:new(), #{}}, lists:seq(1, 2000)),
    ok.

step(Size, T, Model) ->
    Row = random_row(Size),
    Key = key(Row#{prefix := erx_net_addr:masked(maps:get(prefix, Row), maps:get(plen, Row))}),
    Stamp = erlang:unique_integer([monotonic]),
    {T2, Model2} = case rand:uniform(3) of
                       3 -> {erx_net_route:delete(Key, T), maps:remove(Key, Model)};
                       _ -> {erx_net_route:put(Row, Stamp, T),
                             Model#{Key => {Stamp, Row#{prefix := element(1, Key)}}}}
                   end,
    Dst = random_addr(Size),
    ?assertEqual(scan(Dst, maps:values(Model2)), erx_net_route:lookup(Dst, T2)),
    If = rand:uniform(3),
    ?assertEqual(scan(Dst, [SR || {_, #{ifname := I}} = SR <- maps:values(Model2), I =:= If]),
                 erx_net_route:lookup(Dst, If, T2)),
    {T2, Model2}.

%% A manual row is keyed by its prefix alone, a learnt one by its prefix and interface
%% (docs/design-network-stack.md, "One route per prefix").
key(#{source := manual, prefix := P, plen := L}) -> {P, L};
key(#{prefix := P, plen := L, ifname := If}) -> {P, L, If}.

%% Every row containing Dst, longest prefix, then an address's subnet route, then a manual
%% row, then the lowest metric, then the lowest stamp, which no two rows share.
scan(Dst, Stamped) ->
    Matches = [{{-L, tier(R), M, S}, R}
               || {S, #{prefix := P, plen := L, metric := M} = R} <- Stamped,
                  erx_net_addr:masked(Dst, L) =:= P],
    case lists:keysort(1, Matches) of
        [] -> none;
        [{_, R} | _] -> {ok, R}
    end.

tier(#{source := connected}) -> 0;
tier(#{source := manual}) -> 1;
tier(#{}) -> 2.

%% Addresses drawn from a few top bytes so prefixes nest and collide.
random_addr(Size) ->
    Rest = Size * 8 - 8,
    <<(lists:nth(rand:uniform(3), [10, 11, 255])), (rand:uniform(1 bsl 4) - 1):4,
      0:(Rest - 4)>>.

%% Rows of every tier: an address's subnet, a lease's on the link, through a gateway, and
%% manual (which has one).
random_row(Size) ->
    Plens = [0, 1, 4, 8, 9, 12, Size * 8],
    Gateway = <<(rand:uniform(2)):(Size * 8)>>,
    {Gw, Source} = lists:nth(rand:uniform(5), [{none, connected}, {none, dhcp}, {Gateway, static},
                                               {Gateway, dhcp}, {Gateway, manual}]),
    #{prefix => random_addr(Size), plen => lists:nth(rand:uniform(length(Plens)), Plens),
      ifname => rand:uniform(3), gateway => Gw, metric => rand:uniform(2), source => Source}.

%% --- The ranking of one prefix's rows ---------------------------------------

%% Every pair of rows of one prefix, each in every state (an address's subnet route, a
%% lease's on the link or through a gateway, manual, metric 0 or 1, stamp 1 or 2; never both manual, since a prefix
%% has one manual row), put in either order: the lookup
%% answers the row the rule ranks first, whatever the order and the interface names
%% (docs/design-network-stack.md, "Addresses and routes": a subnet route, then the route
%% root added, then the lowest metric, then the row installed first; a lease's route on the
%% link ranks as learnt).
ranking_over_every_pair_of_states_test() ->
    States = [{Gw, Source, Metric, Stamp}
              || {Gw, Source} <- [{none, connected}, {none, dhcp}, {?GW1, dhcp}, {?GW1, manual}],
                 Metric <- [0, 1], Stamp <- [1, 2]],
    Pairs = [{A, B} || A <- States, B <- States, element(4, A) =/= element(4, B),
                       {element(2, A), element(2, B)} =/= {manual, manual}],
    [ranked(A, B) || {A, B} <- Pairs],
    ok.

ranked({GwA, SourceA, MetricA, StampA} = A, {GwB, SourceB, MetricB, StampB} = B) ->
    RowA = default(wlan0, GwA, SourceA, MetricA),
    RowB = default(genet0, GwB, SourceB, MetricB),
    Want = case first(A, B) of
               a -> RowA;
               b -> RowB
           end,
    Puts = [{RowA, StampA}, {RowB, StampB}],
    [?assertEqual({{A, B}, {ok, Want}},
                  {{A, B}, erx_net_route:lookup(?DST, lists:foldl(fun({Row, Stamp}, T) ->
                                                                         erx_net_route:put(Row, Stamp, T)
                                                                 end, erx_net_route:new(), Order))})
     || Order <- [Puts, lists:reverse(Puts)]].

%% The rule, stated as its four questions in turn.
first({_, connected, _, _}, {_, SourceB, _, _}) when SourceB =/= connected -> a;
first({_, SourceA, _, _}, {_, connected, _, _}) when SourceA =/= connected -> b;
first({_, manual, _, _}, {_, SourceB, _, _}) when SourceB =/= manual -> a;
first({_, SourceA, _, _}, {_, manual, _, _}) when SourceA =/= manual -> b;
first({_, _, MetricA, _}, {_, _, MetricB, _}) when MetricA < MetricB -> a;
first({_, _, MetricA, _}, {_, _, MetricB, _}) when MetricA > MetricB -> b;
first({_, _, _, StampA}, {_, _, _, StampB}) when StampA < StampB -> a;
first(_, _) -> b.

default(If, Gw, Source, Metric) ->
    #{prefix => <<0:32>>, plen => 0, ifname => If, gateway => Gw, metric => Metric,
      source => Source}.

%% A manual row and a learnt one of the same prefix on one interface are two rows, and a
%% second manual row of the prefix replaces the first whichever interface wrote it.
manual_and_learnt_rows_of_one_prefix_are_two_rows_test() ->
    Leased = default(wlan0, ?GW1, dhcp, 0),
    Manual = default(wlan0, <<10, 0, 0, 2>>, manual, 0),
    T1 = erx_net_route:put(Manual, 2, erx_net_route:put(Leased, 1, erx_net_route:new())),
    ?assertEqual(2, length(erx_net_route:rows(T1))),
    ?assertEqual({ok, Manual}, erx_net_route:lookup(?DST, T1)),
    T2 = erx_net_route:delete({<<0:32>>, 0}, T1),
    ?assertEqual({ok, Leased}, erx_net_route:lookup(?DST, T2)),
    Other = Manual#{ifname := genet0},
    ?assertEqual([Leased, Other],
                 lists:sort(erx_net_route:rows(erx_net_route:put(Other, 3, T1)))).

%% The row of exactly a prefix that the lookup ranks first, or the one through a gateway;
%% never a longer match.
exact_takes_only_that_prefix_test() ->
    Leased = default(genet0, ?GW1, dhcp, 0),
    Manual = default(wlan0, <<192, 168, 9, 1>>, manual, 0),
    Host = (default(wlan0, <<192, 168, 9, 1>>, manual, 0))#{prefix := ?DST, plen := 32},
    T = erx_net_route:put(Host, 3, erx_net_route:put(Manual, 2,
                                                       erx_net_route:put(Leased, 1, erx_net_route:new()))),
    ?assertEqual({ok, Manual}, erx_net_route:exact(<<0:32>>, 0, any, T)),
    ?assertEqual({ok, Leased}, erx_net_route:exact(<<0:32>>, 0, ?GW1, T)),
    ?assertEqual(none, erx_net_route:exact(<<0:32>>, 0, <<10, 9, 9, 9>>, T)),
    ?assertEqual({ok, Host}, erx_net_route:exact(?DST, 32, any, T)),
    ?assertEqual(none, erx_net_route:exact(<<8, 8, 0, 0>>, 16, any, T)).

generation_moves_only_on_change_test() ->
    Row = #{prefix => <<10, 0, 0, 0>>, plen => 8, ifname => eth0, gateway => none, metric => 0,
            source => static},
    T1 = erx_net_route:put(Row, 1, erx_net_route:new()),
    ?assertEqual(1, erx_net_route:generation(T1)),
    %% The same row written with host bits set is the same row.
    T2 = erx_net_route:put(Row#{prefix := <<10, 1, 2, 3>>}, 1, T1),
    ?assertEqual(1, erx_net_route:generation(T2)),
    T3 = erx_net_route:put(Row#{metric := 5}, 1, T2),
    ?assertEqual(2, erx_net_route:generation(T3)),
    T4 = erx_net_route:delete_interface(eth0, T3),
    ?assertEqual(3, erx_net_route:generation(T4)),
    ?assertEqual(none, erx_net_route:lookup(<<10, 0, 0, 1>>, T4)),
    ?assertEqual(T4, erx_net_route:delete({<<10, 0, 0, 0>>, 8, eth0}, T4)).

bad_rows_refused_test() ->
    Row = #{prefix => <<10, 0, 0, 0>>, plen => 8, ifname => eth0, gateway => none, metric => 0,
            source => static},
    ?assertError(badarg, erx_net_route:put(Row#{plen := 33}, 1, erx_net_route:new())),
    ?assertError(badarg, erx_net_route:put(Row#{prefix := <<1, 2, 3>>}, 1, erx_net_route:new())),
    ?assertError(badarg, erx_net_route:put(Row#{gateway := <<0:128>>}, 1, erx_net_route:new())).

%% --- erx_net_addr -----------------------------------------------------------

scope_test() ->
    ?assertEqual(2, erx_net_addr:scope(<<16#fe80:16, 0:96, 1:16>>)),
    ?assertEqual(2, erx_net_addr:scope(<<1:128>>)),
    ?assertEqual(5, erx_net_addr:scope(<<16#fec0:16, 0:112>>)),
    ?assertEqual(14, erx_net_addr:scope(<<16#2001:16, 16#db8:16, 0:96>>)),
    ?assertEqual(2, erx_net_addr:scope(<<16#ff02:16, 0:112>>)),
    ?assertEqual(14, erx_net_addr:scope(<<16#ff0f:16, 0:112>>)),
    ?assertEqual(5, erx_net_addr:scope(<<16#ff05:16, 0:112>>)),
    ?assert(erx_net_addr:is_link_local(<<16#febf:16, 0:112>>)),
    ?assertNot(erx_net_addr:is_link_local(<<16#fec0:16, 0:112>>)).

broadcast_and_on_link_test() ->
    Row = #{addr => <<192, 168, 1, 10>>, plen => 24, ifname => eth0, flags => [],
            broadcast => <<192, 168, 1, 255>>},
    ?assert(erx_net_addr:is_broadcast(<<192, 168, 1, 255>>, eth0, [Row])),
    ?assertNot(erx_net_addr:is_broadcast(<<192, 168, 1, 255>>, eth1, [Row])),
    ?assert(erx_net_addr:is_broadcast(<<255, 255, 255, 255>>, eth1, [])),
    ?assertNot(erx_net_addr:is_broadcast(<<192, 168, 1, 255>>, eth0, [Row#{plen := 32}])),
    ?assert(erx_net_addr:is_on_link(<<192, 168, 1, 77>>, [Row])),
    ?assertNot(erx_net_addr:is_on_link(<<192, 168, 2, 77>>, [Row])),
    ?assertNot(erx_net_addr:is_on_link(<<127, 0, 0, 1>>, [Row])),
    ?assert(erx_net_addr:is_on_link(<<16#fe80:16, 0:112>>, [])),
    ?assert(erx_net_addr:is_local(<<192, 168, 1, 10>>, [Row])).

matchlen_test() ->
    ?assertEqual(128, erx_net_addr:matchlen(<<5:128>>, <<5:128>>)),
    ?assertEqual(0, erx_net_addr:matchlen(<<1:1, 0:127>>, <<0:128>>)),
    ?assertEqual(126, erx_net_addr:matchlen(<<1:128>>, <<2:128>>)).

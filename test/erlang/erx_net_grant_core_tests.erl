%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% The grant's sockets and their buffer reservations (erx_net_grant_core;
%% docs/design-network-stack.md, "Sockets act for one domain", the `sockets` and `buffers`
%% limits of "The grant").
-module(erx_net_grant_core_tests).

-include_lib("eunit/include/eunit.hrl").

%% A socket opens with both buffers reserved, within the limit; the limit is inclusive.
open_within_the_limit_test() ->
    B0 = new(#{buffers => 1000}),
    ?assertEqual(1000, erx_net_grant_core:room(B0)),
    {ok, B1} = erx_net_grant_core:open(a, make_ref(), #{snd => 300, rcv => 400, heap => 0}, B0),
    ?assertEqual(300, erx_net_grant_core:room(B1)),
    ?assertEqual({error, enobufs},
                 erx_net_grant_core:open(b, make_ref(), #{snd => 200, rcv => 101, heap => 0}, B1)),
    {ok, B2} = erx_net_grant_core:open(b, make_ref(), #{snd => 200, rcv => 100, heap => 0}, B1),
    ?assertEqual(0, erx_net_grant_core:room(B2)).

%% Growing a buffer charges only the difference, and a refusal changes nothing; shrinking
%% always fits and gives the difference back.
reserve_charges_the_difference_test() ->
    T = make_ref(),
    {ok, B0} = erx_net_grant_core:open(a, T, #{snd => 300, rcv => 400, heap => 0},
                                       new(#{buffers => 1000})),
    {ok, B1} = erx_net_grant_core:reserve(a, T, snd, 600, B0),
    ?assertEqual(0, erx_net_grant_core:room(B1)),
    ?assertEqual({error, enobufs}, erx_net_grant_core:reserve(a, T, rcv, 401, B1)),
    {ok, B2} = erx_net_grant_core:reserve(a, T, rcv, 100, B1),
    ?assertEqual(300, erx_net_grant_core:room(B2)).

%% Only the token a socket opened with reserves or releases for it: another token, or a
%% socket the grant did not open, changes nothing and is refused with badarg, as is a second
%% open of a socket already open.
only_the_socket_token_acts_test() ->
    T = make_ref(),
    B0 = new(#{buffers => 1000}),
    ?assertEqual({error, badarg}, erx_net_grant_core:reserve(a, T, snd, 1, B0)),
    {ok, B1} = erx_net_grant_core:open(a, T, #{snd => 300, rcv => 400, heap => 0}, B0),
    ?assertEqual({error, badarg}, erx_net_grant_core:open(a, T, #{snd => 1, rcv => 1, heap => 0}, B1)),
    ?assertEqual({error, badarg}, erx_net_grant_core:reserve(a, make_ref(), snd, 0, B1)),
    ?assertEqual({error, badarg}, erx_net_grant_core:reserve(b, T, snd, 0, B1)),
    ?assertEqual({error, badarg}, erx_net_grant_core:release(a, make_ref(), B1)),
    ?assertEqual({error, badarg}, erx_net_grant_core:release(b, T, B1)),
    ?assertEqual(300, erx_net_grant_core:room(B1)).

%% A socket that gives its buffers back frees both and its place among the grant's sockets,
%% as a connection in TIME-WAIT whose socket process is gone is none of them: the grant
%% forgets it, so its token reserves nothing more and its later exit frees no bytes. The
%% exit of an open socket frees what it holds, and that of a socket never opened nothing.
release_and_exit_free_both_buffers_test() ->
    T = make_ref(),
    {ok, B0} = erx_net_grant_core:open(a, T, #{snd => 300, rcv => 400, heap => 0},
                                       new(#{buffers => 1000, sockets => 1})),
    {ok, B1} = erx_net_grant_core:release(a, T, B0),
    ?assertEqual(1000, erx_net_grant_core:room(B1)),
    ?assertEqual({error, badarg}, erx_net_grant_core:reserve(a, T, snd, 100, B1)),
    ?assertEqual({error, badarg}, erx_net_grant_core:release(a, T, B1)),
    ?assertEqual(1000, erx_net_grant_core:room(erx_net_grant_core:exited(a, B1))),
    {ok, B2} = erx_net_grant_core:open(b, make_ref(), #{snd => 300, rcv => 400, heap => 0}, B1),
    B3 = erx_net_grant_core:exited(b, B2),
    ?assertEqual(1000, erx_net_grant_core:room(B3)),
    ?assertEqual(B3, erx_net_grant_core:exited(c, B3)),
    ?assertMatch({ok, _}, erx_net_grant_core:open(c, make_ref(), #{snd => 0, rcv => 0, heap => 0}, B3)).

%% The `time_wait` limit counts the connections released into TIME-WAIT until their exit,
%% and is inclusive. Past it a release is refused and changes nothing: the connection stays
%% one of the grant's sockets, holding its buffers, until its exit. A malformed limit
%% refuses the grant.
time_wait_within_its_limit_test() ->
    Sizes = #{snd => 100, rcv => 100, heap => 0},
    {Ta, Tb} = {make_ref(), make_ref()},
    {ok, B0} = erx_net_grant_core:open(a, Ta, Sizes, new(#{buffers => 1000, time_wait => 1})),
    {ok, B1} = erx_net_grant_core:open(b, Tb, Sizes, B0),
    {ok, B2} = erx_net_grant_core:release(a, Ta, B1),
    ?assertEqual({error, time_wait}, erx_net_grant_core:release(b, Tb, B2)),
    ?assertEqual(800, erx_net_grant_core:room(B2)),
    ?assertMatch({ok, _}, erx_net_grant_core:reserve(b, Tb, snd, 200, B2)),
    {ok, B3} = erx_net_grant_core:release(b, Tb, erx_net_grant_core:exited(a, B2)),
    ?assertEqual(1000, erx_net_grant_core:room(B3)),
    ?assertEqual({error, badarg}, erx_net_grant_core:new(#{time_wait => -1})),
    ?assertEqual({error, badarg}, erx_net_grant_core:new(#{time_wait => many})).

%% A pid in TIME-WAIT that is opened again, as a local adopt opens it, holds a place in both
%% maps; its one exit forgets it from both, so its TIME-WAIT place does not leak.
time_wait_place_freed_after_adopt_test() ->
    Sizes = #{snd => 100, rcv => 100, heap => 0},
    {Ta, Tb} = {make_ref(), make_ref()},
    {ok, B0} = erx_net_grant_core:open(a, Ta, Sizes, new(#{buffers => 1000, time_wait => 1})),
    {ok, B1} = erx_net_grant_core:release(a, Ta, B0),
    {ok, B2} = erx_net_grant_core:open(a, make_ref(), Sizes, B1),
    {ok, B3} = erx_net_grant_core:open(b, Tb, Sizes, erx_net_grant_core:exited(a, B2)),
    ?assertEqual(800, erx_net_grant_core:room(B3)),
    ?assertMatch({ok, _}, erx_net_grant_core:release(b, Tb, B3)).

%% The `sockets` limit counts every open socket, one that holds no buffer too, and is
%% inclusive. Past it an open is refused emfile and records nothing, ahead of a buffer
%% refusal, as a FreeBSD socket's descriptor is allocated before its buffers are reserved.
%% An exit gives the place back.
sockets_limit_test() ->
    None = #{snd => 0, rcv => 0, heap => 0},
    B0 = new(#{sockets => 2, buffers => 100}),
    ?assertEqual(ok, erx_net_grant_core:admits(None, B0)),
    {ok, B1} = erx_net_grant_core:open(a, make_ref(), None, B0),
    ?assertEqual({error, enobufs}, erx_net_grant_core:admits(#{snd => 50, rcv => 51, heap => 0}, B1)),
    {ok, B2} = erx_net_grant_core:open(b, make_ref(), #{snd => 50, rcv => 50, heap => 0}, B1),
    ?assertEqual({error, emfile}, erx_net_grant_core:admits(None, B2)),
    ?assertEqual({error, emfile}, erx_net_grant_core:open(c, make_ref(), None, B2)),
    B3 = erx_net_grant_core:exited(b, B2),
    ?assertEqual({error, emfile}, erx_net_grant_core:open(c, make_ref(), #{snd => 101, rcv => 0, heap => 0},
                                                          new(#{sockets => 0, buffers => 100}))),
    ?assertEqual(ok, erx_net_grant_core:admits(None, B3)),
    {ok, B4} = erx_net_grant_core:open(c, make_ref(), None, B3),
    ?assertEqual({error, emfile}, erx_net_grant_core:admits(None, B4)).

%% The design's defaults: 16 MiB across the grant's sockets, and 1,024 sockets.
default_limit_test() ->
    ?assertEqual(16 * 1024 * 1024, erx_net_grant_core:room(new(#{}))),
    None = #{snd => 0, rcv => 0, heap => 0},
    Open = fun(N, B) -> {ok, B1} = erx_net_grant_core:open(N, make_ref(), None, B), B1 end,
    Full = lists:foldl(Open, new(#{}), lists:seq(1, 1024)),
    ?assertEqual({error, emfile}, erx_net_grant_core:admits(None, Full)).

%% A `sockets` or `buffers` limit that is not a non-negative integer is refused.
malformed_limits_refused_test() ->
    [?assertEqual({error, badarg}, erx_net_grant_core:new(Limits))
     || Limits <- [#{sockets => -1}, #{sockets => x}, #{buffers => 1.5}, #{buffers => -1}]].

%% --- bind_ports/3----------------------------------------------------------------

bind_ports_defaults_test() ->
    ?assertEqual({ok, [{1024, 65535}]}, erx_net_grant_core:bind_ports(tcp_listen, any, #{})),
    ?assertEqual({ok, [{1024, 65535}]}, erx_net_grant_core:bind_ports(udp, {10, 0, 2, 15}, #{})).

bind_ports_listen_narrows_ports_test() ->
    Limits = #{ports => [{22, 22}, {8000, 8999}], listen => [{1, 100}, {8080, 9100}]},
    ?assertEqual({ok, [{22, 22}, {8080, 8999}]}, erx_net_grant_core:bind_ports(tcp_listen, any, Limits)),
    %% A datagram socket's bind is not a listen.
    ?assertEqual({ok, [{22, 22}, {8000, 8999}]}, erx_net_grant_core:bind_ports(udp, any, Limits)),
    ?assertEqual({ok, []}, erx_net_grant_core:bind_ports(tcp_listen, any, Limits#{listen := [{9000, 9100}]})),
    ?assertEqual({error, eacces}, erx_net_grant_core:bind_ports(tcp_listen, any, Limits#{listen := false})),
    ?assertEqual({ok, [{22, 22}, {8000, 8999}]}, erx_net_grant_core:bind_ports(udp, any, Limits#{listen := false})).

bind_ports_addresses_test() ->
    Limits = #{addresses => [{10, 0, 2, 15}]},
    ?assertEqual({ok, [{1024, 65535}]}, erx_net_grant_core:bind_ports(tcp_listen, {10, 0, 2, 15}, Limits)),
    ?assertEqual({error, eacces}, erx_net_grant_core:bind_ports(tcp_listen, {10, 0, 2, 16}, Limits)),
    %% The wildcard would reach addresses the grant was not given.
    ?assertEqual({error, eacces}, erx_net_grant_core:bind_ports(tcp_listen, any, Limits)),
    ?assertEqual({error, eacces}, erx_net_grant_core:bind_ports(udp, any, Limits)).

bind_ports_malformed_limits_fail_closed_test() ->
    ?assertEqual({ok, [{8000, 8001}]},
                 erx_net_grant_core:bind_ports(udp, any, #{ports => [{8000, 8001}, {0, 5}, {9, 3}, {1, 65536}, x]})),
    ?assertEqual({ok, []}, erx_net_grant_core:bind_ports(udp, any, #{ports => [{1, 2} | x]})),
    ?assertEqual({error, eacces}, erx_net_grant_core:bind_ports(tcp_listen, any, #{listen => maybe_not})),
    ?assertEqual({error, eacces}, erx_net_grant_core:bind_ports(udp, {10, 0, 2, 15}, #{addresses => none})),
    ?assertEqual({error, eacces}, erx_net_grant_core:bind_ports(udp, {10, 0, 2, 15}, #{addresses => [{10, 0, 2, 15} | x]})).

%% Growth, what sockets hold beyond the sizes they opened with, takes at most half the
%% `buffers` limit: a reservation past it is refused while room is left, and that room
%% still opens a socket. Growth counts from each socket's opened sizes, so shrinking one
%% buffer and growing it back costs nothing, and a socket's exit takes its growth with it.
growth_takes_at_most_half_test() ->
    T = make_ref(),
    {ok, B0} = erx_net_grant_core:open(a, T, #{snd => 100, rcv => 100, heap => 0}, new(#{buffers => 1000})),
    {ok, B1} = erx_net_grant_core:reserve(a, T, snd, 600, B0),
    ?assertEqual(300, erx_net_grant_core:room(B1)),
    ?assertEqual({error, enobufs}, erx_net_grant_core:reserve(a, T, rcv, 101, B1)),
    {ok, B2} = erx_net_grant_core:open(b, make_ref(), #{snd => 150, rcv => 150, heap => 0}, B1),
    ?assertEqual(0, erx_net_grant_core:room(B2)),
    {ok, B3} = erx_net_grant_core:reserve(a, T, snd, 100, B1),
    {ok, B4} = erx_net_grant_core:reserve(a, T, rcv, 600, B3),
    ?assertEqual({error, enobufs}, erx_net_grant_core:reserve(a, T, snd, 101, B4)),
    {ok, B5} = erx_net_grant_core:open(c, make_ref(), #{snd => 0, rcv => 0, heap => 0}, B4),
    T6 = make_ref(),
    {ok, B6} = erx_net_grant_core:open(d, T6, #{snd => 100, rcv => 100, heap => 0}, erx_net_grant_core:exited(a, B5)),
    {ok, _} = erx_net_grant_core:reserve(d, T6, rcv, 600, B6).

%% Over random opens, reservations, releases and exits: the total stays within the limit,
%% the growth within half of it, and an open that fits beside what the sockets opened with
%% in the half kept for opens is never refused for its buffers.
grant_property_test_() ->
    {timeout, 60, fun() -> [grant_property(Seed) || Seed <- lists:seq(1, 300)] end}.

grant_property(Seed) ->
    _ = rand:seed(exsss, {Seed, 16#51, 16#e7}),
    Limit = lists:nth(rand:uniform(4), [0, 1, 999, 16384]),
    grant_steps(400, Limit, new(#{buffers => Limit, sockets => 64}), #{}, Seed).

%% Model: each open socket's token, current sizes and opened sum, as the case saw them
%% granted.
grant_steps(0, _, _, _, _) ->
    ok;
grant_steps(N, Limit, S0, Model, Seed) ->
    Size = fun() -> rand:uniform(Limit div 4 + 2) - 1 end,
    Socket = rand:uniform(80),
    {S, Model1} =
        case {rand:uniform(10), Model} of
            {R, #{Socket := {Token, Sizes, Opened}}} when R =< 6 ->
                Kind = lists:nth(rand:uniform(2), [snd, rcv]),
                Bytes = Size(),
                case erx_net_grant_core:reserve(Socket, Token, Kind, Bytes, S0) of
                    {ok, S1} -> {S1, Model#{Socket := {Token, Sizes#{Kind := Bytes}, Opened}}};
                    {error, enobufs} ->
                        %% Refused only past the limit or past half of it in growth.
                        After = Model#{Socket := {Token, Sizes#{Kind := Bytes}, Opened}},
                        ?assertEqual({Seed, true}, {Seed, held(After) > Limit
                                                              orelse growth(After) > Limit div 2}),
                        {S0, Model}
                end;
            {R, #{Socket := _}} when R =< 8 ->
                {erx_net_grant_core:exited(Socket, S0), maps:remove(Socket, Model)};
            {_, #{Socket := {Token, _, _}}} ->
                {ok, S1} = erx_net_grant_core:release(Socket, Token, S0),
                {S1, maps:remove(Socket, Model)};
            {_, _} ->
                Sizes = #{snd => Size(), rcv => Size(), heap => Size()},
                Token = make_ref(),
                New = lists:sum(maps:values(Sizes)),
                Opened = lists:sum([O || {_, _, O} <- maps:values(Model)]),
                case erx_net_grant_core:open(Socket, Token, Sizes, S0) of
                    {ok, S1} ->
                        {S1, Model#{Socket => {Token, Sizes, New}}};
                    {error, emfile} ->
                        ?assertEqual({Seed, 64}, {Seed, map_size(Model)}),
                        {S0, Model};
                    {error, enobufs} ->
                        ?assert({Seed, Opened + New} > {Seed, Limit - Limit div 2}),
                        {S0, Model}
                end
        end,
    Total = held(Model1),
    Growth = growth(Model1),
    ?assertEqual({Seed, Limit - Total}, {Seed, erx_net_grant_core:room(S)}),
    ?assert({Seed, Total} =< {Seed, Limit}),
    ?assert({Seed, Growth} =< {Seed, Limit div 2}),
    grant_steps(N - 1, Limit, S, Model1, Seed).

%% The model's bytes held, and its growth past each socket's opened sizes (0 below them).
held(Model) -> lists:sum([lists:sum(maps:values(Sizes)) || {_, Sizes, _} <- maps:values(Model)]).
growth(Model) -> lists:sum([max(0, lists:sum(maps:values(Sizes)) - O) || {_, Sizes, O} <- maps:values(Model)]).

%% A core of Limits, which the case knows are well formed.
new(Limits) ->
    {ok, Sockets} = erx_net_grant_core:new(Limits),
    Sockets.

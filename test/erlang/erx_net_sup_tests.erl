%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% EUnit cases of the stack's tree and its failure policy (docs/design-network-stack.md,
%% "The process tree"): the end of any child of erx_net_sup ends the stack, which restarts
%% none; a link's end stays under erx_net_interfaces, which starts the link again, and a
%% minted grant outlives it; network_ctl's controlled object, erx_net_erxos's units
%% map acted on through erx_driver_ctl, is a link that a stop leaves stopped and a start
%% builds again, with the grant intact; and a configured lo0 runs over erx_net_loop and
%% gives nothing but its addresses ("Loopback").
%%
%% This module is also the stack's runtime in these cases: it starts a grant for any
%% grantee, which erx_net_local refuses, so that a minted grant exists outside erXos, and
%% takes its own children from erx_net_local. It is the export table's stand-in too, and
%% a minted grant's connection is a port of the test's own (mint/0).
-module(erx_net_sup_tests).

-include_lib("eunit/include/eunit.hrl").

-behaviour(erx_net_runtime).

-export([serve/1, start_grant/2, children/1, export/3]).

-define(FAR, erx_net_sup_tests_far).
-define(GRANTEE, 7).
-define(LINK, genet0).
-define(MAC, <<2, 0, 0, 0, 0, 1>>).

-doc false.
serve(_MaxRequest) ->
    ok.

-doc false.
start_grant(Grantee, Limits) ->
    erx_net_grant:start_link(Grantee, Limits).

%% Keeps the interfaces it was given, which the configured-lo0 case reads.
-doc false.
children(Interfaces) ->
    persistent_term:put({?MODULE, children}, Interfaces),
    erx_net_local:children(Interfaces).

-doc false.
export(_Grant, [send], ?GRANTEE) ->
    ok.

%% --- Cases ------------------------------------------------------------------------------

stack_test_() ->
    {foreach, fun start_stack/0, fun stop_stack/1,
     [fun(Stack) -> {"the end of " ++ atom_to_list(Name) ++ " ends the stack",
                     ?_test(top_child_end_ends_the_stack(Stack, Name))} end
      || Name <- [erx_net_tables, erx_net_grants, erx_net_interfaces, erx_net_grant]] ++
     [fun(Stack) -> {"a link's end keeps the grants", ?_test(link_end_keeps_grants(Stack))} end,
      fun(Stack) -> {"network_ctl restarts the link", ?_test(control_restart_keeps_grants(Stack))} end,
      fun(Stack) -> {"network_ctl stops and starts the link", ?_test(control_stop_then_start(Stack))} end]}.

%% network_ctl's unit `net` is a link only while the stack has one interface: with none or
%% two, a request for `net` is refused, never answered for one link while another runs on.
units_need_one_interface_test() ->
    [One] = interfaces(),
    Two = [One, One#{name := genet1}],
    [?assertEqual({refuse, badarg, Units}, erx_driver_ctl:admit({stop, net}, from, Units))
     || Units <- [units_of([]), units_of(Two)]].

%% A configured lo0 may give only a static ip4 and ingress, as FreeBSD's ifconfig_lo0 only
%% sets lo0's addresses: one configured for DHCP, with a gateway or with a transport of its
%% own is refused with the key it gave, before any process of the stack starts.
configured_lo0_refused_test_() ->
    Static = #{addr => <<127, 0, 0, 1>>, plen => 8},
    [{Title, ?_test(lo0_refused(Key, Lo0))}
     || {Title, Key, Lo0} <- [{"a DHCP lo0 is refused", ip4, #{name => lo0, ip4 => dhcp}},
                              {"an lo0 with a gateway is refused", ip4,
                               #{name => lo0, ip4 => Static#{gateway => <<127, 0, 0, 2>>}}},
                              {"an lo0 with a transport is refused", transport,
                               #{name => lo0, ip4 => Static,
                                 transport => {erx_net_pipe, #{far => {process, ?FAR},
                                                               lladdr => ?MAC}}}}]].

lo0_refused(Key, Lo0) ->
    wait_gone(erx_net_tables),
    Answer = start_unlinked(#{interfaces => [Lo0 | interfaces()], runtime => ?MODULE}),
    %% A stack that started is stopped, so that it fails this case alone.
    [try proc_lib:stop(Stack, shutdown, infinity) catch exit:noproc -> ok end
     || {ok, Stack} <- [Answer]],
    ?assertEqual({error, {lo0, Key}}, Answer),
    ?assertEqual(undefined, whereis(erx_net_tables)).

%% erx_net_sup:start_link/1 with the case's exits trapped until a stack that started is
%% unlinked, so that a stack that fails to start, or ends, fails the case with its answer
%% rather than ending the case's process.
start_unlinked(Config) ->
    Trap = process_flag(trap_exit, true),
    try
        case erx_net_sup:start_link(Config) of
            {ok, Stack} = Started -> unlink(Stack), Started;
            Refused -> Refused
        end
    after
        process_flag(trap_exit, Trap)
    end.

%% A configured lo0 with an address of its own runs over erx_net_loop beside the stack's
%% other interface, with no transport named, and is no interface of the runtime's: its
%% children are given the other interface alone, as erx_net_erxos's units need.
configured_lo0_test_() ->
    Lo0 = #{name => lo0, ip4 => #{addr => <<127, 0, 0, 2>>, plen => 8}},
    {setup, fun() -> start_stack([Lo0 | interfaces()]) end, fun stop_stack/1,
     [{"a configured lo0 runs over the loop", fun configured_lo0_runs_over_the_loop/0}]}.

configured_lo0_runs_over_the_loop() ->
    ?assertEqual(interfaces(), persistent_term:get({?MODULE, children})),
    #{lladdr := none, mtu := 16384, addrs := Addrs} = until(fun lo0_status/0),
    ?assert(lists:any(fun(#{addr := Addr}) -> Addr =:= {127, 0, 0, 2} end, Addrs)).

%% lo0's answer in erx_net:interfaces/0 once both of the stack's interfaces answer, else
%% false.
lo0_status() ->
    case erx_net:interfaces() of
        {ok, [_, _] = Both} -> hd([If || #{name := lo0} = If <- Both]);
        _ -> false
    end.

%% Killing the registered child Name of erx_net_sup ends the stack once, with nothing
%% restarted: a top-level restart would leave the minted grants dead or name a mint after
%% the ready report.
top_child_end_ends_the_stack({Stack, _Far}, Name) ->
    Ref = monitor(process, Stack),
    exit(whereis(Name), kill),
    receive
        {'DOWN', Ref, process, Stack, Reason} -> ?assertEqual(shutdown, Reason)
    after 5000 ->
        error({stack_outlived, Name})
    end,
    ?assertEqual(undefined, whereis(Name)).

%% A link supervisor's end is erx_net_interfaces' to restart: a new link comes up under the
%% same supervisor, and the stack and a minted grant are untouched.
link_end_keeps_grants({Stack, _Far}) ->
    {ok, Grant} = mint(),
    Interfaces = whereis(erx_net_interfaces),
    Link = link_sup(),
    exit(Link, kill),
    New = until(fun() -> another_link(Link) end),
    ?assertNotEqual(Link, New),
    ?assertEqual(Interfaces, whereis(erx_net_interfaces)),
    ?assert(is_process_alive(Grant)),
    ?assert(is_process_alive(Stack)).

%% erx_driver_ctl's restart of the unit `net`, through the units map erXos's runtime gives
%% network_ctl, rebuilds the link, its driver included, and leaves the grant.
control_restart_keeps_grants({Stack, _Far}) ->
    Units = erxos_units(),
    {ok, Grant} = mint(),
    Link = link_sup(),
    {ok, Driver} = erx_net_tables:driver(?LINK),
    ?assertEqual({reply, ok, Units}, erx_driver_ctl:admit({restart, net}, from, Units)),
    New = link_sup(),
    ?assert(is_pid(New)),
    ?assertNotEqual(Link, New),
    NewDriver = until(fun() -> case erx_net_tables:driver(?LINK) of
                                   {ok, Driver} -> false;
                                   {ok, Other} -> Other;
                                   none -> false
                               end end),
    ?assertNotEqual(Driver, NewDriver),
    ?assert(is_process_alive(Grant)),
    ?assert(is_process_alive(Stack)).

%% A stop leaves the link stopped, its driver gone; a start builds it again, and a second
%% start answers running. Neither touches the grant.
control_stop_then_start({Stack, _Far}) ->
    Units = erxos_units(),
    {ok, Grant} = mint(),
    {ok, Driver} = erx_net_tables:driver(?LINK),
    ?assertEqual({reply, ok, Units}, erx_driver_ctl:admit({stop, net}, from, Units)),
    ?assertEqual(undefined, link_sup()),
    ?assertNot(is_process_alive(Driver)),
    ?assertEqual({reply, ok, Units}, erx_driver_ctl:admit({start, net}, from, Units)),
    ?assert(is_pid(link_sup())),
    until(fun() -> case erx_net_tables:driver(?LINK) of
                       {ok, New} -> New =/= Driver andalso is_process_alive(New);
                       none -> false
                   end end),
    ?assertEqual({reply, {error, running}, Units}, erx_driver_ctl:admit({start, net}, from, Units)),
    ?assert(is_process_alive(Grant)),
    ?assert(is_process_alive(Stack)).

%% A grant of ?GRANTEE, minted as erx_net_erxos's mint does, over a stand-in of
%% the connection to the grantee: a port the case owns, which outlives the case's checks.
mint() ->
    erx_net:mint_grant(?GRANTEE, open_port({spawn, "cat"}, [binary]), #{}, ?MODULE).

%% --- The stack and its far end ----------------------------------------------------------

%% The stack over one pipe interface, ?LINK, whose far end drops every frame. The name is
%% not erx_virtio_net's vtnet0, so a units map that names the link by anything but the
%% interface's own name fails the control cases.
start_stack() ->
    start_stack(interfaces()).

%% The stack over Interfaces, whose pipes reach the far end that drops every frame.
start_stack(Interfaces) ->
    wait_gone(erx_net_tables),
    Test = self(),
    Far = spawn(fun() -> true = register(?FAR, self()), Test ! {far, self()}, drop() end),
    receive {far, Far} -> ok end,
    {ok, Stack} = erx_net_sup:start_link(#{interfaces => Interfaces, runtime => ?MODULE}),
    unlink(Stack),
    {Stack, Far}.

%% Stops the stack, which a case may have ended already, then its far end.
stop_stack({Stack, Far}) ->
    try proc_lib:stop(Stack, shutdown, infinity) catch exit:noproc -> ok end,
    wait_gone(erx_net_tables),
    exit(Far, kill),
    wait_gone(?FAR).

drop() ->
    receive _ -> drop() end.

%% The stack's one interface.
interfaces() ->
    [#{name => ?LINK, ip4 => #{addr => <<10, 0, 2, 15>>, plen => 24, gateway => <<10, 0, 2, 2>>},
       transport => {erx_net_pipe, #{far => {process, ?FAR}, lladdr => ?MAC}}}].

%% The units map of network_ctl in erXos's runtime, read from its children for the stack's
%% interfaces, the mints of net and network_ctl; the host test's seeded faults edit this map.
erxos_units() ->
    units_of(interfaces()).

units_of(Interfaces) ->
    %% A domain that declares no lent interface, so the runtime starts no ether mint.
    persistent_term:put(erx_serves, []),
    try
        {network_ctl, {erx_driver_ctl, start_mint, [network_ctl, Units]}} =
            lists:keyfind(network_ctl, 1, erx_net_erxos:children(Interfaces)),
        Units
    after
        persistent_term:erase(erx_serves)
    end.

%% The interface's link supervisor, or undefined while it is stopped; the lo0 the stack
%% starts beside it is another child.
link_sup() ->
    {?LINK, Link, supervisor, _} = lists:keyfind(?LINK, 1, supervisor:which_children(erx_net_interfaces)),
    Link.

%% The interface's link supervisor once it is a process other than Link, else false.
another_link(Link) ->
    case link_sup() of
        Other when is_pid(Other), Other =/= Link -> Other;
        _StoppedOrSame -> false
    end.

%% Polls Fun until it answers other than false, for at most five seconds.
until(Fun) ->
    until(Fun, 250).

until(_Fun, 0) ->
    error(timed_out);
until(Fun, Tries) ->
    case Fun() of
        false -> timer:sleep(20), until(Fun, Tries - 1);
        Answer -> Answer
    end.

wait_gone(Name) ->
    case whereis(Name) of
        undefined -> ok;
        Pid -> Ref = monitor(process, Pid), receive {'DOWN', Ref, _, _, _} -> ok end
    end.

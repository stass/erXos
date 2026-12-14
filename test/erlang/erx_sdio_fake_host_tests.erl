%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% The stand-in SDIO host of the `virt` test image (erx_sdio_fake_host) keeps the `sdio`
%% interface's protocol: driven through the real attachment proxy and erx_sdio's client
%% side, as the WiFi domain drives the real host, it answers the attach, refuses a list
%% whole, runs CMD52 and CMD53 on the shared card model, reports R5's flags, resets the
%% card at each attach, tells the card interrupt once per rearm, ends a replaced or
%% abandoned attachment and answers a stale reference as stale.

-module(erx_sdio_fake_host_tests).

-include_lib("eunit/include/eunit.hrl").

-define(GRANTEE, 7).
-define(CALL_MS, 2000).

%% A host over Card, and the proxy's attach of the test process as the facet's forward.
attached(Card) ->
    {ok, Host} = erx_sdio_fake_host:start_link(Card, unregistered),
    Proxy = proxy(Host),
    {ok, #{ref := Ref, attachment := Proxy, functions := Functions, ocr := Ocr}} =
        gen_server:call(Proxy, {attach, self()}, ?CALL_MS),
    {Host, Proxy, Ref, Functions, Ocr}.

proxy(Host) ->
    erx_sdio_proxy:start(Host, #{grantee => ?GRANTEE, exports => ?MODULE, max_request => 131072,
                                 in_flight => 2, max_heap_size => 65536, facet => self()}).

%% A run of the grantee's through the proxy, in its envelope.
run(Proxy, Ref, Steps) ->
    Alias = monitor(process, Proxy, [{alias, demonitor}]),
    Proxy ! {erx_origin, ?GRANTEE, {'$gen_call', {self(), [alias | Alias]}, {run, Ref, Steps}}},
    receive
        {[alias | Alias], Reply} -> demonitor(Alias, [flush]), Reply;
        {'DOWN', Alias, process, Proxy, Reason} -> {down, Reason}
    after ?CALL_MS -> timeout
    end.

attach_answers_the_cards_functions_test() ->
    {_Host, _Proxy, _Ref, Functions, Ocr} = attached(#{functions => 2}),
    ?assertEqual({2, 16#300000}, {Functions, Ocr}).

registers_written_read_back_and_kept_across_attaches_test() ->
    {Host, Proxy, Ref, _, _} = attached(#{functions => 2}),
    ?assertEqual({ok, [ok, 16#5A]}, run(Proxy, Ref, [{write, 1, 16#10, 16#5A}, {read, 1, 16#10}])),
    %% A second attach leaves the card as it is, as hosted mode's reset for all does.
    Second = proxy(Host),
    {ok, #{ref := Again}} = gen_server:call(Second, {attach, self()}, ?CALL_MS),
    ?assertEqual({ok, [16#5A]}, run(Second, Again, [{read, 1, 16#10}])).

a_list_is_refused_whole_test() ->
    {_Host, Proxy, Ref, _, _} = attached(#{functions => 1}),
    %% Function 2 is above the card's one function: the write before it does not run.
    ?assertEqual({error, {1, {refused, function}}, []},
                 run(Proxy, Ref, [{write, 1, 16#10, 1}, {read, 2, 0}])),
    ?assertEqual({ok, [0]}, run(Proxy, Ref, [{read, 1, 16#10}])).

extended_reads_and_writes_reach_the_card_test() ->
    {_Host, Proxy, Ref, _, _} = attached(#{functions => 1}),
    ?assertEqual({ok, [ok, <<0, 1, 2, 3, 4, 5, 6, 7>>]},
                 run(Proxy, Ref, [{block_size, 1, 8}, {read, 1, 16#100, 8, incr}])).

r5_flags_are_the_steps_card_error_test() ->
    {_Host, Proxy, Ref, _, _} = attached(#{functions => 1, flags => #{16#20 => 16#0800}}),
    {error, {1, {card, Flags}}, [ok]} = run(Proxy, Ref, [{write, 1, 16#10, 1}, {read, 1, 16#20}]),
    ?assertNotEqual([], Flags).

the_card_interrupt_is_told_once_per_rearm_test() ->
    {_Host, Proxy, Ref, _, _} = attached(#{functions => 1, level => true}),
    ?assertEqual({ok, [ok]}, run(Proxy, Ref, [rearm])),
    ?assertEqual(interrupt, notice(Ref)),
    ?assertEqual(none, notice(Ref)),
    ?assertEqual({ok, [ok]}, run(Proxy, Ref, [rearm])),
    ?assertEqual(interrupt, notice(Ref)).

another_clients_attach_is_busy_test() ->
    {Host, _Proxy, _Ref, _, _} = attached(#{}),
    Other = spawn(fun() -> receive stop -> ok end end),
    ?assertEqual({error, busy}, gen_server:call(Host, {attach, Other}, ?CALL_MS)),
    Other ! stop.

a_replaced_attachment_ends_and_its_reference_is_stale_test() ->
    {Host, Proxy, Ref, _, _} = attached(#{}),
    Watch = monitor(process, Proxy),
    Second = proxy(Host),
    {ok, #{ref := Again}} = gen_server:call(Second, {attach, self()}, ?CALL_MS),
    receive {'DOWN', Watch, process, Proxy, _} -> ok after ?CALL_MS -> error(proxy_lived) end,
    ?assertEqual({error, stale}, gen_server:call(Host, {run, Ref, []}, ?CALL_MS)),
    ?assertEqual({ok, []}, run(Second, Again, [])).

notice(Ref) ->
    receive {erx_sdio, Ref, interrupt} -> interrupt after 100 -> none end.

%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% The `ether` interface's network side (docs/design-wifi.md, "The `ether` interface and
%% `wlan0`", "Verification"): the offer's check and the message decoder (erx_ether), the
%% transport erx_net_ether under a driver, and the facet starting the link under a stack.
%% The test process plays the lending domain, sending in the envelope `{erx_origin, D, Msg}`
%% that the lender's messages arrive in, and, for the driver's cases, the interface.
-module(erx_ether_tests).

-include_lib("eunit/include/eunit.hrl").
-include("generated/erx_abi.hrl").

-behaviour(erx_net_runtime).
-export([serve/1, start_grant/2, children/1]).
-export([export/3, owner/1]).

-define(LENDER, 7).
-define(MAC, <<16#02, 0, 0, 0, 0, 16#01>>).
%% The wlan0 facet row's heap limit in words (config/manifest/raspi4b-development.txt).
-define(HEAP, 131072).
%% The offer every case starts from: a unicast address, the largest MTU, a credit of 2.
offer() -> #{lladdr => ?MAC, mtu => 1500, credit => 2}.

%% The stack's runtime in these cases: no grants, no children of its own.
serve(_MaxRequest) -> ok.
start_grant(_Grantee, _Limits) -> {error, enotsup}.
children(_Interfaces) -> [].

%% The started facet's exports module: every local caller is the lender's domain's.
export(_Pid, _Rights, _Peer) -> ok.
owner(_PidOrAlias) -> ?LENDER.

%% --- The offer's check -------------------------------------------------------------

offer_admits_exactly_the_interfaces_ranges_test() ->
    ?assertEqual({ok, offer()}, erx_ether:offered(offer())),
    ?assertMatch({ok, _}, erx_ether:offered((offer())#{mtu := 1280, credit := 256})),
    ?assertMatch({ok, _}, erx_ether:offered((offer())#{mtu := 1500, credit := 1})),
    Refused = [(offer())#{lladdr := <<16#03, 0, 0, 0, 0, 1>>},     % a group address
               (offer())#{lladdr := <<255, 255, 255, 255, 255, 255>>},
               (offer())#{lladdr := <<2, 0, 0, 0, 1>>}, (offer())#{lladdr := <<0:48>>},
               (offer())#{mtu := 1279}, (offer())#{mtu := 1501}, (offer())#{mtu := 1500.0},
               (offer())#{credit := 0}, (offer())#{credit := 257},
               (offer())#{extra => 1}, maps:remove(credit, offer()), [], {offer, offer()}],
    [?assertEqual({Offer, error}, {Offer, erx_ether:offered(Offer)}) || Offer <- Refused].

%% --- The decoder -------------------------------------------------------------------

decode_reads_each_message_of_the_link_test() ->
    Ref = make_ref(),
    Long = binary:copy(<<0>>, 1515),
    ?assertEqual({frames, [<<1>>, binary:copy(<<0>>, 1514)], [too_long, malformed]},
                 erx_ether_message:decode({erx_ether, Ref, frames, [<<1>>, Long, x, binary:copy(<<0>>, 1514)]}, Ref, 1500, lender)),
    ?assertEqual({frames, [], []}, erx_ether_message:decode({erx_ether, Ref, frames, []}, Ref, 1500, lender)),
    ?assertMatch({frames, _, []}, erx_ether_message:decode({erx_ether, Ref, frames, lists:duplicate(256, <<1>>)}, Ref, 1500, lender)),
    ?assertEqual({drop, malformed}, erx_ether_message:decode({erx_ether, Ref, frames, lists:duplicate(257, <<1>>)}, Ref, 1500, lender)),
    ?assertEqual({drop, malformed}, erx_ether_message:decode({erx_ether, Ref, frames, [<<1>> | <<2>>]}, Ref, 1500, lender)),
    ?assertEqual({credit, 1}, erx_ether_message:decode({erx_ether, Ref, credit, 1}, Ref, 1500, lender)),
    ?assertEqual({credit, 256}, erx_ether_message:decode({erx_ether, Ref, credit, 256}, Ref, 1500, lender)),
    [?assertEqual({drop, malformed}, erx_ether_message:decode({erx_ether, Ref, credit, N}, Ref, 1500, lender)) || N <- [0, 257, -1, a]],
    ?assertEqual({link, up}, erx_ether_message:decode({erx_ether, Ref, link, up}, Ref, 1500, lender)),
    ?assertEqual({link, down}, erx_ether_message:decode({erx_ether, Ref, link, down}, Ref, 1500, lender)),
    ?assertEqual({drop, malformed}, erx_ether_message:decode({erx_ether, Ref, link, sideways}, Ref, 1500, lender)),
    ?assertEqual({drop, stale}, erx_ether_message:decode({erx_ether, make_ref(), frames, [<<1>>]}, Ref, 1500, lender)),
    ?assertEqual({drop, stale}, erx_ether_message:decode({erx_ether, make_ref(), link, up}, Ref, 1500, lender)),
    [?assertEqual({drop, malformed}, erx_ether_message:decode(M, Ref, 1500, lender))
     || M <- [{erx_ether, Ref, other, 1}, {erx_ether, Ref, frames}, {other, Ref, link, up}, ok, <<>>,
              {erx_ether, make_ref(), other, 1}]].

%% The driver's messages read by the same decoder: no `link` from the driver, so one of the
%% link is malformed and one under another reference too, as the lender reads them.
decode_reads_the_drivers_messages_as_the_lender_does_test() ->
    Ref = make_ref(),
    ?assertEqual({frames, [<<1>>], [too_long]}, erx_ether_message:decode({erx_ether, Ref, frames, [<<1>>, binary:copy(<<0>>, 1515)]}, Ref, 1500, driver)),
    ?assertEqual({credit, 3}, erx_ether_message:decode({erx_ether, Ref, credit, 3}, Ref, 1500, driver)),
    ?assertEqual({drop, malformed}, erx_ether_message:decode({erx_ether, Ref, link, up}, Ref, 1500, driver)),
    ?assertEqual({drop, malformed}, erx_ether_message:decode({erx_ether, make_ref(), link, up}, Ref, 1500, driver)),
    ?assertEqual({drop, stale}, erx_ether_message:decode({erx_ether, make_ref(), credit, 1}, Ref, 1500, driver)),
    ?assertEqual({drop, stale}, erx_ether_message:decode({erx_ether, make_ref(), frames, []}, none, 1500, driver)),
    ?assertEqual({drop, malformed}, erx_ether_message:decode({erx_ether, none, frames, []}, none, 1500, driver)).

%% --- The transport: what the link's messages do ------------------------------------

%% The transport's init in the case's process, the case its lender and its facet, under a
%% heap limit the case never reaches.
transport(Credit) ->
    Ref = make_ref(),
    {ok, Info, T} = erx_net_ether:init((offer())#{credit := Credit, medium => self(), lender => ?LENDER,
                                               exports => erx_dist, ref => Ref, facet => self(),
                                               max_heap_size => 1 bsl 24}),
    {Info, Ref, T}.

lent(Ref, What, Value) -> {erx_origin, ?LENDER, {erx_ether, Ref, What, Value}}.

transport_is_down_until_the_lenders_first_link_message_test() ->
    {Info, Ref, T0} = transport(2),
    ?assertEqual(#{link => ethernet, lladdr => ?MAC, mtu => 1500, state => down, tx_limit => 2,
                   finish => none}, Info),
    {[{link, up}], T1} = erx_net_ether:event(lent(Ref, link, up), T0),
    {[{link, down}], _} = erx_net_ether:event(lent(Ref, link, down), T1).

transport_drops_a_message_of_another_link_or_domain_test() ->
    {_Info, Ref, T} = transport(2),
    ?assertMatch({[{dropped, stale}], _}, erx_net_ether:event(lent(make_ref(), frames, [<<1>>]), T)),
    ?assertMatch({[{dropped, stranger}], _},
                 erx_net_ether:event({erx_origin, ?LENDER + 1, {erx_ether, Ref, frames, [<<1>>]}}, T)),
    ?assertMatch({[{dropped, malformed}], _}, erx_net_ether:event(lent(Ref, frames, x), T)),
    ?assertMatch({[], _}, erx_net_ether:event({erx_ether, Ref, frames, [<<1>>]}, T)),
    ?assertEqual(nothing, nothing(erx_ether)).

%% --- The driver over the transport ---------------------------------------------------

driver_test_() ->
    {setup,
     fun() -> {ok, Pid} = erx_net_tables:start_link(), unlink(Pid), Pid end,
     fun(Pid) -> exit(Pid, kill) end,
     fun(_) ->
             [?_test(received_frames_go_up_and_their_credit_returns()),
              ?_test(a_frames_message_past_the_credit_is_dropped_whole()),
              ?_test(transmits_stay_within_the_lenders_credit()),
              ?_test(a_stale_message_is_dropped_and_counted()),
              {timeout, 10, ?_test(the_lenders_end_stops_the_driver_with_far_end())},
              {timeout, 10, ?_test(the_facets_end_stops_the_driver())},
              {timeout, 10, ?_test(a_lender_past_its_credit_is_killed_at_the_heap_limit())},
              {timeout, 30, ?_test(a_lender_within_its_credit_streams_under_the_heap_limit())}]
     end}.

%% A driver of wlan0 over the transport, the case its lender (unless Medium names another),
%% its facet (unless Facet names another) and its interface, under the facet row's heap
%% limit; answers the driver, the link's reference and the transmit credit.
driver(Credit, Medium) -> driver(Credit, Medium, self()).

driver(Credit, Medium, Facet) ->
    flush(),
    Ref = make_ref(),
    {ok, Driver} = erx_net_driver:start_link(wlan0, erx_net_ether,
                                             (offer())#{credit := Credit, medium => Medium, lender => ?LENDER,
                                                     exports => erx_dist, ref => Ref, facet => Facet,
                                                     max_heap_size => ?HEAP}),
    unlink(Driver),
    {ok, #{state := down}, Tx} = erx_net_driver:attach(Driver, erx_net_credit:new(64)),
    {Driver, Ref, Tx}.

stop(Driver) -> gen_server:stop(Driver).

received_frames_go_up_and_their_credit_returns() ->
    {Driver, Ref, _Tx} = driver(2, self()),
    Driver ! lent(Ref, link, up),
    ?assertEqual({link, Driver, up}, receive {link, Driver, _} = L -> L after 1000 -> none end),
    Driver ! lent(Ref, frames, [<<1>>, <<2>>]),
    ?assertEqual({frames, Driver, [<<1>>, <<2>>]}, receive {frames, Driver, _} = F -> F after 1000 -> none end),
    ?assertEqual({erx_ether, Ref, credit, 2}, receive {erx_ether, Ref, credit, _} = C -> C after 1000 -> none end),
    stop(Driver).

a_frames_message_past_the_credit_is_dropped_whole() ->
    {Driver, Ref, _Tx} = driver(2, self()),
    Driver ! lent(Ref, frames, [<<1>>, <<2>>, <<3>>]),
    ?assertEqual(#{over_credit => 3}, erx_net_driver:counters(Driver)),
    ?assertEqual(nothing, nothing(frames)),
    ?assertEqual(nothing, nothing(erx_ether)),
    stop(Driver).

transmits_stay_within_the_lenders_credit() ->
    {Driver, Ref, Tx} = driver(2, self()),
    ok = erx_net_credit:hand(Driver, Tx, 2, {transmit, [<<1>>, [<<2>>, <<3>>]]}),
    ?assertEqual({erx_ether, Ref, frames, [<<1>>, <<2, 3>>]},
                 receive {erx_ether, Ref, frames, _} = F -> F after 1000 -> none end),
    %% The lender's credit is spent: the next frame waits for the lender's return.
    ok = erx_net_credit:hand(Driver, Tx, 1, {transmit, [<<4>>]}),
    ?assertEqual(nothing, nothing(erx_ether)),
    %% Returning more than is outstanding is refused, so nothing leaves on it.
    Driver ! lent(Ref, credit, 3),
    ?assertEqual(#{over_credit => 1}, erx_net_driver:counters(Driver)),
    ?assertEqual(nothing, nothing(erx_ether)),
    Driver ! lent(Ref, credit, 1),
    ?assertEqual({erx_ether, Ref, frames, [<<4>>]}, receive {erx_ether, Ref, frames, _} = G -> G after 1000 -> none end),
    stop(Driver).

a_stale_message_is_dropped_and_counted() ->
    {Driver, Ref, _Tx} = driver(2, self()),
    Driver ! lent(make_ref(), frames, [<<1>>]),
    Driver ! lent(make_ref(), link, up),
    Driver ! lent(Ref, credit, 1),
    ?assertEqual(#{stale => 2, over_credit => 1}, erx_net_driver:counters(Driver)),
    ?assertEqual(nothing, nothing(frames)),
    ?assertEqual(nothing, nothing(link)),
    stop(Driver).

the_lenders_end_stops_the_driver_with_far_end() ->
    Medium = spawn(fun() -> receive stop -> ok end end),
    {Driver, _Ref, _Tx} = driver(2, Medium),
    Monitor = monitor(process, Driver),
    Medium ! stop,
    ?assertEqual({shutdown, far_end}, receive {'DOWN', Monitor, _, _, Why} -> Why after 3000 -> none end).

%% The facet that started the link ends: the driver ends with it, as every process a facet
%% starts does.
the_facets_end_stops_the_driver() ->
    Facet = spawn(fun() -> receive stop -> ok end end),
    {Driver, _Ref, _Tx} = driver(2, self(), Facet),
    Monitor = monitor(process, Driver),
    Facet ! stop,
    ?assertEqual({shutdown, facet}, receive {'DOWN', Monitor, _, _, Why} -> Why after 3000 -> none end).

%% A lender that sends without waiting for its credit queues frames messages faster than
%% the driver takes them, here while the driver is held: each message is within the
%% credit, so only the facet row's heap limit bounds the queue, and the driver is killed
%% at it rather than holding the network domain's memory.
%% Forty messages of 64 full frames hold about 21,000 heap words and 3.9 MB of binaries,
%% so only a limit that counts the binaries the driver holds reaches the kill.
a_lender_past_its_credit_is_killed_at_the_heap_limit() ->
    {Driver, Ref, _Tx} = driver(64, self()),
    Monitor = monitor(process, Driver),
    ok = sys:suspend(Driver),
    Frames = full_frames(),
    [Driver ! lent(Ref, frames, Frames) || _ <- lists:seq(1, 40)],
    %% The kill may come while the resume is answered.
    try sys:resume(Driver, 1000) catch exit:_Killed -> ok end,
    ?assertEqual(killed, receive {'DOWN', Monitor, _, _, Why} -> Why after 3000 -> none end),
    flush().

%% A lender that keeps to its credit streams 64 full frames each way per round, the
%% chip process's credit, and the driver lives through 300 rounds, about 58 MB: the
%% limit leaves room for the binary heap's least size and its growth.
a_lender_within_its_credit_streams_under_the_heap_limit() ->
    {Driver, Ref, Tx} = driver(64, self()),
    Monitor = monitor(process, Driver),
    Frames = full_frames(),
    [stream_round(Driver, Ref, Tx, Frames) || _ <- lists:seq(1, 300)],
    ?assertEqual(nothing, nothing('DOWN')),
    demonitor(Monitor, [flush]),
    stop(Driver),
    flush().

%% One round of streaming: the lender's frames up and their credit back, then the stack's
%% frames out and the lender's credit for them.
stream_round(Driver, Ref, Tx, Frames) ->
    Driver ! lent(Ref, frames, Frames),
    {erx_ether, Ref, credit, 64} = receive {erx_ether, Ref, credit, _} = C -> C after 3000 -> none end,
    ok = erx_net_credit:hand(Driver, Tx, 64, {transmit, Frames}),
    {erx_ether, Ref, frames, Out} = receive {erx_ether, Ref, frames, _} = F -> F after 3000 -> none end,
    Driver ! lent(Ref, credit, length(Out)),
    receive {frames, Driver, _} -> ok after 0 -> ok end.

%% A credit's worth of frames at the MTU and the Ethernet header, each a shared binary.
full_frames() ->
    lists:duplicate(64, binary:copy(<<16#5a>>, 1514)).

%% --- The facet: an offer starts the link -----------------------------------------------

facet_test_() ->
    {setup,
     fun() ->
             {ok, Stack} = erx_net_sup:start_link(#{interfaces => [], runtime => ?MODULE}),
             unlink(Stack),
             Stack
     end,
     fun(Stack) -> proc_lib:stop(Stack, shutdown, infinity) end,
     fun(_) ->
             [{timeout, 15, ?_test(an_offer_starts_a_temporary_link_and_its_end_frees_the_name())},
              {timeout, 15, ?_test(the_lenders_next_offer_replaces_its_late_link())},
              ?_test(the_facet_refuses_what_it_does_not_admit()),
              {timeout, 10, ?_test(an_offer_through_a_started_facet_answers_the_lender())}]
     end}.

facet() -> facet(?LENDER).

facet(Grantee) ->
    {ok, S} = erx_ether:init(#{grantee => Grantee, exports => erx_dist, max_request => 256, max_heap_size => ?HEAP,
                               interface => #{name => wlan0, ip4 => #{addr => <<10, 0, 0, 2>>, plen => 24}}}),
    S.

%% A lender: a process of its own, which the case ends to end the link.
lender() -> spawn(fun() -> receive stop -> ok end end).

an_offer_starts_a_temporary_link_and_its_end_frees_the_name() ->
    S = facet(),
    Lender = lender(),
    {reply, {ok, #{driver := Driver, ref := Ref, credit := 2}}, _} = erx_ether:admit({offer, offer()}, Lender, S),
    ?assert(is_process_alive(Driver)),
    ?assertMatch([{wlan0, Link, supervisor, _}] when is_pid(Link),
                 [C || {wlan0, _, _, _} = C <- supervisor:which_children(erx_net_interfaces)]),
    Other = facet(?LENDER + 1),
    ?assertEqual({refuse, busy, Other}, erx_ether:admit({offer, offer()}, lender(), Other)),
    Lender ! stop,
    ?assertEqual([], links_gone()),
    Again = lender(),
    {reply, {ok, #{driver := Driver2, ref := Ref2}}, _} = erx_ether:admit({offer, offer()}, Again, S),
    ?assertNotEqual(Ref, Ref2),
    ?assertNotEqual(Driver, Driver2),
    Again ! stop,
    ?assertEqual([], links_gone()).

%% An offer answered after the lender's deadline leaves a link the lender gave up; the
%% lender's next offer, from the domain that holds the name, ends that link and starts its
%% own, so no stale link holds the name. Another domain's offer meanwhile is busy.
the_lenders_next_offer_replaces_its_late_link() ->
    S = facet(),
    GaveUp = lender(),
    {reply, {ok, #{driver := Late, ref := LateRef}}, Held} = erx_ether:admit({offer, offer()}, GaveUp, S),
    Other = facet(?LENDER + 1),
    ?assertEqual({refuse, busy, Other}, erx_ether:admit({offer, offer()}, lender(), Other)),
    Lender = lender(),
    {reply, {ok, #{driver := Driver, ref := Ref}}, _} = erx_ether:admit({offer, offer()}, Lender, Held),
    ?assertNotEqual(LateRef, Ref),
    ?assertNot(is_process_alive(Late)),
    ?assert(is_process_alive(Driver)),
    GaveUp ! stop,
    Lender ! stop,
    ?assertEqual([], links_gone()).

the_facet_refuses_what_it_does_not_admit() ->
    S = facet(),
    ?assertEqual({refuse, badarg, S}, erx_ether:admit({offer, (offer())#{lladdr := <<1, 0, 0, 0, 0, 1>>}}, lender(), S)),
    ?assertEqual({refuse, badarg, S}, erx_ether:admit({offer, (offer())#{mtu := 9000}}, lender(), S)),
    ?assertEqual({refuse, badarg, S}, erx_ether:admit({offer, (offer())#{credit := 300}}, lender(), S)),
    ?assertEqual({refuse, badarg, S}, erx_ether:admit(offer, lender(), S)),
    ?assertEqual([], [C || {wlan0, _, _, _} = C <- supervisor:which_children(erx_net_interfaces)]).

%% The facet as the mint starts it (erx_facet:start/3), the case its grantee's offering
%% process: the call arrives in the grantee's envelope and the answer goes to its alias.
an_offer_through_a_started_facet_answers_the_lender() ->
    {ok, Facet} = erx_facet:start(erx_ether, #{grantee => ?LENDER, ends_with => [self()], exports => erx_dist,
                                               max_heap_size => ?HEAP,
                                               interface => #{name => wlan0, ip4 => #{addr => <<10, 0, 0, 2>>, plen => 24}}},
                                  #{exports => ?MODULE}),
    Alias = alias(),
    Facet ! {erx_origin, ?LENDER, {'$gen_call', {self(), [alias | Alias]}, {offer, offer()}}},
    {ok, #{driver := Driver, ref := Ref, credit := 2}} =
        receive {[alias | Alias], Reply} -> Reply after 5000 -> none end,
    Driver ! lent(Ref, frames, [<<1>>]),
    ?assertEqual({erx_ether, Ref, credit, 1}, receive {erx_ether, Ref, credit, _} = C -> C after 1000 -> none end),
    exit(Facet, kill),
    ?assertEqual([], links_gone()),
    ?assertNot(is_process_alive(Driver)).

%% --- The mint's requests (erx_net_admit:mint/3) ---------------------------------------

-define(SYSTEM, 1).

the_mint_takes_its_own_services_requests_test() ->
    Request = {erx_facet_mint, 3, wlan0, ?LENDER, <<"wifi">>, #{max_heap_size => 4096}},
    ?assertEqual({ok, 3, ?LENDER, #{max_heap_size => 4096}},
                 erx_net_admit:mint(?SYSTEM, wlan0, {erx_origin, ?SYSTEM, Request})),
    ?assertEqual({refused, eperm, 3},
                 erx_net_admit:mint(?SYSTEM, wlan0, {erx_origin, ?SYSTEM, setelement(4, Request, ?SYSTEM)})),
    [?assertEqual(unknown, erx_net_admit:mint(?SYSTEM, wlan0, Message))
     || Message <- [{erx_origin, ?SYSTEM, setelement(3, Request, net)}, {erx_origin, ?LENDER, Request}, Request,
                    {erx_origin, ?SYSTEM, setelement(2, Request, 0)}, {erx_origin, ?SYSTEM, setelement(4, Request, 0)},
                    {erx_origin, ?SYSTEM, setelement(5, Request, wifi)}, {erx_origin, ?SYSTEM, setelement(6, Request, [])}]].

%% --- The lent interfaces the domain declares (erx_net_erxos:children/1) -------------

%% The domain's declaration: its own service net, and wlan0 and wifi_sdio, of which only
%% wlan0 is of the ether interface.
-define(DECLARED, [{<<"net">>, ?ERX_SERVICE_NET}, {<<"wlan0">>, ?ERX_SERVICE_ETHER},
                   {<<"wifi_sdio">>, ?ERX_SERVICE_SDIO}]).

%% Each ether service the declaration names starts its mint, named after it, which takes
%% DHCP; a service of another interface starts none, whatever its name.
a_declared_ether_service_starts_its_mint_test() ->
    try
        ?assertEqual([], lent_children([{<<"net">>, ?ERX_SERVICE_NET}, {<<"wlan0">>, ?ERX_SERVICE_SDIO}])),
        [{wlan0, {M, F, A}}] = lent_children(?DECLARED),
        ?assertEqual({erx_ether, start_mint, [#{name => wlan0, ip4 => dhcp}]}, {M, F, A}),
        {ok, Mint} = apply(M, F, A),
        unlink(Mint),
        ?assertEqual(Mint, maps:get(wlan0, persistent_term:get({erx, provides}))),
        exit(Mint, kill)
    after
        persistent_term:erase(erx_serves),
        persistent_term:erase({erx, provides})
    end.

%% network_ctl's units are the stack's own interfaces: a declared wlan0 beside genet0
%% leaves `net` genet0's link, where a lent name among them would leave `net` no link.
the_units_never_see_a_lent_interface_test() ->
    persistent_term:put(erx_serves, ?DECLARED),
    try
        Genet = #{name => genet0, ip4 => dhcp, transport => {erx_genet, #{}}},
        {network_ctl, {erx_driver_ctl, start_mint, [network_ctl, Units]}} =
            lists:keyfind(network_ctl, 1, erx_net_erxos:children([Genet])),
        ?assertEqual(#{net => {erx_net_interfaces, genet0}}, Units)
    after
        persistent_term:erase(erx_serves)
    end.

%% The runtime's children for Declared, less the mints of net and network_ctl.
lent_children(Declared) ->
    persistent_term:put(erx_serves, Declared),
    [Child || {Id, _} = Child <- erx_net_erxos:children([]), Id =/= net, Id =/= network_ctl].

%% --- Helpers -------------------------------------------------------------------------

flush() -> receive _ -> flush() after 0 -> ok end.

nothing(Tag) ->
    receive Msg when element(1, Msg) =:= Tag -> {unexpected, Msg} after 50 -> nothing end.

%% The links of wlan0 under the stack once none is left, or after 5 s those still there.
links_gone() ->
    polled(fun() -> [C || {wlan0, _, _, _} = C <- supervisor:which_children(erx_net_interfaces)] end,
           fun(Children) -> Children =:= [] end).

%% Reads through Read every 10 ms until Done holds or 5 s have passed; answers the last read.
polled(Read, Done) -> polled(Read, Done, erlang:monotonic_time(millisecond) + 5000).

polled(Read, Done, Deadline) ->
    Value = Read(),
    case Done(Value) orelse erlang:monotonic_time(millisecond) >= Deadline of
        true -> Value;
        false -> timer:sleep(10), polled(Read, Done, Deadline)
    end.

%% --- The lender's side (erx_ether_lender) ---------------------------------------------

%% The facet's answer, from another domain, is checked once: an answer of another shape is
%% `malformed`, never taken.
the_lender_checks_the_facets_answer_test() ->
    [?assertEqual({error, malformed}, answered(Reply)) || Reply <- [{ok, garbage}, {error, other}, ok, [x]]].

%% The answer a stand-in facet gives an offer, as the lender reads it.
answered(Reply) ->
    Facet = spawn(fun() -> receive {'$gen_call', From, {offer, _}} -> gen_server:reply(From, Reply) end end),
    {ok, Asked} = erx_ether_lender:offer(Facet, offer()),
    receive Message -> erx_ether_lender:answer(Message, Asked) after 5000 -> no_answer end.

%% The facet's answer naming a driver of another node than the facet's, its own lender's
%% included when the facet is another domain's, or a credit other than the offer's, is
%% malformed; a refusal of the set is taken as it is.
the_lender_takes_only_a_driver_of_the_facets_node_test() ->
    ?assertEqual({error, malformed}, answered({ok, #{driver => far_pid(), ref => make_ref(), credit => 2}})),
    ?assertEqual({error, malformed}, answered({ok, #{driver => self(), ref => make_ref(), credit => 3}})),
    ?assertEqual({error, malformed}, answered({ok, #{driver => self(), ref => x, credit => 2}})),
    ?assertMatch({ok, #{credit := 2}}, answered({ok, #{driver => self(), ref => make_ref(), credit => 2}})),
    [?assertEqual({error, Why}, answered({error, Why})) || Why <- [busy, badarg, failed]],
    %% A facet of another node answering with a driver of the lender's own node: the
    %% lender's offer of a far facet, made by hand, since no send reaches a node this one
    %% is not connected to; the offer itself is refused, nothing sent.
    ?assertEqual(refused, erx_ether_lender:offer(far_pid(), offer())),
    _ = receive {'DOWN', _, _, _, _} -> ok after 0 -> ok end,
    Request = make_ref(),
    Asked = {asked, Request, node(far_pid()), 2},
    ?assertEqual({error, malformed},
                 erx_ether_lender:answer({[alias | Request], {ok, #{driver => self(), ref => make_ref(), credit => 2}}}, Asked)).

%% The lender sends gen_server's call message itself, because gen_server:send_request/2
%% cannot send `nosuspend`, so both must stay gen's shapes: the lender's offer and
%% gen_server:send_request/2's reach the facet in one shape, and the reply
%% gen_server:reply/2 makes to each reaches its sender in one shape, which
%% erx_ether_lender:answer/2 takes for the one and gen_server:check_response/2 for the
%% other. A change of gen's call or reply fails here, not in a domain.
the_lenders_offer_is_gens_call_test() ->
    Test = self(),
    Facet = spawn(fun() -> [receive {'$gen_call', From, _} = Call -> Test ! {called, Call},
                                    gen_server:reply(From, {error, busy}) end || _ <- [1, 2]] end),
    {ok, Asked} = erx_ether_lender:offer(Facet, offer()),
    Lenders = receive {called, C1} -> C1 after 5000 -> none end,
    ReplyToLender = receive R1 when not is_tuple(R1); element(1, R1) =/= called -> R1 after 5000 -> none end,
    ReqId = gen_server:send_request(Facet, {offer, offer()}),
    Gens = receive {called, C2} -> C2 after 5000 -> none end,
    ReplyToGen = receive R2 when not is_tuple(R2); element(1, R2) =/= called -> R2 after 5000 -> none end,
    ?assertEqual(shape(Gens), shape(Lenders)),
    ?assertEqual(shape(ReplyToGen), shape(ReplyToLender)),
    ?assertEqual({error, busy}, erx_ether_lender:answer(ReplyToLender, Asked)),
    ?assertEqual({reply, {error, busy}}, gen_server:check_response(ReplyToGen, ReqId)).

%% At its deadline the lender gives an offer up: an answer that has just arrived is still
%% taken, checked; with none it is `timeout`, and an answer sent after that never arrives.
abandon_takes_an_answer_just_arrived_test() ->
    Test = self(),
    Answering = spawn(fun() -> receive {'$gen_call', From, {offer, _}} ->
                                       gen_server:reply(From, {error, busy}), Test ! replied end end),
    {ok, Asked} = erx_ether_lender:offer(Answering, offer()),
    receive replied -> ok after 5000 -> error(no_reply) end,
    ?assertEqual({error, busy}, erx_ether_lender:abandon(Asked)),
    Late = spawn(fun() -> receive {'$gen_call', From, {offer, _}} ->
                                  receive go -> gen_server:reply(From, {error, busy}), Test ! replied end end end),
    {ok, Unanswered} = erx_ether_lender:offer(Late, offer()),
    ?assertEqual(timeout, erx_ether_lender:abandon(Unanswered)),
    Late ! go,
    receive replied -> ok after 5000 -> error(no_reply) end,
    ?assertEqual(none, receive {[alias | _], _} = Reply -> Reply after 0 -> none end).

%% Term with each reference made `ref`, so two requests' messages compare by shape.
shape(Ref) when is_reference(Ref) -> ref;
shape([Head | Tail]) -> [shape(Head) | shape(Tail)];
shape(Tuple) when is_tuple(Tuple) -> list_to_tuple(shape(tuple_to_list(Tuple)));
shape(Map) when is_map(Map) -> maps:map(fun(_Key, Value) -> shape(Value) end, Map);
shape(Other) -> Other.

%% The driver's messages reach the lender only in the domain's envelope; a bare one of this
%% node, of the link's shape or not, is another's.
the_lender_reads_the_drivers_messages_in_their_envelope_test() ->
    Ref = make_ref(),
    ?assertEqual({credit, 1}, erx_ether_lender:message({erx_origin, 3, {erx_ether, Ref, credit, 1}}, Ref, 1500)),
    ?assertEqual({drop, stale}, erx_ether_lender:message({erx_origin, 3, {erx_ether, make_ref(), credit, 1}}, none, 1500)),
    ?assertEqual({drop, malformed}, erx_ether_lender:message({erx_origin, 3, {erx_ether, x, credit, 1}}, Ref, 1500)),
    ?assertEqual(other, erx_ether_lender:message({erx_ether, Ref, credit, 1}, Ref, 1500)),
    ?assertEqual(other, erx_ether_lender:message({erx_origin, 3, other}, Ref, 1500)).

%% A pid of a node this one never reaches.
far_pid() ->
    binary_to_term(<<131, 88, 118, 3:16, "a@b", 1:32, 0:32, 1:32>>).

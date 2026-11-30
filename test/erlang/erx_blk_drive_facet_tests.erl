%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% EUnit cases of a drive's facet, erx_blk_drive_facet, and its window proxy,
%% erx_blk_drive_proxy (docs/design-drives.md, "How the grant reaches the media domain"),
%% and of the mint's request decision, erx_blk_drive:mint_request/3. The facet stands in
%% front of a real drive grant, erx_blk_drive, which this test occupies and serves a
%% stand-in window. This module stands in for the export table, as erx_facet_tests does:
%% every name of the test's own node is the grantee's, so the test's own calls, sent in
%% the grantee's envelope, are the media domain's.
-module(erx_blk_drive_facet_tests).
-include_lib("eunit/include/eunit.hrl").
-include("generated/erx_abi.hrl").

-export([export/3, owner/1]).

-define(GRANTEE, 7).
-define(SYSTEM, 4).

export(Proxy, Rights, Peer) ->
    persistent_term:put({?MODULE, exported, Proxy}, {Rights, Peer}),
    ok.

owner(_Name) -> ?GRANTEE.

%% A call of the grantee's to Pid, in its envelope; the answer, or none.
call(Pid, Request) ->
    call(?GRANTEE, Pid, Request).

%% A call to Pid in the envelope of the domain Origin.
call(Origin, Pid, Request) ->
    Alias = monitor(process, Pid, [{alias, demonitor}]),
    Pid ! {erx_origin, Origin, {'$gen_call', {self(), [alias | Alias]}, Request}},
    receive
        {[alias | Alias], Reply} -> demonitor(Alias, [flush]), Reply;
        {'DOWN', Alias, process, Pid, _} -> down
    after 500 -> demonitor(Alias, [flush]), none
    end.

%% A stand-in window: it tells the test each request and answers none itself.
window(Test) ->
    receive {'$gen_call', From, Request} -> Test ! {got, From, Request}, window(Test) end.

%% A drive grant serving a stand-in window, and a facet in front of it for ?GRANTEE.
setup(InFlight) ->
    Test = self(),
    served(InFlight, spawn(fun() -> window(Test) end)).

%% A drive grant serving Window, and a facet in front of it for ?GRANTEE under the drive
%% interface's max_request.
served(InFlight, Window) ->
    [persistent_term:erase(Key) || {{?MODULE, exported, _} = Key, _} <- persistent_term:get()],
    {ok, Grant} = erx_blk_drive:start_link(),
    unlink(Grant),
    ok = erx_blk_drive:occupy(Grant, self()),
    ok = erx_blk_drive:serve(Grant, Window, {self(), medium}),
    _ = sys:get_state(Grant),
    {ok, Facet} = erx_facet:start(erx_blk_drive_facet,
                                  #{grantee => ?GRANTEE, ends_with => [self()], operations => [window],
                                    max_request => max_request(), in_flight => InFlight, max_heap_size => 131072,
                                    find => fun() -> {ok, Grant} end, exports => ?MODULE},
                                  #{exports => ?MODULE}),
    #{grant => Grant, window => Window, facet => Facet}.

max_request() -> maps:get(max_request, maps:get(drive, ?ERX_DRIVE_GRANTS)).

cleanup(#{grant := Grant, window := Window, facet := Facet}) ->
    [exit(P, kill) || P <- [Facet, Window, Grant]],
    ok.

%% The holder reaches only window through the facet: the grant's own calls, occupy and
%% serve, and an ask for another drive are refused before the callback sees them, and
%% the proxy, exported to the grantee with send alone, answers einval to them.
the_holder_reaches_only_window_test() ->
    S = #{facet := Facet} = setup(8),
    try
        ?assertEqual({error, badarg}, call(Facet, {occupy, self()})),
        ?assertEqual({error, badarg}, call(Facet, {serve, self(), {self(), m}})),
        ?assertEqual({error, badarg}, call(Facet, {window, 1})),
        {ok, Proxy} = call(Facet, window),
        ?assertEqual({[send], ?GRANTEE}, persistent_term:get({?MODULE, exported, Proxy})),
        ?assertEqual({error, einval}, call(Proxy, {occupy, self()})),
        ?assertEqual({error, einval}, call(Proxy, window)),
        %% A call outside the grantee's envelope is dropped unanswered.
        ?assertEqual(none, catch_local(Proxy, info))
    after
        cleanup(S)
    end.

catch_local(Pid, Request) ->
    try gen_server:call(Pid, Request, 300) catch exit:{timeout, _} -> none end.

%% The proxy forwards a window request to its window and its answer back, and answers
%% busy to one past in_flight forwarded and unanswered.
the_proxy_admits_no_more_than_in_flight_test() ->
    S = #{facet := Facet} = setup(2),
    try
        {ok, Proxy} = call(Facet, window),
        Callers = [spawn_call(Proxy, {read, N, 1}) || N <- [0, 1]],
        Got = [receive {got, From, Request} -> {From, Request} after 500 -> none end || _ <- Callers],
        ?assertEqual([{read, 0, 1}, {read, 1, 1}], lists:sort([R || {_, R} <- Got])),
        ?assertEqual({error, busy}, call(Proxy, {read, 2, 1})),
        [gen:reply(From, {ok, <<0:4096>>}) || {From, _} <- Got],
        ?assertEqual([{ok, <<0:4096>>}, {ok, <<0:4096>>}],
             [receive {answer, C, A} -> A after 500 -> none end || C <- Callers])
    after
        cleanup(S)
    end.

spawn_call(Proxy, Request) ->
    Test = self(),
    spawn(fun() -> Test ! {answer, self(), call(Proxy, Request)} end).

%% The medium's end leaves no window serving: its window's end ends the proxy, and a
%% next window ask ends the proxy before it, and the facet's end ends its proxy.
a_medium_s_end_leaves_no_proxy_serving_test() ->
    S = #{facet := Facet, window := Window} = setup(8),
    try
        {ok, Proxy} = call(Facet, window),
        Monitor = monitor(process, Proxy),
        exit(Window, kill),
        ?assertMatch(ok, receive {'DOWN', Monitor, process, Proxy, _} -> ok after 500 -> none end),
        ?assertEqual({error, no_medium}, call(Facet, window))
    after
        cleanup(S)
    end.

the_next_ask_and_the_facet_s_end_end_the_proxy_test() ->
    S = #{facet := Facet, grant := Grant} = setup(8),
    try
        {ok, First} = call(Facet, window),
        M1 = monitor(process, First),
        %% The grant ends the old medium at a second ask; the test, its issuer, takes the end.
        Second = spawn_call(Facet, window),
        ?assertMatch(ok, receive {'DOWN', M1, process, First, _} -> ok after 500 -> none end),
        ?assertMatch(ok, receive {erx_blk_drive, end_medium, medium} -> ok after 500 -> none end),
        _ = Grant,
        exit(Facet, kill),
        ?assertMatch(ok, receive {answer, Second, _} -> ok after 1000 -> none end)
    after
        cleanup(S)
    end.

%% A facet that ends while its proxy waits on the grant ends that proxy at once: the proxy
%% leaves the grant unmonitored, and when the grant answers the held ask with the next
%% medium's window no proxy exports itself to the grantee.
the_facet_s_end_mid_ask_ends_the_waiting_proxy_test() ->
    S = #{facet := Facet, grant := Grant, window := Window} = setup(8),
    try
        {ok, First} = call(Facet, window),
        %% The second ask's proxy waits on the grant, which waits on the old medium's end.
        Second = spawn_call(Facet, window),
        ?assertMatch(ok, receive {erx_blk_drive, end_medium, medium} -> ok after 500 -> none end),
        ?assertMatch([_], monitors_of(Grant)),
        exit(Facet, kill),
        ?assertMatch(ok, receive {answer, Second, down} -> ok after 500 -> none end),
        ?assertEqual([], settled(fun() -> monitors_of(Grant) end, [])),
        Test = self(),
        Next = spawn(fun() -> window(Test) end),
        ok = erx_blk_drive:serve(Grant, Next, {self(), next}),
        exit(Window, kill),
        _ = sys:get_state(Grant),
        timer:sleep(50),
        ?assertEqual(lists:sort([Facet, First]), exported()),
        exit(Next, kill)
    after
        cleanup(S)
    end.

%% The processes monitoring Grant, the test's own call monitors excluded.
monitors_of(Grant) ->
    {monitored_by, By} = process_info(Grant, monitored_by),
    [P || P <- By, P =/= self()].

%% Fun's value once it is Expected, or its last value after half a second.
settled(Fun, Expected) -> settled(Fun, Expected, 50).
settled(Fun, _Expected, 0) -> Fun();
settled(Fun, Expected, Tries) ->
    case Fun() of
        Expected -> Expected;
        _ -> timer:sleep(10), settled(Fun, Expected, Tries - 1)
    end.

%% The facets and proxies exported to the grantee since setup.
exported() ->
    lists:sort([P || {{?MODULE, exported, P}, _} <- persistent_term:get()]).

%% The proxy runs under the grant's max_heap_size, and the facet monitors the proxy it
%% has. A grant that names no max_heap_size starts no facet, so no proxy runs unbounded.
the_proxy_runs_under_the_grant_s_heap_bound_test() ->
    S = #{facet := Facet} = setup(8),
    try
        {ok, Proxy} = call(Facet, window),
        ?assertMatch({max_heap_size, #{size := 131072, kill := true, include_shared_binaries := true}},
                     process_info(Proxy, max_heap_size)),
        ?assert(lists:member(Facet, element(2, process_info(Proxy, monitored_by))))
    after
        cleanup(S)
    end.

a_grant_without_a_heap_bound_starts_no_facet_test() ->
    ?assertMatch({error, _},
                 erx_facet:start(erx_blk_drive_facet,
                                 #{grantee => ?GRANTEE, ends_with => [self()], operations => [window],
                                   max_request => 65536, in_flight => 8,
                                   find => fun() -> none end, exports => ?MODULE},
                                 #{exports => ?MODULE})).

%% A domain other than the grantee reaches neither the facet nor its proxy, and a request
%% of the grantee's past max_request is dropped at the proxy: neither is answered, and
%% neither reaches the window.
another_domain_s_and_an_oversized_request_are_dropped_test() ->
    S = #{facet := Facet} = setup(8),
    try
        {ok, Proxy} = call(Facet, window),
        ?assertEqual(none, call(?GRANTEE + 1, Facet, window)),
        ?assertEqual(none, call(?GRANTEE + 1, Proxy, {read, 0, 1})),
        ?assertEqual(none, call(Proxy, {write, 0, binary:copy(<<0>>, 65536)})),
        ?assertEqual(none, receive {got, _From, Request} -> Request after 100 -> none end),
        %% The proxy still serves the grantee within its limits.
        Caller = spawn_call(Proxy, {write, 0, binary:copy(<<0>>, 512)}),
        ?assertMatch(ok, receive {got, From, {write, 0, _}} -> gen:reply(From, ok) after 500 -> none end),
        ?assertEqual(ok, receive {answer, Caller, Answer} -> Answer after 500 -> none end)
    after
        cleanup(S)
    end.

%% The window the drive grant answers (docs/design-storage.md, "Data model"), over a
%% transport stand-in whose limit is 1,024 sectors, through the proxy: info names the
%% limit half the grant's max_request gives, 64 sectors at 64 KiB; reads of 65 and of
%% 1,024 sectors are answered einval with no request reaching the transport; and a write
%% of the limit stays within max_request even from the largest caller names a grantee
%% can have at a 64-bit sector, and reaches the transport. The same window started for
%% a client of the serving domain answers the transport's 1,024.
the_drive_grant_s_window_takes_no_more_than_max_request_carries_test() ->
    Test = self(),
    Transport = spawn(fun() -> erx_blk_window_tests:recording_device(Test) end),
    {ok, Window} = erx_blk_window:start_link({drive, 0, 4096}, Transport, {1024, drive_grant}),
    unlink(Window),
    S = #{facet := Facet} = served(8, Window),
    try
        {ok, Proxy} = call(Facet, window),
        {ok, #{max_sectors := Max}} = call(Proxy, info),
        ?assertEqual(64, Max),
        ?assertEqual({error, einval}, call(Proxy, {read, 0, 65})),
        ?assertEqual({error, einval}, call(Proxy, {read, 0, 1024})),
        ?assertEqual(none, receive {reached, Reached} -> Reached after 100 -> none end),
        Bytes = binary:copy(<<0>>, Max * 512),
        {Pid, Alias} = erx_blk_window_tests:far_caller(),
        ?assert(erlang:external_size({'$gen_call', {Pid, [alias | Alias]}, {write, 1 bsl 64 - 1, Bytes}})
                =< max_request()),
        ?assertEqual(ok, call(Proxy, {write, 0, Bytes})),
        ?assertMatch({write, current, 0, Bytes, _}, receive {reached, Write} -> Write after 500 -> none end)
    after
        cleanup(S)
    end,
    {ok, Local} = erx_blk_window:start_link({drive, 0, 4096}, Transport, {1024, own_domain}),
    ?assertMatch({ok, #{max_sectors := 1024}}, erx_blk_window:info(Local)),
    unlink(Local),
    [exit(P, kill) || P <- [Local, Transport]].

%% A grant that ends while it holds a proxy's ask ends that proxy unexported, and the
%% facet answers the ask {error, failed}.
the_grant_s_end_before_its_answer_fails_the_ask_test() ->
    S = #{facet := Facet, grant := Grant} = setup(8),
    try
        {ok, _First} = call(Facet, window),
        Second = spawn_call(Facet, window),
        ?assertMatch(ok, receive {erx_blk_drive, end_medium, medium} -> ok after 500 -> none end),
        [Waiting] = monitors_of(Grant),
        exit(Grant, kill),
        ?assertEqual({error, failed}, receive {answer, Second, Answer} -> Answer after 500 -> none end),
        ?assertNot(is_process_alive(Waiting)),
        ?assertNot(lists:member(Waiting, exported()))
    after
        cleanup(S)
    end.

%% The mint grants a request of drive in the system domain's envelope for a number its
%% records name, refuses one they do not, and drops every other shape.
mint_request_test() ->
    Find = fun(0) -> none; (_) -> unknown end,
    Request = fun(Origin, Grantee, Limits) ->
                      {erx_origin, Origin, {erx_facet_mint, 5, drive, Grantee, <<"p">>, Limits}}
              end,
    ?assertMatch({grant, 5, #{grantee := ?GRANTEE, drive := 0}},
                 erx_blk_drive:mint_request(?SYSTEM, Find, Request(?SYSTEM, ?GRANTEE, #{drive => 0}))),
    ?assertEqual({refuse, 5}, erx_blk_drive:mint_request(?SYSTEM, Find, Request(?SYSTEM, ?GRANTEE, #{drive => 1}))),
    ?assertEqual(unknown, erx_blk_drive:mint_request(?SYSTEM, Find, Request(?GRANTEE, ?GRANTEE, #{drive => 0}))),
    ?assertEqual(unknown, erx_blk_drive:mint_request(?SYSTEM, Find, Request(?SYSTEM, ?SYSTEM, #{drive => 0}))),
    ?assertEqual(unknown, erx_blk_drive:mint_request(?SYSTEM, Find, Request(?SYSTEM, ?GRANTEE, #{drive => -1}))),
    ?assertEqual(unknown, erx_blk_drive:mint_request(?SYSTEM, Find, Request(?SYSTEM, ?GRANTEE, #{}))).

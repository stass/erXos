%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% Host tests of the chip process's bring-up through the chip's identity
%% (docs/design-wifi.md, "The chip" and "Failure handling"): erx_bwfm_boot, the pure core,
%% then erx_bwfm over the SDIO host, erx_sdio_host, and the stand-in card,
%% erx_sdio_standin, playing a CYW43455. A stand-in facet stands for the storage domain's
%% facet and the attachment's proxy together: it finds the host by its registered name at
%% each attach, answering failed while none is, and the host's end ends it `detached`, as
%% the proxy ends.

-module(erx_bwfm_tests).

-include_lib("eunit/include/eunit.hrl").
-include("generated/erx_abi.hrl").

-define(CALL_MS, 30000).
-define(CHIPCOMMON, 16#18000000).
%% A CYW43455's chip id register: id 0x4345, revision 6, and a package and core count
%% above bit 19 that the identity ignores.
-define(CHIP_ID(Rev), (16#4345 bor (Rev bsl 16) bor (16#1 bsl 28))).
-define(PACE, {20, 80}).

%%% The core

%% The answers a ready card and a 43455 give, in order, and the lists the core asks for.
bring_up_runs_its_lists_in_order_test() ->
    {{run, Sizes}, B0} = erx_bwfm_boot:start(),
    ?assertEqual([{block_size, 1, 64}, {block_size, 2, 512}, {write, 0, 16#02, 16#02}], Sizes),
    {{run, [{read, 0, 16#03}]}, B1} = erx_bwfm_boot:next({ok, [ok, ok, ok]}, 0, B0),
    {{wait, ?ERX_WIFI_WAIT_POLL_MS}, B2} = erx_bwfm_boot:next({ok, [0]}, 5, B1),
    {{run, [{read, 0, 16#03}]}, B3} = erx_bwfm_boot:next(waited, 15, B2),
    {{run, Window}, B4} = erx_bwfm_boot:next({ok, [16#02]}, 16, B3),
    ?assertEqual([{write, 1, 16#1000A, 16#00}, {write, 1, 16#1000B, 16#00}, {write, 1, 16#1000C, 16#18},
                  {read, 1, 16#8000, 4, incr}], Window),
    ?assertEqual({{up, #{id => 16#4345, rev => 6}}, done},
                 erx_bwfm_boot:next({ok, [ok, ok, ok, <<(?CHIP_ID(6)):32/little>>]}, 17, B4)).

%% Function 1 not ready within wifi_ready_bound_ms of its enable fails the bring-up; a read
%% just inside the bound waits again.
ready_wait_has_its_bound_test() ->
    {_, B0} = erx_bwfm_boot:start(),
    {_, B1} = erx_bwfm_boot:next({ok, [ok, ok, ok]}, 100, B0),
    Last = 100 + ?ERX_WIFI_READY_BOUND_MS,
    ?assertMatch({{wait, _}, _}, erx_bwfm_boot:next({ok, [0]}, Last - 1, B1)),
    ?assertEqual({{fail, {ready, timeout}}, done}, erx_bwfm_boot:next({ok, [0]}, Last, B1)).

%% The identity accepts chip 0x4345 at every revision but 9, the 43456, and nothing else; an
%% answer of another shape, and the interface's errors, fail the bring-up.
identity_and_answers_are_checked_test() ->
    Identity = identity_state(),
    Id = fun(Word) -> element(1, erx_bwfm_boot:next({ok, [ok, ok, ok, <<Word:32/little>>]}, 0, Identity)) end,
    ?assertEqual({up, #{id => 16#4345, rev => 0}}, Id(?CHIP_ID(0))),
    ?assertEqual({fail, {chip, 16#4345, 9}}, Id(?CHIP_ID(9))),
    ?assertEqual({fail, {chip, 16#4339, 1}}, Id(16#4339 bor (1 bsl 16))),
    ?assertEqual({{fail, malformed}, done}, erx_bwfm_boot:next({ok, [ok, ok, ok, <<1, 2>>]}, 0, Identity)),
    ?assertEqual({{fail, malformed}, done}, erx_bwfm_boot:next({ok, [ok, ok]}, 0, element(2, erx_bwfm_boot:start()))),
    ?assertEqual({{fail, {step, 3, {device, timeout}}}, done},
                 erx_bwfm_boot:next({error, {3, {device, timeout}}, [ok, ok, ok]}, 0, Identity)),
    ?assertEqual({{fail, failed}, done}, erx_bwfm_boot:next({error, failed}, 0, Identity)).

identity_state() ->
    {_, B0} = erx_bwfm_boot:start(),
    {_, B1} = erx_bwfm_boot:next({ok, [ok, ok, ok]}, 0, B0),
    {_, Identity} = erx_bwfm_boot:next({ok, [16#02]}, 0, B1),
    Identity.

%%% The process

%% The chip process attaches, waits out function 1's two unready reads, reads the chip id
%% through the window and logs `CYW43455 rev N`, then holds the attachment.
attach_reads_the_chip_id_test_() ->
    {timeout, 30, fun() ->
        capture_log(),
        Card = cyw43455(#{ready => 2}),
        Host = host(Card),
        Chip = chip(),
        ?assertEqual(<<"erx_bwfm: CYW43455 rev 6">>, next_line()),
        ?assertEqual([16#00, 16#00, 16#18], [B || {1, A, B} <- cmd52_writes(Card), A >= 16#1000A, A =< 16#1000C]),
        ?assert(is_process_alive(Chip)),
        stop(Chip),
        stop(Host)
    end}.

%% The SDIO host's restart ends the attachment, so the chip process ends; the WiFi domain's
%% restart, played by a new chip process, attaches to the next host and reads the id again.
host_restart_ends_the_chip_process_and_it_attaches_afresh_test_() ->
    {timeout, 30, fun() ->
        capture_log(),
        {ok, Sup} = erx_sdio_sup:start_link(cyw43455(#{ready => 0})),
        unlink(Sup),
        Host = whereis(erx_sdio_host),
        Chip = chip(),
        ?assertEqual(<<"erx_bwfm: CYW43455 rev 6">>, next_line()),
        MRef = monitor(process, Chip),
        ?assertExit(_, gen_server:call(Host, defect)),
        ?assertEqual({shutdown, detached}, down(MRef, Chip)),
        ?assertEqual(<<"erx_bwfm: the card's attachment ended">>, next_line()),
        ok = await_new(erx_sdio_host, Host, 300),
        Again = chip(),
        ?assertEqual(<<"erx_bwfm: CYW43455 rev 6">>, next_line()),
        stop(Again),
        stop_sup(Sup)
    end}.

%% While no host is registered the facet answers failed, an absent peer: the chip process
%% logs the wait once and asks again after the pause, doubling from its first wait to its
%% cap and staying there, and never gives up; once a host registers, the next attach
%% brings the card up.
absent_host_is_paced_test_() ->
    {timeout, 30, fun() ->
        capture_log(),
        Chip = chip(),
        Attaches = attaches(8),
        Gaps = [B - A || {A, B} <- lists:zip(lists:droplast(Attaches), tl(Attaches))],
        {First, Cap} = ?PACE,
        Paced = [min(First bsl N, Cap) || N <- lists:seq(0, length(Gaps) - 1)],
        ?assertEqual([], [{Gap, Pause} || {Gap, Pause} <- lists:zip(Gaps, Paced), Gap < Pause]),
        ?assertEqual([], [Gap || Gap <- lists:nthtail(3, Gaps), Gap >= 2 * Cap]),
        ?assert(is_process_alive(Chip)),
        Host = host(cyw43455(#{ready => 0})),
        ?assertEqual(<<"erx_bwfm: the SDIO host answers failed; asking again after a pause">>, next_line()),
        ?assertEqual(<<"erx_bwfm: CYW43455 rev 6">>, next_line()),
        stop(Chip),
        stop(Host)
    end}.

%% No card answers CMD5: one line naming the open board facts, and the process ends.
no_card_ends_with_the_open_facts_test_() ->
    {timeout, 30, fun() ->
        capture_log(),
        Host = host(erx_sdio_standin:card(#{mode => timeout})),
        Chip = chip(),
        MRef = monitor(process, Chip),
        ?assertEqual({shutdown, no_card}, down(MRef, Chip)),
        Line = next_line(),
        ?assertMatch({match, _}, re:run(Line, <<"F1.*F2.*F4">>)),
        stop(Host)
    end}.

%% A facet that has ended fails the attach call, which ends the chip process, so the
%% domain's restart is granted a new facet; it is no absent peer to wait on.
ended_facet_ends_the_chip_process_test_() ->
    {timeout, 30, fun() ->
        capture_log(),
        Ended = spawn(fun() -> ok end),
        MRef0 = monitor(process, Ended),
        receive {'DOWN', MRef0, process, Ended, _} -> ok end,
        Chip = chip(fun() -> {ok, Ended} end),
        MRef = monitor(process, Chip),
        ?assertMatch({noproc, _}, down(MRef, Chip))
    end}.

%%% Helpers

cyw43455(Options) ->
    erx_sdio_standin:card(maps:merge(#{functions => 2, backplane => #{?CHIPCOMMON => ?CHIP_ID(6)}}, Options)).

host(Card) ->
    {ok, Host} = erx_sdio_host:start_link(Card),
    unlink(Host),
    Host.

%% The chip process as erx_wifi_sup starts it, with a stand-in facet for each attach and a
%% short pause; the test traps its end.
chip() ->
    Test = self(),
    chip(fun() -> {ok, facet(Test)} end).

chip(Facet) ->
    process_flag(trap_exit, true),
    {ok, Chip} = erx_bwfm:start_link(#{facet => Facet, pace => ?PACE}),
    Chip.

%% One stand-in facet per attach: failed while no host is registered; otherwise the host's
%% attach for the caller, the facet answering as the attachment and taking its runs until
%% the host ends, when it ends `detached`.
facet(Test) ->
    spawn(fun() ->
        receive
            {'$gen_call', {Client, _} = From, attach} ->
                Test ! {attach, erlang:monotonic_time(millisecond)},
                attach(whereis(erx_sdio_host), Client, From)
        end
    end).

attach(undefined, _Client, From) ->
    gen_server:reply(From, {error, failed});
attach(Host, Client, From) ->
    MRef = monitor(process, Host),
    case erx_sdio_host:attach(Host, Client, ?CALL_MS) of
        {ok, Attached} ->
            gen_server:reply(From, {ok, Attached#{attachment => self()}}),
            attachment(Host, MRef);
        Refused ->
            gen_server:reply(From, Refused)
    end.

attachment(Host, MRef) ->
    receive
        {'$gen_call', From, {run, Ref, Steps}} ->
            gen_server:reply(From, erx_sdio_host:run(Host, Ref, Steps, ?CALL_MS)),
            attachment(Host, MRef);
        {'DOWN', MRef, process, Host, _} ->
            exit(detached)
    end.

%% The times of the next N attaches the stand-in facets saw.
attaches(0) -> [];
attaches(N) ->
    receive {attach, At} -> [At | attaches(N - 1)] after 5000 -> [] end.

%% The test process takes the log's lines, from now on: EUnit may run several cases in one
%% process, so an earlier case's lines and attaches are dropped, and a chip process it left
%% behind when it failed is stopped.
capture_log() ->
    _ = [unregister(erx_log_debug) || whereis(erx_log_debug) =/= undefined],
    register(erx_log_debug, self()),
    _ = [stop(Left) || Left <- [whereis(erx_bwfm)], is_pid(Left)],
    flush().

flush() ->
    receive
        {erx_log_debug, _} -> flush();
        {attach, _} -> flush()
    after 0 -> ok
    end.

%% The chip process's next log line; the host's lines are skipped.
next_line() ->
    receive
        {erx_log_debug, <<"erx_bwfm: ", _/binary>> = Line} -> Line;
        {erx_log_debug, _Other} -> next_line()
    after 10000 -> timeout
    end.

cmd52_writes(Card) ->
    [{Fn, Addr, Data} || {write, arg, Arg} <- erx_sdio_standin:log(Card),
                         {ok, #{argument := #{write := 1, function := Fn, address := Addr, data := Data}}}
                             <- [erx_abi_layout:decode(erx_sdio_cmd52_argument, <<Arg:32/little>>)]].

down(MRef, Pid) ->
    receive {'DOWN', MRef, process, Pid, Reason} -> Reason after 5000 -> none end.

await_new(_Name, _Old, 0) -> timeout;
await_new(Name, Old, Tries) ->
    case whereis(Name) of
        Pid when is_pid(Pid), Pid =/= Old -> ok;
        _ -> timer:sleep(10), await_new(Name, Old, Tries - 1)
    end.

%% The SDIO host's supervisor stopped, and its host with it, before the next case attaches.
stop_sup(Sup) ->
    Host = whereis(erx_sdio_host),
    HostRef = monitor(process, Host),
    stop(Sup),
    receive {'DOWN', HostRef, process, Host, _} -> ok end.

stop(Pid) ->
    MRef = monitor(process, Pid),
    unlink(Pid),
    exit(Pid, kill),
    receive {'DOWN', MRef, process, Pid, _} -> ok end.

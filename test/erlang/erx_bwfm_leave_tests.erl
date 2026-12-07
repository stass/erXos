%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% EUnit cases of the chip process leaving the network as its supervisor stops it
%% (docs/design-wifi.md, "Leaving as the stack stops" and "Verification"), over the fake
%% chip and its air (erx_bwfm_fake), joined to an open BSS with the test as the station:
%% the leave on the air before the process ends; its 500 ms bound when the firmware never
%% answers it and when the SDIO proxy takes its list and never answers or answers only
%% after 1 s; its lists run from a process of their own; and no leave for the process's
%% own end.
%%
%% A send to the proxy is a local send here, which the emulator never holds back, so the
%% held-back send of the design's case is checked by what makes it harmless: no run of
%% the leave comes from the chip process itself, so a send its connection holds back
%% holds only erx_sdio:run/4's own process. The proxy, not a trace, tells who sent each
%% run: the chip process is sensitive, so no trace reaches it.

-module(erx_bwfm_leave_tests).
-include_lib("eunit/include/eunit.hrl").
-include("generated/erx_abi.hrl").

-define(T, erx_bwfm_tests).
-define(WAIT, 10000).
%% How the stand-in proxy answers a run: `pass`, `never` or `{late, Ms}`.
-define(MODE, {?MODULE, mode}).
-define(AP, <<2, 0, 0, 0, 0, 9>>).
-define(STATION, erx_bwfm_leave_station).

%% The supervisor's stop leaves: one BWFM_C_DISASSOC of reason 3 to the BSS's address
%% reaches the firmware before the process ends, well within the leave's deadline.
a_supervisors_stop_leaves_the_network_test_() ->
    joined(fun(#{card := Card, chip := Chip}) ->
        Elapsed = stopped(Chip),
        ?assertEqual([{3, ?AP}], leaves(Card)),
        ?assert(Elapsed < ?ERX_WIFI_LEAVE_MS)
    end).

%% A leave the firmware never answers costs the leave, never the stop: the process ends
%% at the leave's deadline, before its supervisor's 1 s and its control deadline's 2.5 s.
a_leave_never_answered_ends_at_its_deadline_test_() ->
    joined(fun(#{card := Card, chip := Chip}) ->
        ok = erx_bwfm_fake:configure(Card, rule, {{control, ?ERX_BWFM_COMMAND_DISASSOC}, silent}),
        assert_bounded(stopped(Chip))
    end).

%% A proxy that takes the leave's list and never answers it, or answers each list only
%% after 1 s as a command waiting on the card would: erx_sdio:run/4 answers timeout at
%% the deadline and the process ends then.
a_stalled_proxy_ends_the_leave_at_its_deadline_test_() ->
    [joined(fun(#{chip := Chip}) ->
                persistent_term:put(?MODE, Mode),
                assert_bounded(stopped(Chip)),
                ?assert(lists:member(<<"erx_bwfm: the leave ended: {bus,timeout}">>, lines()))
            end) || Mode <- [never, {late, 1000}]].

%% The leave's lists go from a process of their own: the chip process sends its
%% attachment no run while it leaves, so a send the connection to the storage domain
%% holds back holds only that process.
the_leaves_lists_leave_from_a_process_of_their_own_test_() ->
    joined(fun(#{card := Card, chip := Chip}) ->
        _ = erx_bwfm:counts(),
        _ = drained(),
        _ = stopped(Chip),
        ?assertEqual([{3, ?AP}], leaves(Card)),
        Callers = [Caller || {run_by, Caller} <- drained()],
        ?assertNotEqual([], Callers),
        ?assertNot(lists:member(Chip, Callers))
    end).

%% The process's own end sends no leave: a control reply missing past its deadline ends
%% it straight away, without waiting on the bus that failed.
an_end_of_its_own_sends_no_leave_test_() ->
    joined(fun(#{card := Card, chip := Chip}) ->
        ok = erx_bwfm_fake:configure(Card, rule, {{control, <<"escan">>}, silent}),
        Chip ! {scan, make_ref(), #{ssids => []}},
        Ended = line(<<"erx_bwfm: the firmware's conversation ended: ">>),
        receive {'EXIT', Chip, _} -> ok after ?WAIT -> error(not_ended) end,
        ?assert(erlang:monotonic_time(millisecond) - Ended < ?ERX_WIFI_LEAVE_MS div 2),
        ?assertEqual([], leaves(Card))
    end).

%% The station gone before the stop, as when its crash makes the supervisor stop the
%% stack, while a key install is in flight: the install's confirmation, read during the
%% leave, finds no station, and the leave still reaches the firmware and ends the process
%% as its supervisor's stop.
a_leave_outlives_the_station_test_() ->
    joined(fun(#{card := Card, chip := Chip, ref := Ref}) ->
        Chip ! {set_keys, Ref, 1, [#{slot => pairwise, key => <<0:128>>, rsc => 0}]},
        ended(whereis(?STATION)),
        _ = stopped(Chip),
        ?assertEqual([{3, ?AP}], leaves(Card))
    end).

%% The station's own leave, still behind a request in flight when the stop comes, goes
%% out before the process ends, although the core no longer holds the connection.
a_leave_the_station_asked_goes_out_test_() ->
    joined(fun(#{card := Card, chip := Chip, ref := Ref}) ->
        Chip ! {set_keys, Ref, 1, [#{slot => pairwise, key => <<0:128>>, rsc => 0}]},
        Chip ! {disconnect, Ref, auth_leave},
        _ = stopped(Chip),
        ?assertEqual([{3, ?AP}], leaves(Card))
    end).

%%% Helpers

%% Test run over a chip process joined to ?AP, the test as the station behind a relay
%% registered as ?STATION, as erx_wifi_station is, its attachment
%% the stand-in proxy whose answers follow ?MODE, `pass` until the case changes it.
joined(Test) ->
    {timeout, 60, fun() ->
        ?T:capture_log(),
        Station = station(self()),
        persistent_term:put(?MODE, pass),
        Card = ?T:cyw43455(#{}),
        Host = ?T:host(Card),
        Chip = chip(),
        Attachment = receive {attachment, Proxy} -> Proxy after ?WAIT -> error(no_attachment) end,
        try
            receive {chip, _Description} -> ok after ?WAIT -> error(no_description) end,
            Chip ! {credit, ?ERX_WIFI_IND_CREDIT},
            Chip ! {start, <<"DE">>},
            ?assertEqual(started, indication()),
            Ref = make_ref(),
            Chip ! {connect, Ref, bss(?AP), none, none, #{rsn => none, rsnxe => none}},
            ?assertMatch({connect_confirm, Ref, {ok, _}}, indication()),
            Test(#{card => Card, chip => Chip, ref => Ref})
        after
            _ = [?T:stop(Pid) || Pid <- [Chip, Host, Attachment], is_process_alive(Pid)],
            ended(Station),
            persistent_term:erase(?MODE)
        end
    end}.

%% The station's name: a relay registered as ?STATION that passes every message to Test.
station(Test) ->
    Ready = make_ref(),
    Station = spawn(fun() -> true = register(?STATION, self()), Test ! Ready, relay(Test) end),
    receive Ready -> Station after ?WAIT -> error(no_station) end.

relay(Test) ->
    receive Message -> Test ! Message, relay(Test) end.

ended(Pid) ->
    Down = monitor(process, Pid),
    exit(Pid, kill),
    receive {'DOWN', Down, process, Pid, _} -> ok end.

chip() ->
    process_flag(trap_exit, true),
    Test = self(),
    {ok, Chip} = erx_bwfm:start_link(#{facet => fun() -> {ok, facet(Test)} end,
                                       files => fun() -> {ok, ?T:files(70000)} end, pace => {20, 80},
                                       lend => fun() -> undefined end, station => ?STATION,
                                       entropy => fun(6) -> <<1, 2, 3, 4, 5, 6>> end}),
    Chip.

%% A stand-in facet whose attachment, the proxy, tells the test its pid, takes the
%% client's runs to the host as ?MODE says when each arrives, telling the test the
%% process that sent each, and delivers the host's notices in the envelope of a message
%% from another domain.
facet(Test) ->
    spawn(fun() ->
        receive
            {'$gen_call', {Client, _Tag} = From, attach} ->
                Host = whereis(erx_sdio_host),
                {ok, Attached} = erx_sdio_host:attach(Host, self(), ?WAIT),
                gen_server:reply(From, {ok, Attached#{attachment => self()}}),
                Test ! {attachment, self()},
                proxy(Test, Host, Client)
        end
    end).

proxy(Test, Host, Client) ->
    receive
        {'$gen_call', {Caller, _Tag} = From, {run, Ref, Steps}} ->
            Test ! {run_by, Caller},
            case persistent_term:get(?MODE) of
                pass -> gen_server:reply(From, erx_sdio_host:run(Host, Ref, Steps, ?WAIT));
                {late, Ms} -> timer:sleep(Ms), gen_server:reply(From, erx_sdio_host:run(Host, Ref, Steps, ?WAIT));
                never -> ok
            end,
            proxy(Test, Host, Client);
        {erx_sdio, _Ref, interrupt} = Notice ->
            Client ! {erx_origin, 1, Notice},
            proxy(Test, Host, Client)
    end.

%% The chip process stopped as its supervisor stops it, and the ms it took to end.
stopped(Chip) ->
    Start = erlang:monotonic_time(millisecond),
    exit(Chip, shutdown),
    receive {'EXIT', Chip, shutdown} -> erlang:monotonic_time(millisecond) - Start
    after ?WAIT -> error(not_stopped)
    end.

%% An end at the leave's deadline: not before it, and well before the supervisor's 1 s.
assert_bounded(Elapsed) ->
    ?assert(Elapsed >= ?ERX_WIFI_LEAVE_MS - 50),
    ?assert(Elapsed < ?ERX_WIFI_LEAVE_MS + 300).

%% The disassociations the firmware took: each one's reason and address.
leaves(Card) ->
    [{Reason, Address} || {command, ?ERX_BWFM_COMMAND_DISASSOC, <<Reason:32/little, Address:6/binary, _/binary>>}
                              <- erx_bwfm_fake:log(Card)].

%% The next indication to the station; log lines, notes and interrupt notices skipped.
indication() ->
    receive
        {erx_log_debug, _} -> indication();
        {erx_sdio, _, _} -> indication();
        {attach, _} -> indication();
        {run_by, _} -> indication();
        {'EXIT', _, _} -> indication();
        Indication -> Indication
    after ?WAIT -> none
    end.

%% The time the chip process logged the line starting with Prefix.
line(Prefix) ->
    receive
        {erx_log_debug, <<Prefix:(byte_size(Prefix))/binary, _/binary>>} -> erlang:monotonic_time(millisecond)
    after ?WAIT -> error({no_line, Prefix})
    end.

%% The log lines delivered so far.
lines() ->
    [Line || {erx_log_debug, Line} <- drained()].

drained() ->
    receive Message -> [Message | drained()] after 0 -> [] end.

%% An open BSS at Address on channel 6.
bss(Address) ->
    #{bssid => Address, ssid => <<"home">>, signal => -50, noise => -90, channel => 6, beacon => 100,
      capability => 0, rates => <<>>, elements => <<>>, security => open, h2e => false}.

%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% Host tests of the SDIO host, erx_sdio_host, and its supervisor, erx_sdio_sup
%% (docs/design-wifi.md, "The SDIO host in the storage domain"), over the stand-in card,
%% erx_sdio_standin, which answers the bring-up, CMD52 and CMD53 from its registers, and can
%% stop answering, time out a command or raise R5 flags, so each failure path and each
%% deadline runs.

-module(erx_sdio_host_tests).

%% The export table's stand-in for the attachment proxies these tests start.
-export([export/3, owner/1]).

-include_lib("eunit/include/eunit.hrl").
-include("generated/erx_hw_sdhci.hrl").
-include("generated/erx_abi.hrl").

-define(H, erx_sdio_host).
-define(CALL_MS, 30000).
-define(BASE_HZ, 100000000).
%% `slotisr_ver` words of a 2.00 and a 3.00 controller (Host Controller 2.3.16, p.138).
-define(SPEC_V200, 16#00010000).
-define(SPEC_V300, 16#00020000).

-import(erx_sdio_standin, [card/1, set/3, log/1, writes/2, argument/2]).

%%% Helpers

%% The host is registered under one name, so a case that failed before its stop leaves one
%% that the next case would meet as already_started: every case begins by ending it.
host(Record) ->
    _ = [stop(Left) || Left <- [whereis(?H)], Left =/= undefined],
    {ok, Host} = ?H:start_link(Record),
    unlink(Host),
    Host.

attached(Options) ->
    Record = card(Options),
    Host = host(Record),
    {ok, #{ref := Ref}} = ?H:attach(Host, self(), ?CALL_MS),
    {Record, Host, Ref}.

stop(Pid) ->
    MRef = monitor(process, Pid),
    unlink(Pid),
    exit(Pid, kill),
    receive {'DOWN', MRef, process, Pid, _} -> ok end,
    ok = await_unregistered(?H, 50).

await_unregistered(_Name, 0) -> timeout;
await_unregistered(Name, Tries) ->
    case whereis(Name) of
        undefined -> ok;
        _ -> timer:sleep(10), await_unregistered(Name, Tries - 1)
    end.

timed(Fun) ->
    T0 = erlang:monotonic_time(millisecond),
    Result = Fun(),
    {Result, erlang:monotonic_time(millisecond) - T0}.

%%% Bring-up

attach_brings_the_card_up_test() ->
    Record = card(#{}),
    Host = host(Record),
    ?assertMatch({ok, #{ref := _, functions := 1, ocr := 16#00300000}}, ?H:attach(Host, self(), ?CALL_MS)),
    Log = log(Record),
    %% The signal enable is written zero after the reset for all and never anything else.
    {Before, [_Reset | _]} = lists:splitwith(fun(Call) -> Call =/= {write_field, control1, reset_all, 1} end, Log),
    ?assertEqual([], [V || {write, irpt_en, V} <- Before]),
    ?assertEqual([0], lists:usort([V || {write, irpt_en, V} <- Log])),
    %% The card interrupt stays out of the status enable until a rearm.
    ?assertEqual([], [V || {write, irpt_mask, V} <- Log, V band ?ERX_HW_SDHCI_IRPT_MASK_CARD_INT_MASK =/= 0]),
    %% CCCR 07h written with the 4-bit width and CD Disable; the controller's bus 4 bits wide.
    ?assertEqual(16#82, maps:get({0, 7}, regs(Record))),
    ?assert(lists:member({write_field, control0, bus_4bit, 1}, Log)),
    stop(Host).

%% A controller whose card-detect input shows no card clears bus power unless the
%% card-detect test bits already select an inserted card (SD Host Controller 4.20, 2.2.12,
%% p.63): the attach sets them before bus power, so it reaches the card either way.
attach_without_the_card_detect_input_test() ->
    Record = card(#{detect => false}),
    Host = host(Record),
    ?assertMatch({ok, #{ref := _, functions := 1}}, ?H:attach(Host, self(), ?CALL_MS)),
    stop(Host).

%% The base clock is found as EMMC2's start finds it (docs/design-wifi.md, F4): the
%% capabilities word's BASE_CLOCK field, read after the reset for all, so a record with no
%% clock reaches CMD5 when the field names one.
base_clock_from_capabilities_test() ->
    Record = maps:remove(clock, card(#{capabilities => ?ERX_HW_SDHCI_CAPABILITIES_BASE_CLOCK_PUT(100)})),
    Host = host(Record),
    ?assertMatch({ok, #{ref := _, functions := 1}}, ?H:attach(Host, self(), ?CALL_MS)),
    {_Before, [_Reset | After]} = lists:splitwith(fun(Call) -> Call =/= {write_field, control1, reset_all, 1} end,
                                                  log(Record)),
    ?assert(lists:member({read, capabilities}, After)),
    ?assert(issued(5, Record)),
    stop(Host).

%% With the field zero and no clock in the record the attach is refused before any
%% command, never guessed.
no_base_clock_test() ->
    Record = maps:remove(clock, card(#{})),
    Host = host(Record),
    ?assertEqual({error, {device, {status, no_base_clock}}}, ?H:attach(Host, self(), ?CALL_MS)),
    ?assertNot(issued(5, Record)),
    stop(Host).

%% The identification clock's divider follows the controller's version (Host Controller
%% 2.2.15, pp.68-69; 2.3.16, p.138): a 3.00 controller takes the 10-bit divider, 250 MHz to
%% 400 kHz by 626, half of it 0x139 with its high bits in DIVIDER_HI; a 2.00 controller takes
%% the 8-bit power-of-two divider, 100 MHz by 256, and from 250 MHz, whose least clock is
%% 976 kHz, the attach is refused before any command rather than identify out of
%% specification. The attach logs the version it read.
divider_follows_the_version_test_() ->
    [?_assertEqual({16#39, 1}, identification_divider(?SPEC_V300, 250000000)),
     ?_assertEqual({16#80, 0}, identification_divider(?SPEC_V200, ?BASE_HZ)),
     ?_test(begin
                Record = (card(#{slotisr_ver => ?SPEC_V200}))#{clock => 250000000},
                Host = host(Record),
                Answer = ?H:attach(Host, self(), ?CALL_MS),
                Issued = issued(5, Record),
                stop(Host),
                ?assertEqual({error, {device, {status, {clock, too_slow}}}}, Answer),
                ?assertNot(Issued)
            end)].

identification_divider(Version, Hz) ->
    Record = (card(#{slotisr_ver => Version}))#{clock => Hz},
    Host = host(Record),
    {Lines, Answer} = logged(fun() -> ?H:attach(Host, self(), ?CALL_MS) end),
    Log = log(Record),
    stop(Host),
    ?assertMatch({ok, _}, Answer),
    ?assertMatch([_], [L || L <- Lines, binary:match(L, version_text(Version)) =/= nomatch]),
    [Word | _] = [W || {write, control1, W} <- Log],
    {?ERX_HW_SDHCI_CONTROL1_DIVIDER_GET(Word), ?ERX_HW_SDHCI_CONTROL1_DIVIDER_HI_GET(Word)}.

version_text(Version) ->
    iolist_to_binary(io_lib:format("version => ~b", [?ERX_HW_SDHCI_SLOTISR_VER_SPEC_VER_GET(Version)])).

%% A CRC error is the command's or the data's, never one folded word, and an attach that
%% stops names the command it stopped at and the card clock it chose: CMD3's command CRC
%% at 100 MHz / 250. A run reports a CMD53's data CRC as data_crc.
crc_is_named_apart_test() ->
    Record = card(#{mode => {crc, command, 3}}),
    Host = host(Record),
    {Lines, Answer} = logged(fun() -> ?H:attach(Host, self(), ?CALL_MS) end),
    ok = set(Record, mode, normal),
    {ok, #{ref := Ref}} = ?H:attach(Host, self(), ?CALL_MS),
    ok = set(Record, mode, {crc, data, 53}),
    Run = ?H:run(Host, Ref, [{read, 1, 0}, {read, 1, 0, 4, incr}], ?CALL_MS),
    stop(Host),
    ?assertEqual({error, {device, command_crc}}, Answer),
    ?assertMatch([_], [L || L <- Lines, binary:match(L, <<"attach stopped at CMD3 send_relative_addr: "
                                                          "{device,command_crc} (controller: {interrupt,[command_crc]}), "
                                                          "card clock 400000 Hz">>) =/= nomatch]),
    ?assertEqual({error, {1, {device, data_crc}}, [0]}, Run).

%% The command timeout and the command CRC error together are the controller's CMD line
%% conflict, not a CRC error (SD Host Controller 4.20, 2.2.19, p.84, Table 2-26, p.85): the
%% answer names it, and the stop line carries the controller's error names as raised, so a
%% board console tells a conflict at the first CMD5 from a response the card garbled.
cmd_line_conflict_is_named_test() ->
    Record = card(#{mode => {conflict, 5}}),
    Host = host(Record),
    {Lines, Answer} = logged(fun() -> ?H:attach(Host, self(), ?CALL_MS) end),
    stop(Host),
    ?assertEqual({error, {device, cmd_conflict}}, Answer),
    ?assertMatch([_], [L || L <- Lines,
                            binary:match(L, <<"attach stopped at CMD5 {io_send_op_cond,0}: {device,cmd_conflict} "
                                              "(controller: {interrupt,[command_timeout,command_crc]}), "
                                              "card clock 400000 Hz">>) =/= nomatch]).

%% The debug lines Fun's call logged, with its answer.
logged(Fun) ->
    _ = [unregister(erx_log_debug) || whereis(erx_log_debug) =/= undefined],
    true = register(erx_log_debug, self()),
    Answer = Fun(),
    unregister(erx_log_debug),
    {debug_lines(), Answer}.

debug_lines() ->
    receive {erx_log_debug, Line} -> [Line | debug_lines()]
    after 0 -> []
    end.

issued(Index, Record) ->
    lists:any(fun({command, W}) -> ?ERX_HW_SDHCI_CMDTM_CMD_INDEX_GET(W) =:= Index;
                 (_) -> false
              end, log(Record)).

regs(Record) ->
    %% The card's registers follow from the CMD52 writes the host made.
    maps:from_list([{{Fn, Addr}, Byte}
                    || A <- arguments(Record),
                       #{write := 1, function := Fn, address := Addr, data := Byte}
                           <- [argument(erx_sdio_cmd52_argument, A)]]).

arguments(Record) ->
    {Args, _} = lists:foldl(fun({write, arg, A}, {Acc, _}) -> {Acc, A};
                               ({command, W}, {Acc, A}) when ?ERX_HW_SDHCI_CMDTM_CMD_INDEX_GET(W) =:= 52 -> {[A | Acc], A};
                               (_, Acc) -> Acc
                            end, {[], 0}, log(Record)),
    lists:reverse(Args).

no_card_test() ->
    Record = card(#{mode => timeout}),
    Host = host(Record),
    ?assertEqual({error, no_card}, ?H:attach(Host, self(), ?CALL_MS)),
    stop(Host).

%% A card that stops answering CMD5 altogether meets the 1 s deadline of the command.
silent_card_meets_the_command_deadline_test_() ->
    {timeout, 20, fun() ->
        Record = card(#{mode => {silent, 5}}),
        Host = host(Record),
        {Answer, Ms} = timed(fun() -> ?H:attach(Host, self(), ?CALL_MS) end),
        ?assertEqual({error, {device, timeout}}, Answer),
        ?assert(Ms >= 1000),
        stop(Host)
    end}.

%%% Transactions

run_test() ->
    {Record, Host, Ref} = attached(#{}),
    ok = set(Record, regs, #{{1, 16#1000} => 16#5A}),
    ?assertEqual({ok, [16#5A, ok, ok, <<0, 1, 2, 3, 4, 5>>, <<0:8, 1, 2, 3>>]},
                 ?H:run(Host, Ref, [{read, 1, 16#1000}, {write, 1, 16#1001, 7}, {block_size, 1, 64},
                                     {read, 1, 0, 6, incr}, {read, 1, 0, 4, fixed}], ?CALL_MS)),
    %% The function's block size went to its FBR, 110h and 111h.
    ?assertMatch(#{{0, 16#110} := 64, {0, 16#111} := 0}, regs(Record)),
    %% A length above the block size and a multiple of it goes in block mode.
    {ok, [Bytes]} = ?H:run(Host, Ref, [{read, 1, 0, 192, incr}], ?CALL_MS),
    ?assertEqual(192, byte_size(Bytes)),
    ?assertEqual(64 bor (3 bsl 16), lists:last(writes(Record, blksizecnt))),
    ?assertEqual({ok, [ok]}, ?H:run(Host, Ref, [{write, 1, 0, <<1:(128 * 8)>>, incr}], ?CALL_MS)),
    stop(Host).

card_error_keeps_the_attachment_test() ->
    {Record, Host, Ref} = attached(#{}),
    ok = set(Record, flags, #{16#20 => 16#4000}),
    ?assertEqual({error, {1, {card, [illegal_command]}}, [0]},
                 ?H:run(Host, Ref, [{read, 1, 16#10}, {read, 1, 16#20}, {read, 1, 16#30}], ?CALL_MS)),
    ?assertEqual({ok, [0]}, ?H:run(Host, Ref, [{read, 1, 16#10}], ?CALL_MS)),
    stop(Host).

device_error_needs_attach_test() ->
    {Record, Host, Ref} = attached(#{}),
    ok = set(Record, mode, {timeout, 52}),
    ?assertEqual({error, {1, {device, timeout}}, [ok]},
                 ?H:run(Host, Ref, [rearm, {read, 1, 0}, {read, 1, 1}], ?CALL_MS)),
    ok = set(Record, mode, normal),
    ?assertEqual({error, {0, needs_attach}, []}, ?H:run(Host, Ref, [{read, 1, 0}], ?CALL_MS)),
    %% The next attach resets the controller and the card and gives a new reference.
    {ok, #{ref := Ref2}} = ?H:attach(Host, self(), ?CALL_MS),
    ?assertNotEqual(Ref, Ref2),
    ?assertEqual({error, stale}, ?H:run(Host, Ref, [{read, 1, 0}], ?CALL_MS)),
    ?assertEqual({ok, [0]}, ?H:run(Host, Ref2, [{read, 1, 0}], ?CALL_MS)),
    stop(Host).

%% A card that stops answering in the middle of a CMD53 meets the command's one deadline.
transfer_deadline_test_() ->
    {timeout, 20, fun() ->
        {Record, Host, Ref} = attached(#{}),
        ok = set(Record, mode, {silent, 53}),
        {Answer, Ms} = timed(fun() -> ?H:run(Host, Ref, [{read, 1, 0}, {read, 1, 0, 4, incr}], ?CALL_MS) end),
        ?assertEqual({error, {1, {device, timeout}}, [0]}, Answer),
        ?assert(Ms >= 1000),
        ?assertEqual({error, {0, needs_attach}, []}, ?H:run(Host, Ref, [{read, 1, 0}], ?CALL_MS)),
        stop(Host)
    end}.

%% A short command costs one poll when the card has answered by then, and so no sleep
%% (docs/design-wifi.md, "Performance"). Sleeps are counted as the host's calls of timer:sleep/1.
short_command_cost_test() ->
    Reads = lists:duplicate(10, {read, 1, 0}),
    {Record, Host, Ref} = attached(#{}),
    Before = polls(Record),
    {{ok, _}, Sleeps} = sleeps(Host, fun() -> ?H:run(Host, Ref, Reads, ?CALL_MS) end),
    ?assertEqual({10, 0}, {polls(Record) - Before, Sleeps}),
    stop(Host).

%% A card that answers at the second poll costs no sleep while the spin, sdio_spin_us, lasts:
%% the second poll follows the first at once. Past the spin the second poll waits a poll
%% period, one sleep. The spin is a wall-clock bound, so the test gives the wait a spin no run
%% outlasts and one already over, and counts sleeps; it does not time the host's own spin.
spin_decides_between_polling_at_once_and_sleeping_test() ->
    Reads = lists:duplicate(10, {read, 1, 0}),
    {ok, [Command]} = erx_sdio:commands({read, 1, 0}, #{}),
    {ok, Plan} = erx_blk_write:sdio_plan(Command),
    Spun = fun(SpinUs) ->
               Record = card(#{}),
               ok = set(Record, delay, 1),
               {ok, Regs} = erx_blk_sd_regs:open(Record),
               Polled = erx_blk_sdhci:polled(Regs),
               Parent = self(),
               Worker = spawn_link(fun() ->
                   receive go -> ok end,
                   Done = lists:foldl(fun(_, Acc) ->
                                          {{response, _}, _Card, Next} =
                                              erx_blk_sdhci:poll_issue(Acc, Plan, {?ERX_SDIO_POLL_MS, SpinUs}, ?CALL_MS),
                                          Next
                                      end, Polled, Reads),
                   Parent ! {self(), Done},
                   receive stop -> ok end
               end),
               {_, Sleeps} = sleeps(Worker, fun() -> Worker ! go, receive {Worker, Done} -> Done end end),
               Worker ! stop,
               {polls(Record), Sleeps}
           end,
    ?assertEqual({20, 0}, Spun(600 * 1000 * 1000)),
    ?assertEqual({20, 10}, Spun(0)).

polls(Record) ->
    length([read || {read, interrupt} <- log(Record)]).

sleeps(Pid, Fun) ->
    1 = erlang:trace_pattern({timer, sleep, 1}, true, [local]),
    1 = erlang:trace(Pid, true, [call]),
    Result = Fun(),
    1 = erlang:trace(Pid, false, [call]),
    1 = erlang:trace_pattern({timer, sleep, 1}, false, [local]),
    TRef = erlang:trace_delivered(Pid),
    receive {trace_delivered, Pid, TRef} -> ok end,
    {Result, count_sleeps(Pid, 0)}.

count_sleeps(Pid, N) ->
    receive {trace, Pid, call, {timer, sleep, _}} -> count_sleeps(Pid, N + 1)
    after 0 -> N
    end.

%% A list the check refuses runs nothing: its first steps are not run, and the answer names
%% the step and why (erx_sdio:check/2): a block size past the controller's 1,024 bytes, a
%% write of a function's block size register outside block_size, a CMD53 longer than the
%% wire's 512 bytes with no block size programmed.
refused_list_runs_nothing_test() ->
    {Record, Host, Ref} = attached(#{}),
    ?assertEqual({error, {1, {refused, block_size}}, []},
                 ?H:run(Host, Ref, [{write, 1, 16#1001, 7}, {block_size, 1, 2048}], ?CALL_MS)),
    ?assertEqual({error, {1, {refused, register}}, []},
                 ?H:run(Host, Ref, [{write, 1, 16#1001, 7}, {write, 0, 16#111, 1}], ?CALL_MS)),
    ?assertEqual({error, {1, {refused, length}}, []},
                 ?H:run(Host, Ref, [{write, 1, 16#1001, 7}, {read, 1, 0, 600, incr}], ?CALL_MS)),
    ?assertNot(maps:is_key({1, 16#1001}, regs(Record))),
    %% The same length after a block size of 200 is three blocks of it.
    ?assertMatch({ok, [ok, <<_:600/binary>>]},
                 ?H:run(Host, Ref, [{block_size, 1, 200}, {read, 1, 0, 600, incr}], ?CALL_MS)),
    stop(Host).

%%% The attachment

busy_and_client_end_test() ->
    Record = card(#{}),
    Host = host(Record),
    Self = self(),
    Client = spawn(fun() -> Self ! {attached, ?H:attach(Host, self(), ?CALL_MS)}, receive stop -> ok end end),
    {ok, #{ref := Ref}} = receive {attached, A} -> A end,
    ?assertEqual({error, busy}, ?H:attach(Host, self(), ?CALL_MS)),
    ?assertEqual({error, stale}, ?H:run(Host, make_ref(), [{read, 0, 0}], ?CALL_MS)),
    Client ! stop,
    ok = await_attach(Host, 50),
    ?assertEqual({error, stale}, ?H:run(Host, Ref, [{read, 0, 0}], ?CALL_MS)),
    stop(Host).

%% The host's monitor of a dead process is gone once its 'DOWN' is in the host's mailbox, ahead of
%% any call made after.
await_monitor_taken(Host, Pid) ->
    {monitors, Monitors} = process_info(Host, monitors),
    case lists:member({process, Pid}, Monitors) of
        true -> timer:sleep(1), await_monitor_taken(Host, Pid);
        false -> ok
    end.

await_attach(_Host, 0) -> timeout;
await_attach(Host, Tries) ->
    case ?H:attach(Host, self(), ?CALL_MS) of
        {ok, _} -> ok;
        {error, busy} -> timer:sleep(10), await_attach(Host, Tries - 1)
    end.

%% The host binds the client its attach names, the grantee's process the facet forwards, and
%% not the process that made the call: the named client hears the notices, and the caller,
%% the attachment's proxy in the storage domain, holds the attachment, whose end ends it.
named_client_test() ->
    Record = card(#{}),
    Host = host(Record),
    Self = self(),
    Client = spawn(fun() ->
                       receive {erx_sdio, _, interrupt} = Notice -> Self ! {client, Notice} end,
                       receive stop -> ok end
                   end),
    Caller = spawn(fun() ->
                       Self ! {attached, ?H:attach(Host, Client, ?CALL_MS)},
                       receive stop -> ok end
                   end),
    {ok, #{ref := Ref}} = receive {attached, Attached} -> Attached end,
    ok = set(Record, level, true),
    ?assertEqual({ok, [ok]}, ?H:run(Host, Ref, [rearm], ?CALL_MS)),
    ?assertEqual({erx_sdio, Ref, interrupt}, receive {client, Notice} -> Notice after 500 -> none end),
    ?assertEqual(none, notice(Ref, 50)),
    ?assertEqual({error, busy}, ?H:attach(Host, self(), ?CALL_MS)),
    Caller ! stop,
    ok = await_attach(Host, 50),
    Client ! stop,
    stop(Host).

%%% The attachment's proxy

%% The proxy stands for the grant these tests play: the grantee's domain, its limits, the
%% export table this module stands in for, and the facet, the test process itself.
-define(GRANTEE, 7).

export(_Proxy, [send], ?GRANTEE) -> ok.

owner(_Name) -> ?GRANTEE.

proxy(Host) ->
    erx_sdio_proxy:start(Host, #{grantee => ?GRANTEE, exports => ?MODULE, max_request => 131072,
                                 in_flight => 2, max_heap_size => 65536, facet => self()}).

%% The facet's forward of the grantee's attach, the test process standing in for both.
proxied_attach(Host) ->
    Proxy = proxy(Host),
    {Proxy, gen_server:call(Proxy, {attach, self()}, ?CALL_MS)}.

%% A call of the grantee's to Pid, in its envelope.
grantee_call(Pid, Request) ->
    Alias = monitor(process, Pid, [{alias, demonitor}]),
    Pid ! {erx_origin, ?GRANTEE, {'$gen_call', {self(), [alias | Alias]}, Request}},
    receive
        {[alias | Alias], Reply} -> demonitor(Alias, [flush]), Reply;
        {'DOWN', Alias, process, Pid, Reason} -> {down, Reason}
    after ?CALL_MS -> timeout
    end.

down(MRef, Pid) ->
    receive {'DOWN', MRef, process, Pid, Reason} -> Reason after 5000 -> none end.

%% The attach answer names the attachment's proxy, never the host, and a client that
%% monitors it hears the host's end while idle and armed, with the proxy's one reason: the
%% host's own carries its state (a call it has no clause for), which no client sees. The
%% restarted host knows no attachment (docs/design-wifi.md, "The host's end").
host_end_reaches_an_idle_client_with_a_fixed_reason_test_() ->
    {timeout, 30, fun() ->
        {ok, Sup} = erx_sdio_sup:start_link(card(#{})),
        unlink(Sup),
        Host = whereis(?H),
        {Proxy, {ok, #{ref := Ref, attachment := Attachment}}} = proxied_attach(Host),
        ?assertEqual(Proxy, Attachment),
        ?assertNotEqual(Host, Attachment),
        ?assertEqual({ok, [ok]}, grantee_call(Attachment, {run, Ref, [rearm]})),
        MRef = monitor(process, Attachment),
        HostRef = monitor(process, Host),
        ?assertExit(_, gen_server:call(Host, defect)),
        ?assertMatch({function_clause, _}, down(HostRef, Host)),
        ?assertEqual(detached, down(MRef, Attachment)),
        ok = await_new(?H, Host, 300),
        ?assertEqual({error, stale}, ?H:run(?H, Ref, [], ?CALL_MS)),
        stop(Sup)
    end}.

%% What the grantee sends its attachment but a run stays there: a message of no call's shape,
%% one outside the envelope, and a call the proxy answers badarg; a run reaches the host.
stray_messages_stay_in_the_proxy_test() ->
    Host = host(card(#{})),
    {_Proxy, {ok, #{ref := Ref, attachment := Attachment}}} = proxied_attach(Host),
    erlang:trace(Host, true, ['receive']),
    Attachment ! {erx_origin, ?GRANTEE, stray},
    Attachment ! stray,
    ?assertEqual({error, badarg}, grantee_call(Attachment, {stray, Ref})),
    ?assertEqual({ok, [0]}, grantee_call(Attachment, {run, Ref, [{read, 1, 0}]})),
    erlang:trace(Host, false, ['receive']),
    Received = receive_traces(Host, []),
    ?assertEqual([], [M || M <- Received, contains_stray(M)]),
    ?assertMatch([_ | _], [M || {'$gen_call', _, {run, R, _}} = M <- Received, R =:= Ref]),
    ?assertEqual({message_queue_len, 0}, process_info(Attachment, message_queue_len)),
    stop(Host).

receive_traces(Host, Acc) ->
    receive {trace, Host, 'receive', Message} -> receive_traces(Host, [Message | Acc])
    after 100 -> lists:reverse(Acc)
    end.

contains_stray(stray) -> true;
contains_stray(Tuple) when is_tuple(Tuple) -> contains_stray(tuple_to_list(Tuple));
contains_stray([Head | Tail]) -> contains_stray(Head) orelse contains_stray(Tail);
contains_stray(_) -> false.

%% A host restart ends every proxy, the attachment's and one still waiting for its forward;
%% the client's end ends its attachment through its proxy; and the client's attach while
%% attached ends the proxy of the attachment before, each with the proxy's one reason.
proxies_end_with_their_attachment_test_() ->
    {timeout, 30, fun() ->
        {ok, Sup} = erx_sdio_sup:start_link(card(#{})),
        unlink(Sup),
        Host = whereis(?H),
        {First, {ok, _}} = proxied_attach(Host),
        FirstRef = monitor(process, First),
        {Second, {ok, _}} = proxied_attach(Host),
        ?assertEqual(detached, down(FirstRef, First)),
        Waiting = proxy(Host),
        SecondRef = monitor(process, Second),
        WaitingRef = monitor(process, Waiting),
        ?assertExit(_, gen_server:call(Host, defect)),
        ?assertEqual(detached, down(SecondRef, Second)),
        ?assertEqual(detached, down(WaitingRef, Waiting)),
        ok = await_new(?H, Host, 300),
        Client = spawn(fun() -> receive stop -> ok end end),
        Proxy = proxy(whereis(?H)),
        ProxyRef = monitor(process, Proxy),
        {ok, _} = gen_server:call(Proxy, {attach, Client}, ?CALL_MS),
        Client ! stop,
        ?assertEqual(detached, down(ProxyRef, Proxy)),
        ok = await_attach(whereis(?H), 50),
        stop(Sup)
    end}.

%% A crash report shows none of the client's bytes: the message in hand by its kind, the
%% reason, as gen_server hands it, by its leading atom, and no log.
format_status_test() ->
    Secret = <<"client key material">>,
    Step = {write, 1, 0, Secret, incr},
    Status = ?H:format_status(#{message => {run, make_ref(), [Step | improper]},
                                reason => {{badmatch, Step}, [{?H, step, [Step, state], [{line, 1}]}]},
                                log => [{in, {run, make_ref(), [Step]}}], state => state}),
    ?assertEqual(nomatch, binary:match(term_to_binary(Status), Secret)),
    ?assertEqual(#{message => run, reason => badmatch, log => [], state => state}, Status).

%%% The card interrupt

card_interrupt_test_() ->
    {timeout, 20, fun() ->
        {Record, Host, Ref} = attached(#{}),
        ok = set(Record, level, true),
        %% Not rearmed: no notice.
        ?assertEqual(none, notice(Ref, 50)),
        {ok, [ok]} = ?H:run(Host, Ref, [rearm], ?CALL_MS),
        ?assertEqual(interrupt, notice(Ref, 500)),
        %% One notice per rearm, however long the card holds its level.
        ?assertEqual(none, notice(Ref, 100)),
        ?assertEqual(0, lists:last(writes(Record, irpt_mask)) band ?ERX_HW_SDHCI_IRPT_MASK_CARD_INT_MASK),
        {ok, [ok]} = ?H:run(Host, Ref, [rearm], ?CALL_MS),
        ?assertEqual(interrupt, notice(Ref, 500)),
        ?assertEqual(none, notice(Ref, 100)),
        stop(Host)
    end}.

%% A card interrupt a command's poll finds is a notice too.
card_interrupt_during_a_list_test() ->
    {Record, Host, Ref} = attached(#{}),
    {ok, [ok, 0]} = ?H:run(Host, Ref, [rearm, {read, 1, 0}], ?CALL_MS),
    ok = set(Record, level, true),
    {ok, [0]} = ?H:run(Host, Ref, [{read, 1, 0}], ?CALL_MS),
    ?assertEqual(interrupt, notice(Ref, 500)),
    ?assertEqual(none, notice(Ref, 50)),
    stop(Host).

notice(Ref, Ms) ->
    receive {erx_sdio, Ref, interrupt} -> interrupt after Ms -> none end.

client_end_masks_the_card_interrupt_test() ->
    Record = card(#{}),
    Host = host(Record),
    Self = self(),
    Client = spawn(fun() ->
                       {ok, #{ref := Ref}} = ?H:attach(Host, self(), ?CALL_MS),
                       {ok, [ok]} = ?H:run(Host, Ref, [rearm], ?CALL_MS),
                       Self ! armed
                   end),
    receive armed -> ok end,
    MRef = monitor(process, Client),
    receive {'DOWN', MRef, process, Client, _} -> ok end,
    %% A call after the host has the client's end in its mailbox, so the call is handled after it,
    %% and past its pending poll (due 1 ms after it was set), so the host has taken both.
    ok = await_monitor_taken(Host, Client),
    timer:sleep(20),
    ?assertEqual({error, stale}, ?H:run(Host, make_ref(), [], ?CALL_MS)),
    ?assertEqual(0, lists:last(writes(Record, irpt_mask)) band ?ERX_HW_SDHCI_IRPT_MASK_CARD_INT_MASK),
    ?assertMatch({ok, _}, ?H:attach(Host, self(), ?CALL_MS)),
    stop(Host).

%%% Supervision

%% The start touches no device: over a card that never answers, it returns at once.
start_touches_no_device_test() ->
    Silent = spawn(fun() -> receive never -> ok end end),
    {Started, Ms} = timed(fun() -> erx_sdio_sup:start_link(#{stand_in => Silent, role => sdio,
                                                              peripheral => sdhci, clock => ?BASE_HZ}) end),
    ?assertMatch({ok, _}, Started),
    ?assert(Ms < 1000),
    {ok, Sup} = Started,
    stop(Sup).

%% A host that cannot start is one log line and ignore, so erx_blk_sup, whose child the
%% supervisor is, still starts: here a record of another peripheral, which the host refuses
%% to open. The caller traps exits, as erx_blk_sup does, and takes the failed start's exit.
start_failure_is_ignore_test() ->
    Record = maps:put(peripheral, virtio, card(#{})),
    Trapped = process_flag(trap_exit, true),
    ?assertEqual(ignore, erx_sdio_sup:start_link(Record)),
    ?assertEqual(undefined, whereis(erx_sdio_sup)),
    receive {'EXIT', _Sup, _Failed} -> ok after 1000 -> ok end,
    process_flag(trap_exit, Trapped).

%% A fault of the host restarts it no sooner than its hold after its start, so the supervisor
%% outlives any number of such faults (docs/design-recovery.md, "Restarts are paced"): here
%% four, past the three in 60 s a fixed intensity would allow.
host_restarts_are_paced_test_() ->
    {timeout, 30, fun() ->
        {ok, Sup} = erx_sdio_sup:start_link(card(#{})),
        unlink(Sup),
        Waits = [crash_and_wait() || _ <- [1, 2, 3, 4]],
        ?assertEqual([], [Ms || Ms <- Waits, Ms < ?ERX_SDIO_HOST_HOLD_MS div 2]),
        ?assert(is_process_alive(Sup)),
        stop(Sup)
    end}.

%% A defect of the host, a call it has no clause for, and the milliseconds until the next
%% host is registered.
crash_and_wait() ->
    Host = whereis(?H),
    true = is_pid(Host),
    {ok, Ms} = timed(fun() ->
                         ?assertExit(_, gen_server:call(Host, defect)),
                         await_new(?H, Host, 300)
                     end),
    Ms.

await_new(_Name, _Old, 0) -> timeout;
await_new(Name, Old, Tries) ->
    case whereis(Name) of
        New when is_pid(New), New =/= Old -> ok;
        _ -> timer:sleep(10), await_new(Name, Old, Tries - 1)
    end.

%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% The SDIO card's bring-up (erx_sdio_card): the CYW43455's answers walked
%% through to a selected card on a 4-bit bus, each refusal the design names,
%% and the whole machine explored exhaustively over an alphabet of events that
%% covers every class of answer each phase tells apart: every reachable state
%% answers every event with a well-formed action, every step it issues is one
%% erx_blk_write's SDIO table builds, no CMD5 asks for 1.8 V, CMD5 is issued
%% at most 101 times (the probe and 100 polls, not_ready_test), and the graph
%% of states is acyclic, so every bring-up ends.

-module(erx_sdio_card_tests).

-include_lib("eunit/include/eunit.hrl").

-define(C, erx_sdio_card).
%% R4 words: ready, one function per bit 28, the 3.3 V window, memory present.
-define(READY, 16#80000000).
-define(FUNCTIONS(N), ((N) bsl 28)).
-define(OCR_3V3, 16#00300000).
-define(OCR_WIDE, 16#00FF8000).
-define(MEMORY, 16#08000000).
-define(R6(Rca), ((Rca) bsl 16)).

%% Feeds Events to a fresh bring-up and returns the actions, the first included.
run(Events) ->
    {First, S0} = ?C:new(),
    {Actions, _} = lists:mapfoldl(fun(Event, S) -> ?C:step(S, Event) end, S0, Events),
    [First | Actions].

%% The CYW43455's walk: the reset answered, two functions, not ready once.
cyw43455_test() ->
    Actions = run([{answer, 0}, waited, {answer, ?FUNCTIONS(2) bor ?OCR_WIDE}, {answer, ?FUNCTIONS(2) bor ?OCR_WIDE},
                   waited, {answer, ?READY bor ?FUNCTIONS(2) bor ?OCR_WIDE}, {answer, ?R6(1)}, {answer, 16#0700},
                   {answer, 16#1000 bor 16#03}, {answer, 16#1000 bor 16#80}, {answer, 16#1000 bor 16#82}]),
    ?assertEqual([{issue, {direct, write, 0, 6, 8}}, {wait, 100}, {issue, {io_send_op_cond, 0}},
                  {issue, {io_send_op_cond, ?OCR_3V3}}, {wait, 10}, {issue, {io_send_op_cond, ?OCR_3V3}},
                  {issue, send_relative_addr}, {issue, {select, 1}}, {issue, {direct, read, 0, 8}},
                  {issue, {direct, read, 0, 7}}, {issue, {direct, write, 0, 7, 16#82}},
                  {done, #{ocr => ?OCR_3V3, functions => 2, rca => 1, bus_width => 4, clock_hz => 25000000}}],
                 Actions).

%% A reset that times out goes straight to CMD5, as OpenBSD ignores its failure.
reset_ignored_test() ->
    ?assertMatch([_, {issue, {io_send_op_cond, 0}}], run([timeout])),
    ?assertMatch([_, {issue, {io_send_op_cond, 0}}], run([{error, crc}])).

refusals_test() ->
    Probe = [{answer, 0}, waited],
    ?assertEqual({fail, no_card}, lists:last(run(Probe ++ [timeout]))),
    ?assertEqual({fail, memory_present}, lists:last(run(Probe ++ [{answer, ?MEMORY bor ?FUNCTIONS(1) bor ?OCR_3V3}]))),
    ?assertEqual({fail, no_functions}, lists:last(run(Probe ++ [{answer, ?OCR_3V3}]))),
    %% OCR bits 7-0 are reserved (SDIO Table 3-1, p.23): not part of the window.
    ?assertEqual({fail, {voltage, 16#8000}}, lists:last(run(Probe ++ [{answer, ?FUNCTIONS(1) bor 16#80F0}]))),
    Up = Probe ++ [{answer, ?FUNCTIONS(1) bor ?OCR_3V3}, {answer, ?READY bor ?FUNCTIONS(1) bor ?OCR_3V3}],
    ?assertEqual({fail, {rca, 0}}, lists:last(run(Up ++ [{answer, ?R6(0)}]))),
    ?assertEqual({fail, {r6, ?R6(1) bor 16#4000}}, lists:last(run(Up ++ [{answer, ?R6(1) bor 16#4000}]))),
    ?assertEqual({fail, {r6, ?R6(1) bor 16#2000}}, lists:last(run(Up ++ [{answer, ?R6(1) bor 16#2000}]))),
    ?assertEqual({fail, {card, [illegal_command, out_of_range]}},
                 lists:last(run(Up ++ [{answer, ?R6(1)}, {answer, 0}, {answer, 16#4100}]))),
    ?assertEqual({fail, {timeout, select}}, lists:last(run(Up ++ [{answer, ?R6(1)}, timeout]))),
    ?assertEqual({fail, {device, crc}}, lists:last(run(Up ++ [{error, crc}]))),
    ?assertEqual({fail, {unexpected, settle, timeout}}, lists:last(run([{answer, 0}, timeout]))).

%% CMD5 is polled 100 times, then the card is not_ready.
not_ready_test() ->
    Busy = {answer, ?FUNCTIONS(1) bor ?OCR_3V3},
    Actions = run([{answer, 0}, waited, Busy] ++ lists:append(lists:duplicate(99, [Busy, waited])) ++ [Busy]),
    ?assertEqual(100, length([A || {issue, {io_send_op_cond, ?OCR_3V3}} = A <- Actions])),
    ?assertEqual({fail, not_ready}, lists:last(Actions)).

%% An SDIO card's R6 status is bits 15-13 alone; bits 12-0 are undefined and
%% ignored (SDIO 4.3, Table 4-4, p.29), so a card that sets them is selected.
r6_undefined_bits_test() ->
    Up = [{answer, 0}, waited, {answer, ?FUNCTIONS(1) bor ?OCR_3V3}, {answer, ?READY bor ?FUNCTIONS(1) bor ?OCR_3V3}],
    ?assertEqual({issue, {select, 1}}, lists:last(run(Up ++ [{answer, ?R6(1) bor 16#1FFF}]))).

%% The bus write sets CD Disable, bit 7 of register 07h, which must be set
%% before any CMD53 (SDIO Table 6-2, p.46), whatever the register held; the
%% register's bits 6-2 are kept and its width bits replaced.
cd_disable_test() ->
    Up = [{answer, 0}, waited, {answer, ?FUNCTIONS(1) bor ?OCR_3V3}, {answer, ?READY bor ?FUNCTIONS(1) bor ?OCR_3V3},
          {answer, ?R6(1)}, {answer, 0}, {answer, 16#03}],
    ?assertEqual({issue, {direct, write, 0, 7, 16#82}}, lists:last(run(Up ++ [{answer, 16#00}]))),
    ?assertEqual({issue, {direct, write, 0, 7, 16#E2}}, lists:last(run(Up ++ [{answer, 16#61}]))).

%% A low-speed card without 4-bit support stays on one bit at 400 kHz, with
%% CD Disable set as for any card; one with it gets the 4-bit bus at 400 kHz.
low_speed_test() ->
    Up = [{answer, 0}, waited, {answer, ?FUNCTIONS(1) bor ?OCR_3V3}, {answer, ?READY bor ?FUNCTIONS(1) bor ?OCR_3V3},
          {answer, ?R6(7)}, {answer, 0}],
    OneBit = run(Up ++ [{answer, 16#40}, {answer, 16#02}, {answer, 16#80}]),
    ?assertEqual({issue, {direct, write, 0, 7, 16#80}}, lists:nth(length(OneBit) - 1, OneBit)),
    ?assertMatch({done, #{bus_width := 1, clock_hz := 400000}}, lists:last(OneBit)),
    ?assertMatch({done, #{bus_width := 4, clock_hz := 400000}},
                 lists:last(run(Up ++ [{answer, 16#C0}, {answer, 0}, {answer, 2}]))).

over_test() ->
    {_, S0} = ?C:new(),
    {{fail, no_card}, S1} = ?C:step(element(2, ?C:step(S0, timeout)), timeout),
    ?assertEqual({fail, {unexpected, over, waited}}, element(1, ?C:step(S1, waited))).

parsers_test() ->
    ?assertEqual({ok, #{ready => true, functions => 7, memory => true, ocr => 16#00FFFF00}}, ?C:r4(16#FFFFFFFF)),
    ?assertEqual({error, malformed}, ?C:r4(1 bsl 32)),
    ?assertEqual({ok, 16#5A}, ?C:r5(16#FFFF305A)),
    ?assertEqual({error, {card, [com_crc_error, illegal_command, error, function_number, out_of_range]}},
                 ?C:r5(16#CB00)),
    ?assertEqual({error, malformed}, ?C:r5(-1)).

%%% Exhaustive exploration

%% Every class of answer a phase tells apart, and the events that are not answers.
alphabet() ->
    Answers = [0, ?R6(1), ?R6(1) bor 16#2000, ?R6(1) bor 16#1FFF, 16#40, 16#C0, 16#80, 16#4000, 16#0200,
               ?FUNCTIONS(2) bor ?OCR_WIDE, ?READY bor ?FUNCTIONS(2) bor ?OCR_WIDE,
               ?FUNCTIONS(1) bor 16#80, ?MEMORY bor ?FUNCTIONS(1) bor ?OCR_3V3],
    [{answer, W} || W <- Answers] ++ [timeout, {error, crc}, waited, {answer, -1}, garbage].

exhaustive_test_() ->
    {timeout, 120, fun exhaustive/0}.

exhaustive() ->
    {First, S0} = ?C:new(),
    ok = check_action(First),
    Edges = explore([S0], #{}, alphabet()),
    States = maps:keys(Edges),
    ?assert(length(States) > 100),
    %% Acyclic: repeatedly remove the states with no successor left; every
    %% state goes, or a cycle remains.
    ?assertEqual([], peel(Edges)).

explore([], Seen, _Alphabet) ->
    Seen;
explore([S | Rest], Seen, Alphabet) when is_map_key(S, Seen) ->
    explore(Rest, Seen, Alphabet);
explore([S | Rest], Seen, Alphabet) ->
    Steps = [?C:step(S, Event) || Event <- Alphabet],
    lists:foreach(fun({Action, _}) -> ok = check_action(Action) end, Steps),
    Next = [N || {Action, N} <- Steps, not terminal(Action)],
    explore(Next ++ Rest, Seen#{S => Next}, Alphabet).

terminal({done, _}) -> true;
terminal({fail, _}) -> true;
terminal(_) -> false.

check_action({issue, {io_send_op_cond, Ocr} = Step}) ->
    ?assertEqual(0, Ocr band (1 bsl 24)),
    {ok, _} = erx_blk_write:sdio_plan(Step),
    ok;
check_action({issue, Step}) ->
    {ok, _} = erx_blk_write:sdio_plan(Step),
    ok;
check_action({wait, Ms}) when Ms =:= 10; Ms =:= 100 ->
    ok;
check_action({done, #{functions := F, rca := R, bus_width := W}}) when F >= 1, F =< 7, R >= 1, (W =:= 1 orelse W =:= 4) ->
    ok;
check_action({fail, _Reason}) ->
    ok.

peel(Edges) when map_size(Edges) =:= 0 ->
    [];
peel(Edges) ->
    Sinks = [S || S := Next <- Edges, not lists:any(fun(N) -> is_map_key(N, Edges) end, Next)],
    case Sinks of
        [] -> maps:keys(Edges);
        _ -> peel(maps:without(Sinks, Edges))
    end.

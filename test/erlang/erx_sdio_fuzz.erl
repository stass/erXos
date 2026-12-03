%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% Random input through every parser of what the SDIO card answers
%% (docs/design-wifi.md, "Untrusted input"): R4 and R5 words against
%% references that read the fields by their bit numbers; random events through
%% the bring-up machine, which must answer each with a well-formed action and
%% issue only steps the SDIO table builds; and random steps through the table,
%% whose accepted plans must carry the argument a reference encoder makes.
%% Each target returns a value or a refusal for every input and never raises.
%% The seed comes from make check-fuzz.

-module(erx_sdio_fuzz).
-export([run/1]).

-define(ROUNDS, 4000).
-define(C, erx_sdio_card).
-define(W, erx_blk_write).
-define(MASK32, 16#FFFFFFFF).

run([Seed]) ->
    rand:seed(exsss, {20, 26, list_to_integer(Seed)}),
    Targets = [{r4, fun r4/0, ?ROUNDS div 20}, {r5, fun r5/0, ?ROUNDS div 20},
               {sdio_table, fun table/0, ?ROUNDS div 20}, {bring_up, fun bring_up/0, 0}],
    lists:foreach(fun({Name, Round, Floor}) ->
                          Accepted = length([ok || _ <- lists:seq(1, ?ROUNDS), Round() =:= accepted]),
                          Accepted >= Floor orelse error({too_few_accepted, Name, Accepted}),
                          io:format("fuzz ~p: ~p rounds ok, ~p accepted~n", [Name, ?ROUNDS, Accepted])
                  end, Targets),
    io:format("fuzz: ~p rounds ok, ~p targets~n", [?ROUNDS * length(Targets), length(Targets)]).

word() ->
    case rand:uniform(8) of
        1 -> -rand:uniform(1000);
        2 -> ?MASK32 + rand:uniform(1 bsl 40);
        3 -> lists:nth(rand:uniform(4), [0, ?MASK32, 16#80300000, 16#1000]);
        4 -> 1 bsl (rand:uniform(32) - 1);
        5 -> not_a_word;
        _ -> rand:uniform(?MASK32 + 1) - 1
    end.

bit(W, N) -> (W bsr N) band 1 =:= 1.

r4() ->
    W = word(),
    case ?C:r4(W) of
        {ok, #{ready := Ready, functions := F, memory := M, ocr := Ocr}} ->
            {Ready, F, M, Ocr} =:= {bit(W, 31), (W bsr 28) band 7, bit(W, 27), W band 16#00FFFFF0}
                orelse error({r4, W}),
            accepted;
        {error, malformed} when not is_integer(W); W < 0; W > ?MASK32 ->
            refused
    end.

r5() ->
    W = word(),
    Errors = [N || {B, N} <- [{15, com_crc_error}, {14, illegal_command}, {11, error}, {9, function_number},
                              {8, out_of_range}], is_integer(W), W >= 0, W =< ?MASK32, bit(W, B)],
    case ?C:r5(W) of
        {ok, Byte} when Errors =:= [] -> Byte =:= W band 255 orelse error({r5, W}), accepted;
        {error, {card, Errors}} -> refused;
        {error, malformed} when not is_integer(W); W < 0; W > ?MASK32 -> refused
    end.

step() ->
    Fn = rand:uniform(10) - 2,
    Addr = lists:nth(rand:uniform(4), [rand:uniform(16#1FFFF), 16#1FFFF, 16#20000, -1]),
    Mode = lists:nth(rand:uniform(3), [incr, fixed, other]),
    case rand:uniform(7) of
        1 -> {io_send_op_cond, lists:nth(rand:uniform(3), [16#300000, 1 bsl 24, rand:uniform(?MASK32)])};
        2 -> lists:nth(rand:uniform(2), [send_relative_addr, {select, rand:uniform(16#10001) - 1}]);
        3 -> {direct, read, Fn, Addr};
        4 -> {direct, write, Fn, Addr, rand:uniform(300) - 1};
        5 -> {extended, read, Fn, Addr, Mode,
              lists:nth(rand:uniform(2), [{bytes, rand:uniform(520) - 1}, {blocks, rand:uniform(2100) - 1, rand:uniform(520) - 1}])};
        6 -> Size = rand:uniform(600),
             {extended, write, Fn, Addr, Mode,
              lists:nth(rand:uniform(2), [{bytes, binary:copy(<<7>>, rand:uniform(520) - 1)},
                                          {blocks, Size, binary:copy(<<7>>, Size * (rand:uniform(4) - 1) + rand:uniform(2) - 1)}])};
        _ -> word()
    end.

%% The reference encoder: the argument each accepted step must carry.
reference({io_send_op_cond, Ocr}) -> Ocr;
reference(send_relative_addr) -> 0;
reference({select, Rca}) -> Rca bsl 16;
reference({direct, read, Fn, Addr}) -> (Fn bsl 28) bor (Addr bsl 9);
reference({direct, write, Fn, Addr, Byte}) -> (1 bsl 31) bor (Fn bsl 28) bor (Addr bsl 9) bor Byte;
reference({extended, Dir, Fn, Addr, Mode, Data}) ->
    {Block, Count} = case Data of
                         {bytes, N} when is_integer(N) -> {0, N rem 512};
                         {bytes, B} -> {0, byte_size(B) rem 512};
                         {blocks, _Size, C} when is_integer(C) -> {1, C};
                         {blocks, Size, B} -> {1, byte_size(B) div Size}
                     end,
    (case Dir of write -> 1 bsl 31; read -> 0 end) bor (Fn bsl 28) bor (Block bsl 27)
        bor (case Mode of incr -> 1 bsl 26; fixed -> 0 end) bor (Addr bsl 9) bor Count.

table() ->
    Step = step(),
    case ?W:sdio_plan(Step) of
        {ok, Plan} ->
            #{argument := Arg} = ?W:sdio_command(Plan),
            Arg =:= reference(Step) orelse error({argument, Step, Arg}),
            Arg band (1 bsl 24) =:= 0 orelse element(1, Step) =/= io_send_op_cond orelse error({s18r, Step}),
            accepted;
        {error, {sdio_refused, _}} ->
            refused
    end.

event() ->
    case rand:uniform(6) of
        1 -> timeout;
        2 -> {error, lists:nth(rand:uniform(3), [crc, inhibit, {interrupt, [data_crc]}])};
        3 -> waited;
        4 -> {answer, word()};
        _ -> {answer, lists:nth(rand:uniform(5), [16#80300000 bor (1 bsl 28), 1 bsl 28 bor 16#300000,
                                                    16#10000, 16#1000, 16#C0])}
    end.

bring_up() ->
    {First, S0} = ?C:new(),
    action(First),
    walk(S0, rand:uniform(300)).

walk(_S, 0) ->
    refused;
walk(S, N) ->
    {Action, Next} = ?C:step(S, event()),
    case action(Action) of
        over -> case Action of {done, _} -> accepted; _ -> refused end;
        go -> walk(Next, N - 1)
    end.

action({issue, Step}) ->
    {ok, _} = ?W:sdio_plan(Step),
    go;
action({wait, Ms}) when is_integer(Ms), Ms > 0 ->
    go;
action({done, #{functions := F, rca := R}}) when F >= 1, F =< 7, R >= 1 ->
    over;
action({fail, _}) ->
    over.

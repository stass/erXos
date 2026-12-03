%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% Random input through every parser of what the SDIO card answers
%% (docs/design-wifi.md, "Untrusted input"): R4 and R5 words against
%% references that read the fields by their bit numbers; random events through
%% the bring-up machine, which must answer each with a well-formed action and
%% issue only steps the SDIO table builds; and random steps through the table,
%% whose accepted plans must carry the argument a reference encoder makes.
%% Each target returns a value or a refusal for every input and never raises.
%% The sdio request check and the facet's admission take what the WiFi domain sends.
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
               {sdio_table, fun table/0, ?ROUNDS div 20}, {bring_up, fun bring_up/0, 0},
               {request, fun request/0, ?ROUNDS div 20}, {admit, fun admit/0, ?ROUNDS div 20}],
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
            {Ready, F, M, Ocr} =:= {bit(W, 31), (W bsr 28) band 7, bit(W, 27), W band 16#00FFFF00}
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

%%% The sdio request check (erx_sdio:check/2), a list from the WiFi domain: every list it
%%% admits must hold every rule by an independent reference, and its table must build every
%%% command the list issues; a list it refuses must name the first step the reference
%%% refuses, or the step past the limits.

-define(S, erx_sdio).
%% The registers no client writes: the CCCR's and each function's FBR block size.
-define(HOST_REGISTERS, [16#06, 16#07, 16#0C, 16#0D, 16#10, 16#11, 16#13, 16#15, 16#16]
                        ++ [Fn * 16#100 + Low || Fn <- lists:seq(1, 7), Low <- [16#10, 16#11]]).

request() ->
    Card = #{functions => rand:uniform(7), largest => lists:nth(rand:uniform(3), [512, 1024, 4096]),
             sizes => maps:from_list([{rand:uniform(8) - 1, request_size()} || _ <- lists:seq(1, rand:uniform(3) - 1)])},
    Steps = request_steps(case rand:uniform(4) of 1 -> rand:uniform(70) - 1; _ -> rand:uniform(4) - 1 end),
    Expected = reference_check(Steps, Card),
    case ?S:check(Steps, Card) of
        ok when Expected =:= ok ->
            issued(Steps, maps:get(sizes, Card)),
            accepted;
        {error, {Index, _Why}} when Expected =:= {refused, Index} ->
            refused;
        Other ->
            error({request, Steps, Card, Other, Expected})
    end.

request_size() -> lists:nth(rand:uniform(5), [1, 64, 512, 1024, 2048]).

request_steps(N) ->
    Steps = [request_step() || _ <- lists:seq(1, N)],
    case rand:uniform(20) of
        1 -> Steps ++ improper;
        _ -> Steps
    end.

request_step() ->
    Fn = lists:nth(rand:uniform(4), [0, 1, rand:uniform(9) - 1, 0]),
    Addr = case rand:uniform(4) of
               1 -> lists:nth(rand:uniform(length(?HOST_REGISTERS)), ?HOST_REGISTERS);
               2 -> rand:uniform(16#300) - 1;
               3 -> 16#20000 - rand:uniform(16);
               _ -> rand:uniform(16#20001) - 1
           end,
    Mode = lists:nth(rand:uniform(5), [incr, fixed, incr, fixed, other]),
    Len = lists:nth(rand:uniform(6), [rand:uniform(600), 64 * rand:uniform(520), 512 * rand:uniform(130), 0,
                                      rand:uniform(20), 1024 * rand:uniform(70)]),
    case rand:uniform(8) of
        1 -> {read, Fn, Addr};
        2 -> {write, Fn, Addr, rand:uniform(260) - 1};
        3 -> {read, Fn, Addr, Len, Mode};
        4 -> {write, Fn, Addr, binary:copy(<<7>>, min(Len, 70000)), Mode};
        5 -> {block_size, Fn, lists:nth(rand:uniform(4), [request_size(), 0, 1025, rand:uniform(70000)])};
        6 -> rearm;
        7 -> word();
        _ -> {write, 0, Addr, rand:uniform(256) - 1}
    end.

%% The reference: ok, or {refused, Index} for the first step that breaks a rule, each rule
%% written from the design's text rather than from erx_sdio's code.
reference_check(Steps, #{sizes := Sizes} = Card) ->
    reference_walk(Steps, 0, 0, Sizes, Card).

reference_walk([], _I, _Bytes, _Sizes, _Card) -> ok;
reference_walk([_ | _], 64, _Bytes, _Sizes, _Card) -> {refused, 64};
reference_walk([Step | Rest], I, Bytes, Sizes, Card) ->
    case reference_step(Step, Sizes, Card) of
        {ok, Data, Next} when Bytes + Data =< 65536 -> reference_walk(Rest, I + 1, Bytes + Data, Next, Card);
        _ -> {refused, I}
    end;
reference_walk(_Tail, I, _Bytes, _Sizes, _Card) -> {refused, I}.

reference_step(rearm, Sizes, _Card) ->
    {ok, 0, Sizes};
reference_step({read, Fn, Addr}, Sizes, #{functions := F}) ->
    is_fn(Fn, F) andalso is_addr(Addr) andalso {ok, 0, Sizes};
reference_step({write, Fn, Addr, Byte}, Sizes, #{functions := F}) ->
    is_fn(Fn, F) andalso is_addr(Addr) andalso is_integer(Byte) andalso Byte >= 0 andalso Byte =< 255
        andalso free(Fn, Addr, 1, fixed) andalso {ok, 0, Sizes};
reference_step({read, Fn, Addr, Len, Mode}, Sizes, #{functions := F}) ->
    is_fn(Fn, F) andalso is_addr(Addr) andalso is_mode(Mode) andalso carried(Len, maps:get(Fn, Sizes, none))
        andalso {ok, Len, Sizes};
reference_step({write, Fn, Addr, Bytes, Mode}, Sizes, #{functions := F}) when is_binary(Bytes) ->
    Len = byte_size(Bytes),
    is_fn(Fn, F) andalso is_addr(Addr) andalso is_mode(Mode) andalso carried(Len, maps:get(Fn, Sizes, none))
        andalso free(Fn, Addr, Len, Mode) andalso {ok, Len, Sizes};
reference_step({block_size, Fn, Size}, Sizes, #{functions := F, largest := L}) ->
    is_fn(Fn, F) andalso is_integer(Size) andalso Size >= 1 andalso Size =< min(2048, L)
        andalso {ok, 0, Sizes#{Fn => Size}};
reference_step(_Step, _Sizes, _Card) ->
    false.

is_fn(Fn, F) -> is_integer(Fn) andalso Fn >= 0 andalso Fn =< F.
is_addr(Addr) -> is_integer(Addr) andalso Addr >= 0 andalso Addr < 16#20000.
is_mode(Mode) -> Mode =:= incr orelse Mode =:= fixed.

%% The wire's 512 bytes in byte mode, at most the function's block size; else 1 to 511
%% whole blocks of it.
carried(Len, Size) when is_integer(Len), Len >= 1 ->
    (Len =< 512 andalso (Size =:= none orelse Len =< Size))
        orelse (is_integer(Size) andalso Len rem Size =:= 0 andalso Len div Size =< 511);
carried(_Len, _Size) -> false.

%% Every byte address a function-0 write reaches, by the 17-bit address, is no host register.
free(0, Addr, Len, incr) -> [] =:= [A || I <- lists:seq(0, Len - 1), A <- [(Addr + I) band 16#1FFFF],
                                         lists:member(A, ?HOST_REGISTERS)];
free(0, Addr, _Len, fixed) -> not lists:member(Addr, ?HOST_REGISTERS);
free(_Fn, _Addr, _Len, _Mode) -> true.

%% Every command an admitted list issues is one the table builds.
issued([], _Sizes) -> ok;
issued([rearm | Rest], Sizes) -> issued(Rest, Sizes);
issued([Step | Rest], Sizes) ->
    {ok, Commands} = ?S:commands(Step, Sizes),
    [{ok, _} = ?W:sdio_plan(Command) || Command <- Commands],
    issued(Rest, case Step of {block_size, Fn, Size} -> Sizes#{Fn => Size}; _ -> Sizes end).

%% The facet's admission of a request from the WiFi domain (erx_sdio:admit/3): any term is
%% refused as badarg but an attach or a run of a reference and a list, which no host here
%% takes, so each is refused as failed; nothing raises.
admit() ->
    Request = case rand:uniform(5) of
                  1 -> attach;
                  2 -> {run, make_ref(), request_steps(rand:uniform(3) - 1)};
                  3 -> {run, word(), [rearm]};
                  4 -> {lists:nth(rand:uniform(3), [run, attach, rearm]), make_ref(), word()};
                  _ -> request_step()
              end,
    Shaped = Request =:= attach orelse (is_tuple(Request) andalso tuple_size(Request) =:= 3
                                        andalso element(1, Request) =:= run
                                        andalso is_reference(element(2, Request))
                                        andalso is_list(element(3, Request))),
    case ?S:admit(Request, self(), state) of
        {refuse, failed, state} when Shaped -> accepted;
        {refuse, badarg, state} when not Shaped -> refused;
        Other -> error({admit, Request, Other})
    end.

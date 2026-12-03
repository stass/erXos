%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% The `sdio` interface's request check, its commands and its facet's admission
%% (docs/design-wifi.md, "The `sdio` interface"): what a list from the WiFi
%% domain may ask of the card, each refusal by name with the index of the step
%% that fails, and the shapes the facet passes to the host.

-module(erx_sdio_tests).

-include_lib("eunit/include/eunit.hrl").

-define(S, erx_sdio).
%% A card of one function, function 1 at 64-byte blocks, behind the legacy controller.
-define(CARD, #{functions => 1, sizes => #{1 => 64}, largest => 1024}).

admitted_list_test() ->
    ?assertEqual(ok, ?S:check([], ?CARD)),
    ?assertEqual(ok, ?S:check([{read, 0, 16#07}, {write, 0, 16#02, 2}, {read, 1, 16#1000},
                               {write, 1, 16#1000, 255}, {read, 1, 0, 128, incr},
                               {write, 1, 0, <<1:(64 * 8)>>, fixed}, {block_size, 1, 512},
                               {read, 1, 0, 1024, incr}, {block_size, 0, 32}, rearm], ?CARD)),
    %% The function enables, interrupt enables and the vendor area are the client's.
    ?assertEqual(ok, ?S:check([{write, 0, R, 1} || R <- [16#02, 16#03, 16#04, 16#F0, 16#FF]], ?CARD)).

refusals_test() ->
    Refused = fun(Steps) -> ?S:check(Steps, ?CARD) end,
    ?assertEqual({error, {0, function}}, Refused([{read, 2, 0}])),
    ?assertEqual({error, {0, malformed}}, Refused([{read, 8, 0}])),
    ?assertEqual({error, {0, malformed}}, Refused([{read, 1, 16#20000}])),
    ?assertEqual({error, {0, malformed}}, Refused([{write, 1, 0, 256}])),
    ?assertEqual({error, {0, malformed}}, Refused([{read, 1, 0, 4, both}])),
    ?assertEqual({error, {0, malformed}}, Refused([{erase, 1}])),
    ?assertEqual({error, {1, malformed}}, Refused([rearm | improper])),
    ?assertEqual({error, {0, malformed}}, Refused(not_a_list)),
    %% The three CMD53 limits: the wire's, the function's, the controller's.
    ?assertEqual({error, {0, length}}, Refused([{read, 1, 0, 0, incr}])),
    ?assertEqual({error, {0, length}}, Refused([{read, 1, 0, 100, incr}])),
    ?assertEqual({error, {0, length}}, Refused([{read, 1, 0, 64 * 512, incr}])),
    ?assertEqual({error, {0, length}}, Refused([{write, 1, 0, <<>>, incr}])),
    ?assertEqual({error, {0, block_size}}, Refused([{block_size, 1, 1025}])),
    ?assertEqual({error, {0, block_size}}, Refused([{block_size, 1, 0}])),
    ?assertEqual({error, {0, block_size}}, Refused([{block_size, 1, 65536}])),
    ?assertEqual({error, {0, function}}, Refused([{block_size, 2, 64}])),
    %% A block size set in the list holds for the steps after it, and only for them.
    ?assertEqual({error, {0, length}}, Refused([{read, 1, 0, 600, incr}, {block_size, 1, 200}])),
    ?assertEqual(ok, Refused([{block_size, 1, 200}, {read, 1, 0, 600, incr}])).

limits_test() ->
    ?assertEqual(ok, ?S:check(lists:duplicate(64, rearm), ?CARD)),
    ?assertEqual({error, {64, steps}}, ?S:check(lists:duplicate(65, rearm), ?CARD)),
    Block = {read, 1, 0, 64 * 256, incr},
    ?assertEqual(ok, ?S:check(lists:duplicate(4, Block), ?CARD)),
    ?assertEqual({error, {4, bytes}}, ?S:check(lists:duplicate(4, Block) ++ [{read, 1, 0, 1, incr}], ?CARD)).

%% No write reaches a register the host's state depends on, by CMD52 or by CMD53, fixed or
%% incrementing, wrapping at the 17-bit address included; reads are free.
host_registers_test() ->
    Host = [16#06, 16#07, 16#0C, 16#0D, 16#10, 16#11, 16#13, 16#15, 16#16]
        ++ [Fn * 16#100 + Low || Fn <- lists:seq(1, 7), Low <- [16#10, 16#11]],
    [?assertEqual({R, {error, {0, register}}}, {R, ?S:check([{write, 0, R, 0}], ?CARD)}) || R <- Host],
    [?assertEqual({R, {error, {0, register}}}, {R, ?S:check([{write, 0, R, <<0>>, fixed}], ?CARD)}) || R <- Host],
    [?assertEqual({R, ok}, {R, ?S:check([{read, 0, R}], ?CARD)}) || R <- Host],
    ?assertEqual({error, {0, register}}, ?S:check([{write, 0, 16#100, <<0:(32 * 8)>>, incr}], ?CARD)),
    ?assertEqual(ok, ?S:check([{write, 0, 16#100, <<0:(16 * 8)>>, incr}], ?CARD)),
    ?assertEqual(ok, ?S:check([{write, 0, 16#112, <<0:(64 * 8)>>, incr}], ?CARD)),
    ?assertEqual({error, {0, register}}, ?S:check([{write, 0, 16#1FFFE, <<0:(16 * 8)>>, incr}], ?CARD)),
    ?assertEqual(ok, ?S:check([{write, 1, 16#110, 0}], ?CARD)).

%% A step's commands: a CMD53 in the mode the block size decides, a block size as the two
%% CMD52 writes of its register.
commands_test() ->
    ?assertEqual({ok, [{extended, read, 1, 4, incr, {bytes, 64}}]}, ?S:commands({read, 1, 4, 64, incr}, #{1 => 64})),
    ?assertEqual({ok, [{extended, read, 1, 4, incr, {blocks, 64, 3}}]},
                 ?S:commands({read, 1, 4, 192, incr}, #{1 => 64})),
    ?assertEqual({ok, [{extended, write, 2, 0, fixed, {blocks, 64, <<0:(128 * 8)>>}}]},
                 ?S:commands({write, 2, 0, <<0:(128 * 8)>>, fixed}, #{2 => 64})),
    ?assertEqual({ok, [{direct, write, 0, 16#210, 0}, {direct, write, 0, 16#211, 2}]},
                 ?S:commands({block_size, 2, 512}, #{})),
    ?assertEqual({error, length}, ?S:commands({read, 1, 4, 600, incr}, #{})),
    ?assertEqual({error, malformed}, ?S:commands(rearm, #{})).

%% The facet passes an attach as the caller's, and a run as it came, to the host it finds by
%% name; while no host is registered it answers failed; any other request is badarg.
admit_test() ->
    Caller = self(),
    Ref = make_ref(),
    ?assertEqual({refuse, failed, s}, ?S:admit(attach, Caller, s)),
    Host = spawn(fun() -> receive stop -> ok end end),
    true = register(erx_sdio_host, Host),
    try
        ?assertEqual({forward, Host, {attach, Caller}, s}, ?S:admit(attach, Caller, s)),
        ?assertEqual({forward, Host, {run, Ref, [rearm]}, s}, ?S:admit({run, Ref, [rearm]}, Caller, s)),
        ?assertEqual({refuse, badarg, s}, ?S:admit({run, not_a_ref, []}, Caller, s)),
        ?assertEqual({refuse, badarg, s}, ?S:admit({run, Ref, not_a_list}, Caller, s)),
        ?assertEqual({refuse, badarg, s}, ?S:admit({attach, Caller}, Caller, s))
    after
        Host ! stop
    end.

interrupt_test() ->
    Ref = make_ref(),
    ?assert(?S:interrupt({erx_origin, 3, {erx_sdio, Ref, interrupt}}, Ref)),
    ?assertNot(?S:interrupt({erx_origin, 3, {erx_sdio, make_ref(), interrupt}}, Ref)),
    ?assertNot(?S:interrupt({erx_sdio, Ref, interrupt}, Ref)).

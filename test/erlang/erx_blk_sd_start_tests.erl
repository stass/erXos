%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% The SD device process's start sequence (docs/design-storage.md, "The SD host
%% controller", The start sequence) over the recording stand-in for the device NIF, whose
%% reads answer as QEMU's raspi4b model reads (docs/research-sdhci-qemu-model.md, findings
%% 2 and 3): the controller's steps all pass and the start issues the card's first command.
%% No interrupt ever arrives, so identification then fails at its step deadline, and init/1
%% logs that to the stand-in log (test/fixtures/erx_log_standin.erl) and returns ignore.

-module(erx_blk_sd_start_tests).

-include_lib("eunit/include/eunit.hrl").
-include("generated/erx_hw_sdhci.hrl").

%% Present state: card inserted and stable, DAT[3:0] and CMD high, no inhibit.
-define(PRESENT, 16#01ff0000).
-define(CAPABILITIES, 16#052134b4).
-define(VERSION, 16#24020000).

start_reaches_the_first_command_test() ->
    erx_device:script(#{present => [?PRESENT], capabilities => [?CAPABILITIES], slotisr_ver => [?VERSION],
                        {control1, clock_int_stable} => [1], {control0, power_on} => [1]}),
    ?assertEqual(ignore, erx_blk_sd:init(#{memory => {object, 0, 1 bsl 20}})),
    Calls = [Op || {_Us, Op} <- erx_device:calls()],
    ?assertMatch([_ | _], [Word || {command, Word} <- Calls]),
    %% The interrupt enables come before the first command.
    {Before, _} = lists:splitwith(fun(Op) -> element(1, Op) =/= command end, Calls),
    ?assert(lists:any(fun(Op) -> Op =:= {write, irpt_en, erx_blk_sd_host:enable_mask()} end, Before)).

%% The start's clock change writes the data timeout counter derived from the timeout clock
%% (erx_blk_sd_host:timeout_counter/2), never 0xE by default: the model's word names 52 MHz,
%% counter 13; a record that gives the timeout clock, as the Pi 4's gives 1 kHz, counter 0.
start_sets_the_derived_timeout_counter_test_() ->
    [?_assertEqual([13], start_counters(#{})),
     ?_assertEqual([0], start_counters(#{timeout_clock => 1000}))].

start_counters(Record) ->
    erx_device:script(#{present => [?PRESENT], capabilities => [?CAPABILITIES], slotisr_ver => [?VERSION],
                        {control1, clock_int_stable} => [1], {control0, power_on} => [1]}),
    ignore = erx_blk_sd:init(Record#{memory => {object, 0, 1 bsl 20}}),
    lists:usort([?ERX_HW_SDHCI_CONTROL1_TIMEOUT_GET(Word)
                 || {_Us, {write, control1, Word}} <- erx_device:calls(),
                    ?ERX_HW_SDHCI_CONTROL1_CLOCK_INT_EN_GET(Word) =:= 1]).

%% A record whose DMA memory holds no queue of one block is refused before the device is
%% opened (docs/design-storage.md, "The SD limit comes from the data path").
no_dma_memory_refused_before_the_device_test() ->
    erx_device:script(#{present => [?PRESENT]}),
    ?assertEqual(ignore, erx_blk_sd:init(#{})),
    ?assertEqual([], erx_device:calls()).

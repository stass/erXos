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
    ?assertEqual(ignore, erx_blk_sd:init(#{role => block, peripheral => sdhci, memory => {object, 0, 1 bsl 20}})),
    Calls = [Op || {_Us, Op} <- erx_device:calls()],
    ?assertMatch([_ | _], [Word || {command, Word} <- Calls]),
    %% The interrupt enables come before the first command.
    {Before, _} = lists:splitwith(fun(Op) -> element(1, Op) =/= command end, Calls),
    ?assert(lists:any(fun(Op) -> Op =:= {write, irpt_en, erx_blk_sd_host:enable_mask()} end, Before)),
    %% The card-detect test level, then its selection, then bus power, which a controller
    %% that sees no card clears (Host Controller 2.2.12, p.63).
    ?assertMatch([{write_field, control0, card_det, 1}, {write_field, control0, force_card, 1},
                  {write_field, control0, power_on, 1}],
                 [Op || {write_field, control0, Field, 1} = Op <- Calls,
                        lists:member(Field, [card_det, force_card, power_on])]).

%% The start's clock change writes the data timeout counter derived from the capabilities
%% word (erx_blk_sd_host:timeout_counter/1), never 0xE by default: the model's word names
%% 52 MHz, counter 13.
start_sets_the_derived_timeout_counter_test() ->
    ?assertEqual([13], start_counters()).

%% EMMC2, a 3.00 controller, takes the 10-bit divider: a capabilities word naming 250 MHz
%% gives the identification clock divisor 626, half of it 0x139, whose high bits go to
%% DIVIDER_HI (Host Controller 2.2.15, pp.68-69).
start_takes_the_ten_bit_divider_test() ->
    erx_device:script(#{present => [?PRESENT], capabilities => [16#0521FAB4], slotisr_ver => [?VERSION],
                        {control1, clock_int_stable} => [1], {control0, power_on} => [1]}),
    ignore = erx_blk_sd:init(#{role => block, peripheral => sdhci, memory => {object, 0, 1 bsl 20}}),
    [Word | _] = [W || {_Us, {write, control1, W}} <- erx_device:calls(),
                       ?ERX_HW_SDHCI_CONTROL1_CLOCK_INT_EN_GET(W) =:= 1],
    ?assertEqual({16#39, 1}, {?ERX_HW_SDHCI_CONTROL1_DIVIDER_GET(Word), ?ERX_HW_SDHCI_CONTROL1_DIVIDER_HI_GET(Word)}).

start_counters() ->
    erx_device:script(#{present => [?PRESENT], capabilities => [?CAPABILITIES], slotisr_ver => [?VERSION],
                        {control1, clock_int_stable} => [1], {control0, power_on} => [1]}),
    ignore = erx_blk_sd:init(#{role => block, peripheral => sdhci, memory => {object, 0, 1 bsl 20}}),
    lists:usort([?ERX_HW_SDHCI_CONTROL1_TIMEOUT_GET(Word)
                 || {_Us, {write, control1, Word}} <- erx_device:calls(),
                    ?ERX_HW_SDHCI_CONTROL1_CLOCK_INT_EN_GET(Word) =:= 1]).

%% A record whose DMA memory holds no queue of one block is refused before the device is
%% opened (docs/design-storage.md, "The SD limit comes from the data path").
no_dma_memory_refused_before_the_device_test() ->
    erx_device:script(#{present => [?PRESENT]}),
    ?assertEqual(ignore, erx_blk_sd:init(#{})),
    ?assertEqual([], erx_device:calls()).

%% A card kept at default speed for its own reason names the input and the values the start
%% read; any other timing adds no line.
default_speed_line_names_the_refusing_input_test() ->
    Register = {register, 16#00000031},
    Line = fun(Timing) -> lists:flatten(erx_blk_sd:default_speed_line(Timing, Register)) end,
    Board = #{current => 200, support => 16#8003, function => 1, version => 0, busy => 0},
    ?assertEqual("SD card at default speed: CMD6 check current 200 mA, group 1 support 8003h, "
                 "function 1, version 0, group 1 busy 0000h; limit 196 mA from the Maximum Current "
                 "Capabilities word 00000031h",
                 Line({default, {card, {check, 196, {ok, Board}}}})),
    ?assertEqual("SD card at default speed: CMD6 check status malformed; limit 800 mA from the "
                 "Maximum Current Capabilities word 000000C8h",
                 lists:flatten(erx_blk_sd:default_speed_line({default, {card, {check, 800, {error, malformed}}}},
                                                             {register, 16#C8}))),
    %% A figure from the platform record names the record, and the word beside it.
    ?assertEqual("SD card at default speed: CMD6 check current 200 mA, group 1 support 8003h, "
                 "function 1, version 0, group 1 busy 0000h; limit 199 mA from the platform record "
                 "(Maximum Current Capabilities word 00000008h)",
                 lists:flatten(erx_blk_sd:default_speed_line({default, {card, {check, 199, {ok, Board}}}},
                                                             {platform, 16#08}))),
    ?assertEqual("SD card at default speed: no switch function, SCR SD_SPEC 0 and CSD command "
                 "classes 5B5h (needs SD_SPEC 1 or more and class 10)",
                 Line({default, {card, {switch_function, 0, 16#5B5}}})),
    ?assertEqual("SD card at default speed: CMD6 set current 200 mA, group 1 support 8003h, "
                 "function 0, version 0, group 1 busy 0000h",
                 Line({default, {refused, Board#{function := 0}}})),
    [?assertEqual(none, erx_blk_sd:default_speed_line(T, Register))
     || T <- [high_speed, {default, host}, {default, restart}]].

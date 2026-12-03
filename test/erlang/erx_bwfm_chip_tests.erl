%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% EUnit cases of erx_bwfm_chip (docs/design-wifi.md, "The ROM and the RAM") and of the
%% bring-up's wait table (docs/design-wifi.md, "Waits"), over synthetic enumeration ROMs
%% built from descriptors as bwfmreg.h:120-163 lays them out.

-module(erx_bwfm_chip_tests).
-include_lib("eunit/include/eunit.hrl").

-define(C, erx_bwfm_chip).
-define(END, <<16#F:32/little>>).
-define(MiB, (1024 * 1024)).

%% A component's two descriptors: the id in bits 19:8 of the first, the wrappers and the
%% revision in the second.
component(Id, Masters, Slaves, Revision) ->
    <<(16#4BF00001 bor (Id bsl 8)):32/little,
      (1 bor (Masters bsl 14) bor (Slaves bsl 19) bor (Revision bsl 24)):32/little>>.

%% An address descriptor of a kind (0 slave, 2 slave wrapper, 3 master wrapper), 4 KiB.
address(Base, Kind) -> <<(Base bor (Kind bsl 6) bor 5):32/little>>.

master_port() -> <<16#3:32/little>>.

%% A core with one slave wrapper: its base, then its wrapper 1 MiB above it.
core(Id, Base) -> [component(Id, 0, 1, 7), address(Base, 0), address(Base + 16#100000, 2)].

rom(Parts) -> iolist_to_binary(Parts).

good() ->
    rom([core(16#800, 16#18000000), core(16#829, 16#18002000),
         [component(16#83E, 1, 0, 3), master_port(), address(16#18003000, 0), address(16#18103000, 3)],
         [component(16#827, 0, 0, 2), address(16#18012000, 0)],
         core(16#812, 16#18001000), core(16#123, 16#18005000), ?END]).

cores_of_a_good_rom_test() ->
    {ok, Cores} = ?C:cores(good()),
    ?assertEqual(#{revision => 7, base => 16#18000000, wrapper => 16#18100000}, maps:get(common, Cores)),
    ?assertEqual(#{revision => 7, base => 16#18002000, wrapper => 16#18102000}, maps:get(sdio, Cores)),
    ?assertEqual(#{revision => 3, base => 16#18003000, wrapper => 16#18103000}, maps:get(arm_cr4, Cores)),
    ?assertEqual(#{revision => 2, base => 16#18012000, wrapper => none}, maps:get(pmu, Cores)),
    ?assertEqual(16#18001000, maps:get(base, maps:get(ieee80211, Cores))),
    ?assertEqual([arm_cr4, common, ieee80211, pmu, sdio], lists:sort(maps:keys(Cores))).

rom_without_an_end_is_refused_test() ->
    Good = good(),
    NoEnd = binary_part(Good, 0, byte_size(Good) - 4),
    ?assertEqual({error, {chip, no_end}}, ?C:cores(NoEnd)),
    ?assertEqual({error, {chip, no_end}}, ?C:cores(<<NoEnd/binary, 0:32>>)).

component_without_its_second_descriptor_is_refused_test() ->
    Lone = <<16#4BF82901:32/little, (address(16#18002000, 0))/binary>>,
    ?assertEqual({error, {chip, component}}, ?C:cores(rom([Lone, ?END]))),
    ?assertEqual({error, {chip, no_end}}, ?C:cores(<<16#4BF82901:32/little>>)).

wide_address_running_past_the_block_is_refused_test() ->
    Wide = <<(16#18002000 bor 16#D):32/little>>,
    ?assertEqual({error, {chip, no_end}}, ?C:cores(rom([component(16#829, 0, 1, 1), Wide]))).

wide_address_skips_its_high_word_test() ->
    %% The high word reads as an end descriptor if it is not skipped.
    Wide = <<(16#18009000 bor 16#D):32/little, 16#F:32/little>>,
    Rom = rom([core(16#800, 16#18000000), core(16#829, 16#18002000), core(16#83E, 16#18003000),
               component(16#812, 0, 1, 1), Wide, address(16#1800A000, 0), address(16#1810A000, 2), ?END]),
    {ok, #{ieee80211 := Core}} = ?C:cores(Rom),
    ?assertEqual(#{revision => 1, base => 16#1800A000, wrapper => 16#1810A000}, Core).

missing_cores_are_refused_test() ->
    Without = fun(Id) -> rom([[core(I, B) || {I, B} <- [{16#800, 16#18000000}, {16#829, 16#18002000},
                                                        {16#83E, 16#18003000}], I =/= Id], ?END]) end,
    ?assertEqual({error, {chip, {missing, common}}}, ?C:cores(Without(16#800))),
    ?assertEqual({error, {chip, {missing, sdio}}}, ?C:cores(Without(16#829))),
    ?assertEqual({error, {chip, {missing, arm_cr4}}}, ?C:cores(Without(16#83E))).

named_core_twice_is_refused_test() ->
    Rom = rom([core(16#800, 16#18000000), core(16#829, 16#18002000), core(16#83E, 16#18003000),
               core(16#829, 16#18006000), ?END]),
    ?assertEqual({error, {chip, {duplicate, sdio}}}, ?C:cores(Rom)).

named_core_without_its_wrapper_is_refused_test() ->
    Rom = rom([core(16#800, 16#18000000), core(16#829, 16#18002000),
               [component(16#83E, 0, 1, 3), address(16#18003000, 0)], ?END]),
    ?assertEqual({error, {chip, address}}, ?C:cores(Rom)).

component_without_wrappers_is_not_a_core_test() ->
    Rom = rom([core(16#800, 16#18000000), core(16#829, 16#18002000),
               [component(16#83E, 0, 0, 3), address(16#18003000, 0)], ?END]),
    ?assertEqual({error, {chip, {missing, arm_cr4}}}, ?C:cores(Rom)).

rom_reads_stay_in_one_window_test() ->
    ?assertEqual({ok, [{16#18109000, 4096}]}, ?C:rom_reads(16#18109000)),
    ?assertEqual({ok, [{16#18107C00, 1024}, {16#18108000, 3072}]}, ?C:rom_reads(16#18107C00)),
    ?assertEqual({error, {chip, rom_pointer}}, ?C:rom_reads(16#18109002)),
    ?assertEqual({error, {chip, rom_pointer}}, ?C:rom_reads(16#FFFFF004)).

rom_reads_property_test() ->
    rand:seed(exsss, {5, 1, 1}),
    lists:foreach(
      fun(_) ->
              Pointer = rand:uniform(1 bsl 30) * 4,
              {ok, Reads} = ?C:rom_reads(Pointer),
              ?assertEqual(4096, lists:sum([L || {_, L} <- Reads])),
              ?assertEqual(Pointer, element(1, hd(Reads))),
              [?assertEqual(A bsr 15, (A + L - 1) bsr 15) || {A, L} <- Reads]
      end, lists:seq(1, 2000)).

ram_size_sums_the_banks_test() ->
    ?assertEqual(2, ?C:banks(16#11)),
    ?assertEqual(30, ?C:banks(16#FFFFFFFF)),
    ?assertEqual(0, ?C:banks(0)),
    %% The 43455's 800 KiB: one bank of 64 blocks of 8 KiB, three of 1 KiB blocks.
    ?assertEqual(800 * 1024, ?C:ram_size([16#3F, 16#200 bor 16#7F, 16#200 bor 16#7F, 16#200 bor 16#1F])),
    ?assertEqual(8192, ?C:ram_size([0])),
    ?assertEqual(1024, ?C:ram_size([16#200])).

ram_size_property_test() ->
    rand:seed(exsss, {5, 1, 2}),
    lists:foreach(
      fun(_) ->
              Cap = rand:uniform(1 bsl 32) - 1,
              Count = ?C:banks(Cap),
              ?assert(Count =< 30),
              Size = ?C:ram_size([rand:uniform(1 bsl 32) - 1 || _ <- lists:seq(1, Count)]),
              ?assert(Size =< 30 * ?MiB),
              ?assert(16#198000 + Size < 1 bsl 32)
      end, lists:seq(1, 5000)),
    ?assertEqual(30 * ?MiB, ?C:ram_size(lists:duplicate(30, 16#7F))).

%% The bring-up's seven waits and their bounds (docs/design-wifi.md, "Waits").
wait_table_names_every_wait_with_its_bound_test() ->
    ?assertEqual(#{f1_ready => 3000, alp => 1000, core_reset => 20, core_release => 20,
                   kso => 1000, ht => 1000, f2_ready => 3000}, erx_abi_waits:wifi()).

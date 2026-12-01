%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% The board probe's decisions (erx_blk_sd_probe): the free range at the card's end, which
%% must never reach into a partition, now or once /data has grown, and the data timeout 0xE gives.
-module(erx_blk_sd_probe_tests).
-include_lib("eunit/include/eunit.hrl").

%% A master boot record with the given {Type, Start, Count} entries, the rest empty.
mbr(Entries) ->
    Rows = << <<0, 0:24, Type, 0:24, Start:32/little, Count:32/little>> || {Type, Start, Count} <- Entries >>,
    <<0:(446 * 8), Rows/binary, 0:((64 - byte_size(Rows)) * 8), 16#55, 16#AA>>.

free_after_the_furthest_entry_test() ->
    %% The extended partition (type 0x0F) ends last, though listed second.
    Mbr = mbr([{16#0C, 8192, 4096}, {16#0F, 2048, 100000}]),
    ?assertEqual({ok, #{first => 102048, sectors => 897952}},
                 erx_blk_sd_probe:free_end(Mbr, 1000000, 0)).

empty_and_zero_length_entries_are_ignored_test() ->
    Mbr = mbr([{0, 2048, 900000}, {16#0C, 2048, 0}, {16#83, 2048, 1000}]),
    ?assertEqual({ok, #{first => 3048, sectors => 996952}},
                 erx_blk_sd_probe:free_end(Mbr, 1000000, 0)).

a_table_reaching_the_end_leaves_nothing_test() ->
    ?assertEqual({error, none_free}, erx_blk_sd_probe:free_end(mbr([{16#0F, 2048, 997952}]), 1000000, 0)).

an_entry_past_the_end_is_refused_test() ->
    ?assertEqual({error, {past_end, 1000001}},
                 erx_blk_sd_probe:free_end(mbr([{16#0F, 2048, 997953}]), 1000000, 0)).

no_entry_is_not_a_free_card_test() ->
    ?assertEqual({error, no_partitions}, erx_blk_sd_probe:free_end(mbr([]), 1000000, 0)).

the_grown_end_bounds_the_range_test() ->
    %% A packed table ends early, but the first boot grows /data to the grown end.
    Mbr = mbr([{16#0C, 8192, 4096}, {16#0F, 2048, 100000}]),
    ?assertEqual({ok, #{first => 999424, sectors => 576}},
                 erx_blk_sd_probe:free_end(Mbr, 1000000, 999424)),
    ?assertEqual({error, none_free}, erx_blk_sd_probe:free_end(Mbr, 1000000, 1000000)).

no_signature_test() ->
    <<Head:510/binary, _:16>> = mbr([{16#0C, 2048, 4096}]),
    ?assertEqual({error, no_signature}, erx_blk_sd_probe:free_end(<<Head/binary, 0, 0>>, 1000000, 0)),
    ?assertEqual({error, no_signature}, erx_blk_sd_probe:free_end(<<1, 2, 3>>, 1000000, 0)).

data_timeout_test() ->
    %% 2^27 periods: at 1 MHz 134.217 s; at 50 MHz 2.684 s; a field of 0 gives nothing.
    ?assertEqual({ok, #{clock_khz => 1000, timeout_us => 134217728}},
                 erx_blk_sd_probe:data_timeout(#{timeout_clk => 1, timeout_clk_unit => 1})),
    ?assertEqual({ok, #{clock_khz => 50000, timeout_us => 2684354}},
                 erx_blk_sd_probe:data_timeout(#{timeout_clk => 50, timeout_clk_unit => 1})),
    ?assertEqual({ok, #{clock_khz => 50, timeout_us => 2684354560}},
                 erx_blk_sd_probe:data_timeout(#{timeout_clk => 50, timeout_clk_unit => 0})),
    ?assertEqual({error, no_timeout_clock},
                 erx_blk_sd_probe:data_timeout(#{timeout_clk => 0, timeout_clk_unit => 1})).

%% A 50 kHz timeout clock: counter 0 times out after 2^13 periods, 163,840 us, and each
%% further counter value doubles the time.
timeout_clock_test_() ->
    [?_assertEqual(50000, erx_blk_sd_probe:timeout_clock_hz(C, 163840 bsl C)) || C <- [0, 1, 2]].

%% A 100 MHz base clock and the divisors 250 (400 kHz) and 4 (25 MHz): 32 reads of 1,138
%% clocks each take 32 x 1,138 x (250 - 4) / 100 us longer at the slow clock, whatever the
%% fixed time both runs share; the same difference doubled is a 50 MHz base clock.
base_clock_test_() ->
    Run = #{blocks => 32, slow_divisor => 250, fast_divisor => 4, fast_us => 7000},
    Delta = 32 * 1138 * 246 div 100,
    [?_assertEqual({ok, 100000401}, erx_blk_sd_probe:base_clock_hz(Run#{slow_us => 7000 + Delta})),
     ?_assertEqual({ok, 50000200}, erx_blk_sd_probe:base_clock_hz(Run#{slow_us => 7000 + 2 * Delta})),
     ?_assertEqual({error, not_slower}, erx_blk_sd_probe:base_clock_hz(Run#{slow_us => 7000}))].

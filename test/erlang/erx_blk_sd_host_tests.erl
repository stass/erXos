%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% EUnit cases of erx_blk_sd_host (docs/design-storage.md, "The SD host
%% controller" and "Verification and testing"): the interrupt decode against
%% the register's bit table, the divider as a property over base clocks and
%% targets, and the transfer exhaustively: every event sequence of every
%% shape of request, explored until the transfer ends, against oracle/3, a
%% statement of what the specification and the design accept at each point.

-module(erx_blk_sd_host_tests).
-include_lib("eunit/include/eunit.hrl").
-include("generated/erx_abi.hrl").
-include("generated/erx_hw_sdhci.hrl").

-define(H, erx_blk_sd_host).
-define(RCA, 16#B368).
-define(ISSUED, 1000).
%% A tick this long after the issue, at the answer bound of the acceptance at 0, fails
%% every issued transfer the exhaustive walk explores; one 100 ms after the issue fails
%% none.
-define(LATE_MS, (?ERX_BLK_ANSWER_MS - ?ISSUED)).

%%% The interrupt word

%% Host Controller 2.2.17-2.2.18 (p.80-86): normal status bits 0-15, error
%% status bits 16-31.
names() ->
    #{0 => command_complete, 1 => transfer_complete, 4 => buffer_write_ready,
      5 => buffer_read_ready, 16 => {error, command_timeout}, 17 => {error, command_crc},
      18 => {error, command_end_bit}, 19 => {error, command_index},
      20 => {error, data_timeout}, 21 => {error, data_crc}, 22 => {error, data_end_bit},
      23 => {error, current_limit}, 24 => {error, auto_cmd}, 25 => {error, adma},
      26 => {error, tuning}, 27 => {error, response}, 28 => {error, {vendor, 28}},
      29 => {error, {vendor, 29}}, 30 => {error, {vendor, 30}}, 31 => {error, {vendor, 31}}}.

decode_none_test() ->
    ?assertEqual(none, ?H:decode(0)),
    ?assertEqual(none, ?H:decode(16#FFFFFFFF)),
    ?assertEqual(none, ?H:decode(-1)),
    ?assertEqual(none, ?H:decode(1 bsl 32)),
    ?assertEqual(none, ?H:decode(nonsense)).

decode_each_bit_test() ->
    lists:foreach(fun(Bit) ->
                          Expected = case maps:find(Bit, names()) of
                                         {ok, Event} -> [Event];
                                         error when Bit =:= 15 -> [{error, error_interrupt}];
                                         error -> []
                                     end,
                          ?assertEqual(Expected, ?H:decode(1 bsl Bit))
                  end, lists:seq(0, 31)).

decode_property_test() ->
    rand:seed(exsss, {20, 26, 1}),
    lists:foreach(
      fun(_) ->
              Word = rand:uniform(16#FFFFFFFE),
              Events = ?H:decode(Word),
              Set = [maps:get(B, names()) || B <- lists:seq(0, 31), Word band (1 bsl B) =/= 0,
                                             maps:is_key(B, names())],
              Errors = [E || {error, _} = E <- Set],
              Summary = [{error, error_interrupt} || Errors =:= [], Word band 16#8000 =/= 0],
              ?assertEqual(lists:sort(Set ++ Summary), lists:sort(Events)),
              %% Errors come before anything acts on the data.
              {Front, _} = lists:split(length(Errors ++ Summary), Events),
              ?assertEqual(lists:sort(Errors ++ Summary), lists:sort(Front))
      end, lists:seq(1, 5000)).

%%% The divider

%% A base clock of Hz on a controller whose version code is Version (Host Controller 2.3.16,
%% p.138: 0 is 1.00, 1 is 2.00, 2 is 3.00).
base(Hz, Version) -> #{hz => Hz, version => Version}.

divider_property_test() ->
    Bases = [1, 2, 3, 400000, 41666666, 50000000, 100000000, 200000000, 250000000, 255000000],
    Targets = fun(Base) ->
                      Exact = [Base div D || D <- [1, 2, 3, 4, 250, 256, 1022, 1023, 2046], Base div D > 0],
                      lists:usort([1, 200000, 400000, 25000000, Base, Base + 1 | Exact]
                                  ++ [T + Delta || T <- Exact, Delta <- [-1, 1], T + Delta > 0])
              end,
    Cases = [{B, T, V} || B <- Bases, T <- Targets(B), V <- [0, 1, 2, 5]],
    lists:foreach(fun divider_case/1, Cases),
    io:format(user, "~ndivider: ~p cases~n", [length(Cases)]).

%% The chosen clock is at most the target and the next smaller divisor the version allows
%% would exceed it; the bits give back half the divisor. Version 3.00 and later divide by
%% every even number up to 2046 (10-bit mode), earlier versions by a power of two up to 256
%% (8-bit mode), whose bits never reach DIVIDER_HI (Host Controller 2.2.15, pp.68-69).
divider_case({Base, Target, Version}) ->
    {Max, Allowed, Smaller} = case Version >= 2 of
                                  true -> {2046, fun(D) -> D rem 2 =:= 0 end, fun(D) -> D - 2 end};
                                  false -> {256, fun(D) -> D band (D - 1) =:= 0 end, fun(D) -> D div 2 end}
                              end,
    case ?H:divider(base(Base, Version), Target) of
        {ok, 1, 0} ->
            ?assert(Target >= Base);
        {ok, Divisor, Bits} ->
            ?assert(Target < Base),
            ?assert(Allowed(Divisor)),
            ?assert(Divisor >= 2 andalso Divisor =< Max),
            ?assert(Base =< Target * Divisor),
            ?assert(Divisor =:= 2 orelse Base > Target * Smaller(Divisor)),
            ?assertEqual(Divisor div 2, ((Bits bsr 8) band 16#FF) bor (((Bits bsr 6) band 3) bsl 8)),
            ?assertEqual(0, Bits band 16#3F),
            ?assert(Version >= 2 orelse Bits band 16#C0 =:= 0);
        {error, too_slow} ->
            ?assert(Base > Target * Max)
    end.

divider_known_values_test() ->
    %% 100 MHz to 400 kHz is 250, half 125; to 25 MHz is 4, half 2.
    ?assertEqual({ok, 250, 125 bsl 8}, ?H:divider(base(100000000, 2), 400000)),
    ?assertEqual({ok, 4, 2 bsl 8}, ?H:divider(base(100000000, 2), 25000000)),
    %% 250 MHz to 400 kHz is 626, half 0x139: 0x39 in DIVIDER and 1 in DIVIDER_HI.
    ?assertEqual({ok, 626, (16#39 bsl 8) bor (1 bsl 6)}, ?H:divider(base(250000000, 2), 400000)),
    ?assertEqual({ok, 2046, (16#FF bsl 8) bor (3 bsl 6)}, ?H:divider(base(2046, 2), 1)),
    ?assertEqual({error, too_slow}, ?H:divider(base(2047, 2), 1)),
    %% A 2.00 controller: 100 MHz to 400 kHz is 256 (80h), to 25 MHz is 4 (02h); from
    %% 250 MHz no setting reaches 400 kHz, the least being 976 kHz.
    ?assertEqual({ok, 256, 16#80 bsl 8}, ?H:divider(base(100000000, 1), 400000)),
    ?assertEqual({ok, 4, 2 bsl 8}, ?H:divider(base(100000000, 1), 25000000)),
    ?assertEqual({error, too_slow}, ?H:divider(base(250000000, 1), 400000)),
    ?assertEqual({ok, 256, 16#80 bsl 8}, ?H:divider(base(250000000, 1), 976563)),
    ?assertEqual({error, bad_clock}, ?H:divider(base(0, 2), 1)),
    ?assertEqual({error, bad_clock}, ?H:divider(100000000, 1)).

%%% The transfer's deadlines

request(Op, Sector, Count) ->
    ?H:new(#{op => Op, sector => Sector, count => Count, capacity => 64, rca => ?RCA,
             accepted => 0}).

%% Every request on every transport has the one issue allowance, blk_issue_allowance_ms
%% (docs/design-storage.md, "Data model"), whatever its operation and length: it is
%% issued until 10 s after its acceptance, and at that moment or after it is answered
%% deadline, untouched.
issued_while_the_one_allowance_fits_test_() ->
    [fun() -> issued_until_the_issue_limit(T) end
     || T <- [request(read, 0, 1), request(write, 0, 1), request(write, 0, 1024),
              ?H:new(flush(off, true)), ?H:new(flush(on, true))]].

flush(Cache, Dirty) ->
    #{op => flush, accepted => 0, cache => Cache, dirty => Dirty}.

issued_until_the_issue_limit(T) ->
    Limit = ?ERX_BLK_ANSWER_MS - ?ERX_BLK_ISSUE_ALLOWANCE_MS,
    ?assertEqual(10000, Limit),
    ?assertEqual(Limit, ?H:deadline(T)),
    ?assertMatch({_, [{issue, _}]}, ?H:step(T, {start, Limit - 1})),
    ?assertMatch({_, [{answer, {error, {device, deadline}}}]}, ?H:step(T, {start, Limit})),
    ?assertMatch({_, []}, ?H:step(T, {tick, Limit - 1})),
    {Done, [{answer, {error, {device, deadline}}}]} = ?H:step(T, {tick, Limit}),
    ?assertEqual(none, ?H:deadline(Done)).

%% An issued request has until blk_answer_ms after its acceptance, however late within
%% the issue limit it was issued: a 1,024-block write issued just before 10 s whose
%% transfer complete never comes fails at 28 s, never before, and so does one issued at
%% once.
issued_answered_by_the_answer_bound_test() ->
    lists:foreach(fun(At) ->
                          {Issued, [{issue, transfer}]} = ?H:step(request(write, 0, 1024), {start, At}),
                          ?assertEqual(28000, ?H:deadline(Issued)),
                          {Moving, []} = ?H:step(Issued, {command_complete, 0}),
                          ?assertMatch({_, []}, ?H:step(Moving, {tick, 27999})),
                          ?assertMatch({_, [{fail, answer_bound}]}, ?H:step(Moving, {tick, 28000}))
                  end, [0, 9999]).

%% Every event is taken at its time, and the deadlines due then decide first: an
%% interrupt that arrives at the answer bound fails the transfer, as a tick then would,
%% and one just before it is the transfer's to judge.
an_event_at_the_answer_bound_finds_it_decided_test() ->
    {Issued, [{issue, transfer}]} = ?H:step(request(read, 0, 1), {start, 0}),
    ?assertMatch({_, [{fail, answer_bound}]}, ?H:step(Issued, {command_complete, 0}, 28000)),
    ?assertNotMatch({_, [{fail, answer_bound}]}, ?H:step(Issued, {command_complete, 0}, 27999)).

%% The card's busy is bounded by the controller's data timeout, not by the allowance: a
%% data timeout in the middle of a 1,024-block write fails the request at that event,
%% long before the answer bound.
a_data_timeout_fails_the_write_at_once_test() ->
    {Issued, [{issue, transfer}]} = ?H:step(request(write, 0, 1024), {start, 0}),
    {Moving, []} = ?H:step(Issued, {command_complete, 0}, 10),
    {Waiting, [await_space]} = ?H:step(Moving, buffer_write_ready, 20),
    {Writing, [{write_block, 0}, await_space]} = ?H:step(Waiting, space, 20),
    [Timeout] = ?H:decode(?ERX_HW_SDHCI_INTERRUPT_DATA_TIMEOUT_MASK bor ?ERX_HW_SDHCI_INTERRUPT_ERROR_MASK),
    {Done, [{fail, {interrupt, data_timeout}}]} = ?H:step(Writing, Timeout, 1500),
    ?assertEqual(none, ?H:deadline(Done)).

%% The request limit is what the record's DMA memory holds: the largest power of two of
%% blocks whose buffer and ADMA2 table, one entry for every 64 blocks, each at whole
%% pages, fit it. 1 MiB gives 1,024: the 2,048-block buffer alone fills it and its table
%% takes a page more. Memory that holds no one-block queue gives 0, which the start refuses.
%% However large the memory, a buffer stays within the device NIF's largest, 1 MiB, the
%% most a programmed-I/O read appends to: 2,048 blocks.
max_sectors_fits_the_dma_memory_test() ->
    Page = ?ERX_PAGE_SIZE,
    ?assertEqual(1024, ?H:max_sectors(1 bsl 20)),
    ?assertEqual(1024, ?H:max_sectors((1 bsl 20) + Page - 1)),
    ?assertEqual(2048, ?H:max_sectors((1 bsl 20) + Page)),
    %% A table page and a buffer page, which holds eight blocks.
    ?assertEqual(8, ?H:max_sectors(2 * Page)),
    ?assertEqual(0, ?H:max_sectors(2 * Page - 1)),
    ?assertEqual(0, ?H:max_sectors(0)),
    ?assertEqual(?ERX_DEVICE_BUFFER_MAX div 512, ?H:max_sectors(16 bsl 20)).

%% Each layer answers before its caller gives up: erx_blk's calls wait
%% blk_call_timeout_ms.
deadlines_below_the_callers_test() ->
    ?assert(?ERX_BLK_ANSWER_MS < ?ERX_BLK_CALL_TIMEOUT_MS).

%%% The transfer, exhaustively

%% The events the exploration offers at every point.
alphabet() ->
    [{command_complete, 16#900}, {command_complete, 16#E00}, {command_complete, 1 bsl 19},
     {command_complete, 1 bsl 31}, {command_complete, -1},
     buffer_read_ready, buffer_write_ready, space,
     {transfer_complete, 16#900}, {transfer_complete, 16#80000900},
     {transfer_complete, 16#80080900}, {transfer_complete, 1 bsl 33},
     {error, data_crc}, {error, auto_cmd}, {tick, ?ISSUED + 100}, {tick, ?ISSUED + ?LATE_MS},
     {start, ?ISSUED}, nonsense].

%% What the specification and the design accept, as a script of the events
%% a good transfer sees: the command's R1, one buffer event per block,
%% transfer complete with Auto CMD12's R1, and after a write CMD13's R1.
script(read, Count) -> [command] ++ lists:duplicate(Count, block) ++ [transfer];
script(write, Count) -> [command] ++ lists:duplicate(Count, block) ++ [transfer, status].

%% {continue, Actions} or fail, for Event where the script expects What.
oracle(_Shape, _What, {tick, Now}) when Now - ?ISSUED < ?LATE_MS -> {continue, []};
oracle(_Shape, _What, {tick, _}) -> fail;
oracle(_Shape, _What, {error, _}) -> fail;
oracle(_Shape, command, {command_complete, R1}) ->
    case no_error(R1) of
        true -> {continue, []};
        false -> fail
    end;
oracle({read, _, _, _Moved}, block, buffer_read_ready) -> {continue, [read_block]};
%% A write's block goes in only at space, Buffer Write Enable read set; its interrupt only
%% asks for the read, and one after the last block is ignored (Host Controller 1.7).
oracle({write, _, _, _Moved}, block, buffer_write_ready) -> {stay, [await_space]};
oracle({write, Count, _, Moved}, block, space) ->
    {continue, [{write_block, Moved} | [await_space || Moved + 1 < Count]]};
oracle({write, Count, _, Count}, transfer, buffer_write_ready) -> {stay, []};
oracle({Op, Count, Last, _}, transfer, {transfer_complete, Auto}) ->
    %% Auto CMD12 runs only after more than one block; out of range alone
    %% is no error on a CMD18 that ended at the last sector (p.52).
    Ignored = case {Op, Last} of {read, true} -> 1 bsl 31; _ -> 0 end,
    Ok = Count =:= 1 orelse (is_integer(Auto) andalso no_error(Auto band bnot Ignored)),
    case {Ok, Op} of
        {true, read} -> {continue, [{answer, ok}]};
        {true, write} -> {continue, [{issue, status}]};
        {false, _} -> fail
    end;
oracle(_Shape, status, {command_complete, R1}) ->
    %% CMD13: no error, the transfer state and ready for data (p.54).
    case no_error(R1) andalso (R1 bsr 9) band 15 =:= 4 andalso R1 band 16#100 =/= 0 of
        true -> {continue, [{answer, ok}]};
        false -> fail
    end;
oracle(_Shape, _What, _Event) ->
    fail.

no_error(R1) ->
    is_integer(R1) andalso R1 >= 0 andalso R1 =< 16#FFFFFFFF andalso
        R1 band erx_blk_sd_card:r1_error_mask() =:= 0.

every_transfer_sequence_test_() ->
    {timeout, 120,
     fun() ->
             Shapes = [{Op, Sector, Count} || Op <- [read, write], Count <- [1, 2, 3],
                                              Sector <- [0, 64 - Count]],
             Nodes = lists:sum([explore(Op, Sector, Count) || {Op, Sector, Count} <- Shapes]),
             io:format(user, "~ntransfer: ~p shapes, ~p event sequences~n",
                       [length(Shapes), Nodes])
     end}.

explore(Op, Sector, Count) ->
    {T, [{issue, transfer}]} = ?H:step(request(Op, Sector, Count), {start, ?ISSUED}),
    Last = Sector + Count =:= 64,
    walk(T, {Op, Count, Last}, script(Op, Count), 0, [], 2).

%% Every event at this point; a sequence ends when the transfer ends, and
%% early ticks are offered at most Ticks times in a row so the walk ends.
walk(T, Shape, Script, Moved, Path, Ticks) ->
    lists:sum([visit(T, Shape, Script, Moved, Path, Ticks, E) || E <- alphabet(),
                                                                 Ticks > 0 orelse not early(E)]).

early({tick, Now}) -> Now - ?ISSUED < ?LATE_MS;
early(_) -> false.

visit(T, {Op, Count, Last} = Shape, [What | Rest] = Script, Moved, Path, Ticks, Event) ->
    Path1 = [Event | Path],
    {T1, Actions} = ?H:step(T, Event),
    case {oracle({Op, Count, Last, Moved}, What, Event), Actions} of
        {fail, [{fail, _}]} ->
            ?assertEqual(done, ?H:phase(T1)),
            1;
        {{stay, Expected}, Expected} when Ticks > 0 ->
            1 + walk(T1, Shape, Script, Moved, Path1, Ticks - 1);
        {{stay, Expected}, Expected} ->
            1;
        {{continue, Expected}, Expected} ->
            case early(Event) of
                true ->
                    1 + walk(T1, Shape, Script, Moved, Path1, Ticks - 1);
                false ->
                    Moved1 = case What of block -> Moved + 1; _ -> Moved end,
                    1 + next(T1, Shape, Rest, Moved1, Path1)
            end;
        Mismatch ->
            error({disagrees, lists:reverse(Path1), Shape, Mismatch})
    end.

next(T, _Shape, [], _Moved, _Path) ->
    ?assertEqual(done, ?H:phase(T)),
    lists:foreach(fun(E) -> ?assertMatch({_, []}, ?H:step(T, E)) end, alphabet()),
    0;
next(T, Shape, Script, Moved, Path) ->
    walk(T, Shape, Script, Moved, Path, 2).

%%% The Auto CMD12 rule, by name

out_of_range_on_the_last_sector_of_a_multi_block_read_is_ignored_test() ->
    ?assertEqual([{answer, ok}], finish(read, 62, 2, 16#80000900)).

out_of_range_elsewhere_fails_the_transfer_test() ->
    ?assertMatch([{fail, {auto_cmd12, _}}], finish(read, 0, 2, 16#80000900)),
    ?assertMatch([{fail, {auto_cmd12, _}}], finish(write, 62, 2, 16#80000900)),
    ?assertMatch([{fail, {auto_cmd12, _}}], finish(read, 62, 2, 16#80080900)).

finish(Op, Sector, Count, Auto) ->
    {T0, _} = ?H:step(request(Op, Sector, Count), {start, ?ISSUED}),
    {T1, []} = ?H:step(T0, {command_complete, 16#900}),
    Ready = case Op of read -> buffer_read_ready; write -> space end,
    T2 = lists:foldl(fun(_, T) -> element(1, ?H:step(T, Ready)) end, T1, lists:seq(1, Count)),
    element(2, ?H:step(T2, {transfer_complete, Auto})).

%%% The 1.8 V refusal

%% Host control 2's 1.8 V signalling enable, bit 3 of the register at 0x3E,
%% is bit 19 of the control2 word; it alone refuses the start.
signalling_test() ->
    ?assertEqual({error, needs_power_cycle}, ?H:signalling(1 bsl 19)),
    ?assertEqual({error, needs_power_cycle}, ?H:signalling(16#FFFFFFFF)),
    ?assertEqual(ok, ?H:signalling(16#FFFFFFFF band bnot (1 bsl 19))),
    ?assertEqual(ok, ?H:signalling(0)),
    ?assertEqual({error, malformed}, ?H:signalling(1 bsl 32)).

%%% The write-back, the enables and the register decisions

%% Bits 0-7 and 16-31 are one to clear; 8-12 and 15 follow their sources, 13-14 are
%% reserved (Host Controller 2.2.18-2.2.19, p.76-85).
ack_and_enable_masks_test() ->
    ?assertEqual(16#FFFF00FF, ?H:ack_mask()),
    ?assertEqual(16#FFFF0033, ?H:enable_mask()).

decode_response_and_vendor_bits_test() ->
    ?assertEqual([{error, response}], ?H:decode(1 bsl 27)),
    ?assertEqual([{error, {vendor, 28}}, {error, {vendor, 31}}], ?H:decode((1 bsl 28) bor (1 bsl 31))).

inhibited_test_() ->
    [?_assertNot(?H:inhibited(0, false)),
     ?_assertNot(?H:inhibited(0, true)),
     ?_assert(?H:inhibited(1, false)),
     ?_assertNot(?H:inhibited(2, false)),
     ?_assert(?H:inhibited(2, true)),
     ?_assert(?H:inhibited(-1, false)),
     ?_assert(?H:inhibited(nonsense, false))].

dat0_test_() ->
    [?_assert(?H:dat0_high(16#01ff0000)),
     ?_assertNot(?H:dat0_high(16#01ef0000)),
     ?_assertNot(?H:dat0_high(1 bsl 32))].

base_clock_test_() ->
    %% The model's capabilities word: base clock 52 MHz (research-sdhci-qemu-model.md).
    [?_assertEqual({ok, 52000000}, ?H:base_clock(16#052134b4, undefined)),
     ?_assertEqual({ok, 100000000}, ?H:base_clock(16#052100b4, 100000000)),
     ?_assertEqual({error, no_base_clock}, ?H:base_clock(16#052100b4, undefined)),
     ?_assertEqual({error, no_base_clock}, ?H:base_clock(16#052100b4, 0)),
     ?_assertEqual({error, no_base_clock}, ?H:base_clock(-1, undefined))].

%% The data timeout counter (erx_blk_sd_host:timeout_counter/1) for every timeout clock the
%% capabilities word can name, its 6-bit field in kHz or MHz: the counter is the smallest
%% whose interval exceeds the 1 s longest busy, and the interval is the counter's
%% 2^(13 + C) periods.
timeout_counter_exhaustive_test_() ->
    Words = [(Unit bsl 7) bor Field || Unit <- [0, 1], Field <- lists:seq(1, 63)],
    [?_assertEqual(ok, smallest_above_a_second(?H:timeout_counter(W), word_hz(W))) || W <- Words].

word_hz(Word) when Word band 16#80 =:= 0 -> (Word band 16#3F) * 1000;
word_hz(Word) -> (Word band 16#3F) * 1000000.

%% The counter's property, stated apart from the implementation: 2^(13 + C) periods of Hz
%% exceed 1 s and 2^(12 + C) do not, unless C is 0.
smallest_above_a_second({ok, {C, Us}}, Hz) when C >= 0, C =< 14 ->
    Above = (1 bsl (13 + C)) > Hz,
    Smallest = C =:= 0 orelse (1 bsl (12 + C)) =< Hz,
    case {Above, Smallest, Us =:= (1 bsl (13 + C)) * 1000000 div Hz} of
        {true, true, true} -> ok;
        Wrong -> {Hz, C, Us, Wrong}
    end;
smallest_above_a_second(Other, Hz) ->
    {Hz, Other}.

timeout_counter_test_() ->
    %% The Pi 4's word names 50 kHz: counter 3, 1.31 s by the word, 65.5 s at the 1 kHz
    %% the board times (research-sd-board-probe.md), where the answer bound ends a
    %% stuck busy (docs/design-storage.md, "Data model").
    [?_assertEqual({ok, {3, 1310720}}, ?H:timeout_counter(16#45EE6432)),
     %% The QEMU model's word names 52 MHz.
     ?_assertEqual({ok, {13, 1290555}}, ?H:timeout_counter(16#052134b4)),
     ?_assertEqual({error, {timeout_clock, none}}, ?H:timeout_counter(16#45EE6400)),
     ?_assertEqual({error, {timeout_clock, none}}, ?H:timeout_counter(-1))].

version_test_() ->
    %% The model's host version word reads 3.00 (research-sdhci-qemu-model.md).
    [?_assertEqual(ok, ?H:version(16#24020000)),
     ?_assertEqual(ok, ?H:version(16#00050000)),
     ?_assertEqual({error, {version, 1}}, ?H:version(16#00010000)),
     ?_assertEqual({error, {version, malformed}}, ?H:version(nonsense))].

%% A flush with the cache off is CMD13 alone, answered as a write's status.
flush_test_() ->
    New = ?H:new(flush(off, true)),
    {Issued, Issue} = ?H:step(New, {start, ?ISSUED}),
    [?_assertEqual([{issue, status}], Issue),
     ?_assertEqual(?ERX_BLK_ANSWER_MS, ?H:deadline(Issued)),
     ?_assertMatch({_, [{answer, ok}]}, ?H:step(Issued, {command_complete, 16#900})),
     ?_assertMatch({_, [{fail, {not_ready, _}}]}, ?H:step(Issued, {command_complete, 16#800})),
     ?_assertMatch({_, [{fail, {interrupt, command_timeout}}]}, ?H:step(Issued, {error, command_timeout})),
     ?_assertMatch({_, [{fail, {unexpected, status, buffer_read_ready}}]}, ?H:step(Issued, buffer_read_ready))].

%% A flush with nothing written since the last is answered at once, with no command,
%% whether the cache is on or off.
clean_flush_is_skipped_test_() ->
    [?_assertMatch({_, [{answer, ok}]}, ?H:step(?H:new(flush(Cache, false)), {start, ?ISSUED}))
     || Cache <- [on, off]].

%% Steps a transfer through Events, collecting every action.
steps(T, Events) ->
    lists:foldl(fun(Event, {T0, Acc}) -> {T1, A} = ?H:step(T0, Event), {T1, Acc ++ A} end,
                {T, []}, Events).

cache_flush() ->
    {T, [{issue, transfer}]} = ?H:step(?H:new(flush(on, true)), {start, ?ISSUED}),
    T.

%% The Performance Enhancement register set as a poll reads it, Flush Cache (byte 261)
%% set or clear (Table 5-30, p.268-269).
polled(Flushing) ->
    {polled, <<0:(261 * 8), (case Flushing of true -> 1; false -> 0 end), 0:(250 * 8)>>}.

cache_flush_write() ->
    [{command_complete, 16#900}, buffer_write_ready, {transfer_complete, 0}].

cache_flush_poll(Flushing) ->
    [{command_complete, 16#900}, buffer_read_ready, polled(Flushing), {transfer_complete, 0}].

%% With the cache on, a flush writes Flush Cache (the job's CMD49 and its block), then reads
%% the register set until the card clears the bit; each block read is handed back as
%% {polled, Block}, and only a clear bit answers the flush.
cache_flush_test() ->
    Events = cache_flush_write() ++ cache_flush_poll(true) ++ cache_flush_poll(true)
        ++ cache_flush_poll(false),
    {_, Actions} = steps(cache_flush(), Events),
    ?assertEqual([{write_block, 0}, {issue, poll}, read_poll, {issue, poll}, read_poll,
                  {issue, poll}, read_poll, {answer, ok}], Actions).

%% A cache flush keeps the transport contract's deadlines: it is issued only before the
%% issue limit, blk_answer_ms less the one issue allowance, as every request is, and once
%% issued it fails at the answer bound, however long the card keeps the bit set.
cache_flush_deadlines_test() ->
    Waiting = ?H:new(flush(on, true)),
    Limit = ?ERX_BLK_ANSWER_MS - ?ERX_BLK_ISSUE_ALLOWANCE_MS,
    ?assertEqual(Limit, ?H:deadline(Waiting)),
    ?assertMatch({_, [{answer, {error, {device, deadline}}}]}, ?H:step(Waiting, {start, Limit})),
    {Polling, _} = steps(cache_flush(), cache_flush_write() ++ cache_flush_poll(true)),
    ?assertEqual(?ERX_BLK_ANSWER_MS, ?H:deadline(Polling)),
    ?assertMatch({_, []}, ?H:step(Polling, {tick, ?ERX_BLK_ANSWER_MS - 1})),
    ?assertMatch({_, [{fail, answer_bound}]}, ?H:step(Polling, {tick, ?ERX_BLK_ANSWER_MS})).

%% A poll whose block does not parse, an R1 with an error bit, or a write's transfer
%% complete before its block fails the flush.
cache_flush_errors_test_() ->
    [?_assertMatch({_, [_, _, _, {fail, {poll, malformed}}]},
                   steps(cache_flush(), cache_flush_write()
                         ++ [{command_complete, 16#900}, buffer_read_ready, {polled, <<1, 2>>}])),
     ?_assertMatch({_, [{fail, {r1, _}}]}, steps(cache_flush(), [{command_complete, 1 bsl 31}])),
     ?_assertMatch({_, [{fail, {unexpected, flush_block, transfer_complete}}]},
                   steps(cache_flush(), [{command_complete, 16#900}, {transfer_complete, 0}]))].

%% A write marks the card dirty as it is issued; only a flush answered ok cleans it, so a
%% flush behind a write is never skipped.
dirty_test_() ->
    [?_assert(?H:dirty(false, {issued, write})),
     ?_assertNot(?H:dirty(false, {issued, read})),
     ?_assertNot(?H:dirty(false, {issued, flush})),
     ?_assertNot(?H:dirty(true, {answered, flush, ok})),
     ?_assert(?H:dirty(true, {answered, flush, {error, {device, deadline}}})),
     ?_assert(?H:dirty(true, {answered, write, ok})),
     ?_assert(?H:dirty(true, {answered, read, ok}))].

%% spaced/2 makes its write and leaves at least 6 us between two writes.
spaced_test() ->
    Self = self(),
    Write = fun() -> Self ! {wrote, erlang:monotonic_time(microsecond)}, ok end,
    Regs = erx_blk_sd_regs:spaced(erx_blk_sd_regs:spaced(regs(), Write), Write),
    ?assertEqual(dev, erx_blk_sd_regs:device(Regs)),
    First = receive {wrote, T1} -> T1 end,
    Second = receive {wrote, T2} -> T2 end,
    ?assert(Second - First >= 6).

%%% One identification command's wait

%% The words of a command, one list per `interrupt` word, through command_step/2: the
%% actions in order and the end, done or the failure.
words(Shape, Words) ->
    words(?H:command(Shape), Words, []).

words(_C, [], Actions) -> {waiting, lists:reverse(Actions)};
words(C, [Word | Rest], Actions) ->
    case ?H:command_step(C, Word) of
        {continue, More, Next} -> words(Next, Rest, lists:reverse(More, Actions));
        {done, More} when Rest =:= [] -> {done, lists:reverse(Actions, More)};
        {done, _More} -> {done_early, Rest};
        {fail, Event} -> {fail, Event}
    end.

-define(R1, #{response => r1, data => none}).
-define(R1B, #{response => r1b, data => none}).
-define(READ, #{response => r1, data => {read, 8, 1}}).
-define(WRITE, #{response => r1, data => {write, 512, 1}}).

%% Command complete and the data track's events in either order, in one word or several,
%% as FreeBSD's sdhci_finish_command and sdhci_finish_data take them (sdhci.c:1921-1923,
%% 2057-2059).
command_tracks_in_either_order_test_() ->
    [?_assertEqual({done, [read_response]}, words(?R1B, [[command_complete], [transfer_complete]])),
     ?_assertEqual({done, [read_response]}, words(?R1B, [[transfer_complete], [command_complete]])),
     ?_assertEqual({done, [read_response]}, words(?R1B, [[command_complete, transfer_complete]])),
     ?_assertEqual({waiting, [read_response]}, words(?R1B, [[command_complete]])),
     ?_assertEqual({done, [read_block, read_response]},
                   words(?READ, [[buffer_read_ready], [command_complete], [transfer_complete]])),
     ?_assertEqual({done, [read_response, read_block]},
                   words(?READ, [[command_complete, buffer_read_ready], [transfer_complete]])),
     ?_assertEqual({done, [read_response, write_block]},
                   words(?WRITE, [[command_complete], [buffer_write_ready], [transfer_complete]]))].

%% A data event of a command with neither data nor busy is not its own and is ignored
%% (sdhci.c:2242-2249); one out of its track's order, a second command complete, or a
%% buffer event of a busy command fails the command (sdhci.c:2254-2260).
command_foreign_and_unexpected_events_test_() ->
    [?_assertEqual({done, [read_response]}, words(?R1, [[command_complete, transfer_complete]])),
     ?_assertEqual({done, [read_response]}, words(?R1, [[transfer_complete], [command_complete]])),
     ?_assertEqual({fail, {error, {unexpected, [command_complete, buffer_read_ready, transfer_complete],
                                   transfer_complete}}},
                   words(?READ, [[transfer_complete]])),
     ?_assertEqual({fail, {error, {unexpected, [transfer_complete], buffer_read_ready}}},
                   words(?R1B, [[command_complete, buffer_read_ready]])),
     ?_assertEqual({fail, {error, {unexpected, [transfer_complete], command_complete}}},
                   words(?R1B, [[command_complete], [command_complete]]))].

%% Error bits fail the word before its other events act; a command timeout alone is the
%% card core's timeout.
command_errors_test_() ->
    [?_assertEqual({fail, timeout}, words(?R1, [[{error, command_timeout}]])),
     ?_assertEqual({fail, {error, {interrupt, [command_timeout, command_crc]}}},
                   words(?R1, [[{error, command_timeout}, {error, command_crc}, command_complete]])),
     ?_assertEqual({fail, {error, {interrupt, [data_crc]}}},
                   words(?READ, [[command_complete], [{error, data_crc}, buffer_read_ready]]))].

%% Every decoded word on every shape ends in done, continue or fail, never a crash.
command_every_word_test() ->
    Shapes = [#{response => none, data => none}, ?R1, ?R1B, #{response => r2, data => none}, ?READ, ?WRITE],
    Words = [?H:decode(W) || W <- lists:seq(1, 16#FF) ++ [1 bsl B || B <- lists:seq(8, 31)]],
    lists:foreach(fun(Shape) ->
                          lists:foreach(fun(Word) -> ended(?H:command_step(?H:command(Shape), Word)) end,
                                        Words)
                  end, Shapes).

ended({continue, Actions, _C}) when is_list(Actions) -> ok;
ended({done, Actions}) when is_list(Actions) -> ok;
ended({fail, _Event}) -> ok.

%% A handle on EMMC2's record, opened through the device stand-in.
regs() ->
    {ok, Regs} = erx_blk_sd_regs:open(#{role => block, peripheral => sdhci}),
    Regs.

%%% High speed's inputs and the write's space

%% Bit 21 of capabilities, the 3.3 V supply in 4 mA steps and HISPD of control0 as step 1
%% reads it, before the reset for all (design, "High speed", inputs 1 and 2), with no
%% figure in the platform record.
timing_test() ->
    Hispd = ?ERX_HW_SDHCI_CONTROL0_HISPD_MASK,
    Can = ?ERX_HW_SDHCI_CAPABILITIES_CAN_DO_HISPD_MASK,
    ?assertEqual({high_speed, 800}, ?H:timing(Can, 16#C8, 0, undefined)),
    ?assertEqual({high_speed, 4}, ?H:timing(Can, 16#FFFF01, 0, undefined)),
    ?assertEqual({default, host}, ?H:timing(0, 16#C8, 0, undefined)),
    ?assertEqual({default, host}, ?H:timing(Can, 16#FFFF00, 0, undefined)),
    ?assertEqual({default, restart}, ?H:timing(Can, 16#C8, Hispd, undefined)),
    ?assertEqual({default, host}, ?H:timing(Can, -1, 0, undefined)).

%% The platform record's figure for the slot's 3.3 V supply decides over the register, a
%% nonzero one (the Pi 4's 8 steps, 32 mA) as much as 0; without a figure the register
%% decides. The figure never offers what the controller does not: bit 21 clear, or the
%% enable found set, still decide.
the_platform_figure_overrides_the_register_test() ->
    Can = ?ERX_HW_SDHCI_CAPABILITIES_CAN_DO_HISPD_MASK,
    ?assertEqual({platform, 200}, ?H:supply(16#08, 200)),
    ?assertEqual({register, 32}, ?H:supply(16#08, undefined)),
    ?assertEqual({high_speed, 200}, ?H:timing(Can, 16#08, 0, 200)),
    ?assertEqual({high_speed, 199}, ?H:timing(Can, 16#08, 0, 199)),
    ?assertEqual({high_speed, 32}, ?H:timing(Can, 16#08, 0, undefined)),
    ?assertEqual({high_speed, 200}, ?H:timing(Can, 0, 0, 200)),
    ?assertEqual({default, host}, ?H:timing(0, 16#08, 0, 200)),
    ?assertEqual({default, restart}, ?H:timing(Can, 16#08, ?ERX_HW_SDHCI_CONTROL0_HISPD_MASK, 200)).

write_space_test() ->
    ?assert(?H:write_space(?ERX_HW_SDHCI_PRESENT_SPACE_AVAILABLE_MASK)),
    ?assertNot(?H:write_space(bnot ?ERX_HW_SDHCI_PRESENT_SPACE_AVAILABLE_MASK band 16#FFFFFFFF)),
    ?assertNot(?H:write_space(nonsense)).

%% A write's blocks back to back: each block's space read follows the block before it
%% without an interrupt, and an interrupt only asks for the read.
write_blocks_follow_each_other_test() ->
    {T0, [{issue, transfer}]} = ?H:step(request(write, 0, 3), {start, 0}),
    {T1, []} = ?H:step(T0, {command_complete, 16#900}),
    {T1, [await_space]} = ?H:step(T1, buffer_write_ready),
    {T2, [{write_block, 0}, await_space]} = ?H:step(T1, space),
    {T3, [{write_block, 1}, await_space]} = ?H:step(T2, space),
    {T4, [{write_block, 2}]} = ?H:step(T3, space),
    ?assertEqual({T4, []}, ?H:step(T4, buffer_write_ready)),
    ?assertMatch({_, [{fail, {unexpected, data, space}}]}, ?H:step(T4, space)),
    ?assertMatch({_, [{issue, status}]}, ?H:step(T4, {transfer_complete, 16#900})).

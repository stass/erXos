%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% EUnit cases of erx_blk_sd_card, the SD card's identification and parsers
%% (docs/design-storage.md, "The SD host controller" and "Verification and
%% testing"). Identification runs against erx_blk_sd_card_model, a card
%% written from the specification, over a matrix of cards whose outcome
%% expected/1 states from the card's parameters alone; then every state the
%% runs reached is given every event of a fixed alphabet. The parsers are
%% checked on known values and by properties over their fields.

-module(erx_blk_sd_card_tests).
-include_lib("eunit/include/eunit.hrl").

-define(M, erx_blk_sd_card_model).
-define(EVENT_BUDGET, 5000).
-define(R1_ERROR_BITS, [31, 30, 29, 28, 27, 26, 24, 23, 22, 21, 20, 19, 16, 15, 3]).
-define(R1_PHASES, [app_inquiry, app_init, select, blocklen, app_scr, app_bus, bus,
                    app_status, flush_write, disable_write, enable_write]).
-define(DATA_PHASES, [scr, sd_status, gi_page0, gi_page1, pe_read, flush_poll, disable_check, enable_check]).
-define(ALL_PHASES, [go_idle_1, if_cond_1, app_inquiry, op_inquiry, go_idle_2, if_cond_2,
                     app_init, op_init, all_send_cid, send_rca, send_csd, select, blocklen,
                     app_scr, scr, app_bus, bus, app_status, sd_status, gi_page0, gi_page1,
                     pe_read, flush_write, flush_poll, disable_write, disable_check,
                     enable_write, enable_check, finished]).

%%% Running identification against the model

%% A card's parameters, with csd_fields turned into its CSD.
card(Params) ->
    Csd = case maps:get(csd_fields, Params, {1, 9, 8191}) of
              {0, Len, CSize, Mult} -> ?M:csd_v1(Len, CSize, Mult);
              {1, 9, CSize} -> ?M:csd_v2(CSize)
          end,
    ?M:card(maps:merge(#{csd => Csd}, maps:without([csd_fields, gi_kind, want, timing], Params))).

%% Runs identification to its end: {Outcome, Actions, Card, States}, States
%% each state with the phase it was in when an event reached it.
run(Params) ->
    {State, Actions} = erx_blk_sd_card:start(#{cache => maps:get(want, Params, false),
                                               timing => maps:get(timing, Params, {default, host})}),
    loop(Actions, State, card(Params), [], [], ?EVENT_BUDGET).

loop(_Actions, _State, _Card, _Seen, _States, 0) ->
    error(event_budget_spent);
loop(Actions, State, Card, Seen, States, Budget) ->
    lists:foreach(fun valid_action/1, Actions),
    Seen1 = Seen ++ Actions,
    case lists:last(Actions) of
        {issue, Step} ->
            [] = [A || A <- lists:droplast(Actions), element(1, A) =:= issue],
            {Event, Card1} = ?M:command(Step, Card),
            {State1, Next} = erx_blk_sd_card:step(State, Event),
            loop(Next, State1, Card1, Seen1, [State | States], Budget - 1);
        {identified, _} = Done ->
            {Done, Seen1, Card, lists:reverse([State | States])};
        {refuse, _} = Done ->
            {Done, Seen1, Card, lists:reverse([State | States])};
        {fail, _} = Done ->
            {Done, Seen1, Card, lists:reverse([State | States])}
    end.

valid_action({issue, {Kind, Index, Arg}}) when (Kind =:= cmd orelse Kind =:= acmd),
                                               Index >= 0, Index < 64, Arg >= 0,
                                               Arg =< 16#FFFFFFFF -> ok;
valid_action({issue, {Kind, Index, Arg, {read, N}}}) when (Kind =:= cmd orelse Kind =:= acmd),
                                                          Index >= 0, Index < 64, Arg >= 0,
                                                          Arg =< 16#FFFFFFFF, N > 0 -> ok;
valid_action({issue, {cmd, 49, Arg, {write, Block}}}) when Arg >= 0, Arg =< 16#FFFFFFFF,
                                                           byte_size(Block) =:= 512 -> ok;
valid_action({reset, Line}) when Line =:= cmd; Line =:= dat -> ok;
valid_action({wait, Ms}) when is_integer(Ms), Ms > 0 -> ok;
valid_action({bus_width, 4}) -> ok;
valid_action({clock, 25000000}) -> ok;
valid_action({clock, 50000000}) -> ok;
valid_action(high_speed) -> ok;
valid_action({fail, {Phase, _}}) when is_atom(Phase) -> ok;
valid_action({identified, #{sectors := S}}) when is_integer(S), S > 0 -> ok;
valid_action({refuse, {Phase, _}}) when is_atom(Phase) -> ok.

%%% The oracle: what the specification and the design say a card's
%%% identification ends in, from its parameters alone.

expected(Params) ->
    P = maps:merge(#{version => 2, hc => true, window => 16#FF8000, busy => 3, rca => 16#B368,
                     csd_fields => {1, 9, 8191}, locked => false, scr => ?M:scr(5, false),
                     status => ?M:sd_status(false), cache_on => false, flush_reads => 2,
                     disable_sticks => false, second_cmd8 => same, gi_kind => ok,
                     want => false, cache_support => true},
                   Params),
    #{version := Version, hc := Hc, window := Window, busy := Busy, rca := Rca,
      csd_fields := Fields, locked := Locked, scr := Scr, status := Status,
      cache_on := On, flush_reads := Reads, disable_sticks := Sticks,
      second_cmd8 := Second, gi_kind := GiKind, want := Want, cache_support := Support} = P,
    <<_:12, Widths:4, _:13, Ext:1, _/bitstring>> = Scr,
    <<_:181, Cache:1, _/bitstring>> = Status,
    GiPhase = case GiKind of long -> gi_page1; _ -> gi_page0 end,
    Capacity = capacity(Hc, Fields),
    if
        Window band 16#300000 =:= 0 -> {refused, op_inquiry};
        Version =:= 2, Second =:= flip -> {refused, if_cond_2};
        Version =:= 1, Hc; Busy >= 1000 -> {refused, op_init};
        Rca =:= 0 -> {refused, send_rca};
        Capacity =:= refused -> {refused, send_csd};
        Locked -> {refused, select};
        Widths band 4 =:= 0 -> {refused, scr};
        Cache =:= 0 -> {identified, Capacity, absent};
        Ext =:= 0 -> {refused, sd_status};
        GiKind =:= no_pe; GiKind =:= unaligned; GiKind =:= malformed -> {refused, GiPhase};
        not On, Want, Support -> {identified, Capacity, on};
        not On -> {identified, Capacity, off};
        Reads >= 100 -> {refused, flush_poll};
        Want, Support -> {identified, Capacity, on};
        Sticks -> {refused, disable_check};
        true -> {identified, Capacity, flushed}
    end.

%% Physical Layer 5.3.2 (p.229) and 5.3.3 (p.235), in 512-byte sectors.
capacity(false, {0, Len, CSize, Mult}) when Len >= 9, Len =< 11 ->
    {byte, (CSize + 1) * (1 bsl (Mult + 2)) * (1 bsl Len) div 512};
capacity(true, {1, 9, CSize}) ->
    {block, (CSize + 1) * 1024};
capacity(_, _) ->
    refused.

outcome({identified, #{addressing := A, sectors := S, cache := Cache}}) ->
    {identified, {A, S}, Cache};
outcome({refuse, {Phase, _}}) ->
    {refused, Phase}.

%%% The matrix of cards

cache_card(Extra) ->
    maps:merge(#{status => ?M:sd_status(true), scr => ?M:scr(5, true), cache_on => true},
               Extra).

long_gi() ->
    ?M:general_information([{16#10 + N, []} || N <- lists:seq(1, 12)] ++ [{2, [{3, 0}]}]).

cards() ->
    [#{},
     #{hc => false, csd_fields => {0, 9, 4095, 7}},
     #{version => 1, hc => false, csd_fields => {0, 10, 4095, 7}},
     #{version => 1, hc => false, csd_fields => {0, 11, 4095, 7}},
     #{version => 1, hc => true},
     #{busy => 0}, #{busy => 998}, #{busy => 999}, #{busy => 1000},
     #{version => 1, hc => false, csd_fields => {0, 9, 10, 0}, busy => 999},
     #{window => 16#100000}, #{window => 16#200000}, #{window => 16#008000},
     #{window => 16#C00000},
     #{second_cmd8 => flip},
     #{rca => 0}, #{rca => 1}, #{rca => 16#FFFF},
     #{csd_fields => {0, 9, 100, 3}},
     #{hc => false, csd_fields => {1, 9, 8191}},
     #{hc => false, csd_fields => {0, 12, 4095, 7}},
     #{hc => false, csd_fields => {0, 8, 4095, 7}},
     #{hc => false, csd_fields => {0, 15, 4095, 7}},
     #{csd_fields => {1, 9, 16#3FFFFF}}, #{csd_fields => {1, 9, 0}},
     #{locked => true},
     #{scr => ?M:scr(1, false)}, #{scr => ?M:scr(4, false)},
     #{status => ?M:sd_status(true)},
     #{status => ?M:sd_status(false), scr => ?M:scr(5, true)},
     cache_card(#{cache_on => false}),
     cache_card(#{flush_reads => 0}), cache_card(#{flush_reads => 2}),
     cache_card(#{flush_reads => 99}), cache_card(#{flush_reads => 100}),
     cache_card(#{disable_sticks => true}),
     cache_card(#{version => 1, hc => false, csd_fields => {0, 9, 4095, 7}}),
     cache_card(#{gi => ?M:general_information([{1, []}, {7, [{2, 0}]}]), gi_kind => no_pe}),
     cache_card(#{gi => ?M:general_information([{2, [{2, 4}]}]), pe_start => 4,
                  gi_kind => unaligned}),
     cache_card(#{gi => ?M:general_information([{2, [{5, 512}]}]), pe_fno => 5,
                  pe_start => 512}),
     cache_card(#{gi => ?M:general_information([{2, []}]), gi_kind => malformed}),
     cache_card(#{gi => <<0:16, 2000:16/little, 1, 0:88>>, gi_kind => malformed}),
     cache_card(#{gi => long_gi(), pe_fno => 3, gi_kind => long}),
     #{want => true},
     #{want => true, status => ?M:sd_status(false), scr => ?M:scr(5, true)},
     cache_card(#{cache_on => false, want => true}),
     cache_card(#{cache_on => false, want => true, cache_support => false}),
     cache_card(#{want => true}), cache_card(#{want => true, cache_support => false}),
     cache_card(#{want => true, flush_reads => 99}),
     cache_card(#{flush_reads => 100, want => true}),
     cache_card(#{flush_reads => 100, disable_sticks => true}),
     cache_card(#{flush_reads => 100, disable_sticks => true, want => true}),
     cache_card(#{flush_reads => 100, want => true, cache_support => false})].

%%% The cache option

%% A card identified with its cache on carries the steps of the runtime flush: Flush Cache
%% written at byte 261 of its register set, and the set read back from its start.
runtime_flush_steps_test() ->
    Card = cache_card(#{cache_on => false, want => true, pe_fno => 5, pe_start => 512,
                        gi => ?M:general_information([{2, [{5, 512}]}])}),
    {{identified, #{cache := on} = Identified}, _, _, _} = run(Card),
    {cmd, 49, FlushArg, {write, <<1, Zeros/binary>>}} = erx_blk_sd_card:flush_step(Identified),
    ?assertEqual(<<0:(511 * 8)>>, Zeros),
    ?assertEqual({5, 512 + 261, 1}, {(FlushArg bsr 27) band 15, (FlushArg bsr 9) band 16#1FFFF,
                                     (FlushArg band 511) + 1}),
    ?assertEqual({cmd, 48, (5 bsl 27) bor (512 bsl 9) bor 511, {read, 512}},
                 erx_blk_sd_card:poll_step(Identified)).

%% The option alone turns nothing on: a cache goes on only when the option asks for it
%% and both the SD status and the register set report it.
the_cache_goes_on_only_when_wanted_and_supported_test() ->
    Enables = fun(Card) -> {_, Actions, _, _} = run(Card),
                           [A || {issue, {cmd, 49, A, {write, <<1, _/binary>>}}} <- Actions,
                                 (A bsr 9) band 511 =:= 260] end,
    ?assertEqual([], Enables(cache_card(#{cache_on => false}))),
    ?assertEqual([], Enables(cache_card(#{cache_on => false, want => true, cache_support => false}))),
    ?assertMatch([_], Enables(cache_card(#{cache_on => false, want => true}))).

%% A card whose flush at the start never finishes is refused whatever the option, with the
%% reason naming the flush and its polls, and its cache is left as found: what a card does
%% with a cache turned off mid-flush is not known, and it may lose data a flush answered.
a_flush_timeout_at_the_start_refuses_the_card_test() ->
    [begin
         {Done, Actions, _, _} = run(cache_card(#{flush_reads => 100, want => Want})),
         ?assertMatch({refuse, {flush_poll, {flush_timeout, _}}}, Done),
         ?assertEqual([], [A || {issue, {cmd, 49, A, {write, _}}} <- Actions,
                                (A bsr 9) band 511 =:= 260])
     end || Want <- [false, true]].

matrix_test_() ->
    [{lists:flatten(io_lib:format("~0p", [maps:without([gi, scr, status], Card)])),
      fun() ->
              {Done, _Actions, Model, _States} = run(Card),
              ?assertEqual(expected(Card), outcome(Done)),
              ?assertEqual([], ?M:violations(Model))
      end} || Card <- cards()].

%%% Named cases of the design

the_sequence_of_a_high_capacity_card_test() ->
    {{identified, Card}, _, Model, _} = run(#{busy => 1}),
    ?assertMatch(#{addressing := block, sectors := 8388608, cmd8 := echoed, cache := absent,
                   rca := 16#B368}, Card),
    ?assertEqual([{cmd, 0}, {cmd, 8}, {cmd, 55}, {acmd, 41}, {cmd, 0}, {cmd, 8},
                  {cmd, 55}, {acmd, 41}, {cmd, 55}, {acmd, 41}, {cmd, 2}, {cmd, 3}, {cmd, 9},
                  {cmd, 7}, {cmd, 55}, {acmd, 51}, {cmd, 55}, {acmd, 6}, {cmd, 55}, {acmd, 13}],
                 ?M:trace(Model)).

a_standard_capacity_card_sets_its_block_length_test() ->
    {{identified, Card}, Actions, Model, _} =
        run(#{version => 1, hc => false, busy => 0, csd_fields => {0, 10, 4095, 7}}),
    ?assertMatch(#{addressing := byte, sectors := 4194304, cmd8 := timeout}, Card),
    ?assert(lists:member({issue, {cmd, 16, 512}}, Actions)),
    ?assertMatch([_, _, _, _, _, _, _, _, {cmd, 2}, {cmd, 3}, {cmd, 9}, {cmd, 7}, {cmd, 16} | _],
                 ?M:trace(Model)),
    %% ACMD41 offers 3.2-3.4 V and no HCS after CMD8 timed out.
    ?assert(lists:member({issue, {acmd, 41, 16#00300000}}, Actions)).

%% CMD8's timeout returns the command and data line resets and CMD55, in
%% that order, and the illegal-command bit of the next R1 is accepted.
cmd8_timeout_resets_both_lines_then_asks_cmd55_test() ->
    {S0, _} = erx_blk_sd_card:start(#{cache => false, timing => {default, host}}),
    {S1, _} = erx_blk_sd_card:step(S0, {response, none}),
    ?assertEqual(if_cond_1, erx_blk_sd_card:phase(S1)),
    {S2, Actions} = erx_blk_sd_card:step(S1, timeout),
    ?assertEqual([{reset, cmd}, {reset, dat}, {issue, {cmd, 55, 0}}], Actions),
    {_, Next} = erx_blk_sd_card:step(S2, {response, 16#00400020}),
    ?assertEqual([{issue, {acmd, 41, 0}}], Next).

illegal_command_without_a_cmd8_timeout_is_refused_test() ->
    {S0, _} = erx_blk_sd_card:start(#{cache => false, timing => {default, host}}),
    {S1, _} = erx_blk_sd_card:step(S0, {response, none}),
    {S2, _} = erx_blk_sd_card:step(S1, {response, 16#1AA}),
    ?assertMatch({_, [{refuse, {app_inquiry, {r1, 16#00400020}}}]},
                 erx_blk_sd_card:step(S2, {response, 16#00400020})).

%% The cache step over scripted answers (the design's four cases).
cache_without_sd_status_bit_330_is_skipped_test() ->
    ?assertMatch({{identified, #{cache := absent}}, _, _, _},
                 run(#{scr => ?M:scr(5, true)})).

cache_without_cmd48_is_refused_test() ->
    ?assertMatch({{refuse, {sd_status, cache_without_extension_registers}}, _, _, _},
                 run(#{status => ?M:sd_status(true)})).

enabled_cache_is_flushed_disabled_and_read_back_test() ->
    {{identified, #{cache := flushed}}, Actions, Model, _} = run(cache_card(#{})),
    Writes = [{Arg band 16#7FFFFE00, Block} || {issue, {cmd, 49, Arg, {write, Block}}} <- Actions],
    ?assertMatch([{A1, <<1, _/binary>>}, {A0, <<0, _/binary>>}]
                 when A1 =:= (2 bsl 27) bor (261 bsl 9) andalso
                      A0 =:= (2 bsl 27) bor (260 bsl 9), Writes),
    ?assertEqual({cmd, 48}, lists:last(?M:trace(Model))).

cache_still_enabled_after_the_write_is_refused_test() ->
    ?assertMatch({{refuse, {disable_check, cache_still_enabled}}, _, _, _},
                 run(cache_card(#{disable_sticks => true}))).

%%% Every state, every event

alphabet() ->
    [timeout, {error, command_crc}, {error, deadline}, {response, none}, {response, 0},
     {response, 16#900}, {response, 16#1AA}, {response, 16#80FF8000}, {response, 16#C0FF8000},
     {response, 16#B3680500}, {response, [0, 0, 0, 0]},
     {response, ?M:r2_words(?M:csd_v2(8191))}, {data, 16#900, ?M:scr(5, true)},
     {data, 16#900, ?M:sd_status(true)}, {data, 16#900, <<0:4096>>},
     {data, 16#900, <<1:4096>>}]
        ++ garbage() ++ [{response, 1 bsl Bit} || Bit <- ?R1_ERROR_BITS]
        ++ [{data, 1 bsl Bit, <<0:4096>>} || Bit <- ?R1_ERROR_BITS]
        %% R6 words whose bits 15, 14 and 13 carry card status 23, 22 and 19.
        ++ [{response, 16#B3680000 bor (1 bsl Bit)} || Bit <- [15, 14, 13]].

garbage() ->
    [{response, -1}, {response, 1 bsl 32}, {response, [1, 2]}, {response, [-1, 0, 0, 0]},
     {data, none, <<>>}, {data, -1, <<0:4096>>}, {data, 16#900, not_binary}, nonsense,
     {response}, {error}, {data, 16#900}, {response, <<1>>}].

%% For each card version, a state of each phase on its first visit in a run
%% and one on a later visit (the ACMD41 loop and the flush poll repeat).
states() ->
    lists:foldl(fun(Card, Acc) ->
                        {_, _, _, States} = run(Card),
                        keep(States, maps:get(version, Card, 2), [], Acc)
                end, #{}, cards()).

keep([], _Version, _Seen, Acc) ->
    Acc;
keep([S | States], Version, Seen, Acc) ->
    Phase = erx_blk_sd_card:phase(S),
    Visit = case lists:member(Phase, Seen) of
                true -> later;
                false -> first
            end,
    %% The first state stored under a key stays.
    keep(States, Version, [Phase | Seen], maps:merge(#{{Phase, Version, Visit} => S}, Acc)).

every_state_takes_every_event_test_() ->
    {timeout, 120,
     fun() ->
             States = states(),
             Phases = lists:usort([P || {P, _, _} <- maps:keys(States)]),
             ?assertEqual(lists:sort(?ALL_PHASES), Phases),
             Pairs = [{Key, S, E} || {Key, S} <- maps:to_list(States), E <- alphabet()],
             lists:foreach(fun check_pair/1, Pairs),
             io:format(user, "~nidentification: ~p states x ~p events = ~p pairs~n",
                       [maps:size(States), length(alphabet()), length(Pairs)])
     end}.

check_pair({{Phase, Version, Visit} = Key, S, Event}) ->
    {S1, Actions} = try erx_blk_sd_card:step(S, Event)
                    catch C:R -> error({raised, Key, Event, C, R})
                    end,
    lists:foreach(fun valid_action/1, Actions),
    Expect = expected_pair(Phase, Version, Visit, Event),
    case {Expect, Actions} of
        {none, []} -> ?assertEqual(finished, erx_blk_sd_card:phase(S1));
        {resets, [{reset, cmd}, {reset, dat}, {issue, {cmd, 55, 0}}]} -> ok;
        {refuse, [{refuse, {Phase, _}}]} -> ?assertEqual(finished, erx_blk_sd_card:phase(S1));
        {accept, [_ | _]} -> ?assertMatch({issue, _}, lists:last(Actions));
        {any, _} -> ok;
        _ -> error({unexpected, Key, Event, Expect, Actions})
    end.

expected_pair(finished, _, _, _) -> none;
expected_pair(if_cond_1, _, _, timeout) -> resets;
expected_pair(if_cond_2, 1, _, timeout) -> resets;
expected_pair(_, _, _, timeout) -> refuse;
expected_pair(_, _, _, {error, _}) -> refuse;
expected_pair(send_rca, _, _, {response, R6}) when is_integer(R6), R6 band 16#E000 =/= 0 -> refuse;
expected_pair(Phase, _, _, {data, R1, _}) when is_integer(R1), R1 band 16#FDF98008 =/= 0 ->
    case lists:member(Phase, ?DATA_PHASES) of
        true -> refuse;
        false -> any
    end;
expected_pair(Phase, Version, Visit, {response, R1} = Event) when is_integer(R1) ->
    case lists:member(Phase, ?R1_PHASES) of
        true when R1 =:= 1 bsl 22, Version =:= 1, Visit =:= first,
                  (Phase =:= app_inquiry orelse Phase =:= app_init) -> any;
        true when R1 band (16#FDF98008) =/= 0 -> refuse;
        true when R1 < 0; R1 > 16#FFFFFFFF -> refuse;
        true when R1 =:= 16#900 -> accept;
        _ -> garbage_or_any(Event)
    end;
expected_pair(_, _, _, Event) ->
    garbage_or_any(Event).

garbage_or_any(Event) ->
    case lists:member(Event, garbage()) of
        true -> refuse;
        false -> any
    end.

%%% Admission: a property over every structure, capacity bit, READ_BL_LEN,
%%% C_SIZE and C_SIZE_MULT.

admission_property_test_() ->
    {timeout, 60,
     fun() ->
             CSizes12 = [0, 1, 2047, 4094, 4095],
             CSizes22 = [0, 1, 8191, 16#3FFFFE, 16#3FFFFF],
             Cases = [{Ccs, {0, Len, C, M}} || Ccs <- [false, true], Len <- lists:seq(0, 15),
                                                C <- CSizes12, M <- lists:seq(0, 7)]
                 ++ [{Ccs, {1, Len, C}} || Ccs <- [false, true], Len <- lists:seq(0, 15),
                                           C <- CSizes22]
                 ++ [{Ccs, {S, 9}} || Ccs <- [false, true], S <- [2, 3]],
             lists:foreach(fun admission_case/1, Cases),
             io:format(user, "~nadmission: ~p cases~n", [length(Cases)])
     end}.

admission_case({Ccs, Fields} = Case) ->
    Raw = case Fields of
              {0, Len, C, M} -> place([{127, 2, 0}, {83, 4, Len}, {73, 12, C}, {49, 3, M}]);
              {1, Len, C} -> place([{127, 2, 1}, {83, 4, Len}, {69, 22, C}]);
              {S, Len} -> place([{127, 2, S}, {83, 4, Len}])
          end,
    {ok, Value} = erx_blk_sd_card:r2(?M:r2_words(Raw)),
    Said = case erx_blk_sd_card:csd(Value) of
               {ok, Csd} -> erx_blk_sd_card:admit(Ccs, Csd);
               {error, _} = E -> E
           end,
    case {admissible(Ccs, Fields), Said} of
        {{Addressing, Sectors}, {ok, #{addressing := Addressing, sectors := Sectors}}} ->
            Last = Sectors - 1,
            case Addressing of
                byte -> ?assert(Last * 512 < 1 bsl 32);
                block -> ?assert(Last < 1 bsl 32)
            end;
        {refused, {error, _}} ->
            ok;
        Other ->
            error({admission_disagrees, Case, Other})
    end.

%% The rule of "Admitting a card", with the capacity of Physical Layer
%% p.229 and p.235.
admissible(false, {0, Len, C, M}) when Len >= 9, Len =< 11 ->
    {byte, (C + 1) * (1 bsl (M + 2)) * (1 bsl Len) div 512};
admissible(true, {1, 9, C}) ->
    {block, (C + 1) * 1024};
admissible(_, _) ->
    refused.

%% A 128-bit value with each {HighBit, Width, Value} field placed.
place(Fields) ->
    lists:foldl(fun({High, Width, V}, Acc) -> Acc bor (V bsl (High - Width + 1)) end, 0,
                Fields).

%%% Parsers on known values

csd_known_values_test() ->
    {ok, V1} = erx_blk_sd_card:r2(?M:r2_words(?M:csd_v1(10, 4095, 7))),
    {ok, Csd1} = erx_blk_sd_card:csd(V1),
    ?assertEqual(#{structure => 0, ccc => 16#5B5, read_bl_len => 10, c_size => 4095, c_size_mult => 7}, Csd1),
    ?assertEqual({ok, #{addressing => byte, sectors => 4194304}},
                 erx_blk_sd_card:admit(false, Csd1)),
    {ok, V2} = erx_blk_sd_card:r2(?M:r2_words(?M:csd_v2(8191))),
    {ok, Csd2} = erx_blk_sd_card:csd(V2),
    ?assertEqual(#{structure => 1, ccc => 16#5B5, read_bl_len => 9, c_size => 8191}, Csd2),
    ?assertEqual({ok, #{addressing => block, sectors => 8388608}},
                 erx_blk_sd_card:admit(true, Csd2)),
    {ok, Vu} = erx_blk_sd_card:r2(?M:r2_words(place([{127, 2, 2}]))),
    ?assertEqual({error, {csd_structure, 2}}, erx_blk_sd_card:csd(Vu)).

responses_known_values_test() ->
    ?assertEqual({ok, #{errors => 0, state => 4, ready => true, locked => false,
                        app_cmd => true}}, erx_blk_sd_card:r1(16#920)),
    ?assertMatch({ok, #{errors := 16#80000000}}, erx_blk_sd_card:r1(16#80000900)),
    ?assertEqual({error, malformed}, erx_blk_sd_card:r1(1 bsl 32)),
    ?assertEqual({ok, #{ready => true, ccs => true, ocr => 16#C0FF8000}},
                 erx_blk_sd_card:r3(16#C0FF8000)),
    %% R6 bits 15, 14 and 13 are card status 23, 22 and 19.
    ?assertEqual({ok, #{rca => 16#B368, status => (1 bsl 23) bor (1 bsl 22) bor (1 bsl 19)
                            bor 16#500}},
                 erx_blk_sd_card:r6(16#B368E500)),
    ?assertEqual({ok, #{voltage => 1, pattern => 16#AA}}, erx_blk_sd_card:r7(16#1AA)),
    ?assertEqual({error, malformed}, erx_blk_sd_card:r2([0, 0, 0])).

registers_known_values_test() ->
    ?assertEqual({ok, #{spec => 2, four_bit => true, extension_registers => true}},
                 erx_blk_sd_card:scr(?M:scr(5, true))),
    ?assertEqual({ok, #{spec => 2, four_bit => false, extension_registers => false}},
                 erx_blk_sd_card:scr(?M:scr(1, false))),
    ?assertEqual({error, {scr_structure, 1}}, erx_blk_sd_card:scr(<<16#12, 0:56>>)),
    ?assertEqual({ok, #{bus_width => 2, cache => true}},
                 erx_blk_sd_card:sd_status(?M:sd_status(true))),
    ?assertEqual({error, malformed}, erx_blk_sd_card:sd_status(<<0:504>>)),
    Gi = ?M:general_information([{1, [{1, 0}]}, {2, [{2, 16#200}, {2, 16#400}]}]),
    ?assertEqual({ok, #{length => byte_size(Gi), extensions => 2, performance => {2, 16#200}}},
                 erx_blk_sd_card:general_information(Gi)),
    Pe = <<0, 0, 0, 0, 1, 0:255/unit:8, 1, 0, 0:250/unit:8>>,
    ?assertEqual({ok, #{revision => 0, cache_support => true, cache_enable => true,
                        flush => false}}, erx_blk_sd_card:performance_enhancement(Pe)),
    ?assertEqual({error, malformed},
                 erx_blk_sd_card:performance_enhancement(binary:part(Pe, 0, 261))).

%%% Parsers: properties over their fields

scr_property_test() ->
    rand:seed(exsss, {20, 26, 2}),
    lists:foreach(
      fun(_) ->
              <<Raw:64>> = Bytes = rand:bytes(8),
              Field = fun(High, Width) -> (Raw bsr (High - Width + 1)) band ((1 bsl Width) - 1) end,
              Expected = case Field(63, 4) of
                             0 -> {ok, #{spec => Field(59, 4), four_bit => Field(50, 1) =:= 1,
                                         extension_registers => Field(34, 1) =:= 1}};
                             S -> {error, {scr_structure, S}}
                         end,
              ?assertEqual(Expected, erx_blk_sd_card:scr(Bytes))
      end, lists:seq(1, 2000)).

sd_status_property_test() ->
    rand:seed(exsss, {20, 26, 3}),
    lists:foreach(
      fun(_) ->
              <<Raw:512>> = Bytes = rand:bytes(64),
              ?assertEqual({ok, #{bus_width => Raw bsr 510, cache => (Raw bsr 330) band 1 =:= 1}},
                           erx_blk_sd_card:sd_status(Bytes))
      end, lists:seq(1, 2000)).

%% A General Information of random extensions finds the first Performance
%% Enhancement function's first register set, wherever it is.
general_information_property_test() ->
    rand:seed(exsss, {20, 26, 4}),
    lists:foreach(
      fun(_) ->
              Extensions = [{case rand:uniform(4) of 1 -> 2; _ -> rand:uniform(16#FFFF) end,
                             [{rand:uniform(16) - 1, rand:uniform(16#20000) - 1}
                              || _ <- lists:seq(1, rand:uniform(3) - 1)]}
                            || _ <- lists:seq(1, rand:uniform(15))],
              Gi = ?M:general_information(Extensions),
              Expected = case [Sets || {2, Sets} <- Extensions] of
                             _ when byte_size(Gi) > 1024 -> {error, {length, byte_size(Gi)}};
                             [] -> {ok, none};
                             [[] | _] -> error;
                             [[First | _] | _] -> {ok, First}
                         end,
              Said = case erx_blk_sd_card:general_information(Gi) of
                         {ok, #{performance := P}} -> {ok, P};
                         {error, {length, _}} = E -> E;
                         {error, _} -> error
                     end,
              ?assertEqual(Expected, Said)
      end, lists:seq(1, 2000)).

%%% High speed (design, "High speed" and "When high speed fails")

%% The CMD6s identification issued.
switches(Params) ->
    {_Done, _Actions, Card, _States} = run(Params),
    [Step || {cmd, 6} = Step <- ?M:trace(Card)].

high_speed_switches_after_the_bus_and_before_the_sd_status_test() ->
    {{identified, Card}, Actions, Model, _} = run(#{timing => high_speed}),
    ?assertEqual(high_speed, maps:get(timing, Card)),
    {Before, [{cmd, 6}, {cmd, 6} | After]} = lists:splitwith(fun(I) -> I =/= {cmd, 6} end,
                                                            ?M:trace(Model)),
    ?assertEqual({acmd, 6}, lists:last(Before)),
    ?assertEqual([{cmd, 55}, {acmd, 13}], lists:sublist(After, 2)),
    %% The enable, then the clock at 50 MHz, once each.
    ?assertEqual([high_speed, {clock, 50000000}],
                 [A || A <- Actions, A =:= high_speed orelse A =:= {clock, 50000000}]),
    {_, [high_speed, {clock, 50000000} | _]} = lists:splitwith(fun(A) -> A =/= high_speed end, Actions),
    ?assertEqual([], ?M:violations(Model)).

no_switch_when_the_controller_does_not_allow_it_test() ->
    [?assertEqual({Timing, []}, {Timing, switches(#{timing => Timing})})
     || Timing <- [{default, host}, {default, restart}]],
    {{identified, Card}, _, _, _} = run(#{timing => {default, restart}}),
    ?assertEqual({default, restart}, maps:get(timing, Card)).

%% SD_SPEC 0, version 1.01, which has no switch function (Physical Layer 4.3.10.1, p.78).
a_card_without_the_switch_function_is_not_asked_test() ->
    Spec0 = <<0:4, 0:4, 0:1, 3:3, 5:4, 1:1, 0:4, 0:1, 0:4, 0:1, 0:2, 0:1, 0:2, 0:32>>,
    ?assertEqual([], switches(#{timing => high_speed, scr => Spec0})),
    {{identified, Card}, _, _, _} = run(#{timing => high_speed, scr => Spec0}),
    ?assertMatch({default, {card, {switch_function, 0, _Ccc}}}, maps:get(timing, Card)).

%% The check decides on group 1's function 1 alone: its support bit set, its busy bit
%% clear and the card would switch to it. The current the card reports is not compared
%% with anything, a current of 0 or above the controller's register included (FreeBSD's
%% mmc.c:1710-1714).
the_check_ignores_the_current_test() ->
    Params = #{timing => high_speed, hs => #{supported => false, current => 200, set => switch}},
    ?assertEqual([{cmd, 6}], switches(Params)),
    {{identified, Card}, Actions, _, _} = run(Params),
    ?assertMatch({default, {card, {check, {ok, #{current := 200, support := 16#8001}}}}},
                 maps:get(timing, Card)),
    ?assertNot(lists:member(high_speed, Actions)),
    [?assertEqual([{cmd, 6}, {cmd, 6}],
                  switches(#{timing => high_speed,
                             hs => #{supported => true, current => Current, set => switch}}))
     || Current <- [0, 200, 801, 16#FFFF]].

a_set_the_card_refuses_stays_at_default_speed_test() ->
    Params = #{timing => high_speed, hs => #{supported => true, current => 200, set => keep}},
    {{identified, Card}, Actions, _, _} = run(Params),
    ?assertMatch({default, {refused, #{function := 0, current := 200}}}, maps:get(timing, Card)),
    ?assertNot(lists:member(high_speed, Actions)),
    ?assertNot(lists:member({clock, 50000000}, Actions)).

%% Identification with the reference card up to the Nth CMD6's issue: the state that
%% waits for its answer, and the card.
at_switch(N) ->
    {S0, A0} = erx_blk_sd_card:start(#{cache => false, timing => high_speed}),
    to_switch(S0, A0, card(#{}), N).

to_switch(S, Actions, Card, N) ->
    {issue, Step} = lists:last(Actions),
    case {Step, N} of
        {{cmd, 6, _, _}, 1} ->
            {S, Card};
        _ ->
            {Event, Card1} = ?M:command(Step, Card),
            {S1, Next} = erx_blk_sd_card:step(S, Event),
            Left = case Step of {cmd, 6, _, _} -> N - 1; _ -> N end,
            to_switch(S1, Next, Card1, Left)
    end.

%% The status the Pi 4's card answered to both CMD6s on the board (erxos-history
%% bench-investigations/2026-12-14-sd-high-speed, logs/console-hs-1.trimmed.log): 200 mA,
%% group 1 support 8003h (functions 0, 1 and 15), group 1's selection 1, version 0.
-define(BOARD_STATUS, <<0, 200, 128, 1, 128, 1, 128, 1, 128, 1, 192, 1, 128, 3, 0, 0, 1, 0:47/unit:8>>).

%% The board card's check asks 200 mA, far above the 32 mA its controller's register
%% states (8 steps of 4 mA), and the card switches: the decision reads no current.
the_board_cards_check_switches_whatever_its_current_test() ->
    {Check, _} = at_switch(1),
    ?assertMatch({_, [{issue, {cmd, 6, 16#80FFFFF1, {read, 64}}}]},
                 erx_blk_sd_card:step(Check, {data, 16#900, ?BOARD_STATUS})).

%% A check whose function 1 is busy (bit 273, Physical Layer Table 4-13 and 4.3.10.4.1,
%% p.86; at version 0, where the bit is not yet effective, too, which is safe), or that does not support it or would not switch to it, keeps default speed with
%% the check's fields as the reason; a busy function other than 1 does not.
the_check_keeps_default_speed_when_function_1_is_busy_or_missing_test() ->
    Kept = [switch_block(200, 16#8003, 1, 1, 16#0002), switch_block(200, 16#8003, 1, 1, 16#FFFF),
            switch_block(200, 16#8001, 1, 1, 0), switch_block(200, 16#8003, 0, 1, 0),
            switch_block(200, 16#8003, 16#F, 1, 0), switch_block(200, 16#8003, 1, 0, 16#0002)],
    lists:foreach(fun(Status) ->
                          {Check, Model} = at_switch(1),
                          {Default, [{issue, {cmd, 55, _}}] = Next} =
                              erx_blk_sd_card:step(Check, {data, 16#900, Status}),
                          ?assertEqual(erx_blk_sd_card:switch_status(Status), check_reason(Default, Next, Model))
                  end, Kept),
    {Other, _} = at_switch(1),
    ?assertMatch({_, [{issue, {cmd, 6, 16#80FFFFF1, {read, 64}}}]},
                 erx_blk_sd_card:step(Other, {data, 16#900, switch_block(200, 16#8003, 1, 1, 16#8001)})).

%% The reason a state that kept default speed at the check records, read from the card
%% identification ends with when it goes on from State and its Actions with the model card.
check_reason(State, Actions, Model) ->
    {{identified, Card}, _, _, _} = loop(Actions, State, Model, [], [], ?EVENT_BUDGET),
    {default, {card, {check, Status}}} = maps:get(timing, Card),
    Status.

a_crc_error_on_either_status_block_refuses_the_card_test() ->
    Crc = {error, {interrupt, [data_crc, error_interrupt]}},
    {Check, _} = at_switch(1),
    ?assertMatch({_, [{refuse, {switch_check, needs_power_cycle}}]}, erx_blk_sd_card:step(Check, Crc)),
    {Set, _} = at_switch(2),
    ?assertMatch({_, [{refuse, {switch_set, needs_power_cycle}}]}, erx_blk_sd_card:step(Set, Crc)).

a_failed_set_sets_the_enable_and_fails_test() ->
    {Set, _} = at_switch(2),
    ?assertMatch({_, [high_speed, {fail, {switch_set, timeout}}]}, erx_blk_sd_card:step(Set, timeout)),
    ?assertMatch({_, [high_speed, {fail, {switch_set, {r1, _}}}]},
                 erx_blk_sd_card:step(Set, {data, 16#80900, <<0:512>>})),
    ?assertMatch({_, [high_speed, {fail, _}]},
                 erx_blk_sd_card:step(Set, {error, {interrupt, [data_timeout, error_interrupt]}})).

an_error_after_the_switch_is_a_failure_not_a_refusal_test() ->
    {Set, Card} = at_switch(2),
    {Answer, _} = ?M:command({cmd, 6, 16#80FFFFF1, {read, 64}}, Card),
    {Switched, [high_speed, {clock, 50000000}, {issue, {cmd, 55, _}}]} = erx_blk_sd_card:step(Set, Answer),
    ?assertMatch({_, [{fail, {app_status, timeout}}]}, erx_blk_sd_card:step(Switched, timeout)).

%% A switch status laid out field by field as Physical Layer Table 4-13 (p.84-86) gives it,
%% bit 511 first: the maximum current (511-496), the support words of groups 6 to 1
%% (495-400), the function selections of groups 6 to 1 (399-376), the data structure
%% version (375-368), the busy words of groups 6 to 1 (367-272) and 272 reserved bits. Every
%% other group's word is filled with ones, so a field read one place off reads them.
switch_block(Current, Support1, Function1, Version, Busy1) ->
    <<Current:16, 16#FFFF:16, 16#FFFF:16, 16#FFFF:16, 16#FFFF:16, 16#FFFF:16, Support1:16,
      16#F:4, 16#F:4, 16#F:4, 16#F:4, 16#F:4, Function1:4, Version:8,
      16#FFFF:16, 16#FFFF:16, 16#FFFF:16, 16#FFFF:16, 16#FFFF:16, Busy1:16, 0:272>>.

switch_status_test() ->
    ?assertEqual({ok, #{current => 16#1234, support => 16#8002, function => 16#F, version => 1,
                        busy => 16#4001}},
                 erx_blk_sd_card:switch_status(switch_block(16#1234, 16#8002, 16#F, 1, 16#4001))),
    ?assertEqual({ok, #{current => 200, support => 16#8003, function => 1, version => 0, busy => 0}},
                 erx_blk_sd_card:switch_status(?BOARD_STATUS)),
    ?assertEqual({error, malformed}, erx_blk_sd_card:switch_status(<<0:504>>)),
    ?assertEqual({error, malformed}, erx_blk_sd_card:switch_status(nonsense)).

%% SD_SPEC 2 but no command class 10 in the CSD: the card has no switch function.
a_card_without_class_10_is_not_asked_test() ->
    <<V:128>> = <<1:2, 0:6, 16#0E, 0, 16#32, 16#1B5:12, 9:4, 0:6, 0:4, 8191:22, 0:1,
                  1:1, 16#7F:7, 0:7, 0:1, 0:2, 2:3, 9:4, 0:1, 0:5, 0:4, 0:2, 0:2, 0:7, 1:1>>,
    ?assertEqual([], switches(#{timing => high_speed, csd => V})),
    {{identified, Card}, _, _, _} = run(#{timing => high_speed, csd => V}),
    ?assertEqual({default, {card, {switch_function, 2, 16#1B5}}}, maps:get(timing, Card)).

a_set_answer_of_any_shape_sets_the_enable_and_fails_test() ->
    {Set, _} = at_switch(2),
    ?assertMatch({_, [high_speed, {fail, {switch_set, _}}]}, erx_blk_sd_card:step(Set, {data, -1, <<>>})),
    ?assertMatch({_, [high_speed, {fail, {switch_set, _}}]}, erx_blk_sd_card:step(Set, nonsense)).

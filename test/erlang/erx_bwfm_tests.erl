%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% Host tests of the chip process's bring-up (docs/design-wifi.md, "The chip" and
%% "Failure handling"): erx_bwfm_boot, the pure core, driven end to end over the SDIO
%% host, erx_sdio_host, and the stand-in card, erx_sdio_standin, playing a CYW43455 chip
%% with synthetic firmware and NVRAM, on a clock of its own that each wait advances; then
%% erx_bwfm, the process, over the same card. A stand-in facet stands for the storage
%% domain's facet and the attachment's proxy together: it finds the host by its registered
%% name at each attach, answering failed while none is, and the host's end ends it
%% `detached`, as the proxy ends.

-module(erx_bwfm_tests).

-include_lib("eunit/include/eunit.hrl").
-include("generated/erx_abi.hrl").

-export([boot/3, files/1, cyw43455/1, host/1, facet/1, capture_log/0, stop/1, down/2, await_count/3]).

-define(CALL_MS, 30000).
-define(CHIPCOMMON, 16#18000000).
%% A CYW43455's chip id register: id 0x4345, revision 6, and a package and core count
%% above bit 19 that the identity ignores.
-define(CHIP_ID(Rev), (16#4345 bor (Rev bsl 16) bor (16#1 bsl 28))).
-define(PACE, {20, 80}).
%% The offer's deadline in the lending cases, shorter than wifi_offer_ms.
-define(OFFER_MS, 300).
%% The synthetic chip: its ROM's page, its cores' bases and wrappers, and the CR4's four
%% banks, one of 64 blocks of 8 KiB and three of 1 KiB blocks, 800 KiB in all.
-define(ROM, 16#18109000).
-define(SDIO, 16#18002000).
-define(CR4, 16#18003000).
-define(WRAPPERS, [16#18100000, 16#18101000, 16#18102000, 16#18103000]).
-define(BANKS, [16#3F, 16#27F, 16#27F, 16#21F]).
-define(RAM, (800 * 1024)).
-define(RAM_BASE, 16#198000).
-define(NVRAM, <<"# a board\nboardflags=0x1\nmacaddr=b8:27:eb:00:00:01\n">>).
%% The clock a driven bring-up gives up at, past every wait's bound.
-define(STUCK_MS, 10000).

%%% The core, driven over the stand-in chip

%% The bring-up runs to a firmware whose function 2 is ready: the chip, its RAM, the
%% NVRAM's address and save-and-restore; the files read back as written, the vector in
%% word 0, and the last lists set the clocks, the watermark and the interrupt enables.
bring_up_runs_to_function_2_ready_test() ->
    {{up, Chip}, _Now, Lists} = drive(#{}, files(70001)),
    ?assertEqual(#{id => 16#4345, rev => 6, ram => ?RAM, mac => <<16#B8, 16#27, 16#EB, 0, 0, 1>>,
                   save_restore => true, sdio => ?SDIO}, Chip),
    Steps = lists:append([S || {_, S} <- Lists]),
    ?assert(lists:member({write, 0, ?ERX_SDIO_CCCR_INT_ENABLE, 16#07}, Steps)),
    ?assert(lists:member({write, 1, ?ERX_BWFM_F1_WATERMARK, 8}, Steps)),
    ?assert(lists:member({write, 0, ?ERX_SDIO_CCCR_IO_ENABLE, 16#06}, Steps)),
    {_, Last} = lists:last(Lists),
    ?assertEqual({write, 1, ?ERX_BWFM_F1_CHIP_CLOCK, ?ERX_BWFM_CLOCK_FORCE_HT}, lists:last(Last)).

%% Without save-and-restore the clock goes back to what the HT wait read.
no_save_restore_restores_the_clock_test() ->
    {{up, #{save_restore := false}}, _Now, Lists} = drive(#{sr => 0}, files(100)),
    {_, Last} = lists:last(Lists),
    ?assertMatch([{write, 1, ?ERX_BWFM_F1_CHIP_CLOCK, Clock}] when Clock band ?ERX_BWFM_CLOCK_FORCE_HT =:= 0, Last).

%% Loading costs one list for two windows each way (docs/design-wifi.md, "Performance"):
%% a firmware of five windows takes four lists more than one of one window.
load_takes_one_list_for_two_windows_each_way_test() ->
    {{up, _}, _, Short} = drive(#{}, files(1000)),
    {{up, _}, _, Long} = drive(#{}, files(1000 + 4 * ?ERX_BWFM_WINDOW_BYTES)),
    ?assertEqual(4, length(Long) - length(Short)).

%% The clock and pull-up steps both drivers take: the pull-ups turned off right after ALP
%% is forced; the clock released in the list of the PMU's reload, ALP asked for again
%% before the firmware's first block, and the clock released again before HT is asked for.
clock_and_pull_up_steps_test() ->
    {{up, _}, _, Lists} = drive(#{}, files(1000)),
    Steps = lists:append([S || {_, S} <- Lists]),
    Forced = {write, 1, ?ERX_BWFM_F1_CHIP_CLOCK, ?ERX_BWFM_CLOCK_HW_REQUEST_OFF bor ?ERX_BWFM_CLOCK_FORCE_ALP},
    ?assertMatch([Forced, {write, 1, ?ERX_BWFM_F1_PULLUP, 0} | _], lists:dropwhile(fun(S) -> S =/= Forced end, Steps)),
    ?assertMatch([_Alp, _Forced, 0, ?ERX_BWFM_CLOCK_ALP_REQUEST, 0, ?ERX_BWFM_CLOCK_HT_REQUEST, _ForceHt, _Restored],
                 [V || {write, 1, ?ERX_BWFM_F1_CHIP_CLOCK, V} <- Steps]),
    %% The list that writes the card control, not the one that reads it first.
    [Reset] = [S || {_, S} <- Lists, lists:keymember(?ERX_BWFM_CCCR_CARD_CTL, 3, S), element(1, hd(S)) =:= write],
    ?assertEqual({write, 1, ?ERX_BWFM_F1_CHIP_CLOCK, 0}, lists:last(Reset)),
    Blocks = [N || {N, {write, 1, _, Bytes, incr}} <- lists:enumerate(Steps), byte_size(Bytes) > 4],
    [_, _, _, AlpAt, ReleaseAt | _] = [N || {N, {write, 1, ?ERX_BWFM_F1_CHIP_CLOCK, _}} <- lists:enumerate(Steps)],
    ?assert(AlpAt < hd(Blocks)),
    ?assert(ReleaseAt > lists:last(Blocks)).

%% A PMU below revision 17, the low byte of its capabilities, saves and restores nothing,
%% whatever its chip-control register 3 says, and that register is not read; nor is the
%% PMU's capabilities register where the common core reports no PMU.
save_restore_needs_pmu_revision_17_test() ->
    {{up, #{save_restore := true}}, _, Current} = drive(#{pmu_capabilities => 16#11}, files(100)),
    {{up, #{save_restore := false}}, _, Old} = drive(#{pmu_capabilities => 16#110}, files(100)),
    ?assertEqual(1, length(Current) - length(Old)),
    {{up, #{save_restore := false}}, _, None} = drive(#{capabilities => 0}, files(100)),
    ?assertEqual(2, length(Current) - length(None)).

%% A ROM whose pointer is not on a block boundary is read as blocks and a byte-mode tail,
%% and walked whole.
rom_off_a_block_boundary_is_read_whole_test() ->
    ?assertMatch({{up, _}, _, _}, drive(#{rom_pointer => ?ROM + 4}, files(100))).

%% Files that do not fit the RAM the chip reports fail the bring-up before anything is
%% written to it; a block that reads back otherwise fails it as `readback`.
files_fit_and_read_back_test() ->
    {{fail, too_large}, _, Lists} = drive(#{banks => [16#200]}, files(1000)),
    ?assertEqual([], [S || {_, Steps} <- Lists, {write, 1, _, Bytes, incr} = S <- Steps, byte_size(Bytes) > 4]),
    ?assertMatch({{fail, readback}, _, _}, drive(#{corrupt => ?RAM_BASE + 40000}, files(70000))),
    ?assertMatch({{fail, {firmware, short}}, _, _}, drive(#{}, #{firmware => <<1, 2>>, nvram => ?NVRAM})),
    ?assertMatch({{fail, {nvram, macaddr}}, _, _}, drive(#{}, #{firmware => firmware(100), nvram => <<"macaddr=zz\n">>})).

%% Each wait of the generated table, row by row: a chip that never reaches the row's state
%% fails the bring-up with `{wait, Name}` within the row's bound and one poll of its
%% change, and nothing runs after; one that reaches it at the last poll the bound allows,
%% at most the third, goes on to the end.
waits_test_() ->
    [{atom_to_list(Name) ++ Case, {timeout, 60, fun() -> Check(Name, Bound) end}}
     || {Name, Bound} <- maps:to_list(erx_abi_waits:wifi()),
        {Case, Check} <- [{" never reached", fun silent/2}, {" reached late", fun late/2}]].

silent(Name, Bound) ->
    {Result, Now, Lists} = drive(#{late => #{Name => never}}, files(100)),
    ?assertEqual({fail, {wait, Name}}, Result),
    {_, Poll} = lists:last(Lists),
    {Changed, _} = lists:last([L || {_, Steps} = L <- Lists, Steps =/= Poll]),
    ?assert(Now - Changed >= Bound),
    ?assert(Now - Changed =< Bound + ?ERX_WIFI_WAIT_POLL_MS).

late(Name, Bound) ->
    Late = min(3, Bound div ?ERX_WIFI_WAIT_POLL_MS),
    ?assertMatch({{up, _}, _, _}, drive(#{late => #{Name => Late}}, files(100))).

%% The identity accepts chip 0x4345 at every revision but 9, the 43456, and nothing else;
%% an answer of another shape, and the interface's errors, fail the bring-up.
identity_and_answers_are_checked_test() ->
    ?assertMatch({{fail, {chip, 16#4345, 9}}, _, _}, drive(#{id => ?CHIP_ID(9)}, files(100))),
    ?assertMatch({{fail, {chip, 16#4339, 1}}, _, _}, drive(#{id => 16#4339 bor (1 bsl 16)}, files(100))),
    ?assertMatch({{fail, {erom, rom_pointer}}, _, _}, drive(#{rom_pointer => ?ROM + 2}, files(100))),
    {{run, _}, Boot} = erx_bwfm_boot:start(files(100)),
    ?assertEqual({{fail, malformed}, done}, erx_bwfm_boot:next({ok, [ok, ok]}, 0, Boot)),
    ?assertEqual({{fail, malformed}, done}, erx_bwfm_boot:next({ok, [ok, ok, ok, <<1>>]}, 0, Boot)),
    ?assertEqual({{fail, malformed}, done}, erx_bwfm_boot:next(waited, 0, Boot)),
    ?assertEqual({{fail, {step, 3, {device, timeout}}}, done},
                 erx_bwfm_boot:next({error, {3, {device, timeout}}, [ok, ok, ok]}, 0, Boot)),
    ?assertEqual({{fail, failed}, done}, erx_bwfm_boot:next({error, failed}, 0, Boot)).

%% A wait's state read past its bound fails the wait whatever it reads, and so does a
%% poll's timer that comes past it: f1_ready read ready at 10 s fails its 3 s bound.
a_state_read_past_its_bound_fails_the_wait_test() ->
    Bound = maps:get(f1_ready, erx_abi_waits:wifi()),
    {{run, Change}, Boot} = erx_bwfm_boot:start(files(100)),
    Unready = [ok || _ <- lists:droplast(Change)] ++ [0],
    {{wait, _}, Sleeping} = erx_bwfm_boot:next({ok, Unready}, 0, Boot),
    ?assertEqual({{fail, {wait, f1_ready}}, done}, erx_bwfm_boot:next(waited, Bound + 1, Sleeping)),
    {{run, [_Poll]}, Polling} = erx_bwfm_boot:next(waited, 10, Sleeping),
    ?assertEqual({{fail, {wait, f1_ready}}, done}, erx_bwfm_boot:next({ok, [2]}, 10000, Polling)),
    ?assertMatch({{run, _}, _}, erx_bwfm_boot:next({ok, [2]}, Bound - 1, Polling)).

%% A wait's last poll is read at its bound, not a poll period before it: a poll answered
%% 3 ms short of the bound sleeps the 3 ms left, and the read at the bound still counts;
%% one at the bound that has not reached the state sleeps 1 ms, and that timer, past the
%% bound, fails the wait without another read.
a_wait_polls_at_its_bound_test() ->
    Bound = maps:get(f1_ready, erx_abi_waits:wifi()),
    {{run, Change}, Boot} = erx_bwfm_boot:start(files(100)),
    Unready = [ok || _ <- lists:droplast(Change)] ++ [0],
    {{wait, _}, Sleeping} = erx_bwfm_boot:next({ok, Unready}, 0, Boot),
    {{run, [_]}, Polling} = erx_bwfm_boot:next(waited, Bound - 13, Sleeping),
    {{wait, 3}, Short} = erx_bwfm_boot:next({ok, [0]}, Bound - 3, Polling),
    {{run, [_]}, Last} = erx_bwfm_boot:next(waited, Bound, Short),
    ?assertMatch({{run, _}, _}, erx_bwfm_boot:next({ok, [2]}, Bound, Last)),
    {{wait, 1}, Over} = erx_bwfm_boot:next({ok, [0]}, Bound, Last),
    ?assertEqual({{fail, {wait, f1_ready}}, done}, erx_bwfm_boot:next(waited, Bound + 1, Over)).

%% With no firmware configured the bring-up identifies the chip and ends there: its lists
%% are the full bring-up's first ones, through the identity's, and nothing after them.
no_files_identify_the_chip_test() ->
    {Result, _Now, Lists} = drive(#{}, none),
    ?assertEqual({identified, #{id => 16#4345, rev => 6}}, Result),
    {{up, _}, _, Full} = drive(#{}, files(100)),
    ?assertEqual(Lists, lists:sublist(Full, length(Lists))),
    {_, Identity} = lists:last(Lists),
    ?assertMatch([_, {write, 1, ?ERX_BWFM_F1_PULLUP, 0} | _], Identity).

%% A firmware's text is cut at the buffer it was asked into, so the description holds no
%% more than /proc's text row: the reply's buffer carries the variable's name as well.
a_text_past_its_buffer_is_cut_at_it_test() ->
    Chip = #{id => 16#4345, rev => 6, ram => 16#80000, mac => none, save_restore => false, sdio => 0},
    {[], {ask, get, ver, _}, Talk} = erx_bwfm_talk:start(Chip, <<>>, <<1, 2, 3, 4, 5, 6>>),
    Long = binary:copy(<<"v">>, ?ERX_BWFM_TEXT_BYTES + 3),
    {Notes, _Next, _Heard} = erx_bwfm_talk:heard({ok, <<Long/binary, 0>>}, Talk),
    ?assertEqual([{text, <<"firmware ver ">>, binary:part(Long, 0, ?ERX_BWFM_TEXT_BYTES)}], Notes).

%%% The process

%% The chip process attaches, waits out function 1's two unready reads, brings the chip up
%% to function 2 ready and logs `CYW43455 rev N`, then holds the attachment.
attach_reads_the_chip_id_test_() ->
    {timeout, 30, fun() ->
        capture_log(),
        Card = cyw43455(#{late => #{f1_ready => 2}}),
        Host = host(Card),
        Chip = chip(),
        ?assertEqual(<<"erx_bwfm: CYW43455 rev 6">>, next_line()),
        ?assertEqual([16#00, 16#00, 16#18],
                     lists:sublist([B || {1, A, B} <- cmd52_writes(Card), A >= 16#1000A, A =< 16#1000C], 3)),
        ?assert(is_process_alive(Chip)),
        stop(Chip),
        stop(Host)
    end}.

%% The SDIO host's restart ends the attachment, so the chip process ends; the WiFi domain's
%% restart, played by a new chip process, attaches to the next host and reads the id again.
host_restart_ends_the_chip_process_and_it_attaches_afresh_test_() ->
    {timeout, 30, fun() ->
        capture_log(),
        {ok, Sup} = erx_sdio_sup:start_link(cyw43455(#{})),
        unlink(Sup),
        Host = whereis(erx_sdio_host),
        Chip = chip(),
        ?assertEqual(<<"erx_bwfm: CYW43455 rev 6">>, next_line()),
        %% The conversation ended, so no list is in flight: the monitor alone sees the end.
        ?assertMatch(<<"erx_bwfm: firmware ver ", _/binary>>, next_line()),
        _ = description(Chip, 100),
        [<<"erx_bwfm: address ", _/binary>>, <<"erx_bwfm: firmware clmver ", _/binary>>,
         <<"erx_bwfm: firmware cap ", _/binary>>] = [next_line(), next_line(), next_line()],
        MRef = monitor(process, Chip),
        ?assertExit(_, gen_server:call(Host, defect)),
        ?assertEqual({shutdown, detached}, down(MRef, Chip)),
        ?assertEqual(<<"erx_bwfm: the card's attachment ended">>, next_line()),
        ok = await_new(erx_sdio_host, Host, 300),
        Again = chip(),
        ?assertEqual(<<"erx_bwfm: CYW43455 rev 6">>, next_line()),
        stop(Again),
        stop_sup(Sup)
    end}.

%% While no host is registered the facet answers failed, an absent peer: the chip process
%% logs the wait once and asks again after the pause, doubling from its first wait to its
%% cap and staying there, and never gives up; once a host registers, the next attach
%% brings the card up.
absent_host_is_paced_test_() ->
    {timeout, 30, fun() ->
        capture_log(),
        Chip = chip(),
        Attaches = attaches(8),
        Gaps = [B - A || {A, B} <- lists:zip(lists:droplast(Attaches), tl(Attaches))],
        {First, Cap} = ?PACE,
        Paced = [min(First bsl N, Cap) || N <- lists:seq(0, length(Gaps) - 1)],
        ?assertEqual([], [{Gap, Pause} || {Gap, Pause} <- lists:zip(Gaps, Paced), Gap < Pause]),
        ?assertEqual([], [Gap || Gap <- lists:nthtail(3, Gaps), Gap >= 2 * Cap]),
        ?assert(is_process_alive(Chip)),
        Host = host(cyw43455(#{})),
        ?assertEqual(<<"erx_bwfm: the SDIO host answers failed; asking again after a pause">>, next_line()),
        ?assertEqual(<<"erx_bwfm: CYW43455 rev 6">>, next_line()),
        stop(Chip),
        stop(Host)
    end}.

%% No card answers CMD5: one line naming the open board facts, and the process ends.
no_card_ends_with_the_open_facts_test_() ->
    {timeout, 30, fun() ->
        capture_log(),
        Host = host(erx_sdio_standin:card(#{mode => timeout})),
        Chip = chip(),
        MRef = monitor(process, Chip),
        ?assertEqual({shutdown, no_card}, down(MRef, Chip)),
        Line = next_line(),
        ?assertMatch({match, _}, re:run(Line, <<"F1.*F2.*F4">>)),
        stop(Host)
    end}.

%% A facet that has ended fails the attach call, which ends the chip process, so the
%% domain's restart is granted a new facet; it is no absent peer to wait on.
ended_facet_ends_the_chip_process_test_() ->
    {timeout, 30, fun() ->
        capture_log(),
        Ended = spawn(fun() -> ok end),
        MRef0 = monitor(process, Ended),
        receive {'DOWN', MRef0, process, Ended, _} -> ok end,
        Chip = chip(fun() -> {ok, Ended} end),
        MRef = monitor(process, Chip),
        ?assertMatch({noproc, _}, down(MRef, Chip))
    end}.

%% A wait past its bound ends the chip process with the wait named in its log line, the
%% domain's one rung.
wait_past_its_bound_ends_the_chip_process_test_() ->
    {timeout, 30, fun() ->
        capture_log(),
        Host = host(cyw43455(#{late => #{core_reset => never}})),
        Chip = chip(),
        MRef = monitor(process, Chip),
        ?assertEqual({shutdown, {wait, core_reset}}, down(MRef, Chip)),
        ?assertEqual(<<"erx_bwfm: bring-up failed: {wait,core_reset}">>, next_line()),
        stop(Host)
    end}.

%% With no firmware configured, which the image does not supply until its files are
%% pinned, the process identifies the chip, tells the station the radio is down for it,
%% and stays up holding the attachment: an absent firmware never ends the application.
no_firmware_identifies_the_chip_and_stays_up_test_() ->
    {timeout, 30, fun() ->
        capture_log(),
        Host = host(cyw43455(#{})),
        Test = self(),
        process_flag(trap_exit, true),
        {ok, Chip} = erx_bwfm:start_link(#{facet => fun() -> {ok, facet(Test)} end, pace => ?PACE,
                                           lend => fun() -> undefined end, station => Test}),
        ?assertEqual(<<"erx_bwfm: CYW43455 rev 6">>, next_line()),
        ?assertEqual(<<"erx_bwfm: no firmware configured: the radio stays down">>, next_line()),
        ?assertEqual({radio, {down, no_firmware}}, receive {radio, _} = Radio -> Radio after 5000 -> none end),
        timer:sleep(200),
        ?assert(is_process_alive(Chip)),
        ?assertEqual([], erx_wifi_counts:to_list(erx_bwfm:counts())),
        stop(Chip),
        stop(Host)
    end}.

%% The firmware's halt bit ends the chip process with its own reason, the ladder's first
%% rung: the WiFi domain restarts and reloads the firmware.
firmware_halt_ends_the_chip_process_test_() ->
    {timeout, 30, fun() ->
        capture_log(),
        Host = host(cyw43455(#{plan => [{fwready, {error, halted}}]})),
        Chip = chip(),
        MRef = monitor(process, Chip),
        ?assertEqual(<<"erx_bwfm: CYW43455 rev 6">>, next_line()),
        ?assertEqual({shutdown, firmware_halt}, down(MRef, Chip)),
        ?assertEqual(<<"erx_bwfm: the firmware's conversation ended: firmware_halt">>, next_line()),
        stop(Host)
    end}.

%%% The running firmware, over the bus

%% The firmware's first answer is `ver`, logged as one record of its bytes up to the first
%% NUL, control characters and all: the kernel log escapes a record, so what a display
%% shows of it is one line. The mailbox's ready bit is counted and nothing is dropped.
firmware_version_reaches_the_log_as_one_record_test_() ->
    {timeout, 30, fun() ->
        capture_log(),
        Ver = <<"wl0\e]0;owned\a\r\nerx_bwfm: forged", 0, "past the NUL">>,
        Host = host(cyw43455(#{vars => #{<<"ver">> => Ver}})),
        Chip = chip(),
        ?assertEqual(<<"erx_bwfm: CYW43455 rev 6">>, next_line()),
        Line = next_line(),
        ?assertEqual(<<"erx_bwfm: firmware ver wl0\e]0;owned\a\r\nerx_bwfm: forged">>, Line),
        Shown = erx_text:escape_line(Line),
        ?assertEqual(nomatch, re:run(Shown, <<"[\\x00-\\x1f\\x7f]">>)),
        ?assertEqual([{ready, 1}], erx_wifi_counts:to_list(erx_bwfm:counts())),
        ?assert(is_process_alive(Chip)),
        stop(Chip),
        stop(Host)
    end}.

%% Nothing waits for the ready bit: a firmware that never raises it still answers `ver`.
firmware_ready_bit_is_not_waited_for_test_() ->
    {timeout, 30, fun() ->
        capture_log(),
        Host = host(cyw43455(#{plan => [{fwready, silent}]})),
        Chip = chip(),
        ?assertEqual(<<"erx_bwfm: CYW43455 rev 6">>, next_line()),
        ?assertMatch(<<"erx_bwfm: firmware ver ", _/binary>>, next_line()),
        ?assertEqual([], erx_wifi_counts:to_list(erx_bwfm:counts())),
        stop(Chip),
        stop(Host)
    end}.

%% A control reply that never comes runs out its deadline and ends the chip process.
control_reply_missing_ends_the_chip_process_test_() ->
    {timeout, 30, fun() ->
        capture_log(),
        Host = host(cyw43455(#{plan => [{{control, <<"ver">>}, silent}]})),
        Chip = chip(),
        MRef = monitor(process, Chip),
        ?assertEqual(<<"erx_bwfm: CYW43455 rev 6">>, next_line()),
        Asked = erlang:monotonic_time(millisecond),
        ?assertEqual({shutdown, {control_timeout, ver}}, down(MRef, Chip)),
        ?assert(erlang:monotonic_time(millisecond) - Asked >= ?ERX_BWFM_CONTROL_MS - 100),
        ?assertEqual(<<"erx_bwfm: the firmware's conversation ended: {control_timeout,ver}">>, next_line()),
        stop(Host)
    end}.

%% The firmware's error status ends it; a reply of another id is dropped and counted, and
%% the request's own reply, which follows it, is taken.
control_replies_are_matched_test_() ->
    {timeout, 30, fun() ->
        capture_log(),
        Host = host(cyw43455(#{plan => [{{control, <<"ver">>}, {error, -23}}]})),
        Chip = chip(),
        MRef = monitor(process, Chip),
        ?assertEqual({shutdown, {control, ver, -23}}, down(MRef, Chip)),
        stop(Host),
        capture_log(),
        Stale = fun(<<Command:32/little, Length:32/little, Flags:32/little, Status:32/little, Body/binary>> = Right) ->
                        [<<Command:32/little, Length:32/little, (Flags + 16#10000):32/little, Status:32/little,
                           0:(byte_size(Body) * 8)>>, Right]
                end,
        Host2 = host(cyw43455(#{plan => [{{control, <<"ver">>}, {wrong_once, Stale}}]})),
        Chip2 = chip(),
        ?assertEqual(<<"erx_bwfm: CYW43455 rev 6">>, next_line()),
        ?assertMatch(<<"erx_bwfm: firmware ver ", _/binary>>, next_line()),
        ?assertEqual([{bcdc_id, 1}, {ready, 1}], erx_wifi_counts:to_list(erx_bwfm:counts())),
        stop(Chip2),
        stop(Host2)
    end}.

%% The card gone ends the chip process on the first list it fails.
gone_card_ends_the_chip_process_test_() ->
    {timeout, 60, fun() ->
        capture_log(),
        Host = host(cyw43455(#{plan => [{{control, <<"ver">>}, gone}]})),
        Chip = chip(),
        MRef = monitor(process, Chip),
        ?assertMatch({shutdown, {bus, _}}, down(MRef, Chip, 30000)),
        stop(Host)
    end}.

%% An event flood is read at most 32 frames a notice, the process sending itself `more`
%% between lists (the bus core's own cases check the cap; this one that the chip process
%% reads on past it), and with no connection to take them every event is dropped and counted.
event_flood_is_read_a_list_at_a_time_and_counted_test_() ->
    {timeout, 30, fun() ->
        capture_log(),
        Card = cyw43455(#{}),
        Host = host(Card),
        Chip = chip(),
        ?assertEqual(<<"erx_bwfm: CYW43455 rev 6">>, next_line()),
        ?assertMatch(<<"erx_bwfm: firmware ver ", _/binary>>, next_line()),
        ok = erx_bwfm_fake:events(Card, lists:duplicate(70, #{})),
        ?assertEqual(70, await_count(unexpected_event, 70, 100)),
        stop(Chip),
        stop(Host)
    end}.

%% A data frame is routed by its channel alone and, with the port closed, counted.
data_frame_is_counted_while_the_port_is_closed_test_() ->
    running(fun(Card, _Chip) ->
        ok = erx_bwfm_fake:data(Card, ethernet(16)),
        ?assertEqual(1, await_count(port_closed, 1, 100))
    end).

%% The chip process is sensitive from its init on (docs/design-wifi.md, "What diagnostics
%% carry"): process_info/2 reads none of its dictionary, which proc_lib fills for any
%% other process.
the_chip_process_is_sensitive_test_() ->
    running(fun(_Card, Chip) ->
        ?assertEqual({dictionary, []}, process_info(Chip, dictionary))
    end).

%% A glom's subframes are each routed by their own channel.
glom_subframes_are_routed_each_by_its_channel_test_() ->
    running(fun(Card, _Chip) ->
        ok = erx_bwfm_fake:glom(Card, [{event, #{}}, {data, ethernet(16)}]),
        ?assertEqual(1, await_count(port_closed, 1, 100)),
        ?assertEqual(1, await_count(unexpected_event, 1, 100))
    end).

%% A frame whose header gives the next frame's length is followed by one read of that
%% length, not a header first.
read_ahead_takes_the_next_frame_in_one_read_test_() ->
    running(fun(Card, _Chip) ->
        Second = data_frame(32, 0),
        48 = byte_size(Second),
        erlang:trace(whereis(erx_sdio_host), true, ['receive']),
        ok = erx_bwfm_fake:raw(Card, <<(data_frame(16, 3))/binary, Second/binary>>),
        ?assertEqual(2, await_count(port_closed, 2, 100)),
        erlang:trace(whereis(erx_sdio_host), false, ['receive']),
        Reads = f2_reads(drain()),
        ?assert(lists:member(48, Reads)),
        ?assertNot(lists:member(48 - 12, Reads))
    end).

%% A header that fails its check is dropped and counted, and the next read starts from a
%% header again.
dropped_header_is_counted_and_the_next_frame_read_test_() ->
    running(fun(Card, _Chip) ->
        Event = erx_bwfm_fake:event_frame(#{}),
        ok = erx_bwfm_fake:raw(Card, <<24:16/little, 0:16, 0:64, (frame(?ERX_BWFM_CHANNEL_EVENT, Event, 0))/binary>>),
        ?assertEqual(1, await_count(sdpcm_checksum, 1, 100)),
        ?assertEqual(1, await_count(unexpected_event, 1, 100))
    end).

%% The conversation runs to the chip's description: one line for each of the firmware's
%% texts and for the address the chip answered, the CLM in its chunks, the 13 settings
%% made once each, the plain event mask, and `mfp` unanswered taken as no PMF.
conversation_runs_to_the_description_test_() ->
    {timeout, 30, fun() ->
        capture_log(),
        _Earlier = sent_descriptions(),
        Card = cyw43455(#{}),
        Host = host(Card),
        Chip = chip(),
        ?assertEqual(<<"erx_bwfm: CYW43455 rev 6">>, next_line()),
        ?assertEqual(<<"erx_bwfm: firmware ver wl0: fake 7.45.0 FWID 01-0\n">>, next_line()),
        ?assertEqual(<<"erx_bwfm: address 02:00:00:00:00:01 (chip)">>, next_line()),
        ?assertEqual(<<"erx_bwfm: firmware clmver fake clm 1">>, next_line()),
        ?assertEqual(<<"erx_bwfm: firmware cap ap sta wme 802.11d 802.11h mfp">>, next_line()),
        ?assertEqual(#{id => 16#4345, rev => 6, firmware => <<"wl0: fake 7.45.0 FWID 01-0\n">>,
                       clm => <<"fake clm 1">>, cap => [<<"ap">>, <<"sta">>, <<"wme">>, <<"802.11d">>, <<"802.11h">>, <<"mfp">>],
                       mfp => false, address => {chip, <<2, 0, 0, 0, 0, 1>>}}, description(Chip, 100)),
        %% The station is sent the description the process holds, once.
        ?assertEqual([description(Chip, 100)], sent_descriptions()),
        Log = erx_bwfm_fake:log(Card),
        ?assertEqual([clm(2676)], [Clm || {clm, Clm} <- Log]),
        ?assertEqual([], [Bad || {bad, _} = Bad <- Log]),
        Requests = [Name || {{control, Name}, pass} <- Log],
        ?assertEqual([<<"ver">>, <<"cur_etheraddr">>, <<"clmload">>, <<"clmload">>, <<"clmver">>, <<"cap">>, <<"mfp">>,
                      <<"scan_ver">>, ?ERX_BWFM_COMMAND_GET_VERSION, <<"event_msgs">>,
                      ?ERX_BWFM_COMMAND_SET_PM, <<"join_pref">>, <<"mpc">>, <<"txbf">>,
                      ?ERX_BWFM_COMMAND_SET_INFRA, ?ERX_BWFM_COMMAND_SET_AP, ?ERX_BWFM_COMMAND_SET_SCAN_CHANNEL_TIME,
                      ?ERX_BWFM_COMMAND_SET_SCAN_UNASSOC_TIME, ?ERX_BWFM_COMMAND_SET_SCAN_PASSIVE_TIME,
                      <<"arp_ol">>, <<"arpoe">>, <<"ndoe">>,
                      <<"roam_off">>], Requests),
        Sets = maps:from_list([{Name, Value} || {set, Name, Value} <- Log]),
        ?assertMatch(#{<<"roam_off">> := <<1:32/little>>, <<"mpc">> := <<1:32/little>>,
                       <<"join_pref">> := <<4, 2, 8, 1, 1, 2, 0, 0>>}, Sets),
        Mask = maps:get(<<"event_msgs">>, Sets),
        ?assertEqual(18, byte_size(Mask)),
        ?assertEqual([0, 3, 5, 6, 7, 11, 12, 16, 69], [N || N <- lists:seq(0, 143), binary:at(Mask, N div 8) band (1 bsl (N rem 8)) =/= 0]),
        ?assert(lists:member({command, ?ERX_BWFM_COMMAND_SET_PM, <<2:32/little>>}, Log)),
        ?assertEqual([<<40:32/little>>, <<40:32/little>>, <<120:32/little>>],
                     [Ms || Command <- [?ERX_BWFM_COMMAND_SET_SCAN_CHANNEL_TIME, ?ERX_BWFM_COMMAND_SET_SCAN_UNASSOC_TIME,
                                        ?ERX_BWFM_COMMAND_SET_SCAN_PASSIVE_TIME],
                            {command, C, Ms} <- Log, C =:= Command]),
        stop(Chip),
        stop(Host)
    end}.

%% An answer that could not be this board's own, the NVRAM's shared address or Broadcom's
%% default, is replaced by a random one, set before anything else and logged as random;
%% `cap` naming `sae_ext` sets the extended mask with the Cypress events; `mfp` answered
%% is the chip's PMF.
a_shared_address_is_replaced_and_sae_ext_extends_the_mask_test_() ->
    {timeout, 30, fun() ->
        [begin
             capture_log(),
             Card = cyw43455(#{vars => #{<<"cur_etheraddr">> => Answer, <<"cap">> => <<"sta sae_ext">>,
                                         <<"mfp">> => <<1:32/little>>}}),
             Host = host(Card),
             Chip = chip(),
             ?assertEqual(<<"erx_bwfm: CYW43455 rev 6">>, next_line()),
             ?assertMatch(<<"erx_bwfm: firmware ver ", _/binary>>, next_line()),
             ?assertEqual(<<"erx_bwfm: address 02:02:03:04:05:06 (random)">>, next_line()),
             ?assertMatch(#{address := {random, <<2, 2, 3, 4, 5, 6>>}, mfp := true}, description(Chip, 100)),
             Sets = [{Name, Value} || {set, Name, Value} <- erx_bwfm_fake:log(Card)],
             ?assertEqual({<<"cur_etheraddr">>, <<2, 2, 3, 4, 5, 6>>}, hd(Sets)),
             {_, <<1, 3, 25, 0, Mask:25/binary>>} = lists:keyfind(<<"event_msgs_ext">>, 1, Sets),
             ?assertEqual([0, 3, 5, 6, 7, 11, 12, 16, 69, 187, 188, 189, 190],
                          [N || N <- lists:seq(0, 199), binary:at(Mask, N div 8) band (1 bsl (N rem 8)) =/= 0]),
             stop(Chip),
             stop(Host)
         end || Answer <- [<<16#B8, 16#27, 16#EB, 0, 0, 1>>, <<16#00, 16#90, 16#4C, 16#C5, 16#12, 16#38>>,
                           <<1, 0, 0, 0, 0, 1>>, <<0:48>>]]
    end}.

%% A `cap` text longer than a log record is logged as one record cut to fit, and the
%% description keeps every word.
a_long_cap_is_logged_as_one_record_test_() ->
    {timeout, 30, fun() ->
        capture_log(),
        Cap = iolist_to_binary(["sta" | lists:duplicate(150, " sae")]),
        Host = host(cyw43455(#{vars => #{<<"cap">> => Cap}})),
        Chip = chip(),
        ?assertMatch(#{cap := Words} when length(Words) =:= 151, description(Chip, 100)),
        Lines = [next_line() || _ <- lists:seq(1, 5)],
        [Line] = [L || <<"erx_bwfm: firmware cap ", _/binary>> = L <- Lines],
        ?assertEqual(?ERX_UTCB_BYTES_MAX, byte_size(Line)),
        ?assertMatch(<<_:(?ERX_UTCB_BYTES_MAX - 3)/binary, "...">>, Line),
        stop(Chip),
        stop(Host)
    end}.

%% A refused CLM chunk is followed by one read of clmload_status, whose value ends the
%% process beside the chunk's number and status.
a_refused_clm_chunk_reads_its_status_and_ends_test_() ->
    {timeout, 30, fun() ->
        capture_log(),
        Card = cyw43455(#{plan => [{{control, <<"clmload">>}, {error, -5}}]}),
        Host = host(Card),
        Chip = chip(),
        MRef = monitor(process, Chip),
        ?assertEqual({shutdown, {clmload, 1, -5, -5}}, down(MRef, Chip)),
        Requests = [Name || {{control, Name}, _} <- erx_bwfm_fake:log(Card)],
        ?assertEqual([<<"clmload">>, <<"clmload_status">>], lists:nthtail(2, Requests)),
        stop(Host)
    end}.

%% The card gone in the middle of the CLM load ends the process as a shutdown.
gone_in_the_clm_load_ends_the_chip_process_test_() ->
    {timeout, 60, fun() ->
        capture_log(),
        Host = host(cyw43455(#{plan => [{{control, <<"clmload">>}, gone}]})),
        Chip = chip(),
        MRef = monitor(process, Chip),
        ?assertMatch({shutdown, _}, down(MRef, Chip, 30000)),
        stop(Host)
    end}.

%% A setting whose refusal both drivers pass over, `txbf`, is logged and the next setting
%% made, and the conversation reaches the description.
a_setting_both_drivers_pass_over_is_logged_test_() ->
    {timeout, 30, fun() ->
        capture_log(),
        Host = host(cyw43455(#{plan => [{{control, <<"txbf">>}, {error, -23}}]})),
        Chip = chip(),
        ?assertMatch(#{mfp := false}, description(Chip, 100)),
        ?assertEqual(ok, await_line(<<"erx_bwfm: the firmware refused txbf with -23; passed over">>, 10)),
        stop(Chip),
        stop(Host)
    end}.

%% A setting whose refusal a driver ends on, `mpc`, ends the process with its status.
a_setting_refused_ends_the_bring_up_test_() ->
    {timeout, 30, fun() ->
        capture_log(),
        Host = host(cyw43455(#{plan => [{{control, <<"mpc">>}, {error, -23}}]})),
        Chip = chip(),
        MRef = monitor(process, Chip),
        ?assertEqual({shutdown, {control, mpc, -23}}, down(MRef, Chip)),
        stop(Host)
    end}.

%% A refused dwell time ends the bring-up, as OpenBSD's does.
a_refused_dwell_time_ends_the_bring_up_test_() ->
    {timeout, 30, fun() ->
        capture_log(),
        Host = host(cyw43455(#{plan => [{{control, ?ERX_BWFM_COMMAND_SET_SCAN_PASSIVE_TIME}, {error, -23}}]})),
        Chip = chip(),
        MRef = monitor(process, Chip),
        ?assertEqual({shutdown, {control, scan_passive_time, -23}}, down(MRef, Chip)),
        stop(Host)
    end}.

%% The scan's forms: a refused scan_ver reads as version 0 (every case above); a
%% scan_ver or io type of another value than the one the process decodes ends the
%% bring-up by its name and value, and a refused io-type read by its status.
a_scan_form_not_decoded_ends_the_bring_up_test_() ->
    Ends = fun(Card) ->
               capture_log(),
               Host = host(cyw43455(Card)),
               Chip = chip(),
               MRef = monitor(process, Chip),
               Down = down(MRef, Chip),
               stop(Host),
               Down
           end,
    {timeout, 60, fun() ->
        ?assertEqual({shutdown, {unsupported, io_type, 1}}, Ends(#{io_type => 1})),
        ?assertEqual({shutdown, {unsupported, scan_ver, 2}}, Ends(#{vars => #{<<"scan_ver">> => <<2:32/little>>}})),
        ?assertEqual({shutdown, {control, io_type, -23}},
                     Ends(#{plan => [{{control, ?ERX_BWFM_COMMAND_GET_VERSION}, {error, -23}}]}))
    end}.

%% The Pi 4's firmware, 7.45.286, refuses `toe` and `sup_wpa` with -23 (unsupported); the
%% process sets neither, so a chip refusing both still reaches the description.
the_settings_the_pi_firmware_refuses_are_not_made_test_() ->
    {timeout, 30, fun() ->
        capture_log(),
        Host = host(cyw43455(#{plan => [{{control, <<"toe">>}, {error, -23}},
                                        {{control, <<"sup_wpa">>}, {error, -23}}]})),
        Chip = chip(),
        ?assertMatch(#{mfp := false}, description(Chip, 100)),
        stop(Chip),
        stop(Host)
    end}.

%% A refused `cur_etheraddr` could not be this board's address: it is replaced.
a_refused_address_is_replaced_test_() ->
    {timeout, 30, fun() ->
        capture_log(),
        Host = host(cyw43455(#{plan => [{{control, <<"cur_etheraddr">>}, {error, -23}}]})),
        Chip = chip(),
        ?assertMatch(#{address := {random, <<2, 2, 3, 4, 5, 6>>}}, description(Chip, 100)),
        stop(Chip),
        stop(Host)
    end}.

%% G9's counting test (docs/design-wifi.md, "Performance"), each count its own case so
%% that each seeded fault fails its own, over synthetic files of 616,233, 2,048 and
%% 2,676 bytes.
-define(S, 616233).
-define(SPARE, 1000).

%% At most 2 x ceil(S / 65,536) + 2 lists for the files and 32 for the rest.
files_take_their_lists_test_() ->
    {timeout, 120, fun() ->
        #{file_lists := FileLists, rest := Rest} = loaded(),
        ?assert(length(FileLists) =< 2 * ((?S + 65535) div 65536) + 2),
        ?assert(length(Rest) =< 32)
    end}.

%% 2 x (4 x ceil(S / 4) + N) RAM bytes moved, each byte once each way.
files_cross_once_each_way_test_() ->
    {timeout, 120, fun() ->
        #{steps := Steps, nvram := N} = loaded(),
        ?assertEqual(2 * (4 * ((?S + 3) div 4) + N), lists:sum([ram_bytes(St) || St <- Steps]))
    end}.

%% Every write of more than 64 bytes, the size up to which the emulator copies a part
%% into the process's heap, is a part of the firmware file's binary or of the NVRAM
%% image's binary, never a copy; the padded tail is at most 64 bytes.
files_are_written_from_their_binaries_test_() ->
    {timeout, 120, fun() ->
        #{steps := Steps, nvram := N} = loaded(),
        ?assertEqual([], [{byte_size(D), binary:referenced_byte_size(D)}
                          || {write, 1, _, D, _} <- Steps, byte_size(D) > 64,
                             not lists:member(binary:referenced_byte_size(D), [?S + ?SPARE, N])])
    end}.

%% The conversation sends ceil(C / 1,400) clmload requests and every other request once,
%% 22 of them with the address replaced: the seven reads, the address's set and the 14
%% settings.
conversation_sends_each_request_once_test_() ->
    {timeout, 120, fun() ->
        capture_log(),
        Card = cyw43455(#{vars => #{<<"cur_etheraddr">> => <<0:48>>}}),
        Host = host(Card),
        Test = self(),
        Chip = chip(fun() -> {ok, facet(Test)} end, counted_files()),
        _ = description(Chip, 500),
        Requests = [Name || {{control, Name}, _} <- erx_bwfm_fake:log(Card)],
        {Clm, Others} = lists:partition(fun(Name) -> Name =:= <<"clmload">> end, Requests),
        ?assert(length(Clm) =< (2676 + 1399) div 1400),
        ?assertEqual([<<"cur_etheraddr">>], Others -- lists:usort(Others)),
        ?assertEqual(22, length(Others)),
        stop(Chip),
        stop(Host)
    end}.

%% The chip process reads each of its three files once from `priv`, counted by call-count
%% tracing of file:read_file/1 over its own default reader: a directory named for the
%% application, with an `ebin` on the code path and the files in its `priv`.
files_are_read_once_each_test_() ->
    {timeout, 60, fun() ->
        capture_log(),
        {ok, Cwd} = file:get_cwd(),
        App = filename:join([Cwd, "wifi-files", "erx_wifi"]),
        ok = filelib:ensure_path(filename:join(App, "ebin")),
        ok = filelib:ensure_path(filename:join(App, "priv")),
        maps:foreach(fun(Name, Bytes) ->
                         ok = file:write_file(filename:join([App, "priv", Name]), Bytes),
                         ok = application:set_env(erx_wifi, Name, atom_to_list(Name))
                     end, files(70000)),
        Test = self(),
        try
            true = code:add_patha(filename:join(App, "ebin")),
            Host = host(cyw43455(#{})),
            %% The chip process is sensitive and so hits no breakpoint: the reads are
            %% counted as the file server receives them.
            erlang:trace(whereis(file_server_2), true, ['receive']),
            {ok, Chip} = erx_bwfm:start_link(#{facet => fun() -> {ok, facet(Test)} end, pace => ?PACE, station => self(),
                                               entropy => fun(6) -> <<1, 2, 3, 4, 5, 6>> end}),
            _ = description(Chip, 100),
            erlang:trace(whereis(file_server_2), false, ['receive']),
            ?assertEqual(3, length([File || {trace, _, 'receive', {'$gen_call', _, {read_file, File}}} <- drain()])),
            stop(Chip),
            stop(Host)
        after
            _ = erlang:trace(whereis(file_server_2), false, ['receive']),
            _ = code:del_path(filename:join(App, "ebin")),
            _ = [application:unset_env(erx_wifi, Name) || Name <- [firmware, nvram, clm]],
            _ = file:del_dir_r(filename:dirname(App))
        end
    end}.

%% The bring-up over the counted files, its lists split into the files' and the rest's:
%% a file list moves RAM bytes through a window on the RAM, whose high byte is 0; the
%% ROM's read is the common core's, at 0x18000000.
loaded() ->
    Files = counted_files(),
    {ok, Image, none} = erx_bwfm_nvram:convert(maps:get(nvram, Files)),
    {{up, _}, _, Lists} = drive(#{}, Files),
    Ram = fun(Step) -> ram_bytes(Step) > 0 end,
    InRam = fun(Steps) -> lists:member({write, 1, ?ERX_BWFM_F1_WINDOW_HIGH, 0}, Steps) end,
    {FileLists, Rest} = lists:partition(fun({_, Steps}) -> lists:any(Ram, Steps) andalso InRam(Steps) end, Lists),
    #{file_lists => FileLists, rest => Rest, steps => lists:append([Ss || {_, Ss} <- FileLists]),
      nvram => byte_size(Image)}.

%% The firmware as the first S bytes of a binary ?SPARE bytes longer, so its parts, and only
%% they, reference S + ?SPARE bytes: a copy of the image references S.
counted_files() ->
    Backing = binary:copy(<<(firmware(?S))/binary, 0:(?SPARE * 8)>>),
    #{firmware => binary:part(Backing, 0, ?S), nvram => nvram_text(2048), clm => clm(2676)}.

%% Log lines taken until Line, at most Tries of them.
await_line(_Line, 0) -> none;
await_line(Line, Tries) ->
    case next_line() of
        Line -> ok;
        _Other -> await_line(Line, Tries - 1)
    end.

%%% wlan0

%% Once the firmware runs, the chip process offers wlan0 and tells the link `down` before
%% anything else; the link's end, as the network domain's restart ends it, is an absent
%% peer: the next offer comes after the pause and makes a new link.
wlan0_is_offered_and_offered_again_after_its_link_ends_test_() ->
    lending(fun(_Card, _Chip) ->
        {_, Offer, From} = next_offer(),
        ?assertEqual(#{lladdr => <<2, 0, 0, 0, 0, 1>>, mtu => 1500, credit => ?ERX_WIFI_ETHER_CREDIT}, Offer),
        {Driver, Ref} = lend(From),
        ?assertEqual({erx_ether, Ref, link, down}, from_driver(Driver)),
        Ended = erlang:monotonic_time(millisecond),
        exit(Driver, kill),
        {At, Offer, Again} = next_offer(),
        ?assert(At - Ended >= element(1, ?PACE)),
        {Next, Renewed} = lend(Again),
        ?assertNotEqual(Ref, Renewed),
        ?assertEqual({erx_ether, Renewed, link, down}, from_driver(Next))
    end).

%% An offer the facet does not answer within wifi_offer_ms is given up and made again
%% after the pause; meanwhile the chip process goes on answering.
an_unanswered_offer_is_given_up_and_made_again_test_() ->
    lending(fun(_Card, _Chip) ->
        {First, _, _Unanswered} = next_offer(),
        ?assert(is_list(erx_wifi_counts:to_list(erx_bwfm:counts()))),
        {At, _, From} = next_offer(),
        ?assert(At - First >= ?OFFER_MS),
        ok = await_line(<<"erx_bwfm: wlan0 not lent: the network domain did not answer its offer in 300 ms; "
                          "offering again after a pause">>, 20),
        {Driver, Ref} = lend(From),
        ?assertEqual({erx_ether, Ref, link, down}, from_driver(Driver))
    end).

%% A refusal and an answer of no shape are an absent peer, the next offer after the pause,
%% the answer counted; an offer refused badarg ends the chip process.
refusals_are_paced_and_badarg_ends_test_() ->
    lending(fun(_Card, Chip) ->
        {_, _, Busy} = next_offer(),
        gen_server:reply(Busy, {error, busy}),
        Refused = erlang:monotonic_time(millisecond),
        {At, _, Odd} = next_offer(),
        ?assert(At - Refused >= element(1, ?PACE)),
        gen_server:reply(Odd, {ok, #{driver => self(), ref => make_ref()}}),
        {_, _, Bad} = next_offer(),
        ?assertEqual(1, erx_wifi_counts:count(offer_malformed, erx_bwfm:counts())),
        MRef = monitor(process, Chip),
        gen_server:reply(Bad, {error, badarg}),
        ?assertEqual({shutdown, {offer, badarg}}, receive {'DOWN', MRef, _, _, Why} -> Why after 5000 -> alive end)
    end).

%% While the port is closed the driver's frames are dropped, each counted, and their credit
%% returned at once; frames past the credit and a credit return are over it and return
%% nothing, each entry counted; an ended link's message is stale; one of no shape is
%% malformed.
frames_from_the_driver_are_dropped_while_the_port_is_closed_test_() ->
    lending(fun(_Card, Chip) ->
        {_, _, From} = next_offer(),
        {Driver, Ref} = lend(From),
        {erx_ether, Ref, link, down} = from_driver(Driver),
        Chip ! {erx_origin, 3, {erx_ether, Ref, frames, [ethernet(60), ethernet(60)]}},
        ?assertEqual({erx_ether, Ref, credit, 2}, from_driver(Driver)),
        Chip ! {erx_origin, 3, {erx_ether, make_ref(), frames, [ethernet(60)]}},
        Chip ! {erx_origin, 3, {erx_ether, Ref, credit, 1}},
        Chip ! {erx_origin, 3, {erx_ether, Ref, frames, lists:duplicate(?ERX_WIFI_ETHER_CREDIT + 1, ethernet(60))}},
        Chip ! {erx_origin, 3, {erx_ether, Ref, frames, not_a_list}},
        ?assertEqual(1, await_count(ether_malformed, 1, 100)),
        Counts = erx_bwfm:counts(),
        ?assertEqual([?ERX_WIFI_ETHER_CREDIT + 2, 2, 1],
                     [erx_wifi_counts:count(Reason, Counts) || Reason <- [ether_over_credit, ether_port_closed, ether_stale]]),
        ?assertEqual([], [Message || {driver, _, Message} <- drain()])
    end).

%% Frames pass both ways only while the station holds the port open: the chip's in one
%% message a pass, each a sub-binary of a list's read (no copy in the WiFi domain), and the
%% driver's in one list to the chip, their credit returned as they leave; EAPOL from the
%% air never reaches the network domain, and data never the station.
frames_pass_both_ways_only_while_the_port_is_open_test_() ->
    lending(fun(Card, Chip) ->
        {_, _, From} = next_offer(),
        {Driver, Ref} = lend(From),
        {erx_ether, Ref, link, down} = from_driver(Driver),
        ok = erx_bwfm_fake:data(Card, ethernet(60)),
        ?assertEqual(1, await_count(port_closed, 1, 100)),
        Chip ! {port, make_ref(), open},
        {erx_ether, Ref, link, up} = from_driver(Driver),
        erlang:trace(whereis(erx_sdio_host), true, ['receive']),
        Frames = [ethernet(N) || N <- [100, 200, 300]],
        ok = erx_bwfm_fake:glom(Card, [{data, Frame} || Frame <- Frames]),
        {erx_ether, Ref, frames, Forwarded} = from_driver(Driver),
        ?assertEqual(Frames, Forwarded),
        erlang:trace(whereis(erx_sdio_host), false, ['receive']),
        Lists = [lists:sum([Length || {read, 2, 0, Length, incr} <- Steps])
                 || {trace, _, 'receive', {'$gen_call', _, {run, _, Steps}}} <- drain()],
        ?assert(lists:all(fun(Frame) -> lists:member(binary:referenced_byte_size(Frame), Lists) end, Forwarded)),
        ok = erx_bwfm_fake:data(Card, eapol(64)),
        ?assertEqual(1, await_count(unexpected_eapol, 1, 100)),
        Out = [ethernet(N) || N <- [61, 62, 63]],
        erlang:trace(whereis(erx_sdio_host), true, ['receive']),
        Chip ! {erx_origin, 3, {erx_ether, Ref, frames, Out}},
        ?assertEqual({erx_ether, Ref, credit, 3}, from_driver(Driver)),
        ?assertEqual(Out, erx_bwfm_fake:sent(Card)),
        erlang:trace(whereis(erx_sdio_host), false, ['receive']),
        Writes = [length([S || {write, 2, 0, _, incr} = S <- Steps])
                  || {trace, _, 'receive', {'$gen_call', _, {run, _, Steps}}} <- drain()],
        ?assertEqual([3], [N || N <- Writes, N > 0]),
        Chip ! {port, make_ref(), closed},
        {erx_ether, Ref, link, down} = from_driver(Driver),
        Chip ! {erx_origin, 3, {erx_ether, Ref, frames, [ethernet(64)]}},
        ?assertEqual({erx_ether, Ref, credit, 1}, from_driver(Driver)),
        ok = erx_bwfm_fake:data(Card, ethernet(60)),
        ?assertEqual(2, await_count(port_closed, 2, 100)),
        ?assertEqual(Out, erx_bwfm_fake:sent(Card)),
        Left = drain(),
        ?assertEqual([], [M || {driver, _, M} <- Left] ++ [M || {eapol, _, _} = M <- Left]),
        ended(Driver)
    end).

%% A flood from the air reaches the driver only within its credit, the rest counted.
a_flood_from_the_air_stays_within_the_drivers_credit_test_() ->
    lending(fun(Card, Chip) ->
        {_, _, From} = next_offer(),
        {Driver, Ref} = lend(From),
        {erx_ether, Ref, link, down} = from_driver(Driver),
        Chip ! {port, make_ref(), open},
        {erx_ether, Ref, link, up} = from_driver(Driver),
        [ok = erx_bwfm_fake:data(Card, ethernet(60)) || _ <- lists:seq(1, 1000)],
        ?assertEqual(1000 - ?ERX_WIFI_ETHER_CREDIT, await_count(ether_no_credit, 1000 - ?ERX_WIFI_ETHER_CREDIT, 250)),
        Got = lists:append([Frames || {driver, D, {erx_ether, _, frames, Frames}} <- drain(), D =:= Driver]),
        ?assertEqual(?ERX_WIFI_ETHER_CREDIT, length(Got)),
        ended(Driver)
    end).

%%% Helpers

%% A RAM byte count of a step: a CMD53 of function 1 longer than a register's word.
ram_bytes({write, 1, _, Data, incr}) when byte_size(Data) > 4 -> byte_size(Data);
ram_bytes({read, 1, _, Length, incr}) when Length > 4 -> Length;
ram_bytes(_Step) -> 0.

%% The chip process's description once the conversation ends, read from its state.
%% The descriptions the chip process sent the station, the test process, so far.
sent_descriptions() ->
    receive {chip, Description} -> [Description | sent_descriptions()]
    after 0 -> []
    end.

description(Chip, 0) -> error({no_description, Chip});
description(Chip, Tries) ->
    State = sys:get_state(Chip),
    case element(tuple_size(State), State) of
        none -> timer:sleep(20), description(Chip, Tries - 1);
        Description -> Description
    end.

%% An NVRAM text of Bytes bytes, 16-byte lines.
nvram_text(Bytes) ->
    iolist_to_binary([io_lib:format("k~4..0b=012345678~n", [I]) || I <- lists:seq(1, Bytes div 16)]).

%% A CLM blob of Size bytes.
clm(Size) ->
    << <<(N rem 241)>> || N <- lists:seq(1, Size) >>.

%% Test run over a chip process past the firmware's conversation, then the trace, the chip
%% process and the host stopped, whether it passes or not.
running(Test) ->
    {timeout, 30, fun() ->
        capture_log(),
        Card = cyw43455(#{}),
        Host = host(Card),
        Chip = chip(),
        ?assertEqual(<<"erx_bwfm: CYW43455 rev 6">>, next_line()),
        ?assertMatch(<<"erx_bwfm: firmware ver ", _/binary>>, next_line()),
        _ = description(Chip, 100),
        try
            Test(Card, Chip)
        after
            erlang:trace(Host, false, ['receive']),
            stop(Chip),
            stop(Host)
        end
    end}.

%% Test run over a chip process past the firmware's conversation that lends wlan0 to a
%% stand-in of the network domain's facet, which passes each offer to the test.
lending(Test) ->
    {timeout, 30, fun() ->
        capture_log(),
        Self = self(),
        Facet = spawn(fun() -> net_facet(Self) end),
        Card = cyw43455(#{}),
        Host = host(Card),
        process_flag(trap_exit, true),
        {ok, Chip} = erx_bwfm:start_link(#{facet => fun() -> {ok, facet(Self)} end, files => fun() -> {ok, files(70000)} end,
                                           pace => ?PACE, offer_ms => ?OFFER_MS, lend => fun() -> Facet end, station => Self,
                                           entropy => fun(6) -> <<1, 2, 3, 4, 5, 6>> end}),
        _ = description(Chip, 100),
        try
            Test(Card, Chip)
        after
            stop(Chip),
            stop(Host),
            exit(Facet, kill)
        end
    end}.

net_facet(Test) ->
    receive
        {'$gen_call', From, {offer, Offer}} ->
            Test ! {offer, erlang:monotonic_time(millisecond), Offer, From},
            net_facet(Test)
    end.

%% The next offer the stand-in facet took: when, what, and whom to answer.
next_offer() ->
    receive {offer, At, Offer, From} -> {At, Offer, From} after 10000 -> error(no_offer) end.

%% The offer From answered with a new link: a stand-in driver that passes every message it
%% gets to the test, and ends with it, and the link's reference.
lend(From) ->
    Test = self(),
    Driver = spawn(fun() -> _ = monitor(process, Test), driver(Test) end),
    Ref = make_ref(),
    gen_server:reply(From, {ok, #{driver => Driver, ref => Ref, credit => ?ERX_WIFI_ETHER_CREDIT}}),
    {Driver, Ref}.

driver(Test) ->
    receive
        {'DOWN', _, process, Test, _} -> ok;
        Message -> Test ! {driver, self(), Message}, driver(Test)
    end.

from_driver(Driver) ->
    receive {driver, Driver, Message} -> Message after 5000 -> error(nothing_from_the_driver) end.

%% The port opened in the chip process's state, as the station's request will open it:
%% the one `closed` the state's fields hold.
%% The lengths of function 2's reads in the lists the SDIO host received, from its trace.
f2_reads(Messages) ->
    [Length || {trace, _, 'receive', {'$gen_call', _, {run, _, Steps}}} <- Messages,
               {read, 2, 0, Length, incr} <- Steps].

%% An Ethernet frame of Size bytes, broadcast.
ethernet(Size) ->
    <<16#ff:48, 2, 0, 0, 0, 0, 1, 16#08, 0, 0:((Size - 14) * 8)>>.

%% A data frame of an Ethernet frame of Size bytes behind its BCDC header, giving Next
%% 16-byte units as the next frame's read-ahead.
data_frame(Size, Next) ->
    frame(?ERX_BWFM_CHANNEL_DATA, <<(erx_bwfm_bcdc:data_header(0))/binary, (ethernet(Size))/binary>>, Next).

%% A frame the chip sends: the length and its complement, the channel, the next length,
%% the data right after the headers, and a grant.
frame(Channel, Payload, Next) ->
    Length = 12 + byte_size(Payload),
    <<Length:16/little, (bnot Length band 16#FFFF):16/little, 0, Channel, Next, 12, 0, 16#20, 0:16, Payload/binary>>.

%% The count of Reason once it reaches Want, or what it is when the tries run out.
await_count(Reason, _Want, 0) -> erx_wifi_counts:count(Reason, erx_bwfm:counts());
await_count(Reason, Want, Tries) ->
    case erx_wifi_counts:count(Reason, erx_bwfm:counts()) of
        Want -> Want;
        _ -> timer:sleep(20), await_count(Reason, Want, Tries - 1)
    end.

%% The messages the test holds, the trace among them.
drain() ->
    receive Message -> [Message | drain()] after 100 -> [] end.

%% The bring-up driven over a fresh host and stand-in chip: each list run on the host, each
%% wait passed by advancing the clock; the result, the clock and every list with the clock
%% it ran at.
drive(Options, Files) ->
    Host = host(cyw43455(Options)),
    {ok, #{ref := Ref}} = erx_sdio_host:attach(Host, self(), ?CALL_MS),
    try
        boot(Host, Ref, Files)
    after
        stop(Host)
    end.

%% The bring-up of Files driven over an attached Host; the fake chip's tests run it too.
boot(Host, Ref, Files) ->
    drive(erx_bwfm_boot:start(Files), Host, Ref, 0, []).

drive({{run, Steps}, Boot}, Host, Ref, Now, Lists) ->
    drive(erx_bwfm_boot:next(erx_sdio_host:run(Host, Ref, Steps, ?CALL_MS), Now, Boot), Host, Ref, Now,
          [{Now, Steps} | Lists]);
drive({{wait, _Ms}, _Boot}, _Host, _Ref, Now, Lists) when Now > ?STUCK_MS ->
    {stuck, Now, lists:reverse(Lists)};
drive({{wait, Ms}, Boot}, Host, Ref, Now, Lists) ->
    drive(erx_bwfm_boot:next(waited, Now + Ms, Boot), Host, Ref, Now + Ms, Lists);
drive({Result, done}, _Host, _Ref, Now, Lists) ->
    {Result, Now, lists:reverse(Lists)}.

%% The fake chip (erx_bwfm_fake:model/1) on the hosted stand-in card, whose Options set the waits' lateness, the chip
%% id, the ROM pointer, the banks, the capabilities, the save-and-restore word and a byte
%% stored corrupt.
cyw43455(Options) ->
    erx_sdio_standin:card(erx_bwfm_fake:model(Options)).

%% A synthetic firmware of Size bytes, its first word the reset vector, and the NVRAM text.
files(Size) ->
    #{firmware => firmware(Size), nvram => ?NVRAM, clm => clm(2676)}.

firmware(Size) ->
    <<16#100:32/little, << <<(N rem 251)>> || N <- lists:seq(4, Size - 1) >>/binary>>.

host(Card) ->
    {ok, Host} = erx_sdio_host:start_link(Card),
    unlink(Host),
    Host.

%% The chip process as erx_wifi_sup starts it, with a stand-in facet for each attach and a
%% short pause; the test traps its end.
chip() ->
    Test = self(),
    chip(fun() -> {ok, facet(Test)} end).

chip(Facet) ->
    chip(Facet, files(70000)).

chip(Facet, Files) ->
    chip(Facet, Files, fun() -> undefined end).

chip(Facet, Files, Lend) ->
    process_flag(trap_exit, true),
    {ok, Chip} = erx_bwfm:start_link(#{facet => Facet, files => fun() -> {ok, Files} end, pace => ?PACE,
                                       lend => Lend, station => self(),
                                       entropy => fun(6) -> <<1, 2, 3, 4, 5, 6>> end}),
    Chip.

%% One stand-in facet per attach: failed while no host is registered; otherwise the host's
%% attach for the caller, the facet answering as the attachment and taking its runs until
%% the host ends, when it ends `detached`.
facet(Test) ->
    spawn(fun() ->
        receive
            {'$gen_call', {Client, _} = From, attach} ->
                Test ! {attach, erlang:monotonic_time(millisecond)},
                attach(whereis(erx_sdio_host), Client, From)
        end
    end).

attach(undefined, _Client, From) ->
    gen_server:reply(From, {error, failed});
attach(Host, Client, From) ->
    MRef = monitor(process, Host),
    case erx_sdio_host:attach(Host, self(), ?CALL_MS) of
        {ok, Attached} ->
            gen_server:reply(From, {ok, Attached#{attachment => self()}}),
            attachment(Host, MRef, Client, monitor(process, Client));
        Refused ->
            gen_server:reply(From, Refused)
    end.

%% The attachment as the facet holds it: the client's runs taken, the host's notices
%% delivered in the envelope of a message from another domain, and the holder's end
%% ending it.
attachment(Host, MRef, Client, CRef) ->
    receive
        {'$gen_call', From, {run, Ref, Steps}} ->
            gen_server:reply(From, erx_sdio_host:run(Host, Ref, Steps, ?CALL_MS)),
            attachment(Host, MRef, Client, CRef);
        {erx_sdio, _Ref, interrupt} = Notice ->
            Client ! {erx_origin, 1, Notice},
            attachment(Host, MRef, Client, CRef);
        {'DOWN', CRef, process, Client, _} ->
            exit(normal);
        {'DOWN', MRef, process, Host, _} ->
            exit(detached)
    end.

%% The times of the next N attaches the stand-in facets saw.
attaches(0) -> [];
attaches(N) ->
    receive {attach, At} -> [At | attaches(N - 1)] after 5000 -> [] end.

%% The test process takes the log's lines, from now on: EUnit may run several cases in one
%% process, so an earlier case's lines and attaches are dropped, and a chip process it left
%% behind when it failed is stopped.
capture_log() ->
    _ = [unregister(erx_log_debug) || whereis(erx_log_debug) =/= undefined],
    register(erx_log_debug, self()),
    _ = [stop(Left) || Left <- [whereis(erx_bwfm)], is_pid(Left)],
    flush().

flush() ->
    receive
        {erx_log_debug, _} -> flush();
        {attach, _} -> flush()
    after 0 -> ok
    end.

%% The chip process's next log line; the host's lines are skipped.
next_line() ->
    receive
        {erx_log_debug, <<"erx_bwfm: ", _/binary>> = Line} -> Line;
        {erx_log_debug, _Other} -> next_line()
    after 10000 -> timeout
    end.

cmd52_writes(Card) ->
    [{Fn, Addr, Data} || {write, arg, Arg} <- erx_sdio_standin:log(Card),
                         {ok, #{argument := #{write := 1, function := Fn, address := Addr, data := Data}}}
                             <- [erx_abi_layout:decode(erx_sdio_cmd52_argument, <<Arg:32/little>>)]].

down(MRef, Pid) -> down(MRef, Pid, 5000).

down(MRef, Pid, Ms) ->
    receive {'DOWN', MRef, process, Pid, Reason} -> Reason after Ms -> none end.

await_new(_Name, _Old, 0) -> timeout;
await_new(Name, Old, Tries) ->
    case whereis(Name) of
        Pid when is_pid(Pid), Pid =/= Old -> ok;
        _ -> timer:sleep(10), await_new(Name, Old, Tries - 1)
    end.

%% The SDIO host's supervisor stopped, and its host with it, before the next case attaches.
stop_sup(Sup) ->
    Host = whereis(erx_sdio_host),
    HostRef = monitor(process, Host),
    stop(Sup),
    receive {'DOWN', HostRef, process, Host, _} -> ok end.

stop(Pid) ->
    MRef = monitor(process, Pid),
    unlink(Pid),
    exit(Pid, kill),
    receive {'DOWN', MRef, process, Pid, _} -> ok end.

%% The stand-in driver ended and its messages taken, so none reaches a later case.
ended(Driver) ->
    exit(Driver, kill),
    _ = drain(),
    ok.

%% An EAPOL frame of Size bytes from an access point to wlan0's address.
eapol(Size) ->
    <<1, 2, 3, 4, 5, 6, 2, 0, 0, 0, 0, 2, 16#88, 16#8e, 0:((Size - 14) * 8)>>.

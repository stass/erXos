%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% The counting test of a 4 KiB read (docs/design-storage.md, "Verification and testing")
%% through the SD device process, on the card model (erx_blk_sd_card_model.erl) and the
%% recording stand-in for the device NIF (test/erlang/stand_in/erx_device.erl). The test
%% process runs the device process's callbacks itself, so the stand-in records every call
%% in its dictionary: init/1 identifies the model's card, its reads answering what the model
%% answers each command the card core issues, and then one read of 8 sectors is taken and
%% given its interrupt words one delivery at a time. The bytes the append moves are counted
%% in ERTS, not here (docs/track/runtime). A 4 KiB write is counted the same way: its
%% interrupt status events and its reads of `present` between blocks, the gate on Buffer
%% Write Enable with its write-back and its run-out. And a start that raises once it has set
%% the high-speed enable fails, rather than leaving the card undriven.

-module(erx_blk_sd_read_tests).

-include_lib("eunit/include/eunit.hrl").

%% Present state: card inserted and stable, DAT[3:0] and CMD high, no inhibit, and Buffer
%% Write Enable, so a write takes its blocks back to back after its first interrupt.
-define(PRESENT, 16#01ff0400).
%% The same without Buffer Write Enable (bit 10, Host Controller 2.2.9, p.50-57).
-define(NO_SPACE, 16#01ff0000).
%% A write's reads of `present` for one block before it waits for the next interrupt
%% (docs/design-storage.md, "at most 2,000").
-define(SPACE_READS, 2000).
%% Maximum Current for 3.3 V: 200 steps of 4 mA, an 800 mA supply, so the start switches.
-define(MAX_CURRENT_800MA, 200).
-define(CAPABILITIES, 16#052134b4).
-define(VERSION, 16#24020000).
%% The `interrupt` word's command complete, transfer complete and buffer read ready bits
%% (Host Controller 2.2.18, p.76; hw/svd/sdhci/sdhci.svd, DATA_AVAIL).
-define(CC, 16#1).
-define(TC, 16#2).
-define(BRR, 16#20).
-define(BWR, 16#10).

%% A call made of the device process: the reference its reply comes with, and its state after.
-record(call, {ref :: reference(), state :: term()}).

%% An R1 in the transfer state, ready for data.
-define(TRAN, 16#900).
-define(BLOCK, 512).

%% 8 FIFO runs of 128 accesses of `data` each and no single access of it, each right after
%% a delivery whose word is buffer ready and none after the other two of the 10 status
%% events; run k is given the k - 1 blocks before it; and the answer, sent at the tenth
%% event and no earlier, is the bytes the runs read, in order.
four_kib_read_test_() ->
    {timeout, 10, fun four_kib_read/0}.

four_kib_read() ->
    State = identified(),
    Data = << <<(I rem 251):8>> || I <- lists:seq(0, 8 * ?BLOCK - 1) >>,
    Words = [?CC | lists:duplicate(8, ?BRR)] ++ [?TC],
    erx_device:script(#{present => [?PRESENT], interrupt => Words, {resp, 0} => [?TRAN], {resp, 3} => [?TRAN],
                        data => [W || <<W:32/little>> <= Data]}),
    Ref = make_ref(),
    {noreply, Issued} = erx_blk_sd:handle_call({read, current, 0, 8, now_ms()}, {self(), Ref}, State),
    {Answers, _Done} = lists:mapfoldl(fun(_Word, S) -> Next = deliver(S), {answer(Ref), Next} end, Issued, Words),
    Ops = [Op || {_Us, Op} <- erx_device:calls()],
    ?assertEqual(lists:duplicate(8, [buffer_read_ready]), [erx_blk_sd_host:decode(W) || W <- run_words(Ops, Words)]),
    ?assertEqual([], [Op || {read, data} = Op <- Ops]),
    Runs = [{Count, Acc} || {read_fifo, data, Count, Acc} <- Ops],
    ?assertEqual(lists:duplicate(8, 128), [Count || {Count, _Acc} <- Runs]),
    ?assertEqual([binary:part(Data, 0, K * ?BLOCK) || K <- lists:seq(0, 7)], [Acc || {_Count, Acc} <- Runs]),
    ?assertEqual(lists:duplicate(9, none) ++ [{ok, Data}], Answers).

%% The counting test of a contiguous 1 MiB (docs/design-storage.md, "Verification and
%% testing"): split at the max_sectors info/0 answers, as every client splits a long run,
%% a write is two CMD25s, each followed by one CMD13, and a read two CMD18s, on the
%% record's 1 MiB of DMA memory.
one_mib_counting_test_() ->
    {timeout, 60, fun one_mib_counting/0}.

one_mib_counting() ->
    State = identified(),
    {reply, {ok, #{max_sectors := Max}}, State} = erx_blk_sd:handle_call(info, {self(), make_ref()}, State),
    Pieces = lists:seq(0, 2048 - 1, Max),
    Writes = lists:append([piece(write, Sector, Max, State) || Sector <- Pieces]),
    ?assertEqual([25, 13, 25, 13], Writes),
    Reads = lists:append([piece(read, Sector, Max, State) || Sector <- Pieces]),
    ?assertEqual([18, 18], Reads).

%% One request of Count sectors from Sector, its interrupt words delivered one at a time:
%% the indexes of the commands it sent, once it is answered ok.
piece(Op, Sector, Count, State) ->
    Words = case Op of
                read -> [?CC | lists:duplicate(Count, ?BRR)] ++ [?TC];
                write -> [?CC | lists:duplicate(Count, ?BWR)] ++ [?TC, ?CC]
            end,
    erx_device:script(#{present => [?PRESENT], interrupt => Words, {resp, 0} => [?TRAN], {resp, 3} => [?TRAN],
                        data => [0]}),
    Call = case Op of
               read -> {read, current, Sector, Count, now_ms()};
               write -> {write, current, Sector, binary:copy(<<0>>, Count * ?BLOCK), now_ms()}
           end,
    Ref = make_ref(),
    {noreply, Issued} = erx_blk_sd:handle_call(Call, {self(), Ref}, State),
    lists:foldl(fun(_Word, S) -> deliver(S) end, Issued, Words),
    ?assert(answered_ok(answer(Ref))),
    [(Word bsr 24) band 16#3f || {_Us, {command, Word}} <- erx_device:calls()].

answered_ok(ok) -> true;
answered_ok({ok, _}) -> true;
answered_ok(_) -> false.

%% The device process marks the card as a write is issued and cleans it only when a flush
%% is answered ok, so a flush with nothing written since the last is answered at the call,
%% with no command, and one behind a write issues its CMD13 and waits for its answer.
flush_after_a_write_only_test_() ->
    {timeout, 10, fun flush_after_a_write_only/0}.

flush_after_a_write_only() ->
    State = identified(),
    erx_device:script(#{present => [?PRESENT], interrupt => [?CC, ?BWR, ?TC, ?CC, ?CC],
                        {resp, 0} => [?TRAN], {resp, 3} => [?TRAN], data => [0]}),
    Clean = call(State, {flush, current, now_ms()}),
    ?assertEqual(ok, answer(Clean#call.ref)),
    Write = call(Clean#call.state, {write, current, 0, <<0:(?BLOCK * 8)>>, now_ms()}),
    Written = lists:foldl(fun(_, S) -> deliver(S) end, Write#call.state, [?CC, ?BWR, ?TC, ?CC]),
    ?assertEqual(ok, answer(Write#call.ref)),
    Dirty = call(Written, {flush, current, now_ms()}),
    ?assertEqual(none, answer(Dirty#call.ref)),
    Flushed = deliver(Dirty#call.state),
    ?assertEqual(ok, answer(Dirty#call.ref)),
    Again = call(Flushed, {flush, current, now_ms()}),
    ?assertEqual(ok, answer(Again#call.ref)).

%% The counting test of a 4 KiB write (docs/design-storage.md, "Verification and testing",
%% the rows of interrupt status events and of `present` reads between a write's blocks):
%% command complete, one buffer write ready, transfer complete, then CMD13's command
%% complete, the answer at the last and no earlier. At the buffer write ready each block is
%% fed once one read of `present` shows Buffer Write Enable, its interrupt written back
%% first, the first block after 1 read and each later one after 4, as the board measured.
four_kib_write_test_() ->
    {timeout, 10, fun four_kib_write/0}.

four_kib_write() ->
    Data = << <<(I rem 251):8>> || I <- lists:seq(0, 8 * ?BLOCK - 1) >>,
    Polls = [1 | lists:duplicate(7, 4)],
    Present = lists:append([lists:duplicate(N - 1, ?NO_SPACE) ++ [?PRESENT] || N <- Polls]),
    {Write, Started} = write_started(Data),
    erx_device:script(#{present => Present, interrupt => [?BWR, ?TC, ?CC], {resp, 0} => [?TRAN],
                        {resp, 3} => [?TRAN]}),
    {Fed, Ops} = deliver_recording(Started),
    ?assertEqual([{read, interrupt}, {write, interrupt, ?BWR} | fed_blocks(Data, Polls)], Ops),
    ?assertEqual(none, answer(Write#call.ref)),
    Done = deliver(Fed),
    ?assertEqual(none, answer(Write#call.ref)),
    _ = deliver(Done),
    ?assertEqual(ok, answer(Write#call.ref)).

%% A poll that runs out after its 2,000 reads writes nothing back and feeds nothing, and the
%% next buffer write ready asks again, whose first read finds the enable.
write_poll_run_out_test_() ->
    {timeout, 10, fun write_poll_run_out/0}.

write_poll_run_out() ->
    Data = binary:copy(<<16#5a>>, 8 * ?BLOCK),
    {Write, Started} = write_started(Data),
    erx_device:script(#{present => lists:duplicate(?SPACE_READS, ?NO_SPACE) ++ [?PRESENT],
                        interrupt => [?BWR, ?BWR, ?TC, ?CC], {resp, 0} => [?TRAN], {resp, 3} => [?TRAN]}),
    {Waiting, RunOut} = deliver_recording(Started),
    ?assertEqual([{read, interrupt}, {write, interrupt, ?BWR} | lists:duplicate(?SPACE_READS, {read, present})],
                 RunOut),
    {Fed, Ops} = deliver_recording(Waiting),
    ?assertEqual([{read, interrupt}, {write, interrupt, ?BWR} | fed_blocks(Data, lists:duplicate(8, 1))], Ops),
    _ = deliver(deliver(Fed)),
    ?assertEqual(ok, answer(Write#call.ref)).

%% A write of Data at sector 0 issued and its command complete delivered.
write_started(Data) ->
    State = identified(),
    erx_device:script(#{present => [?PRESENT], interrupt => [?CC], {resp, 0} => [?TRAN]}),
    Write = call(State, {write, current, 0, Data, now_ms()}),
    {Write, deliver(Write#call.state)}.

%% Each block of Data fed after its Polls reads of `present`, the last of which shows
%% Buffer Write Enable and has buffer write ready written back.
fed_blocks(Data, Polls) ->
    lists:append([lists:duplicate(N, {read, present})
                  ++ [{write, interrupt, ?BWR}, {write_fifo, data, binary:part(Data, K * ?BLOCK, ?BLOCK)}]
                  || {K, N} <- lists:enumerate(0, Polls)]).

%% One delivery and the stand-in's calls it made.
deliver_recording(State) ->
    Before = length(erx_device:calls()),
    Next = deliver(State),
    {Next, [Op || {_Us, Op} <- lists:nthtail(Before, erx_device:calls())]}.

%% An exception once the start has set the high-speed enable ends init/1 in a stop, so the
%% storage domain's restart reads the enable set and runs at default speed
%% (docs/design-storage.md, "When high speed fails"), never in ignore, which would leave the
%% card undriven for the rest of the power-on. Here the read of the internal clock's
%% stability for the 50 MHz clock raises, as the NIF raises on a bad handle.
an_exception_at_high_speed_fails_the_start_test_() ->
    {timeout, 10, fun an_exception_at_high_speed_fails_the_start/0}.

an_exception_at_high_speed_fails_the_start() ->
    {Answers, Actions} = model_run({high_speed, 800}),
    {BeforeEnable, [high_speed | _]} = lists:splitwith(fun(A) -> A =/= high_speed end, Actions),
    %% Each clock change reads the stability once: the start's 400 kHz, then the core's
    %% clocks before the enable; the next read, the 50 MHz clock's, raises.
    ClocksBefore = 1 + length([Hz || {clock, Hz} <- BeforeEnable]),
    Stable = lists:duplicate(ClocksBefore, 1) ++ [{raise, error, badarg}],
    Script = card_script(Answers),
    erx_device:script(Script#{max_current => [?MAX_CURRENT_800MA], {control1, clock_int_stable} => Stable}),
    lists:foreach(fun(_) -> self() ! {erx_irq, dev, 0} end, maps:get(interrupt, Script)),
    ?assertEqual({stop, {shutdown, sd_failed}}, erx_blk_sd:init(spec())),
    Ops = [Op || {_Us, Op} <- erx_device:calls()],
    ?assert(lists:member({write_field, control0, hispd, 1}, Ops)),
    flush_irqs().

%% The platform record's figure for the slot's 3.3 V supply reaches the start from the
%% record (`supply_3v3_ma`) and decides over the register: with the controller's word at 8
%% steps, 32 mA, below the model card's 200 mA check, a figure of 200 mA switches the card.
the_records_supply_figure_decides_the_start_test_() ->
    {timeout, 10, fun the_records_supply_figure_decides_the_start/0}.

the_records_supply_figure_decides_the_start() ->
    {Answers, _Actions} = model_run({high_speed, 200}),
    Script = card_script(Answers),
    erx_device:script(Script#{max_current => [8]}),
    lists:foreach(fun(_) -> self() ! {erx_irq, dev, 0} end, maps:get(interrupt, Script)),
    {ok, _State} = erx_blk_sd:init((spec())#{supply_3v3_ma => 200}),
    ?assert(lists:member({write_field, control0, hispd, 1}, [Op || {_Us, Op} <- erx_device:calls()])),
    flush_irqs().

flush_irqs() ->
    receive {erx_irq, dev, 0} -> flush_irqs() after 0 -> ok end.

%% Request made of the device process in State, its reply to a fresh reference.
call(State, Request) ->
    Ref = make_ref(),
    {noreply, Next} = erx_blk_sd:handle_call(Request, {self(), Ref}, State),
    #call{ref = Ref, state = Next}.

%% For each FIFO run of `data`, the word of the delivery it came in: each read of
%% `interrupt` takes the next of Words.
run_words(Ops, Words) ->
    run_words(Ops, Words, none).

run_words([], _Words, _Word) -> [];
run_words([{read, interrupt} | Ops], [Word | Words], _Before) -> run_words(Ops, Words, Word);
run_words([{read_fifo, data, _Count, _Acc} | Ops], Words, Word) -> [Word | run_words(Ops, Words, Word)];
run_words([_Op | Ops], Words, Word) -> run_words(Ops, Words, Word).

%% One delivery of the line to the device process. A stop keeps the state it stopped in,
%% which drops the deliveries after it, so a failed transfer shows in the checks above.
deliver(State) ->
    case erx_blk_sd:handle_info({erx_irq, dev, 0}, State) of
        {noreply, Next} -> Next;
        {stop, _Reason, Next} -> Next
    end.

answer(Ref) ->
    receive {Ref, Reply} -> Reply after 0 -> none end.

%% The device process's state once init/1 has identified the model's card: each command
%% the card core issues answered as the model answers it, a command without data with one
%% word of command complete and transfer complete (a transfer complete it does not await
%% is ignored), a read with command complete, buffer read ready and transfer complete in
%% three words, and its block given at `data`. Each register's scripted answers are what
%% the commands read from it, in command order.
identified() ->
    {Answers, _Actions} = model_run({default, host}),
    Script = card_script(Answers),
    erx_device:script(Script),
    lists:foreach(fun(_) -> self() ! {erx_irq, dev, 0} end, maps:get(interrupt, Script)),
    {ok, State} = erx_blk_sd:init(spec()),
    ?assertEqual(none, receive {erx_irq, dev, 0} = Left -> Left after 0 -> none end),
    State.

spec() ->
    #{role => block, peripheral => sdhci, memory => {object, 0, 1 bsl 20}}.

%% The controller's reads for a start whose commands the model answers with Answers.
card_script(Answers) ->
    Script = lists:foldl(fun append_reads/2, #{}, lists:map(fun reads/1, Answers)),
    Script#{present => [?PRESENT], capabilities => [?CAPABILITIES], slotisr_ver => [?VERSION],
            {control1, clock_int_stable} => [1], {control0, power_on} => [1]}.

%% Reads, one command's answers by register, after the answers of the commands before it.
append_reads(Reads, Script) ->
    maps:fold(fun(Register, Values, S) -> maps:update_with(Register, fun(Before) -> Before ++ Values end, Values, S) end,
              Script, Reads).

%% What the device process reads for one command the model answered, by register.
reads({response, none}) ->
    #{interrupt => [?CC bor ?TC]};
reads({response, [W0, W1, W2, W3]}) ->
    #{interrupt => [?CC bor ?TC], {resp, 0} => [W0], {resp, 1} => [W1], {resp, 2} => [W2], {resp, 3} => [W3]};
reads({response, R}) when is_integer(R) ->
    #{interrupt => [?CC bor ?TC], {resp, 0} => [R]};
reads({data, R1, Bytes}) ->
    #{interrupt => [?CC, ?BRR, ?TC], {resp, 0} => [R1], data => [W || <<W:32/little>> <= Bytes]}.

%% The model card's answers, in order, to the commands the card core issues to identify it
%% at Timing, and every action the core returned, in order.
model_run(Timing) ->
    {Core, Actions} = erx_blk_sd_card:start(#{cache => false, timing => Timing}),
    model_run(Actions, Core, erx_blk_sd_card_model:card(#{busy => 1}), [], Actions).

model_run(Actions, Core, Model, Answers, Seen) ->
    case lists:last(Actions) of
        {issue, Step} ->
            {Answer, Next} = erx_blk_sd_card_model:command(Step, Model),
            {Core1, Actions1} = erx_blk_sd_card:step(Core, Answer),
            model_run(Actions1, Core1, Next, [Answer | Answers], Seen ++ Actions1);
        {identified, _Card} ->
            {lists:reverse(Answers), Seen}
    end.

now_ms() ->
    erlang:monotonic_time(millisecond).

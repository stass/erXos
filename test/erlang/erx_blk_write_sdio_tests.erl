%% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
%% SPDX-License-Identifier: BSD-2-Clause

%% erx_blk_write's SDIO table (docs/design-wifi.md, "Commands go through
%% erx_blk_write"): each command's argument against the fields of the SDIO
%% Simplified Specification (5.1, p.35; 5.3, p.38) written out by hand, its
%% response and data phase, the byte and block limits of CMD53, every refusal,
%% and the two kinds: an SDIO plan issues only on a handle of kind sdio and an
%% SD plan only on one of kind sd, both refused before any access (the
%% recording stand-in for the device NIF, test/erlang/stand_in/erx_device.erl,
%% sees nothing). Then erx_blk_sdhci:issue/4 runs a multi-block CMD53 read and
%% write through the SDIO table on the stand-in.

-module(erx_blk_write_sdio_tests).

-include_lib("eunit/include/eunit.hrl").
-include("generated/erx_hw_sdhci.hrl").

-define(W, erx_blk_write).

plan(Step) ->
    {ok, Plan} = ?W:sdio_plan(Step),
    Plan.

command(Step) ->
    ?W:sdio_command(plan(Step)).

argument(Step) ->
    maps:get(argument, command(Step)).

field(Word, Put) ->
    Word band Put =/= 0.

arguments_test() ->
    %% CMD52: write 31, function 30:28, read-after-write 27, address 25:9, data 7:0.
    ?assertEqual(16#80000C08, argument({direct, write, 0, 16#06, 16#08})),
    ?assertEqual(16#12001400, argument({direct, read, 1, 16#1000A})),
    ?assertEqual(16#F3FFFE00, argument({direct, write, 7, 16#1FFFF, 0})),
    %% CMD53: block mode 27, incrementing 26, count 8:0; 512 bytes is count 0.
    ?assertEqual(16#15000004, argument({extended, read, 1, 16#8000, incr, {bytes, 4}})),
    ?assertEqual(16#10000000, argument({extended, read, 1, 0, fixed, {bytes, 512}})),
    ?assertEqual(16#AC000003, argument({extended, write, 2, 0, incr, {blocks, 512, <<0:(3 * 512 * 8)>>}})),
    ?assertEqual(16#280001FF, argument({extended, read, 2, 0, fixed, {blocks, 64, 511}})),
    %% CMD5's OCR, CMD3's zero, CMD7's address in 31:16.
    ?assertEqual(16#00300000, argument({io_send_op_cond, 16#00300000})),
    ?assertEqual(0, argument(send_relative_addr)),
    ?assertEqual(16#00010000, argument({select, 1})).

%% The argument layouts of abi/formats/sdio.txt against words written out by
%% hand from the same figures: a read-after-write CMD52 of 5Ah to function 1's
%% 1000Ah, and a 3-block incrementing CMD53 write to function 2's 8000h. The
%% stuff bits, CMD52's 26 and 8, are named by no range and refused.
argument_layouts_test() ->
    Direct = #{write => 1, function => 1, read_after_write => 1, address => 16#1000A, data => 16#5A},
    ?assertEqual(<<16#9A00145A:32/little>>,
                 erx_abi_layout:encode(erx_sdio_cmd52_argument, #{argument => Direct})),
    ?assertEqual({ok, #{argument => Direct}},
                 erx_abi_layout:decode(erx_sdio_cmd52_argument, <<16#9A00145A:32/little>>)),
    Extended = #{write => 1, function => 2, block_mode => 1, increment => 1, address => 16#8000, count => 3},
    ?assertEqual(<<16#AD000003:32/little>>,
                 erx_abi_layout:encode(erx_sdio_cmd53_argument, #{argument => Extended})),
    ?assertEqual({ok, #{argument => Extended}},
                 erx_abi_layout:decode(erx_sdio_cmd53_argument, <<16#AD000003:32/little>>)),
    [?assertEqual({error, {padding, erx_sdio_cmd52_argument}},
                  erx_abi_layout:decode(erx_sdio_cmd52_argument, <<Stuff:32/little>>))
     || Stuff <- [1 bsl 26, 1 bsl 8]],
    ?assertError(_, erx_abi_layout:encode(erx_sdio_cmd53_argument,
                                          #{argument => Extended#{address := 16#20000}})).

words_test() ->
    Index = fun(Step) -> ?ERX_HW_SDHCI_CMDTM_CMD_INDEX_GET(maps:get(word, command(Step))) end,
    ?assertEqual([5, 3, 7, 52, 53],
                 [Index(S) || S <- [{io_send_op_cond, 0}, send_relative_addr, {select, 1},
                                    {direct, read, 0, 0}, {extended, read, 1, 0, incr, {bytes, 4}}]]),
    %% R4 has no CRC or index check, as R3; R5 and R6 both, as R1; CMD7 busy.
    #{word := R4} = command({io_send_op_cond, 0}),
    ?assertNot(field(R4, ?ERX_HW_SDHCI_CMDTM_CMD_CRC_PUT(1))),
    ?assertNot(field(R4, ?ERX_HW_SDHCI_CMDTM_CMD_INDEX_CHECK_PUT(1))),
    #{word := R5} = command({direct, read, 0, 0}),
    ?assert(field(R5, ?ERX_HW_SDHCI_CMDTM_CMD_CRC_PUT(1))),
    ?assert(field(R5, ?ERX_HW_SDHCI_CMDTM_CMD_INDEX_CHECK_PUT(1))),
    ?assertMatch(#{dat := true}, command({select, 1})),
    ?assertMatch(#{dat := false, blksizecnt := none}, command({direct, write, 0, 7, 2})).

data_phase_test() ->
    Many = command({extended, read, 2, 0, fixed, {blocks, 64, 3}}),
    #{word := Word, blksizecnt := Size} = Many,
    ?assertEqual(64 bor (3 bsl 16), Size),
    ?assert(field(Word, ?ERX_HW_SDHCI_CMDTM_TRNS_MULTI_PUT(1))),
    ?assert(field(Word, ?ERX_HW_SDHCI_CMDTM_TRNS_READ_PUT(1))),
    %% A counted CMD53 needs no stop command: Auto CMD12 is never set.
    ?assertNot(field(Word, ?ERX_HW_SDHCI_CMDTM_TRNS_ACMD12_PUT(1))),
    ?assertEqual(#{response => r5, data => {read, 64, 3}},
                 ?W:sdio_shape(plan({extended, read, 2, 0, fixed, {blocks, 64, 3}}))),
    ?assertEqual(#{response => r5, data => {write, 5, 1}},
                 ?W:sdio_shape(plan({extended, write, 1, 0, incr, {bytes, <<1, 2, 3, 4, 5>>}}))),
    ?assertEqual(#{response => r4, data => none}, ?W:sdio_shape(plan({io_send_op_cond, 0}))),
    ?assertEqual(#{response => r1b, data => none}, ?W:sdio_shape(plan({select, 9}))).

refusals_test() ->
    Refused = [{io_send_op_cond, 1 bsl 24}, {io_send_op_cond, 16#0F}, {select, 0}, {select, 16#10000},
               {direct, read, 8, 0}, {direct, read, 0, 16#20000}, {direct, write, 0, 0, 256},
               {extended, read, 1, 0, incr, {bytes, 0}}, {extended, read, 1, 0, incr, {bytes, 513}},
               {extended, read, 1, 0, incr, {blocks, 64, 0}}, {extended, read, 1, 0, incr, {blocks, 64, 512}},
               {extended, read, 1, 0, incr, {blocks, 2049, 1}}, {extended, read, 1, 0, sideways, {bytes, 4}},
               {extended, write, 1, 0, incr, {bytes, <<>>}}, {extended, write, 1, 0, incr, {bytes, <<0:(513 * 8)>>}},
               {extended, write, 1, 0, incr, {blocks, 64, <<0:(65 * 8)>>}},
               {extended, write, 1, 0, incr, {blocks, 1, <<0:(512 * 8)>>}},
               {cmd, 17, 0}, {cmd, 0, 0}, garbage],
    [?assertMatch({error, {sdio_refused, _}}, ?W:sdio_plan(Step)) || Step <- Refused].

%% A handle takes its kind from the record it opens: EMMC2's block sdhci record is sd, the
%% legacy controller's sdio sdhci record is sdio, and a record of any other role or
%% peripheral, a virtio block record among them, opens nothing.
record_kind_test() ->
    erx_device:script(#{}),
    ?assertEqual(sd, erx_blk_sd_regs:kind(regs(block))),
    ?assertEqual(sdio, erx_blk_sd_regs:kind(regs(sdio))),
    ?assertEqual({error, {record, net, sdhci}}, erx_blk_sd_regs:open(#{role => net, peripheral => sdhci})),
    ?assertEqual({error, {record, block, virtio_blk}},
                 erx_blk_sd_regs:open(#{role => block, peripheral => virtio_blk})),
    ?assertEqual({error, {record, sdio, none}}, erx_blk_sd_regs:open(#{role => sdio})),
    ?assertEqual({error, {record, none, none}}, erx_blk_sd_regs:open(#{})),
    ?assertEqual([], erx_device:calls()).

%% erx_blk_sdhci:issue/4 on an sdio handle, through the SDIO table: a CMD53 read of three
%% 6-byte blocks takes two words per block from `data` and keeps the first six bytes of
%% each, and a 2-block write feeds block 0, then block 1, each padded to whole words.
%% Every interrupt word is delivered as a line message the test posts to itself.
sdhci_issue_test() ->
    Blocks = [<<B:8, (B + 1):8, (B + 2):8, (B + 3):8, (B + 4):8, (B + 5):8>> || B <- [16#10, 16#20, 16#30]],
    Words = [W || Block <- Blocks, <<W:32/little>> <= <<Block/binary, 16#EE, 16#EE>>],
    Read = plan({extended, read, 1, 16#100, incr, {blocks, 6, 3}}),
    Cc = ?ERX_HW_SDHCI_INTERRUPT_RESPONSE_MASK,
    Rr = ?ERX_HW_SDHCI_INTERRUPT_DATA_AVAIL_MASK,
    Wr = ?ERX_HW_SDHCI_INTERRUPT_SPACE_AVAIL_MASK,
    Tc = ?ERX_HW_SDHCI_INTERRUPT_DATA_END_MASK,
    ?assertEqual({data, 16#1000, iolist_to_binary(Blocks)},
                 sdhci_issue(Read, #{data => Words, {resp, 0} => [16#1000], interrupt => [Cc, Rr, Rr, Rr bor Tc]})),
    #{word := ReadWord} = ?W:sdio_command(Read),
    ?assert(lists:member({command, ReadWord}, [Op || {_Us, Op} <- erx_device:calls()])),
    Write = plan({extended, write, 1, 16#100, incr, {blocks, 6, <<1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12>>}}),
    ?assertEqual({response, 16#1000},
                 sdhci_issue(Write, #{{resp, 0} => [16#1000], interrupt => [Cc, Wr, Wr, Tc]})),
    ?assertEqual([<<1, 2, 3, 4, 5, 6, 0, 0>>, <<7, 8, 9, 10, 11, 12, 0, 0>>],
                 [B || {_Us, {write_fifo, data, B}} <- erx_device:calls()]).

%% Issues Plan on an sdio handle with Script's reads, one line delivery per interrupt word.
sdhci_issue(Plan, #{interrupt := Interrupts} = Script) ->
    erx_device:script(Script#{present => [0]}),
    Regs = regs(sdio),
    Dev = erx_blk_sd_regs:device(Regs),
    {ok, Irq} = erx_irq_line:attach(Dev, 0),
    [self() ! {erx_irq, Dev, 0} || _ <- Interrupts],
    {Answer, _Regs} = erx_blk_sdhci:issue(Regs, Plan, {line, Irq, 0}, 1000),
    Answer.

kinds_test() ->
    erx_device:script(#{}),
    {ok, SdPlan} = ?W:sd_plan({cmd, 0, 0}),
    ?assertEqual({error, {sdio_refused, kind}}, ?W:sdio_issue(regs(block), plan(send_relative_addr))),
    ?assertEqual({error, {sd_refused, kind}}, ?W:sd_issue(regs(sdio), SdPlan)),
    ?assertEqual([], erx_device:calls()).

%% An SDIO plan issues through a handle of kind sdio: arg, then the command.
issue_test() ->
    erx_device:script(#{present => [0]}),
    Plan = plan({direct, read, 1, 16#1000A}),
    {ok, _} = ?W:sdio_issue(regs(sdio), Plan),
    #{word := Word} = ?W:sdio_command(Plan),
    Ops = [Op || {_Us, Op} <- erx_device:calls()],
    ?assertEqual([{write, arg, 16#12001400}, {command, Word}], lists:nthtail(length(Ops) - 2, Ops)).

%% A block-mode CMD53's wait: a buffer event per block, then transfer complete.
multi_block_wait_test() ->
    Shape = ?W:sdio_shape(plan({extended, read, 2, 0, fixed, {blocks, 64, 3}})),
    W0 = erx_blk_sd_host:command(Shape),
    {continue, [read_response], W1} = erx_blk_sd_host:command_step(W0, [command_complete]),
    {continue, [read_block, read_block], W2} =
        erx_blk_sd_host:command_step(W1, [buffer_read_ready, buffer_read_ready]),
    ?assertEqual([buffer_read_ready, transfer_complete], erx_blk_sd_host:awaited(W2)),
    ?assertMatch({fail, _}, erx_blk_sd_host:command_step(W2, [transfer_complete])),
    ?assertEqual({done, [read_block]},
                 erx_blk_sd_host:command_step(W2, [buffer_read_ready, transfer_complete])),
    WriteShape = ?W:sdio_shape(plan({extended, write, 2, 0, incr, {blocks, 64, <<0:(3 * 64 * 8)>>}})),
    ?assertEqual([command_complete, buffer_write_ready, buffer_write_ready, buffer_write_ready, transfer_complete],
                 erx_blk_sd_host:awaited(erx_blk_sd_host:command(WriteShape))).

feed_test() ->
    erx_device:script(#{}),
    Plan = plan({extended, write, 1, 0, incr, {bytes, <<1, 2, 3, 4, 5>>}}),
    ok = ?W:sdio_feed(regs(sdio), Plan, 0),
    ?assertEqual([{write_fifo, data, <<1, 2, 3, 4, 5, 0, 0, 0>>}], [Op || {_Us, Op} <- erx_device:calls()]),
    ?assertEqual({error, {feed, 1}}, ?W:sdio_feed(regs(sdio), Plan, 1)).

%% A handle on a record of Role, opened through the device stand-in.
regs(Role) ->
    {ok, Regs} = erx_blk_sd_regs:open(#{role => Role, peripheral => sdhci}),
    Regs.

%% A CMD53's mode: bytes from 1 up to the function's block size and the wire's 512, else
%% 1 to 511 whole blocks of a size of 1 to 2,048; with no block size programmed, bytes up
%% to 512 only; anything else refused.
sdio_mode_test() ->
    ?assertEqual(bytes, ?W:sdio_mode(512, none)),
    ?assertEqual(refused, ?W:sdio_mode(513, none)),
    ?assertEqual(refused, ?W:sdio_mode(0, none)),
    ?assertEqual(bytes, ?W:sdio_mode(64, 64)),
    ?assertEqual({blocks, 64, 2}, ?W:sdio_mode(128, 64)),
    ?assertEqual(refused, ?W:sdio_mode(100, 64)),
    ?assertEqual(bytes, ?W:sdio_mode(512, 1024)),
    ?assertEqual(refused, ?W:sdio_mode(600, 1024)),
    ?assertEqual({blocks, 1024, 2}, ?W:sdio_mode(2048, 1024)),
    ?assertEqual({blocks, 4, 511}, ?W:sdio_mode(2044, 4)),
    ?assertEqual(refused, ?W:sdio_mode(2048, 4)),
    ?assertEqual(refused, ?W:sdio_mode(4096, 4096)),
    ?assertEqual(refused, ?W:sdio_mode(0, 64)),
    ?assertEqual(refused, ?W:sdio_mode(64, 0)),
    ?assertEqual(refused, ?W:sdio_mode(a, 64)).

%% Every mode sdio_mode/2 decides is a CMD53 sdio_plan/1 builds, in both directions, for
%% every length up to 70,000 bytes over block sizes at and around each limit, so a step
%% the mode admits never stops at the table.
sdio_mode_agrees_with_the_table_test() ->
    Sizes = [none, 1, 2, 4, 64, 511, 512, 513, 1024, 2047, 2048],
    Lengths = lists:seq(1, 1100) ++ lists:seq(1101, 70000, 7),
    lists:foreach(
      fun({Len, Size}) ->
              case ?W:sdio_mode(Len, Size) of
                  refused -> ok;
                  bytes -> planned(Len, {bytes, Len}, {bytes, <<0:(Len * 8)>>});
                  {blocks, S, C} -> planned(Len, {blocks, S, C}, {blocks, S, <<0:(Len * 8)>>})
              end
      end, [{Len, Size} || Size <- Sizes, Len <- Lengths]).

planned(Len, Read, Write) ->
    ?assertMatch({Len, {ok, _}}, {Len, ?W:sdio_plan({extended, read, 1, 0, incr, Read})}),
    ?assertMatch({Len, {ok, _}}, {Len, ?W:sdio_plan({extended, write, 1, 0, incr, Write})}).

%% A function's block size is 1 to the smaller of 2,048 and the controller's largest block.
sdio_block_size_test() ->
    ?assert(?W:sdio_block_size(1, 1024)),
    ?assert(?W:sdio_block_size(1024, 1024)),
    ?assertNot(?W:sdio_block_size(1025, 1024)),
    ?assert(?W:sdio_block_size(2048, 4096)),
    ?assertNot(?W:sdio_block_size(2049, 4096)),
    ?assertNot(?W:sdio_block_size(0, 1024)),
    ?assertNot(?W:sdio_block_size(65536, 1024)),
    ?assertNot(?W:sdio_block_size(x, 1024)).

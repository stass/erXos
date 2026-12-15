# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require 'open3'
require 'tmpdir'
require_relative '../fixtures/erlang_build'
require_relative '../../tools/lib/erx/raspi4b_shell'

# Runs the EUnit cases of the SD host controller's pure cores, erx_blk_sd_card and
# erx_blk_sd_host (test/erlang/erx_blk_sd_card_tests.erl against the reference card of
# erx_blk_sd_card_model.erl, and erx_blk_sd_host_tests.erl), compiled from source on
# stock's emulator (ERX_ERL and ERX_ERLC, which make check supplies); they are pure, so
# they need no hosted build; and erx_blk_write's issue and feed against the recording
# stand-in for the device NIF (test/erlang/stand_in/erx_device.erl, erx_blk_sd_issue_tests.erl), and the
# device process's start over it (erx_blk_sd_start_tests.erl). Then each seeded fault of the design's "Verification and
# testing" is compiled in place of its module, and the cases must fail on it, which shows
# they exercise what they guard.
class ErxBlkSdTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)
  APPLICATIONS = %w[erx erx_blk].freeze
  TESTS = %w[test/erlang/erx_blk_sd_card_model.erl test/erlang/erx_blk_sd_card_tests.erl test/erlang/erx_blk_write_sd_tests.erl
             test/erlang/erx_blk_sd_host_tests.erl test/erlang/stand_in/erx_device.erl
             test/erlang/erx_blk_sd_issue_tests.erl test/erlang/stand_in/erx_irq_line.erl
             test/erlang/erx_blk_sd_start_tests.erl test/erlang/erx_blk_sd_events_tests.erl
             test/erlang/erx_blk_sd_read_tests.erl].freeze
  # init/1 logs through erx_log, whose NIF the host lacks; the read test needs init/1's state.
  LOG = { 'erlang/apps/erx/src/erx_log.erl' => File.read(File.join(ROOT, 'test/fixtures/erx_log_standin.erl')) }.freeze
  CARD = 'erlang/apps/erx_blk/src/erx_blk_sd_card.erl'
  HOST = 'erlang/apps/erx_blk/src/erx_blk_sd_host.erl'
  WRITE = 'erlang/apps/erx_blk/src/erx_blk_write.erl'
  REGS = 'erlang/apps/erx_blk/src/erx_blk_sd_regs.erl'
  SD = 'erlang/apps/erx_blk/src/erx_blk_sd.erl'

  # Each fault: the module, the text replaced, its replacement, and the cases that catch it.
  Fault = Data.define(:name, :source, :from, :to, :cases)
  FAULTS = [
    # CMD6's argument not checked: a step could change the driver strength, the command
    # system or the power limit.
    Fault.new(name: "CMD6's argument not checked", source: WRITE,
              from: 'Arg =:= ?SD_SWITCH_CHECK orelse Arg =:= ?SD_SWITCH_SET;', to: 'true;',
              cases: 'erx_blk_write_sd_tests'),
    # Command class 10 not required: a card without the switch function would be sent CMD6.
    Fault.new(name: 'class 10 not required', source: CARD,
              from: 'when Spec >= 1, Ccc band ?CCC_SWITCH =/= 0 ->', to: 'when Spec >= 1, Ccc >= 0 ->',
              cases: 'erx_blk_sd_card_tests'),
    # A stale buffer write ready feeds a block without Buffer Write Enable: the buffer
    # would drop the block's words and the next block would land in its sector.
    Fault.new(name: 'a write block fed at the interrupt, not at space', source: HOST,
              from: "  when Moved < Count ->\n    {T, [await_space]};",
              to: "  when Moved < Count ->\n    {T#transfer{moved = Moved + 1}, [{write_block, Moved}]};",
              cases: 'erx_blk_sd_host_tests'),
    # The check's current not compared with the host's supply: a card could draw more
    # than the controller states it gives.
    Fault.new(name: "the switch's current not held to the supply", source: CARD,
              from: 'Current > 0 andalso Current =< Supply;', to: 'Current > 0;',
              cases: 'erx_blk_sd_card_tests'),
    # The comparison made strict: a card whose check asks exactly the supply would be held
    # at default speed.
    Fault.new(name: "the switch's current held below the supply, not at it", source: CARD,
              from: 'Current > 0 andalso Current =< Supply;', to: 'Current > 0 andalso Current < Supply;',
              cases: 'erx_blk_sd_card_tests'),
    # The platform record's figure ignored in the decision: a board whose record states the
    # slot's supply would be held to the register's.
    Fault.new(name: "the platform's supply figure ignored", source: HOST,
              from: "supply(_MaxCurrent, Platform) when is_integer(Platform), Platform > 0 ->\n    {platform, Platform};\n",
              to: '', cases: 'erx_blk_sd_host_tests'),
    # The record's figure not handed to the decision: the start would hold the card to the
    # register whatever the record states.
    Fault.new(name: "the record's supply figure not read", source: SD,
              from: 'maps:get(supply_3v3_ma, Spec, undefined)', to: 'undefined',
              cases: 'erx_blk_sd_read_tests'),
    # The enable found set not read: a card that failed at 50 MHz would be switched again
    # on every restart.
    Fault.new(name: 'the restart reason dropped', source: HOST,
              from: 'Control0 band ?ERX_HW_SDHCI_CONTROL0_HISPD_MASK =/= 0 -> {default, restart};',
              to: 'Control0 band 0 =/= 0 -> {default, restart};', cases: 'erx_blk_sd_host_tests'),
    # An error after the switch refused instead of failing: the card would stay undriven
    # for the power-on rather than restart at default speed.
    Fault.new(name: 'an error at high speed refused, not failed', source: CARD,
              from: "refuse(#id{phase = Phase, switched = true} = S, Detail) ->\n    {S#id{phase = finished}, [{fail, {Phase, Detail}}]};\n",
              to: '', cases: 'erx_blk_sd_card_tests'),
    # The 10-bit divider's high bits dropped: a base clock above 204 MHz would identify a
    # card at a clock above 400 kHz.
    Fault.new(name: "the 10-bit divider's high bits dropped", source: HOST,
              from: 'High = Half bsr ?ERX_HW_SDHCI_CONTROL1_DIVIDER_WIDTH,', to: 'High = 0,',
              cases: 'erx_blk_sd_start_tests'),
    # The data timeout counter past the smallest above the longest busy: a stuck busy would
    # wait up to twice as long before the controller fails it.
    Fault.new(name: 'timeout counter not the smallest', source: HOST,
              from: 'false -> counter_above_busy(C + 1, Hz)', to: 'false -> counter_above_busy(C + 2, Hz)',
              cases: 'erx_blk_sd_host_tests'),
    # The counter's law one short: 2^(12 + C) periods in place of 2^(13 + C), which would
    # halve every counter's interval and pick a counter one too large.
    Fault.new(name: 'timeout periods exponent one short', source: HOST,
              from: '1 bsl (?TIMEOUT_PERIODS_EXPONENT + C).',
              to: '1 bsl (?TIMEOUT_PERIODS_EXPONENT - 1 + C).',
              cases: 'erx_blk_sd_host_tests'),
    Fault.new(name: 'CMD8 timeout refused', source: CARD,
              from: "    cmd8_answer(S, timeout);\n", to: "    refuse(S, timeout);\n",
              cases: 'erx_blk_sd_card_tests'),
    Fault.new(name: 'CMD8 timeout without line resets', source: CARD,
              from: 'Next, [{reset, cmd}, {reset, dat}], cmd(55, 0))', to: 'Next, [], cmd(55, 0))',
              cases: 'erx_blk_sd_card_tests'),
    Fault.new(name: 'any READ_BL_LEN admitted', source: CARD,
              from: 'when Len >= 9, Len =< 11 ->', to: 'when Len >= 0 ->', cases: 'erx_blk_sd_card_tests'),
    Fault.new(name: 'capacity bit and CSD structure not compared', source: CARD,
              from: 'admit(false, #{structure := 0, read_bl_len := Len, c_size',
              to: 'admit(_, #{structure := 0, read_bl_len := Len, c_size',
              cases: 'erx_blk_sd_card_tests'),
    Fault.new(name: 'R2 not shifted', source: CARD,
              from: '{ok, (Stored bsl 8) band ((1 bsl 128) - 1)};', to: '{ok, Stored};',
              cases: 'erx_blk_sd_card_tests'),
    Fault.new(name: 'cache left on', source: CARD,
              from: 'cache(S, {ok, #{cache := false}}) ->', to: 'cache(S, {ok, #{cache := _}}) ->',
              cases: 'erx_blk_sd_card_tests'),
    Fault.new(name: 'cache read-back skipped', source: CARD,
              from: 'issue(S1, disable_check, [], pe_read(S1))', to: 'identified(S1, flushed)',
              cases: 'erx_blk_sd_card_tests'),
    Fault.new(name: 'cache on without the register set reporting it', source: CARD,
              from: '    Wanted andalso Support.', to: '    Wanted.',
              cases: 'erx_blk_sd_card_tests'),
    Fault.new(name: 'cache on without the option', source: CARD,
              from: '    Wanted andalso Support.', to: '    Support.',
              cases: 'erx_blk_sd_card_tests'),
    Fault.new(name: 'a cache flush given an issue limit of its own', source: HOST,
              from: '#transfer{op = flush, count = Count, accepted = Accepted, issue_by = issue_by(Request),',
              to: '#transfer{op = flush, count = Count, accepted = Accepted, issue_by = Accepted + 1000,',
              cases: 'erx_blk_sd_host_tests'),
    Fault.new(name: 'a start flush that never finishes drives the card', source: CARD,
              from: 'refuse(S1, {flush_timeout, Polls});',
              to: 'issue(S1, disable_write, [], pe_write(S1, ?PE_CACHE_ENABLE, 0));',
              cases: 'erx_blk_sd_card_tests'),
    Fault.new(name: 'a write leaves the card clean', source: HOST,
              from: 'dirty(_Dirty, {issued, Op}) when Op =/= read, Op =/= flush -> true;',
              to: 'dirty(Dirty, {issued, _Op}) -> Dirty;',
              cases: 'erx_blk_sd_host_tests'),
    Fault.new(name: 'a failed flush cleans the card', source: HOST,
              from: 'dirty(_Dirty, {answered, flush, ok}) -> false;',
              to: 'dirty(_Dirty, {answered, flush, _}) -> false;', cases: 'erx_blk_sd_host_tests'),
    Fault.new(name: 'clean flush not skipped', source: HOST,
              from: 'kind_of(#{dirty := false}) -> clean;',
              to: 'kind_of(#{dirty := false}) -> status;', cases: 'erx_blk_sd_host_tests'),
    Fault.new(name: 'cache flush answered while the bit is set', source: HOST,
              from: "polled = true} = T, {transfer_complete, _AutoR1}) ->\n    {T#transfer{phase = flush_poll}, [{issue, poll}]};",
              to: "polled = true} = T, {transfer_complete, _AutoR1}) ->\n    finish(T, {answer, ok});",
              cases: 'erx_blk_sd_host_tests'),
    Fault.new(name: 'a malformed poll read as clear', source: HOST,
              from: '{error, malformed} -> finish(T, {fail, {poll, malformed}})',
              to: '{error, malformed} -> {T#transfer{polled = false}, []}', cases: 'erx_blk_sd_host_tests'),
    Fault.new(name: 'the device process never marks a write', source: SD,
              from: 'Marked = erx_blk_sd_host:dirty(Dirty, {issued, Job#job.op}),', to: 'Marked = Dirty,',
              cases: 'erx_blk_sd_read_tests'),
    Fault.new(name: 'the device process never cleans the card', source: SD,
              from: 'Dirty = erx_blk_sd_host:dirty(State#state.dirty, {answered, Job#job.op, Answer}),',
              to: 'Dirty = State#state.dirty,', cases: 'erx_blk_sd_read_tests'),
    # Buffer write ready not written back once a poll found the enable: the interrupt
    # raised for the block just fed would ask for space a second time.
    Fault.new(name: "the poll's write-back dropped", source: SD,
              from: 'Acked = erx_blk_sd_regs:write(Regs, interrupt, erx_blk_sd_host:space_ack()),',
              to: 'Acked = Regs,', cases: 'erx_blk_sd_read_tests'),
    # The poll past its bound: a buffer that never frees would hold the process longer than
    # the design's 2,000 reads.
    Fault.new(name: 'the poll runs past its bound', source: SD,
              from: '-define(SPACE_READS, 2000).', to: '-define(SPACE_READS, 2001).',
              cases: 'erx_blk_sd_read_tests'),
    # No poll: each block would wait for its own interrupt's round trip, which the design's
    # one buffer write ready a write rules out.
    Fault.new(name: 'every block waits for its interrupt', source: SD,
              from: 'case space(State#state.dev, ?SPACE_READS) of', to: 'case space(State#state.dev, 0) of',
              cases: 'erx_blk_sd_read_tests'),
    # An exception after the high-speed enable taken as a refusal: the card would stay
    # undriven for the power-on rather than restart at default speed.
    Fault.new(name: 'an exception at high speed refused, not failed', source: SD,
              from: 'Class:Raised:Stack -> {error, {high_speed, {Class, Raised, lists:sublist(Stack, 2)}}}',
              to: 'Class:Raised:Stack -> {error, {Class, Raised, lists:sublist(Stack, 2)}}',
              cases: 'erx_blk_sd_read_tests'),
    Fault.new(name: 'data track waits for command complete', source: HOST,
              from: 'take([Event | Rest], #wait{data = [Event | Track]} = W, Actions) ->',
              to: 'take([Event | Rest], #wait{response = taken, data = [Event | Track]} = W, Actions) ->',
              cases: 'erx_blk_sd_host_tests'),
    Fault.new(name: 'identification holds the data track until command complete', source: HOST,
              from: 'take([Event | Rest], #wait{data = [Event | Track]} = W, Actions) ->',
              to: 'take([Event | Rest], #wait{response = taken, data = [Event | Track]} = W, Actions) ->',
              cases: 'erx_blk_sd_events_tests'),
    Fault.new(name: 'divider compares with <', source: HOST,
              from: 'Base =< Target * D]', to: 'Base < Target * D]', cases: 'erx_blk_sd_host_tests'),
    Fault.new(name: 'out of range ignored on every transfer', source: HOST,
              from: "auto_cmd12_errors(#transfer{}, AutoR1) ->\n    r1_errors(AutoR1).",
              to: "auto_cmd12_errors(#transfer{}, AutoR1) ->\n    without_out_of_range(r1_errors(AutoR1)).",
              cases: 'erx_blk_sd_host_tests'),
    Fault.new(name: '1.8 V check dropped', source: HOST,
              from: 'Control2 band ?SIGNALLING_1V8 =/= 0 ->', to: 'Control2 band ?SIGNALLING_1V8 =:= -1 ->',
              cases: 'erx_blk_sd_host_tests'),
    Fault.new(name: 'SD table admits CMD24', source: WRITE,
              from: "sd_table(_Command) -> refused.\n",
              to: "sd_table({cmd, 24}) -> {ok, r1, {write, ?SD_BLOCK}};\nsd_table(_Command) -> refused.\n",
              cases: 'erx_blk_write_sd_tests'),
    Fault.new(name: 'Auto CMD12 left off', source: WRITE,
              from: 'AutoCmd12 = case Stop of auto_cmd12 -> Multiple; no_stop -> 0 end,',
              to: 'AutoCmd12 = 0,', cases: 'erx_blk_write_sd_tests'),
    Fault.new(name: 'register writes not spaced', source: REGS,
              from: 'max(0, Last + ?SPACING_US - Now).', to: '0 * (Last + Now).',
              cases: 'erx_blk_write_sd_tests'),
    Fault.new(name: "CMD49 argument unchecked", source: WRITE,
              from: "sd_argument({cmd, 49}, Arg, {write, <<Value, Rest/binary>>}) ->",
              to: "sd_argument({cmd, 4900}, Arg, {write, <<Value, Rest/binary>>}) ->", cases: "erx_blk_write_sd_tests"),
    Fault.new(name: "feed past the plan's blocks", source: WRITE,
              from: "sd_feed(Regs, #sd_plan{data = {write, Size, Count}, feed = Feed}, Index)\n  when is_integer(Index), Index >= 0, Index < Count ->",
              to: "sd_feed(Regs, #sd_plan{data = {write, Size, Count}, feed = Feed}, Index)\n  when is_integer(Index), Index >= 0, Index =< Count ->", cases: "erx_blk_sd_issue_tests"),
    # The counting test's seed: a block fed one write/3 a word again, 128 calls a block
    # where the FIFO run makes one.
    Fault.new(name: 'a block fed a word a call', source: WRITE,
              from: '    erx_device:write_fifo(Dev, data, binary:part(Feed, Index * Size, Size));',
              to: '    lists:foreach(fun(Word) -> erx_device:write(Dev, data, Word) end, ' \
                  '[W || <<W:32/little>> <= binary:part(Feed, Index * Size, Size)]);',
              cases: 'erx_blk_sd_issue_tests'),
    # The read counting test's seeds: a block read one read/2 a word, 1,024 calls on `data`
    # where the runs make 8; each run given <<>> and the blocks joined after it, which
    # answers the same bytes but gives no run the blocks before it; and a read answered
    # with only its last block; and a block read on the command's command complete, a status
    # event that is not buffer ready.
    Fault.new(name: 'a block read a word a call', source: SD,
              from: '            Appended = erx_device:read_fifo(State#state.dev, data, ?BLOCK_WORDS, Read),',
              to: '            Appended = <<Read/binary, << <<(erx_device:read(State#state.dev, data)):32/little>> ' \
                  '|| _ <- lists:seq(1, ?BLOCK_WORDS) >>/binary>>,',
              cases: 'erx_blk_sd_read_tests'),
    Fault.new(name: 'each run given <<>> and the blocks joined', source: SD,
              from: '            Appended = erx_device:read_fifo(State#state.dev, data, ?BLOCK_WORDS, Read),',
              to: '            Appended = <<Read/binary, (erx_device:read_fifo(State#state.dev, data, ?BLOCK_WORDS, <<>>))/binary>>,',
              cases: 'erx_blk_sd_read_tests'),
    Fault.new(name: 'a read answered with its last block only', source: SD,
              from: 'reply(#job{op = read}, ok, Read) -> {ok, Read};',
              to: 'reply(#job{op = read}, ok, Read) -> {ok, binary:part(Read, byte_size(Read), -512)};',
              cases: 'erx_blk_sd_read_tests'),
    Fault.new(name: 'a block read on command complete', source: HOST,
              from: '        0 -> {T#transfer{phase = data}, []};',
              to: '        0 -> {T#transfer{phase = data, moved = 1}, [read_block]};',
              cases: 'erx_blk_sd_read_tests'),
    Fault.new(name: "inhibit not awaited", source: WRITE,
              from: "erx_blk_sd_host:inhibited(erx_device:read(Dev, present), Dat) of",
              to: "erx_blk_sd_host:inhibited(erx_device:read(Dev, present), Dat) andalso false of",
              cases: "erx_blk_sd_issue_tests"),
    Fault.new(name: 'response error not acknowledged', source: HOST,
              from: "     {?ERX_HW_SDHCI_INTERRUPT_CARD_REMOVE_MASK, card_remove}\n     | error_bits()].",
              to: "     {?ERX_HW_SDHCI_INTERRUPT_CARD_REMOVE_MASK, card_remove}\n" \
                  "     | error_bits() -- [{?ERX_HW_SDHCI_INTERRUPT_RESP_ERR_MASK, response}]].",
              cases: 'erx_blk_sd_host_tests'),
    # The SD limit is what the record's DMA memory holds: taken from virtio's queue, or with
    # the ADMA2 table left out, it is wrong, and at 16 a contiguous 1 MiB is 128 requests.
    Fault.new(name: "the SD limit taken from virtio's", source: SD,
              from: 'case erx_blk_sd_host:max_sectors(dma_memory(Spec)) of',
              to: 'case erx_blk_request:max_sectors(dma_memory(Spec)) of',
              cases: 'erx_blk_sd_read_tests'),
    Fault.new(name: 'the ADMA2 table left out of the fit', source: HOST,
              from: 'page_round(Entries * ?ERX_SDHCI_ADMA2_ENTRY_SIZE) + page_round(Sectors * ?BLOCK_BYTES).',
              to: '0 * Entries + page_round(Sectors * ?BLOCK_BYTES).',
              cases: 'erx_blk_sd_host_tests'),
    Fault.new(name: "the SD buffer past the device NIF's largest", source: HOST,
              from: 'adma2_bytes(Next) =< Memory andalso Buffer =< ?ERX_DEVICE_BUFFER_MAX of',
              to: 'adma2_bytes(Next) =< Memory andalso Buffer > 0 of',
              cases: 'erx_blk_sd_host_tests'),
    Fault.new(name: 'the SD limit set to 16 sectors', source: HOST,
              from: 'max_sectors(Memory) -> largest_fitting(Memory, 0).', to: 'max_sectors(_Memory) -> 16.',
              cases: 'erx_blk_sd_read_tests'),
    Fault.new(name: 'an issued request failed 1.1 s after its acceptance', source: HOST,
              from: '    case Now >= erx_blk_request:answer_by(Accepted) of',
              to: '    case Now >= erx_blk_request:answer_by(Accepted) - 26900 of',
              cases: 'erx_blk_sd_host_tests'),
    Fault.new(name: 'an issued request never failed', source: HOST,
              from: '    case Now >= erx_blk_request:answer_by(Accepted) of',
              to: '    case Now >= erx_blk_request:answer_by(Accepted) * 2 of',
              cases: 'erx_blk_sd_host_tests'),
    Fault.new(name: 'the answer timer armed at the issue limit', source: HOST,
              from: 'deadline(#transfer{accepted = Accepted}) -> erx_blk_request:answer_by(Accepted).',
              to: 'deadline(#transfer{issue_by = IssueBy}) -> IssueBy.',
              cases: 'erx_blk_sd_host_tests'),
    Fault.new(name: 'a waiting request issued at its last moment', source: HOST,
              from: 'is_integer(Now), Now >= IssueBy ->',
              to: 'is_integer(Now), Now > IssueBy ->',
              cases: 'erx_blk_sd_host_tests'),
    Fault.new(name: 'an event taken before the deadlines due at its time', source: HOST,
              from: '    case step(T, {tick, Now}) of',
              to: '    case {T, []} of',
              cases: 'erx_blk_sd_host_tests'),
    Fault.new(name: 'the data timeout status ignored', source: HOST,
              from: "     {?ERX_HW_SDHCI_INTERRUPT_DATA_TIMEOUT_MASK, data_timeout},\n", to: '',
              cases: 'erx_blk_sd_host_tests')
  ].freeze

  def test_sd_cores_pass_under_eunit
    Dir.mktmpdir('erx-blk-sd-test') do |work|
      ErlangBuild.compile(work, applications: APPLICATIONS, tests: TESTS, replaced: LOG)
      %w[erx_blk_sd_card_tests erx_blk_sd_host_tests erx_blk_write_sd_tests erx_blk_sd_issue_tests
         erx_blk_sd_start_tests erx_blk_sd_events_tests erx_blk_sd_read_tests].each do |cases|
        output, status = eunit(work, cases)
        assert ErlangBuild.eunit_passed?(output, status), output
      end
    end
  end

  # The driver's start line (erx_blk_sd:card_line/2) at every capacity and cache state, at
  # high speed and at default speed for a reason, is the line the host reads
  # (Raspi4bShell::CARD_TEXT), each field read back as written, so a change to the line's
  # wording fails here. The host reads any reason, so the reasons here are samples.
  CARD_LINES = <<~'ERLANG'
    [io:put_chars([erx_blk_sd:card_line(#{addressing => A, sectors => 4194304, cache => C, timing => T}, 13000000), $\n])
     || A <- [byte, block], C <- [absent, off, flushed, on],
        T <- [high_speed, {default, host}, {default, restart},
              {default, {card, {switch_function, 0, 16#5B5}}},
              {default, {refused, #{current => 200, support => 16#8003, function => 0, version => 0,
                                    busy => 0}}}]],
    halt().
  ERLANG

  def test_the_start_line_is_the_line_the_host_reads
    Dir.mktmpdir('erx-blk-sd-line') do |work|
      ErlangBuild.compile(work, applications: APPLICATIONS, replaced: LOG)
      output, status = Open3.capture2e('gtimeout', '-k', '10', '120', ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                                       '-eval', CARD_LINES, chdir: work, stdin_data: '')
      assert status.success?, output
      records = output.lines.map { |line| "#1 1.000000 debug space 3: erx_blk: #{line}" }
      assert_equal 40, records.size, output
      assert_empty records.grep_v(Erx::Raspi4bShell::CARD_IDENTIFIED)
      fields = records.map { |record| Erx::Raspi4bShell::CARD_IDENTIFIED.match(record).named_captures }
      assert_equal [%w[high standard], %w[absent flushed off on],
                    ['default speed (card)', 'default speed (host)', 'default speed (refused)',
                     'default speed (restart)', 'high speed'],
                    %w[4194304], %w[13000000]],
                   %w[capacity cache timing sectors clock_hz].map { |name| fields.map { |found| found.fetch(name) }.uniq.sort }
    end
  end

  def test_each_seeded_fault_is_caught
    FAULTS.each do |fault|
      text = File.read(File.join(ROOT, fault.source))
      assert_equal 1, text.scan(fault.from).size, "#{fault.name}: its text must occur once in #{fault.source}"
      Dir.mktmpdir('erx-blk-sd-fault') do |work|
        ErlangBuild.compile(work, applications: APPLICATIONS, tests: TESTS,
                                  replaced: LOG.merge(fault.source => text.sub(fault.from, fault.to)))
        output, status = eunit(work, fault.cases)
        refute status.success?, "#{fault.name} passed #{fault.cases}:\n#{output}"
        assert_match(/Failed: [1-9]/, output, fault.name)
      end
    end
  end

  private

  def eunit(work, cases)
    ErlangBuild.capture_eunit('gtimeout', '-k', '10', '300', ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                              '-eval', ErlangBuild.eunit_eval(cases),
                              chdir: work, stdin_data: '')
  end
end

# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require 'tmpdir'
require_relative '../fixtures/erlang_build'

# Runs the EUnit cases of the SDIO host's pure parts (docs/design-wifi.md, "The SDIO host in
# the storage domain"): the card's bring-up and its parsers (test/erlang/erx_sdio_card_tests.erl,
# exhaustive over the machine) and erx_blk_write's SDIO table
# (test/erlang/erx_blk_write_sdio_tests.erl), compiled from source on stock's emulator, so they
# need no hosted build. Then each seeded fault is planted and must fail its cases.
class ErxSdioTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)
  APPLICATIONS = %w[erx erx_blk].freeze
  TESTS = %w[test/erlang/erx_sdio_card_tests.erl test/erlang/erx_blk_write_sdio_tests.erl
             test/erlang/stand_in/erx_device.erl test/erlang/stand_in/erx_irq_line.erl].freeze
  LOG = { 'erlang/apps/erx/src/erx_log.erl' => File.read(File.join(ROOT, 'test/fixtures/erx_log_standin.erl')) }.freeze
  CARD = 'erlang/apps/erx_blk/src/erx_sdio_card.erl'
  WRITE = 'erlang/apps/erx_blk/src/erx_blk_write.erl'
  HOST = 'erlang/apps/erx_blk/src/erx_blk_sd_host.erl'
  REGS = 'erlang/apps/erx_blk/src/erx_blk_sd_regs.erl'
  SDHCI = 'erlang/apps/erx_blk/src/erx_blk_sdhci.erl'

  # Each fault: the module, the text replaced, its replacement, and the cases that catch it.
  Fault = Data.define(:name, :source, :from, :to, :cases)
  FAULTS = [
    # CMD5 polled without a bound: a card that never reports ready would hold the host forever.
    Fault.new(name: 'CMD5 polled without a bound', source: CARD,
              from: '{ok, #{ready := false}} when Tries < ?READY_TRIES ->',
              to: '{ok, #{ready := false}} when Tries >= 0 ->',
              cases: 'erx_sdio_card_tests'),
    # The card's OCR passed whole: a card offering voltages below 3.2 V would be asked for them.
    Fault.new(name: 'CMD5 window not narrowed to 3.3 V', source: CARD,
              from: '{false, _, Window} -> ready(S#sdio{ocr = Window, functions = Functions})',
              to: '{false, _, _Window} -> ready(S#sdio{ocr = Ocr, functions = Functions})',
              cases: 'erx_sdio_card_tests'),
    # A combination card admitted.
    Fault.new(name: 'memory present admitted', source: CARD,
              from: '{true, _, _} -> fail(S, memory_present);', to: '',
              cases: 'erx_sdio_card_tests'),
    # The R5 error flags ignored: a card's refusal would read as a data byte.
    Fault.new(name: 'R5 flags ignored', source: CARD,
              from: 'case [Name || {Bit, Name} <- ?R5_FLAGS, W band Bit =/= 0] of',
              to: 'case [Name || {Bit, Name} <- ?R5_FLAGS, W band Bit =/= 0, false] of',
              cases: 'erx_sdio_card_tests'),
    # The bus width written without keeping the register's other bits.
    Fault.new(name: 'bus interface register overwritten', source: CARD,
              from: 'Written = (Bus band bnot ?BUS_WIDTH_MASK) bor bus_bits(Width) bor ?CD_DISABLE,',
              to: 'Written = bus_bits(Width) bor ?CD_DISABLE,',
              cases: 'erx_sdio_card_tests'),
    # CD Disable left as the card holds it: the first CMD53 would run with DAT3's pull-up on.
    Fault.new(name: 'CD Disable not set', source: CARD,
              from: 'bor bus_bits(Width) bor ?CD_DISABLE,', to: 'bor bus_bits(Width),',
              cases: 'erx_sdio_card_tests'),
    # A count of zero in block mode, the transfer only an abort ends.
    Fault.new(name: 'block mode admits 512 blocks', source: WRITE,
              from: '-define(SDIO_BLOCKS_MAX, 511).', to: '-define(SDIO_BLOCKS_MAX, 512).',
              cases: 'erx_blk_write_sdio_tests'),
    # CMD53 with Auto CMD12, which an I/O card does not take.
    Fault.new(name: 'CMD53 with Auto CMD12', source: WRITE,
              from: 'sd_build(Index, Arg, sd_response_class(Response), Blocks, no_stop)',
              to: 'sd_build(Index, Arg, sd_response_class(Response), Blocks, auto_cmd12)',
              cases: 'erx_blk_write_sdio_tests'),
    # The handle's kind taken from the caller instead of the record's role: a caller could
    # issue SD commands through an SDIO record's handle.
    Fault.new(name: 'the kind taken from the caller', source: REGS,
              from: '{ok, Kind} ?= kind_of(Record),',
              to: '{ok, Kind} ?= {ok, maps:get(kind, Record, sd)},',
              cases: 'erx_blk_write_sdio_tests'),
    # An SDIO plan issued on an SD record.
    Fault.new(name: 'SDIO plan on an SD record', source: WRITE,
              from: "        sdio -> issue(Regs, Command);\n        _Other -> {error, {sdio_refused, kind}}",
              to: "        _Any -> issue(Regs, Command)",
              cases: 'erx_blk_write_sdio_tests'),
    # An SD plan issued on an SDIO record.
    Fault.new(name: 'SD plan on an SDIO record', source: WRITE,
              from: "        sd -> issue(Regs, Command);\n        _Other -> {error, {sd_refused, kind}}",
              to: "        _Any -> issue(Regs, Command)",
              cases: 'erx_blk_write_sdio_tests'),
    # The table's CMD5 guard widened to the whole OCR and S18R: a caller could ask for 1.8 V.
    Fault.new(name: 'CMD5 guard admits S18R', source: WRITE,
              from: '-define(SDIO_OCR_3V3, 16#00300000).', to: '-define(SDIO_OCR_3V3, 16#01FFFFF0).',
              cases: 'erx_blk_write_sdio_tests'),
    # A block-mode CMD53's wait one buffer event short: the last block left unread.
    Fault.new(name: 'multi-block wait one block short', source: HOST,
              from: 'lists:duplicate(Count, buffer_read_ready) ++ [transfer_complete];',
              to: 'lists:duplicate(Count - 1, buffer_read_ready) ++ [transfer_complete];',
              cases: 'erx_blk_write_sdio_tests'),
    # A read block taken in whole words only, its last partial word not read: a block of 6
    # bytes would leave its last 2 in the data port, ahead of the next block's.
    Fault.new(name: 'read block without its partial word', source: SDHCI,
              from: '(Size + 3) div 4', to: 'Size div 4',
              cases: 'erx_blk_write_sdio_tests')
  ].freeze

  def test_sdio_cores_pass_under_eunit
    Dir.mktmpdir('erx-sdio-test') do |work|
      ErlangBuild.compile(work, applications: APPLICATIONS, tests: TESTS, replaced: LOG)
      %w[erx_sdio_card_tests erx_blk_write_sdio_tests].each do |cases|
        output, status = eunit(work, cases)
        assert ErlangBuild.eunit_passed?(output, status), output
      end
    end
  end

  def test_each_seeded_fault_is_caught
    FAULTS.each do |fault|
      text = File.read(File.join(ROOT, fault.source))
      assert_equal 1, text.scan(fault.from).size, "#{fault.name}: its text must occur once in #{fault.source}"
      Dir.mktmpdir('erx-sdio-fault') do |work|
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

# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require_relative '../../tools/lib/erx/native_syscall_fuzz'

# The campaign runner's reader of the stand-in root's lines (tools/lib/erx/native_syscall_fuzz.rb)
# and its judgement: a clean run, a neighbour that stopped answering, an operation no input
# reached, and lines out of the guest's grammar or order, each refused or judged by name.
class NativeSyscallFuzzTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)
  SEED = 0x5eed
  NAMES = Erx::NativeSyscallFuzz.surfaces(ROOT)
  OPS = { 'any' => 2, 'irq' => 5, 'semaphore' => 2, 'gate' => 2, 'empty' => 2, 'wait' => 4, 'self' => 11 }.freeze

  def round(number, neighbour: 'ok 0')
    "erx: sysfuzz: round #{number} next #{number * 100} tasks 4 faults 2 exits 0 stops 2 refused 0 neighbour #{neighbour}\r\n"
  end

  def serial(rounds: 2, zero: nil, neighbour: {}, tail: "erx: sysfuzz: verdict complete\r\nerx: sysfuzz: done\r\n")
    reach = OPS.flat_map do |surface, ops|
      (0...ops).map { |op| "erx: sysfuzz: reach #{surface} #{op} #{[surface, op] == zero ? 0 : op + 1}\r\n" }
    end
    ["boot lines\r\n", "erx: sysfuzz: seed #{format('%016x', SEED)} rounds #{rounds}\r\n",
     *(1..rounds).map { |number| round(number, neighbour: neighbour.fetch(number, 'ok 0')) },
     "#3 1.5 info space 7: a fuzz task's log record\r\n", *reach, tail].join
  end

  def judge(text, rounds: 2, ended: nil)
    Erx::NativeSyscallFuzz.judge(text, rounds: rounds, names: NAMES, seed: SEED, cell: 'hvf-1cpu', path: 'serial.log', ended: ended)
  end

  def test_surfaces_come_from_the_generator
    assert_equal OPS.keys, NAMES
  end

  def test_a_clean_run
    outcome = judge(serial)

    assert_predicate outcome, :clean?
    assert_equal [1, 2], outcome.report.rounds.map(&:number)
    assert_equal 28, outcome.report.reach.size
    assert(outcome.lines.any? { |line| line.start_with?('reach self') })
  end

  def test_a_neighbour_that_stopped_answering_is_a_finding_with_its_calls
    outcome = judge(serial(neighbour: { 2 => 'FAILED timeout' }))

    assert_equal ['round 2: the neighbour timeout; calls 100 to 200 of thread 0'], outcome.findings
    assert(outcome.lines.any? { |line| line.start_with?("FINDING hvf-1cpu seed #{SEED}: round 2") })
  end

  def test_an_operation_no_input_reached_fails_the_run
    outcome = judge(serial(zero: ['self', 4], tail: "erx: sysfuzz: verdict missing self 4\r\nerx: sysfuzz: done\r\n"))

    assert_empty outcome.findings
    assert_includes outcome.failures, 'no input reached self 4'
  end

  def test_a_missed_line_is_a_finding_and_the_short_run_a_failure
    outcome = judge(serial(rounds: 1, tail: ''), rounds: 3, ended: 'QEMU checkpoint timed out: sysfuzz-round-2')

    assert_includes outcome.findings, 'hang or end: QEMU checkpoint timed out: sysfuzz-round-2'
    assert_includes outcome.failures, '1 rounds, not 3'
    assert_includes outcome.failures, 'no done line'
  end

  def test_the_root_stopping_is_read
    outcome = judge("erx: sysfuzz: stopped: no program\r\n", ended: 'QEMU checkpoint timed out: sysfuzz-seed')

    assert_includes outcome.failures, 'the root stopped: no program'
    assert_empty outcome.findings
  end

  REFUSED = {
    'a round out of order' => ->(text) { text.sub('round 2 ', 'round 3 ') },
    'a count past 64 bits' => ->(text) { text.sub('reach irq 0 1', 'reach irq 0 18446744073709551616') },
    'an unknown surface' => ->(text) { text.sub('reach irq 0', 'reach irk 0') },
    'an operation past the table' => ->(text) { text.sub('reach irq 0', 'reach irq 64') },
    'an operation twice' => ->(text) { text.sub('reach irq 1', 'reach irq 0') },
    'a line after done' => ->(text) { "#{text}erx: sysfuzz: round 3 next 1 tasks 1 faults 0 exits 0 stops 1 refused 0 neighbour ok 0\r\n" },
    'a round after the reach lines' => ->(text) { text.sub('erx: sysfuzz: verdict', "#{'erx: sysfuzz: round 3 next 1 tasks 1 faults 0 exits 0 stops 1 refused 0 neighbour ok 0'}\r\nerx: sysfuzz: verdict") },
    'a line of no form' => ->(text) { text.sub('erx: sysfuzz: done', 'erx: sysfuzz: dune') },
    'a leading zero' => ->(text) { text.sub('tasks 4', 'tasks 04') },
    'no seed line first' => ->(text) { text.sub(/erx: sysfuzz: seed [^\n]*\n/n, '') }
  }.freeze

  def test_lines_out_of_the_grammar_are_refused
    REFUSED.each do |name, mutate|
      text = mutate.call(serial)
      refute_equal serial, text, "#{name}: the mutation changed nothing"
      error = assert_raises(Erx::NativeSyscallFuzz::ReportError, name) { Erx::NativeSyscallFuzz.parse(text, names: NAMES) }
      outcome = judge(text)
      assert_includes outcome.failures, "the guest's lines: #{error.message}", name
    end
  end

  def test_budget_buys_rounds_of_the_guest_s_length
    assert_equal 60, Erx::NativeSyscallFuzz.rounds_for(ROOT, seconds: 60)
    assert_raises(Erx::Error) { Erx::NativeSyscallFuzz.rounds_for(ROOT, seconds: 0) }
    assert_equal 'erx.arg=0000000000005eed erx.arg=60', Erx::NativeSyscallFuzz.command_line(SEED, 60)
  end
end

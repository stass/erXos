# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require_relative '../../tools/lib/erx/native_syscall_fuzz'

# The campaign runner's reader of the stand-in root's lines (tools/lib/erx/native_syscall_fuzz.rb)
# and its judgement: a clean run with each task's calls per thread, a neighbour that stopped
# answering, memory outside the domain that changed, a thread that made no call, an
# operation no input reached, and lines out of the guest's grammar or order, each refused
# or judged by name.
class NativeSyscallFuzzTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)
  SEED = 0x5eed
  THREADS = 2
  NAMES = Erx::NativeSyscallFuzz.surfaces(ROOT)
  OPS = { 'any' => 2, 'irq' => 5, 'semaphore' => 2, 'gate' => 2, 'empty' => 2, 'wait' => 4, 'self' => 11 }.freeze

  # Two tasks a round: thread 0 makes 10 calls in each, thread 1 7, or none when idle.
  def tasks(round, idle: false)
    [[round * 2 - 1, 'stop'], [round * 2, 'fault']].map do |number, ended|
      "erx: sysfuzz: task #{number} ended #{ended} calls #{(number - 1) * 10}+10 #{idle ? '0+0' : "#{(number - 1) * 7}+7"}\r\n"
    end
  end

  def round(number, neighbour: 'ok 0', memory: 'root ok neighbour ok')
    "erx: sysfuzz: round #{number} neighbour #{neighbour} memory #{memory}\r\n"
  end

  def serial(rounds: 2, zero: nil, neighbour: {}, memory: {}, idle: false,
             tail: "erx: sysfuzz: verdict complete\r\nerx: sysfuzz: done\r\n")
    reach = OPS.flat_map do |surface, ops|
      (0...ops).map { |op| "erx: sysfuzz: reach #{surface} #{op} #{[surface, op] == zero ? 0 : op + 1}\r\n" }
    end
    ["boot lines\r\n", "erx: sysfuzz: seed #{format('%016x', SEED)} rounds #{rounds} threads #{THREADS}\r\n",
     *(1..rounds).flat_map do |number|
       [*tasks(number, idle: idle), round(number, neighbour: neighbour.fetch(number, 'ok 0'),
                                             memory: memory.fetch(number, 'root ok neighbour ok'))]
     end,
     "#3 1.5 info space 7: a fuzz task's log record\r\n", *reach, tail].join
  end

  def judge(text, rounds: 2, threads: THREADS, ended: nil)
    Erx::NativeSyscallFuzz.judge(text, rounds: rounds, threads: threads, names: NAMES, seed: SEED, cell: 'hvf-1cpu',
                                       path: 'serial.log', ended: ended)
  end

  def test_surfaces_come_from_the_generator
    assert_equal OPS.keys, NAMES
  end

  def test_a_clean_run_names_each_tasks_calls
    outcome = judge(serial)

    assert_predicate outcome, :clean?
    assert_equal [1, 2], outcome.report.rounds.map(&:number)
    assert_equal [[3, :stop], [4, :fault]], outcome.report.rounds.last.tasks.map { |task| [task.number, task.ended] }
    assert_equal [[20, 10], [14, 7]], outcome.report.rounds.last.tasks.first.calls
    assert_equal 28, outcome.report.reach.size
    assert(outcome.lines.any? { |line| line.start_with?('reach self') })
  end

  def test_a_neighbour_that_stopped_answering_is_a_finding_with_its_tasks
    outcome = judge(serial(neighbour: { 2 => 'FAILED timeout' }, memory: { 2 => 'root ok neighbour unknown' }))

    assert_equal ['round 2: the neighbour timeout; tasks 3 to 4'], outcome.findings
    assert(outcome.lines.any? { |line| line.start_with?("FINDING hvf-1cpu seed #{SEED}: round 2") })
  end

  def test_memory_outside_the_domain_that_changed_is_a_finding_with_its_tasks
    outcome = judge(serial(memory: { 1 => 'root CHANGED neighbour ok', 2 => 'root ok neighbour CHANGED' }))

    assert_equal ['round 1: memory outside the domain changed in the root; tasks 1 to 2',
                  'round 2: memory outside the domain changed in the neighbour; tasks 3 to 4'], outcome.findings
  end

  def test_a_thread_that_made_no_call_fails_the_run
    outcome = judge(serial(idle: true))

    assert_empty outcome.findings
    assert_equal ['thread 1 made no call'], outcome.failures
  end

  def test_the_threads_asked_are_the_threads_run
    assert_includes judge(serial, threads: 4).failures, 'the seed line says 2 threads, not 4'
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

  ROUND_3 = "erx: sysfuzz: round 3 neighbour ok 0 memory root ok neighbour ok\r\n"
  REFUSED = {
    'a round out of order' => ->(text) { text.sub('round 2 ', 'round 3 ') },
    'a task out of order' => ->(text) { text.sub('task 2 ', 'task 3 ') },
    'a task with a thread too few' => ->(text) { text.sub('calls 10+10 7+7', 'calls 10+10') },
    'a task with a thread too many' => ->(text) { text.sub('calls 10+10 7+7', 'calls 10+10 7+7 0+0') },
    'a gap in a thread\'s calls' => ->(text) { text.sub('calls 10+10 7+7', 'calls 11+10 7+7') },
    'a refused task with calls' => ->(text) { text.sub('task 2 ended fault', 'task 2 ended refused') },
    'an answering neighbour of unknown memory' => ->(text) { text.sub('round 1 neighbour ok 0 memory root ok neighbour ok', 'round 1 neighbour ok 0 memory root ok neighbour unknown') },
    'a task of no ending' => ->(text) { text.sub('ended fault', 'ended crash') },
    'a task after the reach lines' => ->(text) { text.sub('erx: sysfuzz: verdict', "erx: sysfuzz: task 5 ended stop calls 1+1 1+1\r\nerx: sysfuzz: verdict") },
    'threads past two digits' => ->(text) { text.sub('threads 2', 'threads 100') },
    'no threads' => ->(text) { text.sub('threads 2', 'threads 0') },
    'a round of no memory' => ->(text) { text.sub(' memory root ok neighbour ok', '') },
    'a count past 64 bits' => ->(text) { text.sub('reach irq 0 1', 'reach irq 0 18446744073709551616') },
    'a call past 64 bits' => ->(text) { text.sub('calls 0+10', 'calls 18446744073709551616+10') },
    'an unknown surface' => ->(text) { text.sub('reach irq 0', 'reach irk 0') },
    'an operation past the table' => ->(text) { text.sub('reach irq 0', 'reach irq 64') },
    'an operation twice' => ->(text) { text.sub('reach irq 1', 'reach irq 0') },
    'a line after done' => ->(text) { "#{text}#{ROUND_3}" },
    'a round after the reach lines' => ->(text) { text.sub('erx: sysfuzz: verdict', "#{ROUND_3}erx: sysfuzz: verdict") },
    'a line of no form' => ->(text) { text.sub('erx: sysfuzz: done', 'erx: sysfuzz: dune') },
    'a leading zero' => ->(text) { text.sub('task 4', 'task 04') },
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
    assert_equal 'erx.arg=0000000000005eed erx.arg=60 erx.arg=4', Erx::NativeSyscallFuzz.command_line(SEED, 60, 4)
  end
end

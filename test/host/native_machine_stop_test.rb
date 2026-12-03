# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require 'tmpdir'
require_relative '../../tools/lib/erx/native_machine_stop'
require_relative '../../tools/fuzz/debug_record'

# The native_machine_stop judge's hold on the record's trace tail (docs/design-debugger.md,
# "The record's trace tail"): each written ring gives the newest of its records up to an
# equal share, so a CPU's count follows from what its ring held, not from a fixed number.
# Each seeded tail below is what a broken writer gives, and the judge must name its CPU.
class NativeMachineStopTest < Minitest::Test
  M = Erx::NativeMachineStop
  STOPPED = %w[stopped stopped leader stopped].freeze
  UPTIME = 3_000_000_000

  # A record holding, for each CPU, the ring indices given, oldest first.
  def record(indices, time_ns: 1000)
    trace = indices.flat_map do |cpu, list|
      list.map { |index| { 'cpu' => cpu, 'seq' => 2 * index + 2, 'time_ns' => time_ns } }
    end
    { 'trace' => trace, 'uptime_ns' => UPTIME }
  end

  def test_short_and_empty_rings_give_what_they_held
    assert_empty M.trace_problems(record({ 0 => [0, 1] }), STOPPED)
    assert_empty M.trace_problems(record({ 0 => [0, 1, 2], 2 => (40..55).to_a }), STOPPED)
  end

  def test_four_full_rings_give_a_share_of_eight_each
    assert_empty M.trace_problems(record((0..3).to_h { |cpu| [cpu, (100..107).to_a] }), STOPPED)
  end

  def test_a_cpu_that_did_not_answer_may_have_lost_records
    states = %w[stopped stopped leader unanswered]
    assert_empty M.trace_problems(record({ 0 => (10..25).to_a, 3 => [12, 14] }), states)
  end

  # name => [the tail a broken writer gives, the CPU the judge must name]
  SEEDS = {
    'a share one short of a full ring' => [{ 0 => (101..107).to_a, **(1..3).to_h { |cpu| [cpu, (100..107).to_a] } }, 0],
    'a record skipped from a quiet ring' => [{ 0 => [0, 1, 3] }, 0],
    'more than a share' => [{ 0 => (0..8).to_a, 1 => (0..23).to_a }, 1]
  }.freeze

  SEEDS.each do |name, (indices, cpu)|
    define_method("test_seed_#{name.tr(' ', '_')}") do
      problems = M.trace_problems(record(indices), STOPPED)
      assert(problems.any? { |line| line.start_with?("trace of cpu #{cpu} ") }, "#{name}: #{problems}")
    end
  end

  def test_a_tail_the_writer_skipped_is_named
    assert_equal ['trace empty'], M.trace_problems(record({}), STOPPED)
  end

  # The judge's hold on a waiting CPU's lock (docs/design-debugger.md, "The record's CPU
  # entries"): its aux is the address of the lock the variant names, from llvm-nm's
  # listing, in which a file-static C++ variable carries the _ZL mangling.
  LISTING = "ffff00008004a0a8 0000000000000008 d _ZL30__libc_backend_printf_spinlock\n" \
            "ffff000080052000 0000000000000008 B erx_test_stop_spin_lock\nffff000080000000 0000000000000008 d _ZL3abcd\n" \
            "0000000000001000 0000000000000000 T main\n"
  SPIN = M::VARIANTS.find { |variant| variant.name == 'spin-held' }
  SPIN_STATES = %w[stopped waiting leader unanswered].freeze
  STOPPED_RUN = M::VARIANTS.first
  # Rcu::_rcu, the global RCU state, 0x28 bytes, whose lock is at 0x11 in it.
  RCU_LISTING = "ffff00008004a0b0 0000000000000028 D _ZN3Rcu4_rcuE\n#{LISTING}"

  def entries(aux)
    { 'cpus' => [0, aux, 0, 0].each_with_index.map { |word, cpu| { 'cpu' => cpu, 'aux' => word } } }
  end

  def test_the_listing_gives_each_symbol_by_its_c_name
    symbols = M.kernel_symbols(LISTING)
    assert_equal 0xffff00008004a0a8...0xffff00008004a0b0, symbols.fetch(M::PRINTF_LOCK)
    assert_equal 0xffff000080052000...0xffff000080052008, symbols.fetch('erx_test_stop_spin_lock')
    assert_equal 0xffff000080000000...0xffff000080000008, symbols.fetch('_ZL3abcd')
    assert_equal 0x1000...0x1000, symbols.fetch('main')
  end

  def test_a_waiting_cpu_on_the_variants_lock_passes
    assert_empty M.lock_problems(entries(0xffff000080052000), SPIN_STATES, SPIN, M.kernel_symbols(LISTING))
    assert_empty M.lock_problems(entries(0), STOPPED, STOPPED_RUN, {})
  end

  # The stopped run: a CPU the request wakes from tickless idle takes RCU's lock with
  # interrupts masked before the request's handler runs, so where two wake at once the
  # one that waits answers `waiting` on that lock, inside Rcu::_rcu (its Spin_lock member).
  def test_a_cpu_the_request_woke_may_answer_from_rcus_lock
    states = %w[stopped waiting leader waiting]
    assert_empty M.state_problems(states, STOPPED_RUN)
    assert_empty M.lock_problems({ 'cpus' => [0, 0xffff00008004a0c1, 0, 0xffff00008004a0b0].map { |aux| { 'aux' => aux } } },
                                 states, STOPPED_RUN, M.kernel_symbols(RCU_LISTING))
  end

  # Seeds: in the stopped run a CPU that did not answer, one waiting on another lock, and
  # one waiting just past RCU's state; a leader where another CPU should be.
  def test_the_stopped_run_refuses_an_unanswered_cpu_or_another_lock
    assert_equal ['cpu 1 unanswered'], M.state_problems(%w[stopped unanswered leader stopped], STOPPED_RUN)
    assert_equal ['cpu 3 leader'], M.state_problems(%w[stopped stopped leader leader], STOPPED_RUN)
    assert_equal ['no cpu stopped'], M.state_problems(%w[waiting waiting leader waiting], STOPPED_RUN)
    states = %w[stopped waiting leader stopped]
    [0, 0xffff00008004a0a8, 0xffff00008004a0d8].each do |aux|
      assert_equal [format('cpu 1 lock 0x%x, not in _ZN3Rcu4_rcuE at 0xffff00008004a0b0', aux)],
                   M.lock_problems(entries(aux), states, STOPPED_RUN, M.kernel_symbols(RCU_LISTING))
    end
  end

  # Seeds: the lock's address not recorded, another lock's, and a kernel without the symbol.
  def test_a_waiting_cpu_on_another_address_is_named
    symbols = M.kernel_symbols(LISTING)
    [0, 0xffff00008004a0a8].each do |aux|
      assert_equal [format('cpu 1 lock 0x%x, not in erx_test_stop_spin_lock at 0xffff000080052000', aux)],
                   M.lock_problems(entries(aux), SPIN_STATES, SPIN, symbols)
    end
    assert_equal ['no single symbol erx_test_stop_spin_lock'], M.lock_problems(entries(0), SPIN_STATES, SPIN, {})
    twice = M.kernel_symbols("ffff000080060000 0000000000000008 b _ZL23erx_test_stop_spin_lock\n#{LISTING}")
    assert_equal ['no single symbol erx_test_stop_spin_lock'], M.lock_problems(entries(0xffff000080052000), SPIN_STATES, SPIN, twice)
  end

  # The slot's thread (docs/design-debugger.md, "Stop slots"): each test kernel prints
  # every published slot's thread after the frame, and each must name the thread the
  # CPU ran, taken before its move to a panic stack, which names no thread.
  PANIC_LISTING = "ffff000080100000 0000000000008000 b _ZL16erx_panic_stacks\n#{LISTING}".freeze
  THREAD_LINES = "erx: machine stop slot: cpu 0 thread 0xffff00004a3b2000\r\n" \
                 "erx: machine stop slot: cpu 2 thread 0xffff00004a3b8000\r\n"

  def test_each_slot_names_a_thread_off_the_panic_stacks
    assert_empty M.thread_problems(THREAD_LINES, M.kernel_symbols(PANIC_LISTING))
  end

  # Seeds: the thread taken on the panic stack; no slot line; no thread; no symbol.
  def test_a_slot_on_a_panic_stack_or_without_a_thread_is_named
    symbols = M.kernel_symbols(PANIC_LISTING)
    on_stack = "#{THREAD_LINES}erx: machine stop slot: cpu 3 thread 0xffff000080104000\r\n"
    assert_equal ['cpu 3 thread 0xffff000080104000 on a panic stack'], M.thread_problems(on_stack, symbols)
    assert_equal ['no slot thread printed'], M.thread_problems("boot\r\n", symbols)
    assert_equal ['cpu 1 thread 0x0 names no thread'],
                 M.thread_problems("erx: machine stop slot: cpu 1 thread 0x0000000000000000\r\n", symbols)
    assert_equal ['no single symbol erx_panic_stacks'], M.thread_problems(THREAD_LINES, {})
  end

  # The leader's frames (docs/design-debugger.md, "A thread's registers"): the walk
  # reaches its thread's first record, which the start zeroed, before the record's limit.
  def frames(list) = { 'nframes' => list.size, 'frames' => list + ([0] * (64 - list.size)) }

  def test_the_leaders_frames_end_at_its_threads_start
    assert_empty M.frame_problems(frames([0xffff000080011490, 0xffff000080012000, 0]))
  end

  # Seeds: the start's zeroing removed, so the chain ends in the code that started the
  # thread; a chain that never ends fills the record; no frame at all.
  def test_a_chain_that_does_not_end_at_zero_is_named
    assert_equal ['leader frames end at 0xffff000080001234, not zero'],
                 M.frame_problems(frames([0xffff000080011490, 0xffff000080001234]))
    assert_equal ['leader frames fill the record'], M.frame_problems(frames([0xffff000080011490] * 64))
    assert_equal ['leader frames end at none, not zero'], M.frame_problems(frames([]))
  end

  def test_a_record_newer_than_the_stop_is_named
    assert_includes M.trace_problems(record({ 0 => [0] }, time_ns: UPTIME + 1), STOPPED), '1 trace records newer than the stop'
  end

  # The nested run (docs/design-debugger.md, "Failure handling"): the seed, then the
  # nested stop's one line directly before the reset's, and no crash frame.
  NESTED = M::VARIANTS.find(&:nested)
  NESTED_SERIAL = "boot\r\nerx: machine stop seed\r\nerx: nested stop\r\nerx: end reset\r\n"

  def test_the_nested_run_passes_on_its_line_and_the_reset
    assert_nil M.judge(NESTED_SERIAL, variant: NESTED)
  end

  # Seeds: a claim that ignores the depth ends silently, with neither line; a line
  # between the nested stop's and the reset's; a crash frame printed before them.
  def test_the_nested_run_refuses_a_silent_end_or_a_frame
    silent = "boot\r\nerx: machine stop seed\r\n"
    between = "boot\r\nerx: machine stop seed\r\nerx: nested stop\r\nerx: kernel stop: cpu 2 leader\r\nerx: end reset\r\n"
    bytes = Erx::DebugRecordFuzz.stop_record(cpus: [{ 'state' => 'leader' }], trace: [], text: '')
    framed = "boot\r\nerx: machine stop seed\r\n#{Erx::CrashFrameFuzz.frame_of(bytes)}erx: nested stop\r\nerx: end reset\r\n"
    { silent => /no nested stop and reset at the end\z/, between => /no nested stop and reset at the end\z/,
      framed => /: a crash frame\z/ }.each do |serial, problem|
      assert_match problem, assert_raises(Erx::Error) { M.judge(serial, variant: NESTED) }.message
    end
  end

  # tools/erx debug FRAME trace prints every record of the tail; a record the
  # print left out, seeded here as one the file does not hold, is named.
  def test_the_debug_tool_prints_the_tail
    tail = [{ 'cpu' => 0, 'index' => 4, 'time_ns' => 10 }, { 'cpu' => 2, 'index' => 9, 'time_ns' => 20 }]
    bytes = Erx::DebugRecordFuzz.stop_record(cpus: [{ 'state' => 'leader' }], trace: tail, text: '')
    Dir.mktmpdir('machine-stop-test') do |directory|
      path = File.join(directory, 'serial.log')
      File.binwrite(path, "boot\n#{Erx::CrashFrameFuzz.frame_of(bytes)}")
      record = Erx::CrashFrame.read(File.binread(path)).record
      assert_nil M.trace_printed(path, record)
      extra = record.merge('trace' => [*record.fetch('trace'), { 'cpu' => 3, 'seq' => 2, 'time_ns' => 30 }])
      error = assert_raises(Erx::Error) { M.trace_printed(path, extra) }
      assert_match(/left out 1 tail records/, error.message)
    end
  end
end

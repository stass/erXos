# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'fileutils'
require 'minitest/autorun'
require 'tmpdir'
require_relative '../../tools/lib/erx/bench_session'
require_relative '../../tools/lib/erx/bench_suite'
require_relative '../../tools/lib/erx/runner'
require_relative '../../tools/lib/erx/sel4_bench'
require_relative '../../tools/lib/erx/sel4_fetch'

# seL4 Microkit's guest (docs/design-bench.md, "seL4 Microkit's guest"): the client's
# lines become one mean cell in cycles per nullcall cell it can run, and the cells it
# cannot run are unsupported with their reason. Every line here is written by erXos in the
# client's format, never captured output.
class Sel4BenchTest < Minitest::Test
  Sel4Bench = Erx::Sel4Bench
  Suite = Erx::BenchSuite

  YIELD = 'sel4bench: yield 10000 calls 1234567 cycles'
  PPCALL = "sel4bench: ppcall 10000 calls 9000001 cycles\r"

  def asked = Erx::BenchSession.cells(Suite.benchmark('nullcall'), 'native', Sel4Bench::SYSTEM)

  def by_key(lines)
    Sel4Bench.import(lines, benchmark: 'nullcall', cells: asked).fetch(:cells)
             .to_h { |cell| [[cell.operation, cell.conditions.placement], cell] }
  end

  def test_the_session_asks_every_nullcall_cell
    assert_equal 5, asked.size
  end

  def test_each_row_is_a_mean_over_its_calls_in_cycles
    cells = by_key(['seL4 loader output', YIELD, PPCALL, 'sel4bench: done'])
    kernel = cells.fetch(%w[kernel same-cpu])
    assert_equal ['measured', 'mean', 'cycles'], [kernel.status, kernel.form, kernel.conditions.clock]
    assert_equal({ 'count' => 10_000, 'total' => 1_234_567, 'mean' => 123 }, kernel.detail)
    assert_equal({ 'count' => 10_000, 'total' => 9_000_001, 'mean' => 900 }, cells.fetch(%w[root-cross-space service-cpu]).detail)
  end

  def test_what_the_guest_cannot_run_is_unsupported_with_its_reason
    cells = by_key([YIELD, PPCALL])
    %w[service-cpu other-cpu].each do |placement|
      assert_equal ['unsupported', Sel4Bench::SAME_SPACE], cells.fetch(['root-same-space', placement]).then { |c| [c.status, c.reason] }
    end
    assert_equal ['unsupported', Sel4Bench::ONE_CPU], cells.fetch(%w[root-cross-space other-cpu]).then { |c| [c.status, c.reason] }
  end

  def test_a_missing_row_is_not_run_and_a_wrong_one_rejected
    cells = by_key([YIELD.sub('10000 calls', '9999 calls')])
    assert_equal 'rejected', cells.fetch(%w[kernel same-cpu]).status
    assert_equal 'not_run', cells.fetch(%w[root-cross-space service-cpu]).status
    assert_equal 'rejected', by_key([YIELD.sub('1234567', '0')]).fetch(%w[kernel same-cpu]).status
    assert_equal 'rejected', by_key([YIELD, YIELD]).fetch(%w[kernel same-cpu]).status
  end

  def test_an_unreadable_line_rejects_the_rows_and_is_refused_escaped
    result = Sel4Bench.import([YIELD, PPCALL, "sel4bench: yield \e]0;x\a"], benchmark: 'nullcall', cells: asked)
    assert_equal %w[rejected rejected], result.fetch(:cells).select { |cell| cell.conditions.placement != 'other-cpu' && cell.operation != 'root-same-space' }.map(&:status)
    refused = result.fetch(:refused)
    assert_equal 1, refused.size
    refute_match(/[\x00-\x1f]/, refused.first)
  end

  def test_the_lock_pins_the_sdk_alone
    Dir.mktmpdir('erx-sel4-fetch-') do |directory|
      root = File.join(directory, 'tree')
      FileUtils.mkdir_p(File.join(root, 'bench/sel4'))
      runner = Erx::Runner.new(owner_root: directory, log_dir: File.join(directory, 'logs'))
      lock = File.join(__dir__, '../../bench/sel4/deps.lock')
      FileUtils.cp(lock, File.join(root, 'bench/sel4/deps.lock'))
      assert_equal [Erx::Sel4Fetch::SDK], Erx::Sel4Fetch.lock(root: root, runner: runner).sources.map { |source| source.fetch('id') }

      text = File.read(lock).sub('"id": "microkit-sdk"', '"id": "other-sdk"')
      File.write(File.join(root, 'bench/sel4/deps.lock'), text)
      error = assert_raises(Erx::Error) { Erx::Sel4Fetch.lock(root: root, runner: runner) }
      assert_match(/pins microkit-sdk \(tar\) alone/, error.message)
    end
  end
end

# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'json'
require 'minitest/autorun'
require_relative '../../tools/lib/erx/bench_measurement'
require_relative '../../tools/lib/erx/peer_bench'

# A rate cell (docs/design-bench.md, "The construction: a rate cell", "Their tests"): its WINDOW lines, one
# per window and copy, give a measured cell whose score is every copy's passes over the
# windows' length; a copy's lines dropped reject the cell; a copy that completed no pass
# makes it partial, and a copy the program saw start late keeps the partial status the
# program gave. A cell the program reports unsupported, or does not report at all, is in
# the boot's answer with that status, never left out.
class BenchRateTest < Minitest::Test
  Measurement = Erx::BenchMeasurement
  HZ = 24_000_000
  ASKED = Erx::PeerBench.asked('rate', cpus: 4, clock: 'counter')

  def parameters(copies) = { 'copies' => copies, 'buffer' => 4096, 'blocks' => 8000, 'window-ms' => 1000 }

  def bench_line(copies: 4, operation: 'copy-blocks', params: parameters(copies), **overrides)
    fields = { 'benchmark' => 'rate', 'operation' => operation,
               'conditions' => { 'load' => 'idle', 'placement' => 'unbound', 'parameters' => params,
                                 'clock' => 'counter', 'batch' => 1 },
               'frequency_hz' => HZ, 'status' => 'measured', 'samples' => 3,
               'counts' => { 'lost' => 0, 'early' => 0, 'missed' => 0 } }
    Measurement.sealed("BENCH #{JSON.generate(fields.merge(overrides.transform_keys(&:to_s)))}")
  end

  # Copy c's passes in window w, by the passes function.
  def window_lines(copies: 4, passes: ->(window, copy) { 100 + (10 * window) + copy })
    (0...3).flat_map do |window|
      (0...copies).map do |copy|
        Measurement.sealed("WINDOW #{JSON.generate('window' => window, 'worker' => copy, 'iterations' => passes.call(window, copy))}")
      end
    end
  end

  def cell(lines, **overrides) = Measurement.cell(bench_line(**overrides), ASKED, windows: lines)

  def test_an_n_copy_cells_lines_give_its_score
    measured = cell(window_lines)
    assert_equal 'measured', measured.status
    summary = measured.summary
    # Window w sums 4 x (100 + 10w) + 6 passes: 406, 446 and 486, 1,338 over three 1 s windows.
    assert_equal 1338, summary.fetch('passes')
    assert_in_delta 446.0, summary.fetch('score').fetch('value'), 1e-9
    assert_equal [406.0, 486.0], summary.values_at('lowest', 'highest')
    assert_in_delta 1.0, summary.fetch('shares').sum, 1e-5
    assert_equal 4, summary.fetch('shares').size
  end

  def test_the_score_divides_by_the_windows_never_the_warm_up
    assert_equal 1278r / 3, Erx::BenchRecord.rate_score(1278, windows: 3, window_ms: 1000)
    assert_equal 1278r / 6, Erx::BenchRecord.rate_score(1278, windows: 3, window_ms: 2000)
  end

  def test_a_copys_lines_dropped_reject_the_cell
    lines = window_lines.reject { |text| text.include?('"worker":2') }
    error = assert_raises(Erx::Error) { cell(lines) }
    assert_equal 'WINDOW line for window 0, worker 2 is misplaced', error.message
    error = assert_raises(Erx::Error) { cell(window_lines.take(11)) }
    assert_equal 'WINDOW line for window 2, worker 3 is missing', error.message
  end

  def test_a_sustained_windows_counts_are_not_a_rate_cells
    sustained = window_lines.map do |text|
      Measurement.sealed(Measurement.unsealed(text, 'WINDOW').sub('}', ',"longest":1,"lost":0,"waited":0}'))
    end
    error = assert_raises(Erx::Error) { cell(sustained) }
    assert_equal "WINDOW line for window 0, worker 0 does not hold a rate cell's counts", error.message
  end

  def test_a_copy_that_completed_no_pass_makes_the_cell_partial
    idle = cell(window_lines(passes: ->(window, copy) { copy == 3 ? 0 : 50 + window }))
    assert_equal %w[partial], [idle.status]
    assert_equal 'copy 3 completed no pass', idle.reason
    assert idle.summary.fetch('partial')
  end

  def test_a_late_start_the_program_reports_stays_partial
    late = cell(window_lines, status: 'partial', reason: 'copy 2 began 40 ms into window 0')
    assert_equal ['partial', 'copy 2 began 40 ms into window 0'], [late.status, late.reason]
  end

  # Each status a rate cell can be reported with is kept as reported, an unsupported or
  # failed one with its reason and no windows.
  def test_each_reported_status_is_kept
    %w[unsupported failed].each do |status|
      kept = cell([], copies: 1, status: status, reason: 'posix_spawn answered ENOSYS', samples: 0)
      assert_equal [status, 'posix_spawn answered ENOSYS'], [kept.status, kept.reason]
      assert_equal 0, kept.summary.fetch('samples', 0)
    end
  end

  # The boot's answer holds every declared cell: the one reported as it was, and every
  # cell the program never printed as not reported, never omitted.
  def test_a_cell_never_reported_is_in_the_answer
    clock = { 'clock' => 'counter', 'frequency_hz' => HZ, 'increment' => 1, 'read_cost' => 20, 'wait_rounding' => 0,
              'cycles_per_tick' => 'unknown', 'pairs' => [], 'arguments' => ASKED.arguments }
    lines = [*window_lines(copies: 1), bench_line(copies: 1), Measurement.sealed("CLOCK #{JSON.generate(clock)}")]
    answer = Measurement.boot(lines, ASKED)
    assert_equal 16, answer.fetch(:cells).size
    assert_equal({ ['measured', nil] => 1, ['not_run', 'the guest printed no line for it'] => 15 },
                 answer.fetch(:cells).map { |kept| [kept.status, kept.reason] }.tally)
  end
end

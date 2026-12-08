# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require 'fileutils'
require 'tmpdir'
require_relative '../../tools/lib/erx/bench_side_by_side'

# The side-by-side tables of a comparison session (docs/design-bench.md, "A comparison
# session", "Verification"): a row per erXos cell, a column per system, nanoseconds only
# from a run's own frequency, cycles left as cycles, and a ratio only between two cells
# of clocks with a frequency.
class BenchSideBySideTest < Minitest::Test
  Record = Erx::BenchRecord
  Suite = Erx::BenchSuite
  Tables = Erx::BenchSideBySide

  # One cell erXos, L4Re and Linux all run on one CPU, and one across CPUs only Linux runs.
  BENCHMARK = Suite::Benchmark.new(
    name: 'probe',
    operations: {
      'same' => Suite::Operation.new(name: 'same', profile: 'fast', result: 'ok',
                                     counterparts: { 'l4re' => 'ipcbench: two threads of one task',
                                                     'linux' => 'a pipe round trip between two threads' }),
      'cross' => Suite::Operation.new(name: 'cross', profile: 'fast', result: 'ok',
                                      counterparts: { 'linux' => 'a condition wait woken from another CPU' })
    },
    landing: { 'native' => [Suite::LandingCell.new(operation: 'same', load: 'idle', placement: 'same-cpu', parameters: {}),
                            Suite::LandingCell.new(operation: 'cross', load: 'idle', placement: 'cross-cpu', parameters: {})] }
  )
  PROFILE = Record::Profile.new(name: 'fast', warmup: 0, samples: 20, runs: 1)
  # erXos's boot measured cycles per tick, which describes only that boot.
  ERXOS_CLOCK = { 'clock' => 'counter', 'frequency_hz' => 24_000_000, 'cycles_per_tick' => 100 }.freeze
  LINUX_CLOCK = { 'clock' => 'monotonic', 'frequency_hz' => 1_000_000_000, 'cycles_per_tick' => 'unknown' }.freeze

  def conditions(operation, clock) =
    Record::Conditions.new(load: 'idle', placement: operation == 'same' ? 'same-cpu' : 'cross-cpu', parameters: {},
                           clock: clock, batch: 1)

  def histogram(operation, clock, median)
    Record::Cell.new(benchmark: 'probe', operation: operation, conditions: conditions(operation, clock), profile: PROFILE,
                     status: 'measured', reason: nil, counts: { 'lost' => 0, 'early' => 0, 'missed' => 0 },
                     detail: { 'histogram' => [[median, median, 20]], 'min' => median, 'max' => median })
  end

  def unsupported(operation)
    Record::Cell.new(benchmark: 'probe', operation: operation, conditions: conditions(operation, 'counter'),
                     profile: PROFILE, status: 'unsupported', reason: 'the machine has one CPU',
                     counts: { 'lost' => 0, 'early' => 0, 'missed' => 0 }, detail: {})
  end

  def mean(operation, total: 4_213_000, printed: 421.3)
    Record::Cell.new(benchmark: 'probe', operation: operation, form: 'mean', conditions: conditions(operation, 'cycles'),
                     profile: nil, status: 'measured', reason: nil, counts: nil,
                     detail: { 'count' => 10_000, 'total' => total, 'mean' => printed })
  end

  def boot(system, cpus, cells, clock:, round: 0, kind: 'qemu-hvf', details: { 'pinned' => true })
    record = Record::Record.new(
      environment: Record::Environment.new(kind: kind, model: 'Mac16,10', cpus: cpus, system: system, details: details),
      subject: Record::Subject.new(revision: 'a' * 40, dirty: false, details: {}),
      run: Record::Run.new(date: Time.utc(2026, 11, 24), started_by: 'manual', load: [0.5, 0.5], host_cpus: 12,
                           reused_from: nil, details: {}),
      boots: [Record::Boot.new(position: 1, clock: clock, cells: cells, details: {})]
    )
    Tables::Run.new(round: round, record: record)
  end

  # 24 ticks of erXos's 24 MHz counter are 1,000 ns; Linux's monotonic ticks are ns.
  def runs
    [boot('erxos', 1, [histogram('same', 'counter', 24), unsupported('cross')], clock: ERXOS_CLOCK),
     boot('erxos', 4, [histogram('same', 'counter', 30), histogram('cross', 'counter', 48)], clock: ERXOS_CLOCK),
     boot('l4re', 1, [mean('same')], clock: nil),
     boot('linux', 1, [histogram('same', 'monotonic', 1500)], clock: LINUX_CLOCK),
     boot('linux', 4, [histogram('cross', 'monotonic', 3000)], clock: LINUX_CLOCK),
     boot('linux', 1, [histogram('same', 'monotonic', 2000)], clock: LINUX_CLOCK, round: 1)]
  end

  # The tables of runs, the same-CPU cells of every boot read at fewest CPUs, as a
  # session's plan gives them.
  def sides(benchmark, runs, systems:, fewest: 1)
    Tables.session_tables(benchmark, runs, systems: systems, same_cpu: benchmark.landing.keys.to_h { |boot| [boot, fewest] })
  end

  def table = sides(BENCHMARK, runs, systems: %w[erxos l4re linux]).first
  def column(row, system) = row.columns.find { |entry| entry.system == system }
  def ns(amount) = Tables::Quantity.new(amount: amount, unit: 'ns')

  # The design's "a system's environment" case: an erXos and a Linux record of one model
  # and CPU count are two environments, and the table sets them beside each other.
  def test_the_table_sets_two_systems_beside_each_other
    same, cross = table.rows
    assert_equal ['kernel', 1, 4], [table.layer, same.cpus, cross.cpus]
    erxos, linux = column(same, 'erxos'), column(same, 'linux')
    assert_equal [ns(1000)], erxos.entries.map { |entry| entry.values.fetch('p50') }
    assert_equal [ns(1500), ns(2000)], linux.entries.map { |entry| entry.values.fetch('p50') }
    assert_equal 'a pipe round trip between two threads', linux.counterpart
    # A ratio pairs a run with erXos's run of the same round; round two has none.
    assert_equal [3 / 2r, nil], linux.entries.map(&:ratio)
  end

  # The board table of recorded runs (docs/design-bench.md, "The board's table"): each
  # system's newest run that holds a cell of the benchmark, a newer run of another
  # benchmark and a directory without a manifest passed over, and a system with no run
  # left without one, so its column says so rather than showing an older number.
  def test_the_newest_run_of_each_system_is_the_one_the_board_table_reads
    Dir.mktmpdir do |history|
      board = lambda do |system, cells|
        boot(system, system == 'erxos' ? 4 : 1, cells, clock: (ERXOS_CLOCK if system == 'erxos'), kind: 'pi4', details: {})
      end
      wake = histogram('same', 'counter', 96).with(benchmark: 'wake')
      made = {
        'pi4-4gb-erxos/20261201T000000Z-old' => board.call('erxos', [histogram('same', 'counter', 24)]),
        'pi4-4gb-erxos/20261202T000000Z-new' => board.call('erxos', [histogram('same', 'counter', 48)]),
        'pi4-4gb-erxos/20261203T000000Z-other' => board.call('erxos', [wake]),
        'pi4-4gb-l4re/20261201T000000Z-only' => board.call('l4re', [mean('same')]).then do |run|
          run.with(record: run.record.with(boots: [1, 2].map { |position| run.record.boot.with(position: position) }))
        end
      }
      made.each_key do |run|
        FileUtils.mkdir_p(File.join(history, 'bench', run))
        File.write(File.join(history, 'bench', run, Record::MANIFEST), '{}')
      end
      FileUtils.mkdir_p(File.join(history, 'bench', 'pi4-4gb-erxos', '20261204T000000Z-scratch'))
      read = ->(run) { made.fetch(run.delete_prefix(File.join(history, 'bench', ''))).record }
      runs = Tables.newest_runs('probe', history: history, environments: %w[pi4-4gb-erxos pi4-4gb-l4re pi4-4gb-linux],
                                         read: read)
      assert_equal [[0, 0, 1], %w[erxos l4re l4re]], [runs.map(&:round), runs.map { |run| run.record.environment.system }]
      tables = Tables.board_tables(BENCHMARK, runs, systems: %w[erxos l4re linux])
      same, = tables.first.rows
      assert_equal 2, column(same, 'l4re').entries.size
      assert_equal [ns(2000)], column(same, 'erxos').entries.map { |entry| entry.values.fetch('p50') }
      assert_includes Tables.render(tables), '    no run'
    end
  end

  # On the board each system boots in its own form, erXos on four CPUs and L4Re on one,
  # so the board table sets every run beside each cell and names no CPU form.
  def test_the_board_table_sets_each_systems_own_form_on_one_row
    board = [boot("erxos", 4, [histogram("same", "counter", 30)], clock: ERXOS_CLOCK), boot("l4re", 1, [mean("same")], clock: nil)]
    same, = Tables.board_tables(BENCHMARK, board, systems: %w[erxos l4re]).first.rows
    assert_nil same.cpus
    assert_equal [1, 1], %w[erxos l4re].map { |system| column(same, system).entries.size }
    assert_includes Tables.render(Tables.board_tables(BENCHMARK, board, systems: %w[erxos l4re])),
                    "probe.same idle same-cpu, on the board"
  end

  # A board record does not state pinning: the board's tables take it and mark no entry
  # unpinned, while a session's tables refuse the same record.
  def test_a_record_silent_on_pinning_is_taken_on_the_board_and_refused_in_a_session
    silent = [boot('erxos', 4, [histogram('same', 'counter', 30)], clock: ERXOS_CLOCK, kind: 'pi4', details: {}),
              boot('l4re', 1, [mean('same')], clock: nil, kind: 'pi4', details: {})]
    same, = Tables.board_tables(BENCHMARK, silent, systems: %w[erxos l4re]).first.rows
    assert_equal [[false], [false]], %w[erxos l4re].map { |system| column(same, system).entries.map(&:unpinned) }
    error = assert_raises(Erx::Error) do
      Tables.session_tables(BENCHMARK, silent, systems: %w[erxos l4re], same_cpu: { 'native' => 1 })
    end
    assert_match(/does not say whether its threads were pinned/, error.message)
  end

  # A run whose record states a clock config.txt could not set is refused, naming the run.
  def test_a_broken_arm_clock_is_refused_naming_its_run
    broken = boot('l4re', 1, [mean('same')], clock: nil, round: 2)
    broken = broken.with(record: broken.record.with(run: broken.record.run.with(details: { 'arm_clock_hz' => 1_500_500_000 })))
    error = assert_raises(Erx::Error) { Tables.board_tables(BENCHMARK, [runs.first, broken], systems: %w[erxos l4re]) }
    assert_match(/\Abench: the record of round 2 in #{broken.record.environment.name}: arm_clock_hz/, error.message)
  end

  # TCG numbers describe the emulator, so a TCG run is never set beside an HVF or board
  # run: the tables refuse runs of more than one environment kind or host model.
  def test_tcg_runs_are_never_set_beside_hvf_runs
    tcg = boot('linux', 1, [histogram('same', 'monotonic', 1500)], clock: LINUX_CLOCK, kind: 'qemu-tcg')
    error = assert_raises(Erx::Error) { sides(BENCHMARK, [runs.first, tcg], systems: %w[erxos linux]) }
    assert_match(/qemu-hvf.*qemu-tcg|qemu-tcg.*qemu-hvf/, error.message)
  end

  # A session whose systems all booted only at four CPUs reads its same-CPU cells there;
  # a run made without pinning says so on each of its entries.
  def test_a_session_booted_only_at_four_cpus_reads_same_cpu_cells_there
    tcg = [boot('erxos', 4, [histogram('same', 'counter', 30), histogram('cross', 'counter', 48)], clock: ERXOS_CLOCK,
                                                                                                   kind: 'qemu-tcg'),
           boot('linux', 4, [histogram('same', 'monotonic', 1500), unsupported('cross')], clock: LINUX_CLOCK, kind: 'qemu-tcg',
                                                                                          details: { 'pinned' => false })]
    same, = sides(BENCHMARK, tcg, systems: %w[erxos linux], fewest: 4).first.rows
    assert_equal 4, same.cpus
    assert_equal [[false], [true]], %w[erxos linux].map { |system| column(same, system).entries.map(&:unpinned) }
    # An unpinned run is never set in a ratio beside erXos's pinned one.
    assert_equal [nil], column(same, 'linux').entries.map(&:ratio)
    assert(Tables.render(sides(BENCHMARK, tcg, systems: %w[erxos linux], fewest: 4)).any? { |line| line.include?('unpinned, measured') })
  end

  # The count a boot's same-CPU cells are read at is the session plan's, not the fewest
  # CPUs of the runs that happen to hold the cell.
  def test_same_cpu_cells_are_read_at_the_count_the_plan_gives
    same, = sides(BENCHMARK, runs, systems: %w[erxos linux], fewest: 4).first.rows
    assert_equal 4, same.cpus
    assert_equal [ns(1250)], column(same, 'erxos').entries.map { |entry| entry.values.fetch('p50') }
  end

  # Every run says whether its threads were pinned; a run that does not is refused, never
  # read as pinned.
  def test_a_run_that_does_not_say_whether_it_pinned_is_refused
    silent = boot('linux', 1, [histogram('same', 'monotonic', 1500)], clock: LINUX_CLOCK, details: {})
    error = assert_raises(Erx::Error) { sides(BENCHMARK, [runs.first, silent], systems: %w[erxos linux]) }
    assert_match(/pinned/, error.message)
  end

  # On one CPU every thread shares the CPU, so a run that pins nothing places its threads
  # as a pinned run does: it is not marked and keeps its ratio.
  def test_an_unpinned_one_cpu_run_is_not_marked
    l4re = boot('l4re', 1, [histogram('same', 'counter', 48)], clock: ERXOS_CLOCK, details: { 'pinned' => false })
    entry, = column(sides(BENCHMARK, [runs.first, l4re], systems: %w[erxos l4re]).first.rows.first, 'l4re').entries
    assert_equal [false, 2r], [entry.unpinned, entry.ratio]
  end

  # A median of whole ticks under ten is one the rounding of its batch means moves by more
  # than a tenth (docs/design-bench.md, "Short operations"): it is shown, and takes no
  # ratio on either side; ten ticks still does.
  def test_a_median_under_ten_ticks_takes_no_ratio
    coarse = ->(erxos, linux) { [boot('erxos', 1, [histogram('same', 'counter', erxos)], clock: ERXOS_CLOCK),
                                 boot('linux', 1, [histogram('same', 'counter', linux)], clock: ERXOS_CLOCK)] }
    first_row = ->(pair) { sides(BENCHMARK, pair, systems: %w[erxos linux]).first.rows.first }
    ratio = ->(pair) { column(first_row.call(pair), 'linux').entries.first.ratio }
    erxos, = column(first_row.call(coarse.call(1, 48)), 'erxos').entries
    assert_equal ns(125 / 3r), erxos.values.fetch('p50')
    assert_equal [nil, nil, 3 / 2r], [ratio.call(coarse.call(1, 48)), ratio.call(coarse.call(48, 9)),
                                      ratio.call(coarse.call(10, 15))]
  end

  def test_a_cross_cpu_cell_is_read_from_the_four_cpu_form
    cross = table.rows.last
    assert_equal [['measured', ns(2000)]], column(cross, 'erxos').entries.map { |entry| [entry.status, entry.values['p50']] }
    assert_equal [3 / 2r], column(cross, 'linux').entries.map(&:ratio)
    assert_equal ['none', []], [column(cross, 'l4re').counterpart, column(cross, 'l4re').entries]
  end

  # The design's "cycles stays cycles" case: L4Re's mean stays in cycles and takes no
  # ratio, whatever erXos's boot measured of its cycles per tick.
  def test_cycles_stay_cycles
    l4re = column(table.rows.first, 'l4re')
    entry = l4re.entries.first
    assert_equal ['mean', 'cycles', nil], [entry.form, entry.clock, entry.ratio]
    # A mean in nanoseconds beside erXos's median still takes no ratio.
    timed = boot('linux', 1, [histogram('cross', 'monotonic', 3000), mean('same').with(conditions: conditions('same', 'monotonic'))],
                 clock: LINUX_CLOCK)
    mixed = sides(BENCHMARK, [runs.first, timed], systems: %w[erxos linux]).first
    assert_equal [[Tables::Quantity.new(amount: 421.3, unit: 'ns'), nil]],
                 column(mixed.rows.first, 'linux').entries.map { |linux| [linux.values['mean'], linux.ratio] }
    assert_equal({ 'count' => Tables::Quantity.new(amount: 10_000, unit: 'operations'),
                   'mean' => Tables::Quantity.new(amount: 421.3, unit: 'cycles') }, entry.values)
    line = Tables.render([table]).find { |text| text.include?('421.3') }
    assert_match(/mean 421\.3 cycles/, line)
    refute_match(/\bns\b|\bratio\b/, line)
  end

  # On the board the cards hold one ARM clock, which the run records: L4Re's cycles are
  # shown in nanoseconds at that clock, the row says so, and a mean still takes no ratio.
  def test_cycles_of_a_run_that_recorded_its_arm_clock_are_shown_in_ns
    held = boot('l4re', 1, [mean('same')], clock: nil)
    held = held.with(record: held.record.with(run: held.record.run.with(details: { 'arm_clock_hz' => 1_500_000_000 })))
    board = Tables.board_tables(BENCHMARK, [runs.first, held], systems: %w[erxos l4re]).first
    entry = column(board.rows.first, 'l4re').entries.first
    assert_equal [ns(Rational(4_213_000 * 1000, 10_000 * 1500)), 1_500_000_000, nil],
                 [entry.values.fetch('mean'), entry.converted_hz, entry.ratio]
    line = Tables.render([board]).find { |text| text.include?('280.9 ns') }
    assert_match(/cycles, shown in ns at the 1500 MHz ARM clock its config\.txt set, not measured, mean/, line)
  end

  # ipcbench prints an IPC mean over two IPCs per call, half a round trip; the table
  # shows the total over the calls, one round trip, beside erXos's round trips.
  def test_a_mean_is_shown_as_its_total_over_its_count
    halved = boot('l4re', 1, [mean('same', total: 4_200_000, printed: 210)], clock: nil)
    l4re = column(sides(BENCHMARK, [runs.first, halved], systems: %w[erxos l4re]).first.rows.first, 'l4re')
    assert_equal Tables::Quantity.new(amount: 420.0, unit: 'cycles'), l4re.entries.first.values.fetch('mean')
  end

  # A batched erXos cell that keeps its total shows its mean per call beside its median:
  # 20 batches of 32 calls spanned 3,000 ticks of the 24 MHz counter, 640 calls of
  # 4.6875 ticks, 195.3125 ns each, though every sample rounds down to 4 or 5 ticks.
  def test_a_batched_cells_total_gives_its_mean_per_call
    batched = Record::Cell.new(
      benchmark: 'probe', operation: 'same', conditions: conditions('same', 'counter').with(batch: 32),
      profile: PROFILE, status: 'measured', reason: nil, counts: { 'lost' => 0, 'early' => 0, 'missed' => 0 },
      detail: { 'histogram' => [[4, 4, 15], [5, 5, 5]], 'min' => 4, 'max' => 5, 'total' => 3000 }
    )
    erxos = column(sides(BENCHMARK, [boot('erxos', 1, [batched, unsupported('cross')], clock: ERXOS_CLOCK)],
                                 systems: %w[erxos]).first.rows.first, 'erxos')
    values = erxos.entries.first.values
    assert_equal [Tables::Quantity.new(amount: 640, unit: 'operations'), ns(3125 / 16r), ns(Rational(4_000, 24))],
                 values.values_at('count', 'mean', 'p50')
    assert(Tables.render([sides(BENCHMARK, [boot('erxos', 1, [batched], clock: ERXOS_CLOCK)],
                                        systems: %w[erxos]).first]).any? { |text| text.include?('mean 195.3 ns') })
  end

  def test_the_rendered_table_names_its_layer_and_each_counterpart
    lines = Tables.render([table])
    assert_equal 'The kernel table of probe, side by side; no verdict', lines.first
    assert_includes lines, '  l4re: none'
    assert(lines.any? { |text| text.include?('p50 1500.0 ns') && text.include?('ratio 1.50') })
    # The same cell of erXos's four-CPU boot is not its one-CPU row's number.
    refute(lines.any? { |text| text.include?('1250.0 ns') })
  end

# A program operation says whether both systems do the same work for the call; the
# program table prints that line on every row (docs/design-bench.md, "Fairness").
PROGRAM = Suite::Benchmark.new(
  name: 'posix',
  operations: {
    'getpid' => Suite::Operation.new(name: 'getpid', profile: 'fast', result: 'ok', counterparts: { 'linux' => 'getpid' },
                                     act: 'nearest counterpart: erXos answers in user mode'),
    'read' => Suite::Operation.new(name: 'read', profile: 'fast', result: 'ok', counterparts: { 'linux' => 'pread' },
                                   act: 'same act')
  },
  landing: { 'posix' => [Suite::LandingCell.new(operation: 'getpid', load: 'idle', placement: 'same-cpu', parameters: {}),
                         Suite::LandingCell.new(operation: 'read', load: 'idle', placement: 'same-cpu',
                                                parameters: { 'bytes' => 4096 })] }
)

def program_cell(operation, clock, total:, parameters: {})
  Record::Cell.new(
    benchmark: 'posix', operation: operation,
    conditions: Record::Conditions.new(load: 'idle', placement: 'same-cpu', parameters: parameters, clock: clock, batch: 8),
    profile: PROFILE, status: 'measured', reason: nil, counts: { 'lost' => 0, 'early' => 0, 'missed' => 0 },
    detail: { 'histogram' => [[total / 160, total / 160, 20]], 'min' => total / 160, 'max' => total / 160, 'total' => total }
  )
end

# An erXos and a Linux boot of posix: one row per cell, both columns, the act line, and
# each batched cell's mean its total over its 160 calls.
def test_the_program_table_sets_each_cell_beside_linux_with_its_act
  runs = [boot('erxos', 1, [program_cell('getpid', 'counter', total: 3840),
                            program_cell('read', 'counter', total: 384_000, parameters: { 'bytes' => 4096 })],
               clock: ERXOS_CLOCK),
          boot('linux', 1, [program_cell('getpid', 'monotonic', total: 32_000),
                            program_cell('read', 'monotonic', total: 160_000, parameters: { 'bytes' => 4096 })],
               clock: LINUX_CLOCK)]
  program = sides(PROGRAM, runs, systems: %w[erxos linux]).first
  assert_equal ['program', %w[getpid read]], [program.layer, program.rows.map { |row| row.cell.operation }]
  assert_equal ['nearest counterpart: erXos answers in user mode', 'same act'], program.rows.map(&:act)
  getpid = program.rows.first
  assert_equal [ns(1000), ns(200)],
               %w[erxos linux].map { |system| column(getpid, system).entries.first.values.fetch('mean') }
  lines = Tables.render([program])
  assert_equal 'The program table of posix, side by side; no verdict', lines.first
  assert_includes lines, '  act: same act'
  assert_includes lines, '  linux: pread'
end
end

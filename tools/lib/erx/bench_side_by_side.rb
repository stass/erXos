# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require_relative 'bench_record'
require_relative 'card_settings'
require_relative 'bench_suite'

module Erx
  # The side-by-side tables of a comparison session (docs/design-bench.md, "A comparison
  # session"): a pure function of the session's runs and the benchmark's declaration.
  # There is one table per layer, the kernel table of the native boot, the Erlang table of
  # the xdomain boot and the program table of the posix boot, each with a row per erXos
  # cell and a column per system; a program row also prints its operation's act, whether
  # both systems do the same work for the call (docs/design-bench.md, "Fairness"). In a
  # session's tables (session_tables) a cell on one CPU is read from the runs at the count
  # the session's plan gives its boot (Plan#same_cpu) and one across CPUs from the runs at
  # the landing boot's count; in the board's tables (board_tables), where each system boots
  # in its own form, every row reads every run and names no form. The runs must share one
  # environment kind and host model, so TCG rows are never set beside HVF or board rows,
  # and a run made without pinning says so on each of its entries. The tables give no
  # verdict: setting systems beside each other is never a comparison.
  #
  # A number is converted to nanoseconds only by its own run's clocks: a clock with a
  # frequency by its run's clock group, and a cell in CPU cycles by the ARM clock its sets'
  # build records state the cards were configured to hold (CardSettings), which the row then
  # names; a cell in cycles from a run with no such clock, as under QEMU, stays in cycles
  # whatever another boot's CLOCK line measured, since a calibration describes only its own
  # boot. A ratio is set only between two histograms in nanoseconds, neither converted
  # from cycles at a configured clock.
  module BenchSideBySide
    # One boot of the session: the round it booted in and its record.
    Run = Data.define(:round, :record)
    # An amount in a unit: ns, cycles, ticks (a frequency clock whose run recorded no
    # frequency) or operations.
    Quantity = Data.define(:amount, :unit)
    # One run's cell in a row: its status and reason, clock and summary form, the
    # statistics its summary reports, the ARM clock in hertz its cycles were converted at
    # (nil when they were not), its median over erXos's run of the same round, nil unless
    # both are histograms in nanoseconds; unpinned when its run placed its threads where
    # the system chose (unpinned?); coarse when its median is under RESOLVED_TICKS whole
    # ticks, which the rounding of its batch means moves by more than a tenth.
    Entry = Data.define(:round, :status, :reason, :clock, :form, :values, :converted_hz, :ratio, :unpinned, :coarse)
    # One system in a row: what it runs for the operation (nil for erXos, whose cell the
    # row is; 'none' where the system has no counterpart, and then no entries), and its
    # runs' cells.
    Column = Data.define(:system, :counterpart, :entries)
    # act is the operation's declared act line, nil outside the program layer's table.
    Row = Data.define(:benchmark, :cell, :cpus, :act, :columns)
    Table = Data.define(:layer, :benchmark, :rows)

    # The clocks whose ticks have a frequency, which their run's clock group records.
    FREQUENCY_CLOCKS = %w[counter monotonic].freeze
    # The statistics a histogram's row shows, where its profile allows them.
    STATISTICS = %w[p50 p99 max].freeze
    NONE = 'none'
    # A sample is its batch's ticks over the batch rounded down, so a median of k ticks may
    # be up to one tick short: under ten ticks that is more than a tenth of it, the bound
    # an uncertainty is held to (docs/design-bench.md, "Short operations").
    RESOLVED_TICKS = 10

    module_function

    # A session's tables of runs, for each landing boot of benchmark that same_cpu (the
    # session's Plan#same_cpu) names: a boot's one-CPU cells read from the runs at the count
    # same_cpu gives it, its other cells from the runs at the boot's count. A run that does
    # not say whether its threads were pinned is refused.
    def session_tables(benchmark, runs, systems:, same_cpu:)
      silent = runs.map { |run| run.record.environment }
                   .find { |environment| ![true, false].include?(environment.details['pinned']) }
      raise Error, "bench: the run #{silent.name} does not say whether its threads were pinned" if silent

      layer_tables(benchmark, runs, systems: systems, boots: same_cpu.keys) do |boot, entry, cell|
        cpus = cell.cpus == 1 ? same_cpu.fetch(boot) : entry.cpus
        [cpus, runs.select { |run| run.record.environment.cpus == cpus }]
      end
    end

    # The board's tables of runs, for each landing boot of benchmark: each system boots in
    # its own form there, so every row reads every run and names no form. Board records do
    # not state pinning, so no board entry is marked unpinned.
    def board_tables(benchmark, runs, systems:)
      layer_tables(benchmark, runs, systems: systems, boots: BenchSuite::BOOTS.keys) { [nil, runs] }
    end

    # The newest recorded run of benchmark name in each of environments under history, the
    # runs a board table reads (docs/design-bench.md, "The record"): an environment's run
    # directories newest first, since a run's name begins with its UTC time, and the first
    # whose record holds a cell of name, each of its boots a Run whose round is the boot's
    # place in it, since a walk with --runs records a set's boots in one record. An
    # environment with no such run gives none, so its system's column says it has no run. A directory without a
    # manifest is scratch and passed over; a record read refuses is refused here too.
    def newest_runs(name, history:, environments:, read: BenchRecord.method(:read))
      environments.filter_map do |environment|
        directory = File.join(history, 'bench', environment)
        next unless File.directory?(directory)

        Dir.children(directory).sort.reverse.lazy
           .map { |run| File.join(directory, run) }
           .select { |run| File.file?(File.join(run, BenchRecord::MANIFEST)) }
           .map(&read)
           .find { |record| record.boots.any? { |boot| boot.cells.any? { |cell| cell.benchmark == name } } }
           &.then { |record| record.boots.each_with_index.map { |boot, round| Run.new(round: round, record: record.with(boots: [boot])) } }
      end.flatten
    end

    # The tables of benchmark's landing boots among boots, with a column for each of
    # systems; the block gives each cell's row its CPU form and the runs it reads. Runs of
    # more than one environment kind or host model are refused.
    def layer_tables(benchmark, runs, systems:, boots:)
      places = runs.map { |run| run.record.environment }.map { |environment| "#{environment.kind} #{environment.model}" }.uniq
      raise Error, "bench: runs of #{places.join(' and ')} are never set side by side" if places.size > 1

      BenchSuite::BOOTS.filter_map do |boot, entry|
        cells = (benchmark.landing[boot] if boots.include?(boot)) or next
        rows = cells.map do |cell|
          cpus, read = yield(boot, entry, cell)
          Row.new(benchmark: benchmark.name, cell: cell, cpus: cpus, act: benchmark.operations.fetch(cell.operation).act,
                  columns: columns(benchmark, cell, read, systems))
        end
        Table.new(layer: entry.layer, benchmark: benchmark.name, rows: rows)
      end
    end
    private_class_method :layer_tables

    def columns(benchmark, cell, runs, systems)
      entries = systems.to_h do |system|
        [system, runs.filter_map { |run| entry(run, cell, benchmark.name) if run.record.environment.system == system }]
      end
      erxos = entries.fetch('erxos', []).to_h { |entry| [entry.round, entry] }
      counterparts = benchmark.operations.fetch(cell.operation).counterparts
      systems.map do |system|
        next Column.new(system: system, counterpart: nil, entries: entries.fetch(system)) if system == 'erxos'
        next Column.new(system: system, counterpart: NONE, entries: []) unless counterparts.key?(system)

        Column.new(system: system, counterpart: counterparts.fetch(system),
                   entries: entries.fetch(system).map { |entry| entry.with(ratio: ratio(entry, erxos[entry.round])) })
      end
    end

    # Whether a run left its threads where the system placed them: it says it pinned none and
    # had more than one CPU. On one CPU every thread shares it, so placement is known either way.
    def unpinned?(environment) = environment.details['pinned'] == false && environment.cpus > 1

    # The entry of run's cell for the declared cell, matched by operation and the
    # conditions both systems share (load, placement, parameters); nil when the run has
    # no such cell.
    def entry(run, declared, benchmark)
      boot = run.record.boot
      cell = boot.cells.find do |candidate|
        [candidate.benchmark, candidate.operation, candidate.conditions.load, candidate.conditions.placement,
         candidate.conditions.parameters] ==
          [benchmark, declared.operation, declared.load, declared.placement, declared.parameters]
      end
      return nil unless cell

      cycles = cell.conditions.clock == 'cycles'
      hz = frequency(cell.conditions.clock, boot.clock, run)
      Entry.new(round: run.round, status: cell.status, reason: cell.reason, clock: cell.conditions.clock, form: cell.form,
                values: values(cell, hz, cycles ? 'cycles' : 'ticks'), converted_hz: (hz if cycles), ratio: nil,
                unpinned: unpinned?(run.record.environment), coarse: coarse?(cell))
    end

    # Whether cell is a histogram whose median is a whole number of ticks under RESOLVED_TICKS.
    def coarse?(cell)
      p50 = cell.form == 'histogram' ? reported(cell.summary['p50']) : nil
      !p50.nil? && p50 < RESOLVED_TICKS
    end

    # The frequency a cell counted on clock_name is converted to nanoseconds at, from its
    # own run: for cycles the ARM clock the run's details state, for a frequency clock the
    # positive frequency its clock group recorded; nil when there is none.
    def frequency(clock_name, clock, run)
      case clock_name
      when 'cycles'
        CardSettings.clock_hz(run.record.run.details,
                              label: "bench: the record of round #{run.round} in #{run.record.environment.name}")
      when *FREQUENCY_CLOCKS
        clock&.fetch('frequency_hz', nil).then { |hz| hz if hz.is_a?(Integer) && hz.positive? }
      end
    end

    # What a cell's summary reports, each amount at hz (amount): a histogram's statistics,
    # and the mean of a cell that kept its count and total, a mean's or a batched
    # histogram's.
    def values(cell, hz, unit)
      summary = cell.summary
      statistics = cell.form == 'mean' ? {} : STATISTICS.to_h { |name| [name, reported(summary[name])] }.compact
      statistics.transform_values { |ticks| amount(ticks, hz, unit) }.merge(mean(summary, hz, unit))
    end

    # A statistic's amount: a percentile is reported as a map holding its value.
    def reported(value) = value.is_a?(Hash) ? value['value'] : value

    # A mean is shown as its total over its count, one operation of the cell: a program's
    # printed mean may count each operation as more than one (ipcbench's IPC mean is half
    # a round trip), and the record keeps it as printed; a batched histogram's count is
    # its calls, not its samples.
    def mean(summary, hz, unit)
      return {} unless summary.key?('total')

      count = summary.fetch('count')
      { 'count' => Quantity.new(amount: count, unit: 'operations'),
        'mean' => amount(Rational(summary.fetch('total'), count), hz, unit) }
    end

    # ticks in nanoseconds at hz (frequency), or in unit, cycles or ticks, without one.
    def amount(ticks, hz, unit)
      hz ? Quantity.new(amount: Rational(ticks * 1_000_000_000, hz), unit: 'ns') : Quantity.new(amount: ticks, unit: unit)
    end

    # entry's median over erXos's, where both are histograms in nanoseconds, neither was
    # converted from cycles at a configured clock, and both runs placed their threads alike
    # (an unpinned run is never set in a ratio beside a pinned one), and neither median is
    # coarse; a mean is never set in a ratio (docs/design-bench.md, "A mean").
    def ratio(entry, erxos)
      return nil if erxos.nil? || entry.unpinned != erxos.unpinned || entry.converted_hz || erxos.converted_hz
      return nil if entry.coarse || erxos.coarse

      own, base = [entry, erxos].map { |side| side&.form == 'histogram' ? side.values['p50'] : nil }
      own && base && base.unit == 'ns' && own.unit == 'ns' && base.amount.positive? ? own.amount / base.amount : nil
    end

    # The tables as lines for the terminal; the caller escapes them at its sink.
    def render(tables)
      tables.flat_map do |table|
        ["The #{table.layer} table of #{table.benchmark}, side by side; no verdict",
         *table.rows.flat_map { |row| render_row(row) }]
      end
    end

    def render_row(row)
      cell = row.cell
      ["#{row.benchmark}.#{cell.operation} #{cell.load} #{cell.placement}#{parameters(cell.parameters)}, " \
       "#{row.cpus ? "#{row.cpus}-CPU form" : 'on the board'}",
       *(row.act ? ["  act: #{row.act}"] : []),
       *row.columns.flat_map { |column| render_column(column) }]
    end

    def parameters(given) = given.empty? ? '' : " #{given.map { |name, value| "#{name}=#{value}" }.join(' ')}"

    def render_column(column)
      return ["  #{column.system}: #{NONE}"] if column.counterpart == NONE

      heading = column.counterpart ? "  #{column.system}: #{column.counterpart}" : "  #{column.system}"
      entries = column.entries.map { |entry| "    round #{entry.round + 1}: #{render_entry(entry)}" }
      [heading, *(entries.empty? ? ['    no run'] : entries)]
    end

    def render_entry(entry)
      status = entry.reason ? "#{entry.status} (#{entry.reason})" : entry.status
      values = entry.values.map { |name, quantity| "#{name} #{quantity_text(quantity)}" }
      ratio = entry.ratio ? ["ratio #{format('%.2f', entry.ratio)}"] : []
      ratio = ["median under #{RESOLVED_TICKS} ticks, no ratio"] if entry.coarse
      clock = entry.converted_hz ? "cycles, shown in ns at the #{entry.converted_hz / 1_000_000} MHz ARM clock its config.txt set, not measured" : entry.clock
      "#{[*(entry.unpinned ? ['unpinned'] : []), status, clock, entry.form].join(', ')}#{values.empty? ? '' : ": #{[*values, *ratio].join(', ')}"}"
    end

    def quantity_text(quantity)
      amount = quantity.amount
      "#{amount.is_a?(Integer) ? amount : format('%.1f', amount)} #{quantity.unit}"
    end

    private_class_method :unpinned?, :columns, :entry, :values, :reported, :mean, :amount, :ratio, :coarse?, :render_row, :parameters, :render_column,
                         :render_entry, :quantity_text
  end
end

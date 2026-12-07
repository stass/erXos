# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'json'
require_relative 'bench_guest'
require_relative 'bench_measurement'
require_relative 'error'
require_relative 'native_bench'
require_relative 'output_directory'
require_relative 'production_image'

module Erx
  # The skeleton of a benchmark typed at the system's Erlang shell (docs/design-bench.md):
  # the harness loads the benchmark's modules, types one run line whose answer ends in
  # DONE, and judges the BENCH and CLOCK lines the guest printed (BenchMeasurement.boot).
  # XdomainBench, BlkBench, FsBench and LockholdBench each state only what differs: their
  # modules, the arguments of their cells, their run line, the figures of a cell and the
  # row each cell gets in the report. This module owns the rest: the wait for every load,
  # the exchanges and the checkpoints that follow them, the guest's lines in a serial log,
  # a cell's figures and a run's report and where it is written.
  module TypedBench
    # What the run line prints last, and the answer that says the guest has finished.
    DONE = 'erx: bench: done'
    DONE_ANSWER = /\A#{Regexp.escape(DONE)}\r*\n\z/n

    module_function

    # What a boot asks of its guest: each of benchmarks' cells in boot at their landing
    # profiles, on the counter. Every cell is stamped on one CPU, so no pair is calibrated.
    def asked(benchmarks, boot:)
      BenchMeasurement::Asked.new(benchmarks: benchmarks.map { |benchmark| NativeBench.wanted(benchmark, boot: boot) },
                                  clock: 'counter', pairs: [])
    end

    # The one value every element of values holds, or Error with mixed.
    def only(values, mixed) = values.uniq.then { |found| found.one? ? found.first : raise(Error, mixed) }

    # The profile every cell of wanted is asked at.
    def profile(wanted)
      name = wanted.benchmark.name
      only(wanted.cells.map { |cell| wanted.profiles.fetch(cell.operation) }, "#{name} cells mix profiles")
    end

    # The run line: comprehension, which prints the guest's lines, then DONE.
    def run_line(comprehension) = "#{comprehension},io:format(\"#{DONE}~n\").\r"

    # The variable prefix under which the load lines of the index'th of a benchmark's
    # modules bind its beam's pieces (BenchGuest.load_lines).
    def piece_prefix(prefix, index) = "#{prefix}#{index}x"

    # Everything typed at the system's Erlang shell, each with the answer that says it was
    # handled: first, then each of modules' load lines, from beams, a module's name to its
    # beam's bytes, then the run line. With node, the modules load there, by erpc.
    def exchanges(modules:, beams:, prefix:, run_line:, run_seconds:, first: [], node: nil)
      loads = modules.each_with_index.flat_map do |name, index|
        lines = BenchGuest.load_lines(beams.fetch(name), module_name: name, prefix: piece_prefix(prefix, index), node: node)
        lines.each_with_index.map do |line, step|
          answer = step == lines.size - 1 ? BenchGuest::BEAM_DIGEST : BenchGuest::SHELL_OK
          BenchGuest::Exchange.new("load-#{name}-#{step}", line, answer, BenchGuest::LOAD_SECONDS)
        end
      end
      [*first, *loads, BenchGuest::Exchange.new('cells', run_line, DONE_ANSWER, run_seconds)]
    end

    # The production checkpoints on to the system's Erlang shell
    # (ProductionImage::Run.system_shell), which takes the first exchange's line, then each
    # exchange's answer, which types the next one's.
    def checkpoints(points, steps)
      [*ProductionImage::Run.system_shell(points),
       ProductionImage::Run::ERLANG_SHELL.merge(type: steps.first.line).freeze, *BenchGuest.answers(steps)].freeze
    end

    # The guest's lines in a serial log; a boot that timed out may have been cut inside
    # its last line, which a line end has not closed, so that one is dropped.
    def lines(serial, timed_out:)
      closed = timed_out ? serial.b.sub(/[^\n]*\z/n, '') : serial
      NativeBench.guest_lines(closed)
    end

    # A measured cell's figures from its raw samples: the median and the maximum in
    # microseconds, then what the block returns for the seconds of the median sample. A
    # cell without samples, or whose median is zero ticks, which nothing takes, has none.
    def figures(cell)
      raw = cell.detail['raw']
      return {} unless cell.status == 'measured' && raw.is_a?(Array) && !raw.empty?

      hz = cell.detail.fetch('frequency_hz')
      median = raw.sort[(raw.size - 1) / 2]
      return {} unless median.positive?

      { 'median_us' => microseconds(median, hz), 'max_us' => microseconds(raw.max, hz), **yield(median.to_r / hz) }
    end

    def microseconds(ticks, hz) = (ticks.to_r / hz * 1_000_000).to_f.round(1)

    # The report of one run: benchmark's name, context, header's fields, then each cell
    # judged from serial's lines against asked. The block gives each cell's row.
    def report(benchmark, serial, asked:, context:, timed_out:, header: {})
      judged = BenchMeasurement.boot(lines(serial, timed_out: timed_out), asked, timed_out: timed_out)
      cells = judged.fetch(:cells).map { |cell| yield(cell).compact }
      { 'benchmark' => benchmark, 'context' => context, **header, 'cells' => cells, 'refused' => judged.fetch(:refused),
        'complete' => cells.all? { |cell| %w[measured unsupported].include?(cell['status']) } }
    end

    # Writes report to build/bench/<stamp>/result.json and answers it with that path.
    def write(root, stamp, report)
      directory = OutputDirectory.prepare(root: root, path: File.join(root, 'build/bench', stamp))
      path = File.join(directory, 'result.json')
      File.write(path, "#{JSON.pretty_generate(report)}\n")
      report.merge('report' => path)
    end

    private_class_method :microseconds
  end
end

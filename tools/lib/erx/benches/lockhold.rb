# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require_relative '../bench_suite'

# A runtime's locks beside another runtime (docs/design-bench.md, "7. `lockhold`: a
# runtime's locks beside another runtime"), W6 of docs/design-scheduler.md: an ERTS
# domain's throughput while its processes contend for its locks, against a lock-free
# control, alone, beside a never-blocking neighbour and beside a second W6 domain on
# the same CPUs at the same base level. Each difference bounds what lock-holder
# preemption costs before stages 1 and 2 of docs/design-fiasco.md's scheduler.
operation = Erx::BenchSuite::Operation
cell = Erx::BenchSuite::LandingCell
ops = 1000
Erx::BenchSuite.declare_benchmark(
  operations: [
    operation.new(name: 'ets-counter', profile: 'expensive',
                  result: "every process's #{ops} updates of one shared set table or exchanges with a spawned process end"),
    operation.new(name: 'own-counter', profile: 'expensive',
                  result: "every process's #{ops} updates of its own table or messages to itself end")
  ],
  landing: {
    'lockhold' => %w[idle spinner w6].flat_map do |load|
      %w[ets-counter own-counter].map do |name|
        cell.new(operation: name, load: load, placement: 'runtime', parameters: { 'ops' => ops })
      end
    end
  }
)

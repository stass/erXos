# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require_relative '../bench_suite'

# A connection's setup by the domain library (docs/design-bench.md, "6. `connect`: a
# connection's setup by the domain library"): growth of the creations and placements a
# connection takes through the domains' factories, and of the root requests they cost,
# which the cells count against the design's figures.
operation = Erx::BenchSuite::Operation
cell = Erx::BenchSuite::LandingCell
Erx::BenchSuite.declare_benchmark(
  operations: [
    operation.new(name: 'connect', profile: 'expensive',
                  result: 'ERX_OK, each party given its side, the peer side and the peer bell, in no more root ' \
                          'requests than the design states (erx_fiasco_test_received)'),
    operation.new(name: 'disconnect', profile: 'expensive',
                  result: "ERX_OK, the connection's row free, in no more root requests than the design states")
  ],
  landing: {
    'native' => %w[connect disconnect].map do |name|
      cell.new(operation: name, load: 'idle', placement: 'service-cpu', parameters: {})
    end
  }
)

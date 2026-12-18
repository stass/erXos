# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require_relative '../bench_suite'

# The wire rows (docs/design-bench.md, "Workloads: real work and the wire"): a bulk stream
# each way and an HTTP server under load, served by one Erlang server on the board
# (bench/erx_wire_bench.erl) with the development Mac as the wire's far end. The streams
# take a whole job's sizes (Erx::BenchSuite::WHOLE_JOB); httpd is a rate cell of one copy,
# the server, whose windows are the rate profile's. httpd runs twice: at the node's own
# schedulers, Linux's four and erXos's session's one, and with one of them online on both
# systems (schedulers-online), so each erXos figure has a Linux one at one scheduler.
operation = Erx::BenchSuite::Operation
cell = Erx::BenchSuite::LandingCell
stock = 'stock OTP 29.1.2: the same module in Linux\'s Erlang guest on the same board'
Erx::BenchSuite.declare_benchmark(
  operations: [
    operation.new(name: 'stream-in', profile: 'expensive', sizes: Erx::BenchSuite::WHOLE_JOB,
                  result: "the stream the Mac wrote has the pattern's length and CRC-32",
                  counterparts: { 'linux' => stock }),
    operation.new(name: 'stream-out', profile: 'expensive', sizes: Erx::BenchSuite::WHOLE_JOB,
                  result: "the Mac's count and CRC-32 of the stream the board wrote are the pattern's",
                  counterparts: { 'linux' => stock }),
    operation.new(name: 'httpd', profile: 'rate',
                  result: "every answer to wrk's GET of /body is a 200 with the body, counted in its window",
                  counterparts: { 'linux' => stock })
  ],
  landing: {
    'wire' => [
      cell.new(operation: 'stream-in', load: 'idle', placement: 'runtime', parameters: {}),
      cell.new(operation: 'stream-out', load: 'idle', placement: 'runtime', parameters: {}),
      cell.new(operation: 'httpd', load: 'idle', placement: 'runtime', parameters: { 'copies' => 1, 'window-ms' => 1000 }),
      cell.new(operation: 'httpd', load: 'idle', placement: 'runtime',
               parameters: { 'copies' => 1, 'window-ms' => 1000, 'schedulers-online' => 1 })
    ]
  }
)

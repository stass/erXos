# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require_relative '../bench_suite'

# The Erlang workload rows (docs/design-bench.md, "Workloads: real work and the wire"):
# whole jobs a user runs, the same module (bench/erx_erl_bench.erl) on erXos's ERTS and on
# stock OTP 29.1.2 in Linux's Erlang guest. Each takes a whole job's sizes
# (Erx::BenchSuite::WHOLE_JOB), one warm-up act and twenty timed, except kv-fsync, whose act
# takes milliseconds and keeps the expensive profile's own. compile runs twice: at the
# node's own schedulers, Linux's four and erXos's session's one, and with one online on
# both systems (schedulers-online), so its erXos figure has a Linux one at one scheduler.
operation = Erx::BenchSuite::Operation
cell = Erx::BenchSuite::LandingCell
stock = 'stock OTP 29.1.2: the same module in Linux\'s Erlang guest'
Erx::BenchSuite.declare_benchmark(
  operations: [
    operation.new(name: 'tar-extract', profile: 'expensive', sizes: Erx::BenchSuite::WHOLE_JOB,
                  result: "every member of erx_net's source archive extracted has its digest list's bytes",
                  counterparts: { 'linux' => stock }),
    operation.new(name: 'compile', profile: 'expensive', sizes: Erx::BenchSuite::WHOLE_JOB,
                  result: 'every module of the extracted archive compiles to {ok, Module} and one .beam a module',
                  counterparts: { 'linux' => stock }),
    operation.new(name: 'kv-fsync', profile: 'expensive',
                  result: 'every dets insert and sync answers ok, and the reopened table reads every key back',
                  counterparts: { 'linux' => stock })
  ],
  landing: {
    'erl' => [
      cell.new(operation: 'tar-extract', load: 'idle', placement: 'runtime', parameters: {}),
      cell.new(operation: 'compile', load: 'idle', placement: 'runtime', parameters: {}),
      cell.new(operation: 'compile', load: 'idle', placement: 'runtime', parameters: { 'schedulers-online' => 1 }),
      cell.new(operation: 'kv-fsync', load: 'idle', placement: 'runtime', parameters: {})
    ]
  }
)

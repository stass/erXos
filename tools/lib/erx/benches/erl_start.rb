# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require_relative '../bench_suite'

# Starting Erlang, the erl-start.node row (docs/design-bench.md, "Workloads: real work and the wire"),
# declared in erl_start.rb, since a declaration file's name spells a hyphen as an underscore:
# a new Erlang runtime booted to the end of a boot script of kernel and stdlib, at one
# scheduler, on both systems: erXos's domain gets one because the users share caps its grant at 0.9 CPU
# and the scheduler count follows the grant's rate, and Linux's node runs +S 1 to match. On erXos a new
# domain made by erx_domain:create/1 in the system domain; on Linux a new erlexec process.
operation = Erx::BenchSuite::Operation
cell = Erx::BenchSuite::LandingCell
Erx::BenchSuite.declare_benchmark(
  operations: [
    operation.new(name: 'node', profile: 'expensive', sizes: Erx::BenchSuite::WHOLE_JOB,
                  result: 'the runtime reports ready once its boot script has started kernel and stdlib, and stops',
                  counterparts: { 'linux' => 'stock OTP 29.1.2: erlexec started by open_port, timed to the ready line ' \
                                             'its -eval prints after the boot script' })
  ],
  landing: { 'erl' => [cell.new(operation: 'node', load: 'idle', placement: 'runtime',
                                parameters: { 'schedulers' => 1 })] }
)

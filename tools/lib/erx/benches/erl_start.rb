# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require_relative '../bench_suite'

# Starting Erlang, the erl-start.node row (docs/design-bench.md, "Workloads: real work and the wire"),
# declared in erl_start.rb, since a declaration file's name spells a hyphen as an underscore:
# a new Erlang runtime booted to the end of a boot script of kernel and stdlib, at one
# scheduler for each CPU of the boot, on both systems: Linux's +S, erXos's grant. On erXos a new domain made by
# erx_domain:create/1 in the system domain; on Linux a new erlexec process.
operation = Erx::BenchSuite::Operation
cell = Erx::BenchSuite::LandingCell
Erx::BenchSuite.declare_benchmark(
  operations: [
    operation.new(name: 'node', profile: 'expensive',
                  result: 'the runtime reports ready once its boot script has started kernel and stdlib, and stops',
                  counterparts: { 'linux' => 'stock OTP 29.1.2: erlexec started by open_port, timed to the ready line ' \
                                             'its -eval prints after the boot script' })
  ],
  landing: { 'erl' => [cell.new(operation: 'node', load: 'idle', placement: 'runtime',
                                parameters: { 'schedulers' => Erx::BenchSuite::BOOTS.fetch('erl').cpus })] }
)

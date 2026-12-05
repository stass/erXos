# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require_relative '../bench_suite'

# The common OS benchmarks' rate cells in C (docs/design-bench.md, "The common OS
# benchmarks' operations", "The construction: a rate cell", "The C rows"): erx_peer_bench's rate benchmark,
# each operation one act of the kind UnixBench counts, run over and over for a fixed plan
# by one copy or by one for each CPU of the posix boot, and scored as passes per second
# of its windows. The copies are bound to no CPU, so every cell is unbound. Rows whose act
# the program does not yet have are declared all the same, and the program reports each
# of their cells unsupported, never leaves it out.
operation = Erx::BenchSuite::Operation
cell = Erx::BenchSuite::LandingCell
same = 'same act'
linux = ->(line) { { 'linux' => line } }
# The boot's CPU count is the N-copy form's copy count.
copies = [1, Erx::BenchSuite::BOOTS.fetch('posix').cpus].freeze
file = 'pread and pwrite on files of the initramfs /tmp, in memory'
Erx::BenchSuite.declare_benchmark(
  operations: [
    operation.new(name: 'pipe-self', profile: 'rate', act: same,
                  counterparts: linux.call('512 bytes written to a pipe of its kernel and read back by the same process'),
                  result: 'the 512 bytes read equal those written, whose first 8 bytes carry the pass number'),
    operation.new(name: 'pipe-rtt', profile: 'rate', act: same,
                  counterparts: linux.call('an 8-byte count through two pipes to a peer process and back'),
                  result: 'each reply is its request'),
    operation.new(name: 'spawn-wait', profile: 'rate', act: same,
                  counterparts: linux.call("posix_spawn of the program, exiting 7, and waitpid"),
                  result: "waitpid returns the child's id and status 7"),
    operation.new(name: 'exec-loop', profile: 'rate', act: same,
                  counterparts: linux.call('execve of the program by itself until the plan ends'),
                  result: "every image's getpid equals the copy's process id"),
    operation.new(name: 'copy-blocks', profile: 'rate', act: same, counterparts: linux.call(file),
                  result: 'every count full, and after the last sweep the second file equals the first'),
    operation.new(name: 'shell-script', profile: 'rate',
                  act: "nearest counterpart: each system's own shell and commands, rc and erXos's commands on " \
                       "erXos, toybox's sh and applets on Linux",
                  counterparts: linux.call("toybox's sh running grep, sed and sort over the script's input"),
                  result: "each shell exits 0 and its output equals the generator's expected output byte for byte")
  ],
  landing: {
    'posix' => [
      *%w[pipe-self pipe-rtt spawn-wait exec-loop].product(copies).map do |name, count|
        cell.new(operation: name, load: 'idle', placement: 'unbound', parameters: { 'copies' => count, 'window-ms' => 1000 })
      end,
      *copies.product([[256, 500], [1024, 2000], [4096, 8000]]).map do |count, (buffer, blocks)|
        cell.new(operation: 'copy-blocks', load: 'idle', placement: 'unbound',
                 parameters: { 'copies' => count, 'buffer' => buffer, 'blocks' => blocks, 'window-ms' => 1000 })
      end,
      # One copy only: eight shells at once already start more than the boot has CPUs.
      *[1, 8].map do |scripts|
        cell.new(operation: 'shell-script', load: 'idle', placement: 'unbound',
                 parameters: { 'copies' => 1, 'scripts' => scripts, 'window-ms' => 5000 })
      end
    ]
  }
)

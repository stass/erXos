# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require_relative '../bench_suite'

# What a program sees (docs/design-bench.md, "What a program sees: `posix` and `erl`"):
# ordinary POSIX calls and UNIX IPC as erx_peer_bench's posix benchmark issues them, the
# same C file on erXos, as a program of root's session, on Linux's guest, and as a
# component of Genode's guest on base-hw, which runs every row through its C library and
# its own services. Each operation says whether erXos and Linux do the same work for the
# call (same act) or what differs (nearest counterpart), and the program table prints
# it. These are the rows the design marks as running on erXos, the thread forms of the
# pipe rows, and stat and tcp-stream, whose first untimed calls show the probe answering
# unsupported where erXos has no call yet (tcp-stream's socket, the iperf-shaped stream).
# The command set pipeline and untar run, and spawn-wait's true: toybox's applets on every
# system, so the same code is compared (docs/design-bench.md, "Whole workloads"). pipeline and
# untar take seconds an act, so they take a whole job's sizes, on erXos and Linux alike.
commands = 'toybox'
operation = Erx::BenchSuite::Operation
cell = Erx::BenchSuite::LandingCell
same = 'same act'
user_clock = 'nearest counterpart: erXos reads and scales the counter in user mode; Linux does too where its ' \
             "static binary finds the kernel's user-mode clock_gettime, and otherwise enters its kernel"
commit = 'nearest counterpart: erXos commits the pages at mmap, Linux at the first touch'
on = ->(linux, genode) { { 'linux' => linux, 'genode-hw' => genode } }
file = 'the same call on a file of the initramfs root, in memory'
genode_file = "the same call on a file of its VFS's /tmp, in memory"
dir = "the same calls in a directory of the initramfs root's /tmp, in memory"
genode_dir = "the same calls in a directory of its VFS's /tmp, in memory"
genode_spawn = "its C library's posix_spawn, unverified until its guest runs"
Erx::BenchSuite.declare_benchmark(
  operations: [
    operation.new(name: 'getpid', profile: 'fast', result: 'the same positive value every call',
                  act: 'nearest counterpart: erXos answers in user mode where Linux enters its kernel; the row ' \
                       'is what a program pays, not what a system call costs on erXos',
                  counterparts: on.call("musl's getpid, a system call", "Genode's C library's getpid")),
    operation.new(name: 'clock-gettime', profile: 'fast', result: 'returns 0, never decreasing', act: user_clock,
                  counterparts: on.call("musl's clock_gettime of CLOCK_MONOTONIC", "Genode's C library's clock_gettime of CLOCK_MONOTONIC")),
    operation.new(name: 'open', profile: 'fast', act: same, counterparts: on.call(file, genode_file),
                  result: 'every open returns the same descriptor, the lowest free, and one more open after the loop ' \
                          'still returns it'),
    operation.new(name: 'close', profile: 'fast', act: same, counterparts: on.call(file, genode_file),
                  result: 'every close returns 0, and one more open after the loop returns the lowest free descriptor'),
    operation.new(name: 'fstat', profile: 'fast', act: same, counterparts: on.call(file, genode_file),
                  result: 'size 65536 and a regular file'),
    operation.new(name: 'stat', profile: 'fast', act: same, counterparts: on.call(file, genode_file),
                  result: 'size 65536 and a regular file'),
    operation.new(name: 'read', profile: 'fast', act: same, counterparts: on.call(file, genode_file),
                  result: 'pread at offset 0 returns the count asked, and the bytes are the pattern'),
    operation.new(name: 'write', profile: 'fast', act: same, counterparts: on.call(file, genode_file),
                  result: 'pwrite at offset 0 returns the count asked, and the bytes read back'),
    operation.new(name: 'read-seq', profile: 'expensive', act: same, counterparts: on.call(file, genode_file),
                  result: 'a 16 MiB file read from start to end in 64 KiB calls, every count full'),
    operation.new(name: 'write-seq', profile: 'expensive', act: same, counterparts: on.call(file, genode_file),
                  result: 'a 16 MiB file written from start to end in 64 KiB calls, every count full'),
    operation.new(name: 'copy', profile: 'expensive', act: same, counterparts: on.call(file, genode_file),
                  result: 'the 16 MiB file copied in 64 KiB parts to a truncated second file reads back equal'),
    operation.new(name: 'pipe-rtt', profile: 'fast', act: same,
                  counterparts: on.call('the same round trip over two pipes, copied through its kernel', 'the same round trip over two pipes of its C library'),
                  result: 'every reply equals its request, whose first bytes carry its sequence number'),
    operation.new(name: 'poll-rtt', profile: 'fast', act: same,
                  counterparts: on.call('the same round trip, each side blocking in poll', 'the same round trip, each side blocking in poll'),
                  result: 'every reply equals its request, and every poll reports POLLIN'),
    operation.new(name: 'pipe-stream', profile: 'expensive', act: same,
                  counterparts: on.call('the same stream through a pipe of its kernel', 'the same stream through a pipe of its C library'),
                  result: "64 MiB in 64 KiB writes; B's count and checksum equal A's"),
    operation.new(name: 'tcp-stream', profile: 'expensive', act: same,
                  counterparts: on.call('the same stream over a loopback TCP connection of its kernel',
                                        "the same stream over its C library's loopback TCP, unverified until its guest runs"),
                  result: "64 MiB in 64 KiB writes; B, a child, answers 1 when the stream's checksum is A's"),
    operation.new(name: 'mutex-handoff', profile: 'fast', handshake: true, act: same,
                  counterparts: on.call("musl's mutex over its kernel's futex", "its C library's pthread mutex"),
                  result: 'B always gets the mutex A unlocks'),
    operation.new(name: 'cond-pingpong', profile: 'fast', act: same,
                  counterparts: on.call("musl's condition variables over its kernel's futex", "its C library's condition variables"),
                  result: 'every turn seen in order'),
    operation.new(name: 'thread-create-join', profile: 'fast', act: same,
                  counterparts: on.call("musl's pthread_create over clone, and pthread_join", "its C library's pthread_create and pthread_join"),
                  result: "both return 0 and the join returns the thread's value"),
    operation.new(name: 'nanosleep', profile: 'expensive', act: same,
                  counterparts: on.call("nanosleep, a timed wait in its kernel at the thread's default timer slack",
                                    'nanosleep, a timed wait on its timer service'),
                  result: 'a sample is the interval less the sleep asked; an interval under it is an early return'),
    operation.new(name: 'mmap', profile: 'fast', act: commit, counterparts: on.call('an anonymous private mmap', 'an anonymous private mmap of its C library'),
                  result: 'every page reads zero'),
    operation.new(name: 'touch', profile: 'fast', act: commit,
                  counterparts: on.call('the first write to a page, a fault in its kernel', 'the first write to a page'),
                  result: 'each page written reads back'),
    operation.new(name: 'munmap', profile: 'fast', act: same, counterparts: on.call('munmap', 'munmap'),
                  result: 'mprotect of the range afterwards fails with ENOMEM'),
    operation.new(name: 'map-cycle', profile: 'fast', act: same, counterparts: on.call('mmap, touch and munmap', 'mmap, touch and munmap'),
                  result: 'the checks of mmap, touch and munmap, untimed'),
    operation.new(name: 'create-unlink', profile: 'expensive', act: same, counterparts: on.call(dir, genode_dir),
                  result: 'in a fresh directory, 1,000 empty files created and then unlinked; every call returns 0'),
    operation.new(name: 'readdir', profile: 'expensive', act: same, counterparts: on.call(dir, genode_dir),
                  result: "opendir, readdir to the end and closedir of a directory of 1,000 files; 1,000 names besides . and .."),
    operation.new(name: 'ctx-ring', profile: 'fast', act: same,
                  counterparts: on.call('the same ring of processes over pipes of its kernel', genode_spawn),
                  result: 'a one-byte token passed round a ring of processes on one CPU comes back unchanged every round'),
    operation.new(name: 'spawn-main', profile: 'expensive',
                  act: "nearest counterpart: the same call; Linux's musl clones with CLONE_VM and CLONE_VFORK and execs an ELF file of the " \
                       'initramfs, erXos maps the program from its release',
                  counterparts: on.call("musl's posix_spawn of the program", genode_spawn),
                  result: "from the parent's stamp before posix_spawn to the child's first; the child's getpid equals the " \
                          "id posix_spawn returned"),
    operation.new(name: 'spawn-wait', profile: 'expensive', act: same,
                  counterparts: on.call("musl's posix_spawn and waitpid", genode_spawn),
                  result: "waitpid returns the child's id and its status: 7 for the program itself, 0 for true"),
    operation.new(name: 'pipeline', profile: 'expensive', sizes: Erx::BenchSuite::WHOLE_JOB, act: same,
                  counterparts: on.call("the same applets, spawned by musl's posix_spawn", genode_spawn),
                  result: "find's names to xargs grep -l and those to wc -l; the count equals the corpus generator's"),
    operation.new(name: 'untar', profile: 'expensive', sizes: Erx::BenchSuite::WHOLE_JOB, act: same,
                  counterparts: on.call("the same applets, spawned by musl's posix_spawn", genode_spawn),
                  result: "tar xf of the corpus's archive into a fresh directory; every file's bytes equal the tree's")
  ],
  landing: {
    'posix' => [
      *%w[getpid clock-gettime open close fstat stat].map do |name|
        cell.new(operation: name, load: 'idle', placement: 'same-cpu', parameters: {})
      end,
      *%w[read write].product([4096, 65_536]).map do |name, bytes|
        cell.new(operation: name, load: 'idle', placement: 'same-cpu', parameters: { 'bytes' => bytes })
      end,
      *%w[read-seq write-seq copy].map do |name|
        cell.new(operation: name, load: 'idle', placement: 'same-cpu', parameters: { 'bytes' => 16_777_216 })
      end,
      *%w[same-cpu cross-cpu].product([1, 65_536]).map do |placement, bytes|
        cell.new(operation: 'pipe-rtt', load: 'idle', placement: placement, parameters: { 'peer' => 'thread', 'bytes' => bytes })
      end,
      *%w[same-cpu cross-cpu].flat_map do |placement|
        [cell.new(operation: 'poll-rtt', load: 'idle', placement: placement, parameters: { 'peer' => 'thread', 'bytes' => 1 }),
         cell.new(operation: 'pipe-stream', load: 'idle', placement: placement,
                  parameters: { 'peer' => 'thread', 'bytes' => 67_108_864 }),
         cell.new(operation: 'cond-pingpong', load: 'idle', placement: placement, parameters: {})]
      end,
      cell.new(operation: 'mutex-handoff', load: 'idle', placement: 'cross-cpu', parameters: {}),
      cell.new(operation: 'thread-create-join', load: 'idle', placement: 'same-cpu', parameters: {}),
      cell.new(operation: 'nanosleep', load: 'idle', placement: 'same-cpu', parameters: { 'ns' => 1_000_000 }),
      *%w[mmap munmap].product([1, 64]).map do |name, pages|
        cell.new(operation: name, load: 'idle', placement: 'same-cpu', parameters: { 'pages' => pages })
      end,
      *%w[touch map-cycle].map do |name|
        cell.new(operation: name, load: 'idle', placement: 'same-cpu', parameters: { 'pages' => 64 })
      end,
      *%w[spawn-main create-unlink readdir].map do |name|
        cell.new(operation: name, load: 'idle', placement: 'same-cpu', parameters: {})
      end,
      *%w[self true].map do |program|
        cell.new(operation: 'spawn-wait', load: 'idle', placement: 'same-cpu', parameters: { 'program' => program })
      end,
      *[2, 8].product([0, 16_384]).map do |processes, bytes|
        cell.new(operation: 'ctx-ring', load: 'idle', placement: 'same-cpu',
                 parameters: { 'processes' => processes, 'bytes' => bytes })
      end,
      cell.new(operation: 'tcp-stream', load: 'idle', placement: 'same-cpu', parameters: { 'bytes' => 67_108_864 }),
      *%w[pipeline untar].map do |name|
        cell.new(operation: name, load: 'idle', placement: 'same-cpu', parameters: { 'commands' => commands })
      end
    ]
  }
)

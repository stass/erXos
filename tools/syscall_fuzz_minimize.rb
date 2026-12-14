#!/usr/bin/env ruby
# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

# Shrinks a system-call fuzz finding's record, as the syscall_fuzz_full suite writes one
# under build/native-syscall-fuzz/findings, to the calls whose replay still finds what it
# found (docs/design-fiasco.md, "The system-call fuzz campaign"), before it is committed to
# test/guest/syscall_fuzz/corpus. Each replay boots the campaign's release test kernel
# under QEMU (Erx::NativeSyscallFuzz::Run#minimize); each step goes to the terminal, and
# the minimized record, which Record.parse held to its grammar, to OUTPUT or else to
# standard output.

require 'optparse'
require_relative 'lib/erx/native_syscall_fuzz'
require_relative 'lib/erx/qemu_cells'

root = File.expand_path('..', __dir__)
options = { accel: Erx::QemuCells::LOCAL_ACCELERATOR, cpus: 1, rounds: Erx::NativeSyscallFuzz::CORPUS_ROUNDS, jobs: 4, build: true }
seeded = false
output = nil
parser = OptionParser.new do |flags|
  flags.banner = 'Usage: ruby tools/syscall_fuzz_minimize.rb [--accel ACCEL] [--cpus N] [--rounds N] [--jobs N] ' \
                 '[--no-build] [--seeded] [--output OUTPUT] RECORD'
  flags.on('--accel ACCEL', %w[hvf tcg], 'The accelerator each replay boots under (hvf)') { |value| options[:accel] = value }
  flags.on('--cpus N', Integer, 'The CPUs each replay boots with (1)') { |value| options[:cpus] = value }
  flags.on('--rounds N', Integer, "The rounds each replay makes its calls in (#{options[:rounds]})") { |value| options[:rounds] = value }
  flags.on('--jobs N', Integer, 'Parallel build jobs (4)') { |value| options[:jobs] = value }
  flags.on('--no-build', 'Boot the kernel already built') { options[:build] = false }
  flags.on('--seeded', 'Replay on the kernel built with the seeded defect (NativeSyscallFuzz::KERNEL_SEED)') { seeded = true }
  flags.on('--output OUTPUT', 'Where the minimized record goes') { |value| output = value }
  flags.on('--help') { puts flags; exit 0 }
end
begin
  parser.parse!
  raise OptionParser::MissingArgument, 'RECORD' if ARGV.empty?
  raise OptionParser::NeedlessArgument, ARGV.drop(1).join(' ') if ARGV.size > 1
rescue OptionParser::ParseError => error
  Erx::Terminal.puts(error.message)
  exit 2
end
begin
  record = Erx::NativeSyscallFuzz::Record.parse(File.binread(ARGV.first))
  # OUTPUT is written once before the first boot, so a path it cannot take fails before the replays.
  File.write(output, '') if output
  minimal = Erx::NativeSyscallFuzz::Run.new(root: root, seeded: seeded).minimize(record, **options, log: ->(line) { Erx::Terminal.puts(line) })
  if output
    File.write(output, minimal.text)
  else
    $stdout.write(minimal.text)
  end
  Erx::Terminal.puts("#{ARGV.first}: #{record.size} calls minimized to #{minimal.size}")
rescue Erx::Error, SystemCallError => error
  Erx::Terminal.puts(error.message)
  exit 1
end

# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require_relative '../native_syscall_fuzz'
require_relative '../qemu_gate'

# The system-call fuzz campaign's landing smoke (docs/design-fiasco.md, "The system-call
# fuzz campaign"): the committed corpus replayed, then 60 seconds of fuzzing from one fixed
# seed under HVF on one CPU, so a tree's run makes the same calls each time. The landing
# gate runs it when test/guest/syscall_fuzz, tools/lib/erx/native_syscall_fuzz.rb, or the
# kernel's item transfer (fiasco/kernel/src/kern/l4_buf_iter.cpp, thread-ipc.cpp) changes;
# syscall_fuzz_full is the milestone gate's budget. A finding or a failure of the campaign
# fails the cell, with its lines as the suite's notes and each finding's record written
# under build/native-syscall-fuzz/findings.
seconds = 60
seed = 0x5ca1ab1e5eed
Erx::QemuGate.declare_suite(
  cells: Erx::QemuGate.suite_cells([1]),
  run: lambda do |context|
    outcome = Erx::NativeSyscallFuzz::Run.new(root: context.root)
                                          .call(accel: Erx::QemuGate::SUITE_ACCELERATOR, seconds: seconds, seed: seed,
                                                jobs: context.jobs, build: false,
                                                findings: File.join(context.root, 'build/native-syscall-fuzz/findings'))
    Erx::QemuGate.result({ Erx::QemuGate.suite_cells([1]).first => outcome.clean? ? 'passed' : 'failed' }, notes: outcome.verdicts)
  end
)

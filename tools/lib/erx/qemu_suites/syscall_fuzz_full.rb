# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require_relative '../native_syscall_fuzz'
require_relative '../qemu_gate'

# The system-call fuzz campaign at the milestone gate's budget (docs/design-fiasco.md, "The
# system-call fuzz campaign"): in each of three cells, HVF on 1 and 4 CPUs and TCG on 1,
# the committed corpus replayed, then 30 minutes of fuzzing from a fresh seed, which the
# notes name with every finding. Each finding's record is written under
# build/native-syscall-fuzz/findings, to be minimized (tools/syscall_fuzz_minimize.rb) and
# committed to the corpus. The
# cells boot one after another from one image, so the suite does not offload.
seconds = 30 * 60
cells = [[Erx::QemuGate::SUITE_ACCELERATOR, 1], [Erx::QemuGate::SUITE_ACCELERATOR, 4], [Erx::QemuGate::SMOKE_ACCELERATOR, 1]].freeze
Erx::QemuGate.declare_suite(
  cells: cells.map { |accel, cpus| "#{accel}-#{cpus}cpu" },
  run: lambda do |context|
    run = Erx::NativeSyscallFuzz::Run.new(root: context.root)
    findings = File.join(context.root, 'build/native-syscall-fuzz/findings')
    outcomes = cells.map do |accel, cpus|
      run.call(accel: accel, seconds: seconds, cpus: cpus, jobs: context.jobs, build: false, findings: findings)
    end
    Erx::QemuGate.result(outcomes.to_h { |outcome| [outcome.cell, outcome.clean? ? 'passed' : 'failed'] },
                         notes: outcomes.flat_map(&:verdicts))
  end
)

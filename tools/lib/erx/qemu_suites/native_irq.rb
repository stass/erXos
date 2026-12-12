# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require_relative '../native_irq'
require_relative '../qemu_gate'

# A device line and software objects through the readiness interface, under HVF
# at each CPU count (tools/lib/erx/native_irq.rb). Run raises on the first
# disagreement, which the gate reports as this suite failing. check_qemu builds the kernel before any suite runs,
# so this suite does not.
# Its multi-CPU cells run under TCG on a second host, so it declares offload (QemuGate::Suite);
# there the doorbell flood's ratio is measured, not judged (NativeIrq.flood_verdict), so such a
# cell is partial and its note gives the ratio: only an HVF cell judges the threshold.
cpus = [1, 4]
Erx::QemuGate.declare_suite(
  cells: Erx::QemuGate.suite_cells(cpus),
  offload: true,
  run: lambda do |context|
    run = Erx::NativeIrq::Run.new(root: context.root)
    ran = run.call(accels: [Erx::QemuGate::SUITE_ACCELERATOR], cpus: cpus, jobs: context.jobs, build: false,
                   placement: context.placement)
    cells = ran.transform_values { |cell| cell[:flood]&.judged == false ? 'partial' : 'passed' }
    Erx::QemuGate.result(cells, notes: ran.filter_map { |name, cell| "#{name}: #{cell[:flood]}" if cell[:flood] })
  end
)

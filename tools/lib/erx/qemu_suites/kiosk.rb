# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require_relative '../kiosk'
require_relative '../qemu_gate'

# The offline kiosk as an image package on its release medium (tools/lib/erx/kiosk.rb):
# the production image carries examples/dashboard at apps/dashboard.app of its system
# partition, the harness plays the firmware and boots it with a display under HVF, and
# the dashboard's screen equals the host's drawing of it at the minute it logged; the
# altered cell's package, its root hash flipped, is refused at its mount; the quotes cell
# shows every live quote fresh from an offline HTTPS fixture; the keyboard cell's key,
# typed through QMP on a usb-kbd behind qemu-xhci, reaches the display from the USB
# domain's input tree and is read from the dashboard's window; the front cell's program,
# started from rc on root's front grant, is shown over the dashboard while it lives and
# the dashboard again once it is killed; the runtime cell's two fixture sessions run the
# interpreter and BeamAsm as their packages declare, and the BeamAsm one's program is refused
# a JIT object; the svc cell's app serves its tree to root's session; the data cell's two
# apps each see only their own files under /data; and the band cells
# measure root's work beside an app that spins every scheduler it has, which its band keeps
# below root's. Every boot is under HVF, at one CPU.
# Its boots carry a display, which no remote host serves, so it does not
# declare offload. check_qemu builds the kernel before any suite runs, so this suite does
# not.
Erx::QemuGate.declare_suite(
  cells: [*['', Erx::Kiosk::ALTERED, Erx::Kiosk::QUOTES, Erx::Kiosk::FRONT, Erx::Kiosk::RUNTIME, Erx::Kiosk::SVC, Erx::Kiosk::KEYBOARD, Erx::Kiosk::DATA]
            .map { |suffix| "#{Erx::QemuGate.suite_cells([Erx::Kiosk::CPUS]).first}#{suffix}" },
          *Erx::QemuGate.suite_cells(Erx::Kiosk::BAND_CPUS).map { |cell| "#{cell}#{Erx::Kiosk::BAND}" }],
  run: lambda do |context|
    run = Erx::Kiosk::Run.new(root: context.root)
    Erx::QemuGate.result(run.call(jobs: context.jobs, build: false), notes: run.notes)
  end
)

# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require_relative '../qemu_gate'
require_relative '../wifi_virt'

# The WiFi domain on QEMU virt over the fake chip, under HVF at one CPU
# (tools/lib/erx/wifi_virt.rb): the test image's storage domain plays the card through a
# stand-in SDIO host, root's session writes /etc/wifi/wpa_supplicant.conf and sends
# `reconfigure`, the WiFi domain joins the scripted air's access point, the network
# domain takes the air's lease on wlan0, ping reaches the air's host and a UDP echo burst
# past the lend's credit comes back whole. Run raises on the first step the guest misses,
# which the gate reports as this suite failing. check_qemu builds the kernel before any
# suite runs, so this suite does not. The boot has a disk, so it declares no offload.
Erx::QemuGate.declare_suite(
  cells: Erx::WifiVirt::Run::CELLS.keys,
  run: ->(context) { Erx::QemuGate.result(Erx::WifiVirt::Run.new(root: context.root).call(build: false, jobs: context.jobs)) }
)

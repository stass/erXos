# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

# The device NIF's register layout over the virtio-pci peripherals' tables, placed by random
# regions (docs/design-virtio-pci.md, "Placing the clusters"). Seeds in
# tools/fuzz/device_region_resolve_fuzz.c's format: QEMU's placement for each of the three
# peripherals, its regions in BAR 4 and its MSI-X table in BAR 1; the notify region one byte
# long, shorter than its doorbell, which only the region's length check refuses; a region
# past its window; an absent region; two regions over each other; the table over a region;
# and each region in a BAR of its own.
REGION_ORDER = %i[common notify isr device].freeze
Region = Data.define(:bar, :offset, :length, :stride)
qemu = { common: Region.new(4, 0, 0x1000, 0), notify: Region.new(4, 0x3000, 0x1000, 4),
         isr: Region.new(4, 0x1000, 0x1000, 0), device: Region.new(4, 0x2000, 0x1000, 0) }.freeze
placement = lambda do |peripheral: 2, regions: qemu, sizes: [0, 0x1000, 0, 0, 0x4000, 0], table: [1, 0, 32]|
  kept_window, kept, kept_bytes = table
  [peripheral, 4, kept_window].pack('CCC') + sizes.pack('V6') +
    REGION_ORDER.map { |name| regions.fetch(name).then { |r| [r.bar, r.offset, r.length, r.stride].pack('CVVV') } }.join +
    [kept, kept_bytes].pack('Vv')
end
Erx::PackFuzz.declare_target(
  sources: ['otp/erts/emulator/nifs/erxos/erx_device_core.c'],
  includes: [*Erx::PackFuzz::INCLUDES, '.', 'build/gen', 'build/gen/include', 'otp/erts/emulator/nifs/erxos'],
  seeds: {
    'qemu-line' => placement.(peripheral: 0),
    'qemu-blk' => placement.(peripheral: 1),
    'qemu-net' => placement.call,
    'region-short' => placement.(regions: qemu.merge(notify: Region.new(4, 0x3000, 1, 4))),
    'region-past-window' => placement.(regions: qemu.merge(device: Region.new(4, 0x3800, 0x1000, 0))),
    'region-absent' => placement.(regions: qemu.merge(isr: Region.new(4, 0x1000, 0, 0))),
    'regions-over' => placement.(regions: qemu.merge(device: Region.new(4, 0, 0x1000, 0))),
    'table-over-region' => placement.(table: [4, 0x1000, 32]),
    'bars-apart' => placement.(regions: qemu.transform_values.with_index { |r, at| r.with(bar: at, offset: 0) },
                               sizes: [0x1000] * 4 + [0x4000, 0x1000], table: [5, 0, 32])
  }
)

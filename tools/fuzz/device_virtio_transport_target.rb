# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

# Virtio's negotiation over either transport against a device whose every answer is the
# input's. Seeds in tools/fuzz/device_virtio_transport_fuzz.c's format: an honest device of
# each transport; a status that never reads 0; a vector read back as VIRTIO_MSI_NO_VECTOR; a
# queue_size of 0 and one of 0x8000; queue_notify_off 0x8000 with a stride of 0x20000, whose
# product, 2^32, wraps in 32 bits to offset 0; and an odd stride.
VERSION_1 = 1 << 32
header = lambda do |pci:, queues: 2, length: 0x1000, stride: 4|
  [pci ? 1 : 0, queues, length, stride].pack('CCVV') + [128].pack('v') * queues
end
# Both feature words offered, then FEATURES_OK read back.
offers = [VERSION_1 & 0xffffffff, VERSION_1 >> 32, 0xf].pack('VVV')
mmio_queue = ->(size_max) { [0, size_max].pack('vv') }
pci_queue = ->(size_max, vector: 0, notify_off: 0) { [0, size_max, vector, notify_off].pack('vvvv') }
installs = [0, 0].pack('CC')
honest_mmio = header.(pci: false) + [2, 0].pack('VV') + offers + mmio_queue.(256) * 2 + installs
pci = lambda do |queues, stride: 4, config_vector: 0|
  header.(pci: true, stride: stride) + [0].pack('V') + [0].pack('C') + offers +
    [config_vector].pack('v') + queues + installs
end
Erx::PackFuzz.declare_target(
  sources: %w[erx_device_ledger.c erx_device_rules.c erx_device_sequencer.c erx_device_virtio_core.c
              erx_device_virtio_transport.c].map { |source| "otp/erts/emulator/nifs/erxos/#{source}" },
  includes: [*Erx::PackFuzz::INCLUDES, '.', 'otp/erts/emulator/nifs/erxos'],
  seeds: {
    'honest-mmio' => honest_mmio,
    'honest-pci' => pci.(pci_queue.(256) + pci_queue.(256, notify_off: 1)),
    'reset-sticks' => header.(pci: true) + [0x80].pack('V') * 4,
    'no-vector' => pci.(pci_queue.(256, vector: 0xffff) + pci_queue.(256), config_vector: 0xffff),
    'size-zero' => pci.(pci_queue.(0) + pci_queue.(256)),
    'size-large' => pci.(pci_queue.(0x8000) + pci_queue.(0x8000)),
    'wrap' => pci.(pci_queue.(256, notify_off: 0x8000) + pci_queue.(256, notify_off: 0x8000), stride: 0x20000),
    'odd-stride' => pci.(pci_queue.(256) + pci_queue.(256, notify_off: 1), stride: 3)
  }
)

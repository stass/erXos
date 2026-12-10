# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require_relative '../lib/erx/abi'
require_relative '../lib/erx/abi_record_layout'

# The serving core's reader of a client's record lane (tools/fuzz/file_lane_record_fuzz.c):
# a position's head of 248 bytes, its word, the word of a second look and its slot's bytes. Seeds are of the current
# record layout and version (abi/protocols/file.txt): a read, the same read with its cancel,
# and a write of four bytes.
schema = Erx::ABI::Model.validate(Erx::ABI::Sources.read(root: File.expand_path('../..', __dir__), architecture: 'aarch64'))
protocol = schema.protocols.find { |item| item.key?(:records) }
version = Erx::ABI::RecordLayout.of(protocol).fetch(:version)
position = ->(head, word, slot) { head.ljust(248, "\0") + [word, word | 1].pack('Q<Q<') + slot }
read = [3, version, 0, 3, 0, 64, 0].pack('vvVQ<Q<VV')
write = [4, version, 0, 3, 0, 4, 0].pack('vvVQ<Q<VV')
Erx::PackFuzz.declare_target(
  sources: ['liberx/erx_file_lane.c', 'liberx/erx_file_record.c', 'liberx/erx_utf8.c',
            'build/gen/liberx/generated/file_record.c'],
  seeds: {
    'read' => position.call(read, 2, ''),
    'cancelled' => position.call(read, 3, ''),
    'write' => position.call(write, 2, 'abcd')
  }
)

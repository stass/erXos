# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

# The client core's reader of a server's record lane (tools/fuzz/file_lane_reply_fuzz.c):
# the position of the reply to a read of 64 bytes, its head of 248 bytes, its word and its
# slot's bytes. Seeds: four bytes read, EIO, and a reply of an older generation.
position = ->(head, word, slot) { head.ljust(248, "\0") + [word].pack('Q<') + slot }
Erx::PackFuzz.declare_target(
  sources: ['liberx/erx_file_lane.c', 'liberx/erx_file_record.c', 'liberx/erx_utf8.c',
            'build/gen/liberx/generated/file_record.c'],
  seeds: {
    'data' => position.call([0, 0, 4, 0].pack('l<VVV'), 2, 'abcd'),
    'eio' => position.call([5, 0].pack('l<V'), 2, ''),
    'stale' => position.call([0, 0, 4, 0].pack('l<VVV'), 0, 'abcd')
  }
)

# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

# The client core's look at a server's record lane (tools/fuzz/file_client_fuzz.c): the
# position of the reply to a program's read of 64 bytes, its head of 248 bytes, its word and
# its slot's bytes, written at its work entry and again at its wait entry once it is held.
# Seeds: four bytes read, EIO, held, more bytes than asked and a reply of an older generation.
position = ->(head, word, slot) { head.ljust(248, "\0") + [word].pack('Q<') + slot }
Erx::PackFuzz.declare_target(
  sources: ['liberx/erx_file_client.c', 'liberx/erx_file_core.c', 'liberx/erx_file_serve.c', 'liberx/erx_file_lane.c',
            'liberx/erx_file_reserve.c', 'liberx/erx_avl.c', 'liberx/erx_file_desc.c', 'liberx/erx_resolve.c', 'liberx/release_fs.c',
            'liberx/erx_tmp_tree.c', 'liberx/erx_file_record.c', 'liberx/erx_utf8.c',
            'build/gen/liberx/generated/file_record.c'],
  includes: %w[include liberx],
  seeds: {
    'data' => position.call([0, 0, 4, 0].pack('l<VVV'), 2, 'abcd'),
    'eio' => position.call([5, 0].pack('l<V'), 2, ''),
    'held' => position.call([-2, 0].pack('l<V'), 2, ''),
    'past' => position.call([0, 0, 65, 0].pack('l<VVV'), 2, 'a' * 65),
    'stale' => position.call([0, 0, 4, 0].pack('l<VVV'), 0, 'abcd')
  }
)

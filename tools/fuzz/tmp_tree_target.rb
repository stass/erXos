# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

# /tmp's tree over hostile requests, in tools/fuzz/tmp_tree_fuzz.c's format: a
# cap byte, then each request's operation byte (erx_tmp_op's
# order) and the bytes its fields take. Seeds: a file made, written, read,
# truncated, closed and removed; directories made, moved below themselves,
# linked, listed and removed; names and a device the tree refuses; and a
# write past a small cap.
make = ->(what, dir, name, text: 0, target: 0) { [5, what, dir, name, 0, 3, 0, text, target] }
Erx::PackFuzz.declare_target(
  sources: ['liberx/erx_tmp_tree.c', 'liberx/erx_file_reserve.c', 'liberx/erx_avl.c'],
  seeds: {
    'file' => [4, *make.call(0, 0, 0), 7, 0, 0, 5, 0x41, 6, 0, 0, 5,
               10, 1, 0, 1, 0x08, 0, 3, 0, 0, 14, 0, 11, 0, 0, 0, 0].pack('C*'),
    'directories' => [4, *make.call(1, 0, 0), *make.call(1, 1, 1), 12, 0, 0, 2, 2,
                      *make.call(2, 0, 2), *make.call(3, 0, 1, target: 3), 3, 0, 1, 0,
                      8, 0, 1, 4, 12, 1, 1, 0, 0, 11, 1, 1, 1, 0].pack('C*'),
    'names' => [4, 0, 0, 3, 0, 0, 6, *make.call(0, 0, 9), *make.call(4, 0, 0)].pack('C*'),
    'cap' => [1, *make.call(0, 0, 0), 7, 0, 0, 3, 0x42].pack('C*')
  }
)

# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

# liberx's conversion of a native program's listing page into getdents64's records
# (liberx/program/dirent.c) over hostile pages, in tools/fuzz/erx_prog_dirent_fuzz.c's
# format: the output buffer's length as two bytes, little-endian, then the page. Seeds: a
# page of two entries, one of a 255-byte name, a mount entry at 2^62 + 1, the empty page, an
# entry cut short, a name's length past the page, a name holding a NUL, an offset past
# OFF_MAX, and a buffer one byte short of the records.
packed = lambda do |name, offset: 1, type: 8, length: name.bytesize|
  [0, 0, 7, offset, type, length].pack('CVQ<Q<CS<') + name.b
end
two = packed.call('a', offset: 1) + packed.call('bc', offset: 2)
buffer = ->(bytes) { [bytes].pack('S<') }
Erx::PackFuzz.declare_target(
  sources: %w[liberx/program/dirent.c],
  includes: [*Erx::PackFuzz::INCLUDES, '.'],
  seeds: {
    'two-entries' => buffer.call(2048) + two,
    'longest-name' => buffer.call(2048) + packed.call('n' * 255),
    'mount-entry' => buffer.call(2048) + packed.call('tmp', offset: (1 << 62) + 1, type: 4),
    'empty-page' => buffer.call(2048),
    'cut-short' => buffer.call(2048) + two[0, 30],
    'length-past-page' => buffer.call(2048) + packed.call('abc', length: 9),
    'nul-in-name' => buffer.call(2048) + packed.call("a\0b"),
    'offset-past-off-max' => buffer.call(2048) + packed.call('a', offset: 1 << 63),
    'buffer-one-short' => buffer.call(47) + two
  }
)

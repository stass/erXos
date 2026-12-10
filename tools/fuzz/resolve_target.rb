# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

# The path resolver over hostile paths, link texts and walk replies, in
# tools/fuzz/resolve_fuzz.c's format: a selector byte (bit 0: the narrowed
# table; bit 1: the working directory a/b/c; bits 2-3: the operation;
# bits 4-5: FOLLOW and WILLBEDIR), the path's length (two bytes, little
# endian) and the path, then the replies. Seeds: a lookup through the bind
# at /a, one into the nofollow entry, a trailing-slash create, a path of
# dots, a link to itself followed until eloop (the loop the target
# reports when the link bound is gone), and a link to "/" in the narrowed
# table, after which a second link reply must be refused.
path_seed = lambda do |selector, path, replies = ''.b|
  [selector, path.bytesize].pack('Cv') + path.b + replies.b
end
Erx::PackFuzz.declare_target(
  sources: ['liberx/erx_resolve.c', 'liberx/erx_utf8.c'],
  seeds: {
    'bind' => path_seed.call(0b010000, '/a/c/d', "\x02\x00\x00\x00"),
    'nofollow' => path_seed.call(0b010000, '/a/b/l/x', "\x01\x01\x00"),
    'slash' => path_seed.call(0b100100, 'n/', "\x00\x01"),
    'dots' => path_seed.call(0b000010, '../../x/./y/..', ''),
    'loop' => path_seed.call(0b010000, '/q/l', ''),
    # In the narrowed table, a link at /a/l whose text is "/" ends in the empty root, after which a reply is refused.
    'misuse' => path_seed.call(0b010001, '/a/l', "\x01\x01\x00\x07///////")
  }
)

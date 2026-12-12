# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

# Fuzz target "the serving core's step" (docs/design-file-requests.md, the fuzz
# targets' table): records from three clients through their lanes, with the
# stand-in owner's answers, fills, change reports and drops of resident nodes
# between them, checked against the owner's tree
# (tools/fuzz/file_serving_core_fuzz.c). An event is its kind's byte and then a
# byte for each field its kind reads. The seeds: a grant on the root filled
# whole and read through the core; and the same with the file rewritten and
# reported, then a read through the core open made before the change, the change
# in the answer to a getattr the owner answers.
grant = [0, 0, 0, 1]                           # lane 0, rooted at the root, read-write
getattr = [2, 0, 0, 0, 0, 1, 2]                # lane 0: getattr through grant 0 of "c"
# The owner answers the first record pending: fills of the root, whole, and of
# "c", the file, its first two pages.
fill = [3, 0, 0, 0, 2, 0, 0x0b, 3, 0x0b]
core_open = [2, 0, 1, 0, 0, 1, 2, 0, 0]        # open "c" for reading
read = [2, 0, 2, 0, 3, 20]                     # read 1060 bytes at 183
# A getattr through a directory not filled, which the owner answers.
owner_bound = [2, 0, 0, 0, 0, 2, 0, 0]
rewrite = [3, 0, 0, 1, 2, 40, 0]               # "c" rewritten, 1920 bytes, reported
seed = ->(*events) { events.flatten.pack('C*') }
Erx::PackFuzz.declare_target(
  sources: ['liberx/erx_file_serve.c', 'liberx/erx_file_core.c', 'liberx/erx_file_lane.c', 'liberx/erx_file_client.c', 'liberx/erx_file_reserve.c',
            'liberx/erx_avl.c', 'liberx/erx_file_record.c',
            'liberx/erx_utf8.c', 'build/gen/liberx/generated/file_record.c'],
  includes: %w[include liberx test/fixtures],
  seeds: {
    'filled-and-read' => seed.call(grant, getattr, fill, getattr, core_open, read),
    'rewritten-under-an-open' => seed.call(grant, getattr, fill, core_open, owner_bound, rewrite, read, getattr)
  }
)

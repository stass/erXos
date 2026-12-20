# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

# Fuzz target "an owner's tables" (docs/design-file-requests.md, the fuzz targets'
# table): the serving core's grant and open rows (tools/fuzz/file_serve_fuzz.c), four
# bytes an event. The seeds are the two planted from the rung-3 owner's target
# (tools/fuzz/erx_fs_owner.rb): a grant used by its number alone from another domain,
# and an open used in another domain's table; a grant taken back with an open in flight; and a grant asked
# for a domain whose lane could not come up, every lane index held by an ended lane with a record in flight
# (a fuzz finding, minimized), which must make nothing.
event = ->(kind, domain, a, b) { [kind, domain, a, b].pack('C4') }
grant = event.call(0, 0, 1, 0)
lane_end = event.call(4, 0, 0, 0)
open = event.call(2, 0 * 3 + 0 + 3, 1, 1)
Erx::PackFuzz.declare_target(
  sources: ['liberx/erx_file_serve.c', 'liberx/erx_file_core.c', 'liberx/erx_file_lane.c', 'liberx/erx_file_client.c', 'liberx/erx_file_reserve.c',
            'liberx/erx_avl.c', 'liberx/erx_file_desc.c', 'liberx/erx_resolve.c', 'liberx/release_fs.c', 'liberx/erx_tmp_tree.c', 'liberx/erx_file_record.c',
            'liberx/erx_utf8.c', 'build/gen/liberx/generated/file_record.c'],
  includes: %w[include liberx test/fixtures],
  seeds: {
    'grant-by-number-alone' => grant + event.call(2, 1, 0, 0) + event.call(2, 2, 0, 0),
    'open-in-another-domain' => grant + open + event.call(3, 0, 0, 1) + event.call(2, 7, 1, 0),
    'grant-taken-back' => grant + open + event.call(1, 0, 0, 0) + event.call(3, 0, 0, 1),
    'grant-with-no-lane' => (0..3).map { |a| grant + event.call(2, 0, a, 0) + lane_end }.join + grant
  }
)

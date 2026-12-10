# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

module Erx
  module ChokepointRules
    # A pair of record lanes' two ends: the one reader and writer of a
    # record lane (docs/design-domains.md, "Record lanes"), its private
    # records, and its host test driver, which explores every state of a
    # position.
    FILE_LANE = 'liberx/erx_file_lane.c'
    FILE_LANE_IMPL = 'liberx/erx_file_lane_impl.h'
    FILE_LANE_DRIVER = 'test/fixtures/file_lane_driver.c'
    FILE_LANE_ENDS = %w[erx_file_lane_client erx_file_lane_server].freeze
    # The record decoder's two passes, which leave a record half decoded between them.
    FILE_RECORD = 'liberx/erx_file_record.c'
    FILE_RECORD_PASSES = 'liberx/erx_file_record_passes.h'

    declare_group(
      unchecked_objects: [FILE_LANE, FILE_LANE_IMPL],
      rules: [
        # Only a core's lane reader reads a record lane and only its file
        # thread writes one (docs/design-domains.md, "Record lanes"). Every
        # other file holds an end only as an incomplete type, so its lanes
        # and its positions' states are reached only through the end's
        # calls: a second reader of a lane's words, or a writer of a
        # position's state beside the ends' own, does not compile without
        # the private header or the record's definition, which this rule
        # keeps to the lane's file and its driver. It cannot see a file
        # that reads the lanes' memory through the area its caller mapped,
        # by the erx_file_area_t it handed the end: that residual is the
        # domain library's mapping's, as the funnel lane's is.
        Chokepoints::Forbidden.new(
          name: 'file-lane-ends',
          rule: "only #{FILE_LANE}, the one reader and writer of a pair of record lanes, and its host test " \
                "driver include #{FILE_LANE_IMPL}, and no other file names struct #{FILE_LANE_ENDS.join(' or ')} " \
                "but to refer to it; only #{FILE_RECORD} and #{FILE_LANE} include #{FILE_RECORD_PASSES}, " \
                'whose passes leave a record half decoded between them',
          design: 'docs/design-domains.md#record-lanes',
          scope: Chokepoints::Scope.new(own: true, extra: []),
          pattern: Regexp.union(include_of(FILE_LANE_IMPL), include_of(FILE_RECORD_PASSES), record_use(*FILE_LANE_ENDS)),
          sites: [Chokepoints::Site.new(glob: FILE_LANE,
                                        permits: Regexp.union(include_of(FILE_LANE_IMPL), include_of(FILE_RECORD_PASSES))),
                  Chokepoints::Site.new(glob: FILE_RECORD, permits: include_of(FILE_RECORD_PASSES)),
                  Chokepoints::Site.new(glob: FILE_LANE_DRIVER, permits: include_of(FILE_LANE_IMPL)),
                  Chokepoints::Site.new(glob: FILE_LANE_IMPL, permits: record_use(*FILE_LANE_ENDS))],
          seed: { 'liberx/erx_file_core.c' => "#include \"erx_file_lane_impl.h\"\n",
                  'liberx/erx_file_thread.h' => "#include \"erx_file_record_passes.h\"\n",
                  'tools/fuzz/file_lane_record_fuzz.c' => "#include <liberx/ERX_FILE_LANE_IMPL.H>\n",
                  'liberx/erx_file_thread.c' => "struct erx_file_lane_server { int position; };\n",
                  'test/fixtures/file_core_driver.c' => "typedef struct erx_file_lane_client { int dropped; } other_t;\n" }
        )
      ]
    )
  end
end

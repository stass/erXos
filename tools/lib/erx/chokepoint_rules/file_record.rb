# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

module Erx
  module ChokepointRules
    declare_group(
      none: 'the file record decoder walks a generated table (liberx/generated/file_record.c) over its arguments ' \
            'alone: include/erx/file_record.h (generated) is its interface, include/erx/utf8.h a helper and ' \
            'include/erx/shm.h its one read of a slot, its two passes in liberx/erx_file_record_passes.h are for ' \
            'it and the record lane reader ' \
            'alone (file_lane.rb keeps them there), it allocates nothing, and no design names a rule of the ' \
            'form only the decoder may do something',
      unchecked_objects: %w[liberx/erx_file_record.c liberx/erx_file_record_passes.h liberx/generated/file_record.c]
    )
  end
end

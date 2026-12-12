# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

module Erx
  module ChokepointRules
    declare_group(
      none: "the session's file core is a pure state machine: include/erx/file_core.h is its whole interface, " \
            'its records in liberx/erx_file_core_impl.h are for the core and its host test driver, it reads ' \
            "only its arguments, its block and the areas its caller maps, decodes through erx_file_record's " \
            'decoder alone, and no design names a rule of the form only the core may do something; ' \
            "its reserve and cell sets (include/erx/file_reserve.h) and its balanced tree (liberx/erx_avl.h), " \
            "which /tmp's tree shares, are pure functions of their arguments and the pages handed to them",
      unchecked_objects: %w[liberx/erx_file_core.c liberx/erx_file_core_impl.h liberx/erx_file_serve.c liberx/erx_file_client.c
                            liberx/erx_file_desc.c
                            liberx/erx_file_reserve.c liberx/erx_avl.c liberx/erx_avl.h]
    )
  end
end

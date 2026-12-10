# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

module Erx
  module ChokepointRules
    declare_group(
      none: "/tmp's tree is a pure state machine with no private header: include/erx/tmp_tree.h is its " \
            'whole interface, it reads only its arguments and the pages its caller hands it, and no design ' \
            'names a rule of the form only the tree may do something',
      unchecked_objects: %w[liberx/erx_tmp_tree.c]
    )
  end
end

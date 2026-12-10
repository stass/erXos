# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

module Erx
  module ChokepointRules
    declare_group(
      none: 'it is a pure state machine with no private header: include/erx/resolve.h and include/erx/utf8.h ' \
            'are its whole interface, it reads only its arguments and allocates nothing, and no design ' \
            'names a rule of the form only the resolver may do something',
      unchecked_objects: %w[liberx/erx_resolve.c liberx/erx_utf8.c]
    )
  end
end

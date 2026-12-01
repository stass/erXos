# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

module Erx
  module ChokepointRules
    declare_group(none: 'a pure function of a run, a slot and a mask, with no private header and no effect: ' \
                        'include/erx/core/seat.h defines the run its callers hold')
  end
end

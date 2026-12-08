# SPDX-License-Identifier: BSD-2-Clause
# Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
# frozen_string_literal: true

# The work tracker's core: the rules in track.dl, run by Strata, over a
# store of facts and over facts read fresh from git and a project adapter
# at every run (README.md). Strata is found through require, so the caller
# puts its lib directory on the load path.

require "strata"

# The work tracker. Errors are Track::Error; the command maps a Refusal to
# exit status 1 and a UsageError to 2.
module Track
end

require_relative "track/errors"
require_relative "track/times"
require_relative "track/escape"
require_relative "track/world"
require_relative "track/rules"
require_relative "track/adapter"
require_relative "track/git"
require_relative "track/store"
require_relative "track/edits"
require_relative "track/view"
require_relative "track/cli"

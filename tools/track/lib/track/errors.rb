# SPDX-License-Identifier: BSD-2-Clause
# Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
# frozen_string_literal: true

module Track
  # Every failure the tracker reports. Its message is one or more lines,
  # each a complete statement of one thing that is wrong.
  class Error < StandardError
    def status = 1
  end

  # The tracker refuses: the store, a write, git or the adapter is at
  # fault. Nothing was written.
  class Refusal < Error; end

  # The command line is malformed: an unknown command, relation or
  # column, a value of the wrong form, a drop without its subject.
  class UsageError < Error
    def status = 2
  end
end

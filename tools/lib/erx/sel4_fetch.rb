# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require_relative 'error'
require_relative 'side_lock'

module Erx
  # `tools/erx fetch --sel4` (docs/design-bench.md, "seL4 Microkit's guest"): the seL4
  # Microkit SDK that seL4 Microkit's guest in the benchmark comparison is built with,
  # fetched on demand and by nothing else, so neither a default fetch nor a --cache fetch
  # downloads it. Its own lock (SideLock), bench/sel4/deps.lock, pins the SDK's release
  # archive for macOS on AArch64 by its SHA-256, and nothing else; the fetch unpacks only
  # the members the build uses (the `microkit` tool and one board's configuration),
  # through the checks every pinned tar archive passes, under build/sel4-sources, a root of its own, so its id never replaces a
  # source of erXos's deps.lock.
  #
  # The SDK carries the seL4 kernel, GPL-2.0, prebuilt: it is a test tool whose files no
  # erXos code reads, and its kernel and loader enter no erXos image.
  module Sel4Fetch
    LABEL = 'sel4'
    LOCK = 'bench/sel4/deps.lock'
    WORKSPACE = 'build/sel4-sources'
    SDK = 'microkit-sdk'

    module_function

    # Fetches the SDK; cache is another checkout's build/sel4-sources/build/downloads.
    # Returns the lines that say what was done.
    def fetch(root:, runner:, cache: nil)
      SideLock.fetch(lock(root: root, runner: runner), root: root, label: LABEL, cache: cache)
    end

    # The lock's sources over the workspace; refuses a lock that pins anything but the
    # SDK's archive.
    def lock(root:, runner:)
      dependencies = SideLock.dependencies(root: root, runner: runner, lock: LOCK, workspace: WORKSPACE, label: LABEL)
      pinned = dependencies.sources.map { |source| [source.fetch('id'), source.fetch('kind')] }
      return dependencies if pinned == [[SDK, 'tar']]

      raise Error, "#{LOCK} pins #{pinned.map { |id, kind| "#{id} (#{kind})" }.join(', ')}; it pins #{SDK} (tar) alone"
    end
  end
end

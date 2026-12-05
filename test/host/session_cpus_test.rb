# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require_relative '../../tools/lib/erx/platform'
require_relative '../../tools/lib/erx/manifest_frontend'

# Root's session spans every CPU of the board. A program's sched_setaffinity narrows its
# thread within its domain's CPU set and is refused outside it (docs/design-runtime.md,
# "Affinity"), and a session's programs run in its domain, so a session whose grant held
# one CPU refused every pin to another: erx_peer_bench's posix run stopped at its first
# cross-CPU cell with "a thread could not be pinned". The set widens nothing else: the
# share's capacity, under one CPU, still gives a run of one seat, so an unpinned thread
# sits on CPU 0 as before.
class SessionCpusTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)

  def test_root_s_session_grant_spans_the_board_s_cpus
    %w[qemu-virt raspi4b].each do |name|
      platform = Erx::Platform.load(root: ROOT, name: name)
      records = Erx::Manifest::Frontend.read(platform.manifest_source(ROOT)).records
      limits = named(records, 'limits', records.fetch('session').find { |row| row.name == 'system' }.reference('limits'))
      share = named(records, 'share', limits.reference('grant'))
      cpus = platform.record.fetch('cpuset')
      assert_equal cpus, share.decimal('cpuset') & cpus, "#{name}: root's session's share #{share.name} leaves out CPUs"
    end
  end

  private

  # The record of kind a reference such as @limits.session names.
  def named(records, kind, reference)
    records.fetch(kind).find { |row| "@#{kind}.#{row.name}" == reference } or flunk("no #{reference}")
  end
end

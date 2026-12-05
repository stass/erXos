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
# cross-CPU cell with "a thread could not be pinned". The set is also what the session's
# ERTS reports as logical_processors, so that counts every CPU; its schedulers follow the
# share's run instead, which its rate, 9 ms in every 10 ms, keeps at one seat, so an
# unpinned thread sits on CPU 0.
class SessionCpusTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)

  def test_root_s_session_grant_spans_the_board_s_cpus
    %w[qemu-virt raspi4b].each do |name|
      platform = Erx::Platform.load(root: ROOT, name: name)
      records = Erx::Manifest::Frontend.read(platform.manifest_source(ROOT)).records
      session = named(records, 'session', 'system')
      limits = referenced(records, 'limits', session.reference('limits'))
      share = referenced(records, 'share', limits.reference('grant'))
      cpus = platform.record.fetch('cpuset')
      assert_equal cpus, share.decimal('cpuset') & cpus, "#{name}: root's session's share #{share.name} leaves out CPUs"
    end
  end

  private

  # The record of kind with the name, or a failure naming what is missing.
  def named(records, kind, name)
    records.fetch(kind, []).find { |row| row.name == name } or flunk("no #{kind} #{name}")
  end

  # The record of kind a reference such as @limits.session names.
  def referenced(records, kind, reference)
    prefix = "@#{kind}."
    flunk("#{reference} is not a reference to a #{kind}") unless reference.start_with?(prefix)
    named(records, kind, reference.delete_prefix(prefix))
  end
end

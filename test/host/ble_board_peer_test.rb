# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require 'open3'
require 'tmpdir'
require_relative '../../tools/lib/erx/runner'
require_relative '../../tools/lib/erx/bumble'

# The reads of test/bt/board_peer.py on a link with no key, in Bumble's environment
# (Erx::Bumble) against test/bt/board_peer_test.py's stand-in for the board: a characteristic
# declared open reads its value, one above open answers Insufficient Authentication, and
# anything else fails. The seeded fault is the peer ignoring the level, which the
# stand-in's protected characteristics must catch.
class BleBoardPeerTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)
  PEER = File.join(ROOT, 'test/bt/board_peer.py')
  DRIVER = File.join(ROOT, 'test/bt/board_peer_test.py')
  LEVEL_LINE = 'level = self.levels.get(label(service, characteristic), OPEN)'
  DEADLINE = '120'

  def drive(peer)
    runner = Erx::Runner.new(owner_root: ROOT, log_dir: File.join(ROOT, 'build/logs'))
    Erx::Bumble.use(root: ROOT, runner: runner) do |environment|
      _output, errors, status = Open3.capture3('gtimeout', '-k', '10', DEADLINE, *environment.argv(DRIVER, peer), stdin_data: '')
      [status.success?, errors]
    end
  end

  def test_reads_are_judged_by_the_declared_level
    ok, errors = drive(PEER)
    assert ok, errors
  end

  def test_a_peer_that_ignores_the_level_fails_on_a_protected_characteristic
    Dir.mktmpdir('board-peer') do |directory|
      seeded = File.join(directory, 'board_peer.py')
      source = File.read(PEER)
      assert_includes source, LEVEL_LINE
      File.write(seeded, source.sub(LEVEL_LINE, 'level = OPEN'))
      ok, errors = drive(seeded)
      refute ok
      assert_includes errors, 'refused at its level'
    end
  end
end

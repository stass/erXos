# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require 'open3'
require 'tmpdir'
require_relative '../fixtures/erlang_build'

# Runs test/erlang/erx_cmd_fsck_tests.erl, the EUnit cases of the command shell's
# `fsck_fat` and `fsck` (docs/design-fsck-fat.md, "Host tests"), over FAT images
# test/erlang/erx_fat_damage.erl lays out, against the erx_shell and erx_fat
# applications compiled from source with warnings as errors on stock's emulator
# (ERX_ERL and ERX_ERLC, which make check supplies).
class ErxCmdFsckTest < Minitest::Test
  # The applications the commands run in, compiled whole (ErlangBuild), and the cases.
  APPLICATIONS = %w[erx erx_fat erx_shell].freeze
  TESTS = %w[test/erlang/erx_test_dir.erl test/erlang/erx_fat_damage.erl test/erlang/erx_cmd_fsck_tests.erl].freeze

  def test_fsck_cases_pass_under_eunit
    Dir.mktmpdir('erx-cmd-fsck-test') do |work|
      ErlangBuild.compile(work, applications: APPLICATIONS, tests: TESTS)

      output, status = ErlangBuild.capture_eunit('gtimeout', '-k', '10', '300', ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                                                 '-eval', ErlangBuild.eunit_eval('erx_cmd_fsck_tests'),
                                                 chdir: work, stdin_data: '')
      assert status.success?, output
    end
  end
end

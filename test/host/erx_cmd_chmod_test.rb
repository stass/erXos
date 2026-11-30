# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require 'open3'
require 'tmpdir'
require_relative '../fixtures/erlang_build'

# Runs test/erlang/erx_cmd_chmod_tests.erl, the EUnit cases of the command
# shell's `chmod`: its modes against FreeBSD's setmode(3) and the lines it
# runs over a scratch directory (docs/design-shell.md, "Text commands"),
# against the erx_shell application compiled from source with warnings as
# errors on stock's emulator (ERX_ERL and ERX_ERLC, which make check supplies).
class ErxCmdChmodTest < Minitest::Test
  APPLICATIONS = %w[erx erx_shell].freeze
  TESTS = %w[test/erlang/erx_test_dir.erl test/erlang/erx_cmd_chmod_tests.erl].freeze

  def test_chmod_cases_pass_under_eunit
    Dir.mktmpdir('erx-cmd-chmod-test') do |work|
      ErlangBuild.compile(work, applications: APPLICATIONS, tests: TESTS)

      output, status = ErlangBuild.capture_eunit('gtimeout', '-k', '10', '300', ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                                                 '-eval', ErlangBuild.eunit_eval('erx_cmd_chmod_tests'),
                                                 chdir: work, stdin_data: '')
      assert status.success?, output
    end
  end
end

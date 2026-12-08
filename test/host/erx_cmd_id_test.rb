# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require 'fileutils'
require 'tmpdir'
require_relative '../fixtures/erlang_build'

# Runs test/erlang/erx_cmd_id_tests.erl, the EUnit cases of the command
# shell's `id` and `whoami` and of the session's identity they read
# (docs/design-authority-ux.md, "Identity"), against the erx and erx_shell
# applications compiled from source with warnings as errors on stock's
# emulator (ERX_ERL and ERX_ERLC, which make check supplies), and plants
# the faults the design names for them.
class ErxCmdIdTest < Minitest::Test
  APPLICATIONS = %w[erx erx_shell].freeze
  TESTS = %w[test/erlang/erx_cmd_id_tests.erl].freeze
  IDENTITY = 'erlang/apps/erx/src/erx_identity.erl'
  WHOAMI = 'erlang/apps/erx_shell/src/erx_cmd_whoami.erl'
  # The text of one case's report, up to the next case's name: what a seeded fault's
  # failure must show within the case it is aimed at.
  CASE_BODY = '(?:(?!erx_cmd_id_tests: |erx_cmd_id_tests:\d+: ).)*?'
  SHELL_APP_SRC = 'erlang/apps/erx_shell/src/erx_shell.app.src'
  ROOT = File.expand_path('../..', __dir__)

  def test_id_cases_pass_under_eunit
    output, status = eunit
    assert status.success?, output
  end

  # Seeded fault: the principal's name read from USER, which anything may set. The
  # named case's own assertion fails, not a crash before it.
  def test_a_name_read_from_user_is_caught
    output, status = eunit(IDENTITY => seeded(IDENTITY, 'name => login(Node),',
                                              'name => list_to_binary(os:getenv("USER")),'))
    refute status.success?, output
    assert_match(/-user_and_logname_change_nothing_test_\/0-fun-\d+-\.\.\.\S*\s*\*failed\*#{CASE_BODY}assertEqual/m,
                 output)
  end

  # Seeded fault: a command named for UNIX's user switching, well formed, joins the
  # catalog (whoami's module declaring `groups`); the catalog case's not_found
  # assertion catches it.
  def test_a_user_switching_command_in_the_catalog_is_caught
    output, status = eunit(WHOAMI => seeded(WHOAMI, '-erx_command(whoami).', '-erx_command(groups).'))
    refute status.success?, output
    assert_match(/user_switching_and_ownership_are_not_commands_test\.\.\.\S*\s*\*failed\*#{CASE_BODY}assertEqual/m,
                 output)
  end

  private

  def seeded(path, anchor, replacement)
    text = File.read(File.join(ROOT, path))
    assert_equal 1, text.scan(anchor).size, "#{path} has no single #{anchor.strip} to seed"
    text.sub(anchor) { replacement }
  end

  def eunit(seeded = {})
    Dir.mktmpdir('erx-cmd-id-test') do |work|
      ErlangBuild.compile(work, applications: APPLICATIONS, tests: TESTS, replaced: seeded)
      # The catalog is read from erx_shell's loaded metadata, which the host build
      # writes no application file for: its .app.src beside the beams.
      FileUtils.cp(File.join(ROOT, SHELL_APP_SRC), File.join(work, 'erx_shell.app'))
      ErlangBuild.capture_eunit('gtimeout', '-k', '10', '120', ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                                '-eval', ErlangBuild.eunit_eval('erx_cmd_id_tests'),
                                chdir: work, stdin_data: '')
    end
  end
end

# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require 'open3'
require 'tmpdir'
require_relative '../fixtures/erlang_build'

# Runs the EUnit cases of the system console's login (test/erlang/erx_console_login_tests.erl):
# a login session that timed out starts again within a start row's default restart intensity,
# and the line from boot holds no shell before root's session takes it, drops what is typed
# with one line saying so, and starts the system shell from the menu's `s` or as the rescue,
# which only a login by a system-shell principal gets.
# They compile from source with warnings as errors on stock's emulator (ERX_ERL and ERX_ERLC,
# which make check supplies). Each seeded fault breaks one decision of erx_console_boot and
# must fail the console case that guards it, not only the core's own test.
class ErxConsoleLoginTest < Minitest::Test
  APPLICATIONS = %w[erx erx_files erx_domain erx_session].freeze
  TESTS = %w[test/erlang/erx_console_login_tests.erl].freeze
  CORE = 'erlang/apps/erx/src/erx_console_boot.erl'
  # Each seeded fault: the clause it replaces, its replacement, and the case that must fail.
  SEEDS = {
    shell_at_boot: ['start(_Shell, true) -> {none, {held, quiet}}.', 'start(Shell, true) -> {Shell, open}.',
                    'no_shell_runs_before_roots_session_takes_the_line'],
    input_read: ['typed({held, quiet}) -> {drop_and_tell, {held, told}};', 'typed({held, quiet}) -> {read, open};',
                 'input_before_roots_session_is_dropped_and_said_once'],
    no_menu_shell: ['system_shell({held, _Told}) -> {start, open}.', 'system_shell({held, Told}) -> {none, {held, Told}}.',
                    'the_menus_s_starts_the_system_shell'],
    rescue_without_facet: ['false -> none', 'false -> shell',
                           'a_login_without_the_system_shell_facet_gets_no_rescue']
  }.freeze

  def test_login_cases_pass_under_eunit
    output, status = eunit
    assert status.success?, output
    assert_match(/passed/, output)
  end

  def test_a_shell_started_at_boot_fails = assert_seed_fails(:shell_at_boot)

  def test_input_read_before_roots_session_fails = assert_seed_fails(:input_read)

  def test_a_menu_s_that_starts_no_shell_fails = assert_seed_fails(:no_menu_shell)

  def test_a_rescue_regardless_of_the_facet_fails = assert_seed_fails(:rescue_without_facet)

  private

  def assert_seed_fails(name)
    clause, seeded, guard = SEEDS.fetch(name)
    source = File.read(File.join(ErlangBuild::ROOT, CORE))
    assert_equal 1, source.scan(clause).size, "#{CORE} no longer holds #{clause.inspect} once"
    output, status = eunit(replaced: { CORE => source.sub(clause, seeded) })
    refute status.success?, output
    assert_match(/#{guard}\S*\.\.\.\*failed\*/, output)
  end

  def eunit(replaced: {})
    Dir.mktmpdir('erx-console-login-test') do |work|
      ErlangBuild.compile(work, applications: APPLICATIONS, tests: TESTS, replaced: replaced)
      eval = ErlangBuild.eunit_eval('[erx_console_login_tests]')
      ErlangBuild.capture_eunit('gtimeout', '-k', '10', '180', ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                                '-eval', eval, chdir: work, stdin_data: '')
    end
  end
end

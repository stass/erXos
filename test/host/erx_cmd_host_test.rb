# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require 'open3'
require 'tmpdir'
require_relative '../fixtures/erlang_build'

# Runs the EUnit cases of `host`, test/erlang/erx_cmd_host_tests.erl, on stock's
# compiler and emulator (ERX_ERLC and ERX_ERL, which make check supplies): its pure
# core, and run/2 against a name server on the loopback interface, through the tree's
# resolver, inet_dns and inet_res of otp/lib/kernel/src loaded over the kernel's, so
# the run is -nostick.
class ErxCmdHostTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)
  # The applications the command runs in, compiled whole (ErlangBuild), and the cases.
  APPLICATIONS = %w[erx erx_shell].freeze
  TESTS = %w[test/erlang/erx_cmd_host_tests.erl].freeze
  RESOLVER = %w[inet_dns inet_res].freeze

  def test_host_cases_pass_under_eunit
    Dir.mktmpdir('erx-cmd-host-test') do |work|
      ErlangBuild.compile(work, applications: APPLICATIONS, tests: [*TESTS, *RESOLVER.map { |name| "otp/lib/kernel/src/#{name}.erl" }])

      output, status = ErlangBuild.capture_eunit('gtimeout', '-k', '10', '120', ENV.fetch('ERX_ERL'), '-noshell', '-nostick', '-pa', work,
                                                 '-eval', ErlangBuild.eunit_eval('erx_cmd_host_tests', before: loaded),
                                                 chdir: work, stdin_data: '')
      assert status.success?, output
    end
  end

  private

  # Erlang text that loads the tree's resolver over the kernel's.
  def loaded = RESOLVER.map { |name| "code:purge(#{name}), {module, #{name}} = code:load_abs(\"#{name}\"), " }.join
end

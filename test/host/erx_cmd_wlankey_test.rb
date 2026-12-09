# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require 'tmpdir'
require_relative '../fixtures/erlang_build'

# wlankey's arguments (docs/design-wifi.md, "Giving a secret"): its EUnit cases on
# stock's emulator (ERX_ERL and ERX_ERLC). What it derives is erx_wpa_secret's, whose
# cases erx_wpa_test.rb runs, and what it sends reaches the holder as
# erx_wpa_holder_test.rb's facet cases show.
class ErxCmdWlankeyTest < Minitest::Test
  APPLICATIONS = %w[erx erx_shell erx_wifi_client].freeze
  TESTS = %w[test/erlang/erx_cmd_wlankey_tests.erl].freeze
  DEADLINE_SECONDS = '120'

  def test_wlankey_cases_pass_under_eunit
    output, status = Dir.mktmpdir('erx-cmd-wlankey-test') do |work|
      ErlangBuild.compile(work, applications: APPLICATIONS, tests: TESTS)
      ErlangBuild.capture_eunit('gtimeout', '-k', '10', DEADLINE_SECONDS, ENV.fetch('ERX_ERL'), '-noshell',
                                '-pa', work, '-eval', ErlangBuild.eunit_eval(ErlangBuild.eunit_spec(TESTS)),
                                chdir: work, stdin_data: '')
    end
    assert status.success?, output
  end
end

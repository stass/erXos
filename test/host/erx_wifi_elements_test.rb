# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require 'tmpdir'
require_relative '../fixtures/erlang_build'

# Runs test/erlang/erx_wifi_elements_tests.erl, the walker of information elements
# (docs/design-wifi.md, "Verification"), on stock's emulator (ERX_ERL and ERX_ERLC).
# Then each seeded fault, applied to a copy of the walker, must fail the case named
# for it.
class ErxWifiElementsTest < Minitest::Test
  APPLICATIONS = %w[erx erx_wifi_client].freeze
  TESTS = %w[test/erlang/erx_wifi_elements_tests.erl].freeze
  DEADLINE_SECONDS = '120'
  WALKER = 'erlang/apps/erx_wifi_client/src/erx_wifi_elements.erl'

  Seed = Data.define(:fault, :anchor, :replacement, :catching_case)

  SEEDS = [
    Seed.new(fault: "an element's length not bounded by the bytes that remain",
             anchor: 'elements(<<Id, Length, Rest/binary>>, Elements) when Length =< byte_size(Rest) ->',
             replacement: 'elements(<<Id, Length, Rest/binary>>, Elements) ->',
             catching_case: 'walk_refuses_a_length_past_the_bytes_test'),
    Seed.new(fault: 'a suite count not bounded by the RSN element',
             anchor: 'suites(<<Count:16/little, Bytes/binary>>) when Count * 4 =< byte_size(Bytes) ->',
             replacement: 'suites(<<Count:16/little, Bytes/binary>>) ->',
             catching_case: 'read_refuses_suite_counts_past_the_rsn_element_test_'),
    Seed.new(fault: 'a second RSN element taken',
             anchor: "        [Body] -> Body;\n        [_, _ | _] -> malformed({duplicate, Name})",
             replacement: '        [Body | _] -> Body',
             catching_case: 'read_refuses_a_second_rsn_element_or_rsnxe_test_')
  ].freeze

  def test_elements_cases_pass_under_eunit
    output, status = run_cases({}, ErlangBuild.eunit_spec(TESTS))
    assert status.success?, output
  end

  def test_each_seeded_fault_fails_its_case
    source = File.binread(File.join(ErlangBuild::ROOT, WALKER))
    SEEDS.each do |seed|
      assert_equal 1, source.scan(seed.anchor).size, "seed anchor for #{seed.fault} is not unique"
      output, status = run_cases({ WALKER => source.sub(seed.anchor) { seed.replacement } },
                                 ErlangBuild.eunit_spec(TESTS, seed.catching_case))
      refute status.success?, "#{seed.fault} passed:\n#{output}"
      assert_includes output, '*failed*', "#{seed.fault} did not fail a case:\n#{output}"
    end
  end

  private

  def run_cases(replaced, spec)
    Dir.mktmpdir('erx-wifi-elements-test') do |work|
      ErlangBuild.compile(work, applications: APPLICATIONS, tests: TESTS, replaced: replaced)
      ErlangBuild.capture_eunit('gtimeout', '-k', '10', DEADLINE_SECONDS, ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                                '-eval', ErlangBuild.eunit_eval(spec),
                                chdir: work, stdin_data: '')
    end
  end
end

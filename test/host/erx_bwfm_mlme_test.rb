# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require 'tmpdir'
require_relative '../fixtures/erlang_build'

# Runs test/erlang/erx_bwfm_mlme_tests.erl, the seam's start and scan as a pure core
# (docs/design-wifi.md, "The seam to the station" and "Verification"), on stock's
# emulator (ERX_ERL and ERX_ERLC). Then each seeded fault, applied to a copy of the core,
# must fail the case named for it.
class ErxBwfmMlmeTest < Minitest::Test
  APPLICATIONS = %w[erx erx_wifi].freeze
  TESTS = %w[test/erlang/erx_bwfm_mlme_tests.erl].freeze
  DEADLINE_SECONDS = '300'
  CORE = 'erlang/apps/erx_wifi/src/erx_bwfm_mlme.erl'

  Seed = Data.define(:fault, :anchor, :replacement, :catching_case)

  SEEDS = [
    Seed.new(fault: 'no scan deadline',
             anchor: '    Due = Now + ?ERX_WIFI_SCAN_MS,',
             replacement: '    Due = Now + 16#7fffffffffffffff,',
             catching_case: 'a_result_handed_over_at_the_deadline_is_late_test'),
    Seed.new(fault: 'the credit ignored',
             anchor: '#mlme{credit = Credit, scan = #scan{ref = Ref}} = Mlme}) when Credit > 0 ->',
             replacement: '#mlme{credit = Credit, scan = #scan{ref = Ref}} = Mlme}) when Credit > -1000 ->',
             catching_case: 'results_pass_only_within_the_credit_test'),
    Seed.new(fault: 'the sync id kept after the timeout',
             anchor: '    {Ends, Next} = finish(timeout, Aborting),',
             replacement: "    {Ends, _Forgot} = finish(timeout, Aborting),\n    Next = Aborting,",
             catching_case: 'the_deadline_aborts_under_id_0_then_answers_timeout_test'),
    Seed.new(fault: "the abort sent with the scan's own sync id",
             anchor: 'escan(?ABORT_ID, [?ERX_BWFM_CHANSPEC_ABORT], [])',
             replacement: 'escan(Mlme#mlme.last_id, [?ERX_BWFM_CHANSPEC_ABORT], [])',
             catching_case: 'the_deadline_aborts_under_id_0_then_answers_timeout_test'),
    Seed.new(fault: 'an unknown status ending the scan',
             anchor: "ended(Status, Mlme) ->\n    {[], count({escan_status, counted(Status)}, Mlme)}.",
             replacement: "ended(_Status, Mlme) ->\n    finish(ok, Mlme).",
             catching_case: 'an_unknown_status_is_counted_and_the_scan_goes_on_test'),
    Seed.new(fault: 'a second scan_end',
             anchor: '{[{indicate, {scan_end, Ref, End}}], Mlme#mlme{scan = none}}.',
             replacement: '{[{indicate, {scan_end, Ref, End}}], Mlme}.',
             catching_case: 'the_firmwares_success_ends_the_scan_once_test'),
    Seed.new(fault: 'the sync id reused',
             anchor: '    Id = Last rem ?SYNC_ID_MAX + 1,',
             replacement: '    Id = 1 + 0 * Last,',
             catching_case: 'a_second_scans_results_never_reach_the_first_test'),
    Seed.new(fault: 'two of the core\'s requests on the bus at once',
             anchor: 'send(#mlme{asked = none, waiting = [{Purpose, Kind, Name, Buffer} | Waiting]} = Mlme) ->',
             replacement: 'send(#mlme{waiting = [{Purpose, Kind, Name, Buffer} | Waiting]} = Mlme) ->',
             catching_case: 'a_second_scans_results_never_reach_the_first_test'),
    Seed.new(fault: 'an escan never sent left waiting at its deadline',
             anchor: 'case lists:keytake({escan, Id}, 1, Waiting) of',
             replacement: 'case lists:keytake({escan, -1}, 1, Waiting) of',
             catching_case: 'an_escan_never_sent_is_withdrawn_at_the_deadline_test'),
    Seed.new(fault: 'a Spec of any number of SSIDs taken',
             anchor: 'when length(Ssids) > ?ERX_WIFI_SCAN_SSIDS ->',
             replacement: 'when length(Ssids) > 1000000 ->',
             catching_case: 'a_scan_of_too_many_ssids_ends_aborted_at_once_test'),
    Seed.new(fault: "the core starting with the station's whole credit",
             anchor: '    credit = 0 :: 0..?ERX_WIFI_IND_CREDIT,',
             replacement: '    credit = ?ERX_WIFI_IND_CREDIT :: 0..?ERX_WIFI_IND_CREDIT,',
             catching_case: 'the_core_starts_with_no_credit_test'),
    Seed.new(fault: "the firmware's status words counted without a bound",
             anchor: 'counted(Status) when Status >= -128, Status =< 255 -> Status;',
             replacement: 'counted(Status) when is_integer(Status) -> Status;',
             catching_case: 'statuses_past_a_byte_are_counted_as_other_test')
  ].freeze

  def test_mlme_cases_pass_under_eunit
    output, status = run_cases({}, ErlangBuild.eunit_spec(TESTS))
    assert status.success?, output
  end

  def test_each_seeded_fault_fails_its_case
    source = File.binread(File.join(ErlangBuild::ROOT, CORE))
    SEEDS.each do |seed|
      assert_equal 1, source.scan(seed.anchor).size, "seed anchor for #{seed.fault} is not unique"
      output, status = run_cases({ CORE => source.sub(seed.anchor) { seed.replacement } },
                                 ErlangBuild.eunit_spec(TESTS, seed.catching_case))
      refute status.success?, "#{seed.fault} passed:\n#{output}"
      assert_includes output, '*failed*', "#{seed.fault} did not fail a case:\n#{output}"
    end
  end

  private

  def run_cases(replaced, spec)
    Dir.mktmpdir('erx-bwfm-mlme-test') do |work|
      ErlangBuild.compile(work, applications: APPLICATIONS, tests: TESTS, replaced: replaced)
      ErlangBuild.capture_eunit('gtimeout', '-k', '10', DEADLINE_SECONDS, ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                                '-eval', ErlangBuild.eunit_eval(spec),
                                chdir: work, stdin_data: '')
    end
  end
end

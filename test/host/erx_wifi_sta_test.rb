# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require 'tmpdir'
require_relative '../fixtures/erlang_build'

# The station's lifecycle, erx_wifi_sta, and the process around it, erx_wifi_station
# (docs/design-wifi.md, "Scanning and the lifecycle" and "Verification"): their EUnit
# cases on stock's emulator (ERX_ERL and ERX_ERLC), then the lifecycle's cases against a
# core with one seeded fault each, the faults the design's Verification names, which
# must fail the case named for it.
class ErxWifiStaTest < Minitest::Test
  STA = 'erlang/apps/erx_wifi/src/erx_wifi_sta.erl'
  TESTS = %w[test/erlang/erx_wifi_sta_tests.erl test/erlang/erx_wifi_station_tests.erl].freeze
  ROOT = File.expand_path('../..', __dir__)

  # A fault: its edits to erx_wifi_sta, each an anchor and its replacement, and the
  # failure it must cause.
  Seed = Data.define(:fault, :edits, :failure)

  # A case's name in EUnit's verbose report, marked failed on the same line.
  def self.failed(name) = /#{name}[^\n]*\*failed\*/

  BOUND = '#{} when map_size(Found) < ?ERX_WIFI_BSS_MAX ->'

  SEEDS = [
    Seed.new(fault: 'an unbounded table', edits: [[BOUND, '#{} when true ->']],
             failure: failed('a_thousand_bsss_leave_the_strongest_64')),
    Seed.new(fault: "the working set bounded only at the scan's end",
             edits: [[BOUND, '#{} when true ->'],
                     ['choice_view(State, table(Found), Now)',
                      'choice_view(State, lists:sublist(table(Found), 64), Now)']],
             failure: failed('a_thousand_bsss_leave_the_strongest_64')),
    Seed.new(fault: 'the weakest kept at the bound',
             edits: [['lists:min([{Weak, Id}', 'lists:max([{Weak, Id}']],
             failure: failed('a_thousand_bsss_leave_the_strongest_64')),
    Seed.new(fault: "a newcomer as strong as the weakest taking the weakest's place",
             edits: [['when Weak < Signal ->', 'when Weak =< Signal ->']],
             failure: failed('a_thousand_bsss_leave_the_strongest_64')),
    Seed.new(fault: 'the weakest report of a BSSID kept',
             edits: [['when Signal > Kept ->', 'when Signal < Kept ->']],
             failure: failed('a_bss_reported_twice_is_kept_once_as_its_stronger_report')),
    Seed.new(fault: 'a duplicate counted as bss_dropped',
             edits: [['#{Bssid := _} -> {Found, 0};', '#{Bssid := _} -> {Found, 1};']],
             failure: failed('a_bss_reported_twice_is_kept_once_as_its_stronger_report')),
    Seed.new(fault: 'a scan sent before started',
             edits: [['ctl(scan, From, #{radio := up, scan := none} = State, Ctx) ->',
                      'ctl(scan, From, #{scan := none} = State, Ctx) ->']],
             failure: failed('a_country_is_answered_when_the_chip_process_answers')),
    Seed.new(fault: 'the backoff timer removed, so an idle station never scans again',
             edits: [['[{timer, scan, Ms}]}', '[]}']],
             failure: failed('the_backoff_doubles_from_1_s_to_60_s')),
    Seed.new(fault: 'the backoff not doubling',
             edits: [['min(2 * Ms, ?ERX_WIFI_SCAN_MAX)', 'min(Ms, ?ERX_WIFI_SCAN_MAX)']],
             failure: failed('the_backoff_doubles_from_1_s_to_60_s')),
    Seed.new(fault: 'the credit never returned, so the chip process drops every result past its grant',
             edits: [['true -> [{chip, {credit, 1}}];', 'true -> [];']],
             failure: failed('every_result_returns_its_credit')),
    Seed.new(fault: 'a refused configuration clearing the one the station had',
             edits: [['{State#{conf_refused := Refusal}, [{log,',
                      '{State#{conf_refused := Refusal, conf := #{country => none, blocks => #{}}}, [{log,']],
             failure: failed('a_refused_file_keeps_the_old_configuration'))
  ].freeze

  def test_eunit_cases_pass
    output, status = eunit({})
    assert status.success?, output
  end

  def test_each_seeded_fault_fails_its_case
    text = File.read(File.join(ROOT, STA))
    SEEDS.each do |seed|
      seeded = seed.edits.reduce(text) do |source, (anchor, replacement)|
        assert_equal 1, source.scan(anchor).size, "the seed no longer applies: #{seed.fault}"
        source.sub(anchor, replacement)
      end
      output, status = eunit({ STA => seeded })
      refute status.success?, "#{seed.fault} passed:\n#{output}"
      assert_match seed.failure, output, seed.fault
    end
  end

  private

  # Runs the EUnit cases against erx and erx_wifi with the given sources replaced; the
  # output and status.
  def eunit(replaced)
    modules = TESTS.map { |path| File.basename(path, '.erl') }.join(', ')
    Dir.mktmpdir('erx-wifi-sta-test') do |work|
      ErlangBuild.compile(work, applications: %w[erx erx_wifi], tests: TESTS, replaced: replaced)
      ErlangBuild.capture_eunit('gtimeout', '-k', '10', '600', ENV.fetch('ERX_ERL'), '-noshell', '-pa', work, '-eval',
                                ErlangBuild.eunit_eval("[#{modules}]"),
                                chdir: work, stdin_data: '')
    end
  end
end

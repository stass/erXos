# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require 'open3'
require 'tmpdir'
require_relative '../fixtures/erlang_build'

# Runs test/erlang/erx_cmd_ifconfig_wifi_tests.erl, the EUnit cases of ifconfig's WiFi
# parameters (erx_cmd_ifconfig): golden `list scan` lines, the listing's status, wlan0's
# country line, `scan` over a stand-in station, `country`, and a session without the tree,
# against the erx, erx_net_client, erx_shell and erx_wifi_client applications compiled
# from source with warnings as errors on stock's emulator (ERX_ERL and ERX_ERLC). Then
# each seeded fault (docs/design-wifi.md, "Verification", `ifconfig`'s WiFi lines),
# applied to a copy of the module, must fail the case named for it.
class ErxCmdIfconfigWifiTest < Minitest::Test
  APPLICATIONS = %w[erx erx_net_client erx_shell erx_wifi_client].freeze
  TESTS = %w[test/erlang/stand_in/erx_inspector.erl test/erlang/erx_cmd_ifconfig_wifi_tests.erl].freeze
  DEADLINE_SECONDS = '120'
  MODULE = 'erlang/apps/erx_shell/src/erx_cmd_ifconfig.erl'

  Seed = Data.define(:fault, :anchor, :replacement, :catching_case)

  SEEDS = [
    Seed.new(fault: 'an SSID printed raw, so a control byte from the air reaches the terminal',
             anchor: '{ok, [left(essid(Ssid), ?SSID_COLUMN),',
             replacement: '{ok, [left(Ssid, ?SSID_COLUMN),',
             catching_case: 'an_ssid_with_a_control_byte_is_written_whole_in_hex_test'),
    Seed.new(fault: 'a session without the tree taken for a refused scan, so it reports instead of listing',
             anchor: 'not_serving -> listed(Ctx);',
             replacement: 'not_serving -> failed(Ctx, <<"wlan0: scan">>, not_serving);',
             catching_case: 'a_session_without_the_tree_lists_without_scanning_test'),
    Seed.new(fault: 'CAPS not cut to its column, so the row overflows its width',
             anchor: 'left(cut(caps(Capability), 4), 4)',
             replacement: 'left(caps(Capability), 4)',
             catching_case: 'a_32_byte_ssid_on_5_ghz_with_caps_past_their_column_test'),
    Seed.new(fault: "a WPS element's body written after its tag, so its device name reaches the terminal",
             anchor: "<<Selector:32, _/binary>>}) when Selector =/= ?ERX_IEEE80211_VENDOR_IE_WME ->\n" \
                     '    named(ieee80211_vendor_ie, Selector);',
             replacement: "<<Selector:32, Rest/binary>>}) when Selector =/= ?ERX_IEEE80211_VENDOR_IE_WME ->\n" \
                          '    [named(ieee80211_vendor_ie, Selector), Rest];',
             catching_case: 'a_wps_device_name_is_never_written_test'),
    Seed.new(fault: 'the scan written with no deadline, so a stuck station hangs the command',
             anchor: '-define(SCAN_WAIT, ?ERX_WIFI_SCAN_ANSWER_MS).',
             replacement: '-define(SCAN_WAIT, infinity).',
             catching_case: 'a_stuck_station_is_an_outcome_unknown_after_the_scan_deadline_test'),
    Seed.new(fault: 'the scan waits past svc_command_max, a deadline erx_svc_client refuses',
             anchor: '-define(SCAN_WAIT, ?ERX_WIFI_SCAN_ANSWER_MS).',
             replacement: '-define(SCAN_WAIT, ?ERX_SVC_COMMAND_MAX + 1).',
             catching_case: 'a_stuck_station_is_an_outcome_unknown_after_the_scan_deadline_test'),
    Seed.new(fault: 'an SSID printed raw on the ssid line, so a control byte from the air reaches the terminal',
             anchor: '[<<"\tssid ">>, print_string(Ssid),',
             replacement: '[<<"\tssid ">>, Ssid,',
             catching_case: 'an_ssid_with_a_control_byte_is_written_in_hex_on_the_ssid_line_test'),
    Seed.new(fault: 'an SSID with a space written, so `x open` reaches ctl as the open network x',
             anchor: 'case binary:match(Name, [<<" ">>, <<"\t">>]) of',
             replacement: 'case binary:match(Name, [<<"\n">>]) of',
             catching_case: 'the_ssid_forms_are_written_or_refused_test')
  ].freeze

  def test_ifconfig_wifi_cases_pass_under_eunit
    output, status = run_cases({}, ErlangBuild.eunit_spec(TESTS))
    assert status.success?, output
  end

  def test_each_seeded_fault_fails_its_case
    source = File.binread(File.join(ErlangBuild::ROOT, MODULE))
    SEEDS.each do |seed|
      assert_equal 1, source.scan(seed.anchor).size, "seed anchor for #{seed.fault} is not unique"
      output, status = run_cases({ MODULE => source.sub(seed.anchor) { seed.replacement } },
                                 ErlangBuild.eunit_spec(TESTS, seed.catching_case))
      refute status.success?, "#{seed.fault}: the cases passed"
      assert_match(/#{Regexp.escape(seed.catching_case)}\.\.\.(?:(?!erx_cmd_ifconfig_wifi_tests: ).)*?\*failed\*/m,
                   output, seed.fault)
    end
  end

  private

  def run_cases(replaced, spec)
    Dir.mktmpdir('erx-cmd-ifconfig-wifi-test') do |work|
      ErlangBuild.compile(work, applications: APPLICATIONS, tests: TESTS, replaced: replaced)
      ErlangBuild.capture_eunit('gtimeout', '-k', '10', DEADLINE_SECONDS, ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                                '-eval', ErlangBuild.eunit_eval(spec),
                                chdir: work, stdin_data: '')
    end
  end
end

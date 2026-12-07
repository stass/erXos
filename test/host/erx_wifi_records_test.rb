# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'fileutils'
require 'minitest/autorun'
require 'tmpdir'
require_relative '../../tools/lib/erx/abi'
require_relative '../fixtures/erlang_build'

# Runs test/erlang/erx_wifi_records_tests.erl, the collector of /proc/wifi and
# /proc/wifi/scan (erx_wifi_records), the station that is its source
# (erx_wifi_station) and the supervisor's order, and erx_wifi_counts_tests.erl, the
# counts' one owner (erx_wifi_counts), on stock's emulator (ERX_ERL and
# ERX_ERLC). Then each seeded fault, applied to a copy of its source, must fail the
# case named for it
# (docs/design-wifi.md, "Control and inspection"). A fault in abi/inspection.txt is
# applied to a copy of abi/, from which erx_schema is generated afresh.
class ErxWifiRecordsTest < Minitest::Test
  APPLICATIONS = %w[erx erx_shell erx_files erx_net_client erx_blk erx_wifi].freeze
  TESTS = %w[test/erlang/erx_wifi_records_tests.erl test/erlang/erx_wifi_counts_tests.erl].freeze
  DEADLINE_SECONDS = '300'
  RECORDS = 'erlang/apps/erx_wifi/src/erx_wifi_records.erl'
  SUP = 'erlang/apps/erx_wifi/src/erx_wifi_sup.erl'
  APP_SRC = File.join(ErlangBuild::ROOT, 'erlang/apps/erx_wifi/src/erx_wifi.app.src')
  PROCFS = 'erlang/apps/erx_files/src/erx_procfs_core.erl'
  INSPECTION = 'abi/inspection.txt'
  MLME = 'erlang/apps/erx_wifi/src/erx_bwfm_mlme.erl'
  STA = 'erlang/apps/erx_wifi/src/erx_wifi_sta.erl'
  SCHEMA = File.join(Erx::Generated::OUTPUT, Erx::ABI::InspectionEmitter::ERLANG_PATH)

  Seed = Data.define(:fault, :file, :anchor, :replacement, :catching_case)

  SEEDS = [
    Seed.new(fault: 'the address visible to a session', file: INSPECTION,
             anchor: "attr address hw_address reporters runtime visible all build all projections shell,host,proc,web\n" \
                     '    attr address_source',
             replacement: "attr address hw_address reporters runtime visible any build all projections shell,host,proc,web\n" \
                          '    attr address_source',
             catching_case: 'a_scoped_reader_sees_only_the_public_attributes_test'),
    Seed.new(fault: 'the counts visible to a session', file: INSPECTION,
             anchor: 'attr counts wifi_counts reporters runtime visible all',
             replacement: 'attr counts wifi_counts reporters runtime visible any',
             catching_case: 'a_scoped_reader_sees_only_the_public_attributes_test'),
    Seed.new(fault: 'a listing without the names shown as complete', file: RECORDS,
             anchor: 'listing(unavailable) -> partial.', replacement: 'listing(unavailable) -> ok.',
             catching_case: 'the_known_networks_test'),
    Seed.new(fault: 'an unset country shown as a made-up one', file: RECORDS,
             anchor: 'country(none) -> #{};', replacement: 'country(none) -> #{country => {ok, <<"US">>}};',
             catching_case: 'before_the_description_test'),
    Seed.new(fault: "an up radio's reason shown as a status", file: RECORDS,
             anchor: 'radio(up) -> #{radio => {ok, up}};',
             replacement: 'radio(up) -> #{radio => {ok, up}, radio_reason => {error, unset}};',
             catching_case: 'a_clean_join_has_no_status_line_test'),
    Seed.new(fault: 'the station started after the chip', file: SUP,
             anchor: '[#{id => erx_wifi_station, start => {erx_wifi_station, start_link, [maps:get(station, Options, #{})]}},' \
                     "\n" '           #{id => erx_bwfm, start => {erx_bwfm, start_link, [maps:get(chip, Options, #{})]},' \
                     "\n" '             shutdown => 2 * ?ERX_WIFI_LEAVE_MS}]',
             replacement: '[#{id => erx_bwfm, start => {erx_bwfm, start_link, [maps:get(chip, Options, #{})]},' \
                          ' shutdown => 2 * ?ERX_WIFI_LEAVE_MS},' \
                          "\n" '           #{id => erx_wifi_station, start => {erx_wifi_station, start_link, [maps:get(station, Options, #{})]}}]',
             catching_case: 'the_station_starts_before_the_chip_test'),
    Seed.new(fault: 'the verdict visible to a session', file: INSPECTION,
             anchor: 'attr verdict wifi_verdict reporters runtime visible all',
             replacement: 'attr verdict wifi_verdict reporters runtime visible any',
             catching_case: 'a_scoped_reader_sees_no_verdict_test'),
    Seed.new(fault: 'a reason counted outside the declaration', file: MLME,
             anchor: 'count(abort_refused, Mlme)', replacement: 'count(abort_failed, Mlme)',
             catching_case: 'every_counted_reason_is_declared_test'),
    Seed.new(fault: 'a producer bumping a count map itself', file: STA,
             anchor: 'erx_wifi_counts:add(bss_dropped, Dropped, Counts)',
             replacement: 'maps:update_with(bss_dropped, fun(Count) -> Count + Dropped end, Dropped, Counts)',
             catching_case: 'no_holder_keeps_its_own_count_map_test'),
    Seed.new(fault: 'an SSID unescaped by the /proc sink', file: PROCFS,
             anchor: '[erx_text:escape_field(Field) || Field <- Fields]', replacement: 'Fields',
             catching_case: 'ssid_and_elements_reach_the_sink_escaped_test'),
    Seed.new(fault: "a known network's SSID shown to a session", file: INSPECTION,
             anchor: "attr ssid wifi_ssid reporters runtime visible all build all projections shell,host,proc,web\n" \
                     '    attr known',
             replacement: "attr ssid wifi_ssid reporters runtime visible any build all projections shell,host,proc,web\n" \
                          '    attr known',
             catching_case: 'the_known_networks_test'),
    Seed.new(fault: 'the joined BSSID kept from a session', file: INSPECTION,
             anchor: 'attr bssid hw_address reporters runtime visible any build all projections shell,host,proc,web' \
                     "\n" '    attr channel wifi_channel',
             replacement: 'attr bssid hw_address reporters runtime visible all build all projections shell,host,proc,web' \
                          "\n" '    attr channel wifi_channel',
             catching_case: 'the_join_and_its_end_test'),
    Seed.new(fault: 'a block made the whole of what is known while the names are unavailable', file: RECORDS,
             anchor: 'known(true, unavailable, _Ssid) -> {partial, block};',
             replacement: 'known(true, unavailable, _Ssid) -> {ok, block};',
             catching_case: 'the_known_networks_test'),
    Seed.new(fault: 'a secret hold shown once it has ended', file: RECORDS,
             anchor: 'hold({ok, Until}, Now) when Until > Now ->', replacement: 'hold({ok, Until}, Now) when Until >= Now ->',
             catching_case: 'the_known_networks_with_names_and_holds_test')
  ].freeze

  def test_records_cases_pass_under_eunit
    output, status = run_cases({}, ErlangBuild.eunit_spec(TESTS))
    assert status.success?, output
  end

  def test_each_seeded_fault_fails_its_case
    SEEDS.each do |seed|
      source = File.binread(File.join(ErlangBuild::ROOT, seed.file))
      assert_equal 1, source.scan(seed.anchor).size, "seed anchor for #{seed.fault} is not unique"
      seeded = source.sub(seed.anchor) { seed.replacement }
      output, status = run_cases(replaced(seed.file, seeded), ErlangBuild.eunit_spec(TESTS, seed.catching_case))
      refute status.success?, "#{seed.fault}: the cases passed"
      assert_match(/#{Regexp.escape(seed.catching_case)}\.\.\.(?:(?!erx_wifi_records_tests: ).)*?\*failed\*/m,
                   output, seed.fault)
    end
  end

  private

  # The modules a seeded source replaces: an Erlang source itself, or the schema module
  # generated from a copy of abi/ with the seeded inspection.txt.
  def replaced(file, seeded)
    return { file => seeded } unless file == INSPECTION

    Dir.mktmpdir('erx-wifi-records-abi') do |root|
      FileUtils.cp_r(File.join(ErlangBuild::ROOT, 'abi'), root)
      File.binwrite(File.join(root, INSPECTION), seeded)
      schema = Erx::ABI::Model.validate(Erx::ABI::Sources.read(root: root))
      { SCHEMA => Erx::ABI::InspectionEmitter.erlang(schema.inspection, schema) }
    end
  end

  def run_cases(replaced, spec)
    Dir.mktmpdir('erx-wifi-records-test') do |work|
      ErlangBuild.compile(work, applications: APPLICATIONS, tests: TESTS, replaced: replaced)
      # every_counted_reason_is_declared_test reads erx_wifi's modules from its application file.
      FileUtils.cp(APP_SRC, File.join(work, 'erx_wifi.app'))
      ErlangBuild.capture_eunit('gtimeout', '-k', '10', DEADLINE_SECONDS, ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                                '-eval', ErlangBuild.eunit_eval(spec),
                                chdir: work, stdin_data: '')
    end
  end
end

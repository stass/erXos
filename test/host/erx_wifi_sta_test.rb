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
  TESTS = %w[test/erlang/erx_wifi_sta_tests.erl test/erlang/erx_wifi_sta_join_tests.erl
             test/erlang/erx_wifi_station_tests.erl].freeze
  ROOT = File.expand_path('../..', __dir__)

  CHOOSE = 'erlang/apps/erx_wifi/src/erx_wifi_choose.erl'
  JOIN = 'erlang/apps/erx_wifi/src/erx_wifi_join.erl'
  STATION = 'erlang/apps/erx_wifi/src/erx_wifi_station.erl'
  MLME = 'erlang/apps/erx_wifi/src/erx_bwfm_mlme.erl'

  # A fault: its edits to one source, erx_wifi_sta unless it names another, each an
  # anchor and its replacement, and the failure it must cause.
  Seed = Data.define(:fault, :edits, :failure, :file) do
    def initialize(fault:, edits:, failure:, file: STA) = super
  end

  # A case's name in EUnit's verbose report, marked failed on the same line.
  def self.failed(name) = /#{name}[^\n]*\*failed\*/

  BOUND = '#{} when map_size(Found) < ?ERX_WIFI_BSS_MAX ->'

  SEEDS = [
    Seed.new(fault: 'an unbounded table', edits: [[BOUND, '#{} when true ->']],
             failure: failed('a_thousand_bsss_leave_the_strongest_64')),
    Seed.new(fault: "the working set bounded only at the scan's end",
             edits: [[BOUND, '#{} when true ->'],
                     ['{names, {choose, table(Found)}}', '{names, {choose, lists:sublist(table(Found), 64)}}']],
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
             edits: [['named(Old, Bss)}, 0};', 'named(Old, Bss)}, 1};']],
             failure: failed('a_bss_reported_twice_is_kept_once_as_its_stronger_report')),
    Seed.new(fault: 'a scan sent before started',
             edits: [['ctl(scan, From, #{radio := up, scan := none} = State, Ctx) ->',
                      'ctl(scan, From, #{scan := none} = State, Ctx) ->']],
             failure: failed('a_country_is_answered_when_the_chip_process_answers')),
    Seed.new(fault: 'the backoff timer removed, so an idle station never scans again',
             edits: [['[{timer, scan, lists:min([Ms | Holds])}]}', '[{timer, scan, lists:min([Ms | Holds])} || false]}']],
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
             failure: failed('a_refused_file_keeps_the_old_configuration')),
    Seed.new(fault: 'an open BSS joined from want any alone', file: CHOOSE,
             edits: [['{none, unavailable} -> {verdict, {refused, keys_unavailable}};',
                      '{none, unavailable} -> {wanted, ?OPEN_BLOCK, unavailable};']],
             failure: failed('an_open_bss_is_joined_only_on_a_statement')),
    Seed.new(fault: 'the port left open after an end', file: JOIN,
             edits: [['[{chip, {port, Ref, closed}} || Opened =/= none]',
                      '[{chip, {port, Ref, closed}} || Opened =:= no]']],
             failure: failed('leave_closes_the_port_and_rejoins_nothing')),
    Seed.new(fault: 'a scan sent during a join',
             edits: [['lists:member(erx_wifi_join:state(Join), [idle, open]).', 'is_map(Join).']],
             failure: failed('a_scan_during_a_join_is_ebusy_and_none_is_sent')),
    Seed.new(fault: 'the memory not told of an end',
             edits: [['false -> erx_wifi_memory:fail(Memory, {Class, Bssid, Ssid}, Now)', 'false -> Memory']],
             failure: failed('the_weaker_bss_is_joined_when_the_stronger_refuses')),
    Seed.new(fault: "the join's deadline never set as a timer",
             edits: [['|| Deadline =/= none, Deadline =/= erx_wifi_join:deadline(Join)]', '|| Deadline =:= no]']],
             failure: failed('an_open_block_in_range_is_joined_and_its_port_opened')),
    Seed.new(fault: "the join's deadline never handed to the machine",
             edits: [['Now >= Deadline -> join_step(', 'Now >= Deadline, false -> join_step(']],
             failure: failed('the_connect_deadline_ends_the_join_and_holds_the_bss')),
    Seed.new(fault: "the hold's end not taken as the next scan",
             edits: [['lists:min([Ms | Holds])', 'lists:min([Ms | [H || H <- Holds, H < 0]])']],
             failure: failed('the_next_scan_comes_at_the_hold_end_when_sooner')),
    Seed.new(fault: "a long link's end counted against its BSS",
             edits: [['true -> erx_wifi_memory:ok(Memory, {Bssid, Ssid});', 'true -> Memory;']],
             failure: failed('a_long_link_forgets_the_bss_records')),
    Seed.new(fault: 'a periodic scan while the port is open',
             edits: [["idle -> scan(State, [], Ctx);\n        _Joined -> {State, []}",
                      "_Joined -> scan(State, [], Ctx)"]],
             failure: failed('every_event_in_every_state_keeps_the_invariants')),
    Seed.new(fault: 'a join while a scan is in flight',
             edits: [['{idle, none, Candidate} ->', '{idle, _, Candidate} ->']],
             failure: failed('a_choice_after_its_recheck_leaves_waits_for_the_scan')),
    Seed.new(fault: 'a join the view no longer admits kept',
             edits: [['#{verdicts := [_NotAdmitted]} -> leave(State, Ctx)',
                      '#{verdicts := [_NotAdmitted]} -> {State, []}']],
             failure: failed('a_join_the_view_no_longer_admits_is_left')),
    Seed.new(fault: 'the table replaced at every result',
             edits: [['    {State#{scan := Scan#{found := Kept}, counts := erx_wifi_counts:add(bss_dropped, Dropped, Counts)}, []};',
                      '    {State#{scan := Scan#{found := Kept}, table := table(Kept), ' \
                      'counts := erx_wifi_counts:add(bss_dropped, Dropped, Counts)}, []};']],
             failure: failed('a_bss_reported_twice_is_kept_once_as_its_stronger_report')),
    Seed.new(fault: 'a scan that probes for the blocks without scan_ssid',
             edits: [['pass(first, lists:sort([Ssid || Ssid := #{scan_ssid := true} <- Blocks]),',
                      'pass(first, lists:sort([Ssid || Ssid := #{scan_ssid := false} <- Blocks]),']],
             failure: failed('a_scan_probes_for_the_blocks_with_scan_ssid')),
    Seed.new(fault: "a scan's SSID bound below the blocks a configuration holds", file: MLME,
             edits: [['when length(Ssids) > ?ERX_WIFI_NETWORKS_MAX ->', 'when length(Ssids) > ?ERX_WIFI_NETWORKS_MAX - 1 ->']],
             failure: failed('a_scan_probes_for_the_blocks_with_scan_ssid')),
    Seed.new(fault: 'the table computed at every result, though not kept',
             edits: [['    {State#{scan := Scan#{found := Kept}, counts := erx_wifi_counts:add(bss_dropped, Dropped, Counts)}, []};',
                      '    _ = table(Kept), {State#{scan := Scan#{found := Kept}, ' \
                      'counts := erx_wifi_counts:add(bss_dropped, Dropped, Counts)}, []};']],
             failure: failed('a_bss_reported_twice_is_kept_once_as_its_stronger_report')),
    Seed.new(fault: 'the station not sensitive', file: STATION,
             edits: [['    process_flag(sensitive, true),', '']],
             failure: failed('the_station_is_sensitive')),
    Seed.new(fault: 'an SNonce from a predictable source', file: STATION,
             edits: [['fun crypto:strong_rand_bytes/1), timers', 'fun rand:bytes/1), timers']],
             failure: failed('the_station_is_sensitive')),
    Seed.new(fault: "the station's names unavailable whatever the key holder holds", file: STATION,
             edits: [['fun erx_wifi_keys:names/0', 'fun() -> unavailable end']],
             failure: failed('a_configured_network_joins_with_its_key_from_the_holder')),
    Seed.new(fault: "the station's requests to the key holder answered unavailable", file: STATION,
             edits: [['fun erx_wifi_keys:ask/1', 'fun(_Request) -> {error, unavailable} end']],
             failure: failed('a_configured_network_joins_with_its_key_from_the_holder')),
    Seed.new(fault: "the command's network probed for whether or not a pass found it",
             edits: [['case Missed andalso scannable(State) of', 'case true of']],
             failure: failed('a_visible_network_a_command_names_is_joined_with_no_probe')),
    Seed.new(fault: "a block of the file probed for as the command's network", file: CHOOSE,
             edits: [['commanded({only, Ssid}, Blocks) when not is_map_key(Ssid, Blocks) -> Ssid;',
                      'commanded({only, Ssid}, _Blocks) -> Ssid;']],
             failure: failed('a_file_block_without_scan_ssid_is_never_probed')),
    Seed.new(fault: "a hidden beacon's empty SSID kept over the name a probe's answer gave",
             edits: [['true -> Kept#{ssid := Other};', 'true -> Kept;']],
             failure: failed('a_hidden_network_a_command_names_is_probed_after_a_passive_miss_and_joined')),
    Seed.new(fault: "the station's marks left out of the choice's view",
             edits: [['names => Names, marks => Marks, bsss => Bsss', 'names => Names, marks => [], bsss => Bsss']],
             failure: failed('a_transition_disable_mark_refuses_a_psk_impostor_until_kept')),
    Seed.new(fault: 'a mark asked of the holder once, not again until kept',
             edits: [['[{mark, Ssid} || Ssid <- Marks]', '[{mark, Ssid} || Ssid <- Marks, false]']],
             failure: failed('a_transition_disable_mark_refuses_a_psk_impostor_until_kept'))
  ].freeze

  def test_eunit_cases_pass
    output, status = eunit({})
    assert status.success?, output
  end

  def test_each_seeded_fault_fails_its_case
    SEEDS.each do |seed|
      seeded = seed.edits.reduce(File.read(File.join(ROOT, seed.file))) do |source, (anchor, replacement)|
        assert_equal 1, source.scan(anchor).size, "the seed no longer applies: #{seed.fault}"
        source.sub(anchor, replacement)
      end
      output, status = eunit({ seed.file => seeded })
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

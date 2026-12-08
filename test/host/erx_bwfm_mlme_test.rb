# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require 'tmpdir'
require_relative '../fixtures/erlang_build'

# Runs test/erlang/erx_bwfm_mlme_tests.erl and erx_bwfm_mlme_connect_tests.erl, the seam's
# start, scan and join as a pure core (docs/design-wifi.md, "The seam to the station" and
# "Verification"), on stock's
# emulator (ERX_ERL and ERX_ERLC). Then each seeded fault, applied to a copy of the core,
# must fail the case named for it.
class ErxBwfmMlmeTest < Minitest::Test
  APPLICATIONS = %w[erx erx_wifi].freeze
  TESTS = %w[test/erlang/erx_bwfm_mlme_tests.erl test/erlang/erx_bwfm_mlme_connect_tests.erl].freeze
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
             anchor: "ended(Status, Mlme) ->\n    {[], count(reason(Status), Mlme)}.",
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
             anchor: 'when length(Ssids) > ?ERX_WIFI_NETWORKS_MAX ->',
             replacement: 'when length(Ssids) > 1000000 ->',
             catching_case: 'a_scan_of_too_many_ssids_ends_aborted_at_once_test'),
    Seed.new(fault: "the core starting with the station's whole credit",
             anchor: '    credit = 0 :: 0..?ERX_WIFI_IND_CREDIT,',
             replacement: '    credit = ?ERX_WIFI_IND_CREDIT :: 0..?ERX_WIFI_IND_CREDIT,',
             catching_case: 'the_core_starts_with_no_credit_test'),
    Seed.new(fault: "a status bwfm.txt does not name counted by its number",
             anchor: 'error -> escan_status_other',
             replacement: 'error -> Status',
             catching_case: 'unnamed_statuses_are_counted_as_other_test'),
    Seed.new(fault: 'two confirmations, from set_ssid then link',
             anchor: "bss_event(\#{kind := Kind, status := Status}, #mlme{conn = #conn{phase = pending}} = Mlme)\n  when Kind =:= set_ssid;",
             replacement: "bss_event(\#{kind := Kind, status := Status}, Mlme)\n  when Kind =:= set_ssid;",
             catching_case: 'set_ssid_then_no_networks_confirms_once_test'),
    Seed.new(fault: 'a disconnected for another address',
             anchor: 'step({event, #{address := Bssid} = Event}, _Now, #mlme{conn = #conn{bssid = Bssid}} = Mlme) ->',
             replacement: 'step({event, #{address := _} = Event}, _Now, #mlme{conn = #conn{}} = Mlme) ->',
             catching_case: 'another_address_ends_nothing_test'),
    Seed.new(fault: 'the connection not forgotten after disconnected',
             anchor: 'then([{indicate, {disconnected, Ref, by(Kind), Reason}}], forget(Mlme));',
             replacement: 'then([{indicate, {disconnected, Ref, by(Kind), Reason}}], {[], Mlme});',
             catching_case: 'each_ending_event_ends_the_connection_once_test'),
    Seed.new(fault: 'a refused join left unanswered',
             anchor: "#mlme{conn = #conn{ref = Ref, phase = Phase}} = Mlme)\n  when Phase =:= pending; Phase =:= reading ->\n    connect_failed(Status, Mlme);",
             replacement: "#mlme{conn = #conn{ref = Ref, phase = Phase}} = Mlme)\n  when Phase =:= pending; Phase =:= reading ->\n    _ = Status,\n    {[], Mlme};",
             catching_case: 'a_refused_join_fails_the_connect_test'),
    Seed.new(fault: 'a confirmation for a stale install id',
             anchor: "join_reply({install, Ref, Id, last}, {ok, _}, Mlme) ->\n    {[{indicate, {set_keys_confirm, Ref, Id, ok}}], Mlme};",
             replacement: "join_reply({install, Ref, Id, last}, {ok, _}, Mlme) ->\n    {[{indicate, {set_keys_confirm, Ref, max(1, Id - 1), ok}}], Mlme};",
             catching_case: 'one_confirmation_per_install_id_test'),
    Seed.new(fault: 'the wsec_key before message 4',
             anchor: 'send(Mlme#mlme{waiting = Waiting ++ Requests, installed',
             replacement: 'send(Mlme#mlme{waiting = Requests ++ Waiting, installed',
             catching_case: 'message_4_before_the_following_wsec_key_test'),
    Seed.new(fault: 'an EAPOL frame indicated before its confirmation',
             anchor: '{[], Mlme#mlme{conn = Conn#conn{held = Frame}}};',
             replacement: 'eapol(Frame, Mlme#mlme{conn = Conn});',
             catching_case: 'an_early_eapol_frame_follows_the_confirmation_test'),
    Seed.new(fault: "a connection's keys sent after its end",
             anchor: 'of_connection({install, Ref, _Id, _More}) -> Ref;',
             replacement: 'of_connection({install, _Ref, _Id, _More}) -> none;',
             catching_case: 'an_end_withdraws_the_connections_keys_test'),
    Seed.new(fault: 'a refused setting or join taken after an early set_ssid',
             anchor: "  when Phase =:= pending; Phase =:= reading ->\n    connect_failed(Status, Mlme);",
             replacement: "  when Phase =:= pending ->\n    connect_failed(Status, Mlme);",
             catching_case: 'a_refusal_before_the_confirmation_fails_the_connect_in_every_phase_test'),
    Seed.new(fault: "an access point's temporary refusal, 802.11 status 30, failing the connect as any refusal",
             anchor: '?ERX_IEEE80211_STATUS_ASSOC_REJECTED_TEMPORARILY) -> refused_temporarily;',
             replacement: '?ERX_IEEE80211_STATUS_ASSOC_REJECTED_TEMPORARILY) -> none;',
             catching_case: 'temporary_failures_name_their_cause_test'),
    Seed.new(fault: "the off-channel dwell's end taken as an acknowledged frame",
             anchor: '{mgmt_frame_txs, ?ERX_BWFM_EVENT_STATUS_SUCCESS} -> ok;',
             replacement: '{_AnyTx, ?ERX_BWFM_EVENT_STATUS_SUCCESS} -> ok;',
             catching_case: 'the_kept_packet_ids_status_is_indicated_once_test'),
    Seed.new(fault: 'a packet id reused for the next frame',
             anchor: '    Id = Last rem ?PACKET_ID_MAX + 1,',
             replacement: '    Id = 1 + 0 * Last,',
             catching_case: 'an_auth_frame_is_sent_as_mgmt_frame_with_a_fresh_packet_id_test'),
    Seed.new(fault: "a packet id kept after its transmit status",
             anchor: '{[{indicate, {auth_tx, Ref, Sent}}], Mlme#mlme{conn = Conn#conn{tx = none}}};',
             replacement: '{[{indicate, {auth_tx, Ref, Sent}}], Mlme#mlme{conn = Conn}};',
             catching_case: 'the_kept_packet_ids_status_is_indicated_once_test'),
    Seed.new(fault: "the peer's frames indicated past the credit",
             anchor: '#mlme{credit = Credit, conn = #conn{ref = Ref, phase = pending}} = Mlme) when Credit > 0 ->',
             replacement: '#mlme{credit = Credit, conn = #conn{ref = Ref, phase = pending}} = Mlme) when Credit > -1000 ->',
             catching_case: 'the_peers_frame_from_the_bss_reaches_the_station_within_the_credit_test'),
    Seed.new(fault: "the firmware's external-authentication request indicated each time it comes",
             anchor: 'phase = pending, requested = false} = Conn} = Mlme) ->',
             replacement: 'phase = pending, requested = _} = Conn} = Mlme) ->',
             catching_case: 'the_firmwares_request_from_the_bss_asks_the_station_test'),
    Seed.new(fault: 'the verdict withdrawn with its connection',
             anchor: 'of_connection({auth_frame, Ref, _Id}) -> Ref;',
             replacement: "of_connection({auth_frame, Ref, _Id}) -> Ref;\nof_connection({auth_status, Ref}) -> Ref;",
             catching_case: 'the_verdict_goes_before_the_disassociation_test')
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

# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require 'tmpdir'
require_relative '../fixtures/erlang_build'

# The key holder's core and its development process, erx_wpa_holder and
# erx_wifi_keys_dev (docs/design-wifi.md, "Credentials", "Where the holder runs" and
# Verification): their EUnit cases on stock's emulator (ERX_ERL and ERX_ERLC), then the
# same cases against a holder with one seeded fault each, which must fail the case
# named for it.
class ErxWpaHolderTest < Minitest::Test
  HOLDER = 'erlang/apps/erx_wifi/src/erx_wpa_holder.erl'
  DEV = 'erlang/apps/erx_wifi/src/erx_wifi_keys_dev.erl'
  TESTS = %w[test/erlang/erx_wpa_holder_tests.erl].freeze
  ROOT = File.expand_path('../..', __dir__)

  # A fault planted in source, the holder's core unless it names another.
  Seed = Data.define(:fault, :anchor, :replacement, :failure, :source) do
    def initialize(source: HOLDER, **rest) = super
  end

  SEEDS = [
    Seed.new(fault: 'a 17th entry kept',
             anchor: '#{} when map_size(Entries) >= ?ERX_WIFI_NETWORKS_MAX ->',
             replacement: '#{} when map_size(Entries) > ?ERX_WIFI_NETWORKS_MAX ->',
             failure: /full_at_16_test.*failed/m),
    Seed.new(fault: 'a request of a wrong length answered',
             anchor: 'when map_size(Request) =:= 2, ?SSID(Ssid), ?BYTES(Pmk, ?ERX_WPA_PMK_SIZE) ->',
             replacement: 'when map_size(Request) =:= 2, ?SSID(Ssid), is_binary(Pmk) ->',
             failure: /each_misshapen_request_is_refused_test.*failed/m),
    Seed.new(fault: 'ptk for PSK on a marked entry',
             anchor: "#{'        #{Ssid := #{mark := Mark}} when Mark =/= none -> {error, sae_only};'}\n",
             replacement: '', failure: /the_mark_is_kept_once_written_and_pending_until_then_test.*failed/m),
    Seed.new(fault: 'a keys file with a length past its end read',
             anchor: '    require(SsidLength >= 1 andalso SsidLength =< ?ERX_IEEE80211_SSID_MAX, ssid),',
             replacement: '    ok,', failure: /each_malformed_file_fails_with_its_rule_test.*failed/m),
    Seed.new(fault: 'a set that clears the mark',
             anchor: '            set(Ssid, Entry#{pmk := Pmk}, State);',
             replacement: '            set(Ssid, Entry#{pmk := Pmk, mark := none}, State);',
             failure: /set_keeps_the_mark_and_forget_drops_it_test.*failed/m),
    Seed.new(fault: "a set that drops the entry's SAE secret",
             anchor: '            set(Ssid, Entry#{pmk := Pmk}, State);',
             replacement: '            set(Ssid, Entry#{pmk := Pmk, sae := none}, State);',
             failure: /a_set_keeps_the_entrys_sae_secret_test.*failed/m),
    Seed.new(fault: "a mark the holder's memory does not record before its write",
             anchor: 'marked(#{mark := none} = Entry) -> Entry#{mark := pending};',
             replacement: 'marked(#{mark := none} = Entry) -> Entry;',
             failure: /the_mark_is_kept_once_written_and_pending_until_then_test.*failed/m),
    Seed.new(fault: 'a holder started before its tree takes the missing file for an empty one',
             source: DEV, anchor: 'missing(false) -> {error, no_tree}.',
             replacement: 'missing(false) -> erx_wpa_holder:loaded(absent).',
             failure: /a_holder_started_before_its_tree_never_writes_it.*failed/m),
    Seed.new(fault: 'a renamed but unsynced change taken as refused',
             anchor: "#{'published({error, {unsynced, _Reason}}, #{unsynced := {Answer, State}}) -> {reply, Answer, State};'}\n",
             replacement: '', failure: /a_change_renamed_but_not_synced_is_taken_and_answered_eio_test.*failed/m),
    Seed.new(fault: 'the holder not sensitive', source: DEV,
             anchor: '    process_flag(sensitive, true),', replacement: '',
             failure: /the_holder_is_sensitive.*failed/m)
  ].freeze

  def test_eunit_cases_pass
    output, status = eunit({})
    assert status.success?, output
  end

  def test_each_seeded_fault_fails_its_case
    SEEDS.each do |seed|
      text = File.read(File.join(ROOT, seed.source))
      assert_equal 1, text.scan(seed.anchor).size, "the seed no longer applies: #{seed.fault}"
      output, status = eunit({ seed.source => text.sub(seed.anchor) { seed.replacement } })
      refute status.success?, "#{seed.fault} passed:\n#{output}"
      assert_match seed.failure, output, seed.fault
    end
  end

  private

  # The EUnit cases against erx and erx_wifi with the given sources replaced; the
  # output and status.
  def eunit(replaced)
    Dir.mktmpdir('erx-wpa-holder-test') do |work|
      ErlangBuild.compile(work, applications: %w[erx erx_wifi], tests: TESTS, replaced: replaced)
      ErlangBuild.capture_eunit('gtimeout', '-k', '10', '300', ENV.fetch('ERX_ERL'), '-noshell', '-pa', work, '-eval',
                                ErlangBuild.eunit_eval('[erx_wpa_holder_tests]'), chdir: work, stdin_data: '')
    end
  end
end

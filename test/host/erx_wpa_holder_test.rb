# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require 'tmpdir'
require_relative '../fixtures/erlang_build'
require_relative '../fixtures/sae_crypto'

# The key holder's core and its development process, erx_wpa_holder and
# erx_wifi_keys_dev, over its arithmetic, erx_wpa_arith (docs/design-wifi.md,
# "Credentials", "Where the holder runs" and Verification): their EUnit cases on
# stock's emulator (ERX_ERL and ERX_ERLC) with the tree's crypto, whose SAE functions
# stock's lacks, then the same cases against a holder with one seeded fault each,
# which must fail the case named for it.
class ErxWpaHolderTest < Minitest::Test
  HOLDER = 'erlang/apps/erx_wifi/src/erx_wpa_holder.erl'
  ARITH = 'erlang/apps/erx_wifi/src/erx_wpa_arith.erl'
  DEV = 'erlang/apps/erx_wifi/src/erx_wifi_keys_dev.erl'
  FACET = 'erlang/apps/erx_wifi/src/erx_wpa_admin_facet.erl'
  TESTS = %w[test/erlang/erx_wpa_holder_tests.erl test/erlang/erx_wpa_admin_facet_tests.erl
              test/erlang/apps/erx_wifi_fake_test/src/erx_sae_peer.erl].freeze
  ROOT = File.expand_path('../..', __dir__)

  # The tree's crypto, built once for every case of the run and removed at its end.
  def self.crypto_ebin
    @crypto_ebin ||= begin
      directory = Dir.mktmpdir('erx-wpa-holder-crypto')
      Minitest.after_run { FileUtils.rm_rf(directory) }
      SaeCrypto.build(File.join(directory, 'crypto'))
    end
  end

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
             anchor: '(Pmk =:= none orelse ?BYTES(Pmk, ?ERX_WPA_PMK_SIZE)),',
             replacement: '(Pmk =:= none orelse is_binary(Pmk)),',
             failure: /each_misshapen_request_is_refused_test.*failed/m),
    Seed.new(fault: 'a Rejected Groups list of an odd length taken',
             anchor: 'byte_size(Rejected) rem 2 =:= 0,', replacement: '',
             failure: /each_misshapen_sae_request_is_refused_test.*failed/m),
    Seed.new(fault: 'a draw whose scalar is 1 taken as the end of the draws',
             anchor: "                retry ->\n                    draw_commit(Ssid, Pt, Spa, Aa, Entropy, Draws - 1, State);",
             replacement: "                retry ->\n                    {reply, {error, unavailable}, State};",
             failure: /a_bad_draw_is_drawn_again_up_to_the_hundredth_test.*failed/m),
    Seed.new(fault: "sae_key/5's badarg escaping the holder core", source: ARITH,
             anchor: "    catch\n        error:badarg -> bad_element\n",
             replacement: "    catch\n        error:no_such_error -> bad_element\n",
             failure: /a_bad_element_changes_nothing_test.*failed/m),
    Seed.new(fault: 'the keyseed salted with zeros whatever the list', source: ARITH,
             anchor: "               _ -> Rejected\n", replacement: "               _ -> <<0:256>>\n",
             failure: /an_sae_exchange_agrees_with_the_access_point_test.*failed/m),
    Seed.new(fault: "a set that keeps the SSID's exchange, made from its old secret",
             anchor: 'Entries#{Ssid => Entry}, exchange := without(Ssid, Exchange)}',
             replacement: 'Entries#{Ssid => Entry}, exchange := Exchange}',
             failure: /an_sae_exchange_agrees_with_the_access_point_test.*failed/m),
    Seed.new(fault: 'ptk for PSK on a marked entry',
             anchor: "#{'        #{Ssid := #{mark := Mark}} when Mark =/= none -> {error, sae_only};'}\n",
             replacement: '', failure: /the_mark_is_kept_once_written_and_pending_until_then_test.*failed/m),
    Seed.new(fault: 'a keys file with a length past its end read',
             anchor: '    require(SsidLength >= 1 andalso SsidLength =< ?ERX_IEEE80211_SSID_MAX, ssid),',
             replacement: '    ok,', failure: /each_malformed_file_fails_with_its_rule_test.*failed/m),
    Seed.new(fault: 'a set that clears the mark',
             anchor: '            stored(Ssid, Entry#{pmk := Pmk, sae := Sae}, State);',
             replacement: '            stored(Ssid, Entry#{pmk := Pmk, sae := Sae, mark := none}, State);',
             failure: /set_keeps_the_mark_and_forget_drops_it_test.*failed/m),
    Seed.new(fault: "a set that keeps the entry's old SAE secret",
             anchor: '            stored(Ssid, Entry#{pmk := Pmk, sae := Sae}, State);',
             replacement: '            stored(Ssid, Entry#{pmk := Pmk}, State);',
             failure: /a_set_replaces_both_secrets_and_keeps_the_mark_test.*failed/m),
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
             failure: /the_holder_is_sensitive.*failed/m),
    Seed.new(fault: 'a station operation passed through the administrator''s facet', source: FACET,
             anchor: '{forward, Holder, {wpa_admin, Request}, State}',
             replacement: '{forward, Holder, case Request of names -> {wpa_key, names}; _ -> {wpa_admin, Request} end, State}',
             failure: /a_station_operation_is_refused.*failed/m),
    Seed.new(fault: 'a facet that is not sensitive', source: FACET,
             anchor: '    process_flag(sensitive, true),', replacement: '',
             failure: /the_facet_is_sensitive.*failed/m)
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
      ErlangBuild.capture_eunit('gtimeout', '-k', '10', '300', ENV.fetch('ERX_ERL'), '-noshell',
                                '-pa', self.class.crypto_ebin, '-pa', work, '-eval',
                                ErlangBuild.eunit_eval('[erx_wpa_holder_tests, erx_wpa_admin_facet_tests]'), chdir: work, stdin_data: '')
    end
  end
end

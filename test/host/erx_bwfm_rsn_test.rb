# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require 'tmpdir'
require_relative '../fixtures/erlang_build'

# Runs test/erlang/erx_bwfm_rsn_tests.erl, the chip side of a protected join
# (docs/design-wifi.md, "The seam to the station"), on stock's emulator (ERX_ERL and
# ERX_ERLC). Then each seeded fault, applied to a copy of erx_bwfm_rsn, must fail the
# case named for it.
class ErxBwfmRsnTest < Minitest::Test
  APPLICATIONS = %w[erx erx_wifi_client erx_wifi].freeze
  TESTS = %w[test/erlang/erx_bwfm_rsn_tests.erl].freeze
  DEADLINE_SECONDS = '300'
  CORE = 'erlang/apps/erx_wifi/src/erx_bwfm_rsn.erl'

  Seed = Data.define(:fault, :anchor, :replacement, :catching_case)

  SEEDS = [
    Seed.new(fault: "a group key sent with the BSS's address",
             anchor: "_Group -> {<<0:48>>, ?ERX_BWFM_WSEC_PRIMARY_KEY}",
             replacement: '_Group -> {Bssid, ?ERX_BWFM_WSEC_PRIMARY_KEY}',
             catching_case: 'a_group_key_carries_no_address_and_the_primary_flag_test'),
    Seed.new(fault: 'the receive counter split at 32 bits',
             anchor: 'rxiv_hi => Pn bsr 16, rxiv_lo => Pn band 16#ffff,',
             replacement: 'rxiv_hi => Pn band 16#ffffffff, rxiv_lo => Pn bsr 32,',
             catching_case: 'the_receive_counter_is_split_at_16_bits_test'),
    Seed.new(fault: 'mfp offered where PMF is required',
             anchor: 'mfp(required) -> ?ERX_BWFM_MFP_REQUIRED.',
             replacement: 'mfp(required) -> ?ERX_BWFM_MFP_CAPABLE.',
             catching_case: 'psk_sha256_names_its_akm_and_mfp_follows_pmf_test'),
    Seed.new(fault: "the request's length taken past the bytes answered",
             anchor: '                          Len =< byte_size(ReqIes) ->',
             replacement: '                          true ->',
             catching_case: 'the_firmwares_lengths_are_checked_test'),
    Seed.new(fault: "the request's length taken past bwfm_assoc_info_max",
             anchor: 'when Len >= 0, Len =< ?ERX_BWFM_ASSOC_INFO_MAX,',
             replacement: 'when Len >= 0,',
             catching_case: 'the_firmwares_lengths_are_checked_test'),
    Seed.new(fault: "a negative length taken",
             anchor: 'request(Len, ReqIes) when Len >= 0,',
             replacement: 'request(Len, ReqIes) when true,',
             catching_case: 'req_len_counts_the_fixed_fields_test'),
    Seed.new(fault: "the request's fixed fields read as elements",
             anchor: 'ReqLen - ?ERX_BWFM_ASSOC_REQ_FIXED;',
             replacement: 'ReqLen;',
             catching_case: 'req_len_counts_the_fixed_fields_test'),
    Seed.new(fault: 'an open join leaving an earlier wpaie',
             anchor: '[{wpaie, <<>>}, {wpa_auth,',
             replacement: '[{wpa_auth,',
             catching_case: 'an_open_join_clears_wpaie_and_sets_the_four_to_zero_test'),
    Seed.new(fault: 'a second RSN element passed over',
             anchor: '[_, _ | _] -> throw({drop, assoc_elements})',
             replacement: '[Body | _] -> <<Id, (byte_size(Body)), Body/binary>>',
             catching_case: 'malformed_or_repeated_elements_are_refused_test')
  ].freeze

  def test_rsn_cases_pass_under_eunit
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
    Dir.mktmpdir('erx-bwfm-rsn-test') do |work|
      ErlangBuild.compile(work, applications: APPLICATIONS, tests: TESTS, replaced: replaced)
      ErlangBuild.capture_eunit('gtimeout', '-k', '10', DEADLINE_SECONDS, ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                                '-eval', ErlangBuild.eunit_eval(spec),
                                chdir: work, stdin_data: '')
    end
  end
end

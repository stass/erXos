# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require 'tmpdir'
require_relative '../fixtures/erlang_build'

# Runs test/erlang/erx_bwfm_bss_tests.erl, the decoder of an escan result's data
# (docs/design-wifi.md, "Verification"), on stock's emulator (ERX_ERL and ERX_ERLC).
# Then each seeded fault, applied to a copy of the decoder, of the element walker it
# calls or of the generated layout codec it reads the record with, must fail the case
# named for it.
class ErxBwfmBssTest < Minitest::Test
  APPLICATIONS = %w[erx erx_wifi].freeze
  TESTS = %w[test/erlang/erx_bwfm_bss_tests.erl test/erlang/apps/erx_wifi_fake_test/src/erx_bwfm_fake_bytes.erl].freeze
  DEADLINE_SECONDS = '120'
  DECODER = 'erlang/apps/erx_wifi/src/erx_bwfm_bss.erl'
  WALKER = 'erlang/apps/erx_wifi_client/src/erx_wifi_elements.erl'
  LAYOUT = File.join(Erx::Generated::OUTPUT, 'erlang/apps/erx/src/generated/erx_abi_layout.erl')

  Seed = Data.define(:fault, :file, :anchor, :replacement, :catching_case)

  SEEDS = [
    Seed.new(fault: 'a record length below the fixed part accepted', file: DECODER,
             anchor: '  when Length >= ?ERX_BWFM_BSS_INFO_SIZE, Length =< byte_size(Bytes),',
             replacement: '  when Length =< byte_size(Bytes),',
             catching_case: 'a_record_length_outside_its_bounds_is_refused_test_'),
    Seed.new(fault: 'an element range past the record taken', file: DECODER,
             anchor: 'Offset >= ?ERX_BWFM_BSS_INFO_SIZE, Offset + Length =< byte_size(Record) ->',
             replacement: 'Offset >= ?ERX_BWFM_BSS_INFO_SIZE ->',
             catching_case: 'the_elements_lie_inside_the_record_test_'),
    Seed.new(fault: 'bss_count trusted over buflen, the records read past it', file: DECODER,
             anchor: 'Bsss = records(within(Data, Buflen)),',
             replacement: 'Bsss = records(binary:part(Data, 12, byte_size(Data) - 12)),',
             catching_case: 'bss_count_is_held_to_buflen_test'),
    Seed.new(fault: 'a batched event of two records accepted', file: DECODER,
             anchor: '    Count =< 1 orelse malformed(bss_count),',
             replacement: '    Count =< 2 orelse malformed(bss_count),',
             catching_case: 'a_batched_event_is_refused_test'),
    Seed.new(fault: 'an AKM count read past its element', file: WALKER,
             anchor: 'suites(<<Count:16/little, Bytes/binary>>) when Count * 4 =< byte_size(Bytes) ->',
             replacement: 'suites(<<Count:16/little, Bytes/binary>>) ->',
             catching_case: 'malformed_elements_are_refused_test_'),
    Seed.new(fault: 'the signal read unsigned', file: LAYOUT,
             anchor: 'Rssi:16/little-signed',
             replacement: 'Rssi:16/little',
             catching_case: 'signal_and_noise_are_signed_test'),
    Seed.new(fault: 'an SSID of 33 bytes accepted', file: DECODER,
             anchor: 'ssid => leading(Ssid, SsidLen, ssid_len)',
             replacement: 'ssid => binary:part(Ssid, 0, SsidLen)',
             catching_case: 'ssid_and_rates_are_bounded_by_their_arrays_test_'),
    Seed.new(fault: 'nrates of 17 read', file: DECODER,
             anchor: 'rates => leading(Rates, Nrates, nrates)',
             replacement: 'rates => binary:part(Rates, 0, Nrates)',
             catching_case: 'ssid_and_rates_are_bounded_by_their_arrays_test_'),
    Seed.new(fault: 'privacy without RSN read as open', file: DECODER,
             anchor: 'security(_Capability, none) -> legacy;',
             replacement: 'security(_Capability, none) -> open;',
             catching_case: 'security_follows_the_privacy_bit_test_'),
    Seed.new(fault: 'a record of another version decoded', file: DECODER,
             anchor: 'bss(#{version := ?ERX_BWFM_BSS_VERSION,',
             replacement: 'bss(#{version := _,',
             catching_case: 'a_record_of_another_version_is_refused_test'),
    Seed.new(fault: 'the elements kept as a sub-binary of the data', file: DECODER,
             anchor: 'Elements = binary:copy(elements(Record, IeOffset, IeLength)),',
             replacement: 'Elements = elements(Record, IeOffset, IeLength),',
             catching_case: 'the_bss_holds_no_reference_to_the_data_test')
  ].freeze

  def test_bss_cases_pass_under_eunit
    output, status = run_cases({}, ErlangBuild.eunit_spec(TESTS))
    assert status.success?, output
  end

  def test_each_seeded_fault_fails_its_case
    SEEDS.each do |seed|
      source = File.binread(File.join(ErlangBuild::ROOT, seed.file))
      assert_equal 1, source.scan(seed.anchor).size, "seed anchor for #{seed.fault} is not unique"
      output, status = run_cases({ seed.file => source.sub(seed.anchor) { seed.replacement } },
                                 ErlangBuild.eunit_spec(TESTS, seed.catching_case))
      refute status.success?, "#{seed.fault} passed:\n#{output}"
      assert_includes output, '*failed*', "#{seed.fault} did not fail a case:\n#{output}"
    end
  end

  private

  def run_cases(replaced, spec)
    Dir.mktmpdir('erx-bwfm-bss-test') do |work|
      ErlangBuild.compile(work, applications: APPLICATIONS, tests: TESTS, replaced: replaced)
      ErlangBuild.capture_eunit('gtimeout', '-k', '10', DEADLINE_SECONDS, ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                                '-eval', ErlangBuild.eunit_eval(spec),
                                chdir: work, stdin_data: '')
    end
  end
end

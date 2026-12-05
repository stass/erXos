# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require 'tmpdir'
require_relative '../fixtures/erlang_build'

# Runs test/erlang/erx_wpa_conf_tests.erl, the reader of wpa_supplicant.conf
# (docs/design-wifi.md, "Verification"), on stock's emulator (ERX_ERL and ERX_ERLC).
# Then each seeded fault, the design's and the plan's, applied to a copy of the reader,
# must fail the case named for it.
class ErxWpaConfTest < Minitest::Test
  APPLICATIONS = %w[erx erx_wifi].freeze
  TESTS = %w[test/erlang/erx_wpa_conf_tests.erl].freeze
  DEADLINE_SECONDS = '120'
  READER = 'erlang/apps/erx_wifi/src/erx_wpa_conf.erl'

  Seed = Data.define(:fault, :anchor, :replacement, :catching_case)

  SEEDS = [
    Seed.new(fault: 'an unknown key ignored',
             anchor: 'block_value(Line, Key, _Value) -> refuse(Line, Key).',
             replacement: 'block_value(_Line, Key, _Value) -> {Key, ignored}.',
             catching_case: 'refuses_an_unknown_key_test_'),
    Seed.new(fault: '`psk` taken',
             anchor: '[Secret, _] when Secret =:= <<"psk">>; Secret',
             replacement: '[Secret, _] when Secret =:= <<"psk-never">>; Secret',
             catching_case: 'refuses_a_secret_in_the_file_test_'),
    Seed.new(fault: 'a left-out `ieee80211w` read as 0',
             anchor: 'defaults(#{}) -> erx_wifi_choose:default_block().',
             replacement: 'defaults(#{}) -> (erx_wifi_choose:default_block())#{ieee80211w := 0}.',
             catching_case: 'default_block_fills_left_out_keys_test'),
    Seed.new(fault: '`NONE` beside another AKM taken',
             anchor: 'Akms = #{<<"WPA-PSK">> => psk,',
             replacement: 'Akms = #{<<"NONE">> => none, <<"WPA-PSK">> => psk,',
             catching_case: 'refuses_none_beside_another_akm_test_'),
    Seed.new(fault: 'SAE with `ieee80211w=0` taken',
             anchor: 'unprotected(#{key_mgmt := KeyMgmt, ieee80211w := 0}) -> lists:member(sae, KeyMgmt);',
             replacement: 'unprotected(#{key_mgmt := _, ieee80211w := 0}) -> false;',
             catching_case: 'refuses_sae_without_pmf_test_'),
    Seed.new(fault: 'an open block that states PMF taken',
             anchor: 'unprotected(#{key_mgmt := [none], ieee80211w := W}) -> W =/= 0;',
             replacement: 'unprotected(#{key_mgmt := [none], ieee80211w := _}) -> false;',
             catching_case: 'refuses_an_open_block_with_pmf_test_'),
    Seed.new(fault: 'a 33-byte SSID taken',
             anchor: 'byte_size(Ssid) =< 32 -> Ssid;',
             replacement: 'byte_size(Ssid) =< 33 -> Ssid;',
             catching_case: 'refuses_an_ssid_outside_its_form_or_length_test_'),
    Seed.new(fault: 'a file of wifi_conf_max + 1 bytes read',
             anchor: 'read(Bytes) when byte_size(Bytes) > ?ERX_WIFI_CONF_MAX ->',
             replacement: 'read(Bytes) when byte_size(Bytes) > ?ERX_WIFI_CONF_MAX + 1 ->',
             catching_case: 'reads_up_to_wifi_conf_max_bytes_test')
  ].freeze

  def test_wpa_conf_cases_pass_under_eunit
    output, status = run_cases({}, ErlangBuild.eunit_spec(TESTS))
    assert status.success?, output
  end

  def test_each_seeded_fault_fails_its_case
    source = File.binread(File.join(ErlangBuild::ROOT, READER))
    SEEDS.each do |seed|
      assert_equal 1, source.scan(seed.anchor).size, "seed anchor for #{seed.fault} is not unique"
      output, status = run_cases({ READER => source.sub(seed.anchor) { seed.replacement } },
                                 ErlangBuild.eunit_spec(TESTS, seed.catching_case))
      refute status.success?, "#{seed.fault} passed:\n#{output}"
      assert_includes output, '*failed*', "#{seed.fault} did not fail a case:\n#{output}"
    end
  end

  private

  def run_cases(replaced, spec)
    Dir.mktmpdir('erx-wpa-conf-test') do |work|
      ErlangBuild.compile(work, applications: APPLICATIONS, tests: TESTS, replaced: replaced)
      ErlangBuild.capture_eunit('gtimeout', '-k', '10', DEADLINE_SECONDS, ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                                '-eval', ErlangBuild.eunit_eval(spec),
                                chdir: work, stdin_data: '')
    end
  end
end

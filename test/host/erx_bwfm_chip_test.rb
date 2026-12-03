# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require 'tmpdir'
require_relative '../fixtures/erlang_build'

# Runs the EUnit cases of the chip's cores (test/erlang/erx_bwfm_chip_tests.erl and
# erx_bwfm_nvram_tests.erl; docs/design-wifi.md, "The ROM and the RAM", "The NVRAM" and
# "Waits"), compiled from source on stock's emulator. Then each seeded fault is planted and
# must fail its case: a ROM without an end accepted, a wide address's high word read as a
# descriptor, a bank count read past its four bits, an NVRAM comment line kept, the word
# count truncated to 8 bits, the token's complement dropped, a malformed macaddr accepted, a
# second macaddr accepted, and a wait's bound removed from the generated table.
class ErxBwfmChipTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)
  APPLICATIONS = %w[erx erx_wifi].freeze
  TESTS = %w[test/erlang/erx_bwfm_chip_tests.erl test/erlang/erx_bwfm_nvram_tests.erl].freeze
  CHIP = 'erlang/apps/erx_wifi/src/erx_bwfm_chip.erl'
  NVRAM = 'erlang/apps/erx_wifi/src/erx_bwfm_nvram.erl'
  WAITS = File.join(Erx::Generated::OUTPUT, 'erlang/apps/erx/src/generated/erx_abi_waits.erl')

  Fault = Data.define(:name, :source, :from, :to, :case_name)
  FAULTS = [
    Fault.new(name: 'a ROM without an end accepted', source: CHIP,
              from: 'descriptors(_Bytes, _Cores) -> throw(no_end).',
              to: 'descriptors(_Bytes, Cores) -> lists:reverse(Cores).',
              case_name: 'rom_without_an_end_is_refused_test'),
    Fault.new(name: "a wide address's high word read as a descriptor", source: CHIP,
              from: '<<_High:(Words * 32), Rest/binary>>', to: '<<_High:0, Rest/binary>>',
              case_name: 'wide_address_skips_its_high_word_test'),
    Fault.new(name: 'a bank count read past its four bits', source: CHIP,
              from: '(Cap band ?ERX_BWFM_CR4_CAP_BANKS_B_MASK) bsr ?ERX_BWFM_CR4_CAP_BANKS_B_SHIFT',
              to: 'Cap bsr ?ERX_BWFM_CR4_CAP_BANKS_B_SHIFT',
              case_name: 'ram_size_property_test'),
    Fault.new(name: 'an NVRAM comment line kept', source: NVRAM,
              from: "kept(<<\"#\", _/binary>>) -> [];\n", to: '',
              case_name: 'comment_lines_are_dropped_test'),
    Fault.new(name: 'the word count truncated', source: NVRAM,
              from: ' Words:16/little,', to: ' (Words band 16#FF):16/little,',
              case_name: 'token_counts_words_and_their_complement_test'),
    Fault.new(name: "the token's complement dropped", source: NVRAM,
              from: '(bnot Words):16/little', to: '0:16/little',
              case_name: 'token_counts_words_and_their_complement_test'),
    Fault.new(name: 'a malformed macaddr accepted', source: NVRAM,
              from: "hex(_Byte) -> throw(macaddr).", to: 'hex(Byte) -> Byte band 16#F.',
              case_name: 'macaddr_forms_test'),
    Fault.new(name: 'a second macaddr accepted', source: NVRAM,
              from: '[_, _ | _] -> throw(macaddr)', to: '[Mac, _ | _] -> address(Mac)',
              case_name: 'second_macaddr_is_refused_test'),
    Fault.new(name: "a wait's bound removed", source: WAITS,
              from: "      ht => 1000,\n", to: "",
              case_name: 'wait_table_names_every_wait_with_its_bound_test')
  ].freeze

  def test_chip_cores_pass_under_eunit
    Dir.mktmpdir('erx-bwfm-chip') do |work|
      ErlangBuild.compile(work, applications: APPLICATIONS, tests: TESTS)
      output, status = eunit(work, ErlangBuild.eunit_spec(TESTS))
      assert ErlangBuild.eunit_passed?(output, status), output
    end
  end

  def test_each_seeded_fault_is_caught
    FAULTS.each do |fault|
      text = File.read(File.join(ROOT, fault.source))
      assert_equal 1, text.scan(fault.from).size, "#{fault.name}: its text must occur once in #{fault.source}"
      Dir.mktmpdir('erx-bwfm-chip-fault') do |work|
        ErlangBuild.compile(work, applications: APPLICATIONS, tests: TESTS,
                                  replaced: { fault.source => text.sub(fault.from, fault.to) })
        output, status = eunit(work, ErlangBuild.eunit_spec(TESTS, fault.case_name))
        refute status.success?, "#{fault.name} passed #{fault.case_name}:\n#{output}"
      end
    end
  end

  private

  def eunit(work, spec)
    ErlangBuild.capture_eunit('gtimeout', '-k', '10', '300', ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                              '-eval', ErlangBuild.eunit_eval(spec), chdir: work, stdin_data: '')
  end
end

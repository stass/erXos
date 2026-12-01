# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require 'open3'
require 'tmpdir'
require_relative '../fixtures/erlang_build'

# Runs test/erlang/erx_pci_tests.erl, the holder's side of the pci facet
# (docs/design-virtio-pci.md, "The drivers"), erx_pci, over the facet registry and a
# stand-in connection agent (test/erlang/erx_pci_grant.erl) on stock's emulator (ERX_ERL
# and ERX_ERLC, which make check supplies). erx_pci's wait for its grant is shortened to
# GRANT_WAIT_MS, and the cases are given the same value. Then each seeded fault is
# compiled in place of the module, and the cases must fail on it.
class ErxPciTest < Minitest::Test
  APPLICATIONS = %w[erx].freeze
  TESTS = %w[test/erlang/stand_in/erx.erl test/erlang/erx_pci_grant.erl test/erlang/erx_pci_tests.erl].freeze
  CLIENT = 'erlang/apps/erx/src/erx_pci.erl'
  ROOT = File.expand_path('../..', __dir__)
  GRANT_WAIT_MS = 300
  # The wait's definition, replaced by its shortened value.
  SHORTENED = { '-define(GRANT_WAIT_MS, (?ERX_BLK_CALL_TIMEOUT_MS - 3 * ?TIMEOUT_MS)).' => "-define(GRANT_WAIT_MS, #{GRANT_WAIT_MS})." }.freeze

  Fault = Data.define(:name, :from, :to)
  FAULTS = [
    Fault.new(name: 'the registry read once, with no wait for the grant',
              from: 'erx_facets:await(pci, none, ?GRANT_WAIT_MS)',
              to: 'case erx_facets:find(pci) of undefined -> timeout; Found -> {ok, Found} end')
  ].freeze

  def test_pci_client_cases_pass_under_eunit
    output, status = run_cases(shortened)
    assert status.success?, output
  end

  def test_each_seeded_fault_is_caught
    FAULTS.each do |fault|
      text = shortened
      assert_equal 1, text.scan(fault.from).size, "#{fault.name}: its text must occur once in #{CLIENT}"
      output, status = run_cases(text.sub(fault.from, fault.to))
      refute status.success?, "#{fault.name} passed:\n#{output}"
      assert_match(/Failed: [1-9]/, output, fault.name)
    end
  end

  def self.shortened_client
    SHORTENED.reduce(File.read(File.join(ROOT, CLIENT))) do |text, (from, to)|
      raise ArgumentError, "#{from} must occur once in #{CLIENT}" unless text.scan(from).size == 1

      text.sub(from, to)
    end
  end

  private

  def shortened = self.class.shortened_client

  def run_cases(client)
    Dir.mktmpdir('erx-pci-test') do |work|
      ErlangBuild.compile(work, applications: APPLICATIONS, tests: TESTS, replaced: { CLIENT => client },
                                defines: ["SHORT_PCI_GRANT_WAIT_MS=#{GRANT_WAIT_MS}"])
      ErlangBuild.capture_eunit('gtimeout', '-k', '10', '60', ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                                '-eval', ErlangBuild.eunit_eval('erx_pci_tests'),
                                chdir: work, stdin_data: '')
    end
  end
end

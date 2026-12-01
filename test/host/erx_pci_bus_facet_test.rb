# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require 'fileutils'
require 'tmpdir'
require_relative '../fixtures/erlang_build'
require_relative '../../tools/lib/erx/abi'

# Runs test/erlang/erx_pci_bus_facet_tests.erl, the case of the pci_bus facet's floor
# (docs/design-pcie.md, "The rows and the facets' limits"), compiled from source on
# stock's emulator (ERX_ERL and ERX_ERLC, which make check supplies): the widest report
# fits pci_bus_max_request_min. Then the seeded fault, pcie_functions_max raised so the
# widest report passes the floor, is compiled against a header generated from the
# seeded ABI, and the case must fail on it.
class ErxPciBusFacetTest < Minitest::Test
  APPLICATIONS = %w[erx_domain].freeze
  TESTS = %w[test/erlang/erx_pci_bus_facet_tests.erl].freeze
  CASES = 'erx_pci_bus_facet_tests'
  ROOT = File.expand_path('../..', __dir__)
  FORMAT = 'abi/formats/pcie.txt'
  SEED_FROM = 'limit pcie_functions_max u32 32'
  SEED_TO = 'limit pcie_functions_max u32 64'

  def test_the_widest_report_fits_the_floor
    Dir.mktmpdir('erx-pci-bus-facet-test') do |work|
      ErlangBuild.compile(work, applications: APPLICATIONS, tests: TESTS)
      output, status = eunit(work)
      assert status.success?, output
    end
  end

  def test_a_report_past_the_floor_is_caught
    Dir.mktmpdir('erx-pci-bus-facet-fault') do |work|
      include_dir = seeded_header(work)
      ErlangBuild.compile(work, applications: APPLICATIONS, tests: TESTS, includes: [include_dir])
      output, status = eunit(work)
      refute status.success?, "pcie_functions_max raised to 64 passed #{CASES}:\n#{output}"
      assert_match(/Failed: [1-9]/, output)
    end
  end

  private

  # Writes generated/erx_abi.hrl from a copy of the ABI whose pcie_functions_max is
  # raised; returns the directory to search for it.
  def seeded_header(work)
    abi = File.join(work, 'abi-root')
    FileUtils.mkdir_p(abi)
    FileUtils.cp_r(File.join(ROOT, 'abi'), abi)
    format = File.join(abi, FORMAT)
    text = File.read(format)
    assert_equal 1, text.scan(SEED_FROM).size, "the seed must edit exactly one place in #{FORMAT}"
    File.write(format, text.sub(SEED_FROM, SEED_TO))
    schema = Erx::ABI::Model.validate(Erx::ABI::Sources.read(root: abi))
    header = File.join(work, 'include', 'generated', 'erx_abi.hrl')
    FileUtils.mkdir_p(File.dirname(header))
    File.write(header, Erx::ABI::ErlangEmitter.header(schema))
    File.dirname(File.dirname(header))
  end

  def eunit(work)
    ErlangBuild.capture_eunit('gtimeout', '-k', '10', '300', ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                              '-eval', ErlangBuild.eunit_eval(CASES),
                              chdir: work, stdin_data: '')
  end
end

# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require 'tmpdir'
require_relative '../fixtures/erlang_build'

# Runs test/erlang/erx_virtio_net_tests.erl, the virtio network driver over a PCIe function
# the test plays (docs/design-virtio-pci.md, "Host tests", the drivers' hosted row), on
# stock's emulator with the device NIF, the interrupt line and erx's facets stood in. The
# driver lives in erx_net's erxos directory, outside the application the stack ships, so it
# is compiled beside the test modules. Then the seeded faults the case exists for.
class ErxVirtioNetTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)
  APPLICATIONS = %w[erx erx_net].freeze
  DRIVER = 'erlang/apps/erx_net/erxos/erx_virtio_net.erl'
  TRANSPORT = 'erlang/apps/erx/src/erx_virtio.erl'
  LOG = 'erlang/apps/erx/src/erx_log.erl'
  TESTS = ['test/erlang/stand_in/erx.erl', 'test/erlang/stand_in/erx_device.erl',
           'test/erlang/stand_in/erx_irq_line.erl', DRIVER, 'test/erlang/erx_pci_grant.erl',
           'test/erlang/erx_virtio_net_tests.erl'].freeze
  INCLUDES = [File.join(ROOT, 'erlang/apps/erx_net/include')].freeze

  Fault = Data.define(:name, :from, :to, :path)
  FAULTS = [
    # The ISR's queue bit alone: a configuration change is never seen, so the link's
    # change is missed.
    Fault.new(name: "interrupt/3 on pci answering the ISR's queue bit alone",
              from: "Read(isr_status) band 3.", to: "Read(isr_status) band 1.", path: TRANSPORT)
  ].freeze

  def test_the_pci_case_passes
    output, status = run_cases({})
    assert status.success?, output
    assert_match(/(?:\d+ tests|Test) passed/, output)
  end

  def test_each_seeded_fault_is_caught
    FAULTS.each do |fault|
      text = File.read(File.join(ROOT, fault.path))
      assert_equal 1, text.scan(fault.from).size, "#{fault.name}: its text must occur once in #{fault.path}"
      output, status = run_cases({ fault.path => text.sub(fault.from) { fault.to } })
      refute status.success?, "#{fault.name} passed:\n#{output}"
      assert_match(/Failed: [1-9]/, output, fault.name)
    end
  end

  private

  def run_cases(faulted)
    Dir.mktmpdir('erx-virtio-net-test') do |work|
      log = File.read(File.join(ROOT, 'test/fixtures/erx_log_standin.erl'))
      ErlangBuild.compile(work, applications: APPLICATIONS, tests: TESTS, includes: INCLUDES,
                                replaced: { LOG => log }.merge(faulted))
      ErlangBuild.capture_eunit('gtimeout', '-k', '10', '120', ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                                '-eval', ErlangBuild.eunit_eval('erx_virtio_net_tests'),
                                chdir: work, stdin_data: '')
    end
  end
end

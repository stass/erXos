# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require 'tmpdir'
require_relative '../fixtures/erlang_build'

# Runs test/erlang/erx_virtio_console_tests.erl, the EUnit cases of the driver's
# format_status/1 and of the driver over a PCIe function the test plays, against
# erx_virtio_console compiled from source with the rest of its application on stock's
# emulator (ERX_ERL and ERX_ERLC, which make check supplies), the device NIF, the
# interrupt line, erx's facets and the kernel log stood in. Then the seeded fault the
# record's name case exists for (docs/design-virtio-pci.md, "Host tests").
class ErxVirtioConsoleTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)
  # The application, compiled whole (ErlangBuild), the stand-ins and the suite.
  APPLICATIONS = %w[erx_uart].freeze
  TESTS = %w[test/erlang/stand_in/erx.erl test/erlang/stand_in/erx_device.erl test/erlang/stand_in/erx_irq_line.erl
             test/erlang/erx_pci_grant.erl test/erlang/erx_virtio_console_tests.erl].freeze
  LOG = 'erlang/apps/erx/src/erx_log.erl'
  RECORD = 'erlang/apps/erx/src/erx_device_record.erl'
  DRIVER = 'erlang/apps/erx_uart/src/erx_virtio_console.erl'
  # erx_pci, whose wait for the pci grant is shortened, so a bring-up run inside the start
  # gives up within a case's time.
  PCI = 'erlang/apps/erx/src/erx_pci.erl'
  PCI_WAIT = { '-define(GRANT_WAIT_MS, (?ERX_BLK_CALL_TIMEOUT_MS - 3 * ?TIMEOUT_MS)).' => '-define(GRANT_WAIT_MS, 300).' }.freeze

  def test_the_cases_pass_under_eunit
    output, status = run_cases({})
    assert status.success?, output
    assert_match(/(?:\d+ tests|Test) passed/, output)
  end

  # A record named by its path alone: the PCI console's start raises, and its line tree
  # has no child id.
  def test_where_taking_path_alone_fails_the_pci_cases
    from = "where(#{'#'}{path := Path}) -> Path;\nwhere(#{'#'}{place := Place}) -> Place.\n"
    text = File.read(File.join(ROOT, RECORD))
    assert_equal 1, text.scan(from).size
    output, status = run_cases({ RECORD => text.sub(from) { "where(#{'#'}{path := Path}) -> Path.\n" } })
    refute status.success?, 'the cases passed'
    assert_match(/a_pci_console_logs_its_place_test_[^\n]*\*failed\*/, output)
    assert_match(/a_pci_console_is_opened_mastered_and_served_test_[^\n]*\*failed\*/, output)
  end

  # The bring-up run inside the start: the start waits for a grant that arrives only after
  # it, so the console started before its grant never comes up.
  def test_a_bring_up_inside_the_start_fails_the_grant_case
    from = "    {ok, {bringing_up, Spec, Owner}, {continue, bring_up}}.\n"
    text = File.read(File.join(ROOT, DRIVER))
    assert_equal 1, text.scan(from).size
    to = "    {noreply, State} = handle_continue(bring_up, {bringing_up, Spec, Owner}),\n    {ok, State}.\n"
    output, status = run_cases({ DRIVER => text.sub(from, to) })
    refute status.success?, 'the cases passed'
    assert_match(/a_pci_console_started_before_its_grant_comes_up_once_granted_test_[^\n]*\*failed\*/, output)
  end

  private

  def pci_shortened
    PCI_WAIT.reduce(File.read(File.join(ROOT, PCI))) do |text, (from, to)|
      assert_equal 1, text.scan(from).size, "#{from} must occur once in #{PCI}"
      text.sub(from, to)
    end
  end

  def run_cases(faulted)
    Dir.mktmpdir('erx-virtio-console-test') do |work|
      log = File.read(File.join(ROOT, 'test/fixtures/erx_log_standin.erl'))
      replaced = { LOG => log, PCI => pci_shortened }.merge(faulted)
      ErlangBuild.compile(work, applications: APPLICATIONS, tests: TESTS, replaced: replaced)
      ErlangBuild.capture_eunit('gtimeout', '-k', '10', '60', ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                                '-eval', ErlangBuild.eunit_eval('erx_virtio_console_tests'),
                                chdir: work, stdin_data: '')
    end
  end
end

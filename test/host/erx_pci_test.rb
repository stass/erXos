# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require 'open3'
require 'tmpdir'
require_relative '../fixtures/erlang_build'

# Runs test/erlang/erx_pci_tests.erl, the holder's side of the pci facet
# (docs/design-virtio-pci.md, "The drivers"), erx_pci, over erx's stand-in facet lookup
# on stock's emulator (ERX_ERL and ERX_ERLC, which make check supplies).
class ErxPciTest < Minitest::Test
  APPLICATIONS = %w[erx].freeze
  TESTS = %w[test/erlang/stand_in/erx.erl test/erlang/erx_pci_tests.erl].freeze

  def test_pci_client_cases_pass_under_eunit
    Dir.mktmpdir('erx-pci-test') do |work|
      ErlangBuild.compile(work, applications: APPLICATIONS, tests: TESTS)
      output, status = ErlangBuild.capture_eunit('gtimeout', '-k', '10', '60', ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                                                 '-eval', ErlangBuild.eunit_eval('erx_pci_tests'),
                                                 chdir: work, stdin_data: '')
      assert status.success?, output
    end
  end
end

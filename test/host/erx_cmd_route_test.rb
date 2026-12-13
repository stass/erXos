# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require 'tmpdir'
require_relative '../fixtures/erlang_build'

# Runs test/erlang/erx_cmd_route_tests.erl, the EUnit cases of the command shell's
# `route` and `netstat -rn` (docs/design-network-stack.md, "Routes root adds"), against the
# erx_shell application compiled from source with warnings as errors on stock's emulator
# (ERX_ERL and ERX_ERLC). The file client is compiled with TEST, so the round-trip case can
# hand it a counting file module. Then the design's seeded faults: a stat before the open
# of ctl, which the three round trips of `route add` catch; a write of an `unknown` answer
# made again; and a destination whose host bits are kept.
class ErxCmdRouteTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)
  ROUTE = 'erlang/apps/erx_shell/src/erx_cmd_route.erl'
  SVC_CLIENT = 'erlang/apps/erx/src/erx_svc_client.erl'
  APPLICATIONS = %w[erx erx_net_client erx_shell].freeze
  TESTS = %w[test/erlang/erx_cmd_route_tests.erl].freeze
  OPEN = '    case Files:open(Path, [write, raw, binary]) of'
  STAT_FIRST = "    _ = Files:read_file_info(Path, [raw]),\n#{OPEN}".freeze
  WRITE = 'changed(outcome(Request, Write(ctl_line(Request))), Ctx);'
  RETRY = 'changed(outcome(Request, case Write(ctl_line(Request)) of unknown -> Write(ctl_line(Request)); ' \
          'Answer -> Answer end), Ctx);'
  MASKED = '{masked(address(Address), plen(Len)), plen(Len), false, Address}'
  UNMASKED = '{address(Address), plen(Len), false, Address}'

  def test_route_and_netstat_cases_pass_under_eunit
    output, status = eunit({})
    assert status.success?, output
  end

  def test_seeded_stat_before_the_open_is_caught
    output, status = eunit(SVC_CLIENT => seeded(SVC_CLIENT, OPEN, STAT_FIRST))
    refute status.success?, output
    assert_match(/route_add_takes_three_round_trips_test.*failed/, output)
  end

  def test_seeded_retry_of_an_unknown_answer_is_caught
    output, status = eunit(ROUTE => seeded(ROUTE, WRITE, RETRY))
    refute status.success?, output
    assert_match(/unknown_is_written_once_test.*failed/, output)
  end

  def test_seeded_destination_kept_unmasked_is_caught
    output, status = eunit(ROUTE => seeded(ROUTE, MASKED, UNMASKED))
    refute status.success?, output
    assert_match(/ctl_lines_test_.*failed/m, output)
  end

  private

  def seeded(path, exact, faulty)
    text = File.read(File.join(ROOT, path))
    assert_equal 1, text.scan(exact).size, "#{path}: the seed's text must occur once"
    text.sub(exact) { faulty }
  end

  # The file client is always compiled with TEST, so that command/4 is exported.
  def eunit(replaced)
    sources = { SVC_CLIENT => File.read(File.join(ROOT, SVC_CLIENT)) }.merge(replaced)
    Dir.mktmpdir('erx-cmd-route-test') do |work|
      ErlangBuild.compile(work, applications: APPLICATIONS, tests: TESTS, replaced: sources, defines: ['TEST'])
      ErlangBuild.capture_eunit('gtimeout', '-k', '10', '300', ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                                '-eval', ErlangBuild.eunit_eval('erx_cmd_route_tests'),
                                chdir: work, stdin_data: '')
    end
  end
end

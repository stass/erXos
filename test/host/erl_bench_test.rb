# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require 'open3'
require_relative '../../tools/lib/erx/erl_bench'

# The Erlang workload rows' harness (tools/lib/erx/erl_bench.rb): what each boot asks of
# erx_erl_bench and the Erlang text both systems hand it, which stock OTP must read as
# the map the guest takes.
class ErlBenchTest < Minitest::Test
  PATHS = { tmp: '/tmp', data: '/data', archive: '/bench/erl/erx_net.tar', digests: '/bench/erl/erx_net.digests',
            rel: '/bench/erl/erx_bench_start.rel', erl: '/otp/bin/erlexec' }.freeze

  def test_the_erl_boot_holds_both_benchmarks
    assert Erx::BenchSuite::BOOTS.key?(Erx::ErlBench::BOOT)
    erl = Erx::BenchSuite.benchmark('erl').landing.fetch('erl').map(&:operation)
    start = Erx::BenchSuite.benchmark('erl-start').landing.fetch('erl').map(&:operation)
    assert_equal %w[tar-extract compile compile kv-fsync], erl
    assert_equal %w[node], start
  end

  def test_whole_jobs_take_their_own_sizes_and_kv_fsync_keeps_expensives
    profiles = Erx::ErlBench.asked(Erx::BenchSuite.benchmark('erl'), clock: 'counter').benchmarks.first.profiles
    assert_equal [1, 20], profiles.fetch('compile').then { |profile| [profile.warmup, profile.samples] }
    assert_equal [1, 20], profiles.fetch('tar-extract').then { |profile| [profile.warmup, profile.samples] }
    assert_equal [10, 100], profiles.fetch('kv-fsync').then { |profile| [profile.warmup, profile.samples] }
  end

  # Linux's /init takes the text from the kernel's command line, which splits at spaces and
  # gives double quotes a meaning of its own, so the text holds neither.
  def test_the_guests_text_is_one_word_without_double_quotes
    text = guests('erl')
    refute_match(/[\s"]/, text)
  end

  def test_stock_otp_reads_the_guests_text_as_the_guests_maps
    output = evaluate(guests('erl'))
    assert_includes output, 'benchmark => <<"erl">>'
    assert_includes output, 'warmup => 1,samples => 20,cells => [#{operation => <<"tar-extract">>,parameters => #{}},' \
                            '#{operation => <<"compile">>,parameters => #{}},' \
                            "\#{operation => <<\"compile\">>,parameters => \#{'schedulers-online' => 1}}]"
    assert_includes output, 'warmup => 10,samples => 100,cells => [#{operation => <<"kv-fsync">>,parameters => #{}}]'
    assert_includes output, 'archive => <<"/bench/erl/erx_net.tar">>'
    node = evaluate(guests('erl-start'))
    assert_includes node, 'cells => [#{operation => <<"node">>,parameters => #{schedulers => 1}}]'
  end

  # erXos's created domain runs one scheduler (the users share caps its grant at 0.9 CPU, and
  # the scheduler count follows the grant's rate), so Linux's node runs +S 1, whatever CPUs the
  # erl boot has.
  def test_the_start_node_asks_one_scheduler
    cell = Erx::BenchSuite.benchmark('erl-start').landing.fetch('erl').first
    assert_equal({ 'schedulers' => 1 }, cell.parameters)
  end

  def test_a_path_that_is_not_plain_is_refused
    assert_raises(Erx::Error) { Erx::ErlBench.guests(asked('erl'), PATHS.merge(tmp: "/tmp'),x")) }
  end

  private

  def asked(name) = Erx::ErlBench.asked(Erx::BenchSuite.benchmark(name), clock: 'monotonic')

  def guests(name) = Erx::ErlBench.guests(asked(name), PATHS)

  def evaluate(text)
    output, status = Open3.capture2e(ENV.fetch('ERX_ERL', 'erl'), '-noshell', '-eval',
                                     "io:format(\"~0p~n\",[#{text}]),halt().", stdin_data: '')
    assert status.success?, output
    output
  end
end

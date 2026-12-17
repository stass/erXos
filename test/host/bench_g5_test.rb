# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require 'open3'
require 'tmpdir'
require_relative '../../tools/lib/erx/bench_g5'

# Gate G5's plan and report (tools/lib/erx/bench_g5.rb): the points it gives root's
# shell start and stop each run's fixture package in order, a run is complete only when
# every session measured from its flavour's package and every start and stop answered ok,
# and a speedup is unknown, never a number, where a flavour did not report. Nothing boots here.
class BenchG5Test < Minitest::Test
  G5 = Erx::BenchG5
  PLAN = G5::Plan.new(accel: 'hvf', length: 10, samples: 3, rounds: 1, wait_seconds: 1)
  EMU = "G5LINE 41 2.512000 notice: erx_g5: g5emu {g5,emu,900,120,5000,80,0,30,6,16,13,[40,42,41],[10,10,10],[20,20,20],[90,95,91]}\r\n"
  JIT = "G5LINE 57 3.104000 notice: erx_g5: g5jit {g5,jit,1500,120,5000,300,0,40,6,26,13,[10,11,10],[5,5,5],[10,10,10],[30,30,30]}\r\n"
  DONE = "G5DONE [{<<\"g5emu\">>,ok,true,ok},{<<\"g5jit\">>,ok,true,ok}]\r\n"
  # The line the boot's QEMU appends, as its report's argv holds it.
  APPENDED = "erx.hostlink=1 #{G5::KERNEL_WORDS}"
  QEMU_ARGV = ['qemu-system-aarch64', '-kernel', 'slot.boot', '-append', APPENDED].freeze
  BOOT = "erx: boot image build 05290717349d9c63 index 80 flags 0x1 archive 0x40231000+0x224a000 bootargs #{APPENDED.bytesize}\r\n"
  TRACE_ON = "kernel trace rings: on; expect slower IPC and switches (erx.trace=0 turns them off)\r\n"

  def report(text, argv: QEMU_ARGV)
    G5.report(plan: PLAN, guest: G5.read_log(text.b).merge('qemu_argv' => argv), build: {}, host: 'host', load: {},
                    now: Time.at(0).utc)
  end

  # The planning path `tools/erx bench g5` takes before the boot: the HVF plan's points
  # from root's command shell, whose expression starts and stops each run's package in turn.
  def test_the_hvf_plan_starts_and_stops_each_run_in_order
    plan = G5::PLANS.fetch('hvf')
    points = G5.points(Erx::ProductionImage::Run::RELEASE_SHELL, plan: plan)
    assert_equal %w[release-shell erlang-shell g5-done], points.map { |point| point.fetch(:name) }
    typed = points.fetch(1).fetch(:type)
    assert_includes typed, 'lists:map(Run, [<<"g5emu">>,<<"g5jit">>,<<"g5emu">>,<<"g5jit">>])'
    refute_match G5::LINE, typed, 'the echo of the expression reads as a session line'
    assert_equal "{100000,5}.\n", G5.plan_term(plan)
    assert_equal %w[g5emu g5jit], G5::APPS.values.map(&:name)
  end

  def test_a_run_whose_sessions_measured_and_stopped_is_complete_with_its_speedups
    result = report("#{BOOT}Eshell V16\r\n#{EMU}#{JIT}#{DONE}")
    assert result.fetch('complete')
    assert_equal({ 'sort' => 4.1, 'json_encode' => 2.0, 'json_decode' => 2.0, 'scan' => 3.03 }, result.fetch('speedup'))
    assert_equal 300, result.dig('medians', 'jit', 'prepare_us')
  end

  def test_a_session_that_did_not_start_log_or_stop_leaves_the_run_incomplete
    ['G5DONE [{<<"g5emu">>,ok,true,ok},{<<"g5jit">>,ok,false,ok}]',
     'G5DONE [{<<"g5emu">>,ok,true,ok},{<<"g5jit">>,{error,enomem},false,ok}]',
     'G5DONE [{<<"g5emu">>,ok,true,ok},{<<"g5jit">>,ok,true,{error,enoent}}]',
     'G5DONE [{<<"g5emu">>,ok,true,ok}]'].each do |done|
      refute report("#{BOOT}#{EMU}#{JIT}#{done}\r\n").fetch('complete'), done
    end
    refute report("#{BOOT}#{EMU}#{JIT}").fetch('complete'), 'no G5DONE line'
    refute report("#{EMU}#{JIT}#{DONE}").fetch('complete'), 'no boot line'
    refute report("#{BOOT.sub(/bootargs \d+/, 'bootargs 0')}#{EMU}#{JIT}#{DONE}").fetch('complete'), 'the kernel was given no words'
    refute report("#{BOOT.sub(/bootargs \d+/, 'bootargs 14')}#{EMU}#{JIT}#{DONE}").fetch('complete'), 'the kernel was given the host link word alone'
    refute report("#{BOOT}#{EMU}#{JIT.delete_prefix('G5LINE ')}#{DONE}").fetch('complete'), "only the console's copy of g5jit's record"
    refute report("#{BOOT}#{EMU}#{JIT.sub(',300,0,', ',300,2,')}#{DONE}").fetch('complete'), 'a refused prepare'
    refute report("#{BOOT}#{EMU}#{JIT.sub('{g5,jit,', '{g5,emu,')}#{DONE}").fetch('complete'), 'g5jit ran the interpreter'
  end

  # The report's kernel line is the one the boot's QEMU appended, and a run is complete
  # only if the kernel reported a line of its length and its trace rings were off.
  def test_the_kernel_line_is_the_appended_one_and_the_trace_rings_were_off
    result = report("#{BOOT}#{EMU}#{JIT}#{DONE}")
    assert_equal APPENDED, result.fetch('kernel_line')
    assert_includes APPENDED.split(' '), Erx::KernelWords::TRACE_OFF
    refute report("#{TRACE_ON}#{BOOT}#{EMU}#{JIT}#{DONE}").fetch('complete'), 'the trace rings were on'
    refute report("#{BOOT}#{EMU}#{JIT}#{DONE}", argv: QEMU_ARGV.take(3)).fetch('complete'), 'the boot appended no line'
    refute report("#{BOOT}#{EMU}#{JIT}#{DONE}", argv: nil).fetch('complete'), 'QEMU wrote no report'
  end

  # The fixture's line, from erx_g5 built and run on the host's OTP, reads as the
  # harness reads a session's line, with the measurement's whole term on the one line.
  def test_the_fixture_line_reads_as_a_session_line
    Dir.mktmpdir('erx-g5-') do |directory|
      capture('gtimeout', '-k', '10', '120', ENV.fetch('ERX_ERLC'), '-o', directory, File.expand_path('../fixtures/app_g5/lib/erx_g5/src/erx_g5.erl', __dir__))
      line = capture('gtimeout', '-k', '10', '120', ENV.fetch('ERX_ERL'), '-noshell', '-pa', directory, '-eval',
                     'io:format("G5LINE ~ts~n", [erx_g5:line(<<"g5jit">>, 900, 50, 2)]), halt().')
      match = G5::LINE.match(line.b)
      assert match, line
      assert_equal 'g5jit', match[:package]
    end
  end

  def test_a_missing_flavour_or_an_empty_sample_list_is_unknown_not_a_number
    result = report("#{EMU}#{JIT.sub('[30,30,30]', '[]')}#{DONE}")
    refute result.fetch('complete')
    assert_nil result.dig('medians', 'jit')
    assert_equal [nil], result.fetch('speedup').values.uniq
    assert_equal '{<<"g5emu">>,?}', G5.read_log("G5DONE {<<\"g5emu\">>,\xff}\n".b).fetch('ends')
  end

  private

  def capture(*argv)
    output, status = Open3.capture2(*argv, stdin_data: '')
    assert status.success?, "#{argv.first}: #{output}"
    output
  end
end

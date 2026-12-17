# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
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
  BOOT = "erx: boot image build 05290717349d9c63 index 80 flags 0x1 archive 0x40231000+0x224a000 bootargs 11\r\n"

  def report(text)
    G5.report(plan: PLAN, guest: G5.read_log(text.b), build: {}, host: 'host', load: {}, now: Time.at(0).utc)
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
    refute report("#{BOOT.sub('bootargs 11', 'bootargs 0')}#{EMU}#{JIT}#{DONE}").fetch('complete'), 'the kernel was given no words'
    refute report("#{BOOT}#{EMU}#{JIT.delete_prefix('G5LINE ')}#{DONE}").fetch('complete'), "only the console's copy of g5jit's record"
    refute report("#{BOOT}#{EMU}#{JIT.sub(',300,0,', ',300,2,')}#{DONE}").fetch('complete'), 'a refused prepare'
    refute report("#{BOOT}#{EMU}#{JIT.sub('{g5,jit,', '{g5,emu,')}#{DONE}").fetch('complete'), 'g5jit ran the interpreter'
  end

# The firmware tree's /chosen carries the kernel's words as bootargs, and a line the
# tree's string cannot hold, or that is not kernel words, is refused.
def test_the_firmware_tree_carries_the_kernel_line_as_bootargs
  choice = Erx::BootRecord::Choice.new(slot: Erx::BootRecord::SLOTS.keys.first, offset: 0, length: 64)
  assert_includes Erx::MediumBoot.chosen_source(choice, kernel_line: G5::KERNEL_LINE), "bootargs = \"erx.trace=0\";"
  refute_includes Erx::MediumBoot.chosen_source(choice), 'bootargs'
  ['erx.arg="x"', "erx.trace=0\nerx.det=1"].each do |line|
    assert_raises(Erx::Error) { Erx::MediumBoot.chosen_source(choice, kernel_line: line) }
  end
end

  def test_a_missing_flavour_or_an_empty_sample_list_is_unknown_not_a_number
    result = report("#{EMU}#{JIT.sub('[30,30,30]', '[]')}#{DONE}")
    refute result.fetch('complete')
    assert_nil result.dig('medians', 'jit')
    assert_equal [nil], result.fetch('speedup').values.uniq
    assert_equal '{<<"g5emu">>,?}', G5.read_log("G5DONE {<<\"g5emu\">>,\xff}\n".b).fetch('ends')
  end
end

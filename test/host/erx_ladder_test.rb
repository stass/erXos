# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require 'open3'
require 'tmpdir'
require_relative '../fixtures/erlang_build'

# Runs test/erlang/erx_ladder_tests.erl, the EUnit cases of the recovery ladder, the
# window rule and the pause, against erx_ladder compiled from source on stock's emulator
# (ERX_ERL and ERX_ERLC). Then each seeded fault that docs/design-recovery.md's layer-1
# tests name for erx_ladder, applied to a copy of the module, must fail every case named
# for it, which shows those cases run the code the fault breaks.
class ErxLadderTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)
  MODULE_SOURCE = File.join(ROOT, 'erlang/apps/erx/src/erx_ladder.erl')
  TESTS_SOURCE = File.join(ROOT, 'test/erlang/erx_ladder_tests.erl')
  EXHAUSTIVE = 'every_sequence_of_eight_climbs_by_the_failures_since_the_last_success_test'
  WINDOW = 'the_window_holds_the_fourth_start_until_the_first_leaves_it_test'

  Seed = Data.define(:fault, :anchor, :replacement, :catching_cases)

  SEEDS = [
    Seed.new(fault: 'a success that does not clear the count',
             anchor: 'succeeded(#ladder{} = Ladder) -> Ladder#ladder{count = 0}.',
             replacement: 'succeeded(#ladder{} = Ladder) -> Ladder.',
             catching_cases: [EXHAUSTIVE, 'four_failures_reach_the_fourth_rung_and_a_success_clears_it_test']),
    Seed.new(fault: "a rung that absorbs one failure fewer than its count",
             anchor: 'select([{Rung, Absorbs} | _], Count) when Count =< Absorbs -> Rung;',
             replacement: 'select([{Rung, Absorbs} | _], Count) when Count < Absorbs -> Rung;',
             catching_cases: [EXHAUSTIVE, 'sd_ladder_takes_each_rung_for_its_count_test']),
    Seed.new(fault: "an off-by-one in the window's comparison",
             anchor: 'Recent = [T || T <- Times, Now - T < Window],',
             replacement: 'Recent = [T || T <- Times, Now - T =< Window],',
             catching_cases: [WINDOW]),
    Seed.new(fault: 'the window admitting one start past its Max',
             anchor: 'case length(Recent) < Max of',
             replacement: 'case length(Recent) =< Max of',
             catching_cases: [WINDOW]),
    Seed.new(fault: 'a pause that passes its cap',
             anchor: '{Next, Pause#pause{next = min(2 * Next, Cap)}}.',
             replacement: '{Next, Pause#pause{next = 2 * Next}}.',
             catching_cases: ['the_pause_doubles_from_its_first_wait_to_its_cap_and_stays_test']),
    Seed.new(fault: 'a reset that keeps the doubled wait',
             anchor: 'reset_pause(#pause{first = First} = Pause) -> Pause#pause{next = First}.',
             replacement: 'reset_pause(#pause{first = _First} = Pause) -> Pause.',
             catching_cases: ['a_reset_starts_the_pause_again_from_its_first_wait_test'])
  ].freeze

  def test_ladder_cases_pass_under_eunit
    output, status = eunit(File.binread(MODULE_SOURCE), warnings_as_errors: true)
    assert status.success?, output
  end

  def test_each_seeded_fault_fails_its_cases
    source = File.binread(MODULE_SOURCE)
    SEEDS.each do |seed|
      assert_equal 1, source.scan(seed.anchor).size, "no single anchor for #{seed.fault} in #{MODULE_SOURCE}"
      output, status = eunit(source.sub(seed.anchor) { seed.replacement }, warnings_as_errors: false)
      refute status.success?, "#{seed.fault} passed every case:\n#{output}"
      seed.catching_cases.each do |name|
        assert_match(/#{name}\.\.\.(\[[^\]]*\] )?\*failed\*/, output, "#{name} did not catch #{seed.fault}")
      end
    end
  end

  private

  def eunit(module_text, warnings_as_errors:)
    Dir.mktmpdir('erx-ladder-test') do |work|
      module_path = File.join(work, 'erx_ladder.erl')
      File.binwrite(module_path, module_text)
      flags = warnings_as_errors ? ['-Werror'] : []
      output, status = Open3.capture2e(ENV.fetch('ERX_ERLC'), *flags, '-o', work, module_path, TESTS_SOURCE,
                                       stdin_data: '')
      return [output, status] unless status.success?

      ErlangBuild.capture_eunit('gtimeout', '-k', '10', '120', ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                                '-eval', ErlangBuild.eunit_eval('erx_ladder_tests'),
                                chdir: work, stdin_data: '')
    end
  end
end

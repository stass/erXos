# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require 'tmpdir'
require_relative '../../tools/lib/erx/fuzz_seed'

# A seeded fault is planted at the line its erx-seed marker names, and a seed that
# would plant nothing, or plant in a place nobody can tell, is refused.
class FuzzSeedTest < Minitest::Test
  SEED = Erx::FuzzSeed::Seed.new(name: 'over-share', fault: 'one more than the share handed over',
                                 from: '>= Share', to: '>= Share + 1', verdict: '{over_share,')
  MODULE = <<~ERL
    -module(m).
    f(Outstanding, Share) when Outstanding >= Share -> full;
    %% erx-seed: over-share
    g(Outstanding, Share) when Outstanding >= Share -> full;
    g(_, _) -> room.
  ERL

  def with_sources(texts)
    Dir.mktmpdir('erx-fuzz-seed-') do |work|
      paths = texts.each_with_index.map do |text, index|
        File.join(work, "m#{index}.erl").tap { |path| File.write(path, text) }
      end
      yield paths
    end
  end

  # Only the marked line changes, though the same text is on the line above it.
  def test_plant_replaces_in_the_marked_line_only
    with_sources(["-module(other).\n", MODULE]) do |paths|
      planted = Erx::FuzzSeed.plant(SEED, sources: paths)
      assert_equal [paths.last], planted.keys
      assert_equal MODULE.sub('g(Outstanding, Share) when Outstanding >= Share',
                              'g(Outstanding, Share) when Outstanding >= Share + 1'), planted.fetch(paths.last)
    end
  end

  # A seed whose fault one of two checks may meet first counts either as caught.
  def test_caught_takes_any_of_its_verdicts
    either = SEED.with(verdict: %w[out_of_bounds disagrees_with_reference])
    assert either.caught?("{error,{out_of_bounds,{wheel,-129}}}\n")
    assert either.caught?("{error,{disagrees_with_reference,fold}}\n")
    refute either.caught?("{error,{state_grew,8}}\n")
    refute SEED.caught?("{error,{state_grew,8}}\n")
  end

  def test_c_marker
    with_sources(["/* erx-seed: over-share */\nif (outstanding >= Share) return;\n"]) do |paths|
      assert_includes Erx::FuzzSeed.plant(SEED, sources: paths).values.first, 'outstanding >= Share + 1'
    end
  end

  def test_refuses_a_seed_no_source_marks
    with_sources([MODULE.sub('erx-seed: over-share', 'erx-seed: other')]) do |paths|
      assert_match(/no source/, assert_raises(Erx::Error) { Erx::FuzzSeed.plant(SEED, sources: paths) }.message)
    end
  end

  def test_refuses_a_seed_marked_twice
    with_sources([MODULE, MODULE]) do |paths|
      assert_match(/more than once/, assert_raises(Erx::Error) { Erx::FuzzSeed.plant(SEED, sources: paths) }.message)
    end
  end

  # The marked line no longer holds the text: the seed would plant nothing.
  def test_refuses_a_marked_line_without_the_text
    with_sources([MODULE.sub("%% erx-seed: over-share\n", "%% erx-seed: over-share\n\n")]) do |paths|
      assert_match(/0 times/, assert_raises(Erx::Error) { Erx::FuzzSeed.plant(SEED, sources: paths) }.message)
    end
  end
end

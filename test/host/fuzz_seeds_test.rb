# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require 'open3'
require_relative '../../tools/lib/erx/fuzz_drivers'
require_relative '../../tools/lib/erx/fuzz_seed'

# The seeded faults of the Erlang fuzz drivers run only at check-fuzz, at the milestone
# gate; an edit of a guarded line that leaves its seed's text out, or a marker that went
# missing or was copied, would show only there. Here every seed every driver declares as
# a constant is planted, with no compiler and no fuzz run, so make check refuses it.
class FuzzSeedsTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)

  # The drivers that declare seeds, loaded: a driver defines its module and runs only
  # when it is the program.
  def self.seeds
    @seeds ||= Erx::FuzzDrivers::DIRECTORIES.flat_map { |directory| Dir[File.join(ROOT, directory, '*.rb')].sort }
                                            .select { |driver| File.read(driver).include?('FuzzSeed::Seed.new') }
                                            .to_h { |driver| [driver, driver_seeds(driver)] }
  end

  def self.driver_seeds(driver)
    before = Object.constants
    require driver
    (Object.constants - before).select { |name| Object.const_source_location(name)&.first == driver }
                               .flat_map { |name| module_seeds(Object.const_get(name), driver) }
  end

  # The seeds in the constants a driver's module defines: one, a list of them, a hash of
  # them, or a hash of lists of them (a seed for each --target).
  def self.module_seeds(owner, driver)
    return [] unless owner.is_a?(Module)

    owner.constants(false).flat_map do |name|
      next [] unless owner.const_source_location(name)&.first == driver

      value = owner.const_get(name)
      (value.respond_to?(:values) ? value.values : Array(value)).flatten.grep(Erx::FuzzSeed::Seed)
    end
  end

  # Every Erlang source of the tree that holds an erx-seed marker, tracked or not.
  def marked_sources
    output, status = Open3.capture2('git', '-C', ROOT, 'grep', '--untracked', '-l', 'erx-seed:', '--', '*.erl')
    assert status.success?, 'git grep found no erx-seed marker'
    output.lines.map { |line| File.join(ROOT, line.chomp) }
  end

  def test_every_driver_seed_plants_at_its_marker
    assert_operator self.class.seeds.size, :>=, 20, 'the drivers declaring seeds were not found'
    sources = marked_sources
    self.class.seeds.each do |driver, seeds|
      refute_empty seeds, "#{File.basename(driver)} calls FuzzSeed::Seed.new but declares no seed constant"
      seeds.each do |seed|
        planted = Erx::FuzzSeed.plant(seed, sources: sources)
        assert_equal 1, planted.size, "#{File.basename(driver)}: seed #{seed.name}"
      end
    end
  end

  def test_a_seed_whose_marker_is_missing_is_refused
    seed = Erx::FuzzSeed::Seed.new(name: 'no-such-marker', fault: 'none', from: 'x', to: 'y', verdict: 'v')
    error = assert_raises(Erx::Error) { Erx::FuzzSeed.plant(seed, sources: marked_sources) }
    assert_match(/no source of the target marks it/, error.message)
  end

  def test_a_seed_whose_text_left_its_line_is_refused
    seed = self.class.seeds.values.flatten.first
    moved = seed.with(from: "#{seed.from} (edited away)")
    error = assert_raises(Erx::Error) { Erx::FuzzSeed.plant(moved, sources: marked_sources) }
    assert_match(/its marked line/, error.message)
  end
end

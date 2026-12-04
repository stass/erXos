# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true
# erx-gate: fuzz seeded deadline=900

require 'open3'
require 'optparse'
require 'tmpdir'
require_relative '../lib/erx/fsimg'
require_relative '../lib/erx/generated'
require_relative '../lib/erx/fuzz_seed'
require_relative '../lib/erx/fuzz_warm'
require_relative '../../test/fixtures/fat_volumes'

# The fuzz target of the FAT server's allocator, erx_fat_alloc
# (test/erlang/erx_fat_alloc_fuzz.erl, docs/design-storage.md "Removable media: FAT"),
# compiled from source with erx_fat's mount and the allocator's suite, whose image
# helpers it shares, and run alone on stock's emulator (ERX_ERL and ERX_ERLC, the
# oracle's), so it needs no hosted build, over the volumes FatVolumes has fsimg write
# as its seeds, with fsimg's verify its oracle. It runs the allocator as it is, then
# with a copy of erx_fat, planted at its erx-seed marker, whose ownership check skips its walk of
# the names, which must fail: a mutated first cluster that names another file's chain then reaches the
# allocator.
module ErxFatAllocFuzz
  ROOT = File.expand_path('../..', __dir__)
  TARGET = 'erx_fat_alloc_fuzz'
  DEADLINE_SECONDS = '900'

  SEEDS = [
    Erx::FuzzSeed::Seed.new(name: 'fat-alloc-ownership-names-pass',
                            fault: 'an ownership check without its walk of the names',
                            from: 'names_pass(Fat, Sets),', to: '_ = fun names_pass/2,',
                            verdict: 'checked_volume_crossed')
  ].freeze

  module_function

  def run(seed:)
    Erx::Generated.ensure(root: ROOT)
    closure = Erx::FuzzWarm.closure(target: TARGET, root: ROOT)
    Dir.mktmpdir('erx-fat-alloc-volumes') do |volumes|
      FatVolumes.write(volumes, root: ROOT)
      output = Erx::FuzzSeed.prove(seeds: SEEDS, sources: closure.sources, passes: /^fuzz: \d+ rounds ok, \d+ verified$/) do |planted|
        fuzz(closure, planted, seed: seed, volumes: volumes)
      end
      puts output[/^fuzz: .*$/]
    end
    puts 'erx_fat_alloc reads only its FATs and FSInfo, and the unchecked copy does not pass'
  end

  # In a directory of its own, which also takes the crash dump of a failed round
  # and the image each verify reads.
  def fuzz(closure, planted, seed:, volumes:)
    Dir.mktmpdir('erx-fat-alloc-fuzz') do |work|
      closure.compile(work: work, planted: planted)
      Open3.capture2e({ 'ERX_FSIMG' => Erx::Fsimg.locate(root: ROOT) },
                      'gtimeout', '-k', '10', DEADLINE_SECONDS, ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                      '-run', TARGET, 'run', seed.to_s, volumes, '-s', 'init', 'stop',
                      chdir: work, stdin_data: '')
    end
  end
end

if $PROGRAM_NAME == __FILE__
  seed = 1
  OptionParser.new { |flags| flags.on('--seed N', Integer) { |value| seed = value } }.parse!
  ErxFatAllocFuzz.run(seed: seed)
end

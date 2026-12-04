# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true
# erx-gate: fuzz seeded deadline=600

require 'open3'
require 'optparse'
require 'tmpdir'
require_relative '../lib/erx/generated'
require_relative '../lib/erx/fuzz_seed'
require_relative '../lib/erx/fuzz_warm'
require_relative '../lib/erx/fsimg'
require_relative '../../test/fixtures/fat_volumes'

# The fuzz target of the FAT server's read path, erx_fat (test/erlang/erx_fat_fuzz.erl,
# docs/design-storage.md "Removable media: FAT"), compiled from source with the
# every module it calls (Erx::FuzzWarm.closure) and run alone on stock's emulator (ERX_ERL and
# ERX_ERLC, the oracle's), so it needs no hosted build, over the volumes FatVolumes
# has fsimg write as its seeds. It runs the server as it is, then a copy that follows
# a FAT link without checking that it names a cluster of the data area (the erx-seed
# marker in erx_fat.erl), which must fail: a mutated link then has the server read a
# sector outside the volume.
module ErxFatFuzz
  ROOT = File.expand_path('../..', __dir__)
  TARGET = 'erx_fat_fuzz'
  DEADLINE_SECONDS = '300'
  SEEDS = [
    Erx::FuzzSeed::Seed.new(name: 'fat-link-range', fault: 'a FAT link followed without its cluster in the data area checked',
                            from: 'Cluster >= 2, Cluster < Clusters + 2 ->', to: 'Clusters > 0 ->', verdict: 'raised')
  ].freeze

  module_function

  def run(seed:)
    Erx::Generated.ensure(root: ROOT)
    closure = Erx::FuzzWarm.closure(target: TARGET, root: ROOT)
    Dir.mktmpdir('erx-fat-volumes') do |volumes|
      FatVolumes.write(volumes, root: ROOT)
      Erx::FuzzSeed.prove(seeds: SEEDS, sources: closure.sources, passes: /^fuzz: \d+ rounds ok, \d+ mounted$/) do |planted|
        fuzz(closure, planted, seed: seed, volumes: volumes)
      end
    end
    puts "erx_fat reads only sectors of its volume, and the seeded fault does not pass"
  end

  # In a directory of its own, which also takes the crash dump of a failed round.
  def fuzz(closure, planted, seed:, volumes:)
    Dir.mktmpdir('erx-fat-fuzz') do |work|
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
  ErxFatFuzz.run(seed: seed)
end

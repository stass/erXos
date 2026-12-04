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
require_relative '../../test/fixtures/fat_record_volume'

# The fuzz target of the record volume's reader, erx_fat_read:root_file/3
# (test/erlang/erx_fat_read_fuzz.erl, docs/design-ssh.md "Verification"), compiled from
# source with every module it calls (Erx::FuzzWarm.closure) and run alone on stock's emulator
# (ERX_ERL and ERX_ERLC, the oracle's), so it needs no hosted build, over the volumes
# FatRecordVolume writes as its seeds. It runs the reader as it is, then a copy planted at
# its erx-seed marker that follows a FAT link without checking that it names a cluster of the
# data area, which must fail: a mutated link then has the reader ask for a sector past the
# partition.
module ErxFatReadFuzz
  ROOT = File.expand_path('../..', __dir__)
  TARGET = 'erx_fat_read_fuzz'

  DEADLINE_SECONDS = '300'

  # Each verdict is matched with its opening brace where it has one, so one is not read inside another.
  SEEDS = [
    Erx::FuzzSeed::Seed.new(name: 'fat-read-link-range', fault: 'a FAT link followed without its range checked',
                            from: 'Cluster >= 2 andalso Cluster < Clusters + 2 orelse fail(does_not_read)', to: 'Clusters > 0',
                            verdict: 'raised')
  ].freeze

  module_function

  def run(seed:)
    Erx::Generated.ensure(root: ROOT)
    closure = Erx::FuzzWarm.closure(target: TARGET, root: ROOT)
    output = Dir.mktmpdir('erx-fat-read-volumes') do |volumes|
      FatRecordVolume.write_cases(volumes)
      Erx::FuzzSeed.prove(seeds: SEEDS, sources: closure.sources, passes: /^fuzz: \d+ rounds ok, \d+ accepted$/) do |planted|
        fuzz(closure, planted, seed: seed, volumes: volumes)
      end
    end
    puts output[/^fuzz: .*$/]
    puts 'erx_fat_read reads only clusters of the data area, and the unchecked copy does not pass'
  end

  # In a directory of its own, which also takes the crash dump of a failed round.
  def fuzz(closure, planted, seed:, volumes: volumes)
    Dir.mktmpdir('erx-fat-read-fuzz') do |work|
      closure.compile(work: work, planted: planted)
      Open3.capture2e('gtimeout', '-k', '10', DEADLINE_SECONDS, ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                      '-run', TARGET, 'run', seed.to_s, volumes, '-s', 'init', 'stop', chdir: work, stdin_data: '')
    end
  end
end

if $PROGRAM_NAME == __FILE__
  seed = 1
  OptionParser.new { |flags| flags.on('--seed N', Integer) { |value| seed = value } }.parse!
  ErxFatReadFuzz.run(seed: seed)
end

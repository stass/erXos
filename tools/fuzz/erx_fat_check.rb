# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true
# erx-gate: fuzz seeded deadline=900

require 'open3'
require 'optparse'
require 'tmpdir'
require_relative '../lib/erx/generated'
require_relative '../lib/erx/fsimg'
require_relative '../../test/fixtures/fat_volumes'
require_relative '../lib/erx/fuzz_seed'
require_relative '../lib/erx/fuzz_warm'

# The fuzz target of the FAT checker, erx_fat_check (test/erlang/erx_fat_check_fuzz.erl,
# docs/design-fsck-fat.md "Fuzz target"), over the volumes erx_fat_check_tests lays out and
# those FatVolumes has fsimg write. The faults are a phase 1 that does not end a chain that links
# to a cluster linked to before, so a walk follows a loop and the round passes its deadline or
# its work bound, and a first-finding mode that passes over a finding, so it disagrees with the
# check. Compiled from source with every module it calls (Erx::FuzzWarm.closure) and
# run alone on stock's emulator (ERX_ERL and ERX_ERLC, the oracle's), so it needs no hosted
# build. It runs the sources as they are, then, for each seeded fault, the sources with the
# fault planted at its erx-seed marker, which must fail with the verdict the fault breaks.
module ErxFatCheckFuzz
  ROOT = File.expand_path('../..', __dir__)
  TARGET = 'erx_fat_check_fuzz'
  DEADLINE_SECONDS = '900'

  # Each verdict is matched with its opening brace where it has one, so one is not read inside another.
  SEEDS = [
    Erx::FuzzSeed::Seed.new(name: 'fat-check-cross-link',
                            fault: 'a chain that links to a cluster linked to before not ended',
                            from: 'linked(finding(St, {crossed, Cluster, Next}), Cluster, mask(St#st.type))',
                            to: 'St', verdict: ['hang', 'work_bound']),
    Erx::FuzzSeed::Seed.new(name: 'fat-check-first-finding-passed',
                            fault: 'a finding in the first-finding mode passed over, so a damaged volume answers ok',
                            from: 'finding(#st{mode = first}, Finding) -> answer({found, Finding});',
                            to: 'finding(St = #st{mode = first}, _Finding) -> St;', verdict: ['bad_answer'])
  ].freeze

  module_function

  def run(seed:)
    Erx::Generated.ensure(root: ROOT)
    closure = Erx::FuzzWarm.closure(target: TARGET, root: ROOT)
    passes = /^fuzz: \d+ rounds ok$/
    output = Dir.mktmpdir('erx-fat-check-volumes') do |volumes|
      FatVolumes.write(volumes, root: ROOT)
      Erx::FuzzSeed.prove(seeds: SEEDS, sources: closure.sources, passes: passes) do |planted|
        fuzz(closure, planted, volumes: volumes, seed: seed)
      end
    end
    puts output[/^fuzz: .*$/]
    puts "erx_fat_check ends, stays within its heap and reads only its volume, and #{SEEDS.size} seeded faults each fail their verdict"
  end

  # In a directory of its own, which also takes the crash dump of a failed round.
  def fuzz(closure, planted, volumes:, seed:)
    Dir.mktmpdir('erx-fat-check-fuzz') do |work|
      closure.compile(work: work, planted: planted)
      Open3.capture2e('gtimeout', '-k', '10', DEADLINE_SECONDS, ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                      '-run', TARGET, 'run', seed.to_s, volumes, '-s', 'init', 'stop', chdir: work, stdin_data: '')
    end
  end
end

if $PROGRAM_NAME == __FILE__
  seed = 1
  OptionParser.new { |flags| flags.on('--seed N', Integer) { |value| seed = value } }.parse!
  ErxFatCheckFuzz.run(seed: seed)
end

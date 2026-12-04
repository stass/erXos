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

# The fuzz target of erx_ramfs_core, the pure tree behind each domain's /tmp: random request
# sequences through step/4 with check/1 after every step (test/erlang/erx_ramfs_core_fuzz.erl).
# The charge fault shows the sequences reach truncation and that check/1 reads the charge; the
# walked fault shows they reach forgets and that check/1 or the end of a sequence, where no
# nameless node may remain, catches a node left in the walked set. Compiled from source with
# every module it calls (Erx::FuzzWarm.closure) and run alone on stock's emulator (ERX_ERL and
# ERX_ERLC, the oracle's), so it needs no hosted build. It runs the sources as they are, then,
# for each seeded fault, the sources with the fault planted at its erx-seed marker, which must
# fail with the verdict the fault breaks.
module ErxRamfsCoreFuzz
  ROOT = File.expand_path('../..', __dir__)
  TARGET = 'erx_ramfs_core_fuzz'
  DEADLINE_SECONDS = '240'

  # Each verdict is matched with its opening brace where it has one, so one is not read inside another.
  SEEDS = [
    Erx::FuzzSeed::Seed.new(name: 'ramfs-truncate-charge',
                            fault: 'a truncation that keeps the charge of the chunks it frees',
                            from: '-(map_size(Chunks) - map_size(Kept)) * ?CHUNK_BYTES',
                            to: '0 * map_size(Kept) * map_size(Chunks)', verdict: 'check_failed'),
    Erx::FuzzSeed::Seed.new(name: 'ramfs-forget-walked',
                            fault: 'a forget that leaves its node in the walked set',
                            from: 'sets:del_element(Ino, Walked)',
                            to: 'Walked', verdict: ['check_failed', 'open_leaked'])
  ].freeze

  module_function

  def run(seed:)
    Erx::Generated.ensure(root: ROOT)
    closure = Erx::FuzzWarm.closure(target: TARGET, root: ROOT)
    passes = /^fuzz: \d+ sequences ok$/
    output = Erx::FuzzSeed.prove(seeds: SEEDS, sources: closure.sources, passes: passes) do |planted|
      fuzz(closure, planted, seed: seed)
    end
    puts output[/^fuzz: .*$/]
    puts "erx_ramfs_core keeps its invariants over every sequence, and #{SEEDS.size} seeded faults each fail their verdict"
  end

  # In a directory of its own, which also takes the crash dump of a failed round.
  def fuzz(closure, planted, seed:)
    Dir.mktmpdir('erx-ramfs-core-fuzz') do |work|
      closure.compile(work: work, planted: planted)
      Open3.capture2e('gtimeout', '-k', '10', DEADLINE_SECONDS, ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                      '-run', TARGET, 'run', seed.to_s, '-s', 'init', 'stop', chdir: work, stdin_data: '')
    end
  end
end

if $PROGRAM_NAME == __FILE__
  seed = 1
  OptionParser.new { |flags| flags.on('--seed N', Integer) { |value| seed = value } }.parse!
  ErxRamfsCoreFuzz.run(seed: seed)
end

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

# The fuzz target of a raw file's request check, erx_media_raw:plan/3
# (test/erlang/erx_media_raw_fuzz.erl, docs/design-drives.md "Raw sectors"), compiled from
# source with every module it calls (Erx::FuzzWarm.closure), the placement
# erx_media_table:place/3 among them, and run alone on stock's emulator (ERX_ERL and
# ERX_ERLC, the oracle's), so it needs no hosted build. It runs the sources as they are,
# then, for each seeded fault, the sources with the fault planted at its erx-seed marker,
# which must fail with the verdict the fault breaks: pieces that ignore the window's
# max_sectors, so a piece larger than the window carries is sent, and a read that is not cut
# at the file's end, so a read that runs past it is refused instead of answered short.
module ErxMediaRawFuzz
  ROOT = File.expand_path('../..', __dir__)
  TARGET = 'erx_media_raw_fuzz'
  STAND_INS = [].freeze
  # Each run is under this deadline, and tools/erx gives the whole runner its own.
  DEADLINE_SECONDS = '300'
  # Each verdict is matched with its opening brace so one is not read inside another.
  SEEDS = [
    Erx::FuzzSeed::Seed.new(name: 'media-raw-piece-bound',
                            fault: "a piece that ignores the window's max_sectors",
                            from: 'min(Sectors, Piece)', to: 'Sectors', verdict: '{piece_too_large,'),
    Erx::FuzzSeed::Seed.new(name: 'media-raw-file-end', fault: "a read that is not cut at the file's end",
                            from: 'max(0, min(Count div ?SECTOR, Length - First))', to: 'max(0, Count div ?SECTOR)',
                            verdict: '{wrong_answer,')
  ].freeze

  module_function

  def run(seed:)
    Erx::Generated.ensure(root: ROOT)
    closure = Erx::FuzzWarm.closure(target: TARGET, root: ROOT, stand_ins: STAND_INS)
    output = Erx::FuzzSeed.prove(seeds: SEEDS, sources: closure.sources, passes: /^fuzz: \d+ rounds ok, \d+ accepted$/) do |planted|
      fuzz(closure, planted, seed: seed)
    end
    puts output[/^fuzz: .*$/]
    puts "erx_media_raw plans only pieces the window carries, inside their file, and #{SEEDS.size} seeded faults each fail their verdict"
  end

  # In a directory of its own, which also takes the crash dump of a failed round.
  def fuzz(closure, planted, seed:)
    Dir.mktmpdir('erx-media-raw-fuzz') do |work|
      closure.compile(work: work, planted: planted)
      Open3.capture2e('gtimeout', '-k', '10', DEADLINE_SECONDS, ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                      '-run', TARGET, 'run', seed.to_s, '-s', 'init', 'stop', chdir: work, stdin_data: '')
    end
  end
end

if $PROGRAM_NAME == __FILE__
  seed = 1
  OptionParser.new { |flags| flags.on('--seed N', Integer) { |value| seed = value } }.parse!
  ErxMediaRawFuzz.run(seed: seed)
end

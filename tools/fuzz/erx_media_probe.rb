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
require_relative '../../test/fixtures/probe_volumes'

# The fuzz target of the probe of a volume's format, erx_media_probe
# (test/erlang/erx_media_probe_fuzz.erl, docs/design-drives.md "Fuzz targets"), compiled
# from source with every module it calls, the FAT server's boot-sector decoder among them
# (Erx::FuzzWarm.closure), and run alone on stock's emulator (ERX_ERL and ERX_ERLC, the
# oracle's), so it needs no hosted build, over one volume of each format as its seeds. It
# runs the probe as it is, then with a decoder planted at its erx-seed marker that divides
# by a BIOS parameter block's sizes unchecked, which must fail: a mutated block of a zero
# size then raises.
module ErxMediaProbeFuzz
  ROOT = File.expand_path('../..', __dir__)
  TARGET = 'erx_media_probe_fuzz'

  DEADLINE_SECONDS = '300'

  # Each verdict is matched with its opening brace where it has one, so one is not read inside another.
  SEEDS = [
    Erx::FuzzSeed::Seed.new(name: 'media-probe-zero-size', fault: "a decoder dividing by a parameter block's sizes unchecked",
                            from: 'BytesPerSector =:= 0; PerCluster =:= 0', to: 'false', verdict: 'raised')
  ].freeze

  module_function

  def run(seed:)
    Erx::Generated.ensure(root: ROOT)
    closure = Erx::FuzzWarm.closure(target: TARGET, root: ROOT)
    output = Dir.mktmpdir('erx-probe-volumes') do |volumes|
      ProbeVolumes.write(volumes)
      Erx::FuzzSeed.prove(seeds: SEEDS, sources: closure.sources, passes: /^fuzz: \d+ rounds ok, \d+ selected a format$/) do |planted|
        fuzz(closure, planted, seed: seed, volumes: volumes)
      end
    end
    puts output[/^fuzz: .*$/]
    puts 'erx_media_probe never raises on a crafted volume, and the unchecked decoder does not pass'
  end

  # In a directory of its own, which also takes the crash dump of a failed round.
  def fuzz(closure, planted, seed:, volumes: volumes)
    Dir.mktmpdir('erx-media-probe-fuzz') do |work|
      closure.compile(work: work, planted: planted)
      Open3.capture2e('gtimeout', '-k', '10', DEADLINE_SECONDS, ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                      '-run', TARGET, 'run', seed.to_s, volumes, '-s', 'init', 'stop', chdir: work, stdin_data: '')
    end
  end
end

if $PROGRAM_NAME == __FILE__
  seed = 1
  OptionParser.new { |flags| flags.on('--seed N', Integer) { |value| seed = value } }.parse!
  ErxMediaProbeFuzz.run(seed: seed)
end

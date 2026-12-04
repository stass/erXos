# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true
# erx-gate: fuzz seeded deadline=900

require 'open3'
require 'optparse'
require 'tmpdir'
require_relative '../lib/erx/generated'
require_relative '../lib/erx/fuzz_seed'
require_relative '../lib/erx/fuzz_warm'

# The fuzz target of erx_wctl:parse/1, the parser of a window's wctl file, whose bytes come from
# a client (test/erlang/erx_wctl_fuzz.erl, docs/design-display.md, "Verification and testing").
# Each fault drops one check, which shows the reference and the inputs reach both. Compiled from
# source with every module it calls (Erx::FuzzWarm.closure) and run alone on stock's emulator
# (ERX_ERL and ERX_ERLC, the oracle's), so it needs no hosted build. It runs the sources as they
# are, then, for each seeded fault, the sources with the fault planted at its erx-seed marker,
# which must fail with the verdict the fault breaks.
module ErxWctlFuzz
  ROOT = File.expand_path('../..', __dir__)
  TARGET = 'erx_wctl_fuzz'
  DEADLINE_SECONDS = '300'

  # Each verdict is matched with its opening brace where it has one, so one is not read inside another.
  SEEDS = [
    Erx::FuzzSeed::Seed.new(name: 'wctl-line-bound',
                            fault: 'the 1,024-byte bound on a line dropped',
                            from: 'byte_size(Bytes) =< ?ERX_WINDOWS_LINE_MAX',
                            to: 'byte_size(Bytes) >= 0', verdict: 'disagrees_with_reference'),
    Erx::FuzzSeed::Seed.new(name: 'wctl-coord-range',
                            fault: 'the top of the coordinate range dropped',
                            from: 'Sign * Magnitude =< ?ERX_WINDOWS_COORD_MAX',
                            to: 'is_integer(Magnitude)', verdict: 'disagrees_with_reference')
  ].freeze

  module_function

  def run(seed:)
    Erx::Generated.ensure(root: ROOT)
    closure = Erx::FuzzWarm.closure(target: TARGET, root: ROOT)
    passes = /^fuzz: \d+ rounds ok$/
    output = Erx::FuzzSeed.prove(seeds: SEEDS, sources: closure.sources, passes: passes) do |planted|
      fuzz(closure, planted, seed: seed)
    end
    puts output[/^fuzz: .*$/]
    puts "erx_wctl:parse/1 agrees with its reference, and #{SEEDS.size} seeded faults each fail their verdict"
  end

  # In a directory of its own, which also takes the crash dump of a failed round.
  def fuzz(closure, planted, seed:)
    Dir.mktmpdir('erx-wctl-fuzz') do |work|
      closure.compile(work: work, planted: planted)
      Open3.capture2e('gtimeout', '-k', '10', DEADLINE_SECONDS, ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                      '-run', TARGET, 'run', seed.to_s, '-s', 'init', 'stop', chdir: work, stdin_data: '')
    end
  end
end

if $PROGRAM_NAME == __FILE__
  seed = 1
  OptionParser.new { |flags| flags.on('--seed N', Integer) { |value| seed = value } }.parse!
  ErxWctlFuzz.run(seed: seed)
end

# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true
# erx-gate: fuzz seeded deadline=1200

require 'open3'
require 'optparse'
require 'tmpdir'
require_relative '../lib/erx/generated'
require_relative '../lib/erx/fuzz_seed'
require_relative '../lib/erx/fuzz_warm'

# The fuzz target of erx_winctl:parse/1, the parser of a present written to a window's ctl
# file, whose bytes come from a client (docs/design-display.md, "The window tree" and
# "Verification and testing"). It is compiled from source with every module it calls
# (Erx::FuzzWarm.closure) and run alone on stock's emulator (ERX_ERL and ERX_ERLC, the
# oracle's), as the sources are and then, for each seeded fault, with the fault planted at
# its erx-seed marker, which must fail with the verdict the fault breaks: a parser that
# drops one check, the 1,024-byte bound on a line, the top of the 16,384-pixel size for the
# width and for the height, the offset's bound below 2^63, the 16-rectangle bound, the top
# of the coordinate range, the check that a rectangle is well formed, the clip to the buffer
# or the 19-digit bound. That shows the reference and the inputs reach each check.
module ErxWinctlFuzz
  ROOT = File.expand_path('../..', __dir__)
  TARGET = 'erx_winctl_fuzz'
  STAND_INS = [].freeze
  # Each run is under this deadline, and tools/erx gives the whole runner its own.
  DEADLINE_SECONDS = '300'
  # Each verdict is matched with its opening brace so one is not read inside another.
  SEEDS = [
    Erx::FuzzSeed::Seed.new(name: 'winctl-line-bound', fault: 'the 1,024-byte bound dropped',
                            from: 'byte_size(Bytes) =< ?ERX_WINDOWS_LINE_MAX', to: 'byte_size(Bytes) >= 0',
                            verdict: '{disagrees_with_reference,'),
    Erx::FuzzSeed::Seed.new(name: 'winctl-width-bound', fault: 'the 16,384-pixel width dropped',
                            from: 'natural(Width, ?ERX_WINDOWS_SIDE_MAX)', to: 'natural(Width, ?MAX_OFFSET)',
                            verdict: '{disagrees_with_reference,'),
    Erx::FuzzSeed::Seed.new(name: 'winctl-height-bound', fault: 'the 16,384-pixel height dropped',
                            from: 'natural(Height, ?ERX_WINDOWS_SIDE_MAX)', to: 'natural(Height, ?MAX_OFFSET)',
                            verdict: '{disagrees_with_reference,'),
    Erx::FuzzSeed::Seed.new(name: 'winctl-offset-bound', fault: "the offset's bound below 2^63 dropped",
                            from: 'natural(Offset, ?MAX_OFFSET)', to: 'natural(Offset, 2 * ?MAX_OFFSET)',
                            verdict: '{disagrees_with_reference,'),
    Erx::FuzzSeed::Seed.new(name: 'winctl-rect-well-formed', fault: 'the well-formed rectangle check dropped',
                            from: 'when X0 =< X1, Y0 =< Y1', to: 'when is_integer(X0)',
                            verdict: '{disagrees_with_reference,'),
    Erx::FuzzSeed::Seed.new(name: 'winctl-rect-count', fault: 'the 16-rectangle bound dropped',
                            from: 'length(Acc) >= ?ERX_WINDOWS_PRESENT_RECTS', to: 'length(Acc) >= 64',
                            verdict: '{disagrees_with_reference,'),
    Erx::FuzzSeed::Seed.new(name: 'winctl-coord-max', fault: 'the top of the coordinate range dropped',
                            from: 'Sign * Magnitude =< ?ERX_WINDOWS_COORD_MAX', to: 'is_integer(Magnitude)',
                            verdict: '{disagrees_with_reference,'),
    Erx::FuzzSeed::Seed.new(name: 'winctl-clip', fault: 'the clip to the buffer dropped',
                            from: '[intersect(R, Buffer) || R <- Rects]', to: 'Rects',
                            verdict: '{disagrees_with_reference,'),
    Erx::FuzzSeed::Seed.new(name: 'winctl-digits', fault: 'the 19-digit bound dropped',
                            from: 'byte_size(Digits) > ?MAX_DIGITS', to: 'byte_size(Digits) < 0',
                            verdict: '{disagrees_with_reference,')
  ].freeze

  module_function

  def run(seed:)
    Erx::Generated.ensure(root: ROOT)
    closure = Erx::FuzzWarm.closure(target: TARGET, root: ROOT, stand_ins: STAND_INS)
    output = Erx::FuzzSeed.prove(seeds: SEEDS, sources: closure.sources, passes: /^fuzz: \d+ rounds ok$/) do |planted|
      fuzz(closure, planted, seed: seed)
    end
    puts output[/^fuzz: .*$/]
    puts "erx_winctl:parse/1 agrees with its reference, and #{SEEDS.size} seeded faults each fail their verdict"
  end

  # In a directory of its own, which also takes the crash dump of a failed round.
  def fuzz(closure, planted, seed:)
    Dir.mktmpdir('erx-winctl-fuzz') do |work|
      closure.compile(work: work, planted: planted)
      Open3.capture2e('gtimeout', '-k', '10', DEADLINE_SECONDS, ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                      '-run', TARGET, 'run', seed.to_s, '-s', 'init', 'stop', chdir: work, stdin_data: '')
    end
  end
end

if $PROGRAM_NAME == __FILE__
  seed = 1
  OptionParser.new { |flags| flags.on('--seed N', Integer) { |value| seed = value } }.parse!
  ErxWinctlFuzz.run(seed: seed)
end

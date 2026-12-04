# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true
# erx-gate: fuzz seeded deadline=600

require 'fileutils'
require 'open3'
require 'optparse'
require 'tmpdir'
require_relative '../lib/erx/generated'
require_relative '../lib/erx/fuzz_seed'
require_relative '../lib/erx/fuzz_warm'

# The fuzz target of erx_font:parse/1, the reader of Plan 9 subfont files, which are untrusted
# (docs/design-display.md, "Erlang clients"). test/erlang/erx_font_fuzz.erl makes its
# well-formed files with test/erlang/erx_font_tests.erl and loads what it accepts into
# erx_draw_core, in a directory holding the subfonts of display/font/fixed. The two faults each
# let a glyph leave its image, one by its columns and one by its rows, which shows the inputs
# reach both checks and the invariants catch what they let through. Compiled from source with
# every module it calls (Erx::FuzzWarm.closure) and run alone on stock's emulator (ERX_ERL and
# ERX_ERLC, the oracle's), so it needs no hosted build. It runs the sources as they are, then,
# for each seeded fault, the sources with the fault planted at its erx-seed marker, which must
# fail with the verdict the fault breaks.
module ErxFontFuzz
  ROOT = File.expand_path('../..', __dir__)
  TARGET = 'erx_font_fuzz'
  # The subfonts the target loads, read from its working directory.
  FONTS = Dir.glob(File.join(ROOT, 'display/font/fixed/6x13.*')).freeze
  DEADLINE_SECONDS = '300'

  # Each verdict is matched with its opening brace where it has one, so one is not read inside another.
  SEEDS = [
    Erx::FuzzSeed::Seed.new(name: 'font-right-edge',
                            fault: 'a glyph that leaves its image by its columns',
                            from: ' andalso X1 =< W',
                            to: '', verdict: 'breaks_invariant'),
    Erx::FuzzSeed::Seed.new(name: 'font-bottom-row',
                            fault: 'a glyph that leaves its image by its rows',
                            from: 'min(Bottom, H)',
                            to: 'Bottom', verdict: 'breaks_invariant')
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
    puts "erx_font:parse/1 keeps its invariants, and #{SEEDS.size} seeded faults each fail their verdict"
  end

  # In a directory of its own, which also takes the crash dump of a failed round.
  def fuzz(closure, planted, seed:)
    Dir.mktmpdir('erx-font-fuzz') do |work|
      closure.compile(work: work, planted: planted)
      FileUtils.cp(FONTS, work)
      Open3.capture2e('gtimeout', '-k', '10', DEADLINE_SECONDS, ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                      '-run', TARGET, 'run', seed.to_s, '-s', 'init', 'stop', chdir: work, stdin_data: '')
    end
  end
end

if $PROGRAM_NAME == __FILE__
  seed = 1
  OptionParser.new { |flags| flags.on('--seed N', Integer) { |value| seed = value } }.parse!
  ErxFontFuzz.run(seed: seed)
end

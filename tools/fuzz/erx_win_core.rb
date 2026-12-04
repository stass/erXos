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

# The fuzz target of erx_win_core's readers of what a client reads back from a display:
# the ctl read's channel, scale and palette, the wctl read's rectangle and state, and the
# mouse and kbd records (docs/design-display.md, "Verification and testing", Windows). It is
# compiled from source with every module it calls (Erx::FuzzWarm.closure) and run alone on
# stock's emulator (ERX_ERL and ERX_ERLC, the oracle's), as the sources are and then as copies
# planted at an erx-seed marker that each drop one check, which must fail: without the mouse
# record's length, without the wctl read's length, without the right alignment of a field,
# without the palette's name, without the rectangle's form, without its 16,384-pixel side,
# without the sign check of the buttons, and without the refusal of a NUL among a kbd
# record's runes. That shows the reference and the inputs reach each check.
module ErxWinCoreFuzz
  ROOT = File.expand_path('../..', __dir__)
  TARGET = 'erx_win_core_fuzz'

  DEADLINE_SECONDS = '300'

  # Each verdict is matched with its opening brace where it has one, so one is not read inside another.
  SEEDS = [
    Erx::FuzzSeed::Seed.new(name: 'win-core-mouse-length', fault: "the mouse record's length",
                            from: 'Msec:?CELL/binary>>', to: 'Msec:?CELL/binary, _/binary>>', verdict: 'disagrees_with_reference'),
    Erx::FuzzSeed::Seed.new(name: 'win-core-wctl-length', fault: "the wctl read's length",
                            from: 'F:?CELL/binary>>', to: 'F:?CELL/binary, _/binary>>', verdict: 'disagrees_with_reference'),
    Erx::FuzzSeed::Seed.new(name: 'win-core-palette', fault: "the palette's name",
                            from: 'atom_to_binary(Name) =:= Palette', to: 'true', verdict: 'disagrees_with_reference'),
    Erx::FuzzSeed::Seed.new(name: 'win-core-alignment', fault: "a field's alignment",
                            from: ', byte_size(Token)) =:= Token', to: ', 0) =:= <<>>', verdict: 'disagrees_with_reference'),
    Erx::FuzzSeed::Seed.new(name: 'win-core-rectangle', fault: "the rectangle's form",
                            from: 'X0 =< X1, Y0 =< Y1, X1 - X0', to: 'X1 - X0', verdict: 'disagrees_with_reference'),
    Erx::FuzzSeed::Seed.new(name: 'win-core-rectangle', fault: "the 16,384-pixel side",
                            from: 'X1 - X0 =< ?ERX_WINDOWS_SIDE_MAX', to: 'X1 - X0 =< 2 * ?ERX_WINDOWS_SIDE_MAX', verdict: 'disagrees_with_reference'),
    Erx::FuzzSeed::Seed.new(name: 'win-core-buttons', fault: "the buttons' sign",
                            from: 'number(Buttons, 0)', to: 'number(Buttons, ?ERX_WINDOWS_COORD_MIN)', verdict: 'disagrees_with_reference'),
    Erx::FuzzSeed::Seed.new(name: 'win-core-runes', fault: "the NUL among runes",
                            from: 'case lists:member(0, Runes) of', to: 'case false of', verdict: 'disagrees_with_reference')
  ].freeze

  module_function

  # The reader under test, which the target calls as erx_win_core:Reader(Input).
  EXTRA = %w[erx_win_core].freeze

  def run(seed:)
    Erx::Generated.ensure(root: ROOT)
    closure = Erx::FuzzWarm.closure(target: TARGET, root: ROOT, extra: EXTRA)
    output = Erx::FuzzSeed.prove(seeds: SEEDS, sources: closure.sources, passes: /^fuzz: \d+ rounds ok$/) do |planted|
      fuzz(closure, planted, seed: seed)
    end
    puts output[/^fuzz: .*$/]
    puts "erx_win_core's readers agree with their reference, " \
         "and readers without #{SEEDS.map(&:fault).uniq.join(' or ')} do not"
  end

  # In a directory of its own, which also takes the crash dump of a failed round.
  def fuzz(closure, planted, seed:)
    Dir.mktmpdir('erx-win-core-fuzz') do |work|
      closure.compile(work: work, planted: planted)
      Open3.capture2e('gtimeout', '-k', '10', DEADLINE_SECONDS, ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                      '-run', TARGET, 'run', seed.to_s, '-s', 'init', 'stop', chdir: work, stdin_data: '')
    end
  end
end

if $PROGRAM_NAME == __FILE__
  seed = 1
  OptionParser.new { |flags| flags.on('--seed N', Integer) { |value| seed = value } }.parse!
  ErxWinCoreFuzz.run(seed: seed)
end

# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true
# erx-gate: fuzz seeded deadline=300

require 'open3'
require 'optparse'
require 'tmpdir'
require_relative '../lib/erx/generated'
require_relative '../lib/erx/fuzz_seed'
require_relative '../lib/erx/fuzz_warm'

# The fuzz target of erx_pl011:console_uart/1, the parse of the console's device words that the
# boot information carries to init's arguments (test/erlang/erx_pl011_console_uart_fuzz.erl).
# The first fault shows the reference reads duplicates, the second that it refuses an entry
# whose clock would divide nothing, the third that it holds the entry to its line's mark.
# Compiled from source with every module it calls (Erx::FuzzWarm.closure) and run alone on
# stock's emulator (ERX_ERL and ERX_ERLC, the oracle's), so it needs no hosted build. It runs
# the sources as they are, then, for each seeded fault, the sources with the fault planted at
# its erx-seed marker, which must fail with the verdict the fault breaks.
module ErxPl011ConsoleUartFuzz
  ROOT = File.expand_path('../..', __dir__)
  TARGET = 'erx_pl011_console_uart_fuzz'
  DEADLINE_SECONDS = '120'

  # Each verdict is matched with its opening brace where it has one, so one is not read inside another.
  SEEDS = [
    Erx::FuzzSeed::Seed.new(name: 'pl011-console-first-entry',
                            fault: 'the first of several entries taken',
                            from: '[[Base, Size, Line, Mark, Clock | _]] ->',
                            to: '[[Base, Size, Line, Mark, Clock | _] | _] ->', verdict: 'disagrees_with_reference'),
    Erx::FuzzSeed::Seed.new(name: 'pl011-console-zero-clock',
                            fault: 'a clock of 0 Hz accepted',
                            from: '{ok, 0}',
                            to: '{ok, 0, none}', verdict: 'disagrees_with_reference'),
    Erx::FuzzSeed::Seed.new(name: 'pl011-console-shared-line',
                            fault: 'a shared line read as a direct one',
                            from: '{shared, Line}',
                            to: 'Line', verdict: 'disagrees_with_reference')
  ].freeze

  module_function

  def run(seed:)
    Erx::Generated.ensure(root: ROOT)
    closure = Erx::FuzzWarm.closure(target: TARGET, root: ROOT)
    passes = /^fuzz: \d+ rounds ok, \d+ accepted$/
    output = Erx::FuzzSeed.prove(seeds: SEEDS, sources: closure.sources, passes: passes) do |planted|
      fuzz(closure, planted, seed: seed)
    end
    puts output[/^fuzz: .*$/]
    puts "erx_pl011:console_uart/1 agrees with its reference, and #{SEEDS.size} seeded faults each fail their verdict"
  end

  # In a directory of its own, which also takes the crash dump of a failed round.
  def fuzz(closure, planted, seed:)
    Dir.mktmpdir('erx-pl011-console-uart-fuzz') do |work|
      closure.compile(work: work, planted: planted)
      Open3.capture2e('gtimeout', '-k', '10', DEADLINE_SECONDS, ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                      '-run', TARGET, 'run', seed.to_s, '-s', 'init', 'stop', chdir: work, stdin_data: '')
    end
  end
end

if $PROGRAM_NAME == __FILE__
  seed = 1
  OptionParser.new { |flags| flags.on('--seed N', Integer) { |value| seed = value } }.parse!
  ErxPl011ConsoleUartFuzz.run(seed: seed)
end

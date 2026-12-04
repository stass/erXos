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

# The fuzz target of erx_mini_uart:console_uart/1, the parse of the console's device words
# that the boot information carries to init's arguments on the Raspberry Pi 4, compiled from
# source with every module it calls (Erx::FuzzWarm.closure) and run alone on stock's emulator
# (ERX_ERL and ERX_ERLC, the oracle's), so it needs no hosted build. It runs the module as it
# is, then each seeded copy, planted at its erx-seed marker, which must fail: a copy that takes
# the first of several entries shows the reference reads duplicates, one that accepts any
# clock shows it refuses an entry with a clock, which the mini UART's row never carries, and
# one that takes a shared line for a direct one shows it refuses the difference.
module ErxMiniUartConsoleUartFuzz
  ROOT = File.expand_path('../..', __dir__)
  TARGET = 'erx_mini_uart_console_uart_fuzz'

  DEADLINE_SECONDS = '120'

  # Each verdict is matched with its opening brace where it has one, so one is not read inside another.
  SEEDS = [
    Erx::FuzzSeed::Seed.new(name: 'mini-uart-first-entry', fault: 'taking the first of several entries',
                            from: 'Clock | _]]', to: 'Clock | _] | _]', verdict: 'disagrees_with_reference'),
    Erx::FuzzSeed::Seed.new(name: 'mini-uart-any-clock', fault: 'accepting any clock', from: '{ok, 0}', to: '{ok, _}',
                            verdict: 'disagrees_with_reference'),
    Erx::FuzzSeed::Seed.new(name: 'mini-uart-shared-line', fault: 'reading a shared line as direct',
                            from: '{shared, Line}.', to: 'Line.', verdict: 'disagrees_with_reference')
  ].freeze

  module_function

  def run(seed:)
    Erx::Generated.ensure(root: ROOT)
    closure = Erx::FuzzWarm.closure(target: TARGET, root: ROOT)
    output = Erx::FuzzSeed.prove(seeds: SEEDS, sources: closure.sources, passes: /^fuzz: \d+ rounds ok, \d+ accepted$/) do |planted|
      fuzz(closure, planted, seed: seed)
    end
    puts output[/^fuzz: .*$/]
    puts 'erx_mini_uart:console_uart/1 agrees with its reference, and no seeded copy does ' \
         "(#{SEEDS.map(&:fault).join('; ')})"
  end

  # In a directory of its own, which also takes the crash dump of a failed round.
  def fuzz(closure, planted, seed:)
    Dir.mktmpdir('erx-mini-uart-fuzz') do |work|
      closure.compile(work: work, planted: planted)
      Open3.capture2e('gtimeout', '-k', '10', DEADLINE_SECONDS, ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                      '-run', TARGET, 'run', seed.to_s, '-s', 'init', 'stop', chdir: work, stdin_data: '')
    end
  end
end

if $PROGRAM_NAME == __FILE__
  seed = 1
  OptionParser.new { |flags| flags.on('--seed N', Integer) { |value| seed = value } }.parse!
  ErxMiniUartConsoleUartFuzz.run(seed: seed)
end

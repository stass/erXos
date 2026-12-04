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

# The fuzz target of erx_hid_core, the HID function's fold (test/erlang/erx_hid_core_fuzz.erl),
# compiled from source with every module it calls (Erx::FuzzWarm.closure), the parser whose
# layouts it folds against, the descriptor's cases and fuzz target it draws layouts from, and
# the generated translations and input record modules among them, and run alone on stock's
# emulator (ERX_ERL and ERX_ERLC, the oracle's). It runs the sources as they are, then, for
# each seeded fault, the sources with the fault planted at its erx-seed marker, which must
# fail with the verdict the fault breaks: a position normalized without clamping it to its
# logical range, and wheel steps handed on without their record range; each shows a device's
# value outside its declared range reaches a record only through the clamp.
module ErxHidCoreFuzz
  ROOT = File.expand_path('../..', __dir__)
  TARGET = 'erx_hid_core_fuzz'
  STAND_INS = [].freeze
  # Each run is under this deadline, and tools/erx gives the whole runner its own.
  DEADLINE_SECONDS = '300'
  # Each verdict is matched with its opening brace so one is not read inside another.
  SEEDS = [
    Erx::FuzzSeed::Seed.new(name: 'hid-core-axis-clamp', fault: 'a position normalized without its clamp',
                            from: 'erx_input_codec:axis(V, Min, Max)', to: 'V', verdict: 'out_of_bounds:'),
    Erx::FuzzSeed::Seed.new(name: 'hid-core-wheel-range',
                            fault: 'wheel steps handed on without their record range',
                            from: 'erx_input_codec:wheel(Steps)', to: 'Steps', verdict: 'out_of_bounds:')
  ].freeze

  module_function

  def run(seed:)
    Erx::Generated.ensure(root: ROOT)
    closure = Erx::FuzzWarm.closure(target: TARGET, root: ROOT, stand_ins: STAND_INS)
    output = Erx::FuzzSeed.prove(seeds: SEEDS, sources: closure.sources, passes: /^fuzz: \d+ rounds ok, \d+ accepted$/) do |planted|
      fuzz(closure, planted, seed: seed)
    end
    puts output[/^fuzz: .*$/]
    puts "erx_hid_core keeps every record in bounds under fuzzing, and #{SEEDS.size} seeded faults each fail their verdict"
  end

  # In a directory of its own, which also takes the crash dump of a failed round.
  def fuzz(closure, planted, seed:)
    Dir.mktmpdir('erx-hid-core-fuzz') do |work|
      closure.compile(work: work, planted: planted)
      Open3.capture2e('gtimeout', '-k', '10', DEADLINE_SECONDS, ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                      '-run', TARGET, 'run', seed.to_s, '-s', 'init', 'stop', chdir: work, stdin_data: '')
    end
  end
end

if $PROGRAM_NAME == __FILE__
  seed = 1
  OptionParser.new { |flags| flags.on('--seed N', Integer) { |value| seed = value } }.parse!
  ErxHidCoreFuzz.run(seed: seed)
end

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

# The fuzz target of /dev's entry names and ctl writes, erx_devfs_core:find/2 and
# command/1 (test/erlang/erx_devfs_fuzz.erl), compiled from source with every module it
# calls (Erx::FuzzWarm.closure), erx_inspector and the generated schema and text modules
# among them, and run alone on stock's emulator (ERX_ERL and ERX_ERLC, the oracle's), so it
# needs no hosted build. It runs the sources as they are, then, for each seeded fault, the
# sources with the fault planted at its erx-seed marker, which must fail with the verdict
# the fault breaks: a command/1 that takes any write starting with "reset" would restart a
# driver on "reset now" or "resetx".
module ErxDevfsFuzz
  ROOT = File.expand_path('../..', __dir__)
  TARGET = 'erx_devfs_fuzz'
  STAND_INS = [].freeze
  # Each run is under this deadline, and tools/erx gives the whole runner its own.
  DEADLINE_SECONDS = '120'

  # Each verdict is matched with its opening brace so one is not read inside another.
  SEEDS = [
    Erx::FuzzSeed::Seed.new(name: 'devfs-reset-prefix',
                            fault: 'a ctl write that only starts with reset taken as reset',
                            from: '<<"reset\n">>', to: '<<"reset", _/binary>>',
                            verdict: '{command_disagrees,')
  ].freeze

  module_function

  def run(seed:)
    Erx::Generated.ensure(root: ROOT)
    closure = Erx::FuzzWarm.closure(target: TARGET, root: ROOT, stand_ins: STAND_INS)
    output = Erx::FuzzSeed.prove(seeds: SEEDS, sources: closure.sources, passes: /^fuzz: \d+ rounds ok, \d+ accepted$/) do |planted|
      fuzz(closure, planted, seed: seed)
    end
    puts output[/^fuzz: .*$/]
    puts "erx_devfs_core reads each /dev name and ctl write in its one spelling, and #{SEEDS.size} seeded faults each fail their verdict"
  end

  # In a directory of its own, which also takes the crash dump of a failed round.
  def fuzz(closure, planted, seed:)
    Dir.mktmpdir('erx-devfs-fuzz') do |work|
      closure.compile(work: work, planted: planted)
      Open3.capture2e('gtimeout', '-k', '10', DEADLINE_SECONDS, ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                      '-run', TARGET, 'run', seed.to_s, '-s', 'init', 'stop', chdir: work, stdin_data: '')
    end
  end
end

if $PROGRAM_NAME == __FILE__
  seed = 1
  OptionParser.new { |flags| flags.on('--seed N', Integer) { |value| seed = value } }.parse!
  ErxDevfsFuzz.run(seed: seed)
end

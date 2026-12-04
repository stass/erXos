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

# The fuzz target of the control tree's ctl file, erx_bt_fs_tree:parse/1
# (test/erlang/erx_bt_ctl_fuzz.erl), compiled from source with every module it calls
# (Erx::FuzzWarm.closure), erx_bt_pair among them, whose id/1 checks a bond's id, and run
# alone on stock's emulator (ERX_ERL and ERX_ERLC, the oracle's), so it needs no hosted
# build. It runs the sources as they are, then, for each seeded fault, the sources with the
# fault planted at its erx-seed marker, which must fail with the verdict the fault breaks:
# an id is written in lower case, and one in another case names no bond.
module ErxBtCtlFuzz
  ROOT = File.expand_path('../..', __dir__)
  TARGET = 'erx_bt_ctl_fuzz'
  STAND_INS = [].freeze
  # Each run is under this deadline, and tools/erx gives the whole runner its own.
  DEADLINE_SECONDS = '120'

  # Each verdict is matched with its opening brace so one is not read inside another.
  SEEDS = [
    Erx::FuzzSeed::Seed.new(name: 'bt-ctl-id-upper-case',
                            fault: 'an id check that takes upper-case digits',
                            from: ' C =< $f.', to: ' C =< $f orelse C >= $A andalso C =< $F.',
                            verdict: '{disagrees_with_writer,')
  ].freeze

  module_function

  def run(seed:)
    Erx::Generated.ensure(root: ROOT)
    closure = Erx::FuzzWarm.closure(target: TARGET, root: ROOT, stand_ins: STAND_INS)
    output = Erx::FuzzSeed.prove(seeds: SEEDS, sources: closure.sources, passes: /^fuzz: \d+ rounds ok, \d+ accepted$/) do |planted|
      fuzz(closure, planted, seed: seed)
    end
    puts output[/^fuzz: .*$/]
    puts "erx_bt_fs_tree takes ctl's commands alone, and #{SEEDS.size} seeded faults each fail their verdict"
  end

  # In a directory of its own, which also takes the crash dump of a failed round.
  def fuzz(closure, planted, seed:)
    Dir.mktmpdir('erx-bt-ctl-fuzz') do |work|
      closure.compile(work: work, planted: planted)
      Open3.capture2e('gtimeout', '-k', '10', DEADLINE_SECONDS, ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                      '-run', TARGET, 'run', seed.to_s, '-s', 'init', 'stop', chdir: work, stdin_data: '')
    end
  end
end

if $PROGRAM_NAME == __FILE__
  seed = 1
  OptionParser.new { |flags| flags.on('--seed N', Integer) { |value| seed = value } }.parse!
  ErxBtCtlFuzz.run(seed: seed)
end

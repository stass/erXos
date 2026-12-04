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

# The fuzz target of the reader of the control tree's lines, erx_bt_pair:next/1, bonds/1,
# parse/1 and parse_bond/1 (test/erlang/erx_bt_pair_fuzz.erl over the stub file
# test/erlang/erx_bt_pair_stub.erl), compiled from source with every module it calls
# (Erx::FuzzWarm.closure) and run alone on stock's emulator (ERX_ERL and ERX_ERLC, the
# oracle's), so it needs no hosted build. It runs the sources as they are, then a copy
# planted at its erx-seed marker whose buffer bound is checked only at a newline, which must
# fail: an unterminated stream past bt_pair_line_max is overlong.
module ErxBtPairFuzz
  ROOT = File.expand_path('../..', __dir__)
  TARGET = 'erx_bt_pair_fuzz'

  DEADLINE_SECONDS = '120'

  # Each verdict is matched with its opening brace where it has one, so one is not read inside another.
  SEEDS = [
    Erx::FuzzSeed::Seed.new(name: 'bt-pair-overlong', fault: 'a buffer bound checked only at a newline',
                            from: 'byte_size(Held) > ?ERX_BT_PAIR_LINE_MAX', to: 'false',
                            verdict: 'disagrees_with_model'),
    Erx::FuzzSeed::Seed.new(name: 'bt-pair-line-bound', fault: 'a read that asks for a whole line whatever is held',
                            from: '?ERX_BT_PAIR_LINE_MAX + 1 - byte_size(Held))', to: '?ERX_BT_PAIR_LINE_MAX + 1)',
                            verdict: 'disagrees_with_model')
  ].freeze

  module_function

  def run(seed:)
    Erx::Generated.ensure(root: ROOT)
    closure = Erx::FuzzWarm.closure(target: TARGET, root: ROOT)
    output = Erx::FuzzSeed.prove(seeds: SEEDS, sources: closure.sources, passes: /^fuzz: \d+ rounds ok, \d+ accepted$/) do |planted|
      fuzz(closure, planted, seed: seed)
    end
    puts output[/^fuzz: .*$/]
    puts 'erx_bt_pair reads within its bound at every split, and a reader that checks the bound only at a newline does not pass'
  end

  # In a directory of its own, which also takes the crash dump of a failed round.
  def fuzz(closure, planted, seed:)
    Dir.mktmpdir('erx-bt-pair-fuzz') do |work|
      closure.compile(work: work, planted: planted)
      Open3.capture2e('gtimeout', '-k', '10', DEADLINE_SECONDS, ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                      '-run', TARGET, 'run', seed.to_s, '-s', 'init', 'stop', chdir: work, stdin_data: '')
    end
  end
end

if $PROGRAM_NAME == __FILE__
  seed = 1
  OptionParser.new { |flags| flags.on('--seed N', Integer) { |value| seed = value } }.parse!
  ErxBtPairFuzz.run(seed: seed)
end

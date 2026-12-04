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

# The fuzz target of rc.conf, erx_start_table:parse_rc_conf/1 with merge/3 and set/3
# over what it reads (test/erlang/erx_rc_conf_fuzz.erl), compiled from source with every
# module it calls (Erx::FuzzWarm.closure) and run alone on stock's emulator (ERX_ERL and
# ERX_ERLC, the oracle's), so it needs no hosted build. It runs the sources as they are, then
# each copy of erx_start_table planted at an erx-seed marker without the 64 KiB bound at that
# line, which must fail: a file past the bound would then be read.
module ErxRcConfFuzz
  ROOT = File.expand_path('../..', __dir__)
  TARGET = 'erx_rc_conf_fuzz'

  DEADLINE_SECONDS = '120'

  # Each verdict is matched with its opening brace where it has one, so one is not read inside another.
  SEEDS = [
    Erx::FuzzSeed::Seed.new(name: 'rc-conf-parse-bound', fault: 'the 64 KiB bound removed from parse_rc_conf',
                            from: '?ERX_START_RC_CONF_MAX', to: '(1 bsl 30)', verdict: 'accepted_over_bound'),
    Erx::FuzzSeed::Seed.new(name: 'rc-conf-set-bound', fault: 'the 64 KiB bound removed from set',
                            from: '?ERX_START_RC_CONF_MAX', to: '(1 bsl 30)', verdict: 'accepted_over_bound'),
    Erx::FuzzSeed::Seed.new(name: 'rc-conf-set-result-bound', fault: 'the 64 KiB bound removed from the result of set',
                            from: '?ERX_START_RC_CONF_MAX', to: '(1 bsl 30)', verdict: 'accepted_over_bound')
  ].freeze

  module_function

  def run(seed:)
    Erx::Generated.ensure(root: ROOT)
    closure = Erx::FuzzWarm.closure(target: TARGET, root: ROOT)
    output = Erx::FuzzSeed.prove(seeds: SEEDS, sources: closure.sources, passes: /^fuzz: \d+ rounds ok, \d+ [a-z ]+$/) do |planted|
      fuzz(closure, planted, seed: seed)
    end
    puts output[/^fuzz: .*$/]
    puts 'erx_start_table reads rc.conf within its 64 KiB bound, and a file past it does not pass'
  end

  # In a directory of its own, which also takes the crash dump of a failed round.
  def fuzz(closure, planted, seed:)
    Dir.mktmpdir('erx-rc-conf-fuzz') do |work|
      closure.compile(work: work, planted: planted)
      Open3.capture2e('gtimeout', '-k', '10', DEADLINE_SECONDS, ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                      '-run', TARGET, 'run', seed.to_s, '-s', 'init', 'stop', chdir: work, stdin_data: '')
    end
  end
end

if $PROGRAM_NAME == __FILE__
  seed = 1
  OptionParser.new { |flags| flags.on('--seed N', Integer) { |value| seed = value } }.parse!
  ErxRcConfFuzz.run(seed: seed)
end

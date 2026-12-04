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

# The fuzz target of the Raspberry Pi's CPU clock answer, erx_cpufreq_vc:answer/2
# (test/erlang/erx_cpufreq_vc_fuzz.erl), compiled from source with every module it calls
# (Erx::FuzzWarm.closure) and run alone on stock's emulator (ERX_ERL and ERX_ERLC, the
# oracle's), so it needs no hosted build. It runs the sources as they are, then a copy
# planted at its erx-seed marker that matches an answer by its first 8 bytes, which must
# fail: a longer answer would then be read as a level.
module ErxCpufreqVcFuzz
  ROOT = File.expand_path('../..', __dir__)
  TARGET = 'erx_cpufreq_vc_fuzz'

  DEADLINE_SECONDS = '120'

  # Each verdict is matched with its opening brace where it has one, so one is not read inside another.
  SEEDS = [
    Erx::FuzzSeed::Seed.new(name: 'cpufreq-vc-exact-answer', fault: 'an answer matched by its first 8 bytes',
                            from: 'Hz:32/little>>', to: 'Hz:32/little, _/binary>>', verdict: 'disagrees')
  ].freeze

  module_function

  def run(seed:)
    Erx::Generated.ensure(root: ROOT)
    closure = Erx::FuzzWarm.closure(target: TARGET, root: ROOT)
    output = Erx::FuzzSeed.prove(seeds: SEEDS, sources: closure.sources, passes: /^fuzz: \d+ rounds ok, \d+ levels$/) do |planted|
      fuzz(closure, planted, seed: seed)
    end
    puts output[/^fuzz: .*$/]
    puts 'erx_cpufreq_vc reads a level only from an answer of exactly 8 bytes, and a longer one does not pass'
  end

  # In a directory of its own, which also takes the crash dump of a failed round.
  def fuzz(closure, planted, seed:)
    Dir.mktmpdir('erx-cpufreq-vc-fuzz') do |work|
      closure.compile(work: work, planted: planted)
      Open3.capture2e('gtimeout', '-k', '10', DEADLINE_SECONDS, ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                      '-run', TARGET, 'run', seed.to_s, '-s', 'init', 'stop', chdir: work, stdin_data: '')
    end
  end
end

if $PROGRAM_NAME == __FILE__
  seed = 1
  OptionParser.new { |flags| flags.on('--seed N', Integer) { |value| seed = value } }.parse!
  ErxCpufreqVcFuzz.run(seed: seed)
end

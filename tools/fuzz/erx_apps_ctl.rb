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

# The fuzz target of the start service's ctl file, erx_start_table:parse_ctl/1
# (test/erlang/erx_apps_ctl_fuzz.erl), compiled from source and run alone on stock's
# emulator (ERX_ERL and ERX_ERLC, the oracle's), so it needs no hosted build. It runs
# the sources as they are, then a copy of erx_start_table without the 4,096-byte bound
# on a write, which must fail: a longer write would then be read as a command.
# Each seeded fault is planted at its erx-seed marker; the run of the planted copy
# must fail with the verdict the fault breaks.
# Each seeded fault is planted at its erx-seed marker; the run of the planted copy
# must fail with the verdict the fault breaks.
# Each seeded fault is planted at its erx-seed marker; the run of the planted copy
# must fail with the verdict the fault breaks.
# Each seeded fault is planted at its erx-seed marker; the run of the planted copy
# must fail with the verdict the fault breaks.
module ErxAppsCtlFuzz
  ROOT = File.expand_path('../..', __dir__)
  TARGET = 'erx_apps_ctl_fuzz'
  DEADLINE_SECONDS = '120'

  SEEDS = [
    Erx::FuzzSeed::Seed.new(name: 'apps-ctl-a-ctl-write-past-4-096-bytes-taken', fault: 'a ctl write past 4,096 bytes taken',
                            from: '?ERX_START_CTL_MAX', to: '(1 bsl 30)',
                            verdict: 'accepted_over_bound')
  ].freeze

  module_function

  def run(seed:)
    Erx::Generated.ensure(root: ROOT)
    closure = Erx::FuzzWarm.closure(target: TARGET, root: ROOT)
    output = Erx::FuzzSeed.prove(seeds: SEEDS, sources: closure.sources, passes: /^fuzz: \d+ rounds ok, \d+ [a-z ]+$/) do |planted|
      fuzz(closure, planted, seed: seed)
    end
    puts "erx_start_table reads one ctl write of at most 4,096 bytes, and a longer one does not pass, and its seeded fault fails its verdict"
  end

  # In a directory of its own, which also takes the crash dump of a failed round. The
  # seeded copy may leave a variable unused, so nothing here compiles with -Werror.
  def fuzz(closure, planted, seed:)
    Dir.mktmpdir('erx-apps-ctl-fuzz') do |work|
      closure.compile(work: work, planted: planted)
      Open3.capture2e('gtimeout', '-k', '10', DEADLINE_SECONDS, ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                      '-run', TARGET, 'run', seed.to_s, '-s', 'init', 'stop', chdir: work, stdin_data: '')
    end
  end
end

if $PROGRAM_NAME == __FILE__
  options = { seed: 1 }
  OptionParser.new { |flags| flags.on('--seed N', Integer) { |value| options[:seed] = value } }.parse!
  ErxAppsCtlFuzz.run(seed: options.fetch(:seed))
end

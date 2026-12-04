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

# The fuzz target of /proc's entry names, erx_procfs_core:child/2 and walk/3
# (test/erlang/erx_procfs_fuzz.erl), compiled from source with the schema, the inspector
# and the renderer they call (the generated schema and text tables from build/gen), and
# run alone on stock's emulator (ERX_ERL and ERX_ERLC, the oracle's), so it needs no
# hosted build. It runs the sources as they are, then a copy of erx_procfs_core whose
# child/2 lets a name hold "/", which must fail: a name "/cpus" at the root would then
# read as cpus in a second spelling.
# Each seeded fault is planted at its erx-seed marker; the run of the planted copy
# must fail with the verdict the fault breaks.
# Each seeded fault is planted at its erx-seed marker; the run of the planted copy
# must fail with the verdict the fault breaks.
# Each seeded fault is planted at its erx-seed marker; the run of the planted copy
# must fail with the verdict the fault breaks.
# Each seeded fault is planted at its erx-seed marker; the run of the planted copy
# must fail with the verdict the fault breaks.
module ErxProcfsFuzz
  ROOT = File.expand_path('../..', __dir__)
  TARGET = 'erx_procfs_fuzz'
  DEADLINE_SECONDS = '120'

  SEEDS = [
    Erx::FuzzSeed::Seed.new(name: 'procfs-a-name-holding-a-slash-taken', fault: 'a name holding a slash taken',
                            from: 'case binary:match(Name, <<"/">>) of', to: 'case nomatch of',
                            verdict: %w[second_spelling not_one_level_below disagrees_with_writer walk_disagrees])
  ].freeze

  module_function

  def run(seed:)
    Erx::Generated.ensure(root: ROOT)
    closure = Erx::FuzzWarm.closure(target: TARGET, root: ROOT)
    output = Erx::FuzzSeed.prove(seeds: SEEDS, sources: closure.sources, passes: /^fuzz: \d+ rounds ok, \d+ accepted$/) do |planted|
      fuzz(closure, planted, seed: seed)
    end
    puts "erx_procfs_core:child/2 reads each entry name in its one spelling, and a name holding \"/\" does not pass, and its seeded fault fails its verdict"
  end

  # In a directory of its own, which also takes the crash dump of a failed round. The
  # seeded copy may leave a variable unused, so nothing here compiles with -Werror.
  def fuzz(closure, planted, seed:)
    Dir.mktmpdir('erx-procfs-fuzz') do |work|
      closure.compile(work: work, planted: planted)
      Open3.capture2e('gtimeout', '-k', '10', DEADLINE_SECONDS, ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                      '-run', TARGET, 'run', seed.to_s, '-s', 'init', 'stop', chdir: work, stdin_data: '')
    end
  end
end

if $PROGRAM_NAME == __FILE__
  options = { seed: 1 }
  OptionParser.new { |flags| flags.on('--seed N', Integer) { |value| options[:seed] = value } }.parse!
  ErxProcfsFuzz.run(seed: options.fetch(:seed))
end

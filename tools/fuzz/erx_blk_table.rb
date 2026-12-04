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

# The fuzz target of the block driver's parse of the boot medium's partition table,
# erx_blk_table:admit/2, and of a window's check, place/3, compiled from source and run
# alone on stock's emulator (ERX_ERL and ERX_ERLC, the oracle's), so it needs no hosted
# build. It runs the module as it is, then a copy that admits a data partition running
# past the medium's end, which must fail: that shows the reference holds the data
# partition to the medium.
# Each seeded fault is planted at its erx-seed marker; the run of the planted copy
# must fail with the verdict the fault breaks.
# Each seeded fault is planted at its erx-seed marker; the run of the planted copy
# must fail with the verdict the fault breaks.
# Each seeded fault is planted at its erx-seed marker; the run of the planted copy
# must fail with the verdict the fault breaks.
# Each seeded fault is planted at its erx-seed marker; the run of the planted copy
# must fail with the verdict the fault breaks.
module ErxBlkTableFuzz
  ROOT = File.expand_path('../..', __dir__)
  TARGET = 'erx_blk_table_fuzz'
  DEADLINE_SECONDS = '120'

  SEEDS = [
    Erx::FuzzSeed::Seed.new(name: 'blk-table-a-data-partition-admitted-past-the-grown-end', fault: 'a data partition admitted past the grown end',
                            from: '?ERX_MEDIUM_DATA_START + Sectors =< grown_end(Capacity)', to: 'true',
                            verdict: 'disagrees_with_reference')
  ].freeze

  module_function

  def run(seed:)
    Erx::Generated.ensure(root: ROOT)
    closure = Erx::FuzzWarm.closure(target: TARGET, root: ROOT)
    output = Erx::FuzzSeed.prove(seeds: SEEDS, sources: closure.sources, passes: /^fuzz: \d+ rounds ok, \d+ accepted$/) do |planted|
      fuzz(closure, planted, seed: seed)
    end
    puts "erx_blk_table:admit/2 agrees with its reference, and admitting a data partition past the grown end does not, and its seeded fault fails its verdict"
  end

  # In a directory of its own, which also takes the crash dump of a failed round. The
  # seeded copy may leave a variable unused, so nothing here compiles with -Werror.
  def fuzz(closure, planted, seed:)
    Dir.mktmpdir('erx-blk-table-fuzz') do |work|
      closure.compile(work: work, planted: planted)
      Open3.capture2e('gtimeout', '-k', '10', DEADLINE_SECONDS, ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                      '-run', TARGET, 'run', seed.to_s, '-s', 'init', 'stop', chdir: work, stdin_data: '')
    end
  end
end

if $PROGRAM_NAME == __FILE__
  options = { seed: 1 }
  OptionParser.new { |flags| flags.on('--seed N', Integer) { |value| options[:seed] = value } }.parse!
  ErxBlkTableFuzz.run(seed: options.fetch(:seed))
end

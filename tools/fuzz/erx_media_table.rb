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

# The fuzz target of the partition table's reader, erx_media_table
# (test/erlang/erx_media_table_fuzz.erl, docs/design-drives.md "Fuzz targets"),
# compiled from source and run alone on stock's emulator (ERX_ERL and ERX_ERLC, the
# oracle's), so it needs no hosted build, over the media erx_media_table_cases writes
# as its seeds. It runs the reader as it is, then each seeded copy, which must fail
# with its verdict: one whose integrity check lets an entry end past the medium, so a
# mutated entry is served outside it, and one whose GPT metadata rule is dropped, so a
# volume is served over a sector of the table.
# Each seeded fault is planted at its erx-seed marker; the run of the planted copy
# must fail with the verdict the fault breaks.
# Each seeded fault is planted at its erx-seed marker; the run of the planted copy
# must fail with the verdict the fault breaks.
# Each seeded fault is planted at its erx-seed marker; the run of the planted copy
# must fail with the verdict the fault breaks.
# Each seeded fault is planted at its erx-seed marker; the run of the planted copy
# must fail with the verdict the fault breaks.
module ErxMediaTableFuzz
  ROOT = File.expand_path('../..', __dir__)
  TARGET = 'erx_media_table_fuzz'
  DEADLINE_SECONDS = '300'

  SEEDS = [
    Erx::FuzzSeed::Seed.new(name: 'media-table-an-entry-let-end-past-the-medium', fault: 'an entry let end past the medium',
                            from: 'Last =< LastUsable orelse fail({past_the_end, [Number]})', to: 'is_integer(Last)',
                            verdict: %w[served_outside served_metadata]),
    Erx::FuzzSeed::Seed.new(name: 'media-table-the-gpt-metadata-rule-dropped', fault: 'the GPT metadata rule dropped',
                            from: 'andalso fail({gpt_metadata, Copy})', to: 'andalso false',
                            verdict: 'served_metadata'),
    Erx::FuzzSeed::Seed.new(name: 'media-table-an-entry-starting-at-sector-1-skipped', fault: 'an entry starting at sector 1 skipped',
                            from: 'Type =/= 0, Start =/= 0, Length =/= 0],', to: 'Type =/= 0, Start > 1, Length =/= 0],',
                            verdict: 'served_whole_over_an_entry')
  ].freeze

  module_function

  def run(seed:)
    Erx::Generated.ensure(root: ROOT)
    closure = Erx::FuzzWarm.closure(target: TARGET, root: ROOT)
    output = Erx::FuzzSeed.prove(seeds: SEEDS, sources: closure.sources, passes: /^fuzz: \d+ rounds ok, \d+ accepted$/) do |planted|
      fuzz(closure, planted, seed: seed)
    end
    puts "erx_media_table serves only volumes inside the medium and apart from its table, and its 3 seeded faults each fail their verdict"
  end

  # In a directory of its own, which also takes the crash dump of a failed round. The
  # seeded copy may leave a variable unused, so nothing here compiles with -Werror.
  def fuzz(closure, planted, seed:)
    Dir.mktmpdir('erx-media-table-fuzz') do |work|
      closure.compile(work: work, planted: planted)
      Open3.capture2e('gtimeout', '-k', '10', DEADLINE_SECONDS, ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                      '-run', TARGET, 'run', seed.to_s, '-s', 'init', 'stop', chdir: work, stdin_data: '')
    end
  end
end

if $PROGRAM_NAME == __FILE__
  options = { seed: 1 }
  OptionParser.new { |flags| flags.on('--seed N', Integer) { |value| options[:seed] = value } }.parse!
  ErxMediaTableFuzz.run(seed: options.fetch(:seed))
end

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

# The fuzz target of erx_vt:feed/2, the terminal emulator's parser of a program's output
# (docs/design-display.md, "Verification and testing"). It is compiled from source with the
# generated width table and run alone on stock's emulator (ERX_ERL and ERX_ERLC, the
# oracle's), as the module is and then as copies that each break one guarantee, each of
# which must fail with the property that guards it: that shows the streams reach every
# bound and that the checks catch a break.
# Each seeded fault is planted at its erx-seed marker; the run of the planted copy
# must fail with the verdict the fault breaks.
# Each seeded fault is planted at its erx-seed marker; the run of the planted copy
# must fail with the verdict the fault breaks.
# Each seeded fault is planted at its erx-seed marker; the run of the planted copy
# must fail with the verdict the fault breaks.
# Each seeded fault is planted at its erx-seed marker; the run of the planted copy
# must fail with the verdict the fault breaks.
module ErxVtFuzz
  ROOT = File.expand_path('../..', __dir__)
  TARGET = 'erx_vt_fuzz'
  DEADLINE_SECONDS = '600'

  SEEDS = [
    Erx::FuzzSeed::Seed.new(name: 'vt-the-16-parameter-bound-dropped', fault: 'the 16-parameter bound dropped',
                            from: 'when Count >= ?MAX_PARAMS -> P#parser{current = none}', to: 'when Count >= 4 * ?MAX_PARAMS -> P#parser{current = none}',
                            verdict: 'fuzz_failure,parser_over_bound'),
    Erx::FuzzSeed::Seed.new(name: 'vt-the-4-kib-osc-bound-dropped', fault: 'the 4 KiB OSC bound dropped',
                            from: 'Longer when byte_size(Longer) > ?MAX_OSC -> overflow', to: 'Longer when byte_size(Longer) > 2 * ?MAX_OSC -> overflow',
                            verdict: 'fuzz_failure,parser_over_bound'),
    Erx::FuzzSeed::Seed.new(name: 'vt-the-repair-of-a-split-width-2-cell-dropped', fault: 'the repair of a split width-2 cell dropped',
                            from: 'list_to_tuple(repair(Edited, Blank))', to: 'list_to_tuple(Edited)',
                            verdict: 'fuzz_failure,wide_cell_unpaired'),
    Erx::FuzzSeed::Seed.new(name: 'vt-utf-8-not-carried-between-calls', fault: 'UTF-8 not carried between calls',
                            from: 'more -> VT#vt{lifetime = (VT#vt.lifetime)#lifetime{utf8 = Bytes}}', to: 'more -> VT',
                            verdict: 'fuzz_failure,split_differs'),
    Erx::FuzzSeed::Seed.new(name: 'vt-the-256-link-bound-dropped', fault: 'the 256-link bound dropped',
                            from: 'Kept = maps:remove(Id - ?MAX_LINKS, Links),', to: 'Kept = Links,',
                            verdict: 'fuzz_failure,links_over_bound')
  ].freeze

  module_function

  def run(seed:)
    Erx::Generated.ensure(root: ROOT)
    closure = Erx::FuzzWarm.closure(target: TARGET, root: ROOT)
    output = Erx::FuzzSeed.prove(seeds: SEEDS, sources: closure.sources, passes: /^fuzz: \d+ rounds ok$/) do |planted|
      fuzz(closure, planted, seed: seed)
    end
    puts "erx_vt:feed/2 keeps its invariants, and its 5 seeded faults each fail their verdict"
  end

  # In a directory of its own, which also takes the crash dump of a failed round. The
  # seeded copy may leave a variable unused, so nothing here compiles with -Werror.
  def fuzz(closure, planted, seed:)
    Dir.mktmpdir('erx-vt-fuzz') do |work|
      closure.compile(work: work, planted: planted)
      output, status = Open3.capture2e('gtimeout', '-k', '10', DEADLINE_SECONDS, ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                      '-run', TARGET, 'run', seed.to_s, '-s', 'init', 'stop', chdir: work, stdin_data: '')
      # A failed round may print raw bytes, which FuzzSeed matches as text.
      [output.scrub, status]
    end
  end
end

if $PROGRAM_NAME == __FILE__
  options = { seed: 1 }
  OptionParser.new { |flags| flags.on('--seed N', Integer) { |value| options[:seed] = value } }.parse!
  ErxVtFuzz.run(seed: options.fetch(:seed))
end

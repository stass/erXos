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

# The fuzz target of erx_pcie_cfg, the reader of a configuration-space snapshot, and of
# erx_pcie_walk, which places the structures it finds (test/erlang/erx_pcie_cfg_fuzz.erl),
# compiled from source with every module it calls (Erx::FuzzWarm.closure), the cases and
# the model beside it among them, and run alone on stock's emulator (ERX_ERL and ERX_ERLC,
# the oracle's). It runs the sources as they are, then, for each seeded fault, the sources
# with the fault planted at its erx-seed marker, which must fail with the verdict the fault
# breaks: a bound of the reader or the walk left out.
module ErxPcieCfgFuzz
  ROOT = File.expand_path('../..', __dir__)
  TARGET = 'erx_pcie_cfg_fuzz'
  STAND_INS = [].freeze
  # Each run is under this deadline, and tools/erx gives the whole runner its own.
  DEADLINE_SECONDS = '300'
  # Each verdict is matched with its opening brace so one is not read inside another.
  SEEDS = [
    Erx::FuzzSeed::Seed.new(name: 'pcie-cfg-msix-bar', fault: "the MSI-X table's BAR indicator left unbounded",
                            from: 'Indicator < ?ERX_PCIE_NORMAL_BARS', to: 'Indicator >= 0',
                            verdict: 'crash:'),
    Erx::FuzzSeed::Seed.new(name: 'pcie-cfg-msix-table-end', fault: "the MSI-X table's end left unbounded",
                            from: '=< 1 bsl 32,', to: '=< 1 bsl 64,', verdict: 'out_of_bounds:'),
    Erx::FuzzSeed::Seed.new(name: 'pcie-cfg-msix-structure',
                            fault: "an MSI-X capability's structure left unbounded",
                            from: 'fits(At, ?ERX_PCIE_MSIX_PBA + 4, msix)', to: 'ok', verdict: 'out_of_bounds:'),
    Erx::FuzzSeed::Seed.new(name: 'pcie-cfg-sizing-mask', fault: 'a sizing mask with holes taken',
                            from: 'contiguous(Bits, Lowest, Width)', to: 'true', verdict: 'out_of_bounds:'),
    Erx::FuzzSeed::Seed.new(name: 'pcie-walk-bar-size', fault: 'a BAR of 4 GiB or more taken as placeable',
                            from: '?ERX_PCIE_BAR_SIZE_LOG2_MAX', to: '63', verdict: 'out_of_bounds:'),
    Erx::FuzzSeed::Seed.new(name: 'pcie-walk-structure-bound', fault: "the structures' bound removed from the walk",
                            from: 'inside(Offset + Length,', to: 'inside(0,', verdict: 'out_of_bounds:'),
    Erx::FuzzSeed::Seed.new(name: 'pcie-walk-overlap', fault: "the structures' overlap rule removed from the walk",
                            from: 'BarA =:= BarB,', to: 'BarA =:= BarB + 6,', verdict: 'out_of_bounds:')
  ].freeze

  module_function

  def run(seed:)
    Erx::Generated.ensure(root: ROOT)
    closure = Erx::FuzzWarm.closure(target: TARGET, root: ROOT, stand_ins: STAND_INS)
    output = Erx::FuzzSeed.prove(seeds: SEEDS, sources: closure.sources, passes: /^fuzz: \d+ rounds ok, \d+ accepted, \d+ walked, \d+ sized$/) do |planted|
      fuzz(closure, planted, seed: seed)
    end
    puts output[/^fuzz: .*$/]
    puts "erx_pcie_cfg and the walk keep every bound under fuzzing, and #{SEEDS.size} seeded faults each fail their verdict"
  end

  # In a directory of its own, which also takes the crash dump of a failed round.
  def fuzz(closure, planted, seed:)
    Dir.mktmpdir('erx-pcie-cfg-fuzz') do |work|
      closure.compile(work: work, planted: planted)
      Open3.capture2e('gtimeout', '-k', '10', DEADLINE_SECONDS, ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                      '-run', TARGET, 'run', seed.to_s, '-s', 'init', 'stop', chdir: work, stdin_data: '')
    end
  end
end

if $PROGRAM_NAME == __FILE__
  seed = 1
  OptionParser.new { |flags| flags.on('--seed N', Integer) { |value| seed = value } }.parse!
  ErxPcieCfgFuzz.run(seed: seed)
end

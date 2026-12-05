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

# fuzz_bwfm_bss (test/erlang/erx_bwfm_bss_fuzz.erl; docs/design-wifi.md, "Untrusted
# input"): mutated escan results from a hostile firmware or air through erx_bwfm_bss,
# which must refuse them with an error, never a crash, and accept only sound BSSs.
# Compiled from source with every module it calls (Erx::FuzzWarm.closure) and run on
# stock's emulator (ERX_ERL and ERX_ERLC, the oracle's). It runs the decoder as it is,
# then, for each seeded fault, with the fault planted at its erx-seed marker, a bound
# dropped, which the target must find as a crash.
module ErxBwfmBssFuzz
  ROOT = File.expand_path('../..', __dir__)
  TARGET = 'erx_bwfm_bss_fuzz'
  DEADLINE_SECONDS = '240'

  SEEDS = [
    Erx::FuzzSeed::Seed.new(name: 'bwfm-bss-buflen-by-data',
                            fault: "buflen by the data dropped",
                            from: ', Buflen =< byte_size(Data) ->', to: ' ->', verdict: '{crash,'),
    Erx::FuzzSeed::Seed.new(name: 'bwfm-bss-length-by-fixed-part',
                            fault: "a record's length by the fixed part dropped",
                            from: 'when Length >= ?ERX_BWFM_BSS_INFO_SIZE, ', to: 'when ', verdict: '{crash,'),
    Erx::FuzzSeed::Seed.new(name: 'bwfm-bss-elements-by-record',
                            fault: "the elements' range by the record dropped",
                            from: ', Offset + Length =< byte_size(Record) ->', to: ' ->', verdict: '{crash,')
  ].freeze

  module_function

  def run(seed:)
    Erx::Generated.ensure(root: ROOT)
    closure = Erx::FuzzWarm.closure(target: TARGET, root: ROOT)
    passes = /^fuzz: \d+ rounds ok, \d+ accepted$/
    output = Erx::FuzzSeed.prove(seeds: SEEDS, sources: closure.sources, passes: passes) do |planted|
      fuzz(closure, planted, seed: seed)
    end
    puts output
    puts "erx_bwfm_bss refuses every mutated escan result without a crash, " \
         "and #{SEEDS.size} seeded faults each fail their verdict"
  end

  # In a directory of its own, which also takes the crash dump of a failed round.
  def fuzz(closure, planted, seed:)
    Dir.mktmpdir('erx-bwfm-bss-fuzz') do |work|
      closure.compile(work: work, planted: planted)
      Open3.capture2e('gtimeout', '-k', '10', DEADLINE_SECONDS, ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                      '-run', TARGET, 'run', seed.to_s, '-s', 'init', 'stop', chdir: work, stdin_data: '')
    end
  end
end

if $PROGRAM_NAME == __FILE__
  options = { seed: 1 }
  OptionParser.new { |flags| flags.on('--seed N', Integer) { |value| options[:seed] = value } }.parse!
  ErxBwfmBssFuzz.run(seed: options.fetch(:seed))
end

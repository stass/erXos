# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true
# erx-gate: fuzz seeded deadline=1800

require 'open3'
require 'optparse'
require 'tmpdir'
require_relative '../lib/erx/generated'
require_relative '../lib/erx/fuzz_seed'
require_relative '../lib/erx/fuzz_warm'

# The fuzz target of erx_erofs, the EROFS reader, and erx_verity, its funnel
# (test/erlang/erx_erofs_fuzz.erl): the fixture images fsimg wrote read as the
# tree they were made from, and mutations of them, the superblock's checksum mostly
# fixed up, fail each operation with an error and a diagnostic, never a crash or an
# unbounded read. Compiled from source with every module it calls
# (Erx::FuzzWarm.closure) and run on stock's emulator (ERX_ERL and ERX_ERLC, the
# oracle's). It runs the reader as it is, then each seeded fault (the erx-seed markers
# of erx_erofs.erl) planted in a copy, which the target must fail with the failure
# named for it: that shows the cases reach the code each fault breaks and the
# properties read what they claim.
module ErxErofsFuzz
  ROOT = File.expand_path('../..', __dir__)
  TARGET = 'erx_erofs_fuzz'
  FIXTURES = File.join(ROOT, 'test/fixtures/erofs')
  DEADLINE_SECONDS = '300'

  SEEDS = [
    Erx::FuzzSeed::Seed.new(name: 'erofs-name-bound',
                            fault: "a reader that does not bound a directory entry's name by its block",
                            from: '(Start < End andalso End =< byte_size(Bytes))', to: '(Start =/= End)',
                            verdict: 'fuzz failure: crash'),
    Erx::FuzzSeed::Seed.new(name: 'erofs-search-direction',
                            fault: 'a reader whose search over directory blocks goes the wrong way past a block',
                            from: 'Name > Last -> search_blocks(Fs, Dir, Name, Middle + 1, High);',
                            to: 'Name > Last -> search_blocks(Fs, Dir, Name, Low, Middle - 1);',
                            verdict: 'fuzz failure: mismatch'),
    Erx::FuzzSeed::Seed.new(name: 'erofs-checksum', fault: "a reader that skips the superblock's checksum",
                            from: 'orelse checksum_matches(Block0)', to: 'orelse true', verdict: 'fuzz failure: crc'),
    Erx::FuzzSeed::Seed.new(name: 'erofs-walk-names', fault: 'a reader that walks any number of names',
                            from: 'walk(Fs, Names) when length(Names) =< ?ERX_NS_NAMES_MAX ->',
                            to: 'walk(Fs, Names) ->', verdict: 'fuzz failure: names_bound'),
    Erx::FuzzSeed::Seed.new(name: 'erofs-diagnostic', fault: "a reader that drops a malformed image's diagnostic",
                            from: '_ = Log(diagnostic(Text, Args)),', to: '_ = {Log, Text, Args},',
                            verdict: 'fuzz failure: silent_eio')
  ].freeze

  module_function

  def run(seed:)
    Erx::Generated.ensure(root: ROOT)
    closure = Erx::FuzzWarm.closure(target: TARGET, root: ROOT)
    output = Erx::FuzzSeed.prove(seeds: SEEDS, sources: closure.sources, passes: /^fuzz: \d+ images ok$/) do |planted|
      fuzz(closure, planted, seed: seed)
    end
    puts output[/^fuzz: .*$/]
    puts "erx_erofs reads its fixtures as their tree and fails every mutated image cleanly, " \
         "and each of #{SEEDS.size} seeded faults fails"
  end

  # In a directory of its own, which also takes the crash dump of a failed run.
  def fuzz(closure, planted, seed:)
    Dir.mktmpdir('erx-erofs-fuzz') do |work|
      closure.compile(work: work, planted: planted)
      Open3.capture2e({ 'ERX_EROFS_FIXTURES' => FIXTURES }, 'gtimeout', '-k', '10', DEADLINE_SECONDS,
                      ENV.fetch('ERX_ERL'), '-noshell', '-pa', work, '-run', TARGET, 'run', seed.to_s,
                      chdir: work, stdin_data: '')
    end
  end
end

if $PROGRAM_NAME == __FILE__
  seed = 1
  OptionParser.new { |flags| flags.on('--seed N', Integer) { |value| seed = value } }.parse!
  ErxErofsFuzz.run(seed: seed)
end

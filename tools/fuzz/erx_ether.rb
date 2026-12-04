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

# The fuzz target of the `ether` interface's decoders (test/erlang/erx_ether_fuzz.erl): random
# terms of its messages and offers, and terms of no such shape, through the link's one decoder,
# erx_ether_message:decode/4, as the driver and the lender each read the other's, the lender's
# reader of the driver's messages in their envelope, erx_ether_lender:message/3, and
# erx_ether:offered/1, against a reference written with the plain list and map functions.
# Compiled from source with every module it calls (Erx::FuzzWarm.closure) and run alone on
# stock's emulator (ERX_ERL and ERX_ERLC, the oracle's), so it needs no hosted build. It runs
# the sources as they are, then, for each seeded fault, the sources with the fault planted at
# its erx-seed marker, which must fail with the verdict the fault breaks.
module ErxEtherFuzz
  ROOT = File.expand_path('../..', __dir__)
  TARGET = 'erx_ether_fuzz'
  DEADLINE_SECONDS = '240'

  # Each verdict is matched with its opening brace where it has one, so one is not read inside another.
  SEEDS = [
    Erx::FuzzSeed::Seed.new(name: 'ether-frames-bound',
                            fault: 'a frames list that may hold one entry past its bound',
                            from: '?ERX_ETHER_CREDIT_MAX)',
                            to: '?ERX_ETHER_CREDIT_MAX + 1)', verdict: '{decode,')
  ].freeze

  module_function

  def run(seed:)
    Erx::Generated.ensure(root: ROOT)
    closure = Erx::FuzzWarm.closure(target: TARGET, root: ROOT)
    passes = /^fuzz: \d+ rounds ok, \d+ targets$/
    output = Erx::FuzzSeed.prove(seeds: SEEDS, sources: closure.sources, passes: passes) do |planted|
      fuzz(closure, planted, seed: seed)
    end
    puts output[/^fuzz: .*$/]
    puts "erx_ether_message agrees with its reference, and #{SEEDS.size} seeded faults each fail their verdict"
  end

  # In a directory of its own, which also takes the crash dump of a failed round.
  def fuzz(closure, planted, seed:)
    Dir.mktmpdir('erx-ether-fuzz') do |work|
      closure.compile(work: work, planted: planted)
      Open3.capture2e('gtimeout', '-k', '10', DEADLINE_SECONDS, ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                      '-run', TARGET, 'run', seed.to_s, '-s', 'init', 'stop', chdir: work, stdin_data: '')
    end
  end
end

if $PROGRAM_NAME == __FILE__
  seed = 1
  OptionParser.new { |flags| flags.on('--seed N', Integer) { |value| seed = value } }.parse!
  ErxEtherFuzz.run(seed: seed)
end

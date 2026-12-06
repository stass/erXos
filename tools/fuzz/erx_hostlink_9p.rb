# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true
# erx-gate: fuzz seeded deadline=660

require 'open3'
require 'optparse'
require 'tmpdir'
require_relative '../lib/erx/generated'
require_relative '../lib/erx/fuzz_seed'
require_relative '../lib/erx/fuzz_warm'

# The fuzz target of the host link's 9P bridge core, erx_hostlink_9p
# (test/erlang/erx_hostlink_9p_fuzz.erl, docs/design-live.md, "Files between the host and the
# machine"). The pool fault shows the rounds reach the bound, the order fault that the order
# check catches a flush answered before an earlier flush of the same request or before the flush
# it names, and the answer fault that the end of a round catches a message left unanswered.
# Compiled from source with every module it calls (Erx::FuzzWarm.closure) and run alone on
# stock's emulator (ERX_ERL and ERX_ERLC, the oracle's), so it needs no hosted build. It runs
# the sources as they are, then, for each seeded fault, the sources with the fault planted at
# its erx-seed marker, which must fail with the verdict the fault breaks.
module ErxHostlink9pFuzz
  ROOT = File.expand_path('../..', __dir__)
  TARGET = 'erx_hostlink_9p_fuzz'
  DEADLINE_SECONDS = '300'

  # Each verdict is matched with its opening brace where it has one, so one is not read inside another.
  SEEDS = [
    Erx::FuzzSeed::Seed.new(name: 'hostlink-9p-pool',
                            fault: 'a fid table that admits one fid past the pool',
                            from: 'Pool ->',
                            to: 'Pool + 1 ->', verdict: 'out_of_bounds'),
    Erx::FuzzSeed::Seed.new(name: 'hostlink-9p-chain-order',
                            fault: 'each flush placed before every earlier message, its request among them',
                            from: 'seq = Seq}}',
                            to: 'seq = -Seq}}', verdict: ['flush_out_of_order', 'flush_before_its_target']),
    Erx::FuzzSeed::Seed.new(name: 'hostlink-9p-flush-after-reply',
                            fault: "Rflush sent at the flush, before its request's own reply",
                            from: 'not pending(Target, Seq, Slots)]',
                            to: 'true]', verdict: 'flush_before_its_target')
  ].freeze

  module_function

  def run(seed:)
    Erx::Generated.ensure(root: ROOT)
    closure = Erx::FuzzWarm.closure(target: TARGET, root: ROOT)
    passes = /^fuzz: \d+ rounds ok$/
    output = Erx::FuzzSeed.prove(seeds: SEEDS, sources: closure.sources, passes: passes) do |planted|
      fuzz(closure, planted, seed: seed)
    end
    puts output[/^fuzz: .*$/]
    puts "erx_hostlink_9p keeps its bounds, the order of its answers and answers every one, and #{SEEDS.size} seeded faults each fail their verdict"
  end

  # In a directory of its own, which also takes the crash dump of a failed round.
  def fuzz(closure, planted, seed:)
    Dir.mktmpdir('erx-hostlink-9p-fuzz') do |work|
      closure.compile(work: work, planted: planted)
      Open3.capture2e('gtimeout', '-k', '10', DEADLINE_SECONDS, ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                      '-run', TARGET, 'run', seed.to_s, '-s', 'init', 'stop', chdir: work, stdin_data: '')
    end
  end
end

if $PROGRAM_NAME == __FILE__
  seed = 1
  OptionParser.new { |flags| flags.on('--seed N', Integer) { |value| seed = value } }.parse!
  ErxHostlink9pFuzz.run(seed: seed)
end

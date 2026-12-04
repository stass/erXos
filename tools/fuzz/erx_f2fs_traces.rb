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

# The fuzz target of the host's reader of the F2FS oracle guest's traces,
# erx_f2fs_backend_posix:traces/2 (test/erlang/erx_f2fs_traces_fuzz.erl,
# docs/design-f2fs.md, "The Linux oracle guest"), compiled from source with every module it
# calls (Erx::FuzzWarm.closure) and run alone on stock's emulator (ERX_ERL and ERX_ERLC,
# the oracle's). It runs the sources as they are, then each seeded fault, planted at its
# erx-seed marker, which the target must fail with the failure named for it: without the
# size bound a guest's term past it is decoded, without the workload check a trace of
# requests the host never sent is stepped, and without the event shape check an event this
# backend never records is judged.
module ErxF2fsTracesFuzz
  ROOT = File.expand_path('../..', __dir__)
  TARGET = 'erx_f2fs_traces_fuzz'

  DEADLINE_SECONDS = '240'

  # Each verdict is matched with its opening brace where it has one, so one is not read inside another.
  SEEDS = [
    Erx::FuzzSeed::Seed.new(name: 'f2fs-traces-size-bound', fault: 'the size bound removed',
                            from: 'decoded_size(Bytes) =< ?TRACES_BYTES orelse throw(too_large)',
                            to: '_ = decoded_size(Bytes)', verdict: 'accepted_over_bound'),
    Erx::FuzzSeed::Seed.new(name: 'f2fs-traces-workload', fault: "the workload's requests unchecked",
                            from: '[Op | Ops]', to: '[_ | Ops]', verdict: 'accepted_foreign_ops'),
    Erx::FuzzSeed::Seed.new(name: 'f2fs-traces-event-shape', fault: 'the event shape unchecked',
                            from: 'committed := 0, reply := Reply} when map_size(Event) =:= length(Keys)',
                            to: 'reply := Reply}', verdict: 'accepted_misshapen')
  ].freeze

  module_function

  # The model backend, which the target hands erx_f2fs_interp in a map, so no call names it.
  EXTRA = %w[erx_f2fs_backend_model].freeze

  def run(seed:)
    Erx::Generated.ensure(root: ROOT)
    closure = Erx::FuzzWarm.closure(target: TARGET, root: ROOT, extra: EXTRA)
    output = Erx::FuzzSeed.prove(seeds: SEEDS, sources: closure.sources, passes: /^fuzz: \d+ rounds ok, \d+ accepted$/) do |planted|
      fuzz(closure, planted, seed: seed)
    end
    puts output[/^fuzz: .*$/]
    puts "the guest's traces are read within their bound and only as the host's workloads; #{SEEDS.size} seeded faults caught"
  end

  # In a directory of its own, which also takes the crash dump of a failed round.
  def fuzz(closure, planted, seed:)
    Dir.mktmpdir('erx-f2fs-traces-fuzz') do |work|
      closure.compile(work: work, planted: planted)
      Open3.capture2e('gtimeout', '-k', '10', DEADLINE_SECONDS, ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                      '-run', TARGET, 'run', seed.to_s, '-s', 'init', 'stop', chdir: work, stdin_data: '')
    end
  end
end

if $PROGRAM_NAME == __FILE__
  seed = 1
  OptionParser.new { |flags| flags.on('--seed N', Integer) { |value| seed = value } }.parse!
  ErxF2fsTracesFuzz.run(seed: seed)
end

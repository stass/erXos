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

# The fuzz target of the network tree's ctl lines, erx_network_tree:parse/2
# (test/erlang/erx_route_ctl_fuzz.erl; docs/design-network-stack.md, "The control path"):
# mutated lines from a writer of ctl, built from a seed line of each command and each
# refusal, are refused or read as a command whose words are the line's in canonical
# decimal and whose prefix has no bit set past its length, never a crash. Compiled from
# source with every module it calls (Erx::FuzzWarm.closure, erx_svc among them, whose
# ctl_line/2 bounds the line) and run on stock's emulator (ERX_ERL and ERX_ERLC, the
# oracle's). It runs the parser as it is, then, for each seeded fault, with the fault
# planted at its erx-seed marker: the line's length by svc_ctl_max, a number's leading
# zero, or the prefix's bits past its length, loosened, which the target must find as a
# violation.
module ErxRouteCtlFuzz
  ROOT = File.expand_path('../..', __dir__)
  TARGET = 'erx_route_ctl_fuzz'
  DEADLINE_SECONDS = '240'

  SEEDS = [
    Erx::FuzzSeed::Seed.new(name: 'wifi-ctl-line-length',
                            fault: "the line's length by svc_ctl_max loosened to twice",
                            from: 'when byte_size(Bytes) =< ?ERX_SVC_CTL_MAX ->',
                            to: 'when byte_size(Bytes) =< 2 * ?ERX_SVC_CTL_MAX ->', verdict: '{violation,'),
    Erx::FuzzSeed::Seed.new(name: 'route-ctl-number',
                            fault: "a number's leading zero accepted",
                            from: 'First >= $1, First =< $9 ->',
                            to: 'First >= $0, First =< $9 ->', verdict: '{violation,'),
    Erx::FuzzSeed::Seed.new(name: 'route-ctl-host-bits',
                            fault: "the prefix's bits past its length kept",
                            from: '0 ?= Bits band ((1 bsl (32 - Len)) - 1),',
                            to: '_ = Bits band ((1 bsl (32 - Len)) - 1),', verdict: '{violation,')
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
    puts "erx_network_tree refuses every mutated ctl line or reads it within its bounds, " \
         "and #{SEEDS.size} seeded faults each fail their verdict"
  end

  # In a directory of its own, which also takes the crash dump of a failed round.
  def fuzz(closure, planted, seed:)
    Dir.mktmpdir('erx-route-ctl-fuzz') do |work|
      closure.compile(work: work, planted: planted)
      Open3.capture2e('gtimeout', '-k', '10', DEADLINE_SECONDS, ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                      '-run', TARGET, 'run', seed.to_s, '-s', 'init', 'stop', chdir: work, stdin_data: '')
    end
  end
end

if $PROGRAM_NAME == __FILE__
  options = { seed: 1 }
  OptionParser.new { |flags| flags.on('--seed N', Integer) { |value| options[:seed] = value } }.parse!
  ErxRouteCtlFuzz.run(seed: options.fetch(:seed))
end

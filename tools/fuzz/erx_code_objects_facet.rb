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

# The fuzz target of the code_objects facet's request decoder,
# erx_code_objects_facet:decode/1 (test/erlang/erx_code_objects_facet_fuzz.erl), compiled
# from source with every module it calls (Erx::FuzzWarm.closure) and run alone on stock's
# emulator (ERX_ERL and ERX_ERLC, the oracle's), so it needs no hosted build. It runs the
# sources as they are, then a copy planted at each erx-seed marker with its bound removed,
# a create's size below 2^64 and a drop's number below 2^32, each of which must fail: a
# session could then ask the library for an object or a number no field of its call holds.
module ErxCodeObjectsFacetFuzz
  ROOT = File.expand_path('../..', __dir__)
  TARGET = 'erx_code_objects_facet_fuzz'

  DEADLINE_SECONDS = '120'

  # Each verdict is matched with its opening brace where it has one, so one is not read inside another.
  SEEDS = [
    Erx::FuzzSeed::Seed.new(name: 'code-objects-create-size', fault: 'a create of a size past 2^64',
                            from: ', Size < 1 bsl 64', to: '', verdict: 'accepted_out_of_bounds'),
    Erx::FuzzSeed::Seed.new(name: 'code-objects-drop-number', fault: 'a drop of a number past 2^32',
                            from: ', Number < 1 bsl 32', to: '', verdict: 'accepted_out_of_bounds')
  ].freeze

  module_function

  def run(seed:)
    Erx::Generated.ensure(root: ROOT)
    closure = Erx::FuzzWarm.closure(target: TARGET, root: ROOT)
    output = Erx::FuzzSeed.prove(seeds: SEEDS, sources: closure.sources, passes: /^fuzz: \d+ rounds ok, \d+ accepted$/) do |planted|
      fuzz(closure, planted, seed: seed)
    end
    puts output[/^fuzz: .*$/]
    puts 'erx_code_objects_facet:decode/1 takes exactly the requests the interface does, and neither bound removed passes'
  end

  # In a directory of its own, which also takes the crash dump of a failed round.
  def fuzz(closure, planted, seed:)
    Dir.mktmpdir('erx-code-objects-facet-fuzz') do |work|
      closure.compile(work: work, planted: planted)
      Open3.capture2e('gtimeout', '-k', '10', DEADLINE_SECONDS, ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                      '-run', TARGET, 'run', seed.to_s, '-s', 'init', 'stop', chdir: work, stdin_data: '')
    end
  end
end

if $PROGRAM_NAME == __FILE__
  seed = 1
  OptionParser.new { |flags| flags.on('--seed N', Integer) { |value| seed = value } }.parse!
  ErxCodeObjectsFacetFuzz.run(seed: seed)
end

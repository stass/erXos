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

# The fuzz target of the ble facet's admission, erx_ble_facet:admit/3
# (test/erlang/erx_ble_facet_fuzz.erl). Compiled from source with every module it calls
# (Erx::FuzzWarm.closure) and run alone on stock's emulator (ERX_ERL and ERX_ERLC, the
# oracle's), so it needs no hosted build. It runs the sources as they are, then, for each seeded
# fault, the sources with the fault planted at its erx-seed marker, which must fail with the
# verdict the fault breaks.
module ErxBleFacetFuzz
  ROOT = File.expand_path('../..', __dir__)
  TARGET = 'erx_ble_facet_fuzz'
  DEADLINE_SECONDS = '120'

  # Each verdict is matched with its opening brace where it has one, so one is not read inside another.
  SEEDS = [
    Erx::FuzzSeed::Seed.new(name: 'ble-facet-reply-code',
                            fault: "a reply's answer past the Application Error range admitted",
                            from: 'Code =< ?ERX_ATT_APPLICATION_ERROR_MAX',
                            to: 'Code =< 16#FF', verdict: 'should_refuse_badarg'),
    Erx::FuzzSeed::Seed.new(name: 'ble-facet-service',
                            fault: 'the service check dropped',
                            from: 'lists:member(Service, Services)',
                            to: 'true', verdict: 'should_refuse_not_granted'),
    Erx::FuzzSeed::Seed.new(name: 'ble-facet-named-fallback',
                            fault: 'a request decoder that raises on another shape',
                            from: 'named(_Request) ->',
                            to: 'named(_Request) when false ->', verdict: 'admit_raised')
  ].freeze

  module_function

  def run(seed:)
    Erx::Generated.ensure(root: ROOT)
    closure = Erx::FuzzWarm.closure(target: TARGET, root: ROOT)
    passes = /^fuzz: \d+ rounds ok, \d+ accepted$/
    output = Erx::FuzzSeed.prove(seeds: SEEDS, sources: closure.sources, passes: passes) do |planted|
      fuzz(closure, planted, seed: seed)
    end
    puts output[/^fuzz: .*$/]
    puts "erx_ble_facet:admit/3 admits exactly the requests the interface does, and #{SEEDS.size} seeded faults each fail their verdict"
  end

  # In a directory of its own, which also takes the crash dump of a failed round.
  def fuzz(closure, planted, seed:)
    Dir.mktmpdir('erx-ble-facet-fuzz') do |work|
      closure.compile(work: work, planted: planted)
      Open3.capture2e('gtimeout', '-k', '10', DEADLINE_SECONDS, ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                      '-run', TARGET, 'run', seed.to_s, '-s', 'init', 'stop', chdir: work, stdin_data: '')
    end
  end
end

if $PROGRAM_NAME == __FILE__
  seed = 1
  OptionParser.new { |flags| flags.on('--seed N', Integer) { |value| seed = value } }.parse!
  ErxBleFacetFuzz.run(seed: seed)
end

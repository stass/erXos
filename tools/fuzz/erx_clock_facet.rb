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

# The fuzz target of the clock facet's request decoder, erx_clock_facet:decode/1, and of
# operation/1, which reads a request through it (test/erlang/erx_clock_facet_fuzz.erl),
# compiled from source with every module it calls (Erx::FuzzWarm.closure) and run alone on
# stock's emulator (ERX_ERL and ERX_ERLC, the oracle's), so it needs no hosted build. It
# runs the sources as they are, then, for each seeded fault, the sources with the fault
# planted at its erx-seed marker, which must fail with the property it breaks: a stratum of
# 0 accepted, the design's seed, would hand the clock service a sample outside the
# interface; a decoder that raises on a short request would end the facet on a grantee's
# malformed call.
module ErxClockFacetFuzz
  ROOT = File.expand_path('../..', __dir__)
  TARGET = 'erx_clock_facet_fuzz'
  STAND_INS = [].freeze
  # Each run is under this deadline, and tools/erx gives the whole runner its own.
  DEADLINE_SECONDS = '120'
  # Each verdict is matched with its opening brace so one is not read inside another.
  SEEDS = [
    Erx::FuzzSeed::Seed.new(name: 'clock-facet-stratum-zero', fault: 'a stratum of 0 accepted',
                            from: 'Stratum >= 1,', to: 'Stratum >= 0,', verdict: '{accepted_out_of_bounds,'),
    Erx::FuzzSeed::Seed.new(name: 'clock-facet-short-raises', fault: 'a decode that raises on a short request',
                            from: 'decode(_Request) ->',
                            to: "decode({_Operation} = Request) ->\n    error({short, Request});\ndecode(_Request) ->",
                            verdict: '{decode_raised,')
  ].freeze

  module_function

  def run(seed:)
    Erx::Generated.ensure(root: ROOT)
    closure = Erx::FuzzWarm.closure(target: TARGET, root: ROOT, stand_ins: STAND_INS)
    output = Erx::FuzzSeed.prove(seeds: SEEDS, sources: closure.sources, passes: /^fuzz: \d+ rounds ok, \d+ accepted$/) do |planted|
      fuzz(closure, planted, seed: seed)
    end
    puts output[/^fuzz: .*$/]
    puts "erx_clock_facet:decode/1 takes exactly the requests the interface does, and #{SEEDS.size} seeded faults each fail their verdict"
  end

  # In a directory of its own, which also takes the crash dump of a failed round.
  def fuzz(closure, planted, seed:)
    Dir.mktmpdir('erx-clock-facet-fuzz') do |work|
      closure.compile(work: work, planted: planted)
      Open3.capture2e('gtimeout', '-k', '10', DEADLINE_SECONDS, ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                      '-run', TARGET, 'run', seed.to_s, '-s', 'init', 'stop', chdir: work, stdin_data: '')
    end
  end
end

if $PROGRAM_NAME == __FILE__
  seed = 1
  OptionParser.new { |flags| flags.on('--seed N', Integer) { |value| seed = value } }.parse!
  ErxClockFacetFuzz.run(seed: seed)
end

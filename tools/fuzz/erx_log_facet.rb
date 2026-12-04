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

# The fuzz target of the log facet's request decoder, erx_log_facet:decode/1
# (test/erlang/erx_log_facet_fuzz.erl), compiled from source with every module it calls
# (Erx::FuzzWarm.closure) and run alone on stock's emulator (ERX_ERL and ERX_ERLC, the
# oracle's), so it needs no hosted build. It runs the sources as they are, then a copy
# planted at each erx-seed marker with its bound removed, the 16-record walk and the
# 4,096-byte text, each of which must fail: a holder could then hand the service a batch
# or a text of any size.
module ErxLogFacetFuzz
  ROOT = File.expand_path('../..', __dir__)
  TARGET = 'erx_log_facet_fuzz'

  DEADLINE_SECONDS = '120'

  # Each verdict is matched with its opening brace where it has one, so one is not read inside another.
  SEEDS = [
    Erx::FuzzSeed::Seed.new(name: 'log-facet-record-walk', fault: 'a write past 16 records',
                            from: 'Count < ?ERX_LOG_WRITE_MAX', to: 'is_integer(Count)', verdict: 'accepted_out_of_bounds'),
    Erx::FuzzSeed::Seed.new(name: 'log-facet-text-bound', fault: 'a text past 4,096 bytes',
                            from: ', byte_size(Text) =< ?ERX_LOG_WRITE_TEXT_MAX', to: '', verdict: 'accepted_out_of_bounds')
  ].freeze

  module_function

  def run(seed:)
    Erx::Generated.ensure(root: ROOT)
    closure = Erx::FuzzWarm.closure(target: TARGET, root: ROOT)
    output = Erx::FuzzSeed.prove(seeds: SEEDS, sources: closure.sources, passes: /^fuzz: \d+ rounds ok, \d+ accepted$/) do |planted|
      fuzz(closure, planted, seed: seed)
    end
    puts output[/^fuzz: .*$/]
    puts 'erx_log_facet:decode/1 takes exactly the writes the interface does, and neither bound removed passes'
  end

  # In a directory of its own, which also takes the crash dump of a failed round.
  def fuzz(closure, planted, seed:)
    Dir.mktmpdir('erx-log-facet-fuzz') do |work|
      closure.compile(work: work, planted: planted)
      Open3.capture2e('gtimeout', '-k', '10', DEADLINE_SECONDS, ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                      '-run', TARGET, 'run', seed.to_s, '-s', 'init', 'stop', chdir: work, stdin_data: '')
    end
  end
end

if $PROGRAM_NAME == __FILE__
  seed = 1
  OptionParser.new { |flags| flags.on('--seed N', Integer) { |value| seed = value } }.parse!
  ErxLogFacetFuzz.run(seed: seed)
end

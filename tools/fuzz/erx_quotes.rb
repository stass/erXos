# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true
# erx-gate: fuzz seeded deadline=600

require 'open3'
require 'optparse'
require 'tmpdir'
require_relative '../lib/erx/fuzz_seed'
require_relative '../lib/erx/fuzz_warm'

# The fuzz target of the dashboard's live quotes (examples/dashboard/README.md,
# "The fuzz target"): erx_quotes_fuzz drives the body reader, over each source of the table
# (erx_quotes_table), the history reader with its join into a series (erx_quotes_core), and the
# answer classifier with untrusted input, compiled from source with every module it calls
# (Erx::FuzzWarm.closure) and run alone on stock's emulator (ERX_ERL and ERX_ERLC, the
# oracle's). It runs the sources as they are, then a copy of erx_quotes_extract without
# the price's upper bound, which must fail: 1.0e300 would then be shown as a price.
module ErxQuotesFuzz
  ROOT = File.expand_path('../..', __dir__)
  TARGET = 'erx_quotes_fuzz'
  SOURCE_GLOBS = %w[examples/dashboard/lib/erx_dashboard/{src,test}/*.erl].freeze
  DEADLINE_SECONDS = '300'
  # A price past the bound is shown (out_of_bounds, or bad_entries for a history's close), or one
  # past a float's range raises in price/1.
  SEEDS = [
    Erx::FuzzSeed::Seed.new(name: 'quotes-price-bound', fault: 'a price past 10^15 shown',
                            from: ', Price < ?MAX_PRICE', to: '',
                            verdict: ['out_of_bounds', 'bad_entries', 'erx_quotes_extract,price,1'])
  ].freeze

  module_function

  def run(seed:)
    closure = Erx::FuzzWarm.closure(target: TARGET, root: ROOT, source_globs: SOURCE_GLOBS)
    passes = /^fuzz: \d+ rounds ok, \d+ bodies accepted, \d+ histories accepted$/
    Erx::FuzzSeed.prove(seeds: SEEDS, sources: closure.sources, passes: passes) do |planted|
      fuzz(closure, planted, seed: seed)
    end
    puts 'the live quotes read every body and answer without raising or making an atom, ' \
         'and a price past 10^15 does not pass'
  end

  # In a directory of its own, which also takes the crash dump of a failed round.
  def fuzz(closure, planted, seed:)
    Dir.mktmpdir('erx-quotes-fuzz') do |work|
      closure.compile(work: work, planted: planted)
      Open3.capture2e('gtimeout', '-k', '10', DEADLINE_SECONDS, ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                      '-run', TARGET, 'run', seed.to_s, '-s', 'init', 'stop', chdir: work, stdin_data: '')
    end
  end
end

if $PROGRAM_NAME == __FILE__
  seed = 1
  OptionParser.new { |flags| flags.on('--seed N', Integer) { |value| seed = value } }.parse!
  ErxQuotesFuzz.run(seed: seed)
end

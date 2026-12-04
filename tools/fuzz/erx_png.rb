# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true
# erx-gate: fuzz seeded deadline=960

require 'open3'
require 'optparse'
require 'tmpdir'
require_relative '../lib/erx/generated'
require_relative '../lib/erx/fuzz_seed'
require_relative '../lib/erx/fuzz_warm'

# The fuzz target of erx_png and erx_inflate, the PNG reader of the Erlang renderer and
# its inflate (docs/design-display.md, "Verification and testing"): arbitrary bytes,
# mutated PNGs and mutated zlib streams through test/erlang/erx_png_fuzz.erl, compiled
# from source with every module it calls (Erx::FuzzWarm.closure) and run alone on stock's
# emulator (ERX_ERL and ERX_ERLC, the oracle's). It runs more rounds than the landing test,
# test/host/erx_png_test.rb, which also plants the seeded faults; this driver plants none.
module ErxPngFuzz
  ROOT = File.expand_path('../..', __dir__)
  TARGET = 'erx_png_fuzz'

  DEADLINE_SECONDS = '900'

  SEEDS = [].freeze

  module_function

  def run(seed:)
    Erx::Generated.ensure(root: ROOT)
    closure = Erx::FuzzWarm.closure(target: TARGET, root: ROOT)
    output = Erx::FuzzSeed.prove(seeds: SEEDS, sources: closure.sources, passes: /^fuzz: \d+ rounds ok$/) do |planted|
      fuzz(closure, planted, seed: seed)
    end
    puts output[/^fuzz: .*$/]
    puts 'erx_png and erx_inflate read arbitrary, mutated and truncated input without a raise'
  end

  # In a directory of its own, which also takes the crash dump of a failed round.
  def fuzz(closure, planted, seed:)
    Dir.mktmpdir('erx-png-fuzz') do |work|
      closure.compile(work: work, planted: planted)
      Open3.capture2e('gtimeout', '-k', '10', DEADLINE_SECONDS, ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                      '-run', TARGET, 'run', seed.to_s, '-s', 'init', 'stop', chdir: work, stdin_data: '')
    end
  end
end

if $PROGRAM_NAME == __FILE__
  seed = 1
  OptionParser.new { |flags| flags.on('--seed N', Integer) { |value| seed = value } }.parse!
  ErxPngFuzz.run(seed: seed)
end

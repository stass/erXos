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

# The fuzz target of the block driver's parse of what a device wrote,
# erx_blk_request:decode/2, and of its request checks, compiled from source with every module
# it calls (Erx::FuzzWarm.closure) and run alone on stock's emulator (ERX_ERL and ERX_ERLC,
# the oracle's), so it needs no hosted build. It runs the sources as they are, then a copy
# planted at its erx-seed marker that accepts a read completion longer than the request,
# which must fail: that shows the reference holds a completion to its exact size.
module ErxBlkRequestFuzz
  ROOT = File.expand_path('../..', __dir__)
  TARGET = 'erx_blk_request_fuzz'

  DEADLINE_SECONDS = '120'

  # Each verdict is matched with its opening brace where it has one, so one is not read inside another.
  SEEDS = [
    Erx::FuzzSeed::Seed.new(name: 'blk-request-exact-completion', fault: 'a read completion longer than the request accepted',
                            from: 'Status:8>>', to: 'Status:8, _/binary>>', verdict: 'disagrees_with_reference')
  ].freeze

  module_function

  def run(seed:)
    Erx::Generated.ensure(root: ROOT)
    closure = Erx::FuzzWarm.closure(target: TARGET, root: ROOT)
    output = Erx::FuzzSeed.prove(seeds: SEEDS, sources: closure.sources, passes: /^fuzz: \d+ rounds ok, \d+ accepted$/) do |planted|
      fuzz(closure, planted, seed: seed)
    end
    puts output[/^fuzz: .*$/]
    puts 'erx_blk_request:decode/2 agrees with its reference, and accepting a long completion does not'
  end

  # In a directory of its own, which also takes the crash dump of a failed round.
  def fuzz(closure, planted, seed:)
    Dir.mktmpdir('erx-blk-request-fuzz') do |work|
      closure.compile(work: work, planted: planted)
      Open3.capture2e('gtimeout', '-k', '10', DEADLINE_SECONDS, ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                      '-run', TARGET, 'run', seed.to_s, '-s', 'init', 'stop', chdir: work, stdin_data: '')
    end
  end
end

if $PROGRAM_NAME == __FILE__
  seed = 1
  OptionParser.new { |flags| flags.on('--seed N', Integer) { |value| seed = value } }.parse!
  ErxBlkRequestFuzz.run(seed: seed)
end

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

# The fuzz target of the NTP codec, erx_ntp_wire:decode/1 with erx_ntp_sample:check/4
# over what it decodes (test/erlang/erx_ntp_wire_fuzz.erl), compiled from source with the
# generated ABI header the checks take their distance bound from, on stock's emulator
# (ERX_ERL and ERX_ERLC). It runs the target, then each seeded fault, which the target
# must catch (docs/design-time.md, "Verification and testing").
# Each seeded fault is planted at its erx-seed marker; the run of the planted copy
# must fail with the verdict the fault breaks.
# Each seeded fault is planted at its erx-seed marker; the run of the planted copy
# must fail with the verdict the fault breaks.
# Each seeded fault is planted at its erx-seed marker; the run of the planted copy
# must fail with the verdict the fault breaks.
# Each seeded fault is planted at its erx-seed marker; the run of the planted copy
# must fail with the verdict the fault breaks.
module ErxNtpWireFuzz
  ROOT = File.expand_path('../..', __dir__)
  TARGET = 'erx_ntp_wire_fuzz'
  DEADLINE_SECONDS = '180'

  SEEDS = [
    Erx::FuzzSeed::Seed.new(name: 'ntp-wire-a-decode-without-its-length-check', fault: 'a decode without its length check',
                            from: 'decode(_) ->', to: 'decode(<<>>) ->',
                            verdict: 'decode_raised'),
    Erx::FuzzSeed::Seed.new(name: 'ntp-wire-checks-without-the-distance-bound', fault: 'checks without the distance bound',
                            from: 'require(Distance < ?ERX_CLOCK_DISTANCE_MAX_NS, distance)', to: 'require(true, distance)',
                            verdict: 'distance_out_of_bounds')
  ].freeze

  module_function

  def run(seed:)
    Erx::Generated.ensure(root: ROOT)
    closure = Erx::FuzzWarm.closure(target: TARGET, root: ROOT)
    output = Erx::FuzzSeed.prove(seeds: SEEDS, sources: closure.sources, passes: /^fuzz: \d+ rounds ok, \d+ accepted$/) do |planted|
      fuzz(closure, planted, seed: seed)
    end
    puts "erx_ntp_wire and erx_ntp_sample keep their bounds on any datagram, and its 2 seeded faults each fail their verdict"
  end

  # In a directory of its own, which also takes the crash dump of a failed round. The
  # seeded copy may leave a variable unused, so nothing here compiles with -Werror.
  def fuzz(closure, planted, seed:)
    Dir.mktmpdir('erx-ntp-wire-fuzz') do |work|
      closure.compile(work: work, planted: planted)
      Open3.capture2e('gtimeout', '-k', '10', DEADLINE_SECONDS, ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                      '-run', TARGET, 'run', seed.to_s, '-s', 'init', 'stop', chdir: work, stdin_data: '')
    end
  end
end

if $PROGRAM_NAME == __FILE__
  options = { seed: 1 }
  OptionParser.new { |flags| flags.on('--seed N', Integer) { |value| options[:seed] = value } }.parse!
  ErxNtpWireFuzz.run(seed: options.fetch(:seed))
end

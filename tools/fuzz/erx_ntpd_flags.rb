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

# The fuzz target of ntpd's start flags reader, erx_ntp_core:servers/1, and the server-list rule
# it applies, erx_ntp_exchange:servers/1, with the host-name rule that one applies,
# erx_host_name:host_name/1 (test/erlang/erx_ntpd_flags_fuzz.erl, docs/design-time.md,
# "Verification and testing"). Compiled from source with every module it calls
# (Erx::FuzzWarm.closure) and run alone on stock's emulator (ERX_ERL and ERX_ERLC, the
# oracle's), so it needs no hosted build. It runs the sources as they are, then, for each seeded
# fault, the sources with the fault planted at its erx-seed marker, which must fail with the
# verdict the fault breaks.
module ErxNtpdFlagsFuzz
  ROOT = File.expand_path('../..', __dir__)
  TARGET = 'erx_ntpd_flags_fuzz'
  DEADLINE_SECONDS = '180'

  # Each verdict is matched with its opening brace where it has one, so one is not read inside another.
  SEEDS = [
    Erx::FuzzSeed::Seed.new(name: 'ntpd-flags-name-bound',
                            fault: 'a host-name rule without the 253-byte bound',
                            from: ', byte_size(Name) =< ?MAX_NAME',
                            to: '', verdict: 'entry_out_of_rule'),
    Erx::FuzzSeed::Seed.new(name: 'ntpd-flags-ninth-entry',
                            fault: 'a reader that accepts a ninth entry',
                            from: 'length(Names) =< ?MAX_SERVERS',
                            to: 'length(Names) =< ?MAX_SERVERS + 1', verdict: 'entry_count')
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
    puts "erx_ntp_core:servers/1 keeps the server-list rule on any flags, and #{SEEDS.size} seeded faults each fail their verdict"
  end

  # In a directory of its own, which also takes the crash dump of a failed round.
  def fuzz(closure, planted, seed:)
    Dir.mktmpdir('erx-ntpd-flags-fuzz') do |work|
      closure.compile(work: work, planted: planted)
      Open3.capture2e('gtimeout', '-k', '10', DEADLINE_SECONDS, ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                      '-run', TARGET, 'run', seed.to_s, '-s', 'init', 'stop', chdir: work, stdin_data: '')
    end
  end
end

if $PROGRAM_NAME == __FILE__
  seed = 1
  OptionParser.new { |flags| flags.on('--seed N', Integer) { |value| seed = value } }.parse!
  ErxNtpdFlagsFuzz.run(seed: seed)
end

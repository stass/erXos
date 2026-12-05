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

# The fuzz target of erx_wpa_conf, the reader of wpa_supplicant.conf
# (test/erlang/erx_wpa_conf_fuzz.erl; docs/design-wifi.md, "Untrusted input",
# fuzz_wpa_conf): mutated files fail with a refusal, never a crash, an accepted file
# reads within the design's limits, and no atom is made. Compiled from source with the
# ABI generator's header, which it writes into build/gen, and run on stock's emulator
# (ERX_ERL and ERX_ERLC, the oracle's). It runs the reader as it is, then with each of
# its bounds dropped in turn, the SSID's 32 bytes and SAE's PMF, which the target must
# find as a reading outside the limits.
# Each seeded fault is planted at its erx-seed marker; the run of the planted copy
# must fail with the verdict the fault breaks.
module ErxWpaConfFuzz
  ROOT = File.expand_path('../..', __dir__)
  TARGET = 'erx_wpa_conf_fuzz'
  DEADLINE_SECONDS = '240'

  SEEDS = [
    Erx::FuzzSeed::Seed.new(name: 'wpa-conf-ssid-32-bytes', fault: "an SSID's bound of 32 bytes dropped",
                            from: 'byte_size(Ssid) =< 32 -> Ssid;', to: 'is_binary(Ssid) -> Ssid;',
                            verdict: '{within_limits,'),
    Erx::FuzzSeed::Seed.new(name: 'wpa-conf-sae-pmf', fault: "SAE's PMF requirement dropped",
                            from: 'key_mgmt := KeyMgmt, ieee80211w := 0}) -> lists:member(sae, KeyMgmt);',
                            to: 'key_mgmt := _, ieee80211w := 0}) -> false;', verdict: '{within_limits,')
  ].freeze

  module_function

  def run(seed:)
    Erx::Generated.ensure(root: ROOT)
    closure = Erx::FuzzWarm.closure(target: TARGET, root: ROOT)
    Erx::FuzzSeed.prove(seeds: SEEDS, sources: closure.sources, passes: /^fuzz: \d+ rounds ok, \d+ accepted$/) do |planted|
      fuzz(closure, planted, seed: seed)
    end
    puts 'erx_wpa_conf refuses every mutated file without a crash or an atom, and each seeded fault fails its verdict'
  end

  # In a directory of its own, which also takes the crash dump of a failed round.
  def fuzz(closure, planted, seed:)
    Dir.mktmpdir('erx-wpa-conf-fuzz') do |work|
      closure.compile(work: work, planted: planted)
      Open3.capture2e('gtimeout', '-k', '10', DEADLINE_SECONDS, ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                      '-run', TARGET, 'run', seed.to_s, '-s', 'init', 'stop', chdir: work, stdin_data: '')
    end
  end
end

if $PROGRAM_NAME == __FILE__
  options = { seed: 1 }
  OptionParser.new { |flags| flags.on('--seed N', Integer) { |value| options[:seed] = value } }.parse!
  ErxWpaConfFuzz.run(seed: options.fetch(:seed))
end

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

# The fuzz target of erx_wpa_holder, the key holder's core, over its requests and the
# development build's keys file (test/erlang/erx_wpa_holder_fuzz.erl; docs/design-wifi.md,
# "Untrusted input", fuzz_wpa_holder). Compiled from source with the ABI generator's
# header and layout codec, which it writes into build/gen, and run on stock's emulator
# (ERX_ERL and ERX_ERLC, the oracle's). It runs the core as it is, then with each seeded
# fault, which the target must find by the property named for it: an entry's SSID
# length trusted, which reads past the SSID's bytes, and `names` carrying the PMK.
# Each seeded fault is planted at its erx-seed marker; the run of the planted copy
# must fail with the verdict the fault breaks.
module ErxWpaHolderFuzz
  ROOT = File.expand_path('../..', __dir__)
  TARGET = 'erx_wpa_holder_fuzz'
  DEADLINE_SECONDS = '240'

  SEEDS = [
    Erx::FuzzSeed::Seed.new(name: 'wpa-holder-ssid-length-trusted', fault: "an entry's SSID length trusted",
                            from: 'require(SsidLength >= 1 andalso SsidLength =< ?ERX_IEEE80211_SSID_MAX, ssid),',
                            to: 'ok,', verdict: '{crash,'),
    Erx::FuzzSeed::Seed.new(name: 'wpa-holder-names-carry-pmk', fault: '`names` carrying the PMK',
                            from: 'psk => Pmk =/= none,', to: 'psk => Pmk,', verdict: '{no_key_in_an_answer,')
  ].freeze

  module_function

  def run(seed:)
    Erx::Generated.ensure(root: ROOT)
    closure = Erx::FuzzWarm.closure(target: TARGET, root: ROOT)
    Erx::FuzzSeed.prove(seeds: SEEDS, sources: closure.sources, passes: /^fuzz: \d+ rounds ok, \d+ accepted$/) do |planted|
      fuzz(closure, planted, seed: seed)
    end
    puts 'erx_wpa_holder keeps every property over mutated requests and keys files, and each seeded fault fails its verdict'
  end

  # In a directory of its own, which also takes the crash dump of a failed round.
  def fuzz(closure, planted, seed:)
    Dir.mktmpdir('erx-wpa-holder-fuzz') do |work|
      closure.compile(work: work, planted: planted)
      Open3.capture2e('gtimeout', '-k', '10', DEADLINE_SECONDS, ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                      '-run', TARGET, 'run', seed.to_s, '-s', 'init', 'stop', chdir: work, stdin_data: '')
    end
  end
end

if $PROGRAM_NAME == __FILE__
  options = { seed: 1 }
  OptionParser.new { |flags| flags.on('--seed N', Integer) { |value| options[:seed] = value } }.parse!
  ErxWpaHolderFuzz.run(seed: options.fetch(:seed))
end

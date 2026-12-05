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

# The fuzz target of the wifi tree's ctl lines, erx_wifi_fs:parse/2
# (test/erlang/erx_wifi_ctl_fuzz.erl; docs/design-wifi.md, "Untrusted input",
# fuzz_wifi_ctl): mutated lines from a writer of ctl are refused or read as a command
# within the line's bounds, never a crash. Compiled from source with every module it
# calls (Erx::FuzzWarm.closure, erx_svc among them, whose ctl_line/2 bounds the line)
# and run on stock's emulator (ERX_ERL and ERX_ERLC, the oracle's). It runs the parser
# as it is, then, for each seeded fault, with the fault planted at its erx-seed marker:
# the line's length by svc_ctl_max, a country's letters by A to Z, an SSID's length by
# ieee80211_ssid_max, or an SSID's bytes by the control bytes and DEL, loosened, which
# the target must find as a violation.
module ErxWifiCtlFuzz
  ROOT = File.expand_path('../..', __dir__)
  TARGET = 'erx_wifi_ctl_fuzz'
  DEADLINE_SECONDS = '240'

  SEEDS = [
    Erx::FuzzSeed::Seed.new(name: 'wifi-ctl-line-length',
                            fault: "the line's length by svc_ctl_max loosened to twice",
                            from: 'when byte_size(Bytes) =< ?ERX_SVC_CTL_MAX ->',
                            to: 'when byte_size(Bytes) =< 2 * ?ERX_SVC_CTL_MAX ->', verdict: '{violation,'),
    Erx::FuzzSeed::Seed.new(name: 'wifi-ctl-country-letters',
                            fault: "a country's letters by A to Z widened to a to z",
                            from: 'A =< $Z, B >= $A, B =< $Z ->',
                                                    to: 'A =< $z, B >= $A, B =< $z ->', verdict: '{violation,'),
    Erx::FuzzSeed::Seed.new(name: 'wifi-ctl-ssid-length',
                            fault: "an SSID's length by ieee80211_ssid_max loosened by two",
                            from: 'when byte_size(Name) =< ?ERX_IEEE80211_SSID_MAX,',
                            to: 'when byte_size(Name) =< ?ERX_IEEE80211_SSID_MAX + 2,', verdict: '{violation,'),
    Erx::FuzzSeed::Seed.new(name: 'wifi-ctl-ssid-controls',
                            fault: "an SSID's bytes by the control bytes and DEL dropped",
                            from: 'Byte < 16#20 orelse Byte =:= 16#7f]', to: 'Byte < 0]', verdict: '{violation,')
  ].freeze

  module_function

  def run(seed:)
    Erx::Generated.ensure(root: ROOT)
    closure = Erx::FuzzWarm.closure(target: TARGET, root: ROOT)
    passes = /^fuzz: \d+ rounds ok, \d+ accepted$/
    output = Erx::FuzzSeed.prove(seeds: SEEDS, sources: closure.sources, passes: passes) do |planted|
      fuzz(closure, planted, seed: seed)
    end
    puts output
    puts "erx_wifi_fs refuses every mutated ctl line or reads it within its bounds, " \
         "and #{SEEDS.size} seeded faults each fail their verdict"
  end

  # In a directory of its own, which also takes the crash dump of a failed round.
  def fuzz(closure, planted, seed:)
    Dir.mktmpdir('erx-wifi-ctl-fuzz') do |work|
      closure.compile(work: work, planted: planted)
      Open3.capture2e('gtimeout', '-k', '10', DEADLINE_SECONDS, ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                      '-run', TARGET, 'run', seed.to_s, '-s', 'init', 'stop', chdir: work, stdin_data: '')
    end
  end
end

if $PROGRAM_NAME == __FILE__
  options = { seed: 1 }
  OptionParser.new { |flags| flags.on('--seed N', Integer) { |value| options[:seed] = value } }.parse!
  ErxWifiCtlFuzz.run(seed: options.fetch(:seed))
end

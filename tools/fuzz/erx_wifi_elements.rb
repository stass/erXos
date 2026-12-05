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

# The fuzz target of erx_wifi_elements, the walker of information elements
# (test/erlang/erx_wifi_elements_fuzz.erl; docs/design-wifi.md, "Untrusted input",
# fuzz_wifi_elements): mutated elements from a hostile access point fail with an
# error, never a crash, and the station's RSN element reads back as built. Compiled
# from source with every module it calls (Erx::FuzzWarm.closure) and run on stock's
# emulator (ERX_ERL and ERX_ERLC, the oracle's). It runs the walker as it is, then,
# for each seeded fault, with the fault planted at its erx-seed marker: the element's
# length by the bytes that remain, or a suite count by the RSN element, dropped, which
# the target must find as a crash, and offered PMF built as required's bit alone,
# which the round trip of the station's RSN element must find.
module ErxWifiElementsFuzz
  ROOT = File.expand_path('../..', __dir__)
  TARGET = 'erx_wifi_elements_fuzz'
  DEADLINE_SECONDS = '240'

  SEEDS = [
    Erx::FuzzSeed::Seed.new(name: 'wifi-elements-length-by-rest',
                            fault: "an element's length by the bytes that remain dropped",
                            from: ' when Length =< byte_size(Rest) ->', to: ' ->', verdict: '{crash,'),
    Erx::FuzzSeed::Seed.new(name: 'wifi-elements-suite-count',
                            fault: "a suite count by the RSN element dropped",
                            from: ' when Count * 4 =< byte_size(Bytes) ->', to: ' ->', verdict: '{crash,'),
    Erx::FuzzSeed::Seed.new(name: 'wifi-elements-pmf-bits-swapped',
                            fault: "offered PMF built as required's bit alone",
                            from: '?ERX_IEEE80211_RSN_CAP_MFPC;', to: '?ERX_IEEE80211_RSN_CAP_MFPR;',
                            verdict: 'station_rsn_reads_back')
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
    puts "erx_wifi_elements refuses every mutated element list without a crash, reads back " \
         "the station's RSN element, and #{SEEDS.size} seeded faults each fail their verdict"
  end

  # In a directory of its own, which also takes the crash dump of a failed round.
  def fuzz(closure, planted, seed:)
    Dir.mktmpdir('erx-wifi-elements-fuzz') do |work|
      closure.compile(work: work, planted: planted)
      Open3.capture2e('gtimeout', '-k', '10', DEADLINE_SECONDS, ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                      '-run', TARGET, 'run', seed.to_s, '-s', 'init', 'stop', chdir: work, stdin_data: '')
    end
  end
end

if $PROGRAM_NAME == __FILE__
  options = { seed: 1 }
  OptionParser.new { |flags| flags.on('--seed N', Integer) { |value| options[:seed] = value } }.parse!
  ErxWifiElementsFuzz.run(seed: options.fetch(:seed))
end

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

# The fuzz target of erx_sae, SAE's exchange (test/erlang/erx_sae_fuzz.erl,
# docs/design-wifi.md, "Untrusted input"): mutated commits, confirms and token requests
# from a hostile access point are dropped, end the exchange or are taken as erx_sae's
# contract says, never a crash. Its seeds are the genuine frames of
# test/erlang/apps/erx_wifi_fake_test/src/erx_sae_peer.erl's access point, made at run time.
# Compiled from source with every module it calls (Erx::FuzzWarm.closure) and run on
# stock's emulator (ERX_ERL and ERX_ERLC, the oracle's). It runs the sources as they are, then, for each seeded fault,
# the sources with the fault planted at its erx-seed marker, which must fail with the
# verdict the fault breaks: a crash for the extension element's length bound by the frame
# dropped, and the broken property for the reflection check removed.
module ErxSaeFuzz
  ROOT = File.expand_path('../..', __dir__)
  TARGET = 'erx_sae_fuzz'
  STAND_INS = [].freeze
  # Each run is under this deadline, and tools/erx gives the whole runner its own.
  DEADLINE_SECONDS = '240'
  # Each verdict is matched with its opening brace so one is not read inside another.
  SEEDS = [
    Erx::FuzzSeed::Seed.new(name: 'sae-extension-bound',
                            fault: "the extension element's length bound by the frame dropped",
                            from: ', byte_size(Rest) >= Length - 1', to: '', verdict: '{crash,'),
    Erx::FuzzSeed::Seed.new(name: 'sae-reflection', fault: 'the reflection check removed',
                            from: 'not reflects(Peer, Own)', to: 'true', verdict: '{commit_not_reflected,')
  ].freeze

  module_function

  def run(seed:)
    Erx::Generated.ensure(root: ROOT)
    closure = Erx::FuzzWarm.closure(target: TARGET, root: ROOT, stand_ins: STAND_INS)
    output = Erx::FuzzSeed.prove(seeds: SEEDS, sources: closure.sources, passes: /^fuzz: \d+ rounds ok, #\{/) do |planted|
      fuzz(closure, planted, seed: seed)
    end
    puts output[/^fuzz: .*$/]
    puts "erx_sae keeps its contract on every mutated frame without a crash, and #{SEEDS.size} seeded faults each fail their verdict"
  end

  # In a directory of its own, which also takes the crash dump of a failed round.
  def fuzz(closure, planted, seed:)
    Dir.mktmpdir('erx-sae-fuzz') do |work|
      closure.compile(work: work, planted: planted)
      Open3.capture2e('gtimeout', '-k', '10', DEADLINE_SECONDS, ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                      '-run', TARGET, 'run', seed.to_s, '-s', 'init', 'stop', chdir: work, stdin_data: '')
    end
  end
end

if $PROGRAM_NAME == __FILE__
  seed = 1
  OptionParser.new { |flags| flags.on('--seed N', Integer) { |value| seed = value } }.parse!
  ErxSaeFuzz.run(seed: seed)
end

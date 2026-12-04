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

# The fuzz target of erx_wpa_key, the EAPOL-Key codec (test/erlang/erx_wpa_key_fuzz.erl,
# docs/design-wifi.md, "Untrusted input"): mutated frames and key data from a hostile
# access point fail with an error, never a crash. Compiled from source with the ABI
# generator's erx_abi_packed and erx_abi_translations, which it writes into build/gen,
# and run on stock's emulator (ERX_ERL and ERX_ERLC, the oracle's). It runs the codec as
# it is, then with the key data length's bound by the EAPOL body dropped, which the
# target must find as a crash.
# Each seeded fault is planted at its erx-seed marker; the run of the planted copy
# must fail with the verdict the fault breaks.
# Each seeded fault is planted at its erx-seed marker; the run of the planted copy
# must fail with the verdict the fault breaks.
# Each seeded fault is planted at its erx-seed marker; the run of the planted copy
# must fail with the verdict the fault breaks.
# Each seeded fault is planted at its erx-seed marker; the run of the planted copy
# must fail with the verdict the fault breaks.
module ErxWpaKeyFuzz
  ROOT = File.expand_path('../..', __dir__)
  TARGET = 'erx_wpa_key_fuzz'
  DEADLINE_SECONDS = '240'

  SEEDS = [
    Erx::FuzzSeed::Seed.new(name: 'wpa-key-the-key-data-length-s-bound-by-the-eapol', fault: "the key data length's bound by the EAPOL body dropped",
                            from: 'require(?ERX_EAPOL_KEY_SIZE + DataLength =< ?EAPOL_HEADER + BodyLength, data_length),', to: '',
                            verdict: '{crash,')
  ].freeze

  module_function

  def run(seed:)
    Erx::Generated.ensure(root: ROOT)
    closure = Erx::FuzzWarm.closure(target: TARGET, root: ROOT)
    output = Erx::FuzzSeed.prove(seeds: SEEDS, sources: closure.sources, passes: /^fuzz: \d+ rounds ok, \d+ accepted$/) do |planted|
      fuzz(closure, planted, seed: seed)
    end
    puts "erx_wpa_key refuses every mutated frame and key data without a crash, and finds the dropped bound, and its seeded fault fails its verdict"
  end

  # In a directory of its own, which also takes the crash dump of a failed round. The
  # seeded copy may leave a variable unused, so nothing here compiles with -Werror.
  def fuzz(closure, planted, seed:)
    Dir.mktmpdir('erx-wpa-key-fuzz') do |work|
      closure.compile(work: work, planted: planted)
      Open3.capture2e('gtimeout', '-k', '10', DEADLINE_SECONDS, ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                      '-run', TARGET, 'run', seed.to_s, '-s', 'init', 'stop', chdir: work, stdin_data: '')
    end
  end
end

if $PROGRAM_NAME == __FILE__
  options = { seed: 1 }
  OptionParser.new { |flags| flags.on('--seed N', Integer) { |value| options[:seed] = value } }.parse!
  ErxWpaKeyFuzz.run(seed: options.fetch(:seed))
end

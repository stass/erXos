# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true
# erx-gate: fuzz seeded deadline=600

require 'open3'
require 'optparse'
require 'tmpdir'
require_relative '../lib/erx/generated'

# The fuzz target of erx_wpa_holder, the key holder's core, over its requests and the
# development build's keys file (test/erlang/erx_wpa_holder_fuzz.erl; docs/design-wifi.md,
# "Untrusted input", fuzz_wpa_holder). Compiled from source with the ABI generator's
# header and layout codec, which it writes into build/gen, and run on stock's emulator
# (ERX_ERL and ERX_ERLC, the oracle's). It runs the core as it is, then with each seeded
# fault, which the target must find by the property named for it: an entry's SSID
# length trusted, which reads past the SSID's bytes, and `names` carrying the PMK.
module ErxWpaHolderFuzz
  ROOT = File.expand_path('../..', __dir__)
  Erx::Generated.ensure(root: ROOT)
  HOLDER = File.join(ROOT, 'erlang/apps/erx_wifi/src/erx_wpa_holder.erl')
  SOURCES = [File.join(ROOT, 'erlang/apps/erx_wifi/src/erx_wpa_arith.erl'),
             File.join(ROOT, 'erlang/apps/erx_wifi/src/erx_wpa_kdf.erl'),
             File.join(Erx::Generated::OUTPUT, 'erlang/apps/erx/src/generated/erx_abi_packed.erl'),
             File.join(Erx::Generated::OUTPUT, 'erlang/apps/erx/src/generated/erx_abi_enums.erl'),
             File.join(Erx::Generated::OUTPUT, 'erlang/apps/erx/src/generated/erx_abi_translations.erl'),
             File.join(ROOT, 'test/erlang/erx_wpa_holder_fuzz.erl')].freeze
  INCLUDE = File.join(Erx::Generated::OUTPUT, 'erlang/apps/erx/include')
  Seed = Data.define(:fault, :anchor, :replacement, :finding)
  SEEDS = [
    Seed.new(fault: "an entry's SSID length trusted",
             anchor: '    require(SsidLength >= 1 andalso SsidLength =< ?ERX_IEEE80211_SSID_MAX, ssid),',
             replacement: '    ok,', finding: '{crash,'),
    Seed.new(fault: '`names` carrying the PMK',
             anchor: '    [#{ssid => Ssid, psk => Pmk =/= none, sae => Sae =/= none,',
             replacement: '    [#{ssid => Ssid, psk => Pmk, sae => Sae =/= none,',
             finding: '{no_key_in_an_answer,')
  ].freeze
  DEADLINE_SECONDS = '240'

  module_function

  def run(seed:)
    source = File.binread(HOLDER)
    output, status = fuzz(source, seed: seed)
    abort(output) unless status.success? && output.match?(/^fuzz: \d+ rounds ok, \d+ accepted$/)
    SEEDS.each do |fault|
      raise "the seed no longer applies: #{fault.fault}" unless source.scan(fault.anchor).size == 1

      output, status = fuzz(source.sub(fault.anchor) { fault.replacement }, seed: seed)
      abort("#{fault.fault} passed:\n#{output}") if status.success? || !output.include?(fault.finding)
    end
    puts 'erx_wpa_holder keeps every property over mutated requests and keys files, and finds each seeded fault'
  end

  # In a directory of its own, which also takes the crash dump of a failed round.
  def fuzz(holder_text, seed:)
    Dir.mktmpdir('erx-wpa-holder-fuzz') do |work|
      holder_path = File.join(work, 'erx_wpa_holder.erl')
      File.binwrite(holder_path, holder_text)
      output, status = Open3.capture2e(ENV.fetch('ERX_ERLC'), '-I', INCLUDE, '-o', work, holder_path, *SOURCES,
                                       stdin_data: '')
      raise output unless status.success?

      Open3.capture2e('gtimeout', '-k', '10', DEADLINE_SECONDS, ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                      '-run', 'erx_wpa_holder_fuzz', 'run', seed.to_s, '-s', 'init', 'stop',
                      chdir: work, stdin_data: '')
    end
  end
end

if $PROGRAM_NAME == __FILE__
  options = { seed: 1 }
  OptionParser.new { |flags| flags.on('--seed N', Integer) { |value| options[:seed] = value } }.parse!
  ErxWpaHolderFuzz.run(seed: options.fetch(:seed))
end

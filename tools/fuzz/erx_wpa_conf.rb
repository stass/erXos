# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true
# erx-gate: fuzz seeded deadline=600

require 'open3'
require 'optparse'
require 'tmpdir'
require_relative '../lib/erx/generated'

# The fuzz target of erx_wpa_conf, the reader of wpa_supplicant.conf
# (test/erlang/erx_wpa_conf_fuzz.erl; docs/design-wifi.md, "Untrusted input",
# fuzz_wpa_conf): mutated files fail with a refusal, never a crash, an accepted file
# reads within the design's limits, and no atom is made. Compiled from source with the
# ABI generator's header, which it writes into build/gen, and run on stock's emulator
# (ERX_ERL and ERX_ERLC, the oracle's). It runs the reader as it is, then with each of
# its bounds dropped in turn, the SSID's 32 bytes and SAE's PMF, which the target must
# find as a reading outside the limits.
module ErxWpaConfFuzz
  ROOT = File.expand_path('../..', __dir__)
  Erx::Generated.ensure(root: ROOT)
  READER = File.join(ROOT, 'erlang/apps/erx_wifi/src/erx_wpa_conf.erl')
  SOURCES = [File.join(ROOT, 'erlang/apps/erx_wifi/src/erx_wifi_choose.erl'),
             File.join(ROOT, 'test/erlang/erx_wpa_conf_fuzz.erl')].freeze
  INCLUDE = File.join(Erx::Generated::OUTPUT, 'erlang/apps/erx/include')
  BOUNDS = { "an SSID's 32 bytes" => 'byte_size(Ssid) =< 32 -> Ssid;',
             "SAE's PMF" => 'unprotected(#{key_mgmt := KeyMgmt, ieee80211w := 0}) -> lists:member(sae, KeyMgmt);' }.freeze
  DROPPED = { "an SSID's 32 bytes" => 'is_binary(Ssid) -> Ssid;',
              "SAE's PMF" => 'unprotected(#{key_mgmt := _, ieee80211w := 0}) -> false;' }.freeze
  DEADLINE_SECONDS = '240'

  module_function

  def run(seed:)
    source = File.binread(READER)
    output, status = fuzz(source, seed: seed)
    abort(output) unless status.success? && output.match?(/^fuzz: \d+ rounds ok, \d+ accepted$/)
    BOUNDS.each do |bound, guard|
      raise "no bound on #{bound} in #{READER}" unless source.scan(guard).size == 1

      output, status = fuzz(source.sub(guard) { DROPPED.fetch(bound) }, seed: seed)
      abort("dropping the bound on #{bound} passed:\n#{output}") if status.success? || !output.include?('{within_limits,')
    end
    puts 'erx_wpa_conf refuses every mutated file without a crash or an atom, and finds each dropped bound'
  end

  # In a directory of its own, which also takes the crash dump of a failed round.
  def fuzz(reader_text, seed:)
    Dir.mktmpdir('erx-wpa-conf-fuzz') do |work|
      reader_path = File.join(work, 'erx_wpa_conf.erl')
      File.binwrite(reader_path, reader_text)
      output, status = Open3.capture2e(ENV.fetch('ERX_ERLC'), '-I', INCLUDE, '-o', work, reader_path, *SOURCES,
                                       stdin_data: '')
      raise output unless status.success?

      Open3.capture2e('gtimeout', '-k', '10', DEADLINE_SECONDS, ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                      '-run', 'erx_wpa_conf_fuzz', 'run', seed.to_s, '-s', 'init', 'stop',
                      chdir: work, stdin_data: '')
    end
  end
end

if $PROGRAM_NAME == __FILE__
  options = { seed: 1 }
  OptionParser.new { |flags| flags.on('--seed N', Integer) { |value| options[:seed] = value } }.parse!
  ErxWpaConfFuzz.run(seed: options.fetch(:seed))
end

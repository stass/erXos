# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true
# erx-gate: fuzz seeded deadline=600

require 'open3'
require 'optparse'
require 'tmpdir'
require_relative '../lib/erx/generated'

# fuzz_bwfm_bss (test/erlang/erx_bwfm_bss_fuzz.erl; docs/design-wifi.md, "Untrusted
# input"): mutated escan results from a hostile firmware or air through erx_bwfm_bss,
# which must refuse them with an error, never a crash, and accept only sound BSSs.
# Compiled from source with the element walker and the generated layout codec, and run
# on stock's emulator (ERX_ERL and ERX_ERLC, the oracle's). It runs the decoder as it
# is, then with each of its bounds dropped in turn, which the target must find as a
# crash.
module ErxBwfmBssFuzz
  ROOT = File.expand_path('../..', __dir__)
  Erx::Generated.ensure(root: ROOT)
  DECODER = File.join(ROOT, 'erlang/apps/erx_wifi/src/erx_bwfm_bss.erl')
  SOURCES = [File.join(ROOT, 'erlang/apps/erx_wifi_client/src/erx_wifi_elements.erl'),
             Erx::Generated.path('erlang/apps/erx/src/generated/erx_abi_layout.erl', root: ROOT),
             File.join(ROOT, 'test/erlang/erx_bwfm_bss_fuzz.erl')].freeze
  INCLUDE = Erx::Generated.path('erlang/apps/erx/include', root: ROOT)
  BOUNDS = { 'buflen by the data' => [', Buflen =< byte_size(Data) ->', ' ->'],
             "a record's length by the fixed part" => ['when Length >= ?ERX_BWFM_BSS_INFO_SIZE, ', 'when '],
             "the elements' range by the record" => [', Offset + Length =< byte_size(Record) ->', ' ->'] }.freeze
  DEADLINE_SECONDS = '240'

  module_function

  def run(seed:)
    source = File.binread(DECODER)
    output, status = fuzz(source, seed: seed)
    abort(output) unless status.success? && output.match?(/^fuzz: \d+ rounds ok, \d+ accepted$/)
    puts output
    BOUNDS.each do |bound, (guard, dropped)|
      raise "no bound on #{bound} in #{DECODER}" unless source.scan(guard).size == 1

      output, status = fuzz(source.sub(guard, dropped), seed: seed)
      abort("dropping the bound on #{bound} passed:\n#{output}") if status.success? || !output.include?('{crash,')
    end
    puts 'erx_bwfm_bss refuses every mutated escan result without a crash, and finds each dropped bound'
  end

  # In a directory of its own, which also takes the crash dump of a failed round.
  def fuzz(decoder_text, seed:)
    Dir.mktmpdir('erx-bwfm-bss-fuzz') do |work|
      decoder_path = File.join(work, 'erx_bwfm_bss.erl')
      File.binwrite(decoder_path, decoder_text)
      output, status = Open3.capture2e(ENV.fetch('ERX_ERLC'), '-I', INCLUDE, '-o', work, decoder_path, *SOURCES,
                                       stdin_data: '')
      raise output unless status.success?

      Open3.capture2e('gtimeout', '-k', '10', DEADLINE_SECONDS, ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                      '-run', 'erx_bwfm_bss_fuzz', 'run', seed.to_s, '-s', 'init', 'stop',
                      chdir: work, stdin_data: '')
    end
  end
end

if $PROGRAM_NAME == __FILE__
  options = { seed: 1 }
  OptionParser.new { |flags| flags.on('--seed N', Integer) { |value| options[:seed] = value } }.parse!
  ErxBwfmBssFuzz.run(seed: options.fetch(:seed))
end

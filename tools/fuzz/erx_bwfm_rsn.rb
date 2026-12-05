# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true
# erx-gate: fuzz seeded deadline=600

require 'open3'
require 'optparse'
require 'tmpdir'
require_relative '../lib/erx/generated'

# The fuzz target of erx_bwfm_rsn's reader of what the association request carried
# (test/erlang/erx_bwfm_rsn_fuzz.erl; docs/design-wifi.md, "Untrusted input",
# fuzz_bwfm_rsn): mutated answers to `assoc_info` and `assoc_req_ies` from the
# firmware fail with an error, never a crash. Compiled from source with the ABI
# generator's header and modules, which it writes into build/gen, and run on stock's
# emulator (ERX_ERL and ERX_ERLC, the oracle's). It runs the reader as it is, then
# with each of its two bounds on the request's length dropped in turn, which the
# target must find: past the bytes answered as a crash, past bwfm_assoc_info_max as
# an accepted length out of bounds.
module ErxBwfmRsnFuzz
  ROOT = File.expand_path('../..', __dir__)
  Erx::Generated.ensure(root: ROOT)
  READER = File.join(ROOT, 'erlang/apps/erx_wifi/src/erx_bwfm_rsn.erl')
  GENERATED = File.join(Erx::Generated::OUTPUT, 'erlang/apps/erx/src/generated')
  SOURCES = [*%w[erx_abi_layout erx_abi_packed erx_abi_enums].map { |name| File.join(GENERATED, "#{name}.erl") },
             File.join(ROOT, 'erlang/apps/erx_wifi_client/src/erx_wifi_elements.erl'),
             File.join(ROOT, 'test/erlang/erx_bwfm_rsn_fuzz.erl')].freeze
  INCLUDE = File.join(Erx::Generated::OUTPUT, 'erlang/apps/erx/include')
  GUARD = 'when ReqLen =< ?ERX_BWFM_ASSOC_INFO_MAX, ReqLen =< byte_size(ReqIes) ->'
  BOUNDS = { 'the bytes answered' => ['when ReqLen =< ?ERX_BWFM_ASSOC_INFO_MAX ->', '{crash,'],
             'bwfm_assoc_info_max' => ['when ReqLen =< byte_size(ReqIes) ->', 'accepted_within_bounds'] }.freeze
  DEADLINE_SECONDS = '240'

  module_function

  def run(seed:)
    source = File.binread(READER)
    raise "no length guard in #{READER}" unless source.scan(GUARD).size == 1

    output, status = fuzz(source, seed: seed)
    abort(output) unless status.success? && output.match?(/^fuzz: \d+ rounds ok, \d+ accepted$/)
    BOUNDS.each do |bound, (guard, finding)|
      output, status = fuzz(source.sub(GUARD, guard), seed: seed)
      abort("dropping the bound by #{bound} passed:\n#{output}") if status.success? || !output.include?(finding)
    end
    puts "erx_bwfm_rsn refuses every mutated association reply without a crash and finds each dropped bound"
  end

  # In a directory of its own, which also takes the crash dump of a failed round.
  def fuzz(reader_text, seed:)
    Dir.mktmpdir('erx-bwfm-rsn-fuzz') do |work|
      reader_path = File.join(work, 'erx_bwfm_rsn.erl')
      File.binwrite(reader_path, reader_text)
      output, status = Open3.capture2e(ENV.fetch('ERX_ERLC'), '-I', INCLUDE, '-o', work, reader_path, *SOURCES,
                                       stdin_data: '')
      raise output unless status.success?

      Open3.capture2e('gtimeout', '-k', '10', DEADLINE_SECONDS, ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                      '-run', 'erx_bwfm_rsn_fuzz', 'run', seed.to_s, '-s', 'init', 'stop',
                      chdir: work, stdin_data: '')
    end
  end
end

if $PROGRAM_NAME == __FILE__
  options = { seed: 1 }
  OptionParser.new { |flags| flags.on('--seed N', Integer) { |value| options[:seed] = value } }.parse!
  ErxBwfmRsnFuzz.run(seed: options.fetch(:seed))
end

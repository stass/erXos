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

# The fuzz target of erx_bwfm_rsn's reader of what the association request carried
# (test/erlang/erx_bwfm_rsn_fuzz.erl; docs/design-wifi.md, "Untrusted input",
# fuzz_bwfm_rsn): mutated answers to `assoc_info` and `assoc_req_ies` from the
# firmware fail with an error, never a crash. Compiled from source with the ABI
# generator's header and modules, which it writes into build/gen, and run on stock's
# emulator (ERX_ERL and ERX_ERLC, the oracle's). It runs the reader as it is, then
# with each of its two bounds on the request's length dropped in turn, which the
# target must find: past the bytes answered as a crash, past bwfm_assoc_info_max as
# an accepted length out of bounds; and with the request's fixed fields read as
# elements, as a length or an element out of bounds.
# Each seeded fault is planted at its erx-seed marker; the run of the planted copy
# must fail with the verdict the fault breaks.
module ErxBwfmRsnFuzz
  ROOT = File.expand_path('../..', __dir__)
  TARGET = 'erx_bwfm_rsn_fuzz'
  DEADLINE_SECONDS = '240'

  SEEDS = [
    Erx::FuzzSeed::Seed.new(name: 'bwfm-rsn-bytes-answered', fault: "the request's length bound by the bytes answered dropped",
                            from: 'Len =< byte_size(ReqIes)', to: 'true', verdict: '{crash,'),
    Erx::FuzzSeed::Seed.new(name: 'bwfm-rsn-assoc-info-max', fault: "the request's length bound by bwfm_assoc_info_max dropped",
                            from: 'Len =< ?ERX_BWFM_ASSOC_INFO_MAX,', to: 'true,', verdict: 'accepted_within_bounds'),
    Erx::FuzzSeed::Seed.new(name: 'bwfm-rsn-fixed-fields', fault: "the request's fixed fields read as elements",
                            from: 'ReqLen - ?ERX_BWFM_ASSOC_REQ_FIXED;', to: 'ReqLen;',
                            verdict: %w[accepted_within_bounds elements_whole_and_inside])
  ].freeze

  module_function

  def run(seed:)
    Erx::Generated.ensure(root: ROOT)
    closure = Erx::FuzzWarm.closure(target: TARGET, root: ROOT)
    Erx::FuzzSeed.prove(seeds: SEEDS, sources: closure.sources, passes: /^fuzz: \d+ rounds ok, \d+ accepted$/) do |planted|
      fuzz(closure, planted, seed: seed)
    end
    puts 'erx_bwfm_rsn refuses every mutated association reply without a crash, and each seeded fault fails its verdict'
  end

  # In a directory of its own, which also takes the crash dump of a failed round.
  def fuzz(closure, planted, seed:)
    Dir.mktmpdir('erx-bwfm-rsn-fuzz') do |work|
      closure.compile(work: work, planted: planted)
      Open3.capture2e('gtimeout', '-k', '10', DEADLINE_SECONDS, ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                      '-run', TARGET, 'run', seed.to_s, '-s', 'init', 'stop', chdir: work, stdin_data: '')
    end
  end
end

if $PROGRAM_NAME == __FILE__
  options = { seed: 1 }
  OptionParser.new { |flags| flags.on('--seed N', Integer) { |value| options[:seed] = value } }.parse!
  ErxBwfmRsnFuzz.run(seed: options.fetch(:seed))
end

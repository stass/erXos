# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true
# erx-gate: fuzz seeded deadline=300

require 'open3'
require 'optparse'
require 'tmpdir'
require_relative '../lib/erx/generated'
require_relative '../lib/erx/fuzz_seed'
require_relative '../lib/erx/fuzz_warm'

# fuzz_bwfm_event (test/erlang/erx_bwfm_event_fuzz.erl): random event-channel frames, their
# data included, through erx_bwfm_event and erx_bwfm_bcdc's data header against a reference
# that reads the fields by their byte offsets, compiled from source and run alone on stock's
# emulator (ERX_ERL and ERX_ERLC, the oracle's), so it needs no hosted build. It runs the
# module as it is, then a copy that takes a data length past the frame and one that reads
# the link bit from the flags' high byte, or one that takes an external-authentication
# request's SSID length past 32, which the target must catch.
# Each seeded fault is planted at its erx-seed marker; the run of the planted copy
# must fail with the verdict the fault breaks.
module ErxBwfmEventFuzz
  ROOT = File.expand_path('../..', __dir__)
  TARGET = 'erx_bwfm_event_fuzz'
  DEADLINE_SECONDS = '240'

  SEEDS = [
    Erx::FuzzSeed::Seed.new(name: 'bwfm-event-a-data-length-past-the-frame-taken', fault: 'a data length past the frame taken',
                            from: 'Length =< byte_size(Rest) orelse throw({drop, event_length}),', to: 'true orelse throw({drop, event_length}),',
                            verdict: 'badarg'),
    Erx::FuzzSeed::Seed.new(name: 'bwfm-event-link-bit', fault: "the link bit read from the flags' high byte",
                            from: 'link => Flags band ?ERX_BWFM_EVENT_FLAG_LINK =/= 0})', to: 'link => Flags band 16#0100 =/= 0})',
                            verdict: '{event,'),
    Erx::FuzzSeed::Seed.new(name: 'bwfm-event-ext-auth-ssid-past-32', fault: 'an SSID length past 32 taken',
                            from: 'Length =< byte_size(Ssid) orelse throw({drop, event_ext_auth_ssid}),',
                            to: 'true orelse throw({drop, event_ext_auth_ssid}),', verdict: 'badarg')
  ].freeze

  module_function

  def run(seed:)
    Erx::Generated.ensure(root: ROOT)
    closure = Erx::FuzzWarm.closure(target: TARGET, root: ROOT)
    output = Erx::FuzzSeed.prove(seeds: SEEDS, sources: closure.sources, passes: /^fuzz: \d+ rounds ok, \d+ targets$/) do |planted|
      fuzz(closure, planted, seed: seed)
    end
    puts output[/^fuzz: .*$/]
    puts "erx_bwfm_event agrees with its reference; a data length past the frame does not, and its seeded fault fails its verdict"
  end

  # In a directory of its own, which also takes the crash dump of a failed round. The
  # seeded copy may leave a variable unused, so nothing here compiles with -Werror.
  def fuzz(closure, planted, seed:)
    Dir.mktmpdir('erx-bwfm-event-fuzz') do |work|
      closure.compile(work: work, planted: planted)
      Open3.capture2e('gtimeout', '-k', '10', DEADLINE_SECONDS, ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                      '-run', TARGET, 'run', seed.to_s, '-s', 'init', 'stop', chdir: work, stdin_data: '')
    end
  end
end

if $PROGRAM_NAME == __FILE__
  options = { seed: 1 }
  OptionParser.new { |flags| flags.on('--seed N', Integer) { |value| options[:seed] = value } }.parse!
  ErxBwfmEventFuzz.run(seed: options.fetch(:seed))
end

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

# The fuzz target of erx_hid_desc, the HID report descriptor's parser
# (test/erlang/erx_hid_desc_fuzz.erl), compiled from source with the cases whose item
# encoders and fixtures it draws on, and run alone on stock's emulator (ERX_ERL and
# ERX_ERLC, the oracle's). It runs the module as it is, then each seeded copy, which must
# fail with its marker: one without the 32-bit bound on an input field, one without the
# bound on an input report's length, and one without the bound on named report ids. Each
# shows the generated descriptors cross that bound and the target sees a layout past it.
# Each seeded fault is planted at its erx-seed marker; the run of the planted copy
# must fail with the verdict the fault breaks.
# Each seeded fault is planted at its erx-seed marker; the run of the planted copy
# must fail with the verdict the fault breaks.
# Each seeded fault is planted at its erx-seed marker; the run of the planted copy
# must fail with the verdict the fault breaks.
# Each seeded fault is planted at its erx-seed marker; the run of the planted copy
# must fail with the verdict the fault breaks.
module ErxHidDescFuzz
  ROOT = File.expand_path('../..', __dir__)
  TARGET = 'erx_hid_desc_fuzz'
  DEADLINE_SECONDS = '300'

  SEEDS = [
    Erx::FuzzSeed::Seed.new(name: 'hid-desc-an-input-field-taken-wider-than-32-bits', fault: 'an input field taken wider than 32 bits',
                            from: 'true when Size > ?ERX_HID_FIELD_BITS_MAX ->', to: 'true when Size < 0 ->',
                            verdict: 'out_of_bounds'),
    Erx::FuzzSeed::Seed.new(name: 'hid-desc-an-input-report-s-length-left-unbounded', fault: "an input report's length left unbounded",
                            from: 'check(Largest + IdByte =< ?ERX_HID_INPUT_REPORT_MAX, report_too_large),', to: 'check(IdByte >= 0, report_too_large),',
                            verdict: 'out_of_bounds'),
    Erx::FuzzSeed::Seed.new(name: 'hid-desc-named-report-ids-left-unbounded', fault: 'named report ids left unbounded',
                            from: 'check(Named orelse length(Ids) + 1 < ?ERX_HID_REPORT_IDS_MAX, too_many_report_ids),', to: 'check(Named orelse is_list(Ids), too_many_report_ids),',
                            verdict: 'out_of_bounds')
  ].freeze

  module_function

  def run(seed:)
    Erx::Generated.ensure(root: ROOT)
    closure = Erx::FuzzWarm.closure(target: TARGET, root: ROOT)
    output = Erx::FuzzSeed.prove(seeds: SEEDS, sources: closure.sources, passes: /^fuzz: \d+ rounds ok, \d+ accepted$/) do |planted|
      fuzz(closure, planted, seed: seed)
    end
    puts "erx_hid_desc keeps every bound under fuzzing, and its 3 seeded faults each fail their verdict"
  end

  # In a directory of its own, which also takes the crash dump of a failed round. The
  # seeded copy may leave a variable unused, so nothing here compiles with -Werror.
  def fuzz(closure, planted, seed:)
    Dir.mktmpdir('erx-hid-desc-fuzz') do |work|
      closure.compile(work: work, planted: planted)
      Open3.capture2e('gtimeout', '-k', '10', DEADLINE_SECONDS, ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                      '-run', TARGET, 'run', seed.to_s, '-s', 'init', 'stop', chdir: work, stdin_data: '')
    end
  end
end

if $PROGRAM_NAME == __FILE__
  options = { seed: 1 }
  OptionParser.new { |flags| flags.on('--seed N', Integer) { |value| options[:seed] = value } }.parse!
  ErxHidDescFuzz.run(seed: options.fetch(:seed))
end

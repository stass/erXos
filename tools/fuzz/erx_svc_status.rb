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
require_relative '../lib/erx/error'

# The fuzz target of erx_svc_status:parse/1, the reader of a service tree's status
# (docs/design-app-trees.md, "A status line", Verification), with
# test/erlang/erx_svc_status_fuzz.erl, compiled from source with erx_text and its
# generated tables and run on stock's emulator (ERX_ERL and ERX_ERLC, the oracle's). It
# runs the parser as it is, then a copy that takes a value without the field escape's
# inverse, which lets a raw 0x1b through and the target must catch.
# Each seeded fault is planted at its erx-seed marker; the run of the planted copy
# must fail with the verdict the fault breaks.
# Each seeded fault is planted at its erx-seed marker; the run of the planted copy
# must fail with the verdict the fault breaks.
# Each seeded fault is planted at its erx-seed marker; the run of the planted copy
# must fail with the verdict the fault breaks.
# Each seeded fault is planted at its erx-seed marker; the run of the planted copy
# must fail with the verdict the fault breaks.
module ErxSvcStatusFuzz
  ROOT = File.expand_path('../..', __dir__)
  TARGET = 'erx_svc_status_fuzz'
  DEADLINE_SECONDS = '300'

  SEEDS = [
    Erx::FuzzSeed::Seed.new(name: 'svc-status-a-value-taken-without-the-field-escape-s', fault: "a value taken without the field escape's inverse",
                            from: 'andalso element(1, erx_text:unescape_field(Escaped)) =:= ok', to: '',
                            verdict: 'unsafe_value')
  ].freeze

  module_function

  def run(seed:)
    Erx::Generated.ensure(root: ROOT)
    closure = Erx::FuzzWarm.closure(target: TARGET, root: ROOT)
    output = Erx::FuzzSeed.prove(seeds: SEEDS, sources: closure.sources, passes: /^fuzz: \d+ inputs ok$/) do |planted|
      fuzz(closure, planted, seed: seed)
    end
    puts "erx_svc_status:parse/1 keeps every property over its inputs, and its seeded fault fails its verdict"
  end

  # In a directory of its own, which also takes the crash dump of a failed round. The
  # seeded copy may leave a variable unused, so nothing here compiles with -Werror.
  def fuzz(closure, planted, seed:)
    Dir.mktmpdir('erx-svc-status-fuzz') do |work|
      closure.compile(work: work, planted: planted)
      Open3.capture2e('gtimeout', '-k', '10', DEADLINE_SECONDS, ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                      '-run', TARGET, 'run', seed.to_s, '-s', 'init', 'stop', chdir: work, stdin_data: '')
    end
  end
end

if $PROGRAM_NAME == __FILE__
  options = { seed: 1 }
  OptionParser.new { |flags| flags.on('--seed N', Integer) { |value| options[:seed] = value } }.parse!
  ErxSvcStatusFuzz.run(seed: options.fetch(:seed))
end

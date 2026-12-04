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

# The fuzz target of the command shell's `date` argument parser,
# erx_cmd_date:parse/1 (test/erlang/erx_cmd_date_fuzz.erl), compiled from
# source with erx_cmd on stock's emulator (ERX_ERL and ERX_ERLC). It runs
# the target, then a copy of erx_cmd_date whose month bound is 13, which the
# target must catch as an accepted operand out of FreeBSD's bounds
# (docs/design-time.md, "Verification and testing").
# Each seeded fault is planted at its erx-seed marker; the run of the planted copy
# must fail with the verdict the fault breaks.
# Each seeded fault is planted at its erx-seed marker; the run of the planted copy
# must fail with the verdict the fault breaks.
# Each seeded fault is planted at its erx-seed marker; the run of the planted copy
# must fail with the verdict the fault breaks.
# Each seeded fault is planted at its erx-seed marker; the run of the planted copy
# must fail with the verdict the fault breaks.
module ErxCmdDateFuzz
  ROOT = File.expand_path('../..', __dir__)
  TARGET = 'erx_cmd_date_fuzz'
  DEADLINE_SECONDS = '120'

  SEEDS = [
    Erx::FuzzSeed::Seed.new(name: 'cmd-date-a-month-of-13-taken', fault: 'a month of 13 taken',
                            from: 'month => 12', to: 'month => 13',
                            verdict: 'out_of_bounds')
  ].freeze

  module_function

  def run(seed:)
    Erx::Generated.ensure(root: ROOT)
    closure = Erx::FuzzWarm.closure(target: TARGET, root: ROOT)
    output = Erx::FuzzSeed.prove(seeds: SEEDS, sources: closure.sources, passes: /^fuzz: \d+ rounds ok, \d+ accepted$/) do |planted|
      fuzz(closure, planted, seed: seed)
    end
    puts "erx_cmd_date parses FreeBSD date operands within their bounds, and a month of 13 does not pass, and its seeded fault fails its verdict"
  end

  # In a directory of its own, which also takes the crash dump of a failed round. The
  # seeded copy may leave a variable unused, so nothing here compiles with -Werror.
  def fuzz(closure, planted, seed:)
    Dir.mktmpdir('erx-cmd-date-fuzz') do |work|
      closure.compile(work: work, planted: planted)
      Open3.capture2e('gtimeout', '-k', '10', DEADLINE_SECONDS, ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                      '-run', TARGET, 'run', seed.to_s, '-s', 'init', 'stop', chdir: work, stdin_data: '')
    end
  end
end

if $PROGRAM_NAME == __FILE__
  options = { seed: 1 }
  OptionParser.new { |flags| flags.on('--seed N', Integer) { |value| options[:seed] = value } }.parse!
  ErxCmdDateFuzz.run(seed: options.fetch(:seed))
end

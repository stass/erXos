#!/usr/bin/env ruby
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

# The fuzz target of grep's pattern translator (test/erlang/erx_grep_re_fuzz.erl over
# erlang/apps/erx_shell/src/erx_grep_re.erl, docs/design-shell.md, "Text commands"),
# compiled from source with every module it calls (Erx::FuzzWarm.closure). It runs the
# translator as it is, then copies planted at an erx-seed marker with a seeded fault, each
# of which must fail it: a bound of 8 KiB, a literal written raw, and an escaped letter
# such as `\d` passed through to `re`.
module ErxGrepReFuzz
  ROOT = File.expand_path('../..', __dir__)
  TARGET = 'erx_grep_re_fuzz'

  DEADLINE_SECONDS = '300'

  # Each verdict is matched with its opening brace where it has one, so one is not read inside another.
  SEEDS = [
    Erx::FuzzSeed::Seed.new(name: 'grep-re-bound', fault: 'a translator whose bound is 8 KiB', from: '4096', to: '8192',
                            verdict: 'over_size_accepted'),
    Erx::FuzzSeed::Seed.new(name: 'grep-re-literal', fault: 'a translator that writes a literal byte raw',
                            from: 'iolist_to_binary(io_lib:format("\\\\x~2.16.0B", [C]))', to: '<<C>>',
                            verdict: %w[compile_failed start_option not_ascii]),
    Erx::FuzzSeed::Seed.new(name: 'grep-re-escaped-letter', fault: 'a translator that passes an escaped letter through',
                            from: 'refuse(<<"trailing backslash (\\\\)">>)', to: '{char, [$\\\\, C], Rest, P}',
                            verdict: %w[raw_escape compile_failed])
  ].freeze

  module_function

  def run(seed:)
    Erx::Generated.ensure(root: ROOT)
    closure = Erx::FuzzWarm.closure(target: TARGET, root: ROOT)
    output = Erx::FuzzSeed.prove(seeds: SEEDS, sources: closure.sources, passes: /^fuzz: \d+ inputs ok$/) do |planted|
      fuzz(closure, planted, seed: seed)
    end
    puts output[/^fuzz: .*$/]
    puts 'erx_grep_re translates or refuses every pattern within its bound into a source re compiles, and none of a translator with twice the bound, one writing literals raw or one passing `\\d` through does'
  end

  # In a directory of its own, which also takes the crash dump of a failed round.
  def fuzz(closure, planted, seed:)
    Dir.mktmpdir('erx-grep-re-fuzz') do |work|
      closure.compile(work: work, planted: planted)
      Open3.capture2e('gtimeout', '-k', '10', DEADLINE_SECONDS, ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                      '-run', TARGET, 'run', seed.to_s, '-s', 'init', 'stop', chdir: work, stdin_data: '')
    end
  end
end

if $PROGRAM_NAME == __FILE__
  seed = 1
  OptionParser.new { |flags| flags.on('--seed N', Integer) { |value| seed = value } }.parse!
  ErxGrepReFuzz.run(seed: seed)
end

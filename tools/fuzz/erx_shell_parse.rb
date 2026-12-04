# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true
# erx-gate: fuzz seeded deadline=1000

require 'open3'
require 'optparse'
require 'tmpdir'
require_relative '../lib/erx/generated'
require_relative '../lib/erx/fuzz_seed'
require_relative '../lib/erx/fuzz_warm'

# The fuzz target of the command shell's tokenizer and parser, erx_shell_lex and
# erx_shell_parse (test/erlang/erx_shell_parse_fuzz.erl), compiled from source with every
# module it calls (Erx::FuzzWarm.closure) and run on stock's emulator (ERX_ERL and ERX_ERLC,
# the oracle's). It runs the modules as they are, then copies of the parser planted at an
# erx-seed marker, each with one fault the target must catch: one that allows one level more
# than 256, which its 257-level nestings catch; one that does not count `$` as a level,
# which its own level walker catches; and five that get the bound on a unit wrong, which its
# units at and over the bound and its long scripts catch: a bound a byte more than 4,096, no
# bound at all, a last line read without counting its newline, a too_long for any unit of a
# buffer over the bound, and a window cut in the middle of a line. That shows the target
# reaches both bounds, checks the level count and checks too_long both ways
# (docs/design-shell.md, "Verification and testing").
module ErxShellParseFuzz
  ROOT = File.expand_path('../..', __dir__)
  TARGET = 'erx_shell_parse_fuzz'

  DEADLINE_SECONDS = '300'

  # Each verdict is matched with its opening brace where it has one, so one is not read inside another.
  SEEDS = [
    Erx::FuzzSeed::Seed.new(name: 'shell-parse-depth', fault: 'a parser allowing 257 levels', from: '256', to: '257',
                            verdict: 'too_deep_accepted'),
    Erx::FuzzSeed::Seed.new(name: 'shell-parse-dollar', fault: 'a parser that does not count `$`', from: 'enter(D, At)', to: 'D',
                            verdict: %w[wrong_levels too_deep_accepted]),
    Erx::FuzzSeed::Seed.new(name: 'shell-parse-unit-bound', fault: 'a parser whose unit bound is 4,097 bytes',
                            from: '?PARSE_HEAP_PER_BYTE)', to: '?PARSE_HEAP_PER_BYTE + 1)',
                            verdict: %w[over_size_accepted wrong_bound]),
    Erx::FuzzSeed::Seed.new(name: 'shell-parse-fits-over', fault: 'a parser that ignores the unit bound',
                            from: '-> false.', to: '-> true.', verdict: 'over_size_accepted'),
    Erx::FuzzSeed::Seed.new(name: 'shell-parse-fits-at-bound', fault: 'a parser that does not count the newline of a last line',
                            from: 'binary:last(Buffer) =:= $\n', to: 'true', verdict: 'over_size_accepted'),
    Erx::FuzzSeed::Seed.new(name: 'shell-parse-cut', fault: 'a parser that is too_long for every unit of a long buffer',
                            from: '{binary_part(Buffer, 0, lines_end(Buffer, ?MAX_COMMAND)), cut}', to: '{<<>>, cut}',
                            verdict: 'too_long_within_bound'),
    Erx::FuzzSeed::Seed.new(name: 'shell-parse-cut', fault: 'a parser that cuts its window in the middle of a line',
                            from: 'lines_end(Buffer, ?MAX_COMMAND)', to: '?MAX_COMMAND',
                            verdict: %w[unit_not_whole_lines unfinished_line_run])
  ].freeze

  module_function

  def run(seed:)
    Erx::Generated.ensure(root: ROOT)
    closure = Erx::FuzzWarm.closure(target: TARGET, root: ROOT)
    output = Erx::FuzzSeed.prove(seeds: SEEDS, sources: closure.sources, passes: /^fuzz: \d+ inputs ok$/) do |planted|
      fuzz(closure, planted, seed: seed)
    end
    puts output[/^fuzz: .*$/]
    puts 'erx_shell_parse parses or diagnoses every input within its bounds, and none of a parser allowing 257 levels, one not counting `$` or any of five that get the bound on a unit wrong does'
  end

  # In a directory of its own, which also takes the crash dump of a failed round.
  def fuzz(closure, planted, seed:)
    Dir.mktmpdir('erx-shell-parse-fuzz') do |work|
      closure.compile(work: work, planted: planted)
      Open3.capture2e('gtimeout', '-k', '10', DEADLINE_SECONDS, ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                      '-run', TARGET, 'run', seed.to_s, '-s', 'init', 'stop', chdir: work, stdin_data: '')
    end
  end
end

if $PROGRAM_NAME == __FILE__
  seed = 1
  OptionParser.new { |flags| flags.on('--seed N', Integer) { |value| seed = value } }.parse!
  ErxShellParseFuzz.run(seed: seed)
end

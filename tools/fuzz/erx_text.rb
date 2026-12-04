# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true
# erx-gate: fuzz seeded deadline=1500 targets=ErxTextFuzz::SEEDS

require 'open3'
require 'optparse'
require 'tmpdir'
require_relative '../lib/erx/generated'
require_relative '../lib/erx/fuzz_seed'
require_relative '../lib/erx/fuzz_warm'

# The fuzz targets of erx_text's line escape and field escape (test/erlang/erx_text_fuzz.erl),
# one per escape, which reach each escape's classes, its handling of invalid UTF-8 and its
# inverse. Compiled from source with every module it calls (Erx::FuzzWarm.closure) and run alone
# on stock's emulator (ERX_ERL and ERX_ERLC, the oracle's), so it needs no hosted build. It runs
# the sources as they are, then, for each seeded fault, the sources with the fault planted at
# its erx-seed marker, which must fail with the verdict the fault breaks.
module ErxTextFuzz
  ROOT = File.expand_path('../..', __dir__)
  TARGET = 'erx_text_fuzz'
  DEADLINE_SECONDS = '150'

  # Each verdict is matched with its opening brace where it has one, so one is not read inside another.
  SEEDS = {
    'line' => [
      Erx::FuzzSeed::Seed.new(name: 'text-line-del',
                              fault: 'a line escape that lets DEL through',
                              from: 'C < 16#7F',
                              to: 'C =< 16#7F', verdict: ['unsafe_output', 'line_differs_from_reference']),
      Erx::FuzzSeed::Seed.new(name: 'text-line-c0-only',
                              fault: 'a line escape of the C0 controls only',
                              from: 'unsafe(Point)',
                              to: 'unsafe(Point) andalso Point < 16#20', verdict: ['unsafe_output', 'line_differs_from_reference']),
      Erx::FuzzSeed::Seed.new(name: 'text-line-raw',
                              fault: 'a line escape that writes an invalid byte raw',
                              from: 'token(B, ByteToken)',
                              to: 'B', verdict: 'output_not_utf8')
    ],
    'field' => [
      Erx::FuzzSeed::Seed.new(name: 'text-field-del',
                              fault: 'a field escape that lets DEL through',
                              from: 'C < 16#7F',
                              to: 'C =< 16#7F', verdict: 'unsafe_output'),
      Erx::FuzzSeed::Seed.new(name: 'text-field-raw',
                              fault: 'a field escape that writes an invalid byte raw',
                              from: 'token(B, Token)',
                              to: 'B', verdict: 'output_not_utf8'),
      Erx::FuzzSeed::Seed.new(name: 'text-field-backslash',
                              fault: 'a field escape that does not double a backslash',
                              from: "<<\"\\\\\\\\\">>",
                              to: "<<\"\\\\\">>", verdict: 'field_round_trip'),
      Erx::FuzzSeed::Seed.new(name: 'text-field-inverse',
                              fault: 'an inverse that accepts text the field escape does not write',
                              from: 'escape_field(Bytes) =:= Text',
                              to: 'is_binary(Text)', verdict: 'field_unescape_not_inverse')
    ]
  }.freeze

  module_function

  def run(target:, seed:)
    Erx::Generated.ensure(root: ROOT)
    closure = Erx::FuzzWarm.closure(target: TARGET, root: ROOT)
    passes = /^fuzz: \d+ inputs ok$/
    output = Erx::FuzzSeed.prove(seeds: SEEDS.fetch(target), sources: closure.sources, passes: passes) do |planted|
      fuzz(closure, planted, target: target, seed: seed)
    end
    puts output[/^fuzz: .*$/]
    puts "erx_text's #{target} escape keeps every property over its inputs, and #{SEEDS.fetch(target).size} seeded faults each fail their verdict"
  end

  # In a directory of its own, which also takes the crash dump of a failed round.
  def fuzz(closure, planted, target:, seed:)
    Dir.mktmpdir('erx-text-fuzz') do |work|
      closure.compile(work: work, planted: planted)
      Open3.capture2e('gtimeout', '-k', '10', DEADLINE_SECONDS, ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                      '-run', TARGET, 'run', target, seed.to_s, '-s', 'init', 'stop', chdir: work, stdin_data: '')
    end
  end
end

if $PROGRAM_NAME == __FILE__
  options = { seed: 1, target: nil }
  OptionParser.new do |flags|
    flags.on('--seed N', Integer) { |value| options[:seed] = value }
    flags.on('--target NAME', ErxTextFuzz::SEEDS.keys) { |value| options[:target] = value }
  end.parse!
  raise OptionParser::MissingArgument, '--target line or field' unless options[:target]

  ErxTextFuzz.run(**options)
end

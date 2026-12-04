# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true
# erx-gate: fuzz seeded deadline=900

require 'open3'
require 'optparse'
require 'tmpdir'
require_relative '../lib/erx/generated'
require_relative '../lib/erx/fuzz_seed'
require_relative '../lib/erx/fuzz_warm'

# The fuzz target of erx_path, the path resolver (test/erlang/erx_path_fuzz.erl): random
# trees, tables and paths resolved against the reference model of FreeBSD's vfs_lookup
# (test/erlang/erx_path_model.erl), with the resolver's properties checked on every walk
# and its untrusted inputs fed raw, compiled from source with every module it calls
# (Erx::FuzzWarm.closure) and run on stock's emulator (ERX_ERL and ERX_ERLC, the oracle's).
# It runs the resolver as it is, then each seeded fault of docs/design-files.md's
# Verification item planted at its erx-seed marker, which the target must fail with the
# failure named for it: that shows the cases reach the code each fault breaks and that the
# comparison and the properties read what they claim to.
module ErxPathFuzz
  ROOT = File.expand_path('../..', __dir__)
  TARGET = 'erx_path_fuzz'
  # erx_path is preloaded in the emulator of the target, not in an application of the tree.
  STAND_INS = %w[otp/erts/preloaded/src/erx_path.erl].freeze

  DEADLINE_SECONDS = '300'

  # Each verdict is matched with its opening brace where it has one, so one is not read inside another.
  SEEDS = [
    Erx::FuzzSeed::Seed.new(name: 'path-run-dotdot', fault: "a resolver that removes a run's name on .. before its walk",
                            from: 'step(Place, Run, Rest, St) ->',
                            to: "step(Place, Run, [<<\"..\">> | Rest], St) ->\n    walk(Place, up(Run), [<<\".\">> | Rest], St);\n" \
                                'step(Place, Run, Rest, St) ->',
                            verdict: 'mismatch'),
    Erx::FuzzSeed::Seed.new(name: 'path-link-dotdot', fault: 'a resolver that takes .. before following the link ahead of it',
                            from: '{link, Joined, Name, After} ->',
                            to: "{link, Joined, Name, []} when hd(Rest) =:= <<\"..\">> ->\n" \
                                "            passed(Point ++ Joined ++ [Name], Rest, St);\n" \
                                '        {link, Joined, Name, After} ->',
                            verdict: 'mismatch'),
    Erx::FuzzSeed::Seed.new(name: 'path-dotdot-to-server', fault: 'a resolver that sends .. to the server',
                            from: 'after_dot(up(Place), Rest, St)', to: 'after_dot(Place ++ [<<"..">>], Rest, St)',
                            verdict: 'walk_names'),
    Erx::FuzzSeed::Seed.new(name: 'path-last-dot',
                            fault: 'a resolver that answers a last . of delete before checking the name before it',
                            from: 'step(Place, [], [Dot | Rest], St) ->',
                            to: "step(_, _, [_], #st{op = Op}) when Op =:= delete; Op =:= rename ->\n    {error, einval};\n" \
                                'step(Place, [], [Dot | Rest], St) ->',
                            verdict: 'mismatch'),
    Erx::FuzzSeed::Seed.new(name: 'path-link-text',
                            fault: "a resolver that follows a link's text that is not UTF-8 or holds a NUL",
                            from: '{ok, Text} when is_binary(Text) ->',
                            to: "{ok, Text} when is_binary(Text) ->\n            Next = St#st{links = St#st.links + 1},\n" \
                                "            case text(Text) of\n" \
                                "                true -> read(Text, Point ++ Joined, Rest, Next);\n" \
                                "                false -> next(start(Text, Point ++ Joined), names(Text) ++ Rest, Next)\n" \
                                "            end;\n        {ok, Text} when Text =:= unchecked ->",
                            verdict: 'raw_text'),
    Erx::FuzzSeed::Seed.new(name: 'path-link-namespace', fault: "a resolver that reads the namespace's term again at a link",
                            from: 'St#st{links = St#st.links + 1}',
                            to: 'St#st{links = St#st.links + 1, table = persistent_term:get(erx_ns, St#st.table)}',
                            verdict: 'mismatch')
  ].freeze

  module_function

  def run(seed:)
    Erx::Generated.ensure(root: ROOT)
    closure = Erx::FuzzWarm.closure(target: TARGET, root: ROOT, stand_ins: STAND_INS)
    output = Erx::FuzzSeed.prove(seeds: SEEDS, sources: closure.sources, passes: /^fuzz: \d+ resolutions ok$/) do |planted|
      fuzz(closure, planted, seed: seed)
    end
    puts output[/^fuzz: .*$/]
    puts "erx_path agrees with FreeBSD's vfs_lookup model and keeps its properties over every case, " \
         "and each of #{SEEDS.size} seeded faults fails"
  end

  # In a directory of its own, which also takes the crash dump of a failed round.
  def fuzz(closure, planted, seed:)
    Dir.mktmpdir('erx-path-fuzz') do |work|
      closure.compile(work: work, planted: planted)
      Open3.capture2e('gtimeout', '-k', '10', DEADLINE_SECONDS, ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                      '-run', TARGET, 'run', seed.to_s, '-s', 'init', 'stop', chdir: work, stdin_data: '')
    end
  end
end

if $PROGRAM_NAME == __FILE__
  seed = 1
  OptionParser.new { |flags| flags.on('--seed N', Integer) { |value| seed = value } }.parse!
  ErxPathFuzz.run(seed: seed)
end

# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true
# erx-gate: fuzz seeded deadline=660

require 'open3'
require 'optparse'
require 'tmpdir'
require_relative '../lib/erx/generated'
require_relative '../lib/erx/fuzz_seed'
require_relative '../lib/erx/fuzz_warm'

# The fuzz target of erx_fs_grant, the pure core of each erx_fs grant: random sequences of
# frames and local messages, decoded by erx_9p_grammar, through the core over
# erx_fs_test_tree, some of whose reads and writes wait at a keeper, with every reply
# checked against the grammar and the core's bounds checked after every step
# (test/erlang/erx_fs_grant_fuzz.erl), for grants of the server's own domain and of
# another. Compiled from source with every module it calls (Erx::FuzzWarm.closure) and run
# on stock's emulator (ERX_ERL and ERX_ERLC, the oracle's). It runs the core as it is, then
# each seeded fault, planted at its erx-seed marker, which a check must catch: a fid pool
# admitting one fid more shows the sequences reach the pool's bound and the check reads it;
# a grant taking any domain's names for another domain's shows they send a third domain's
# names to a grant of another domain, and the reply check reads whose alias each reply goes
# to; a flush kept from the keeper that holds its request shows they flush requests held at
# keepers, and the check follows each such flush.
module ErxFsGrantFuzz
  ROOT = File.expand_path('../..', __dir__)
  TARGET = 'erx_fs_grant_fuzz'
  # Each stand-in replaces the tree's module of its name on the host.
  STAND_INS = %w[test/erlang/stand_in/erx_dist.erl].freeze
  DEADLINE_SECONDS = '300'

  # Each verdict is matched with its opening brace where it has one, so one is not read inside another.
  SEEDS = [
    Erx::FuzzSeed::Seed.new(name: 'fs-grant-fid-pool', fault: 'a pool admitting one fid more',
                            from: '>= Pool', to: '> Pool', verdict: 'check_failed'),
    Erx::FuzzSeed::Seed.new(name: 'fs-grant-owner', fault: "a grant taking any domain's names for another domain's",
                            from: 'erx_dist:owner(Name) =:= Client.',
                            to: 'erx_dist:owner(Name) > 0 andalso is_integer(Client).', verdict: 'check_failed'),
    Erx::FuzzSeed::Seed.new(name: 'fs-grant-flush-keeper', fault: 'a flush kept from the keeper that holds its request',
                            from: '[{flush, Keeper, KeeperAlias} | Effects]', to: 'Effects', verdict: 'check_failed'),
    Erx::FuzzSeed::Seed.new(name: 'fs-grant-alias-only', fault: "a grant that checks only requests' aliases",
                            from: 'is_map_key(Alias, Live) ->',
                            to: 'is_map_key(Alias, Live), element(1, element(2, map_get(Alias, Live))) =:= held ->',
                            verdict: 'check_failed'),
    Erx::FuzzSeed::Seed.new(name: 'fs-grant-second-flush', fault: 'a second flush answered ok at once',
                            from: 'dropped(Grant)', to: 'finish(Alias, Request, ok, Grant)', verdict: 'check_failed'),
    Erx::FuzzSeed::Seed.new(name: 'fs-grant-clunk-waits', fault: "a clunk that runs without flushing its fid's waits",
                            from: '[] ->', to: '_ ->', verdict: 'check_failed')
  ].freeze

  module_function

  def run(seed:)
    Erx::Generated.ensure(root: ROOT)
    closure = Erx::FuzzWarm.closure(target: TARGET, root: ROOT, stand_ins: STAND_INS)
    output = Erx::FuzzSeed.prove(seeds: SEEDS, sources: closure.sources, passes: /^fuzz: \d+ sequences ok$/) do |planted|
      fuzz(closure, planted, seed: seed)
    end
    puts output[/^fuzz: .*$/]
    puts "erx_fs_grant answers every frame as the grammar allows and keeps its bounds, " \
         "and a check catches each seeded fault: #{SEEDS.map(&:fault).join("; ")}"
  end

  # In a directory of its own, which also takes the crash dump of a failed round.
  def fuzz(closure, planted, seed:)
    Dir.mktmpdir('erx-fs-grant-fuzz') do |work|
      closure.compile(work: work, planted: planted)
      Open3.capture2e('gtimeout', '-k', '10', DEADLINE_SECONDS, ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                      '-run', TARGET, 'run', seed.to_s, '-s', 'init', 'stop', chdir: work, stdin_data: '')
    end
  end
end

if $PROGRAM_NAME == __FILE__
  seed = 1
  OptionParser.new { |flags| flags.on('--seed N', Integer) { |value| seed = value } }.parse!
  ErxFsGrantFuzz.run(seed: seed)
end

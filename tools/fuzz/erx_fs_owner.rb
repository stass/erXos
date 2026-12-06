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

# The fuzz target of erx_fs_owner, the pure core of a tree's owner: random sequences of
# records from the owner's own domain and from client domains, valid, mutated, on held or
# out-of-bound entries and naming other domains' grants, and of the shell's events (a
# connection taking only some replies, a keeper's answers and end, a caller's, a domain's
# end, a revoke), through the core over erx_fs_owner_test_tree, with every effect checked
# (test/erlang/erx_fs_owner_fuzz.erl). Compiled from source with every module it calls
# (Erx::FuzzWarm.closure) and run on stock's emulator (ERX_ERL and ERX_ERLC, the
# oracle's). It runs the core as it is, then each seeded fault, planted at its passage,
# which a check must catch: a grant looked up by its number alone shows records naming
# another domain's grant reach the check of whose grant served them; and a
# record on a held entry admitted shows the sequences reuse held entries and the check
# reads which record a reply answers.
module ErxFsOwnerFuzz
  ROOT = File.expand_path('../..', __dir__)
  TARGET = 'erx_fs_owner_fuzz'
  DEADLINE_SECONDS = '300'

  SEEDS = [
    Erx::FuzzSeed::Seed.new(name: 'fs-owner-grant-domain', fault: "a grant looked up by its number alone",
                            from: '#{No := #grant{domain = Domain} = Grant} -> Grant;',
                            to: '#{No := #grant{} = Grant} -> Grant;', verdict: 'check_failed'),
    Erx::FuzzSeed::Seed.new(name: 'fs-owner-held-entry', fault: 'a record on a held entry admitted',
                            from: '#{Key := _} ->', to: '#{Key := _} when false ->',
                            verdict: 'check_failed')
  ].freeze

  module_function

  def run(seed:)
    Erx::Generated.ensure(root: ROOT)
    closure = Erx::FuzzWarm.closure(target: TARGET, root: ROOT)
    output = Erx::FuzzSeed.prove(seeds: SEEDS, sources: closure.sources, passes: /^fuzz: \d+ sequences ok$/) do |planted|
      fuzz(closure, planted, seed: seed)
    end
    puts output[/^fuzz: .*$/]
    puts "erx_fs_owner answers every record only to its domain, in its shapes, and serves no other domain's " \
         "grant, and a check catches each seeded fault: #{SEEDS.map(&:fault).join("; ")}"
  end

  # In a directory of its own, which also takes the crash dump of a failed round.
  def fuzz(closure, planted, seed:)
    Dir.mktmpdir('erx-fs-owner-fuzz') do |work|
      closure.compile(work: work, planted: planted)
      Open3.capture2e('gtimeout', '-k', '10', DEADLINE_SECONDS, ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                      '-run', TARGET, 'run', seed.to_s, '-s', 'init', 'stop', chdir: work, stdin_data: '')
    end
  end
end

if $PROGRAM_NAME == __FILE__
  seed = 1
  OptionParser.new { |flags| flags.on('--seed N', Integer) { |value| seed = value } }.parse!
  ErxFsOwnerFuzz.run(seed: seed)
end

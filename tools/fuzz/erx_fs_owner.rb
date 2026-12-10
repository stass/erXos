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
# out-of-bound entries and naming other domains' grants and opens, and of the shell's events (a
# connection taking only some replies, a keeper's answers and end, a caller's, a domain's
# end, a revoke), through the core over erx_fs_owner_test_tree, with every effect checked
# (test/erlang/erx_fs_owner_fuzz.erl). Compiled from source with every module it calls
# (Erx::FuzzWarm.closure) and run on stock's emulator (ERX_ERL and ERX_ERLC, the
# oracle's). It runs the core as it is, then each seeded fault, planted at its passage,
# which a check must catch, each by the check its verdict names:
# * a grant looked up by its number alone: records naming another domain's grant reach
#   the check of whose grant served them;
# * an open looked up in another domain's opens: the same for open numbers, met on every
#   run by the target's fixed case, a read of an open only another domain was given;
# * a record on a held entry admitted: the sequences reuse held entries and the check
#   reads which record a reply answers;
# * a record's sender taken from any domain: the sequences now and then name another
#   domain's sender, and the check reads that nothing answers such a record;
# * a tree's answer taken unchecked: the sequences reach the keeper of the pipe and the
#   check holds each reply to its record's shapes.
module ErxFsOwnerFuzz
  ROOT = File.expand_path('../..', __dir__)
  TARGET = 'erx_fs_owner_fuzz'
  DEADLINE_SECONDS = '300'
  # erx_dist:owner/1, which the core asks the domain of a record's sender, is a BIF of
  # erXos's runtime; its stand-in reads the creation a pid carries.
  STAND_INS = %w[test/erlang/stand_in/erx_dist.erl].freeze

  SEEDS = [
    Erx::FuzzSeed::Seed.new(name: 'fs-owner-grant-domain', fault: "a grant looked up by its number alone",
                            from: '#{No := #grant{domain = Domain, ended = false} = Grant} -> Grant;',
                            to: '#{No := #grant{ended = false} = Grant} -> Grant;', verdict: '{another_domains_name_served,'),
    Erx::FuzzSeed::Seed.new(name: 'fs-owner-held-entry', fault: 'a record on a held entry admitted',
                            from: '#{Key := _} ->', to: '#{Key := _} when false ->',
                            verdict: '{record_on_a_held_tag_answered,'),
    Erx::FuzzSeed::Seed.new(name: 'fs-owner-reply-unchecked', fault: "a tree's answer taken unchecked",
                            from: 'erx_file_grammar:decode_reply(owner, Record, Reply)', to: '{ok, Reply}',
                            verdict: '{reply_outside_its_shapes,'),
    Erx::FuzzSeed::Seed.new(name: 'fs-owner-open-domain', fault: "an open looked up in another domain's opens",
                            from: 'open_of(N, D)', to: 'open_of(N, domain(1, Owner))',
                            verdict: '{another_domains_name_served,'),
    Erx::FuzzSeed::Seed.new(name: 'fs-owner-work-entry-kept', fault: 'a keeper handed a record on a work entry',
                            from: '{keep, wait, _, _, _} when is_tuple(Tag), element(1, Tag) =:= work ->',
                            to: '{keep, wait, _, _, _} when false ->', verdict: '{keeper_handed_a_work_entry,'),
    Erx::FuzzSeed::Seed.new(name: 'fs-owner-from-domain', fault: "a record's sender taken from any domain",
                            from: 'Domain -> remote_record(', to: '_ when is_integer(Domain) -> remote_record(',
                            verdict: '{reply_to_another_domains_sender,')
  ].freeze

  module_function

  def run(seed:)
    Erx::Generated.ensure(root: ROOT)
    closure = Erx::FuzzWarm.closure(target: TARGET, root: ROOT, stand_ins: STAND_INS)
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

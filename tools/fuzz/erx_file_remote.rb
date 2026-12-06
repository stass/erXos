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

# The fuzz target of erx_file_remote's request function and walk reader: random batches
# of walks, stats and mkdirs through refused/2 against a model
# (test/erlang/erx_file_remote_fuzz.erl), and random server replies to walks through
# walk_reply/2 against a model of how a reply is read, and random messages at each
# request's alias, bare and in other domains' envelopes, through sent/2 against a
# model of which the client takes, the 9P2000.L exchange the EROFS file mount's fids
# still speak; and random owners' replies to file records through checked/2 and
# resumed/2 against a model, with each stopped walk's resumption handed to erx_path.
# Compiled from source with every module it calls (Erx::FuzzWarm.closure) and run on stock's emulator (ERX_ERL and ERX_ERLC, the
# oracle's). It runs the client as it is, then a copy for each of SEEDS, which the
# model must catch: one whose request function lets ".." through, one whose walk
# reader takes a qid after a file as a name walked, one that forgets the kinds of the
# chunks before, one that takes another alias's reply out of an envelope, one that
# takes a record's reply unchecked, and one whose resumption forgets the names of a
# long path's chunks before. That
# shows the inputs reach each check and the model checks them.
module ErxFileRemoteFuzz
  ROOT = File.expand_path('../..', __dir__)
  TARGET = 'erx_file_remote_fuzz'
  SEEDS = [
    Erx::FuzzSeed::Seed.new(name: 'file-remote-dotdot', fault: 'a client sending ".."',
                            from: '; Name =:= <<"..">>', to: '', verdict: 'refused'),
    Erx::FuzzSeed::Seed.new(name: 'file-remote-past-file', fault: 'a reader walking past a file',
                            from: '{_, [_ | _]} -> past_a_file', to: '{Kind, _} -> kinds(Qids, [Kind | Kinds])',
                            verdict: 'walk_reply'),
    Erx::FuzzSeed::Seed.new(name: 'file-remote-chunk-memory', fault: 'a reader forgetting earlier chunks',
                            from: '[directory | _] = Passed, Walks, Replies) -> walk_reply(Walks, Replies, Passed);',
                            to: '[directory | _], Walks, Replies) -> walk_reply(Walks, Replies, []);',
                            verdict: 'walk_reply'),
    Erx::FuzzSeed::Seed.new(name: 'file-remote-envelope-alias',
                            fault: "a client taking another alias's reply out of an envelope",
                            from: '{erx_9p, Alias, Reply}}).', to: '{erx_9p, _, Reply}}).', verdict: 'sent'),
    Erx::FuzzSeed::Seed.new(name: 'file-remote-reply-held', fault: "a record's reply taken unchecked",
                            from: 'erx_file_grammar:decode_reply(Record, Reply)', to: '{ok, Reply}',
                            verdict: '{checked,'),
    Erx::FuzzSeed::Seed.new(name: 'file-remote-resume-skipped',
                            fault: 'a resumption forgetting the names of the chunks before',
                            from: 'directories(Skipped + Count)', to: 'directories(Count)',
                            verdict: '{checked,')
  ].freeze
  DEADLINE_SECONDS = '240'

  module_function

  def run(seed:)
    Erx::Generated.ensure(root: ROOT)
    closure = Erx::FuzzWarm.closure(target: TARGET, root: ROOT)
    passes = /^fuzz: \d+ batches ok\nfuzz: \d+ walk replies ok\nfuzz: \d+ exchanges ok\nfuzz: \d+ record replies ok$/
    Erx::FuzzSeed.prove(seeds: SEEDS, sources: closure.sources, passes: passes) do |planted|
      fuzz(closure, planted, seed: seed)
    end
    puts 'erx_file_remote refuses every request, reads every walk reply, takes every ' \
         "exchange's replies and reads every record's reply as the model does, and no seeded fault does"
  end

  # In a directory of its own, which also takes the crash dump of a failed run.
  def fuzz(closure, planted, seed:)
    Dir.mktmpdir('erx-file-remote-fuzz') do |work|
      closure.compile(work: work, planted: planted)
      Open3.capture2e('gtimeout', '-k', '10', DEADLINE_SECONDS, ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                      '-run', TARGET, 'run', seed.to_s, '-s', 'init', 'stop', chdir: work, stdin_data: '')
    end
  end
end

if $PROGRAM_NAME == __FILE__
  seed = 1
  OptionParser.new { |flags| flags.on('--seed N', Integer) { |value| seed = value } }.parse!
  ErxFileRemoteFuzz.run(seed: seed)
end

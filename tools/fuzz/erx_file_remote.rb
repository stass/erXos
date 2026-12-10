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

# The fuzz target of how erx_file_remote reads a file record's reply: random owners'
# replies to file records through checked/2 and resumed/2 against a model
# (test/erlang/erx_file_remote_fuzz.erl), with each stopped walk's resumption handed to
# erx_path, after passed/2 against its model over every list of up to five kinds.
# Compiled from source with every module it calls (Erx::FuzzWarm.closure) and run on stock's emulator (ERX_ERL and ERX_ERLC, the
# oracle's). It runs the client as it is, then a copy for each of SEEDS, which the
# model must catch: one whose passed/2 lets a followed link pass, one that takes a record's reply unchecked, and one whose resumption
# forgets the names of a long path's chunks before. That
# shows the inputs reach each check and the model checks them.
module ErxFileRemoteFuzz
  ROOT = File.expand_path('../..', __dir__)
  TARGET = 'erx_file_remote_fuzz'
  SEEDS = [
    Erx::FuzzSeed::Seed.new(name: 'file-remote-passed-link', fault: 'a followed link passing',
                            from: 'Kind =/= link', to: 'true', verdict: '{passed,'),
    Erx::FuzzSeed::Seed.new(name: 'file-remote-reply-held', fault: "a record's reply taken unchecked",
                            from: 'erx_file_grammar:decode_reply(owner, Record, Reply)', to: '{ok, Reply}',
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
    passes = /^fuzz: \d+ kind lists ok\nfuzz: \d+ record replies ok$/
    Erx::FuzzSeed.prove(seeds: SEEDS, sources: closure.sources, passes: passes) do |planted|
      fuzz(closure, planted, seed: seed)
    end
    puts "erx_file_remote reads every walk's kinds and every record's reply as the model does, " \
         'and no seeded fault does'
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

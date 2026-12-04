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

# The fuzz target of erx_tty_link, the tty's side of the messages between a session's tty
# and its master, whose messages from another domain are untrusted (docs/design-live.md,
# "Between domains"), and of erx_tty_line_core, the SSH line core whose requests the same
# target feeds (docs/design-ssh.md, "Sessions, ttys and shells"). It is compiled from source
# with every module it calls (Erx::FuzzWarm.closure) and run alone on stock's emulator
# (ERX_ERL and ERX_ERLC, the oracle's), as the sources are and then as copies planted at an
# erx-seed marker that each break one guarantee, each of which must fail with the property
# that guards it: that shows the runs reach the bounds of the messages from the master and
# that the checks catch a break.
module ErxTtyLinkFuzz
  ROOT = File.expand_path('../..', __dir__)
  TARGET = 'erx_tty_link_fuzz'

  DEADLINE_SECONDS = '60'

  # Each verdict is matched with its opening brace where it has one, so one is not read inside another.
  SEEDS = [
    Erx::FuzzSeed::Seed.new(name: 'tty-link-input-bound', fault: 'the 4 KiB input bound removed',
                            from: ', byte_size(Bytes) =< ?MAX_INPUT', to: '', verdict: 'fuzz_failure,input_over_bound'),
    Erx::FuzzSeed::Seed.new(name: 'tty-link-window-size', fault: 'the window size bounds loosened',
                            from: 'Rows >= 1, Rows =< ?ERX_CONSOLE_SIDE_MAX,', to: 'Rows >= 0,', verdict: 'fuzz_failure,size_out_of_range'),
    Erx::FuzzSeed::Seed.new(name: 'tty-link-held-bound', fault: 'the 4 KiB held bound doubled',
                            from: '?MAX_HELD', to: '2 * ?MAX_HELD', verdict: 'fuzz_failure,held_over_bound'),
    Erx::FuzzSeed::Seed.new(name: 'tty-link-numbering', fault: 'the output numbering skipping one',
                            from: 'next = N + 1', to: 'next = N + 2', verdict: 'fuzz_failure,numbering'),
    Erx::FuzzSeed::Seed.new(name: 'tty-link-write-answer', fault: 'the answer to a write held whole dropped',
                            from: '[done(Writer) | Done]', to: 'Done', verdict: 'fuzz_failure,write_unanswered'),
    Erx::FuzzSeed::Seed.new(name: 'tty-link-stopped', fault: 'output held while stopped',
                            from: ' andalso not Stopped', to: '', verdict: 'fuzz_failure,output_while_stopped'),
    Erx::FuzzSeed::Seed.new(name: 'tty-link-flush', fault: 'a flush dropping what is held',
                            from: 'held = <<>>, ', to: '', verdict: 'fuzz_failure,sent_not_written'),
    Erx::FuzzSeed::Seed.new(name: 'tty-link-room', fault: 'room/1 counting the outstanding output',
                            from: 'outstanding_size(Outstanding)', to: 'byte_size(L#link.held)', verdict: 'fuzz_failure,room_wrong'),
    Erx::FuzzSeed::Seed.new(name: 'tty-link-room', fault: 'room/1 naming the outstanding output',
                            from: 'outstanding_size(Outstanding)', to: '0', verdict: 'fuzz_failure,room_wrong'),
    Erx::FuzzSeed::Seed.new(name: 'tty-line-channel-owner', fault: "the channel being the peer's dropped",
                            from: 'Owner(Channel) =:= Peer', to: 'is_function(Owner, 1)', verdict: 'fuzz_failure,foreign_channel'),
    Erx::FuzzSeed::Seed.new(name: 'tty-line-command-nul', fault: 'a command holding no NUL dropped',
                            from: 'binary:match(Command, <<0>>) =:= nomatch;', to: 'true;', verdict: 'fuzz_failure,bad_run'),
    Erx::FuzzSeed::Seed.new(name: 'tty-line-channel-limit', fault: 'ten channels at most loosened',
                            from: 'map_size(Ttys) >=', to: 'map_size(Ttys) >', verdict: 'fuzz_failure,over_limit'),
    Erx::FuzzSeed::Seed.new(name: 'tty-line-zero-side', fault: 'a zero side taken as the default dropped',
                            from: '(0, Default) -> Default;', to: '(0, _Default) -> 0;', verdict: 'fuzz_failure,size_out_of_range')
  ].freeze

  module_function

  def run(seed:)
    Erx::Generated.ensure(root: ROOT)
    closure = Erx::FuzzWarm.closure(target: TARGET, root: ROOT)
    output = Erx::FuzzSeed.prove(seeds: SEEDS, sources: closure.sources, passes: /^fuzz: \d+ rounds ok$/) do |planted|
      fuzz(closure, planted, seed: seed)
    end
    puts output[/^fuzz: .*$/]
    puts "erx_tty_link and erx_tty_line_core keep their guarantees, and copies without #{SEEDS.map(&:fault).join(', ')} do not"
  end

  # In a directory of its own, which also takes the crash dump of a failed round.
  def fuzz(closure, planted, seed:)
    Dir.mktmpdir('erx-tty-link-fuzz') do |work|
      closure.compile(work: work, planted: planted)
      Open3.capture2e('gtimeout', '-k', '10', DEADLINE_SECONDS, ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                      '-run', TARGET, 'run', seed.to_s, '-s', 'init', 'stop', chdir: work, stdin_data: '')
    end
  end
end

if $PROGRAM_NAME == __FILE__
  seed = 1
  OptionParser.new { |flags| flags.on('--seed N', Integer) { |value| seed = value } }.parse!
  ErxTtyLinkFuzz.run(seed: seed)
end

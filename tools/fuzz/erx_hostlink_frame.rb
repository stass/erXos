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

# The fuzz target of the host link's deframer, erx_hostlink_frame and erx_hostlink_stream's
# receiver (test/erlang/erx_hostlink_frame_fuzz.erl), compiled from source with every module
# it calls (Erx::FuzzWarm.closure) and run on stock's emulator (ERX_ERL and ERX_ERLC, the
# oracle's) with test/erlang/host_bytes/erx_bytes.erl standing in for the CRC NIF. Its
# seeds are the shared vectors of test/fixtures/hostlink_frames.txt. It runs the modules as
# they are, then copies planted at an erx-seed marker with one fault each that the target
# must catch: a deframer that keeps a frame a byte longer than 8,300 encoded bytes, which its
# runs at the bound catch; a deframer that takes a frame whatever its CRC, which its flipped
# bytes catch; and a receiver that takes a piece with MORE set of any size, which its cut
# bodies catch (docs/design-live.md, "Verification and testing").
module ErxHostlinkFrameFuzz
  ROOT = File.expand_path('../..', __dir__)
  TARGET = 'erx_hostlink_frame_fuzz'
  # Each stand-in replaces the tree's module of its name on the host.
  STAND_INS = %w[test/erlang/host_bytes/erx_bytes.erl].freeze
  VECTORS = File.join(ROOT, 'test/fixtures/hostlink_frames.txt')
  DEADLINE_SECONDS = '300'

  # Each verdict is matched with its opening brace where it has one, so one is not read inside another.
  SEEDS = [
    Erx::FuzzSeed::Seed.new(name: 'hostlink-frame-bound', fault: 'a deframer with a bound a byte longer',
                            from: '?ERX_HOSTLINK_ENCODED_MAX', to: '(?ERX_HOSTLINK_ENCODED_MAX + 1)',
                            verdict: 'disagrees_with_reference'),
    Erx::FuzzSeed::Seed.new(name: 'hostlink-frame-crc', fault: 'a deframer with no CRC check',
                            from: 'erx_bytes:crc32c(0, Covered)', to: 'Crc', verdict: 'disagrees_with_reference'),
    Erx::FuzzSeed::Seed.new(name: 'hostlink-stream-piece', fault: 'a receiver taking pieces of any size',
                            from: 'byte_size(Piece) =:= ?PIECE_MAX andalso Got + ?PIECE_MAX < Total',
                            to: 'Got + byte_size(Piece) < Total', verdict: 'disagrees_with_reference')
  ].freeze

  module_function

  def run(seed:)
    Erx::Generated.ensure(root: ROOT)
    closure = Erx::FuzzWarm.closure(target: TARGET, root: ROOT, stand_ins: STAND_INS)
    output = Erx::FuzzSeed.prove(seeds: SEEDS, sources: closure.sources, passes: /^fuzz: \d+ rounds ok, \d+ frames taken, \d+ messages$/) do |planted|
      fuzz(closure, planted, seed: seed)
    end
    puts output[/^fuzz: .*$/]
    puts 'the host link deframer and receiver agree with their references, and three faulty copies do not'
  end

  # In a directory of its own, which also takes the crash dump of a failed round.
  def fuzz(closure, planted, seed:)
    Dir.mktmpdir('erx-hostlink-frame-fuzz') do |work|
      closure.compile(work: work, planted: planted)
      Open3.capture2e({ 'ERX_HOSTLINK_VECTORS' => VECTORS }, 'gtimeout', '-k', '10', DEADLINE_SECONDS, ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                      '-run', TARGET, 'run', seed.to_s, '-s', 'init', 'stop', chdir: work, stdin_data: '')
    end
  end
end

if $PROGRAM_NAME == __FILE__
  seed = 1
  OptionParser.new { |flags| flags.on('--seed N', Integer) { |value| seed = value } }.parse!
  ErxHostlinkFrameFuzz.run(seed: seed)
end

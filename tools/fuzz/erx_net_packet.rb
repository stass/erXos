#!/usr/bin/env ruby
# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true
# erx-gate: fuzz seeded deadline=900 targets=ErxNetPacketFuzz::FAULTS

require 'open3'
require 'optparse'
require 'tmpdir'
require_relative '../lib/erx/generated'
require_relative '../lib/erx/fuzz_seed'
require_relative '../lib/erx/fuzz_warm'

# Runs test/erlang/erx_net_packet_fuzz.erl, the fuzz target of a TCP socket process's
# packet framing (docs/design-network-stack.md, "The socket process"), for one target,
# compiled with every module it calls (Erx::FuzzWarm.closure), against the sources as
# they are and against a copy planted at the target's erx-seed marker, which must fail it:
#   decode  erx_net_packet:decode/3, with a line's packet_size dropped;
#   core    erx_gen_tcp_core, which drops the bytes held after each packet it delivers.

module ErxNetPacketFuzz
  ROOT = File.expand_path('../..', __dir__)
  TARGET = 'erx_net_packet_fuzz'
  DEADLINE_SECONDS = '300'
  PASSED = /^fuzz: \d+ inputs ok$/

  # Each target of the fuzz module, with the one seeded fault that its run must fail.
  FAULTS = {
    'decode' => Erx::FuzzSeed::Seed.new(name: 'net-packet-line-framing', fault: 'a line framing without packet_size',
                                        from: '{packet_size, Longest}, ', to: '', verdict: 'decode_differs'),
    'core' => Erx::FuzzSeed::Seed.new(name: 'net-packet-held-after-packet',
                                      fault: 'a core that drops what follows a packet',
                                      from: 'held = [Left || Left =/= []], held_bytes = Bytes - (byte_size(First) - byte_size(Rest)),',
                                      to: 'held = [], held_bytes = 0,', verdict: 'core_')
  }.freeze

  module_function

  def run(target:, seed:)
    fault = FAULTS.fetch(target)
    closure = Erx::FuzzWarm.closure(target: TARGET, root: ROOT)
    Erx::FuzzSeed.prove(seeds: [fault], sources: closure.sources, passes: PASSED) do |planted|
      fuzz(closure, planted, target: target, seed: seed)
    end
    puts "erx_net_packet #{target}: every input passed, and #{fault.fault} failed with #{fault.verdict}"
  end

  # In a directory of its own, which also takes the crash dump of a failed run.
  def fuzz(closure, planted, target:, seed:)
    Dir.mktmpdir('erx-net-packet-fuzz') do |work|
      closure.compile(work: work, planted: planted)
      Open3.capture2e('gtimeout', '-k', '10', DEADLINE_SECONDS, ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                      '-run', TARGET, 'run', target, seed.to_s, '-s', 'init', 'stop', chdir: work, stdin_data: '')
    end
  end
end

if $PROGRAM_NAME == __FILE__
  target = nil
  seed = 1
  OptionParser.new do |flags|
    flags.on('--target NAME', ErxNetPacketFuzz::FAULTS.keys) { |value| target = value }
    flags.on('--seed N', Integer) { |value| seed = value }
  end.parse!
  abort("usage: #{$PROGRAM_NAME} --target #{ErxNetPacketFuzz::FAULTS.keys.join('|')} [--seed N]") unless target
  ErxNetPacketFuzz.run(target: target, seed: seed)
end

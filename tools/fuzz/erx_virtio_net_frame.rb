# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true
# erx-gate: fuzz seeded deadline=300

require 'open3'
require 'optparse'
require 'tmpdir'
require_relative '../lib/erx/generated'
require_relative '../lib/erx/fuzz_seed'
require_relative '../lib/erx/fuzz_warm'

# The fuzz target of the network driver's cut of what a device wrote into a receive buffer,
# erx_virtio_net:frames/2: the device header skipped, then the frame bounded below by an
# Ethernet header and above by the MTU. It compiles the driver from source with every module
# it calls (Erx::FuzzWarm.closure) and runs it alone on stock's emulator (ERX_ERL and
# ERX_ERLC, the oracle's), so it needs no hosted build; the driver's calls into erx_device
# and the stack are never made. It runs the sources as they are, then, for each seeded
# fault, the sources with the fault planted at its erx-seed marker, which must fail with the
# verdict the fault breaks: one bound removed.
module ErxVirtioNetFrameFuzz
  ROOT = File.expand_path('../..', __dir__)
  TARGET = 'erx_virtio_net_frame_fuzz'
  STAND_INS = [].freeze
  # Each run is under this deadline, and tools/erx gives the whole runner its own.
  DEADLINE_SECONDS = '120'
  # Each verdict is matched with its opening brace so one is not read inside another.
  SEEDS = [
    Erx::FuzzSeed::Seed.new(name: 'virtio-net-frame-minimum',
                            fault: 'a frame shorter than an Ethernet header accepted',
                            from: ' when byte_size(Frame) >= ?ETHER_HDR_LEN', to: '',
                            verdict: '{disagrees_with_reference,'),
    Erx::FuzzSeed::Seed.new(name: 'virtio-net-frame-mtu', fault: 'a frame longer than the MTU accepted',
                            from: 'byte_size(Frame) =< Mtu + ?ETHER_HDR_LEN', to: 'is_binary(Frame)',
                            verdict: '{disagrees_with_reference,')
  ].freeze

  module_function

  def run(seed:)
    Erx::Generated.ensure(root: ROOT)
    closure = Erx::FuzzWarm.closure(target: TARGET, root: ROOT, stand_ins: STAND_INS)
    output = Erx::FuzzSeed.prove(seeds: SEEDS, sources: closure.sources, passes: /^fuzz: \d+ rounds ok, \d+ accepted$/) do |planted|
      fuzz(closure, planted, seed: seed)
    end
    puts output[/^fuzz: .*$/]
    puts "erx_virtio_net:frames/2 agrees with its reference, and #{SEEDS.size} seeded faults each fail their verdict"
  end

  # In a directory of its own, which also takes the crash dump of a failed round.
  def fuzz(closure, planted, seed:)
    Dir.mktmpdir('erx-virtio-net-frame-fuzz') do |work|
      closure.compile(work: work, planted: planted)
      Open3.capture2e('gtimeout', '-k', '10', DEADLINE_SECONDS, ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                      '-run', TARGET, 'run', seed.to_s, '-s', 'init', 'stop', chdir: work, stdin_data: '')
    end
  end
end

if $PROGRAM_NAME == __FILE__
  seed = 1
  OptionParser.new { |flags| flags.on('--seed N', Integer) { |value| seed = value } }.parse!
  ErxVirtioNetFrameFuzz.run(seed: seed)
end

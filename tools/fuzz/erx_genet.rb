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

# The fuzz targets of the Raspberry Pi 4 Ethernet driver's parsers of what its devices
# wrote: erx_genet_rx's and erx_genet_core's reading of a receive completion's status
# words and bytes (test/erlang/erx_genet_rx_fuzz.erl), and erx_mdio's and erx_phy_c22's
# decoding of MDIO command words and PHY register words (test/erlang/erx_phy_word_fuzz.erl).
# Each is compiled from source with every module it calls (Erx::FuzzWarm.closure) and run
# alone on stock's emulator (ERX_ERL and ERX_ERLC, the oracle's), so it needs no hosted
# build. Each runs the sources as they are, then, for each of its seeded faults, the
# sources with the fault planted at its erx-seed marker, which must fail with a
# disagreement.
module ErxGenetFuzz
  ROOT = File.expand_path('../..', __dir__)
  DEADLINE_SECONDS = '120'
  VERDICT = 'disagrees_with_reference'

  # For each target (its Erlang module), the faults that one rule broken makes.
  SEEDS = {
    'erx_genet_rx_fuzz' => [
      Erx::FuzzSeed::Seed.new(name: 'genet-rx-too-long',
                              fault: 'a length past the buffer not dropped',
                              from: '?ERX_HW_GENET_RX_DESC_STATUS_BUFLEN_GET(Status) > byte_size(Bytes) -> {drop, too_long};',
                              to: '', verdict: VERDICT),
      Erx::FuzzSeed::Seed.new(name: 'genet-rx-padding',
                              fault: 'the padding kept in the frame',
                              from: 'Bytes, ?PAD,', to: 'Bytes, 0,', verdict: VERDICT),
      Erx::FuzzSeed::Seed.new(name: 'genet-rx-error-bit',
                              fault: 'only the receive-error bit dropping a frame',
                              from: '?STATUS_ERROR_MASK', to: '16#0004', verdict: VERDICT),
      Erx::FuzzSeed::Seed.new(name: 'genet-core-mtu',
                              fault: 'a frame past the MTU passed up',
                              from: '{frame, _Long} -> {[{dropped, too_long} | Drops], Frames};',
                              to: '{frame, Long} -> {Drops, [Long | Frames]};', verdict: VERDICT)
    ],
    'erx_phy_word_fuzz' => [
      Erx::FuzzSeed::Seed.new(name: 'mdio-read-failed',
                              fault: 'a failed read taken as data',
                              from: '?READ_FAILED =/= 0', to: '?READ_FAILED =:= -1', verdict: VERDICT),
      Erx::FuzzSeed::Seed.new(name: 'phy-half-duplex',
                              fault: 'a half-duplex resolution taken as a speed',
                              from: '_ -> none', to: '_ -> 10', verdict: VERDICT)
    ]
  }.freeze

  module_function

  def run(seed:)
    Erx::Generated.ensure(root: ROOT)
    SEEDS.each do |target, seeds|
      closure = Erx::FuzzWarm.closure(target: target, root: ROOT)
      passes = /^fuzz: \d+ rounds ok, \d+ accepted$/
      Erx::FuzzSeed.prove(seeds: seeds, sources: closure.sources, passes: passes) do |planted|
        fuzz(target, closure, planted, seed: seed)
      end
      puts "#{target} agrees with its reference, and #{seeds.size} seeded faults each fail their verdict"
    end
  end

  # In a directory of its own, which also takes the crash dump of a failed round.
  def fuzz(target, closure, planted, seed:)
    Dir.mktmpdir('erx-genet-fuzz') do |work|
      closure.compile(work: work, planted: planted)
      Open3.capture2e('gtimeout', '-k', '10', DEADLINE_SECONDS, ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                      '-run', target, 'run', seed.to_s, '-s', 'init', 'stop', chdir: work, stdin_data: '')
    end
  end
end

if $PROGRAM_NAME == __FILE__
  seed = 1
  OptionParser.new { |flags| flags.on('--seed N', Integer) { |value| seed = value } }.parse!
  ErxGenetFuzz.run(seed: seed)
end

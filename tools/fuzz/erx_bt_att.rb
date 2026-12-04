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

# The fuzz target of what a phone sends on an LE link: L2CAP's reassembly and LE signaling
# (erx_l2cap:reassemble/3, signal/1) and the ATT codec with the server over it
# (erx_att:decode/1, erx_gatt_server:request/3), test/erlang/erx_bt_att_fuzz.erl, compiled
# from source with every module it calls (Erx::FuzzWarm.closure) and run alone on stock's emulator (ERX_ERL and
# ERX_ERLC, the oracle's), so it needs no hosted build. It runs the sources as they are,
# then, for each seeded fault, a copy planted at its erx-seed marker, which must fail with
# the verdict the fault breaks.
module ErxBtAttFuzz
  ROOT = File.expand_path('../..', __dir__)
  TARGET = 'erx_bt_att_fuzz'
  # erx_bytes is a NIF on the target; the host build is its stand-in.
  STAND_INS = %w[test/erlang/host_bytes/erx_bytes.erl].freeze
  # Each run is under this deadline, and tools/erx gives the whole runner 300.
  DEADLINE_SECONDS = '60'

  # Each verdict is matched with its opening brace so one is not read inside another.
  SEEDS = [
    Erx::FuzzSeed::Seed.new(name: 'bt-att-frame-bound', fault: "a frame's channel bound removed",
                            from: 'Bound when Length > Bound', to: 'Bound when false', verdict: '{frame_over_bound,'),
    Erx::FuzzSeed::Seed.new(name: 'bt-att-read-blob-offset', fault: "Read Blob's offset read big-endian",
                            from: 'Offset:16/little>>', to: 'Offset:16/big>>', verdict: '{decoded_wrongly,'),
    Erx::FuzzSeed::Seed.new(name: 'bt-att-read-mtu', fault: "a Read Response not cut to the bearer's MTU",
                            from: '{read, binary:part(Value, 0, min(byte_size(Value), Mtu - 1))}', to: '{read, Value}',
                            verdict: '{response_over_mtu,')
  ].freeze

  module_function

  def run(seed:)
    Erx::Generated.ensure(root: ROOT)
    closure = Erx::FuzzWarm.closure(target: TARGET, root: ROOT, stand_ins: STAND_INS)
    output = Erx::FuzzSeed.prove(seeds: SEEDS, sources: closure.sources, passes: /^fuzz: \d+ rounds ok, /) do |planted|
      fuzz(closure, planted, seed: seed)
    end
    puts output[/^fuzz: .*$/]
    puts "erx_l2cap, erx_att and erx_gatt_server read every PDU a phone sends without a raise or an atom, " \
         "and #{SEEDS.size} seeded faults each fail their verdict"
  end

  # In a directory of its own, which also takes the crash dump of a failed round.
  def fuzz(closure, planted, seed:)
    Dir.mktmpdir('erx-bt-att-fuzz') do |work|
      closure.compile(work: work, planted: planted)
      Open3.capture2e('gtimeout', '-k', '10', DEADLINE_SECONDS, ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                      '-run', TARGET, 'run', seed.to_s, '-s', 'init', 'stop', chdir: work, stdin_data: '')
    end
  end
end

if $PROGRAM_NAME == __FILE__
  seed = 1
  OptionParser.new { |flags| flags.on('--seed N', Integer) { |value| seed = value } }.parse!
  ErxBtAttFuzz.run(seed: seed)
end

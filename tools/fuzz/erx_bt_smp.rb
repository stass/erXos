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

# The fuzz target of the Bluetooth Security Manager channel, erx_smp:decode/1 and the
# responder that takes what it decodes, erx_smp_core:step/2 (test/erlang/erx_bt_smp_fuzz.erl),
# compiled from source with every module it calls (Erx::FuzzWarm.closure) and run alone on
# stock's emulator (ERX_ERL and ERX_ERLC, the oracle's), so it needs no hosted build. It
# runs the sources as they are, then, for each seeded fault, the sources with the fault
# planted at its erx-seed marker, which must fail with the verdict the fault breaks.
module ErxBtSmpFuzz
  ROOT = File.expand_path('../..', __dir__)
  TARGET = 'erx_bt_smp_fuzz'
  STAND_INS = [].freeze
  # Each run is under this deadline, and tools/erx gives the whole runner its own.
  DEADLINE_SECONDS = '60'
  # Each verdict is matched with its opening brace so one is not read inside another.
  SEEDS = [
    Erx::FuzzSeed::Seed.new(name: 'bt-smp-confirm-length',
                            fault: 'a Pairing Confirm taken with octets after its value',
                            from: '<<Value:16/binary>>', to: '<<Value:16/binary, _/binary>>',
                            verdict: '{length_disagrees,'),
    Erx::FuzzSeed::Seed.new(name: 'bt-smp-key-octet-order',
                            fault: "a public key's coordinates kept in the wire's octet order",
                            from: 'reversed(X), reversed(Y)', to: 'X, Y', verdict: '{decoded_wrongly,'),
    Erx::FuzzSeed::Seed.new(name: 'bt-smp-curve-check',
                            fault: 'the curve check removed, so an off-curve key reaches the key agreement',
                            from: 'require(erx_smp_crypto:on_curve(Key), ?ERX_SMP_REASON_DHKEY_CHECK_FAILED, dhkey),',
                            to: '', verdict: '{core_raised,')
  ].freeze

  module_function

  def run(seed:)
    Erx::Generated.ensure(root: ROOT)
    closure = Erx::FuzzWarm.closure(target: TARGET, root: ROOT, stand_ins: STAND_INS)
    output = Erx::FuzzSeed.prove(seeds: SEEDS, sources: closure.sources, passes: /^fuzz: \d+ rounds ok, /) do |planted|
      fuzz(closure, planted, seed: seed)
    end
    puts output[/^fuzz: .*$/]
    puts "erx_smp reads every Security Manager PDU, and erx_smp_core takes it, without a raise or an atom, and #{SEEDS.size} seeded faults each fail their verdict"
  end

  # In a directory of its own, which also takes the crash dump of a failed round.
  def fuzz(closure, planted, seed:)
    Dir.mktmpdir('erx-bt-smp-fuzz') do |work|
      closure.compile(work: work, planted: planted)
      Open3.capture2e('gtimeout', '-k', '10', DEADLINE_SECONDS, ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                      '-run', TARGET, 'run', seed.to_s, '-s', 'init', 'stop', chdir: work, stdin_data: '')
    end
  end
end

if $PROGRAM_NAME == __FILE__
  seed = 1
  OptionParser.new { |flags| flags.on('--seed N', Integer) { |value| seed = value } }.parse!
  ErxBtSmpFuzz.run(seed: seed)
end

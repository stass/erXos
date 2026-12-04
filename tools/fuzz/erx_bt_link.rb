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

# The fuzz target of a Bluetooth link's ACL input, erx_bt_link_core:step/3 over the
# packets a radio peer sends and what the link's other parties send
# (test/erlang/erx_bt_link_fuzz.erl), compiled from source with every module it calls
# (Erx::FuzzWarm.closure) and run alone on stock's emulator (ERX_ERL and ERX_ERLC, the
# oracle's), so it needs no hosted build. It runs the sources as they are, then, for
# each seeded fault, the sources with the fault planted at its erx-seed marker, which
# must fail with the verdict the fault breaks.
module ErxBtLinkFuzz
  ROOT = File.expand_path('../..', __dir__)
  TARGET = 'erx_bt_link_fuzz'
  # erx_bytes is a NIF on the target; the host build is its stand-in.
  STAND_INS = %w[test/erlang/host_bytes/erx_bytes.erl].freeze
  # Each run is under this deadline, and tools/erx gives the whole runner 300.
  DEADLINE_SECONDS = '60'

  # Each verdict is matched with its opening brace so one is not read inside another.
  SEEDS = [
    Erx::FuzzSeed::Seed.new(name: 'bt-link-foreign-channel',
                            fault: 'a frame on a channel the link does not serve not taken',
                            from: 'channel(_Cid,', to: 'channel(16#7FFF,', verdict: '{core_raised,'),
    Erx::FuzzSeed::Seed.new(name: 'bt-link-over-share',
                            fault: "the hand-over past the link's share of the controller's buffers",
                            from: '>= Share ->', to: '>= Share + 1 ->', verdict: '{over_share,'),
    Erx::FuzzSeed::Seed.new(name: 'bt-link-taken', fault: "a controller message's step without its `taken`",
                            from: '[{hci, taken} | Actions]', to: 'Actions', verdict: '{not_taken,'),
    Erx::FuzzSeed::Seed.new(name: 'bt-link-store-unbonded',
                            fault: "a configuration write kept by the store for a link that is not its bond's",
                            from: 'att(erx_gatt_server:reply(Ref, ok, server(Core), Core#core.bearer), Now, Core)',
                            to: '{[{store, {subscriptions, #{_Key => _Kind}}}], Core}',
                            verdict: '{store_write_not_bonded,'),
    Erx::FuzzSeed::Seed.new(name: 'bt-link-bond-id',
                            fault: "a bonded link's security told to the registry without the bond's id",
                            from: '-> Id;', to: '-> none;', verdict: '{bond_not_bonded,')
  ].freeze

  module_function

  def run(seed:)
    Erx::Generated.ensure(root: ROOT)
    closure = Erx::FuzzWarm.closure(target: TARGET, root: ROOT, stand_ins: STAND_INS)
    output, status = fuzz(closure, {}, seed: seed)
    abort(output) unless status.success? && output.match?(/^fuzz: \d+ rounds ok, /)
    SEEDS.each do |planted|
      output, status = fuzz(closure, Erx::FuzzSeed.plant(planted, sources: closure.sources), seed: seed)
      abort("#{planted.fault}: the fuzz run passed:\n#{output}") if status.success? || !planted.caught?(output)
    end
    puts output[/^fuzz: .*$/]
    puts "erx_bt_link_core takes every ACL packet and every other party's message without a raise or an atom, " \
         "and #{SEEDS.size} seeded faults each fail their verdict"
  end

  # In a directory of its own, which also takes the crash dump of a failed round.
  def fuzz(closure, planted, seed:)
    Dir.mktmpdir('erx-bt-link-fuzz') do |work|
      closure.compile(work: work, planted: planted)
      Open3.capture2e('gtimeout', '-k', '10', DEADLINE_SECONDS, ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                      '-run', TARGET, 'run', seed.to_s, '-s', 'init', 'stop', chdir: work, stdin_data: '')
    end
  end
end

if $PROGRAM_NAME == __FILE__
  seed = 1
  OptionParser.new { |flags| flags.on('--seed N', Integer) { |value| seed = value } }.parse!
  ErxBtLinkFuzz.run(seed: seed)
end

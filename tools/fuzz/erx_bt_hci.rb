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

# The fuzz target of the Bluetooth controller's line, erx_h4:split/1, erx_hci:event/2 and
# erx_hci:return/2, and of the patch file, erx_bt_patch:parse/1
# (test/erlang/erx_bt_hci_fuzz.erl). Compiled from source with every module it calls
# (Erx::FuzzWarm.closure) and run alone on stock's emulator (ERX_ERL and ERX_ERLC, the
# oracle's), so it needs no hosted build. It runs the sources as they are, then, for each seeded
# fault, the sources with the fault planted at its erx-seed marker, which must fail with the
# verdict the fault breaks.
module ErxBtHciFuzz
  ROOT = File.expand_path('../..', __dir__)
  TARGET = 'erx_bt_hci_fuzz'
  DEADLINE_SECONDS = '60'

  # Each verdict is matched with its opening brace where it has one, so one is not read inside another.
  SEEDS = [
    Erx::FuzzSeed::Seed.new(name: 'bt-hci-patch-truncated',
                            fault: 'the patch record length not checked against the bytes left',
                            from: 'throw({truncated, Offset})',
                            to: 'lists:reverse(_Records)', verdict: '{patch_accepted_wrongly,'),
    Erx::FuzzSeed::Seed.new(name: 'bt-hci-patch-launch-not-last',
                            fault: 'a Launch RAM before the last record read on as one more record, so the controller restarts mid-patch',
                            from: 'throw({launch_not_last, Offset})',
                            to: 'parse(_Rest, Offset + 3 + Length, [{?ERX_BT_PATCH_LAUNCH_RAM, _Payload} | _Records])', verdict: '{patch_accepted_wrongly,'),
    Erx::FuzzSeed::Seed.new(name: 'bt-hci-acl-bound',
                            fault: 'the ACL bound removed from split/1',
                            from: 'Length > ?ERX_BT_ACL_RX_MAX',
                            to: 'Length > 16#FFFF', verdict: '{acl_over_bound,'),
    Erx::FuzzSeed::Seed.new(name: 'bt-hci-completed-count',
                            fault: 'Number Of Completed Packets read without checking Num_Handles against the pairs',
                            from: 'byte_size(Pairs) =:= Count * 4',
                            to: 'byte_size(Pairs) rem 4 =:= 0', verdict: '{length_disagrees,'),
    Erx::FuzzSeed::Seed.new(name: 'bt-hci-reserved-handle',
                            fault: 'a reserved handle folded onto a live one',
                            from: 'handle(_Word) -> throw(malformed).',
                            to: 'handle(Word) -> Word band 16#EFF.', verdict: '{decoded_wrongly,'),
    Erx::FuzzSeed::Seed.new(name: 'bt-hci-buffer-size-tail',
                            fault: "Read Buffer Size's return taken with bytes after its layout",
                            from: 'Packets:16/little, _SyncPackets:16>>',
                            to: 'Packets:16/little, _SyncPackets:16, _/binary>>', verdict: '{return_length_disagrees,'),
    Erx::FuzzSeed::Seed.new(name: 'bt-hci-ltk-handle',
                            fault: "a Long Term Key reply's return taken with a reserved handle",
                            from: 'try {ok, handle(Word)} catch throw:malformed -> malformed end;',
                            to: '{ok, Word band 16#FFF};', verdict: '{return_handle_disagrees,'),
    Erx::FuzzSeed::Seed.new(name: 'bt-hci-failed-connection',
                            fault: "a failed LE Connection Complete's handle and address type checked before its Status",
                            from: '<<Status, _/binary>>) when Status =/= ?ERX_HCI_STATUS_SUCCESS ->',
                            to: '<<Status, Handle:16/little, _Role, PeerType, _/binary>>) when Status =/= ?ERX_HCI_STATUS_SUCCESS -> _ = {handle(Handle), peer_type(PeerType)},', verdict: '{failed_connection_malformed,'),
    Erx::FuzzSeed::Seed.new(name: 'bt-hci-peer-type',
                            fault: "LE Connection Complete's Peer_Address_Type passed through as its octet",
                            from: 'peer_type(PeerType)',
                            to: 'PeerType', verdict: '{reserved_peer_type,')
  ].freeze

  module_function

  def run(seed:)
    Erx::Generated.ensure(root: ROOT)
    closure = Erx::FuzzWarm.closure(target: TARGET, root: ROOT)
    passes = /^fuzz: \d+ rounds ok, /
    output = Erx::FuzzSeed.prove(seeds: SEEDS, sources: closure.sources, passes: passes) do |planted|
      fuzz(closure, planted, seed: seed)
    end
    puts output[/^fuzz: .*$/]
    puts "erx_h4 and erx_hci read every controller input, and erx_bt_patch every patch file, without a raise or an atom, and #{SEEDS.size} seeded faults each fail their verdict"
  end

  # In a directory of its own, which also takes the crash dump of a failed round.
  def fuzz(closure, planted, seed:)
    Dir.mktmpdir('erx-bt-hci-fuzz') do |work|
      closure.compile(work: work, planted: planted)
      Open3.capture2e('gtimeout', '-k', '10', DEADLINE_SECONDS, ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                      '-run', TARGET, 'run', seed.to_s, '-s', 'init', 'stop', chdir: work, stdin_data: '')
    end
  end
end

if $PROGRAM_NAME == __FILE__
  seed = 1
  OptionParser.new { |flags| flags.on('--seed N', Integer) { |value| seed = value } }.parse!
  ErxBtHciFuzz.run(seed: seed)
end

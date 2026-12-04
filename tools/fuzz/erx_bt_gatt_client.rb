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

# The fuzz target of the `ble` facet's client, erx_gatt:event/2 and answer/2
# (test/erlang/erx_bt_gatt_client_fuzz.erl), compiled from source with erx_bt_pair, whose
# is_bond_id/1 judges a connected event's bond, and run alone on stock's emulator
# (ERX_ERL and ERX_ERLC, the oracle's), so it needs no hosted build. It runs the sources
# as they are, then, for each seeded fault, a copy of erx_gatt with the fault in place,
# which must fail with the verdict the fault breaks.
# Each seeded fault is planted at its erx-seed marker; the run of the planted copy
# must fail with the verdict the fault breaks.
# Each seeded fault is planted at its erx-seed marker; the run of the planted copy
# must fail with the verdict the fault breaks.
# Each seeded fault is planted at its erx-seed marker; the run of the planted copy
# must fail with the verdict the fault breaks.
# Each seeded fault is planted at its erx-seed marker; the run of the planted copy
# must fail with the verdict the fault breaks.
module ErxBtGattClientFuzz
  ROOT = File.expand_path('../..', __dir__)
  TARGET = 'erx_bt_gatt_client_fuzz'
  DEADLINE_SECONDS = '60'

  SEEDS = [
    Erx::FuzzSeed::Seed.new(name: 'bt-gatt-client-an-event-taken-from-any-domain-s-envelope', fault: "an event taken from any domain's envelope, not only the facet owner's",
                            from: 'event(Origin, {erx_origin, Origin, Event}) ->', to: 'event(_Origin, {erx_origin, _, Event}) ->',
                            verdict: '{event_misjudged,'),
    Erx::FuzzSeed::Seed.new(name: 'bt-gatt-client-a-connected-event-s-bond-taken-unread', fault: "a connected event's bond taken unread",
                            from: '(Bond =:= none orelse erx_bt_pair:is_bond_id(Bond))', to: 'true',
                            verdict: '{event_misjudged,'),
    Erx::FuzzSeed::Seed.new(name: 'bt-gatt-client-a-characteristic-s-maximum-unbounded-in-an', fault: "a characteristic's maximum unbounded in an attach's answer",
                            from: 'is_integer(Max) andalso Max >= 0 andalso Max =< 512', to: 'is_integer(Max)',
                            verdict: '{answer_misjudged,'),
    Erx::FuzzSeed::Seed.new(name: 'bt-gatt-client-an-attach-s-table-judged-by-one', fault: "an attach's table judged by one characteristic, not all",
                            from: 'case lists:all(fun is_characteristic/1, maps:to_list(Table)) of', to: 'case lists:any(fun is_characteristic/1, maps:to_list(Table)) orelse Table =:= #{} of',
                            verdict: '{answer_misjudged,')
  ].freeze

  module_function

  def run(seed:)
    Erx::Generated.ensure(root: ROOT)
    closure = Erx::FuzzWarm.closure(target: TARGET, root: ROOT)
    output = Erx::FuzzSeed.prove(seeds: SEEDS, sources: closure.sources, passes: /^fuzz: \d+ rounds ok, /) do |planted|
      fuzz(closure, planted, seed: seed)
    end
    puts output[/^fuzz: .*$/]
    puts "erx_gatt reads every event and facet answer without a raise or an atom, and its 4 seeded faults each fail their verdict"
  end

  # In a directory of its own, which also takes the crash dump of a failed round. The
  # seeded copy may leave a variable unused, so nothing here compiles with -Werror.
  def fuzz(closure, planted, seed:)
    Dir.mktmpdir('erx-bt-gatt-client-fuzz') do |work|
      closure.compile(work: work, planted: planted)
      Open3.capture2e('gtimeout', '-k', '10', DEADLINE_SECONDS, ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                      '-run', TARGET, 'run', seed.to_s, '-s', 'init', 'stop', chdir: work, stdin_data: '')
    end
  end
end

if $PROGRAM_NAME == __FILE__
  options = { seed: 1 }
  OptionParser.new { |flags| flags.on('--seed N', Integer) { |value| options[:seed] = value } }.parse!
  ErxBtGattClientFuzz.run(seed: options.fetch(:seed))
end

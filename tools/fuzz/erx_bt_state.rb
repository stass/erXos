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

# The fuzz target of the Bluetooth domain's stored state, erx_bt_state:decode/1, and of the
# development store's file names, erx_bt_state_file:generation/1
# (test/erlang/erx_bt_state_fuzz.erl), compiled from source and run alone on stock's
# emulator (ERX_ERL and ERX_ERLC, the oracle's), so it needs no hosted build. It runs
# the sources as they are, then, for each seeded fault, a copy of the module with the
# fault in place, which must fail with the verdict the fault breaks.
# Each seeded fault is planted at its erx-seed marker; the run of the planted copy
# must fail with the verdict the fault breaks.
# Each seeded fault is planted at its erx-seed marker; the run of the planted copy
# must fail with the verdict the fault breaks.
# Each seeded fault is planted at its erx-seed marker; the run of the planted copy
# must fail with the verdict the fault breaks.
# Each seeded fault is planted at its erx-seed marker; the run of the planted copy
# must fail with the verdict the fault breaks.
module ErxBtStateFuzz
  ROOT = File.expand_path('../..', __dir__)
  TARGET = 'erx_bt_state_fuzz'
  DEADLINE_SECONDS = '60'

  SEEDS = [
    Erx::FuzzSeed::Seed.new(name: 'bt-state-the-bond-count-read-without-its-bound', fault: 'the bond count read without its bound',
                            from: 'Count =< ?ERX_BT_BONDS_MAX orelse refuse({too_many_bonds, Count}),', to: '',
                            verdict: '{reencode_refused,'),
    Erx::FuzzSeed::Seed.new(name: 'bt-state-octets-after-the-last-bond-taken', fault: 'octets after the last bond taken',
                            from: 'Left =:= trailing andalso Rest =/= <<>> andalso refuse(trailing),', to: '',
                            verdict: '{reencoded_wrongly,'),
    Erx::FuzzSeed::Seed.new(name: 'bt-state-a-file-name-with-a-leading-zero-read-as-a', fault: 'a file name with a leading zero read as a generation',
                            from: '{[First | _] = Digits, Suffix} when First =/= $0, length(Digits) =< 18 ->', to: '{[_ | _] = Digits, Suffix} when length(Digits) =< 18 ->',
                            verdict: '{renamed,'),
    Erx::FuzzSeed::Seed.new(name: 'bt-state-the-decoder-s-check-for-a-shared-id-dropped', fault: "the decoder's check for a shared id dropped",
                            from: 'distinct([Id || #{id := Id} <- Bonds]) orelse refuse(duplicate_id),', to: '',
                            verdict: '{reencode_refused,duplicate_id,')
  ].freeze

  module_function

  def run(seed:)
    Erx::Generated.ensure(root: ROOT)
    closure = Erx::FuzzWarm.closure(target: TARGET, root: ROOT)
    output = Erx::FuzzSeed.prove(seeds: SEEDS, sources: closure.sources, passes: /^fuzz: \d+ rounds ok, /) do |planted|
      fuzz(closure, planted, seed: seed)
    end
    puts output[/^fuzz: .*$/]
    puts "erx_bt_state reads every stored state and erx_bt_state_file every name without a raise or an atom, and its 4 seeded faults each fail their verdict"
  end

  # In a directory of its own, which also takes the crash dump of a failed round. The
  # seeded copy may leave a variable unused, so nothing here compiles with -Werror.
  def fuzz(closure, planted, seed:)
    Dir.mktmpdir('erx-bt-state-fuzz') do |work|
      closure.compile(work: work, planted: planted)
      Open3.capture2e('gtimeout', '-k', '10', DEADLINE_SECONDS, ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                      '-run', TARGET, 'run', seed.to_s, '-s', 'init', 'stop', chdir: work, stdin_data: '')
    end
  end
end

if $PROGRAM_NAME == __FILE__
  options = { seed: 1 }
  OptionParser.new { |flags| flags.on('--seed N', Integer) { |value| options[:seed] = value } }.parse!
  ErxBtStateFuzz.run(seed: options.fetch(:seed))
end

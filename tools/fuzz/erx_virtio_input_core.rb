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

# The fuzz target of the virtio-input driver's pure core over what the device wrote,
# erx_virtio_input_core's event/1, absinfo/1, new/1 and its update fold, fold/2,
# compiled from source with every module it calls (Erx::FuzzWarm.closure) and run
# alone on stock's emulator (ERX_ERL and ERX_ERLC, the oracle's), so it needs no hosted
# build. It runs the sources as they are, then each seeded copy, planted at its
# erx-seed marker, which must fail with its verdict: one that takes an axis bound past
# its 32-bit register (the width check holds every read to what the device NIF can
# answer); one that takes an event record longer than the layout (the exact match holds
# each buffer to one event); one that sums wheel steps without their range check (the
# bound check holds every record the fold sends to erx_input:record()'s bounds); and
# one whose counts keep an entry per event dropped (the target holds the fold's state to
# the size new/1 gave it, so it keeps no event).
module ErxVirtioInputCoreFuzz
  ROOT = File.expand_path('../..', __dir__)
  TARGET = 'erx_virtio_input_core_fuzz'
  SEEDS = [
    Erx::FuzzSeed::Seed.new(name: 'virtio-input-word-bound', fault: "an axis bound taken past its register's width",
                            from: 'when ?WORD(Min), ?WORD(Max) ->', to: 'when is_integer(Min), is_integer(Max) ->',
                            verdict: 'disagrees_with_reference'),
    Erx::FuzzSeed::Seed.new(name: 'virtio-input-event-length', fault: 'an event record longer than the layout taken',
                            from: 'Value:32/little-signed>>', to: 'Value:32/little-signed, _/binary>>',
                            verdict: 'disagrees_with_reference'),
    Erx::FuzzSeed::Seed.new(name: 'virtio-input-wheel-range', fault: 'wheel steps summed without their range check',
                            from: 'erx_input_codec:is_input_wheel(Sum + Steps)', to: 'true',
                            verdict: %w[out_of_bounds disagrees_with_reference]),
    Erx::FuzzSeed::Seed.new(name: 'virtio-input-counts', fault: 'counts that keep an entry per event dropped',
                            from: 'Counts#{Why := N + 1}', to: 'Counts#{Why := N + 1, {Why, N} => N}',
                            verdict: 'state_grew')
  ].freeze
  DEADLINE_SECONDS = '120'

  module_function

  def run(seed:)
    Erx::Generated.ensure(root: ROOT)
    closure = Erx::FuzzWarm.closure(target: TARGET, root: ROOT)
    output, status = fuzz(closure, {}, seed: seed)
    abort(output) unless status.success? && output.match?(/^fuzz: \d+ rounds ok, \d+ accepted$/)
    SEEDS.each do |planted|
      output, status = fuzz(closure, Erx::FuzzSeed.plant(planted, sources: closure.sources), seed: seed)
      abort("#{planted.fault} passed:\n#{output}") if status.success? || !planted.caught?(output)
    end
    puts 'erx_virtio_input_core agrees with its reference, and each seeded fault fails'
  end

  # In a directory of its own, which also takes the crash dump of a failed round. The
  # seeded copy may leave a variable unused, so nothing here compiles with -Werror.
  def fuzz(closure, planted, seed:)
    Dir.mktmpdir('erx-virtio-input-core-fuzz') do |work|
      closure.compile(work: work, planted: planted)
      Open3.capture2e('gtimeout', '-k', '10', DEADLINE_SECONDS, ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                      '-run', TARGET, 'run', seed.to_s, '-s', 'init', 'stop', chdir: work, stdin_data: '')
    end
  end
end

if $PROGRAM_NAME == __FILE__
  options = { seed: 1 }
  OptionParser.new { |flags| flags.on('--seed N', Integer) { |value| options[:seed] = value } }.parse!
  ErxVirtioInputCoreFuzz.run(seed: options.fetch(:seed))
end

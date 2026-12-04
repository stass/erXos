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

# The fuzz target of the virtio-gpu driver's parse of what the device wrote,
# erx_virtio_gpu_core:decode/2, and of its flush plan, compiled from source with every module
# it calls (Erx::FuzzWarm.closure) and run alone on stock's emulator (ERX_ERL and ERX_ERLC,
# the oracle's), so it needs no hosted build. It runs the sources as they are, then each
# seeded copy, planted at its erx-seed marker, which must fail with its verdict: one that
# takes a fenced answer to an unfenced request (the reference holds the fence), one that
# clips a rectangle a pixel past the screen's right edge (the plan's check holds every
# transfer inside the image), and one whose frame is done with a request still in flight
# (the frame's driver counts the answers).
module ErxVirtioGpuCoreFuzz
  ROOT = File.expand_path('../..', __dir__)
  TARGET = 'erx_virtio_gpu_core_fuzz'

  DEADLINE_SECONDS = '120'

  # Each verdict is matched with its opening brace where it has one, so one is not read inside another.
  SEEDS = [
    Erx::FuzzSeed::Seed.new(name: 'virtio-gpu-fence', fault: 'a fenced answer taken for an unfenced request',
                            from: '(none, Flags, _FenceId, Result) when Flags band ?ERX_VIRTIO_GPU_FLAG_FENCE =:= 0',
                            to: '(none, _Flags, _FenceId, Result)', verdict: 'disagrees_with_reference'),
    Erx::FuzzSeed::Seed.new(name: 'virtio-gpu-clip', fault: "a rectangle clipped a pixel past the screen's right edge",
                            from: 'min(X1, Width)', to: 'min(X1, Width + 1)', verdict: 'plan_wrong'),
    Erx::FuzzSeed::Seed.new(name: 'virtio-gpu-inflight', fault: 'a frame done while a request is still in flight',
                            from: 'map_size(Inflight)', to: '0', verdict: 'done_early')
  ].freeze

  module_function

  def run(seed:)
    Erx::Generated.ensure(root: ROOT)
    closure = Erx::FuzzWarm.closure(target: TARGET, root: ROOT)
    output = Erx::FuzzSeed.prove(seeds: SEEDS, sources: closure.sources, passes: /^fuzz: \d+ rounds ok, \d+ accepted$/) do |planted|
      fuzz(closure, planted, seed: seed)
    end
    puts output[/^fuzz: .*$/]
    puts 'erx_virtio_gpu_core agrees with its reference and its plan check, and each seeded fault fails'
  end

  # In a directory of its own, which also takes the crash dump of a failed round.
  def fuzz(closure, planted, seed:)
    Dir.mktmpdir('erx-virtio-gpu-core-fuzz') do |work|
      closure.compile(work: work, planted: planted)
      Open3.capture2e('gtimeout', '-k', '10', DEADLINE_SECONDS, ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                      '-run', TARGET, 'run', seed.to_s, '-s', 'init', 'stop', chdir: work, stdin_data: '')
    end
  end
end

if $PROGRAM_NAME == __FILE__
  seed = 1
  OptionParser.new { |flags| flags.on('--seed N', Integer) { |value| seed = value } }.parse!
  ErxVirtioGpuCoreFuzz.run(seed: seed)
end

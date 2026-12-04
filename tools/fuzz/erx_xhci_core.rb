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

# The fuzz target of erx_xhci_core's decoders, the completion code, a command completion's
# answer, a transfer completion's result, the capability registers and the root-port writes
# (test/erlang/erx_xhci_core_fuzz.erl). Compiled from source with every module it calls
# (Erx::FuzzWarm.closure) and run alone on stock's emulator (ERX_ERL and ERX_ERLC, the
# oracle's), so it needs no hosted build. It runs the sources as they are, then, for each seeded
# fault, the sources with the fault planted at its erx-seed marker, which must fail with the
# verdict the fault breaks.
module ErxXhciCoreFuzz
  ROOT = File.expand_path('../..', __dir__)
  TARGET = 'erx_xhci_core_fuzz'
  DEADLINE_SECONDS = '300'

  # Each verdict is matched with its opening brace where it has one, so one is not read inside another.
  SEEDS = [
    Erx::FuzzSeed::Seed.new(name: 'xhci-address-max',
                            fault: 'an address past 127 accepted',
                            from: '?ERX_USB_ADDRESS_MAX',
                            to: '255', verdict: 'out_of_bounds'),
    Erx::FuzzSeed::Seed.new(name: 'xhci-slot-zero',
                            fault: 'slot 0 accepted',
                            from: 'Value >= 1',
                            to: 'Value >= 0', verdict: 'out_of_bounds'),
    Erx::FuzzSeed::Seed.new(name: 'xhci-protocol-port-zero',
                            fault: 'a supported-protocol capability naming port 0 accepted',
                            from: 'First >= 1',
                            to: 'First >= 0', verdict: 'out_of_bounds'),
    Erx::FuzzSeed::Seed.new(name: 'xhci-shared-port',
                            fault: 'supported-protocol capabilities sharing a port accepted',
                            from: 'lists:any(fun(Port) -> is_map_key(Port, Named) end, Range)',
                            to: 'false', verdict: 'out_of_bounds'),
    Erx::FuzzSeed::Seed.new(name: 'xhci-page-size',
                            fault: 'every controller refused',
                            from: 'page_size}),',
                            to: 'page_size}), throw({unsupported, page_size}),', verdict: 'out_of_bounds'),
    Erx::FuzzSeed::Seed.new(name: 'xhci-register-write',
                            fault: 'a register write keeping the bits it must clear',
                            from: 'Read band Preserve band bnot Mask',
                            to: 'Read band bnot Preserve band bnot Mask', verdict: 'out_of_bounds')
  ].freeze

  module_function

  def run(seed:)
    Erx::Generated.ensure(root: ROOT)
    closure = Erx::FuzzWarm.closure(target: TARGET, root: ROOT)
    passes = /^fuzz: \d+ rounds ok, \d+ accepted$/
    output = Erx::FuzzSeed.prove(seeds: SEEDS, sources: closure.sources, passes: passes) do |planted|
      fuzz(closure, planted, seed: seed)
    end
    puts output[/^fuzz: .*$/]
    puts "erx_xhci_core keeps every decoded value in bounds under fuzzing, and #{SEEDS.size} seeded faults each fail their verdict"
  end

  # In a directory of its own, which also takes the crash dump of a failed round.
  def fuzz(closure, planted, seed:)
    Dir.mktmpdir('erx-xhci-core-fuzz') do |work|
      closure.compile(work: work, planted: planted)
      Open3.capture2e('gtimeout', '-k', '10', DEADLINE_SECONDS, ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                      '-run', TARGET, 'run', seed.to_s, '-s', 'init', 'stop', chdir: work, stdin_data: '')
    end
  end
end

if $PROGRAM_NAME == __FILE__
  seed = 1
  OptionParser.new { |flags| flags.on('--seed N', Integer) { |value| seed = value } }.parse!
  ErxXhciCoreFuzz.run(seed: seed)
end

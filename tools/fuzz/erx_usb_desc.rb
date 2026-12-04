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

# The fuzz target of erx_usb_desc, the USB descriptor decoder, with the claim's property
# test (test/erlang/erx_usb_desc_fuzz.erl), compiled from source with erx_usb_claim and
# the cases whose encoders and fixtures it draws on, and run alone on stock's emulator
# (ERX_ERL and ERX_ERLC, the oracle's). It runs the modules as they are, then each seeded
# copy, which must fail with its marker: one without the bound on wTotalLength, one
# without the bound on a hub's ports, one that admits an endpoint numbered 0, and one
# whose claim admits a payload past its queue block's buffer. Each shows the generated
# inputs cross that bound and the target sees a value past it.
# Each seeded fault is planted at its erx-seed marker; the run of the planted copy
# must fail with the verdict the fault breaks.
# Each seeded fault is planted at its erx-seed marker; the run of the planted copy
# must fail with the verdict the fault breaks.
# Each seeded fault is planted at its erx-seed marker; the run of the planted copy
# must fail with the verdict the fault breaks.
# Each seeded fault is planted at its erx-seed marker; the run of the planted copy
# must fail with the verdict the fault breaks.
module ErxUsbDescFuzz
  ROOT = File.expand_path('../..', __dir__)
  TARGET = 'erx_usb_desc_fuzz'
  DEADLINE_SECONDS = '300'

  SEEDS = [
    Erx::FuzzSeed::Seed.new(name: 'usb-desc-wtotallength-left-unbounded', fault: 'wTotalLength left unbounded',
                            from: 'check(Total =< ?ERX_USB_CONFIG_MAX, descriptor_too_long),', to: 'check(Total >= 0, descriptor_too_long),',
                            verdict: 'out_of_bounds'),
    Erx::FuzzSeed::Seed.new(name: 'usb-desc-a-hub-s-ports-left-unbounded', fault: "a hub's ports left unbounded",
                            from: 'check(Ports =< ?ERX_USB_HUB_PORTS_MAX, too_many_ports),', to: 'check(Ports >= 0, too_many_ports),',
                            verdict: 'out_of_bounds'),
    Erx::FuzzSeed::Seed.new(name: 'usb-desc-an-endpoint-numbered-0-admitted', fault: 'an endpoint numbered 0 admitted',
                            from: 'check(Address band ?ERX_USB_ENDPOINT_NUMBER_MASK =/= 0, endpoint_zero),', to: 'check(is_integer(Address), endpoint_zero),',
                            verdict: 'out_of_bounds'),
    Erx::FuzzSeed::Seed.new(name: 'usb-desc-a-payload-admitted-past-its-queue-block-s', fault: "a payload admitted past its queue block's buffer",
                            from: 'check(Payload =< buffer(Type), endpoint_too_large),', to: 'check(Payload > 0 orelse is_function(fun buffer/1), endpoint_too_large),',
                            verdict: 'out_of_bounds')
  ].freeze

  module_function

  def run(seed:)
    Erx::Generated.ensure(root: ROOT)
    closure = Erx::FuzzWarm.closure(target: TARGET, root: ROOT)
    output = Erx::FuzzSeed.prove(seeds: SEEDS, sources: closure.sources, passes: /^fuzz: \d+ rounds ok, \d+ accepted$/) do |planted|
      fuzz(closure, planted, seed: seed)
    end
    puts "erx_usb_desc and erx_usb_claim keep every bound under fuzzing, and its 4 seeded faults each fail their verdict"
  end

  # In a directory of its own, which also takes the crash dump of a failed round. The
  # seeded copy may leave a variable unused, so nothing here compiles with -Werror.
  def fuzz(closure, planted, seed:)
    Dir.mktmpdir('erx-usb-desc-fuzz') do |work|
      closure.compile(work: work, planted: planted)
      Open3.capture2e('gtimeout', '-k', '10', DEADLINE_SECONDS, ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                      '-run', TARGET, 'run', seed.to_s, '-s', 'init', 'stop', chdir: work, stdin_data: '')
    end
  end
end

if $PROGRAM_NAME == __FILE__
  options = { seed: 1 }
  OptionParser.new { |flags| flags.on('--seed N', Integer) { |value| options[:seed] = value } }.parse!
  ErxUsbDescFuzz.run(seed: options.fetch(:seed))
end

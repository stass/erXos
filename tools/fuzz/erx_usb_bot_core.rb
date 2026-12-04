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

# The fuzz target of erx_usb_bot_core's readers of what a mass-storage device sends, the
# CSW, Get Max LUN's answer and the INQUIRY, REQUEST SENSE and READ CAPACITY decoders
# (test/erlang/erx_usb_bot_core_fuzz.erl), compiled from source with every module it calls
# (Erx::FuzzWarm.closure) and run alone on stock's emulator (ERX_ERL and ERX_ERLC, the
# oracle's). It runs the sources as they are, then, for each seeded fault, the sources with
# the fault planted at its erx-seed marker, which must fail with the verdict the fault
# breaks: a CSW taken from a longer transfer, so a longer transfer passes for a wrapper, and
# a Get Max LUN answer above 15, so an interface names more units than the engine serves.
module ErxUsbBotCoreFuzz
  ROOT = File.expand_path('../..', __dir__)
  TARGET = 'erx_usb_bot_core_fuzz'
  STAND_INS = [].freeze
  # Each run is under this deadline, and tools/erx gives the whole runner its own.
  DEADLINE_SECONDS = '300'
  # Each verdict is matched with its opening brace so one is not read inside another.
  SEEDS = [
    Erx::FuzzSeed::Seed.new(name: 'usb-bot-csw-length', fault: 'a CSW taken from a longer transfer',
                            from: 'Residue:32/little, Status>>', to: 'Residue:32/little, Status, _/binary>>',
                            verdict: 'out_of_bounds:'),
    Erx::FuzzSeed::Seed.new(name: 'usb-bot-max-lun', fault: 'a Get Max LUN answer above 15 taken',
                            from: ' when Max =< ?ERX_USB_BOT_LUN_MAX', to: '', verdict: 'out_of_bounds:')
  ].freeze

  module_function

  def run(seed:)
    Erx::Generated.ensure(root: ROOT)
    closure = Erx::FuzzWarm.closure(target: TARGET, root: ROOT, stand_ins: STAND_INS)
    output = Erx::FuzzSeed.prove(seeds: SEEDS, sources: closure.sources, passes: /^fuzz: \d+ rounds ok, \d+ accepted$/) do |planted|
      fuzz(closure, planted, seed: seed)
    end
    puts output[/^fuzz: .*$/]
    puts "erx_usb_bot_core reads every CSW and SCSI answer as its reference does under fuzzing, and #{SEEDS.size} seeded faults each fail their verdict"
  end

  # In a directory of its own, which also takes the crash dump of a failed round.
  def fuzz(closure, planted, seed:)
    Dir.mktmpdir('erx-usb-bot-core-fuzz') do |work|
      closure.compile(work: work, planted: planted)
      Open3.capture2e('gtimeout', '-k', '10', DEADLINE_SECONDS, ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                      '-run', TARGET, 'run', seed.to_s, '-s', 'init', 'stop', chdir: work, stdin_data: '')
    end
  end
end

if $PROGRAM_NAME == __FILE__
  seed = 1
  OptionParser.new { |flags| flags.on('--seed N', Integer) { |value| seed = value } }.parse!
  ErxUsbBotCoreFuzz.run(seed: seed)
end

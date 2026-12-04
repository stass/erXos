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

# The fuzz targets of the SD host controller's pure cores, one per parser of what the card
# or the controller writes and one per state machine (test/erlang/erx_blk_sd_fuzz.erl),
# compiled from source with every module they call (Erx::FuzzWarm.closure) and run alone on
# stock's emulator (ERX_ERL and ERX_ERLC, the oracle's), so they need no hosted build. They
# run the modules as they are, then, for each seeded fault, the sources with the fault
# planted at its erx-seed marker, which must fail with the verdict the fault breaks: a
# card's CSD that admits READ_BL_LEN above 11 gives an admitted card whose last byte
# address does not fit 32 bits.
module ErxBlkSdFuzz
  ROOT = File.expand_path('../..', __dir__)
  TARGET = 'erx_blk_sd_fuzz'
  STAND_INS = [].freeze
  # Each run is under this deadline, and tools/erx gives the whole runner its own.
  DEADLINE_SECONDS = '240'

  # Each verdict is matched with its opening brace so one is not read inside another.
  SEEDS = [
    Erx::FuzzSeed::Seed.new(name: 'blk-sd-read-bl-len',
                            fault: 'a CSD admitted with READ_BL_LEN above 11',
                            from: ', Len =< 11', to: '', verdict: '{last_address_overflow,')
  ].freeze

  module_function

  def run(seed:)
    Erx::Generated.ensure(root: ROOT)
    closure = Erx::FuzzWarm.closure(target: TARGET, root: ROOT, stand_ins: STAND_INS)
    output = Erx::FuzzSeed.prove(seeds: SEEDS, sources: closure.sources, passes: /^fuzz: \d+ rounds ok, \d+ targets$/) do |planted|
      fuzz(closure, planted, seed: seed)
    end
    puts output[/^fuzz: .*$/]
    puts "erx_blk_sd parsers agree with their references, and #{SEEDS.size} seeded faults each fail their verdict"
  end

  # In a directory of its own, which also takes the crash dump of a failed round.
  def fuzz(closure, planted, seed:)
    Dir.mktmpdir('erx-blk-sd-fuzz') do |work|
      closure.compile(work: work, planted: planted)
      Open3.capture2e('gtimeout', '-k', '10', DEADLINE_SECONDS, ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                      '-run', TARGET, 'run', seed.to_s, '-s', 'init', 'stop', chdir: work, stdin_data: '')
    end
  end
end

if $PROGRAM_NAME == __FILE__
  seed = 1
  OptionParser.new { |flags| flags.on('--seed N', Integer) { |value| seed = value } }.parse!
  ErxBlkSdFuzz.run(seed: seed)
end

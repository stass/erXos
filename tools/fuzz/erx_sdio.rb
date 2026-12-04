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

# The fuzz targets of the SDIO host's pure parts (test/erlang/erx_sdio_fuzz.erl): the R4 and R5
# parsers of what the card answers, the bring-up machine, erx_blk_write's SDIO table and the
# `sdio` request check, erx_sdio:check/2, which takes the WiFi domain's lists. The R4 fault is
# caught against the three-bit reference; the request fault is a client's write of CCCR 12h,
# Enable Master Power Control. Compiled from source with every module it calls
# (Erx::FuzzWarm.closure) and run alone on stock's emulator (ERX_ERL and ERX_ERLC, the
# oracle's), so it needs no hosted build. It runs the sources as they are, then, for each seeded
# fault, the sources with the fault planted at its erx-seed marker, which must fail with the
# verdict the fault breaks.
module ErxSdioFuzz
  ROOT = File.expand_path('../..', __dir__)
  TARGET = 'erx_sdio_fuzz'
  DEADLINE_SECONDS = '240'

  # Each verdict is matched with its opening brace where it has one, so one is not read inside another.
  SEEDS = [
    Erx::FuzzSeed::Seed.new(name: 'sdio-r4-functions',
                            fault: "an R4 that reads the function count from two bits, FreeBSD's mask",
                            from: 'band 7,',
                            to: 'band 3,', verdict: '{r4,'),
    Erx::FuzzSeed::Seed.new(name: 'sdio-cccr-12h',
                            fault: 'a client allowed to write CCCR 12h',
                            from: 'client_owned(16#04)',
                            to: 'client_owned(Addr) when Addr =:= 16#04; Addr =:= 16#12', verdict: '{request,')
  ].freeze

  module_function

  def run(seed:)
    Erx::Generated.ensure(root: ROOT)
    closure = Erx::FuzzWarm.closure(target: TARGET, root: ROOT)
    passes = /^fuzz: \d+ rounds ok, \d+ targets$/
    output = Erx::FuzzSeed.prove(seeds: SEEDS, sources: closure.sources, passes: passes) do |planted|
      fuzz(closure, planted, seed: seed)
    end
    puts output[/^fuzz: .*$/]
    puts "erx_sdio parsers agree with their references, and #{SEEDS.size} seeded faults each fail their verdict"
  end

  # In a directory of its own, which also takes the crash dump of a failed round.
  def fuzz(closure, planted, seed:)
    Dir.mktmpdir('erx-sdio-fuzz') do |work|
      closure.compile(work: work, planted: planted)
      Open3.capture2e('gtimeout', '-k', '10', DEADLINE_SECONDS, ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                      '-run', TARGET, 'run', seed.to_s, '-s', 'init', 'stop', chdir: work, stdin_data: '')
    end
  end
end

if $PROGRAM_NAME == __FILE__
  seed = 1
  OptionParser.new { |flags| flags.on('--seed N', Integer) { |value| seed = value } }.parse!
  ErxSdioFuzz.run(seed: seed)
end

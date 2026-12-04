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

# The fuzz target of erx_ssh_wire, the system domain's reader of the key and signature
# blobs and the exchange input SSH hands it (test/erlang/erx_ssh_wire_fuzz.erl,
# docs/design-ssh.md "Verification"), compiled from source with every module it calls
# (Erx::FuzzWarm.closure) and run alone on stock's emulator (ERX_ERL and ERX_ERLC, the
# oracle's), so it needs no hosted build. It runs the sources as they are, then, for each
# seeded fault, the sources with the fault planted at its erx-seed marker, which must fail
# with the property it breaks: a string's length bound one short refuses an exchange whose
# host key runs to the input's last byte; a string taken before its length is checked
# raises on a length past the input's end.
module ErxSshWireFuzz
  ROOT = File.expand_path('../..', __dir__)
  TARGET = 'erx_ssh_wire_fuzz'
  STAND_INS = [].freeze
  # Each run is under this deadline, and tools/erx gives the whole runner its own.
  DEADLINE_SECONDS = '120'
  # Each verdict is matched with its opening brace so one is not read inside another.
  SEEDS = [
    Erx::FuzzSeed::Seed.new(name: 'ssh-wire-length-bound', fault: "a string's length bound one short",
                            from: '=< byte_size(Rest)', to: '< byte_size(Rest)',
                            verdict: '{refused_as_written,'),
    Erx::FuzzSeed::Seed.new(name: 'ssh-wire-length-unchecked',
                            fault: 'a string taken before its length is checked',
                            from: 'strings(_N, _Rest, _Taken) ->',
                            to: "strings(N, <<Length:32, Rest/binary>>, Taken) ->\n" \
                                "    <<String:Length/binary, After/binary>> = Rest,\n" \
                                "    strings(N - 1, After, [String | Taken]);\nstrings(_N, _Rest, _Taken) ->",
                            verdict: '{reader_raised,')
  ].freeze

  module_function

  def run(seed:)
    Erx::Generated.ensure(root: ROOT)
    closure = Erx::FuzzWarm.closure(target: TARGET, root: ROOT, stand_ins: STAND_INS)
    output = Erx::FuzzSeed.prove(seeds: SEEDS, sources: closure.sources, passes: /^fuzz: \d+ rounds ok, \d+ accepted$/) do |planted|
      fuzz(closure, planted, seed: seed)
    end
    puts output[/^fuzz: .*$/]
    puts "erx_ssh_wire accepts exactly the encodings it reads back, and #{SEEDS.size} seeded faults each fail their verdict"
  end

  # In a directory of its own, which also takes the crash dump of a failed round.
  def fuzz(closure, planted, seed:)
    Dir.mktmpdir('erx-ssh-wire-fuzz') do |work|
      closure.compile(work: work, planted: planted)
      Open3.capture2e('gtimeout', '-k', '10', DEADLINE_SECONDS, ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                      '-run', TARGET, 'run', seed.to_s, '-s', 'init', 'stop', chdir: work, stdin_data: '')
    end
  end
end

if $PROGRAM_NAME == __FILE__
  seed = 1
  OptionParser.new { |flags| flags.on('--seed N', Integer) { |value| seed = value } }.parse!
  ErxSshWireFuzz.run(seed: seed)
end

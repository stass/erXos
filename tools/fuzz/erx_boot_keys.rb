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

# The fuzz target of the decoder of root's authorized_keys, erx_boot_keys
# (test/erlang/erx_boot_keys_fuzz.erl, docs/design-ssh.md "Verification"). Compiled from source
# with every module it calls (Erx::FuzzWarm.closure) and run alone on stock's emulator (ERX_ERL
# and ERX_ERLC, the oracle's), so it needs no hosted build. It runs the sources as they are,
# then, for each seeded fault, the sources with the fault planted at its erx-seed marker, which
# must fail with the verdict the fault breaks.
module ErxBootKeysFuzz
  ROOT = File.expand_path('../..', __dir__)
  TARGET = 'erx_boot_keys_fuzz'
  DEADLINE_SECONDS = '120'

  # Each verdict is matched with its opening brace where it has one, so one is not read inside another.
  SEEDS = [
    Erx::FuzzSeed::Seed.new(name: 'boot-keys-blob-layout',
                            fault: 'any 51 bytes taken as a key, without the blob layout checked',
                            from: 'key_blob(<<?ERX_SSH_ED25519_NAME_SIZE:32,',
                            to: "key_blob(<<_:19/binary, Key:32/binary>>) -> {ok, Key};\n" \
                                'key_blob(<<?ERX_SSH_ED25519_NAME_SIZE:32,', verdict: ['{not_a_key_blob,', '{differs,'])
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
    puts "erx_boot_keys returns only ssh-ed25519 key blobs, and #{SEEDS.size} seeded faults each fail their verdict"
  end

  # In a directory of its own, which also takes the crash dump of a failed round.
  def fuzz(closure, planted, seed:)
    Dir.mktmpdir('erx-boot-keys-fuzz') do |work|
      closure.compile(work: work, planted: planted)
      Open3.capture2e('gtimeout', '-k', '10', DEADLINE_SECONDS, ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                      '-run', TARGET, 'run', seed.to_s, '-s', 'init', 'stop', chdir: work, stdin_data: '')
    end
  end
end

if $PROGRAM_NAME == __FILE__
  seed = 1
  OptionParser.new { |flags| flags.on('--seed N', Integer) { |value| seed = value } }.parse!
  ErxBootKeysFuzz.run(seed: seed)
end

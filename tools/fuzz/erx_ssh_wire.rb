# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true
# erx-gate: fuzz seeded deadline=300

require 'open3'
require 'optparse'
require 'tmpdir'
require_relative '../lib/erx/generated'
require_relative '../lib/erx/fuzz_warm'

# The fuzz target of erx_ssh_wire, the system domain's reader of the key and signature
# blobs and the exchange input SSH hands it (test/erlang/erx_ssh_wire_fuzz.erl,
# docs/design-ssh.md "Verification"), compiled from source with the generated ABI header
# it takes its constants from (build/gen) and run alone on stock's emulator (ERX_ERL and
# ERX_ERLC, the oracle's), so it needs no hosted build. It runs the reader as it is, then
# a copy with each seeded fault planted in turn, each of which must fail with the
# property it breaks: a string's length bound one short refuses an exchange whose host
# key runs to the input's last byte; a string taken before its length is checked raises
# on a length past the input's end.
module ErxSshWireFuzz
  ROOT = File.expand_path('../..', __dir__)
  WIRE = 'erlang/apps/erx/src/erx_ssh_wire.erl'
  KEYS = 'erlang/apps/erx/src/erx_boot_keys.erl'
  TARGET = 'test/erlang/erx_ssh_wire_fuzz.erl'
  CHECKED = 'strings(N, <<Length:32, Rest/binary>>, Taken) when Length =< byte_size(Rest) ->'
  Seed = Data.define(:name, :from, :to, :failure)
  SEEDS = [
    Seed.new(name: "a string's length bound one short", from: CHECKED,
             to: 'strings(N, <<Length:32, Rest/binary>>, Taken) when Length < byte_size(Rest) ->',
             failure: 'refused_as_written'),
    Seed.new(name: 'a string taken before its length is checked', from: CHECKED,
             to: 'strings(N, <<Length:32, Rest/binary>>, Taken) ->', failure: 'reader_raised')
  ].freeze
  DEADLINE_SECONDS = '120'

  module_function

  def run(seed:)
    Erx::Generated.ensure(root: ROOT)
    wire = File.binread(File.join(ROOT, WIRE))
    raise "#{WIRE} lacks #{CHECKED}" unless wire.scan(CHECKED).size == 1

    output, status = fuzz(wire, seed: seed)
    abort(output) unless status.success? && output.match?(/^fuzz: \d+ rounds ok, \d+ accepted$/)
    SEEDS.each do |fault|
      output, status = fuzz(wire.sub(fault.from) { fault.to }, seed: seed)
      abort("#{fault.name} passed:\n#{output}") if status.success? || !output.include?(fault.failure)
    end
    puts 'erx_ssh_wire accepts exactly the encodings it reads back, and each seeded fault fails'
  end

  # In a directory of its own, which also takes the crash dump of a failed round.
  def fuzz(wire_text, seed:)
    Dir.mktmpdir('erx-ssh-wire-fuzz') do |work|
      wire_path = File.join(work, File.basename(WIRE))
      File.binwrite(wire_path, wire_text)
      Erx::FuzzWarm.compile(work: work, sources: [wire_path, File.join(ROOT, KEYS), File.join(ROOT, TARGET)],
                            include: [Erx::Generated.path('erlang/apps/erx/include', root: ROOT)])

      Open3.capture2e('gtimeout', '-k', '10', DEADLINE_SECONDS, ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                      '-run', 'erx_ssh_wire_fuzz', 'run', seed.to_s, '-s', 'init', 'stop',
                      chdir: work, stdin_data: '')
    end
  end
end

if $PROGRAM_NAME == __FILE__
  seed = 1
  OptionParser.new { |flags| flags.on('--seed N', Integer) { |value| seed = value } }.parse!
  ErxSshWireFuzz.run(seed: seed)
end

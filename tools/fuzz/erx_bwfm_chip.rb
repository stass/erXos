# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true
# erx-gate: fuzz seeded deadline=300

require 'open3'
require 'optparse'
require 'tmpdir'
require_relative '../lib/erx/generated'

# fuzz_bwfm_chip (test/erlang/erx_bwfm_chip_fuzz.erl): random enumeration ROMs, ROM
# pointers and CR4 words through erx_bwfm_chip, ROMs against the cores their list of
# components gives, compiled from source and run alone on stock's emulator (ERX_ERL
# and ERX_ERLC, the oracle's), so it needs no hosted build. It runs the module as it
# is, then a copy that accepts a ROM without an end, which the target must catch.
module ErxBwfmChipFuzz
  ROOT = File.expand_path('../..', __dir__)
  CORE = File.join(ROOT, 'erlang/apps/erx_wifi/src/erx_bwfm_chip.erl')
  FUZZ = File.join(ROOT, 'test/erlang/erx_bwfm_chip_fuzz.erl')
  Erx::Generated.ensure(root: ROOT)
  INCLUDE = Erx::Generated.path('erlang/apps/erx/include', root: ROOT)
  LAYOUT = Erx::Generated.path('erlang/apps/erx/src/generated/erx_abi_layout.erl', root: ROOT)
  CHECKED = "descriptors(_Bytes, _Cores) -> throw(no_end)."
  UNCHECKED = "descriptors(_Bytes, Cores) -> lists:reverse(Cores)."
  DEADLINE_SECONDS = '240'

  module_function

  def run(seed:)
    text = File.binread(CORE)
    raise "no checked text in #{CORE}" unless text.scan(CHECKED).size == 1

    output, status = fuzz(text, seed: seed)
    abort(output) unless status.success? && output.match?(/^fuzz: \d+ rounds ok, \d+ targets$/)
    puts output
    output, status = fuzz(text.sub(CHECKED, UNCHECKED), seed: seed)
    abort("a ROM without an end passed:\n#{output}") if status.success? || !output.include?("badmatch")
    puts "erx_bwfm_chip agrees with its reference; a ROM without an end does not"
  end

  # In a directory of its own, which also takes the crash dump of a failed round.
  def fuzz(text, seed:)
    Dir.mktmpdir('erx-bwfm-chip-fuzz') do |work|
      path = File.join(work, 'erx_bwfm_chip.erl')
      File.binwrite(path, text)
      output, status = Open3.capture2e(ENV.fetch('ERX_ERLC'), '-I', INCLUDE, '-o', work, path, LAYOUT, FUZZ,
                                       stdin_data: '')
      raise output unless status.success?

      Open3.capture2e('gtimeout', '-k', '10', DEADLINE_SECONDS, ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                      '-run', 'erx_bwfm_chip_fuzz', 'run', seed.to_s, '-s', 'init', 'stop',
                      chdir: work, stdin_data: '')
    end
  end
end

if $PROGRAM_NAME == __FILE__
  options = { seed: 1 }
  OptionParser.new { |flags| flags.on('--seed N', Integer) { |value| options[:seed] = value } }.parse!
  ErxBwfmChipFuzz.run(seed: options.fetch(:seed))
end

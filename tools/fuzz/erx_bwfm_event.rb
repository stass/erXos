# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true
# erx-gate: fuzz seeded deadline=300

require 'open3'
require 'optparse'
require 'tmpdir'
require_relative '../lib/erx/generated'

# fuzz_bwfm_event (test/erlang/erx_bwfm_event_fuzz.erl): random event-channel frames, their
# data included, through erx_bwfm_event and erx_bwfm_bcdc's data header against a reference
# that reads the fields by their byte offsets, compiled from source and run alone on stock's
# emulator (ERX_ERL and ERX_ERLC, the oracle's), so it needs no hosted build. It runs the
# module as it is, then a copy that takes a data length past the frame, which the target
# must catch.
module ErxBwfmEventFuzz
  ROOT = File.expand_path('../..', __dir__)
  EVENT = File.join(ROOT, 'erlang/apps/erx_wifi/src/erx_bwfm_event.erl')
  BCDC = File.join(ROOT, 'erlang/apps/erx_wifi/src/erx_bwfm_bcdc.erl')
  FUZZ = File.join(ROOT, 'test/erlang/erx_bwfm_event_fuzz.erl')
  Erx::Generated.ensure(root: ROOT)
  INCLUDE = Erx::Generated.path('erlang/apps/erx/include', root: ROOT)
  CODECS = %w[erx_abi_layout erx_abi_packed]
           .map { |name| Erx::Generated.path("erlang/apps/erx/src/generated/#{name}.erl", root: ROOT) }.freeze
  CHECKED = 'Length =< byte_size(Rest) orelse throw({drop, {event, length}}),'
  UNCHECKED = 'true orelse throw({drop, {event, length}}),'
  DEADLINE_SECONDS = '240'

  module_function

  def run(seed:)
    text = File.binread(EVENT)
    raise "no data length check in #{EVENT}" unless text.scan(CHECKED).size == 1

    output, status = fuzz(text, seed: seed)
    abort(output) unless status.success? && output.match?(/^fuzz: \d+ rounds ok, \d+ targets$/)
    puts output
    output, status = fuzz(text.sub(CHECKED, UNCHECKED), seed: seed)
    abort("a data length past the frame passed:\n#{output}") if status.success? || !output.include?('badarg')
    puts 'erx_bwfm_event agrees with its reference; a data length past the frame does not'
  end

  # In a directory of its own, which also takes the crash dump of a failed round.
  def fuzz(text, seed:)
    Dir.mktmpdir('erx-bwfm-event-fuzz') do |work|
      path = File.join(work, 'erx_bwfm_event.erl')
      File.binwrite(path, text)
      output, status = Open3.capture2e(ENV.fetch('ERX_ERLC'), '-I', INCLUDE, '-o', work, path, BCDC, *CODECS, FUZZ,
                                       stdin_data: '')
      raise output unless status.success?

      Open3.capture2e('gtimeout', '-k', '10', DEADLINE_SECONDS, ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                      '-run', 'erx_bwfm_event_fuzz', 'run', seed.to_s, '-s', 'init', 'stop',
                      chdir: work, stdin_data: '')
    end
  end
end

if $PROGRAM_NAME == __FILE__
  options = { seed: 1 }
  OptionParser.new { |flags| flags.on('--seed N', Integer) { |value| options[:seed] = value } }.parse!
  ErxBwfmEventFuzz.run(seed: options.fetch(:seed))
end

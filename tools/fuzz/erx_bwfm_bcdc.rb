# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true
# erx-gate: fuzz seeded deadline=300

require 'open3'
require 'optparse'
require 'tmpdir'
require_relative '../lib/erx/generated'

# fuzz_bwfm_bcdc (test/erlang/erx_bwfm_bcdc_fuzz.erl): random control replies, data
# headers and text answers through erx_bwfm_bcdc against a reference that reads the fields
# by their byte offsets, compiled from source and run alone on stock's emulator (ERX_ERL and
# ERX_ERLC, the oracle's), so it needs no hosted build. It runs the module as it is, then a
# copy that takes a reply of another request's id, which the target must catch.
module ErxBwfmBcdcFuzz
  ROOT = File.expand_path('../..', __dir__)
  BCDC = File.join(ROOT, 'erlang/apps/erx_wifi/src/erx_bwfm_bcdc.erl')
  FUZZ = File.join(ROOT, 'test/erlang/erx_bwfm_bcdc_fuzz.erl')
  Erx::Generated.ensure(root: ROOT)
  INCLUDE = Erx::Generated.path('erlang/apps/erx/include', root: ROOT)
  LAYOUT = Erx::Generated.path('erlang/apps/erx/src/generated/erx_abi_layout.erl', root: ROOT)
  CHECKED = '{Waited, _, _} when Waited =/= Id -> throw({drop, {bcdc, id}});'
  UNCHECKED = '{Waited, _, _} when Waited =/= Id, false -> throw({drop, {bcdc, id}});'
  DEADLINE_SECONDS = '240'

  module_function

  def run(seed:)
    text = File.binread(BCDC)
    raise "no id check in #{BCDC}" unless text.scan(CHECKED).size == 1

    output, status = fuzz(text, seed: seed)
    abort(output) unless status.success? && output.match?(/^fuzz: \d+ rounds ok, \d+ targets$/)
    puts output
    output, status = fuzz(text.sub(CHECKED, UNCHECKED), seed: seed)
    abort("a reply of another id passed:\n#{output}") if status.success? || !output.include?('{reply,')
    puts 'erx_bwfm_bcdc agrees with its reference; a reply of another id does not'
  end

  # In a directory of its own, which also takes the crash dump of a failed round.
  def fuzz(text, seed:)
    Dir.mktmpdir('erx-bwfm-bcdc-fuzz') do |work|
      path = File.join(work, 'erx_bwfm_bcdc.erl')
      File.binwrite(path, text)
      output, status = Open3.capture2e(ENV.fetch('ERX_ERLC'), '-I', INCLUDE, '-o', work, path, LAYOUT, FUZZ,
                                       stdin_data: '')
      raise output unless status.success?

      Open3.capture2e('gtimeout', '-k', '10', DEADLINE_SECONDS, ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                      '-run', 'erx_bwfm_bcdc_fuzz', 'run', seed.to_s, '-s', 'init', 'stop',
                      chdir: work, stdin_data: '')
    end
  end
end

if $PROGRAM_NAME == __FILE__
  options = { seed: 1 }
  OptionParser.new { |flags| flags.on('--seed N', Integer) { |value| options[:seed] = value } }.parse!
  ErxBwfmBcdcFuzz.run(seed: options.fetch(:seed))
end

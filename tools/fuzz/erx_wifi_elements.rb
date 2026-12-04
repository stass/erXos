# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true
# erx-gate: fuzz seeded deadline=600

require 'open3'
require 'optparse'
require 'tmpdir'
require_relative '../lib/erx/generated'

# The fuzz target of erx_wifi_elements, the walker of information elements
# (test/erlang/erx_wifi_elements_fuzz.erl; docs/design-wifi.md, "Untrusted input",
# fuzz_wifi_elements): mutated elements from a hostile access point fail with an
# error, never a crash. Compiled from source with the ABI generator's header, which it
# writes into build/gen, and run on stock's emulator (ERX_ERL and ERX_ERLC, the
# oracle's). It runs the walker as it is, then with each of its bounds dropped in
# turn, the element's length by the bytes that remain and a suite count by the RSN
# element, which the target must find as a crash.
module ErxWifiElementsFuzz
  ROOT = File.expand_path('../..', __dir__)
  Erx::Generated.ensure(root: ROOT)
  WALKER = File.join(ROOT, 'erlang/apps/erx_wifi_client/src/erx_wifi_elements.erl')
  SOURCES = [File.join(ROOT, 'test/erlang/erx_wifi_elements_fuzz.erl')].freeze
  INCLUDE = File.join(Erx::Generated::OUTPUT, 'erlang/apps/erx/include')
  BOUNDS = { "an element's length by the bytes that remain" => ' when Length =< byte_size(Rest) ->',
             'a suite count by the RSN element' => ' when Count * 4 =< byte_size(Bytes) ->' }.freeze
  DEADLINE_SECONDS = '240'

  module_function

  def run(seed:)
    source = File.binread(WALKER)
    output, status = fuzz(source, seed: seed)
    abort(output) unless status.success? && output.match?(/^fuzz: \d+ rounds ok, \d+ accepted$/)
    BOUNDS.each do |bound, guard|
      raise "no bound on #{bound} in #{WALKER}" unless source.scan(guard).size == 1

      output, status = fuzz(source.sub(guard, ' ->'), seed: seed)
      abort("dropping the bound on #{bound} passed:\n#{output}") if status.success? || !output.include?('{crash,')
    end
    puts 'erx_wifi_elements refuses every mutated element list without a crash, and finds each dropped bound'
  end

  # In a directory of its own, which also takes the crash dump of a failed round.
  def fuzz(walker_text, seed:)
    Dir.mktmpdir('erx-wifi-elements-fuzz') do |work|
      walker_path = File.join(work, 'erx_wifi_elements.erl')
      File.binwrite(walker_path, walker_text)
      output, status = Open3.capture2e(ENV.fetch('ERX_ERLC'), '-I', INCLUDE, '-o', work, walker_path, *SOURCES,
                                       stdin_data: '')
      raise output unless status.success?

      Open3.capture2e('gtimeout', '-k', '10', DEADLINE_SECONDS, ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                      '-run', 'erx_wifi_elements_fuzz', 'run', seed.to_s, '-s', 'init', 'stop',
                      chdir: work, stdin_data: '')
    end
  end
end

if $PROGRAM_NAME == __FILE__
  options = { seed: 1 }
  OptionParser.new { |flags| flags.on('--seed N', Integer) { |value| options[:seed] = value } }.parse!
  ErxWifiElementsFuzz.run(seed: options.fetch(:seed))
end

# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true
# erx-gate: fuzz seeded deadline=600

require 'open3'
require 'optparse'
require 'tmpdir'
require_relative '../lib/erx/generated'

# The fuzz target of the wifi tree's ctl lines, erx_wifi_fs:parse/2
# (test/erlang/erx_wifi_ctl_fuzz.erl; docs/design-wifi.md, "Untrusted input",
# fuzz_wifi_ctl): mutated lines from a writer of ctl are refused or read as a command
# within the line's bounds, never a crash. Compiled from source with the ABI generator's
# header, which it writes into build/gen, and run on stock's emulator (ERX_ERL and
# ERX_ERLC, the oracle's), with erx_svc, whose ctl_line/2 bounds the line. It runs the
# parser as it is, then with each bound dropped in turn, the line's length by
# svc_ctl_max and a country's letters by A to Z, which the target must find as a
# violation.
module ErxWifiCtlFuzz
  ROOT = File.expand_path('../..', __dir__)
  Erx::Generated.ensure(root: ROOT)
  PARSER = File.join(ROOT, 'erlang/apps/erx_wifi/src/erx_wifi_fs.erl')
  SVC = File.join(ROOT, 'erlang/apps/erx_files/src/erx_svc.erl')
  SOURCES = [File.join(ROOT, 'test/erlang/erx_wifi_ctl_fuzz.erl')].freeze
  INCLUDES = [File.join(Erx::Generated::OUTPUT, 'erlang/apps/erx/include'), File.join(ROOT, 'erlang/apps/erx/include')].freeze
  # Each bound: the file it lies in, its guard and the guard without it.
  BOUNDS = { "the line's length by svc_ctl_max" => [SVC, 'when byte_size(Bytes) =< ?ERX_SVC_CTL_MAX ->',
                                                    'when byte_size(Bytes) =< 2 * ?ERX_SVC_CTL_MAX ->'],
             "a country's letters by A to Z" => [PARSER, 'A =< $Z, B >= $A, B =< $Z ->',
                                                 'A =< $z, B >= $A, B =< $z ->'] }.freeze
  DEADLINE_SECONDS = '240'

  module_function

  def run(seed:)
    sources = [PARSER, SVC].to_h { |path| [path, File.binread(path)] }
    output, status = fuzz(sources, seed: seed)
    abort(output) unless status.success? && output.match?(/^fuzz: \d+ rounds ok, \d+ accepted$/)
    BOUNDS.each do |bound, (path, guard, dropped)|
      raise "no bound on #{bound} in #{path}" unless sources.fetch(path).scan(guard).size == 1

      output, status = fuzz(sources.merge(path => sources.fetch(path).sub(guard, dropped)), seed: seed)
      abort("dropping the bound on #{bound} passed:\n#{output}") if status.success? || !output.include?('{violation,')
    end
    puts 'erx_wifi_fs refuses every mutated ctl line or reads it within its bounds, and finds each dropped bound'
  end

  # In a directory of its own, which also takes the crash dump of a failed round.
  def fuzz(sources, seed:)
    Dir.mktmpdir('erx-wifi-ctl-fuzz') do |work|
      paths = sources.map { |path, text| File.join(work, File.basename(path)).tap { |copy| File.binwrite(copy, text) } }
      includes = INCLUDES.flat_map { |include| ['-I', include] }
      output, status = Open3.capture2e('gtimeout', '-k', '10', DEADLINE_SECONDS, ENV.fetch('ERX_ERLC'), *includes,
                                       '-o', work, *paths, *SOURCES, stdin_data: '')
      raise output unless status.success?

      Open3.capture2e('gtimeout', '-k', '10', DEADLINE_SECONDS, ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                      '-run', 'erx_wifi_ctl_fuzz', 'run', seed.to_s, '-s', 'init', 'stop',
                      chdir: work, stdin_data: '')
    end
  end
end

if $PROGRAM_NAME == __FILE__
  options = { seed: 1 }
  OptionParser.new { |flags| flags.on('--seed N', Integer) { |value| options[:seed] = value } }.parse!
  ErxWifiCtlFuzz.run(seed: options.fetch(:seed))
end

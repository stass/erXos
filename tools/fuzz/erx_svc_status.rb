# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true
# erx-gate: fuzz seeded deadline=600

require 'open3'
require 'optparse'
require 'tmpdir'
require_relative '../lib/erx/error'
require_relative '../lib/erx/generated'

# The fuzz target of erx_svc_status:parse/1, the reader of a service tree's status
# (docs/design-app-trees.md, "A status line", Verification), with
# test/erlang/erx_svc_status_fuzz.erl, compiled from source with erx_text and its
# generated tables and run on stock's emulator (ERX_ERL and ERX_ERLC, the oracle's). It
# runs the parser as it is, then a copy that takes a value without the field escape's
# inverse, which lets a raw 0x1b through and the target must catch.
module ErxSvcStatusFuzz
  ROOT = File.expand_path('../..', __dir__)
  # The generated sources and headers named here are in build/gen.
  Erx::Generated.ensure(root: ROOT)
  TABLES = File.join(ROOT, 'build/gen/erlang/apps/erx/src/erx_text_tables.erl')
  INCLUDE = File.join(ROOT, 'build/gen/erlang/apps/erx/include')
  TEXT_SOURCE = File.join(ROOT, 'erlang/apps/erx/src/erx_text.erl')
  STATUS_SOURCE = File.join(ROOT, 'erlang/apps/erx/src/erx_svc_status.erl')
  TARGET_SOURCE = File.join(ROOT, 'test/erlang/erx_svc_status_fuzz.erl')
  DEADLINE_SECONDS = '300'
  PASSED = /^fuzz: \d+ inputs ok$/

  # The seeded parser: the value check it drops, and the failure the target reports.
  FAULT_ANCHOR = "\n                andalso element(1, erx_text:unescape_field(Escaped)) =:= ok"
  FAULT_MARKER = 'unsafe_value'

  module_function

  def run(seed:)
    status = File.binread(STATUS_SOURCE)
    output, passed = fuzz(status, seed: seed)
    abort(output) unless passed && output.match?(PASSED)
    raise Erx::Error, 'no value check in erx_svc_status' unless status.include?(FAULT_ANCHOR)

    output, _passed = fuzz(status.sub(FAULT_ANCHOR, ''), seed: seed)
    abort("a parser that accepts a raw 0x1b passed:\n#{output}") unless output.include?(FAULT_MARKER)
    puts "erx_svc_status:parse/1 keeps every property over its inputs, and a parser that accepts a raw 0x1b does not"
  end

  # In a directory of its own, which also takes the crash dump of a failed run.
  def fuzz(status_source, seed:)
    Dir.mktmpdir('erx-svc-status-fuzz') do |work|
      status = File.join(work, 'erx_svc_status.erl').tap { |path| File.binwrite(path, status_source) }
      output, compiled = Open3.capture2e('gtimeout', '-k', '10', DEADLINE_SECONDS, ENV.fetch('ERX_ERLC'), '-I', INCLUDE,
                                         '-o', work, TABLES, TEXT_SOURCE, status, TARGET_SOURCE, stdin_data: '')
      raise Erx::Error, output unless compiled.success?

      output, ran = Open3.capture2e('gtimeout', '-k', '10', DEADLINE_SECONDS, ENV.fetch('ERX_ERL'), '-noshell',
                                    '-pa', work, '-run', 'erx_svc_status_fuzz', 'run', seed.to_s, '-s', 'init', 'stop',
                                    chdir: work, stdin_data: '')
      [output, ran.success?]
    end
  end
end

if $PROGRAM_NAME == __FILE__
  seed = 1
  OptionParser.new { |flags| flags.on('--seed N', Integer) { |value| seed = value } }.parse!
  ErxSvcStatusFuzz.run(seed: seed)
end

# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true
# erx-gate: fuzz seeded deadline=300

require 'open3'
require 'optparse'
require 'tmpdir'
require_relative '../lib/erx/generated'
require_relative '../lib/erx/fuzz_warm'

# The fuzz target of the host's reader of the F2FS oracle guest's traces,
# erx_f2fs_backend_posix:traces/2 (test/erlang/erx_f2fs_traces_fuzz.erl,
# docs/design-f2fs.md, "The Linux oracle guest"), compiled from source and run alone on
# stock's emulator (ERX_ERL and ERX_ERLC, the oracle's). It runs the sources as they
# are, then each seeded fault, which the target must fail with the failure named for it:
# without the size bound a guest's term past it is decoded, without the workload check
# a trace of requests the host never sent is stepped, and without the event shape check
# an event this backend never records is judged.
module ErxF2fsTracesFuzz
  ROOT = File.expand_path('../..', __dir__)
  READER = 'test/erlang/erx_f2fs_backend_posix.erl'
  SOURCES = %w[erx_f2fs_interp erx_f2fs_model erx_f2fs_listing erx_f2fs_workload erx_f2fs_backend_model
               erx_f2fs_traces_fuzz].map { |name| "test/erlang/#{name}.erl" }.freeze
  DEADLINE_SECONDS = '240'

  Seed = Data.define(:fault, :anchor, :replacement, :failure)
  SEEDS = [
    Seed.new(fault: 'the size bound removed',
             anchor: '        decoded_size(Bytes) =< ?TRACES_BYTES orelse throw(too_large),',
             replacement: '        _ = decoded_size(Bytes),', failure: 'accepted_over_bound'),
    Seed.new(fault: "the workload's requests unchecked",
             anchor: 'events([#{op := Op} = Event | Events], [Op | Ops], Index) ->',
             replacement: 'events([#{op := Op} = Event | Events], [_ | Ops], Index) ->',
             failure: 'accepted_foreign_ops'),
    Seed.new(fault: 'the event shape unchecked',
             anchor: '#{index := Index, committed := 0, reply := Reply} when map_size(Event) =:= length(Keys) ->',
             replacement: '#{index := Index, reply := Reply} ->', failure: 'accepted_misshapen')
  ].freeze

  module_function

  def run(seed:)
    Erx::Generated.ensure(root: ROOT)
    reader = File.binread(File.join(ROOT, READER))
    output, status = fuzz(reader, seed: seed)
    abort(output) unless status.success? && output.match?(/^fuzz: \d+ rounds ok, \d+ accepted$/)
    SEEDS.each do |planted|
      raise "#{READER} has no anchor for #{planted.fault}" unless reader.scan(planted.anchor).one?

      output, status = fuzz(reader.sub(planted.anchor, planted.replacement), seed: seed)
      abort("#{planted.fault} passed:\n#{output}") if status.success? || !output.include?(planted.failure)
    end
    puts "the guest's traces are read within their bound and only as the host's workloads; #{SEEDS.size} seeded faults caught"
  end

  # In a directory of its own, which also takes the crash dump of a failed round.
  def fuzz(reader_text, seed:)
    Dir.mktmpdir('erx-f2fs-traces-fuzz') do |work|
      reader_path = File.join(work, File.basename(READER))
      File.binwrite(reader_path, reader_text)
      sources = [reader_path, *SOURCES.map { |source| File.join(ROOT, source) }]
      include = Erx::Generated.path('erlang/apps/erx/include', root: ROOT)
      Erx::FuzzWarm.compile(work: work, sources: sources, include: include)

      Open3.capture2e('gtimeout', '-k', '10', DEADLINE_SECONDS, ENV.fetch('ERX_ERL'), '-noshell', '-pa', work,
                      '-run', 'erx_f2fs_traces_fuzz', 'run', seed.to_s, '-s', 'init', 'stop',
                      chdir: work, stdin_data: '')
    end
  end
end

if $PROGRAM_NAME == __FILE__
  seed = 1
  OptionParser.new { |flags| flags.on('--seed N', Integer) { |value| seed = value } }.parse!
  ErxF2fsTracesFuzz.run(seed: seed)
end

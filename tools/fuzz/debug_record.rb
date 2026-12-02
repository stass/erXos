#!/usr/bin/env ruby
# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true
# erx-gate: fuzz timed

require 'optparse'
require 'stringio'
require 'tmpdir'
require_relative '../lib/erx/debug'
require_relative 'crash_frame'

# tools/erx debug over mutated crash records, raw and in their console frame
# (docs/design-debugger.md, "The host's debugger"). Every command a record
# serves either answers or is refused with Debug::Refusal, nothing else is
# raised, and every line printed is escaped text: no C0 or C1 control, no
# bidirectional override or other character of abi/terminal.txt's unsafe
# classes, and valid UTF-8, on standard output and standard error alike.
# Half the inputs are byte mutations of the seeds, which reach the reader's
# refusals; half are records built from random fields and sealed, raw or in
# a frame, which pass the check and reach the commands.
module Erx
  module DebugRecordFuzz
    FRAME = CrashFrame
    COMMANDS = ['report', 'help', 'show panic', 'cpus', 'regs', 'regs 1', 'regs 15', 'bt', 'bt 0', 'trace', 'trace 3',
                'log', 'log 1', 'x 0', 'threads', 'trace 0x99999999999999999'].freeze
    LENGTH_AT = CrashFrame.offset('erx_crash_brief', 'length')
    CRC_AT = CrashFrame.offset('erx_crash_brief', 'crc')

    module_function

    # Whether text holds what the line escape must not pass: invalid UTF-8, or a
    # character of its unsafe classes (abi/terminal.txt), whose ranges are sorted.
    def unsafe?(text)
      !text.valid_encoding? || text.each_codepoint.any? do |point|
        range = LineEscape::RANGES.bsearch { |_, high| high >= point }
        range && range.first <= point
      end
    end

    # A full record of a stop with the fields given: header values merged over
    # a panic on CPU leader, entries for cpus (a hash per CPU of its state's
    # name and words), the leader's registers and backtrace, the trace tail's
    # records (hashes of erx_trace_record's fields) and the text. Every size
    # and offset is the ABI file's; length and CRC are computed.
    def stop_record(cpus:, trace:, text:, cause: :panic, leader: 0, frames: [], regs: nil, header: {})
      regs ||= { 'gpr' => Array.new(31) { |index| 0x1000 + index }, 'sp' => 0xffff_0000_0010_0000,
                 'pc' => frames.first || 0, 'state' => 0x3c5 }
      fields = { 'header' => header_fields(cause: cause, leader: leader, ncpus: cpus.size, nframes: frames.size, header: header),
                 'regs' => regs, 'frames' => pad(frames, FRAME::FRAMES_MAX, 0),
                 'cpus' => pad(cpus.each_with_index.map { |entry, index| cpu_fields(entry, index) }, FRAME::CPU_ENTRIES, cpu_fields({}, 0, empty: true)),
                 'trace' => pad(trace.map { |entry| trace_fields(entry) }, FRAME::TRACE_RECORDS, trace_fields({}, empty: true)) }
      seal(FRAME::CODEC.encode_layout('erx_crash_record', fields) + text.b)
    end

    # bytes with its length field and CRC rewritten to cover what it holds.
    def seal(bytes)
      record = bytes.b.dup
      record[LENGTH_AT, 4] = [record.bytesize].pack('L<') if record.bytesize >= FRAME::CRC_START
      record[CRC_AT, 4] = [FRAME.crc32c(record.byteslice(FRAME::CRC_START..))].pack('L<') if record.bytesize >= FRAME::CRC_START
      record
    end

    def header_fields(cause:, leader:, ncpus:, nframes:, header:)
      { 'magic' => FRAME::CODEC.constant('crash_magic'), 'version' => FRAME::CODEC.constant('crash_version'),
        'length' => 0, 'crc' => 0, 'form' => FRAME::FORMS.fetch('full'), 'cause' => FRAME::CAUSE.fetch(cause),
        'cpu' => leader, 'uptime_ns' => 5_000_000, 'since_pet_ns' => 100, 'build_id' => 'BUILDID8', 'flags' => 0,
        'boot_value' => FRAME::VALUE_UNKNOWN, 'boot_slot' => FRAME::SLOT_NONE, 'nframes' => nframes, 'ncpus' => ncpus,
        'fault' => CrashFrameFuzz::NO_FAULT }.merge(header)
    end
    private_class_method :header_fields

    def cpu_fields(entry, index, empty: false)
      words = FRAME::REGISTER_WORDS.to_h { |word| [word, entry.fetch(word, 0)] }
      state = empty ? 0 : FRAME::CODEC.member('stop_cpu_state', entry.fetch('state'))
      { 'cpu' => empty ? 0 : index, 'state' => state, **words }
    end
    private_class_method :cpu_fields

    def trace_fields(entry, empty: false)
      return { 'seq' => 0, 'time_ns' => 0, 'event' => 0, 'cpu' => 0, 'flags' => 0, 'thread' => 0, 'space' => 0, 'arg' => [0, 0, 0] } if empty

      { 'seq' => 2 * entry.fetch('index') + 2, 'time_ns' => entry.fetch('time_ns'),
        'event' => event_value(entry.fetch('event', 'switch')), 'cpu' => entry.fetch('cpu'),
        'flags' => 0, 'thread' => entry.fetch('thread', 0), 'space' => entry.fetch('space', 0), 'arg' => entry.fetch('arg', [0, 0, 0]) }
    end
    private_class_method :trace_fields

    def event_value(event) = event.is_a?(Integer) ? event : FRAME::CODEC.member('trace_event', event)
    private_class_method :event_value

    def pad(list, size, filler) = list + Array.new(size - list.size, filler)
    private_class_method :pad

    def seed_record
      stop_record(leader: 1, frames: [0xffff_0000_0008_1234, 0xffff_0000_0008_0100],
                  cpus: [{ 'state' => 'stopped', 'pc' => 0xffff_0000_0008_2000, 'sp' => 0xffff_0000_0011_0000 },
                         { 'state' => 'leader', 'pc' => 0xffff_0000_0008_1234 },
                         { 'state' => 'waiting', 'pc' => 0xffff_0000_0008_3000, 'aux' => 0xffff_0000_00de_ad00 },
                         { 'state' => 'unanswered' }],
                  trace: [{ 'cpu' => 0, 'index' => 3, 'time_ns' => 10 }, { 'cpu' => 0, 'index' => 6, 'time_ns' => 40 },
                          { 'cpu' => 1, 'index' => 0, 'time_ns' => 20, 'event' => 'park', 'arg' => [1, 2, 0] }],
                  text: "panic: seeded\nsecond line\n")
    end

    def seeds
      record = seed_record
      [record, CrashFrameFuzz.frame_of(record), "boot\n#{CrashFrameFuzz.frame_of(record)}", "\x7fELF#{"\0" * 60}"]
    end

    # A byte mutation of a seed, or a record of random fields, raw or framed.
    def mutate(bytes, random)
      return mutate_bytes(bytes, random) if random.rand(2).zero?

      record = random_record(random)
      random.rand(2).zero? ? record : CrashFrameFuzz.frame_of(record)
    end

    # A record the check passes, of random fields: any cause, any CPU leading,
    # up to sixteen entries in any state and a census of up to the CPU limit,
    # registers and frames, a tail of random events, flags and gaps, and text.
    def random_record(random)
      word = -> { random.rand(2**64) }
      states = FRAME::STATES.values
      cpus = Array.new(random.rand(0..FRAME::CPU_ENTRIES)) do
        state = states.sample(random: random)
        words = FRAME::WITH_REGISTERS.include?(FRAME::CODEC.member('stop_cpu_state', state)) ? FRAME::REGISTER_WORDS.to_h { |name| [name, word.call] } : {}
        { 'state' => state, **words }
      end
      rings = (0...FRAME::CPU_LIMIT).to_a.sample(random.rand(0..4), random: random).sort
      trace = rings.flat_map do |cpu|
        (0..40).to_a.sample(random.rand(1..8), random: random).sort.map do |index|
          { 'cpu' => cpu, 'index' => index, 'time_ns' => word.call, 'event' => trace_event(random), 'thread' => word.call,
            'space' => word.call, 'arg' => [word.call, word.call, word.call] }
        end
      end
      cause = FRAME::CAUSE.keys.sample(random: random)
      frames = cause == :panic ? Array.new(random.rand(0..FRAME::FRAMES_MAX)) { word.call } : []
      keeps = FRAME::REGISTER_CAUSES.include?(FRAME::CAUSE.fetch(cause))
      regs = { 'gpr' => Array.new(31) { keeps ? word.call : 0 }, 'sp' => keeps ? word.call : 0, 'pc' => keeps ? word.call : 0, 'state' => keeps ? word.call : 0 }
      fault = cause == :fault ? { 'kind' => FRAME::FAULT_KINDS.sample(random: random), 'addr' => word.call } : {}
      fault = { 'kind' => FRAME::FAULT_EXIT } if cause == :halt
      stop_record(cause: cause, leader: random.rand(FRAME::CPU_LIMIT), cpus: cpus, regs: regs, trace: trace.first(FRAME::TRACE_RECORDS),
                  frames: frames, text: Array.new(random.rand(0..3)) { 'x' * random.rand(0..90) }.join("\n"),
                  header: { 'ncpus' => cpus.size == FRAME::CPU_ENTRIES ? random.rand(cpus.size..FRAME::CPU_LIMIT) : cpus.size,
                            'fault' => CrashFrameFuzz::NO_FAULT.merge(fault) })
    end

    # A trace event's name, or now and then a value outside the enum.
    def trace_event(random) = random.rand(4).zero? ? random.rand(2**32) : FRAME::TRACE_EVENTS.values.sample(random: random)

    def mutate_bytes(bytes, random)
      result = bytes.b.dup
      random.rand(1..4).times do
        next if result.empty?

        case random.rand(3)
        when 0 then result.setbyte(random.rand(result.bytesize), random.rand(256))
        when 1 then result = result.byteslice(0, random.rand(result.bytesize))
        else result.insert(random.rand(result.bytesize), ["\e[31m", "\u202e", "\xc2\x9b", "\n", "\xff"].sample(random: random).b)
        end
      end
      raw = result.start_with?(Debug::RECORD_MAGIC)
      raw && random.rand(2).zero? ? seal(result) : result
    end

    # Runs every command over bytes as a target; raises on a broken promise.
    def exercise(bytes)
      Dir.mktmpdir('debug-fuzz') do |directory|
        path = File.join(directory, 'target')
        File.binwrite(path, bytes)
        COMMANDS.each do |command|
          out = StringIO.new
          err = StringIO.new
          Debug.run(['-n', path, *command.split], out: out, err: err)
          (out.string + err.string).each_line do |line|
            text = line.chomp
            raise Error, "debug #{command} printed an unescaped line" if unsafe?(text)
          end
        end
      end
    end

    def run(seconds:, seed:)
      random = Random.new(seed)
      initial = seeds
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + seconds
      count = 0
      while Process.clock_gettime(Process::CLOCK_MONOTONIC) < deadline
        exercise(mutate(initial.sample(random: random), random))
        count += 1
      end
      count
    end
  end
end

if $PROGRAM_NAME == __FILE__
  options = { seconds: 3, seed: 1 }
  OptionParser.new do |arguments|
    arguments.on('--seconds N', Integer) { |value| options[:seconds] = value }
    arguments.on('--seed N', Integer) { |value| options[:seed] = value }
  end.parse!(ARGV)
  raise OptionParser::InvalidArgument, 'budget of 1..60 seconds' unless options[:seconds].between?(1, 60)

  puts "debug record commands: #{Erx::DebugRecordFuzz.run(**options)} inputs"
end

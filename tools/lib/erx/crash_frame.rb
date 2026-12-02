# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require_relative 'generated_abi'
require_relative 'runner'

module Erx
  # The harness's reader of the crash frame in a guest's serial log
  # (docs/design-kernel.md, "The root task"). Written apart from the C reader
  # in kernel/core/crash_read.c, and checked against it case by case, so a
  # disagreement is a bug in one of them.
  #
  # Every byte of the log is untrusted. The header line bounds the record
  # before a payload line is read, every refusal is a status and a reason, and
  # nothing here raises on any log. Only report makes text for a terminal, and
  # it passes everything through Terminal.escape.
  module CrashFrame
    SCHEMA = ABI::Generated::SCHEMA
    CODEC = ABI::Generated::CODEC

    BEGIN_MARKER = CODEC.fixed_bytes('crash_frame_begin').b.freeze
    # The end path's last line after the frame of an end nobody asked for, a root fault
    # or a missed pet: those reset the machine (docs/design-fiasco.md, "The end path").
    RESET_LINE = /erx: end reset\r*\n\z/n
    END_MARKER = CODEC.fixed_bytes('crash_frame_end').b.freeze
    LINE_CHARS = CODEC.constant('crash_frame_line')
    LINE_BYTES = LINE_CHARS / 4 * 3
    CRASH_SIZE = CODEC.constant('crash_size')
    CPU_LIMIT = CODEC.constant('cpu_limit')
    BRIEF_SIZE = CODEC.layout_size('erx_crash_brief')
    RECORD_SIZE = CODEC.layout_size('erx_crash_record')
    REGS_SIZE = CODEC.layout_size('erx_regs')
    # What a report keeps of a frame that failed: a frame's own lines fit, and
    # a line that is not one cannot make the report grow with the log.
    KEPT_BYTES_MAX = 2 * CRASH_SIZE + 1024

    FORMS = { 'brief' => CODEC.member('crash_form', 'brief'), 'full' => CODEC.member('crash_form', 'full') }.freeze
    CAUSE = %w[fault halt watchdog panic].to_h { |name| [name.to_sym, CODEC.member('crash_cause', name)] }.freeze
    FAULT_KINDS = SCHEMA.types.fetch('fault_kind').members.values.freeze
    FAULT_EXIT = CODEC.member('fault_kind', 'exit')
    SLOT_NONE = CODEC.member('boot_slot', 'none')
    SLOTS = [CODEC.member('boot_slot', 'a'), CODEC.member('boot_slot', 'b')].freeze
    VALUE_UNKNOWN = CODEC.member('boot_value', 'unknown')
    VALUES_WITH_SLOT = [CODEC.member('boot_value', 'normal'), CODEC.member('boot_value', 'trial')].freeze
    # A CPU's stop state by value, and the states a reader has registers for
    # (docs/design-debugger.md, "CPU stop states").
    STATES = SCHEMA.types.fetch('stop_cpu_state').members.invert.freeze
    WITH_REGISTERS = SCHEMA.types.fetch('stop_cpu_state').attributes.fetch('registers')
                            .map { |name| CODEC.member('stop_cpu_state', name) }.freeze
    CPU_ENTRIES = CODEC.constant('crash_cpus')
    CPU_SIZE = CODEC.layout_size('erx_crash_cpu')
    # An entry's words past its number and state, which only a state with registers sets.
    REGISTER_WORDS = (SCHEMA.types.fetch('erx_crash_cpu').fields.map(&:name) - %w[cpu state]).freeze
    TRACE_RECORDS = CODEC.constant('crash_trace_records')
    TRACE_SIZE = CODEC.layout_size('erx_trace_record_wire')
    TRACE_EVENTS = SCHEMA.types.fetch('trace_event').members.invert.freeze
    # The header's flags: every bit crash_flags declares, and the one that says the boot's
    # kernel trace rings did not record.
    FLAGS = SCHEMA.types.fetch('crash_flags').members
    FLAGS_KNOWN = CODEC.constant('crash_flags_known')
    TRACE_NONE = FLAGS.fetch('trace_none')

    # A field's offset from the generated schema, never a copied number.
    def self.offset(layout, field)
      SCHEMA.types.fetch(layout).fields.find { |member| member.name == field }.offset
    end

    # The causes whose full record keeps the leader's registers; every other cause's are zero.
    REGISTER_CAUSES = [CAUSE.fetch(:fault), CAUSE.fetch(:panic)].freeze
    CRC_START = offset('erx_crash_brief', 'crc') + 4
    REGS_OFFSET = offset('erx_crash_record', 'regs')
    FRAMES_OFFSET = offset('erx_crash_record', 'frames')
    CPUS_OFFSET = offset('erx_crash_record', 'cpus')
    TRACE_OFFSET = offset('erx_crash_record', 'trace')
    FRAMES_MAX = (CPUS_OFFSET - FRAMES_OFFSET) / 8

    # status is :absent, :valid, :truncated or :corrupt; reason says why, and
    # check which test a record failed. record and text are set only when
    # valid. lines are the frame's lines as the log held them, unescaped.
    Result = Data.define(:status, :reason, :check, :length, :record, :text, :lines)
    Line = Data.define(:text, :next_offset, :terminated)
    Header = Data.define(:form, :length)
    Body = Data.define(:reason, :cursor, :record)
    TRUNCATING = %i[cut early_end].freeze

    CRC_TABLE = (0..255).map do |byte|
      8.times.reduce(byte) { |crc, _| crc.odd? ? (crc >> 1) ^ 0x82f63b78 : crc >> 1 }
    end.freeze

    module_function

    def crc32c(bytes)
      bytes.each_byte.reduce(0xffffffff) { |crc, byte| CRC_TABLE[(crc ^ byte) & 0xff] ^ (crc >> 8) } ^ 0xffffffff
    end

    # Reads the first frame of log. after, when given, is the banner: only
    # lines after the first line that holds it are looked at.
    def read(log, after: nil)
      bytes = log.b
      start = banner_end(bytes, after)
      return absent if start.nil?

      cursor = start
      while cursor < bytes.bytesize
        line = line_at(bytes, cursor)
        return read_frame(bytes, line, cursor) if header_line?(line.text)

        cursor = line.next_offset
      end
      absent
    end

    # A record's bytes alone, as a file holds them: valid only when the check
    # passes and the record ends where its length says.
    def read_record(bytes)
      bytes = bytes.b
      failed = check(bytes)
      failed = :length if failed == :ok && CODEC.decode_layout('erx_crash_brief', bytes, prefix: true).fetch('length') != bytes.bytesize
      unless failed == :ok
        return Result.new(status: :corrupt, reason: :record, check: failed, length: bytes.bytesize, record: nil, text: nil,
                          lines: [].freeze)
      end

      Result.new(status: :valid, reason: nil, check: :ok, length: bytes.bytesize, record: decode_valid(bytes),
                 text: text_of(bytes), lines: [].freeze)
    end

    # The first thing wrong with a record, as a symbol; :ok when nothing is.
    # The order and the rules are the design's, as erx_crash_check has them.
    def check(bytes)
      return :short if bytes.bytesize < BRIEF_SIZE

      header = CODEC.decode_layout('erx_crash_brief', bytes, prefix: true)
      framing(header, bytes.bytesize) || crc_check(header, bytes) || fields(header, bytes) || body(header, bytes) || :ok
    end

    # Lines for a terminal, each one already escaped: the record's fields, a
    # line for each CPU entry, the trace tail or "kernel trace rings did not record" for a boot whose rings
    # were off, the text, and a failed frame's own lines.
    def report(result)
      head = ["crash frame: #{result.status}#{" (#{result.reason})" if result.reason}" \
              "#{" check #{result.check}" if result.check}"]
      record = result.record || {}
      fields = record.except('cpus', 'trace').map { |name, value| "#{name}: #{value}" }
      cpus = record.fetch('cpus', []).map { |entry| cpu_line(entry) }
      trace = record.fetch('trace', []).map { |entry| trace_line(entry) }
      trace = ['kernel trace rings did not record'] if (record.fetch('flags', 0) & TRACE_NONE) != 0
      text = (result.text || '').split("\n", -1)
      kept = result.status == :valid ? [] : result.lines
      [*head, *fields, *cpus, *trace, *text, *kept].map { |line| Terminal.escape(line) }
    end

    # A tail record's index in its CPU's ring: seq is twice the index plus two, so even and nonzero.
    def trace_index(entry) = entry.fetch('seq') / 2 - 1

    # A record of a checked trace tail: its CPU, its index in its ring, its time and its event.
    def trace_line(entry)
      event = TRACE_EVENTS.fetch(entry.fetch('event'), entry.fetch('event'))
      format('trace cpu %<cpu>d index %<index>d time_ns %<time>d %<event>s', cpu: entry.fetch('cpu'),
                                                                            index: trace_index(entry),
                                                                            time: entry.fetch('time_ns'), event: event)
    end
    private_class_method :trace_line

    # A checked entry: its CPU, its state's name and the words its state has.
    def cpu_line(entry)
      words = WITH_REGISTERS.include?(entry.fetch('state')) ? REGISTER_WORDS.map { |word| format('%s 0x%x', word, entry.fetch(word)) } : []
      ["cpu #{entry.fetch('cpu')}: #{STATES.fetch(entry.fetch('state'))}", *words].join(' ')
    end
    private_class_method :cpu_line

    def banner_end(bytes, banner)
      return 0 if banner.nil?

      index = bytes.index(banner.b)
      return nil if index.nil?

      newline = bytes.index("\n", index)
      newline.nil? ? bytes.bytesize : newline + 1
    end
    private_class_method :banner_end

    def absent = Result.new(status: :absent, reason: nil, check: nil, length: 0, record: nil, text: nil, lines: [].freeze)
    private_class_method :absent

    def line_at(bytes, cursor)
      newline = bytes.index("\n", cursor)
      return Line.new(text: bytes.byteslice(cursor..), next_offset: bytes.bytesize, terminated: false) if newline.nil?

      text = bytes.byteslice(cursor, newline - cursor)
      text = text.byteslice(0, text.bytesize - 1) if text.end_with?("\r")
      Line.new(text: text, next_offset: newline + 1, terminated: true)
    end
    private_class_method :line_at

    def header_line?(text) = text == BEGIN_MARKER || text.start_with?("#{BEGIN_MARKER} ")
    private_class_method :header_line?

    # Refuses what the frame's rules do not allow before any payload is read:
    # a Header, or nil.
    def parse_header(text)
      match = /\A#{Regexp.escape(BEGIN_MARKER)} (brief|full) (0|[1-9][0-9]{0,4})\z/n.match(text)
      return nil if match.nil?

      length = match[2].to_i
      legal = match[1] == 'brief' ? length == BRIEF_SIZE : length.between?(RECORD_SIZE, CRASH_SIZE)
      legal ? Header.new(form: FORMS.fetch(match[1]), length: length) : nil
    end
    private_class_method :parse_header

    def read_frame(bytes, line, start)
      return refusal(bytes, start, line.next_offset, :cut) unless line.terminated

      header = parse_header(line.text)
      return refusal(bytes, start, line.next_offset, :header) if header.nil?

      body = read_body(bytes, line.next_offset, header.length)
      return refusal(bytes, start, body.cursor, body.reason, length: header.length) if body.reason

      failed = record_check(body.record, header)
      return refusal(bytes, start, body.cursor, :record, length: header.length, check: failed) unless failed == :ok

      Result.new(status: :valid, reason: nil, check: :ok, length: header.length, record: decode_valid(body.record),
                 text: text_of(body.record), lines: [].freeze)
    end
    private_class_method :read_frame

    def refusal(bytes, start, finish, reason, length: 0, check: nil)
      kept = bytes.byteslice(start, [finish - start, KEPT_BYTES_MAX].min).lines.map(&:freeze).freeze
      Result.new(status: TRUNCATING.include?(reason) ? :truncated : :corrupt, reason: reason, check: check, length: length,
                 record: nil, text: nil, lines: kept)
    end
    private_class_method :refusal

    # The payload lines and the end line.
    def read_body(bytes, cursor, length)
      record = String.new(capacity: length, encoding: Encoding::BINARY)
      ((length + LINE_BYTES - 1) / LINE_BYTES).times do |index|
        line = line_at(bytes, cursor)
        cursor = line.next_offset
        raw = [length - index * LINE_BYTES, LINE_BYTES].min
        reason = payload_reason(line, raw)
        return Body.new(reason: reason, cursor: cursor, record: nil) if reason

        decoded = decode(line.text, raw)
        return Body.new(reason: :base64, cursor: cursor, record: nil) if decoded.nil?

        record << decoded
      end
      line = line_at(bytes, cursor)
      Body.new(reason: end_reason(line), cursor: line.next_offset, record: record)
    end
    private_class_method :read_body

    def payload_reason(line, raw)
      return :cut unless line.terminated
      return :early_end if line.text == END_MARKER
      return :second_header if header_line?(line.text)

      line.text.bytesize == (raw + 2) / 3 * 4 ? nil : :line_length
    end
    private_class_method :payload_reason

    def end_reason(line)
      return :cut unless line.terminated
      return :second_header if header_line?(line.text)

      line.text == END_MARKER ? nil : :no_end
    end
    private_class_method :end_reason

    # Strict base64 of exactly raw bytes, or nil.
    def decode(text, raw)
      decoded = text.unpack1('m0')
      decoded.bytesize == raw ? decoded : nil
    rescue ArgumentError
      nil
    end
    private_class_method :decode

    # The record's check, and that its own form and length equal the frame's.
    def record_check(record, header)
      failed = check(record)
      return failed unless failed == :ok

      fields = CODEC.decode_layout('erx_crash_brief', record, prefix: true)
      return :form unless fields.fetch('form') == header.form

      fields.fetch('length') == header.length ? :ok : :length
    end
    private_class_method :record_check

    def decode_valid(record)
      return CODEC.decode_layout('erx_crash_brief', record, prefix: true) if record.bytesize == BRIEF_SIZE

      full = CODEC.decode_layout('erx_crash_record', record, prefix: true)
      header = full.fetch('header')
      cpus = full.fetch('cpus').first([header.fetch('ncpus'), CPU_ENTRIES].min)
      trace = full.fetch('trace').reject { |entry| entry.fetch('seq').zero? }
      header.merge('regs' => full.fetch('regs'), 'frames' => full.fetch('frames'), 'cpus' => cpus, 'trace' => trace).freeze
    end
    private_class_method :decode_valid

    def text_of(record)
      record.bytesize > RECORD_SIZE ? record.byteslice(RECORD_SIZE..).freeze : ''
    end
    private_class_method :text_of

    def framing(header, available)
      return :magic unless header.fetch('magic') == CODEC.constant('crash_magic')
      return :version unless header.fetch('version') == CODEC.constant('crash_version')

      length = header.fetch('length')
      case header.fetch('form')
      when FORMS.fetch('brief') then return :length unless length == BRIEF_SIZE
      when FORMS.fetch('full') then return :length unless length.between?(RECORD_SIZE, CRASH_SIZE)
      else return :form
      end
      length > available ? :short : nil
    end
    private_class_method :framing

    def crc_check(header, bytes)
      covered = bytes.byteslice(CRC_START, header.fetch('length') - CRC_START)
      crc32c(covered) == header.fetch('crc') ? nil : :crc
    end
    private_class_method :crc_check

    def boot_pair?(value, slot)
      return slot == SLOT_NONE if value == VALUE_UNKNOWN

      VALUES_WITH_SLOT.include?(value) && SLOTS.include?(slot)
    end
    private_class_method :boot_pair?

    def fields(header, bytes)
      return :flags unless (header.fetch('flags') & ~FLAGS_KNOWN).zero?

      cause = header.fetch('cause')
      return :cause unless CAUSE.value?(cause)
      return :cpu unless header.fetch('cpu') < CPU_LIMIT
      return :boot unless boot_pair?(header.fetch('boot_value'), header.fetch('boot_slot'))

      full = header.fetch('form') == FORMS.fetch('full')
      ncpus = header.fetch('ncpus')
      return :ncpus if ncpus > CPU_LIMIT || (ncpus != 0 && !full)

      nframes = header.fetch('nframes')
      return :nframes if nframes > FRAMES_MAX || (nframes != 0 && !(full && cause == CAUSE.fetch(:panic)))

      fault_fits?(cause, header.fetch('fault')) ? nil : :fault
    end
    private_class_method :fields

    def fault_fits?(cause, fault)
      case cause
      when CAUSE.fetch(:fault) then FAULT_KINDS.include?(fault.fetch('kind'))
      when CAUSE.fetch(:halt) then fault.fetch('kind') == FAULT_EXIT
      when CAUSE.fetch(:watchdog) then fault.values.all?(&:zero?)
      else true
      end
    end
    private_class_method :fault_fits?

    def body(header, bytes)
      return nil unless header.fetch('form') == FORMS.fetch('full')

      cause = header.fetch('cause')
      unless REGISTER_CAUSES.include?(cause)
        return :regs unless zero?(bytes.byteslice(REGS_OFFSET, REGS_SIZE))
      end
      unused = FRAMES_OFFSET + header.fetch('nframes') * 8
      return :frames unless zero?(bytes.byteslice(unused, CPUS_OFFSET - unused))
      return :cpus unless cpus_fit?(bytes, header.fetch('ncpus'))
      return :trace unless trace_fits?(bytes, none: (header.fetch('flags') & TRACE_NONE) != 0)

      text = bytes.byteslice(RECORD_SIZE, header.fetch('length') - RECORD_SIZE)
      text.match?(/\A[\x20-\x7e\n]*\z/n) ? nil : :text
    end
    private_class_method :body

    # Each of the first ncpus entries is its own CPU's, in a state of the enum,
    # with no word its state does not have; every entry past them is zero.
    def cpus_fit?(bytes, ncpus)
      CPU_ENTRIES.times.all? do |index|
        raw = bytes.byteslice(CPUS_OFFSET + index * CPU_SIZE, CPU_SIZE)
        index < ncpus ? entry_fits?(CODEC.decode_layout('erx_crash_cpu', raw), index) : zero?(raw)
      end
    end
    private_class_method :cpus_fit?

    # The trace tail's order, as erx_crash_check has it: no record after an
    # empty slot; each with an even, nonzero seq and a CPU below the limit; and
    # each after the one before in CPU order and, within one CPU, oldest first.
    # A boot whose rings did not record (none, the header's trace_none) has no tail.
    def trace_fits?(bytes, none:)
      slots = TRACE_RECORDS.times.map { |index| bytes.byteslice(TRACE_OFFSET + index * TRACE_SIZE, TRACE_SIZE) }
      used = slots.take_while { |raw| !zero?(raw) }
      return false unless slots.drop(used.size).all? { |raw| zero?(raw) }
      return used.empty? if none

      keys = used.map { |raw| CODEC.decode_layout('erx_trace_record_wire', raw).values_at('cpu', 'seq') }
      keys.all? { |cpu, seq| seq.positive? && seq.even? && cpu < CPU_LIMIT } &&
        keys.each_cons(2).all? { |before, after| (before <=> after).negative? }
    end
    private_class_method :trace_fits?

    def entry_fits?(entry, index)
      return false unless entry.fetch('cpu') == index && STATES.key?(entry.fetch('state'))

      WITH_REGISTERS.include?(entry.fetch('state')) || REGISTER_WORDS.all? { |word| entry.fetch(word).zero? }
    end
    private_class_method :entry_fits?

    def zero?(bytes) = bytes.each_byte.all?(&:zero?)
    private_class_method :zero?
  end
end

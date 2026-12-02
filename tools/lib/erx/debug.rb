# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require_relative 'crash_frame'
require_relative 'line_escape'
require_relative 'runner'

module Erx
  # tools/erx debug [-n] TARGET [COMMAND [ARGUMENT...]] (docs/design-debugger.md,
  # "The host's debugger"): opens one target and runs one command, report when
  # none is given, or with - for the command one command a line of standard
  # input. The target is a file: a crash record's bytes, a console log that
  # holds its crash frame, or a memory image, told apart by the first bytes.
  # This build reads crash records; a memory image, a console, a stub and a
  # recorded run are refused as unsupported targets.
  #
  # Every byte of a target is untrusted. CrashFrame reads and checks the
  # record before any command sees it, a command that needs what the target
  # lacks is refused with the need named, and every line printed passes
  # through LineEscape in run, the one place output is written.
  module Debug
    # A refusal of a target or a command. lines, when given, are what the
    # target said of itself (a refused frame's report), printed before it.
    class Refusal < Error
      attr_reader :lines

      def initialize(message, lines: [])
        @lines = lines
        super(message)
      end
    end

    # A command: its name, the other names it answers to (FreeBSD ddb's), its
    # arguments as help shows them, how many it takes at most, what it needs of
    # a target and its line of help.
    Command = Data.define(:name, :aliases, :usage, :arity, :need, :help)
    NEEDS = { nothing: 'nothing', cpus: 'CPUs', memory: 'memory', control: 'control', time: 'time',
              held: 'a held board' }.freeze

    def self.command(name, need, help, usage: '', arity: 0, aliases: []) =
      Command.new(name: name, aliases: aliases, usage: usage, arity: arity, need: need, help: help)

    COMMANDS = [
      command('report', :cpus, 'the cause, message and build; each CPU; the leader\'s registers and backtrace; the trace and the text'),
      command('help', :nothing, 'the commands, a line each'),
      command('show panic', :cpus, 'the cause, the message, the build and the leader\'s CPU'),
      command('cpus', :cpus, 'each CPU: number, state, program counter, stack pointer and a waiting CPU\'s lock'),
      command('regs', :cpus, 'one CPU\'s registers, the leader\'s when none is named', usage: '[CPU]', arity: 1,
                                                                                     aliases: ['show registers']),
      command('bt', :cpus, 'a backtrace, the leader\'s when no CPU is named', usage: '[CPU]', arity: 1, aliases: ['where']),
      command('threads', :memory, 'every thread the kernel\'s image holds, a line each', aliases: ['show threads']),
      command('thread', :memory, 'one thread, with its saved registers', usage: 'ID', arity: 1, aliases: ['show thread']),
      command('inspect', :memory, 'the record of an inspection path', usage: 'PATH', arity: 1),
      command('export', :memory, 'every path the walkers answer, a file each', usage: 'DIRECTORY', arity: 1),
      command('log', :memory, 'the last lines of the kernel log, from a crash record its text', usage: '[N]', arity: 1,
                                                                                                aliases: ['show msgbuf']),
      command('trace', :memory, 'the last trace records of every CPU, merged by time', usage: '[N]', arity: 1),
      command('print', :memory, 'memory as a type of the bundle', usage: 'TYPE ADDRESS', arity: 2),
      command('list', :memory, 'a linked list of a type through a field', usage: 'TYPE ADDRESS FIELD [N]', arity: 4),
      command('x', :memory, 'COUNT units of memory in hexadecimal', usage: '[/bhlg] ADDRESS[,COUNT]', arity: 1),
      command('whatis', :memory, 'what an address is', usage: 'ADDRESS', arity: 1),
      command('audit', :memory, 'every row of every kind, checked against the schema'),
      command('save', :memory, 'every page read at this moment, as a memory image', usage: 'FILE', arity: 1),
      command('stop', :control, 'stop the whole machine'),
      command('continue', :control, 'resume the whole machine'),
      command('detach', :control, 'leave the stub'),
      command('break', :control, 'a hardware breakpoint', usage: 'ADDRESS', arity: 1),
      command('watch', :control, 'a hardware watchpoint', usage: 'ADDRESS LENGTH read|write|access', arity: 3),
      command('delete', :control, 'remove a breakpoint or watchpoint', usage: 'N', arity: 1),
      command('now', :time, 'the instruction count of this moment'),
      command('at', :time, 'move to an instruction count', usage: 'COUNT', arity: 1),
      command('back', :time, 'run backwards to the last break or watch'),
      command('when', :time, 'run backwards to the last write of a range', usage: 'ADDRESS LENGTH', arity: 2),
      command('reset', :held, 'end a held machine, which resets', usage: 'TOKEN', arity: 1)
    ].freeze
    # Each name a command answers to, as its words.
    BY_WORDS = COMMANDS.flat_map { |entry| [entry.name, *entry.aliases].map { |name| [name.split, entry] } }.to_h.freeze
    # x takes its unit size after a slash, as ddb's does.
    UNIT_SIZE = %r{\Ax/[bhlg]\z}

    RECORD_MAGIC = [CrashFrame::CODEC.constant('crash_magic')].pack('Q<').freeze
    IMAGE_MAGIC = "\x7fELF".b.freeze
    # A console log longer than this is not read: a QEMU run's serial log is far shorter.
    TARGET_BYTES_MAX = 64 * 1024 * 1024
    USAGE = 'usage: tools/erx debug [-n] FILE [COMMAND [ARGUMENT...] | -]'

    module_function

    # Runs tools/erx debug with arguments; the exit status.
    def run(arguments, out: $stdout, err: $stderr, input: $stdin)
      numeric = arguments.first == '-n'
      path, *words = numeric ? arguments.drop(1) : arguments
      target = open_target(path)
      emit(out, ["target: #{target.name}"])
      commands = words == ['-'] ? input.each_line.lazy.map(&:split).reject(&:empty?) : [words.empty? ? ['report'] : words]
      commands.map { |command| run_one(target, command, numeric: numeric, out: out, err: err) }.to_a.all? ? 0 : 1
    rescue Refusal => error
      emit(out, error.lines)
      err.puts(Terminal.escape(error.message))
      1
    rescue SystemCallError => error
      err.puts(Terminal.escape(error.message))
      1
    end

    def run_one(target, words, numeric:, out:, err:)
      emit(out, answer(target, words, numeric: numeric))
      true
    rescue Refusal => error
      err.puts(Terminal.escape(error.message))
      false
    end
    private_class_method :run_one

    # The one writer of the tool's output: every line through the line escape.
    def emit(out, lines) = lines.each { |line| out.puts(LineEscape.escape(line)) }
    private_class_method :emit

    def open_target(path)
      raise Refusal, USAGE if path.nil? || path == '-'
      raise Refusal, "#{path}: consoles, stubs and recorded runs are unsupported targets of this tool" if path.start_with?('--')

      bytes = File.open(path, 'rb') { |file| file.read(TARGET_BYTES_MAX + 1) } || ''.b
      raise Refusal, "#{path}: longer than #{TARGET_BYTES_MAX} bytes" if bytes.bytesize > TARGET_BYTES_MAX
      raise Refusal, "#{path}: a memory image, an unsupported target: this tool reads crash records" if bytes.start_with?(IMAGE_MAGIC)

      result = bytes.start_with?(RECORD_MAGIC) ? CrashFrame.read_record(bytes) : CrashFrame.read(bytes)
      unless result.status == :valid
        detail = [result.reason, result.check].compact.join(' check ')
        raise Refusal.new("#{path}: no valid crash record: #{result.status}#{" (#{detail})" unless detail.empty?}",
                          lines: result.lines.map(&:chomp))
      end
      RecordTarget.new(name: "crash record #{path}", record: result.record, text: result.text)
    end
    private_class_method :open_target

    def answer(target, words, numeric:)
      raise Refusal, 'a command word is not valid UTF-8' unless words.all?(&:valid_encoding?)

      command, arguments = lookup(words)
      if arguments.size > command.arity
        raise Refusal, "#{command.name} takes #{command.arity.zero? ? 'no' : "at most #{command.arity}"} argument#{'s' unless command.arity == 1}"
      end

      return help_lines if command.name == 'help'

      target.answer(command, arguments, numeric: numeric)
    end
    private_class_method :answer

    # The command words name and the arguments after them; a refusal for an unknown name.
    def lookup(words)
      head = words.first.match?(UNIT_SIZE) ? ['x'] : words.first(1)
      two = BY_WORDS[words.first(2)]
      return [two, words.drop(2)] if two && words.size >= 2

      one = BY_WORDS[head]
      raise Refusal, "unknown command: #{words.first}" if one.nil?

      [one, words.drop(1)]
    end
    private_class_method :lookup

    def help_lines
      COMMANDS.map do |entry|
        also = entry.aliases.empty? ? '' : " (also #{entry.aliases.join(', ')})"
        "#{[entry.name, entry.usage].reject(&:empty?).join(' ')}: #{entry.help}#{also}; needs #{NEEDS.fetch(entry.need)}"
      end
    end
    private_class_method :help_lines

    # A decimal number, or hexadecimal after 0x, at most max; a refusal names what for.
    def number(word, max:, what:, min: 0)
      match = /\A(?:0x(\h{1,16})|(\d{1,20}))\z/.match(word)
      raise Refusal, "#{what}: not a number: #{word}" if match.nil?

      value = match[1] ? match[1].hex : match[2].to_i
      raise Refusal, "#{what} #{word} is outside #{min}..#{max}" unless value.between?(min, max)

      value
    end

    # One crash record, checked: the commands it serves, from what it holds.
    class RecordTarget
      SCHEMA = CrashFrame::SCHEMA
      # Each command a record serves, with what answers it from the command's
      # arguments and whether addresses are numbers alone; every other is refused.
      SERVES = { 'report' => ->(_, numeric) { report(numeric: numeric) }, 'show panic' => ->(_, _) { panic_lines },
                 'cpus' => ->(_, _) { cpus }, 'regs' => ->(arguments, _) { registers(cpu_argument(arguments)) },
                 'bt' => ->(arguments, _) { backtrace(cpu_argument(arguments)) },
                 'log' => ->(arguments, _) { log(count_argument(arguments)) },
                 'trace' => ->(arguments, _) { trace(count_argument(arguments)) } }.freeze
      # One record of the merged trace with the gap line before it, ordered by key: time, CPU and index.
      TraceItem = Data.define(:key, :lines)
      CAUSES = SCHEMA.types.fetch('crash_cause').members.invert.freeze
      FORMS = SCHEMA.types.fetch('crash_form').members.invert.freeze
      FAULT_KINDS = SCHEMA.types.fetch('fault_kind').members.invert.freeze
      BOOT_VALUES = SCHEMA.types.fetch('boot_value').members.invert.freeze
      BOOT_SLOTS = SCHEMA.types.fetch('boot_slot').members.invert.freeze
      EVENT_ARGS = SCHEMA.types.fetch('trace_event').args.to_h { |event, args| [event, args.map(&:name)] }.freeze
      # The registers of erx_regs in the layout's order, an array field's members numbered.
      REGISTERS = SCHEMA.types.fetch('erx_regs').fields.map { |field| [field.name, field.count] }.freeze
      UNANSWERED = CrashFrame::CODEC.member('stop_cpu_state', 'unanswered')
      WAITING = CrashFrame::CODEC.member('stop_cpu_state', 'waiting')
      NO_SYMBOLS = 'symbols: none: no debug bundle is read, so addresses are numbers'
      COUNT_MAX = 0xffff_ffff

      attr_reader :name

      def initialize(name:, record:, text:)
        @name = name
        @record = record
        @text = text.split("\n")
        @cpus = record.fetch('cpus', [])
        @leader = record.fetch('cpu')
      end

      def answer(command, arguments, numeric:)
        serve = SERVES[command.name]
        if serve.nil?
          raise Refusal, "#{command.name} needs #{NEEDS.fetch(command.need)}: a crash record holds only its fields, " \
                         'CPU entries, trace tail and text'
        end

        instance_exec(arguments, numeric, &serve)
      end

      private

      def report(numeric:)
        [*unanswered_warnings, *(numeric ? [] : [NO_SYMBOLS]), *head_lines, *census, *@cpus.map { |entry| cpu_line(entry) },
         *leader_lines, *(@record.key?('trace') ? trace(nil) : []), *@text.map { |line| "text: #{line}" }]
      end

      # Said first, before anything a CPU that may still run could have changed.
      def unanswered_warnings
        @cpus.select { |entry| entry.fetch('state') == UNANSWERED }.map do |entry|
          "cpu #{entry.fetch('cpu')} did not answer the stop and may still run: what follows may have changed while it was read"
        end
      end

      def panic_lines = [cause_line, message_line, build_line, "leader: cpu #{@leader}"]
      def cause_line = "cause: #{CAUSES.fetch(@record.fetch('cause'))}"
      def message_line = "message: #{@text.first || 'none'}"
      def build_line = "build: #{@record.fetch('build_id').unpack1('H*')}"

      def head_lines
        boot = [BOOT_VALUES.fetch(@record.fetch('boot_value')), BOOT_SLOTS.fetch(@record.fetch('boot_slot'))]
        [cause_line, message_line, build_line, "form: #{FORMS.fetch(@record.fetch('form'))}", "leader: cpu #{@leader}",
         "uptime_ns: #{@record.fetch('uptime_ns')}", "since_pet_ns: #{@record.fetch('since_pet_ns')}",
         "boot: #{boot.reject { |name| name == 'none' }.join(' ')}", *fault_line]
      end

      def fault_line
        fault = @record.fetch('fault')
        return [] if fault.values.all?(&:zero?)

        kind = FAULT_KINDS.fetch(fault.fetch('kind'), fault.fetch('kind').to_s)
        ["fault: kind #{kind} " + fault.except('kind', 'status').map { |key, value| format('%s 0x%x', key, value) }.join(' ') +
          " status #{fault.fetch('status')}"]
      end

      def census
        ncpus = @record.fetch('ncpus')
        return ['census: none'] if ncpus.zero?

        ["census: #{ncpus} cpus#{", the record holds entries for #{@cpus.size}" if ncpus > @cpus.size}"]
      end

      def cpus
        raise Refusal, 'cpus needs CPUs: the record holds no CPU entries' if @cpus.empty?

        @cpus.map { |entry| cpu_line(entry) }
      end

      def cpu_line(entry)
        state = entry.fetch('state')
        words = if CrashFrame::WITH_REGISTERS.include?(state)
                  [address('pc', entry.fetch('pc')), address('sp', entry.fetch('sp')),
                   *(state == WAITING ? [address('lock', entry.fetch('aux'))] : [])]
                else
                  []
                end
        ["cpu #{entry.fetch('cpu')} #{CrashFrame::STATES.fetch(state)}", *words].join(' ')
      end

      def leader_lines
        lines = leader_registers? ? ["registers of cpu #{@leader}:", *register_lines] : []
        frames.empty? ? lines : [*lines, "backtrace of cpu #{@leader}:", *frame_lines]
      end

      def leader_registers? = @record.key?('regs') && CrashFrame::REGISTER_CAUSES.include?(@record.fetch('cause'))
      def frames = @record.fetch('frames', []).first(@record.fetch('nframes'))
      def frame_lines = frames.each_with_index.map { |pc, index| "##{index} #{format('0x%016x', pc)}" }

      def register_lines
        regs = @record.fetch('regs')
        REGISTERS.flat_map do |name, count|
          count ? regs.fetch(name).each_with_index.map { |value, index| address("#{name}#{index}", value) } : [address(name, regs.fetch(name))]
        end
      end

      # The leader's registers when the record keeps them, else the words of the CPU's entry.
      def registers(cpu)
        return register_lines if cpu == @leader && leader_registers?

        entry = entry_of(cpu)
        state = entry.fetch('state')
        unless CrashFrame::WITH_REGISTERS.include?(state)
          raise Refusal, "regs: cpu #{cpu} is #{CrashFrame::STATES.fetch(state)} and has no registers"
        end

        CrashFrame::REGISTER_WORDS.map { |word| address(word, entry.fetch(word)) }
      end

      def backtrace(cpu)
        raise Refusal, "bt of cpu #{cpu} needs memory: a crash record holds the leader's backtrace alone" unless cpu == @leader
        raise Refusal, "bt: the record holds no backtrace of cpu #{cpu}" if frames.empty?

        frame_lines
      end

      def entry_of(cpu)
        raise Refusal, 'regs needs CPUs: the record holds no CPU entries' if @cpus.empty?

        entry = @cpus[cpu]
        raise Refusal, "cpu #{cpu} has no entry in the record, which holds #{@cpus.size}" if entry.nil?

        entry
      end

      def log(count)
        raise Refusal, 'log needs memory: the record holds no text' if @text.empty?

        @text.last(count || @text.size)
      end

      # The tail merged by time; a gap between two records of one CPU is
      # counted before the record after it, and nothing is said of either end.
      def trace(count)
        return ['kernel trace rings did not record'] if (@record.fetch('flags') & CrashFrame::TRACE_NONE) != 0
        raise Refusal, 'trace needs memory: the brief form carries no trace tail' unless @record.key?('trace')

        records = @record.fetch('trace')
        return ["trace: the record's tail holds no records"] if records.empty?

        by_cpu = records.group_by { |entry| entry.fetch('cpu') }
        spans = by_cpu.map { |cpu, list| "cpu #{cpu} tail index #{index(list.first)} to #{index(list.last)}" }
        lines = by_cpu.flat_map { |_, list| [nil, *list].each_cons(2).map { |before, entry| trace_item(before, entry) } }
                      .sort_by(&:key).last(count || records.size).flat_map(&:lines)
        ["trace: the record's tail; what lies before and after each CPU's records is unknown", *spans, *lines]
      end

      def index(entry) = CrashFrame.trace_index(entry)

      # One record's TraceItem.
      def trace_item(before, entry)
        missing = before ? index(entry) - index(before) - 1 : 0
        gap = missing.positive? ? ["cpu #{entry.fetch('cpu')} gap of #{missing} record#{'s' unless missing == 1} after index " \
                                   "#{index(before)}, half written or overwritten while read"] : []
        TraceItem.new(key: [entry.fetch('time_ns'), entry.fetch('cpu'), index(entry)], lines: [*gap, trace_line(entry)])
      end

      def trace_line(entry)
        event = CrashFrame::TRACE_EVENTS[entry.fetch('event')]
        names = event ? EVENT_ARGS.fetch(event, []) : %w[arg0 arg1 arg2]
        args = names.zip(entry.fetch('arg')).map { |name, value| format('%s 0x%x', name, value) }
        flags = entry.fetch('flags').zero? ? [] : [format('flags 0x%x', entry.fetch('flags'))]
        [format('cpu %d index %d time_ns %d', entry.fetch('cpu'), index(entry), entry.fetch('time_ns')),
         event || "event #{entry.fetch('event')}", format('thread 0x%x space 0x%x', entry.fetch('thread'), entry.fetch('space')),
         *args, *flags].join(' ')
      end

      def address(name, value) = format('%s 0x%016x', name, value)

      def cpu_argument(arguments)
        arguments.empty? ? @leader : Debug.number(arguments.first, max: CrashFrame::CPU_LIMIT - 1, what: 'cpu')
      end

      def count_argument(arguments)
        arguments.empty? ? nil : Debug.number(arguments.first, min: 1, max: COUNT_MAX, what: 'count')
      end
    end
  end
end

# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require_relative 'crash_frame'
require_relative 'debug_bundle'
require_relative 'fiasco_toolchain'
require_relative 'kernel_symbols'
require_relative 'line_escape'
require_relative 'memory_image'
require_relative 'runner'

module Erx
  # tools/erx debug [-n] TARGET [COMMAND [ARGUMENT...]] (docs/design-debugger.md,
  # "The host's debugger"): opens one target and runs one command, report when
  # none is given, or with - for the command one command a line of standard
  # input. The target is a file: a crash record's bytes, a console log that
  # holds its crash frame, or a memory image, told apart by the first bytes.
  # This build reads crash records, and of a memory image its CPUs' register
  # notes (MemoryImage), not its anchor; a console, a stub and a recorded run
  # are refused as unsupported targets.
  #
  # Every byte of a target is untrusted. CrashFrame reads and checks the
  # record, and MemoryImage the image's headers, segments and notes, before
  # any command sees them, a command that needs what the target
  # lacks is refused with the need named, and every line printed passes
  # through LineEscape in run, the one place output is written.
  #
  # Addresses are named from the debug bundle of the record's own build
  # identifier (DebugBundle) and of no other: the kernel's functions, read
  # from the bundle's kernel image by LLVM's tools beside ERX_CLANG, name an
  # address that falls in one, in full, or with -n as the kernel symbol table
  # keeps the name. Without that bundle every address prints as a number, and
  # the first command that reads the build says why, once.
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

    # The command table, the command rows of abi/kernel.txt (ABI::DebugCommand),
    # each with what it needs of a target and its line of help.
    TABLE = ABI::Generated::SCHEMA.commands
    # Each name a command answers to, its own and ddb's, as its words.
    BY_WORDS = TABLE.flat_map { |entry| [entry.name, entry.ddb].compact.map { |name| [name.split, entry] } }.to_h.freeze

    RECORD_MAGIC = [CrashFrame::CODEC.constant('crash_magic')].pack('Q<').freeze
    IMAGE_MAGIC = "\x7fELF".b.freeze
    # A console log longer than this is not read: a QEMU run's serial log is far shorter.
    TARGET_BYTES_MAX = 64 * 1024 * 1024
    USAGE = 'usage: tools/erx debug [-n] FILE [COMMAND [ARGUMENT...] | -]'
    ROOT = File.expand_path('../../..', __dir__)

    module_function

    # Runs tools/erx debug with arguments; the exit status. root is the tree
    # whose build holds the debug bundles (DebugBundle).
    def run(arguments, out: $stdout, err: $stderr, input: $stdin, root: ROOT)
      numeric = arguments.first == '-n'
      path, *words = numeric ? arguments.drop(1) : arguments
      with_target(path, numeric: numeric, root: root) do |target|
        emit(out, ["target: #{target.name}"])
        commands = words == ['-'] ? input.each_line.lazy.map(&:split).reject(&:empty?) : [words.empty? ? ['report'] : words]
        commands.map { |command| run_one(target, command, out: out, err: err) }.to_a.all? ? 0 : 1
      end
    rescue Refusal => error
      emit(out, error.lines)
      err.puts(Terminal.escape(error.message))
      1
    rescue SystemCallError => error
      err.puts(Terminal.escape(error.message))
      1
    end

    def run_one(target, words, out:, err:)
      emit(out, answer(target, words))
      true
    rescue Refusal => error
      err.puts(Terminal.escape(error.message))
      false
    end
    private_class_method :run_one

    # The one writer of the tool's output: every line through the line escape.
    def emit(out, lines) = lines.each { |line| out.puts(LineEscape.escape(line)) }
    private_class_method :emit

    # Yields the target the file at path holds, open while the block runs: a
    # memory image, read by position, or a crash record, read whole.
    def with_target(path, numeric:, root:)
      raise Refusal, USAGE if path.nil? || path == '-'
      raise Refusal, "#{path}: consoles, stubs and recorded runs are unsupported targets of this tool" if path.start_with?('--')

      File.open(path, 'rb') do |file|
        if file.read(IMAGE_MAGIC.bytesize) == IMAGE_MAGIC
          yield open_image(path, file, numeric: numeric)
        else
          file.rewind
          yield open_record(path, file.read(TARGET_BYTES_MAX + 1) || ''.b, numeric: numeric, root: root)
        end
      end
    end
    private_class_method :with_target

    # An image's build is named by its anchor alone, so its addresses are numbers.
    def open_image(path, file, numeric:)
      ImageTarget.new(name: "memory image #{path}", image: MemoryImage.open(file),
                      names: Names.new(cut: numeric) { raise Error, "a memory image names its build in its anchor, which this tool does not read" })
    rescue MemoryImage::Refused => error
      raise Refusal, "#{path}: no valid memory image: #{error.message}"
    end
    private_class_method :open_image

    def open_record(path, bytes, numeric:, root:)
      raise Refusal, "#{path}: longer than #{TARGET_BYTES_MAX} bytes" if bytes.bytesize > TARGET_BYTES_MAX

      result = bytes.start_with?(RECORD_MAGIC) ? CrashFrame.read_record(bytes) : CrashFrame.read(bytes)
      unless result.status == :valid
        detail = [result.reason, result.check].compact.join(' check ')
        raise Refusal.new("#{path}: no valid crash record: #{result.status}#{" (#{detail})" unless detail.empty?}",
                          lines: result.lines.map(&:chomp))
      end
      build_id = result.record.fetch('build_id').unpack1('H*')
      RecordTarget.new(name: "crash record #{path}", record: result.record, text: result.text,
                       names: Names.new(cut: numeric) { bundle_symbols(root: root, build_id: build_id) })
    end
    private_class_method :open_record

    # The kernel's functions of build_id's bundle in the tree at root, read with
    # the LLVM tools of the build's toolchain (ERX_CLANG, ERX_LLD).
    def bundle_symbols(root:, build_id:)
      kernel = DebugBundle.kernel(root: root, build_id: build_id)
      runner = Runner.new(owner_root: root, log_dir: File.join(root, 'build/logs'))
      KernelSymbols.read(kernel, toolchain: FiascoToolchain.from_environment, runner: runner)
    end
    private_class_method :bundle_symbols

    # How a target's addresses are named: from the kernel's functions of the
    # record's own build, or as numbers alone with the reason, said once. read
    # gives the functions, or raises naming why there are none; it runs once,
    # when a command first asks for a name.
    class Names
      def initialize(cut:, &read)
        @cut = cut
        @read = read
      end

      # The function and offset an address falls at, or nil.
      def at(address) = symbols&.name(address, cut: @cut)

      # The line that says why addresses are numbers, the first time a command
      # that reads the build asks; nothing after that, or with symbols.
      def none_once
        return [] if symbols || @said

        @said = true
        ["symbols: none: #{@why}; addresses are numbers"]
      end

      private

      def symbols
        return @symbols if defined?(@symbols)

        @symbols = begin
          @read.call
        rescue Error, SystemCallError => error
          @why = error.message
          nil
        end
      end
    end

    def answer(target, words)
      raise Refusal, 'a command word is not valid UTF-8' unless words.all?(&:valid_encoding?)

      command, arguments = lookup(words)
      if arguments.size > command.arity
        raise Refusal, "#{command.name} takes #{command.arity.zero? ? 'no' : "at most #{command.arity}"} argument#{'s' unless command.arity == 1}"
      end

      return help_lines if command.name == 'help'

      target.answer(command, arguments)
    end
    private_class_method :answer

    # The command words name and the arguments after them; a refusal for an unknown name.
    def lookup(words)
      head = [unit_name(words.first)]
      two = BY_WORDS[words.first(2)]
      return [two, words.drop(2)] if two && words.size >= 2

      one = BY_WORDS[head]
      raise Refusal, "unknown command: #{words.first}" if one.nil?

      [one, words.drop(1)]
    end
    private_class_method :lookup

    # A word that is a command's name, a slash and one of its unit letters
    # (ddb's x/b) as that name; any other word as it is.
    def unit_name(word)
      name, unit = word.split('/', 2)
      command = BY_WORDS[[name]]
      unit&.size == 1 && command&.units&.include?(unit) ? name : word
    end
    private_class_method :unit_name

    def help_lines = TABLE.map(&:help_line)
    private_class_method :help_lines

    # A decimal number, or hexadecimal after 0x, at most max; a refusal names what for.
    def number(word, max:, what:, min: 0)
      match = /\A(?:0x(\h{1,16})|(\d{1,20}))\z/.match(word)
      raise Refusal, "#{what}: not a number: #{word}" if match.nil?

      value = match[1] ? match[1].hex : match[2].to_i
      raise Refusal, "#{what} #{word} is outside #{min}..#{max}" unless value.between?(min, max)

      value
    end

    # The registers of erx_regs in the layout's order, an array field's members numbered.
    REGISTERS = ABI::Generated::SCHEMA.types.fetch('erx_regs').fields.map { |field| [field.name, field.count] }.freeze

    # A word as its name and its value, and the function and offset it falls at
    # when names (a Names) says it is in the kernel's code.
    def address_line(name, value, names:) = [name, format('0x%016x', value), *names.at(value)].join(' ')

    # One line a register of regs, erx_regs values, in the layout's order.
    def register_lines(regs, names:)
      REGISTERS.flat_map do |name, count|
        values = count ? regs.fetch(name).each_with_index.map { |value, index| ["#{name}#{index}", value] } : [[name, regs.fetch(name)]]
        values.map { |label, value| address_line(label, value, names: names) }
      end
    end

    # A memory image, checked (MemoryImage): this build serves regs from the
    # image's register notes, a CPU a note in the file's order. Every other
    # command is refused: the image's CPU states, crash record, build and
    # translation roots are reached through its anchor, which this build
    # does not read.
    class ImageTarget
      attr_reader :name

      def initialize(name:, image:, names:)
        @name = name
        @image = image
        @names = names
      end

      def answer(command, arguments)
        return [*@names.none_once, *Debug.register_lines(registers_of(arguments), names: @names)] if command.name == 'regs'
        if %w[cpus memory].include?(command.need)
          raise Refusal, "#{command.name} needs the image's anchor, which this tool does not read: it reads the image's register notes alone"
        end

        raise Refusal, "#{command.name} needs #{command.need_words}: a memory image holds none"
      end

      private

      # The registers of the CPU arguments name. Without the anchor no CPU is
      # known to be the leader, so one must be named.
      def registers_of(arguments)
        cpus = @image.cpus
        raise Refusal, 'regs needs CPUs: the image holds no register note' if cpus.empty?
        raise Refusal, "regs of a memory image needs a CPU named: without the image's anchor no CPU is known to lead" if arguments.empty?

        cpu = Debug.number(arguments.first, max: CrashFrame::CPU_LIMIT - 1, what: 'cpu')
        raise Refusal, "cpu #{cpu} has no register note in the image, which holds #{cpus.size}" if cpu >= cpus.size

        cpus.fetch(cpu)
      end
    end

    # One crash record, checked: the commands it serves, from what it holds.
    class RecordTarget
      SCHEMA = CrashFrame::SCHEMA
      # Each command a record serves, with what answers it from the command's
      # arguments; every other is refused.
      SERVES = { 'report' => ->(_) { report }, 'show panic' => ->(_) { panic_lines },
                 'cpus' => ->(_) { cpus }, 'regs' => ->(arguments) { registers(cpu_argument(arguments)) },
                 'bt' => ->(arguments) { backtrace(cpu_argument(arguments)) },
                 'log' => ->(arguments) { log(count_argument(arguments)) },
                 'trace' => ->(arguments) { trace(count_argument(arguments)) } }.freeze
      # One record of the merged trace with the gap line before it, ordered by key: time, CPU and index.
      TraceItem = Data.define(:key, :lines)
      CAUSES = SCHEMA.types.fetch('crash_cause').members.invert.freeze
      FORMS = SCHEMA.types.fetch('crash_form').members.invert.freeze
      FAULT_KINDS = SCHEMA.types.fetch('fault_kind').members.invert.freeze
      BOOT_VALUES = SCHEMA.types.fetch('boot_value').members.invert.freeze
      BOOT_SLOTS = SCHEMA.types.fetch('boot_slot').members.invert.freeze
      EVENT_ARGS = SCHEMA.types.fetch('trace_event').args.to_h { |event, args| [event, args.map(&:name)] }.freeze
      UNANSWERED = CrashFrame::CODEC.member('stop_cpu_state', 'unanswered')
      WAITING = CrashFrame::CODEC.member('stop_cpu_state', 'waiting')
      COUNT_MAX = 0xffff_ffff

      attr_reader :name

      # names is the Names the record's addresses are printed with.
      def initialize(name:, record:, text:, names:)
        @name = name
        @record = record
        @text = text.split("\n")
        @cpus = record.fetch('cpus', [])
        @leader = record.fetch('cpu')
        @names = names
      end

      def answer(command, arguments)
        serve = SERVES[command.name]
        if serve.nil?
          raise Refusal, "#{command.name} needs #{command.need_words}: a crash record holds only its fields, " \
                         'CPU entries, trace tail and text'
        end

        lines = instance_exec(arguments, &serve)
        command.build == 'nothing' ? lines : [*@names.none_once, *lines]
      end

      private

      def report
        [*unanswered_warnings, *head_lines, *census, *@cpus.map { |entry| cpu_line(entry) },
         *leader_lines, *(@record.key?('trace') ? trace(nil) : []), *@text.map { |line| "text: #{line}" }]
      end

      # Said before anything a CPU that may still run could have changed, after only
      # the line that says why addresses are numbers (answer).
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
      def frame_lines = frames.each_with_index.map { |pc, index| address("##{index}", pc) }

      def register_lines = Debug.register_lines(@record.fetch('regs'), names: @names)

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

      def address(name, value) = Debug.address_line(name, value, names: @names)

      def cpu_argument(arguments)
        arguments.empty? ? @leader : Debug.number(arguments.first, max: CrashFrame::CPU_LIMIT - 1, what: 'cpu')
      end

      def count_argument(arguments)
        arguments.empty? ? nil : Debug.number(arguments.first, min: 1, max: COUNT_MAX, what: 'count')
      end
    end
  end
end

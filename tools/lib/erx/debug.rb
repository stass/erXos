# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require_relative 'arch_translate'
require_relative 'crash_frame'
require_relative 'debug_anchor'
require_relative 'debug_bundle'
require_relative 'debug_print'
require_relative 'debug_threads'
require_relative 'debug_walkers'
require_relative 'debug_x'
require_relative 'fiasco_toolchain'
require_relative 'kernel_symbols'
require_relative 'type_layout'
require_relative 'line_escape'
require_relative 'memory_image'
require_relative 'runner'

module Erx
  # tools/erx debug [-n] TARGET [COMMAND [ARGUMENT...]] (docs/design-debugger.md,
  # "The host's debugger"): opens one target and runs one command, report when
  # none is given, or with - for the command one command a line of standard
  # input. The target is a file: a crash record's bytes, a console log that
  # holds its crash frame, or a memory image, told apart by the first bytes.
  # Of a memory image this build reads its CPUs' register notes (MemoryImage)
  # and its anchor, through the anchor the stop slots and the crash record
  # (DebugAnchor), and the lines of x, each through the walk of its space
  # and the checked read of the anchor's readable-RAM map (DebugX,
  # ArchTranslate); a console, a stub and a recorded run are refused as
  # unsupported targets.
  #
  # Every byte of a target is untrusted. CrashFrame reads and checks the
  # record, MemoryImage the image's headers, segments and notes, and
  # DebugAnchor the anchor and what it names, before any command sees them;
  # a command that needs what the target lacks is refused with the need
  # named, and every line printed passes through LineEscape in run, the one
  # place output is written.
  #
  # Addresses are named from the debug bundle of the target's own build
  # identifier (DebugBundle), the record's or the anchor's, and of no other:
  # the kernel's functions, read from the bundle's kernel image by LLVM's
  # tools beside ERX_CLANG, name an address that falls in one, in full, or
  # with -n as the kernel symbol table keeps the name. Without that bundle
  # every address prints as a number, and each command that prints one says
  # why, once, before the first.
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
          yield open_image(path, file, numeric: numeric, root: root)
        else
          file.rewind
          yield open_record(path, file.read(TARGET_BYTES_MAX + 1) || ''.b, numeric: numeric, root: root)
        end
      end
    end
    private_class_method :with_target

    def open_image(path, file, numeric:, root:)
      ImageTarget.new(name: "memory image #{path}", image: MemoryImage.open(file), cut: numeric,
                      bundle: ->(build_id) { DebugBundle.present?(root: root, build_id: build_id) },
                      symbols: ->(build_id) { bundle_symbols(root: root, build_id: build_id) },
                      types: ->(build_id, name) { bundle_type(root: root, build_id: build_id, name: name) },
                      walkers: ->(build_id) { bundle_walkers(root: root, build_id: build_id) },
                      object: ->(build_id, name) { bundle_object(root: root, build_id: build_id, name: name) })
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
      record = result.record
      build_id = record.fetch('build_id').unpack1('H*')
      Machine.new(name: "crash record #{path}", build_id: build_id, cpus: record_cpus(record), leader: record.fetch('cpu'),
                  record: record, text: result.text, holds: 'a crash record holds only its fields, CPU entries, trace tail and text',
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

    # The layout of the type name of build_id's bundle in the tree at root,
    # read from its kernel image's debug information with the toolchain's
    # llvm-dwarfdump (TypeLayout).
    def bundle_type(root:, build_id:, name:)
      kernel = DebugBundle.kernel(root: root, build_id: build_id)
      runner = Runner.new(owner_root: root, log_dir: File.join(root, 'build/logs'))
      TypeLayout.read(kernel, name: name, toolchain: FiascoToolchain.from_environment, runner: runner)
    end
    private_class_method :bundle_type

    # The walks of build_id's bundle in the tree at root (DebugWalkers.read).
    def bundle_walkers(root:, build_id:)
      DebugWalkers.read(File.read(File.join(DebugBundle.directory(root: root, build_id: build_id), DebugWalkers::RESOLVED)))
    end
    private_class_method :bundle_walkers

    # The address of the object symbol name of build_id's bundle in the tree at root.
    def bundle_object(root:, build_id:, name:)
      kernel = DebugBundle.kernel(root: root, build_id: build_id)
      runner = Runner.new(owner_root: root, log_dir: File.join(root, 'build/logs'))
      KernelSymbols.object(KernelSymbols.listing(kernel, toolchain: FiascoToolchain.from_environment, runner: runner, demangled: true), name: name)
    end
    private_class_method :bundle_object

    # How a target's addresses are named: from the kernel's functions of the
    # target's own build, or as numbers alone with the reason, said once in
    # each command that prints a number, before the first. read gives the
    # functions, or raises naming why there are none; it runs once, when a
    # line first asks for a name.
    class Names
      def initialize(cut:, &read)
        @cut = cut
        @read = read
      end

      # The lines one command's block gives, with the line that says why
      # addresses are numbers before the first line that holds a bare
      # address, where the prompt, which prints as it goes, says it.
      def command
        @bare = nil
        @asked = false
        lines = yield
        index = @bare ? lines.index { |line| line.equal?(@bare) } : (0 if @asked)
        index ? [*lines.first(index), "symbols: none: #{@why}; addresses are numbers", *lines.drop(index)] : lines
      end

      # A line of head words, then each label and address of addresses, each
      # with the function and offset it falls at when the build's symbols
      # name one, then the tail words; the first line a command makes of
      # addresses without symbols is the one command puts the reason before.
      def line(head, addresses, tail = [])
        words = addresses.flat_map { |label, address| [label, format('0x%016x', address), *symbols&.name(address, cut: @cut)] }
        line = [*head, *words, *tail].join(' ')
        @bare ||= line if symbols.nil? && !addresses.empty?
        line
      end

      # The [name, offset] of the function value falls in, or nil. A command
      # that asks before its first line, as each line of x/g does, has the
      # reason symbols are missing before that line.
      def at(value)
        @asked = true if symbols.nil?
        symbols&.at(value, cut: @cut)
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

      command, arguments, letter = lookup(words)
      if arguments.size > command.arity
        raise Refusal, "#{command.name} takes #{command.arity.zero? ? 'no' : "at most #{command.arity}"} argument#{'s' unless command.arity == 1}"
      end

      return help_lines if command.name == 'help'

      target.answer(command, command.units ? [letter, *arguments] : arguments)
    end
    private_class_method :answer

    # The command words name, the arguments after them and the unit letter
    # typed after its name (nil for none); a refusal for an unknown name. A
    # command with units takes the letter as its first argument.
    def lookup(words)
      name, letter = unit_word(words.first)
      two = BY_WORDS[words.first(2)]
      return [two, words.drop(2), nil] if two && words.size >= 2

      one = BY_WORDS[[name]]
      raise Refusal, "unknown command: #{words.first}" if one.nil?

      [one, words.drop(1), letter]
    end
    private_class_method :lookup

    # A word that is a command's name, a slash and one of its unit letters
    # (ddb's x/b) as that name and the letter; any other word as it is.
    def unit_word(word)
      name, unit = word.split('/', 2)
      command = BY_WORDS[[name]]
      unit&.size == 1 && command&.units&.include?(unit) ? [name, unit] : [word, nil]
    end
    private_class_method :unit_word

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

    # One CPU as the commands show it: its number, its stop state (nil when
    # the machine did not stop itself), its auxiliary word, and the registers
    # the target holds of it as [name, value] pairs, none for a CPU of which
    # it holds none; thread is how its stop slot names the thread it was
    # running (DebugThreads#label), nil where no slot names one.
    Cpu = Data.define(:number, :state, :aux, :registers, :thread) do
      def initialize(number:, state:, aux:, registers:, thread: nil) = super

      def value(name) = registers.assoc(name).last
    end

    # erx_regs values as [name, value] pairs, in the layout's order; none for nil.
    def register_pairs(regs)
      return [] if regs.nil?

      REGISTERS.flat_map do |name, count|
        count ? regs.fetch(name).each_with_index.map { |value, index| ["#{name}#{index}", value] } : [[name, regs.fetch(name)]]
      end
    end

    # The CPUs of a crash record's entries: the words of each entry whose state has registers.
    def record_cpus(record)
      record.fetch('cpus', []).map do |entry|
        state = entry.fetch('state')
        words = CrashFrame::WITH_REGISTERS.include?(state) ? CrashFrame::REGISTER_WORDS.map { |word| [word, entry.fetch(word)] } : []
        Cpu.new(number: entry.fetch('cpu'), state: state, aux: entry.fetch('aux'), registers: words)
      end
    end
    private_class_method :record_cpus

    # What a target says of its machine: its CPUs, and when the machine stopped
    # itself the leader's number and the crash record, nil with the reason
    # (missing) when the target cannot give a valid one. A machine that did
    # not stop itself has no leader and no record, and each command that shows
    # a CPU begins by saying so (docs/design-debugger.md, "Finding the anchor").
    class Machine
      SCHEMA = CrashFrame::SCHEMA
      # Each command a machine serves, with what answers it from the command's
      # arguments; every other is refused.
      SERVES = { 'report' => ->(_) { report }, 'show panic' => ->(_) { panic_lines },
                 'cpus' => ->(_) { cpus }, 'regs' => ->(arguments) { registers(cpu_argument(arguments, 'regs')) },
                 'bt' => ->(arguments) { backtrace(cpu_argument(arguments, 'bt')) },
                 'log' => ->(arguments) { log(count_argument(arguments)) },
                 'trace' => ->(arguments) { trace(count_argument(arguments)) } }.freeze
      NOT_STOPPED = "the machine did not stop itself: each CPU is shown from the target's own registers"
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

      attr_reader :name, :leader

      # cpus are Cpu values; leader is nil for a machine that did not stop
      # itself; record and text are the crash record's, or missing says why
      # there is none; holds says what the target holds, for a refusal; names
      # is the Names addresses are printed with.
      def initialize(name:, build_id:, cpus:, holds:, names:, leader: nil, record: nil, text: '', missing: nil)
        @name = name
        @build_id = build_id
        @cpus = cpus
        @holds = holds
        @names = names
        @leader = leader
        @record = record
        @text = text.split("\n")
        @missing = missing
      end

      # Whether the crash record holds the leader's frames.
      def record_frames? = !@record.nil? && !frames.empty?

      # The leader's backtrace from the crash record, a line a frame.
      def record_backtrace = frame_lines

      def answer(command, arguments)
        serve = SERVES[command.name]
        raise Refusal, "#{command.name} needs #{command.need_words}: #{@holds}" if serve.nil?

        @names.command { instance_exec(arguments, &serve) }
      end

      private

      def stopped? = !@leader.nil?

      # The crash record, or a refusal of what needs it naming why there is none.
      def record(what)
        @record || raise(Refusal, "#{what} needs the crash record: #{@missing}")
      end

      def report
        return [NOT_STOPPED, build_line, *cpu_lines('report')] unless stopped?

        record('report')
        [*unanswered_warnings, *head_lines, *census, *@cpus.map { |cpu| cpu_line(cpu) },
         *leader_lines, *(@record.key?('trace') ? trace(nil) : []), *@text.map { |line| "text: #{line}" }]
      end

      # Said before anything a CPU that may still run could have changed.
      def unanswered_warnings
        @cpus.select { |cpu| cpu.state == UNANSWERED }.map do |cpu|
          "cpu #{cpu.number} did not answer the stop and may still run: what follows may have changed while it was read"
        end
      end

      def panic_lines
        return [NOT_STOPPED, build_line] unless stopped?

        record('show panic')
        [cause_line, message_line, build_line, "leader: cpu #{@leader}"]
      end

      def cause_line = "cause: #{CAUSES.fetch(@record.fetch('cause'))}"
      def message_line = "message: #{@text.first || 'none'}"
      def build_line = "build: #{@build_id}"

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
        entries = @record.fetch('cpus', []).size
        return ['census: none'] if ncpus.zero?

        ["census: #{ncpus} cpus#{", the record holds entries for #{entries}" if ncpus > entries}"]
      end

      def cpus
        lines = cpu_lines('cpus')
        stopped? ? lines : [NOT_STOPPED, *lines]
      end

      def cpu_lines(what)
        raise Refusal, "#{what} needs CPUs: #{stopped? ? 'the target' : 'the machine did not stop itself, and the target'} holds none" if @cpus.empty?

        @cpus.map { |cpu| cpu_line(cpu) }
      end

      # A CPU's number, its state when it has one, then its program counter and
      # stack pointer when the target holds its registers, the thread its slot
      # names, and a waiting CPU's lock.
      def cpu_line(cpu)
        head = ["cpu #{cpu.number}", *(CrashFrame::STATES.fetch(cpu.state) if cpu.state)].join(' ')
        return head if cpu.registers.empty?

        lock = cpu.state == WAITING ? ['lock', format('0x%016x', cpu.aux)] : []
        @names.line([head], [['pc', cpu.value('pc')], ['sp', cpu.value('sp')]], [*cpu.thread, *lock])
      end

      def leader_lines
        lines = leader_registers? ? ["registers of cpu #{@leader}:", *register_lines(Debug.register_pairs(@record.fetch('regs')))] : []
        frames.empty? ? lines : [*lines, "backtrace of cpu #{@leader}:", *frame_lines]
      end

      def leader_registers? = @record&.key?('regs') && CrashFrame::REGISTER_CAUSES.include?(@record.fetch('cause'))
      # The record's frames, up to the outermost record's zero return address.
      def frames = @record.fetch('frames', []).first(@record.fetch('nframes')).take_while(&:positive?)
      def frame_lines = frames.each_with_index.map { |pc, index| address("##{index}", pc) }
      def register_lines(pairs) = pairs.map { |label, value| address(label, value) }

      # The leader's registers when the record keeps them, else those the target holds of the CPU.
      def registers(cpu)
        return register_lines(Debug.register_pairs(@record.fetch('regs'))) if cpu == @leader && leader_registers?

        found = cpu_of(cpu)
        raise Refusal, "regs: cpu #{cpu} is #{CrashFrame::STATES.fetch(found.state)} and has no registers" if found.registers.empty?

        lines = register_lines(found.registers)
        stopped? ? lines : [NOT_STOPPED, *lines]
      end

      def backtrace(cpu)
        raise Refusal, "bt of cpu #{cpu} needs its stack walked in memory: this tool gives the leader's backtrace from the crash record alone" unless cpu == @leader

        record('bt')
        raise Refusal, "bt: the record holds no backtrace of cpu #{cpu}" if frames.empty?

        frame_lines
      end

      def cpu_of(cpu)
        raise Refusal, 'regs needs CPUs: the target holds none' if @cpus.empty?

        found = @cpus.find { |each| each.number == cpu }
        raise Refusal, "cpu #{cpu} is not among the target's #{@cpus.size} CPUs" if found.nil?

        found
      end

      def log(count)
        record('log')
        raise Refusal, 'log needs memory: the record holds no text' if @text.empty?

        @text.last(count || @text.size)
      end

      # The tail merged by time; a gap between two records of one CPU is
      # counted before the record after it, and nothing is said of either end.
      def trace(count)
        record('trace')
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

      def address(label, value) = @names.line([], [[label, value]])

      # The CPU arguments name; the leader when none is named, which a machine
      # that did not stop itself does not have.
      def cpu_argument(arguments, what)
        return Debug.number(arguments.first, max: CrashFrame::CPU_LIMIT - 1, what: 'cpu') unless arguments.empty?
        raise Refusal, "#{what} needs a CPU named: the machine did not stop itself, so no CPU leads" unless stopped?

        @leader
      end

      def count_argument(arguments)
        arguments.empty? ? nil : Debug.number(arguments.first, min: 1, max: COUNT_MAX, what: 'count')
      end
    end

    # A memory image, checked (MemoryImage), read through its anchor
    # (DebugAnchor), which the tool looks for at every page the image holds
    # and accepts only for a build with a debug bundle in the tree. When the
    # machine stopped itself its CPUs are its stop slots and its register
    # notes, a CPU whose state has no registers, or whose slot no CPU
    # published, shown from its note where the image has one,
    # and its record the crash buffer's; when it did not, its CPUs are its
    # register notes, a CPU a note in the file's order. Without an anchor,
    # regs of a CPU named still reads the notes, and every other command is
    # refused naming why there is none. x reads memory only through the
    # anchor's map, so it too needs the anchor.
    class ImageTarget
      HOLDS = "of a memory image this tool reads the anchor, the stop slots, the crash record, the register notes, the kernel's threads " \
              'and the lines of x, print and list alone'
      # The general register that holds the frame pointer (AArch64's x29, abi/arch/aarch64.txt).
      FRAME_POINTER = 29
      # The bits of a saved program state that mark user mode: M[4], set for
      # AArch32, which runs only in user mode under this kernel, and M[3:2],
      # the exception level, zero in user mode (Arm ARM DDI 0487 M.d,
      # C5.2.21 SPSR_EL1, fields M[4] and M[3:0]).
      AARCH32 = 0x10
      LEVEL = 0xc

      attr_reader :name

      # bundle says whether a build identifier has a debug bundle, and symbols
      # reads the kernel's functions of one (Debug.bundle_symbols), types the
      # layout of a type of one (Debug.bundle_type), walkers its walks
      # (Debug.bundle_walkers) and object an object symbol's address (Debug.bundle_object).
      def initialize(name:, image:, cut:, bundle:, symbols:, types:, walkers:, object:)
        @walkers = walkers
        @object = object
        @name = name
        @image = image
        @bundle = bundle
        @types = types
        @names = Names.new(cut: cut) { symbols.call(build_id) }
      end

      def answer(command, arguments)
        raise Refusal, "#{command.name} needs #{command.need_words}: a memory image holds none" unless %w[cpus memory].include?(command.need)
        return @names.command { x(*arguments) } if command.name == 'x' && machine
        return @names.command { print(*arguments) } if command.name == 'print' && machine
        return @names.command { list(*arguments) } if command.name == 'list' && machine
        return @names.command { threads.threads } if command.name == 'threads' && machine
        return @names.command { thread(*arguments) } if command.name == 'thread' && machine
        return @names.command { thread_backtrace(*arguments) } if command.name == 'bt thread' && machine
        return @names.command { backtrace(*arguments) } if command.name == 'bt' && machine
        return machine.answer(command, arguments) if machine
        return @names.command { notes_registers(arguments) } if command.name == 'regs'

        raise Refusal, "#{command.name} needs the image's anchor and what it names: #{@why}"
      rescue Refusal
        raise
      rescue Error => error
        raise Refusal, "#{command.name}: #{error.message}"
      end

      private

      # The anchor's build identifier, or why the image names none.
      def build_id
        machine
        @anchor&.build_id || raise(Error, "a memory image names its build in its anchor: #{@why}")
      end

      # The Machine the anchor describes, or nil with @why set; the anchor is
      # looked for once.
      def machine
        return @machine if defined?(@machine)

        @machine = begin
          @anchor = DebugAnchor.search(@image, addresses: @image.pages(DebugAnchor::PAGE),
                                               bundle: @bundle)
          @anchor.stopped? ? stopped_machine : running_machine
        rescue DebugAnchor::Refused => error
          @why = error.message
          nil
        end
      end

      def running_machine
        cpus = @image.cpus.each_with_index.map { |regs, cpu| Cpu.new(number: cpu, state: nil, aux: 0, registers: Debug.register_pairs(regs)) }
        Machine.new(name: @name, build_id: @anchor.build_id, cpus: cpus, holds: HOLDS, names: @names,
                    missing: 'the machine did not stop itself, so its crash buffer holds no record')
      end

      def stopped_machine
        slots = DebugAnchor.cpus(@image, @anchor).to_h { |slot| [slot.cpu, slot] }
        cpus = (slots.keys | @image.cpus.each_index.to_a).sort.map do |cpu|
          slot = slots[cpu]
          Cpu.new(number: cpu, state: slot&.state, aux: slot&.aux || 0, registers: Debug.register_pairs(slot&.regs || @image.cpus[cpu]),
                  thread: slot&.thread&.then { |word| thread_label(word) })
        end
        Machine.new(name: @name, build_id: @anchor.build_id, cpus: cpus, holds: HOLDS, names: @names, leader: @anchor.leader, **crash_record)
      end

      # How cpus names the thread a slot names: its ID when the thread walk
      # lists it, else the word bare, as it is when the walk is unavailable.
      def thread_label(word)
        threads.label(word)
      rescue Error, SystemCallError
        format('thread 0x%016x', word)
      end

      # The kernel's threads (DebugThreads), walked once: the walk of kind
      # thread of the anchor's build's bundle, from its symbol, over the
      # kernel's space, with the kernel's walker words and the stop slots,
      # none on a machine that did not stop itself. A refusal is kept, so
      # the walk is tried once.
      def threads
        raise @threads_refused if @threads_refused

        @threads ||= begin
          raise Refusal, "the kernel's threads need its walker words, and the anchor names none: the walk is unavailable" if @anchor.walkers.zero?

          walk = @walkers.call(@anchor.build_id).fetch('thread') { raise Refusal, "the build's walkers hold no walk of kind thread" }
          size = ABI::Generated::CODEC.layout_size('erx_debug_walkers')
          bytes = ArchTranslate.read_physical(ram: @anchor.ram, memory: @image, address: @anchor.walkers, length: size)
          words = ABI::Generated::CODEC.decode_layout('erx_debug_walkers', bytes).fetch('word').first(walk.only.size)
          DebugThreads.new(walk: walk, start: @object.call(@anchor.build_id, walk.symbol), words: words,
                           cpus: (slot_cpus if @anchor.stopped?),
                           read: reader(nil), names: @names)
        rescue ArchTranslate::Unread => error
          raise Refusal, format("the kernel's walker words at p:0x%016x cannot be read: %s", @anchor.walkers, error.message)
        rescue Refusal
          raise
        rescue Error, SystemCallError => error
          raise Refusal, "the kernel's threads need the build's walkers and symbols: #{error.message}"
        end
      rescue Refusal => error
        @threads_refused = error
        raise
      end

      # Each published slot with registers as the backtrace reads it.
      def slot_cpus
        return [] unless @anchor.stopped?

        DebugAnchor.cpus(@image, @anchor).select(&:regs).map do |slot|
          DebugThreads::Cpu.new(number: slot.cpu, thread: slot.thread, pc: slot.regs.fetch('pc'), fp: slot.regs.fetch('gpr').fetch(FRAME_POINTER),
                                sp: slot.regs.fetch('sp'), user: user_mode?(slot.regs.fetch('state')))
        end
      end

      def user_mode?(state) = state.anybits?(AARCH32) || state.nobits?(LEVEL)

      # The thread of ID word, and a running one's registers, its CPU's.
      def thread(word = nil)
        raise Refusal, 'thread needs an ID' if word.nil?

        threads.thread(Debug.number(word, max: (1 << 64) - 1, what: 'thread ID')) do |cpu|
          slot = DebugAnchor.cpus(@image, @anchor).find { |each| each.cpu == cpu }
          ["registers of cpu #{cpu}:", *Debug.register_pairs(slot.regs).map { |pair| @names.line([], [pair]) }]
        end
      end

      # bt thread ID: the thread's backtrace.
      def thread_backtrace(word = nil)
        raise Refusal, 'bt thread needs an ID' if word.nil?

        id = Debug.number(word, max: (1 << 64) - 1, what: 'thread ID')
        cpu = threads.running(id)
        cpu ? cpu_backtrace(cpu.number) : threads.thread_backtrace(id)
      end

      # bt: a CPU's backtrace, the leader's when none is named.
      def backtrace(word = nil)
        cpu = word ? Debug.number(word, max: CrashFrame::CPU_LIMIT - 1, what: 'cpu') : machine.leader
        raise Refusal, 'bt needs a CPU named: the machine did not stop itself, so no CPU leads' if cpu.nil?

        cpu_backtrace(cpu)
      end

      # A CPU's backtrace: the leader's from the crash record when it holds
      # its frames, since its stop has run on that stack since; else from
      # the CPU's stop slot.
      def cpu_backtrace(cpu)
        return machine.record_backtrace if cpu == machine.leader && machine.record_frames?

        found = slot_cpus.find { |each| each.number == cpu }
        raise Refusal, "bt: cpu #{cpu} published no stop slot with registers" if found.nil?

        threads.cpu_backtrace(found)
      end

      # The crash buffer's record and text, or why it holds none that is this stop's.
      def crash_record
        result = CrashFrame.read_record(DebugAnchor.record(@image, @anchor))
        return { missing: "the crash buffer holds no valid record: #{result.check}" } unless result.status == :valid

        record = result.record
        built = record.fetch('build_id').unpack1('H*')
        return { missing: "the crash record names build #{built}, not the anchor's #{@anchor.build_id}" } unless built == @anchor.build_id
        return { missing: "the crash record's leader is cpu #{record.fetch('cpu')}, not the anchor's #{@anchor.leader}" } \
          unless record.fetch('cpu') == @anchor.leader

        { record: record, text: result.text }
      rescue DebugAnchor::Refused => error
        { missing: error.message }
      end

      # x over the image: each line's bytes through the checked read of the
      # anchor's readable-RAM map, after the walk of the line's space for a
      # virtual address.
      def x(letter, word = nil)
        request = DebugX.request(letter, word)
        DebugX.lines(request, symbol: @names.method(:at), &reader(request.space))
      end

      # print over the image: the type's layout from the bundle of the anchor's
      # build, its memory read as x reads it.
      def print(type = nil, word = nil)
        raise Refusal, 'print needs a TYPE and an ADDRESS' if word.nil?

        space, address = DebugX.place(word)
        DebugPrint.print(layout(type), name: type, space: space, address: address, read: reader(space), symbol: @names.method(:at))
      end

      # list over the image, through FIELD, at most N nodes.
      def list(type = nil, word = nil, field = nil, count = nil)
        raise Refusal, 'list needs a TYPE, an ADDRESS and a FIELD' if field.nil?

        space, address = DebugX.place(word)
        most = count ? Debug.number(count, min: 1, max: DebugPrint::LIST_MAX, what: 'list N') : DebugPrint::LIST_DEFAULT
        DebugPrint.list(layout(type), name: type, space: space, address: address, field: field, count: most,
                                      read: reader(space), symbol: @names.method(:at))
      end

      # The layout of the type name, or a refusal naming why the bundle gives none.
      def layout(name)
        @types.call(build_id, name)
      rescue TypeLayout::Refused
        raise
      rescue Error, SystemCallError => error
        raise Refusal, "#{name} needs the types of the build's debug bundle: #{error.message}"
      end

      # How memory of a space is read: a physical address through the
      # checked read alone, a virtual one through its space's walk first.
      def reader(space)
        ram = @anchor.ram
        return ->(address, length) { ArchTranslate.read_physical(ram: ram, memory: @image, address: address, length: length) } if space == 'p'

        root, half = root_of(space)
        lambda do |address, length|
          ArchTranslate.read(ram: ram, memory: @image, root: root, translation: @anchor.translation, half: half, address: address, length: length)
        end
      end

      # The translation root and half of a space: the kernel's for none,
      # the root task's for root, and for cpuN the space CPU N was in when
      # it stopped, from its stop slot.
      def root_of(space)
        case space
        when nil
          raise DebugX::Refused, 'the anchor names no kernel root' if @anchor.kernel_root.zero?

          [@anchor.kernel_root, :kernel]
        when 'root'
          raise DebugX::Refused, 'the anchor names no root task space' if @anchor.root_task_root.zero?

          [@anchor.root_task_root, :space]
        else [cpu_root(space.delete_prefix('cpu').to_i), :space]
        end
      end

      def cpu_root(cpu)
        raise DebugX::Refused, "cpu#{cpu} names the space a CPU stopped in, and the machine did not stop itself" unless @anchor.stopped?

        slot = DebugAnchor.cpus(@image, @anchor).find { |each| each.cpu == cpu }
        raise DebugX::Refused, "cpu #{cpu} published no stop slot with registers, so its space is unknown" if slot&.root.nil?

        slot.root
      end

      # The registers of the CPU arguments name, from its register note: with
      # no anchor no CPU is known to lead, so one must be named.
      def notes_registers(arguments)
        cpus = @image.cpus
        raise Refusal, 'regs needs CPUs: the image holds no register note' if cpus.empty?
        raise Refusal, "regs of a memory image needs a CPU named: without the image's anchor no CPU is known to lead (#{@why})" if arguments.empty?

        cpu = Debug.number(arguments.first, max: CrashFrame::CPU_LIMIT - 1, what: 'cpu')
        raise Refusal, "cpu #{cpu} has no register note in the image, which holds #{cpus.size}" if cpu >= cpus.size

        Debug.register_pairs(cpus.fetch(cpu)).map { |pair| @names.line([], [pair]) }
      end
    end
  end
end

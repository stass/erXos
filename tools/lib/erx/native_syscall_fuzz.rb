# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require_relative 'boot_image'
require_relative 'build_kind'
require_relative 'crash_frame'
require_relative 'error'
require_relative 'fiasco'
require_relative 'native_root'
require_relative 'platform'
require_relative 'qemu'
require_relative 'runner'

module Erx
  # The system-call fuzz campaign on QEMU (docs/design-fiasco.md, "The system-call fuzz
  # campaign"): test/guest/syscall_fuzz's stand-in root, on a release build of the kernel,
  # runs rounds of fuzz tasks, each with many threads at once, beside a neighbour task. It
  # prints one line a task, with each thread's calls, and one a round, with whether the
  # neighbour still answered and whether memory outside the fuzz task changed, then each
  # operation's reach. A run's outcome holds its findings, which are the kernel's (a stop's
  # crash frame, a missed round line, the neighbour no longer answered, memory outside the
  # domain changed), apart from its failures, which are the campaign's own (an operation
  # no input reached, a thread that made no call, a line that is not the guest's grammar),
  # each with the run's seed, which with a thread and an index regenerates every call
  # (test/guest/syscall_fuzz/gen.c).
  module NativeSyscallFuzz
    MEMORY_MIB = 512
    PROGRAM_PATH = 'boot/syscall-fuzz'
    GUEST = 'test/guest/syscall_fuzz'
    ROOT_SOURCES = [*NativeRoot::RUNTIME, *NativeRoot::VM, *NativeRoot::SERVICE, *NativeRoot::LAUNCH,
                    "#{GUEST}/gen.c", "#{GUEST}/guest.c"].freeze
    PROGRAM_SOURCES = [*NativeRoot::TASK, "#{GUEST}/gen.c", "#{GUEST}/program.c"].freeze
    FLAGS = ['-DERX_FIASCO_TEST_HOOKS'].freeze
    # A round's line comes within this many seconds of the last, or the kernel hangs.
    ROUND_SECONDS = 30
    ROUNDS_MAX = 1_000_000
    COUNT_MAX = (1 << 64) - 1
    OPS_MAX = 64

    # One fuzz task: its number from 1 through the run, how it ended (:fault, :exit, :stop
    # or :refused, when it never started), and each thread's calls as [first, count]: the
    # thread's calls first to first + count - 1 were made, the last perhaps still in flight.
    Task = Data.define(:number, :ended, :calls)
    # One round: its tasks; neighbour is :ok, or what the root said of it: 'timeout',
    # 'negative' or the status it ended with; root_memory and neighbour_memory are :ok,
    # :changed, or for the neighbour's :unknown when it did not answer.
    Round = Data.define(:number, :tasks, :neighbour, :root_memory, :neighbour_memory)
    # The run's lines read whole. tasks holds the tasks after the last round's line; reach
    # maps [surface, op] to its count; verdict is :complete or [surface, op]; stopped is
    # the root's reason, or nil.
    # nexts is where each thread's next task starts, as the guest carries it.
    Report = Data.define(:seed, :rounds_asked, :threads, :tasks, :task_count, :nexts, :rounds, :reach, :verdict, :done, :stopped)
    # What a run found: findings are the kernel's, failures the campaign's.
    Outcome = Data.define(:seed, :cell, :serial, :findings, :failures, :report) do
      def clean? = findings.empty? && failures.empty?

      # The reach table, per operation of each surface, then each finding and failure with the seed.
      def lines
        table = report ? report.reach.map { |(surface, op), count| format('reach %-9s %2d %d', surface, op, count) } : []
        [*table, *findings.map { |text| "FINDING #{cell} seed #{seed}: #{text}" },
         *failures.map { |text| "FAILED #{cell} seed #{seed}: #{text}" }]
      end
    end

    class ReportError < Error; end

    NUMBER = '(?:0|[1-9][0-9]{0,19})'
    LINE = /\Aerx: sysfuzz: (?<body>.*?)\r?\z/n
    SEED_LINE = /\Aseed (?<seed>[0-9a-f]{16}) rounds (?<rounds>[1-9][0-9]{0,6}) threads (?<threads>[1-9][0-9]?)\z/n
    TASK_LINE = /\Atask (?<number>#{NUMBER}) ended (?<ended>fault|exit|stop|refused) calls (?<calls>#{NUMBER}\+#{NUMBER}(?: #{NUMBER}\+#{NUMBER}){0,98})\z/n
    ROUND_LINE = /\Around (?<number>#{NUMBER}) neighbour (?:ok 0|FAILED (?<why>timeout|negative|[1-9][0-9]{0,18})) memory root (?<root>ok|CHANGED) neighbour (?<other>ok|CHANGED|unknown)\z/n
    MEMORY = { 'ok' => :ok, 'CHANGED' => :changed, 'unknown' => :unknown }.freeze
    REACH_LINE = /\Areach (?<surface>[a-z]{1,16}) (?<op>[0-9]{1,2}) (?<count>#{NUMBER})\z/n
    VERDICT_LINE = /\Averdict (?:complete|missing (?<surface>[a-z]{1,16}) (?<op>[0-9]{1,2}))\z/n
    STOPPED_LINE = /\Astopped: (?<reason>[ -~]{1,200})\z/n
    DONE_LINE = /\Adone\z/n

    module_function

    # The surfaces' names in the report, from gen.h's one list.
    def surfaces(root)
      text = File.binread(File.join(root, GUEST, 'gen.h'))
      names = text.scan(/^\s*X\([A-Z]+, "([a-z]+)"\)/n).flatten
      raise Error, "#{GUEST}/gen.h names no surfaces" if names.empty?

      names.freeze
    end

    # The guest's round length, from share.h, and the rounds a budget of seconds buys.
    def rounds_for(root, seconds:)
      match = File.binread(File.join(root, GUEST, 'share.h')).match(/^#define SYSFUZZ_ROUND_MS\s+([1-9][0-9]*)u$/n)
      raise Error, "#{GUEST}/share.h gives no SYSFUZZ_ROUND_MS" unless match
      raise Error, 'a budget is a whole number of seconds from 1' unless seconds.is_a?(Integer) && seconds >= 1

      (seconds * 1000 / Integer(match[1], 10)).clamp(1, ROUNDS_MAX)
    end

    # The most threads a fuzz task runs, from share.h.
    def threads_max(root)
      match = File.binread(File.join(root, GUEST, 'share.h')).match(/^#define SYSFUZZ_THREADS_MAX\s+([1-9][0-9]*)u$/n)
      raise Error, "#{GUEST}/share.h gives no SYSFUZZ_THREADS_MAX" unless match

      Integer(match[1], 10)
    end

    def command_line(seed, rounds, threads) = format('erx.arg=%016x erx.arg=%d erx.arg=%d', seed, rounds, threads)

    def checkpoints(rounds)
      [*Qemu.boot_transcript(memory_mib: MEMORY_MIB),
       { name: 'sysfuzz-seed', pattern: /\Aerx: sysfuzz: seed /n, seconds: 30 }.freeze,
       *(1..rounds).map { |round| { name: "sysfuzz-round-#{round}", pattern: /\Aerx: sysfuzz: round #{round} /n, seconds: ROUND_SECONDS }.freeze },
       { name: 'sysfuzz-done', pattern: /\Aerx: sysfuzz: done\r?\n/n, seconds: 30 }.freeze].freeze
    end

    def number(text)
      value = Integer(text, 10)
      raise ReportError, "#{text} is past 64 bits" if value > COUNT_MAX

      value
    end

    # Reads the root's lines from a serial log, which a guest writes and so is untrusted:
    # every line that starts with the campaign's prefix must be one of its forms, in
    # order (the seed; each round's task lines, numbered from 1 through the run and each
    # with one pair of calls per thread, then its round line, rounds numbered from 1; then
    # reach lines, the verdict and done), with every number within 64 bits and every
    # surface one of names. Raises ReportError on the first that is not.
    def parse(serial, names:)
      lines = serial.b.split("\n").filter_map { |line| LINE.match(line)&.[](:body) }
      raise ReportError, 'no seed line' if lines.empty?

      lines.each_with_index.reduce(empty_report) { |report, (body, index)| take(report, body, index, names) }.then { |report| finish(report) }
    end

    def empty_report = Report.new(seed: nil, rounds_asked: nil, threads: nil, tasks: [].freeze, task_count: 0, nexts: nil, rounds: [].freeze,
                                  reach: {}.freeze, verdict: nil, done: false, stopped: nil)

    # The report with one more line, which must come where it does.
    def take(report, body, index, names)
      raise ReportError, "a line after done: #{body.inspect}" if report.done
      raise ReportError, 'the first line is not the seed' if index.zero? && !SEED_LINE.match?(body) && !STOPPED_LINE.match?(body)

      case body
      in SEED_LINE if index.zero?
        match = SEED_LINE.match(body)
        threads = number(match[:threads])
        report.with(seed: match[:seed], rounds_asked: number(match[:rounds]), threads: threads, nexts: Array.new(threads, 0).freeze)
      in TASK_LINE if report.verdict.nil? && report.reach.empty?
        take_task(report, TASK_LINE.match(body))
      in ROUND_LINE if report.verdict.nil? && report.reach.empty?
        take_round(report, ROUND_LINE.match(body))
      in REACH_LINE if report.verdict.nil?
        take_reach(report, REACH_LINE.match(body), names)
      in VERDICT_LINE if report.verdict.nil?
        match = VERDICT_LINE.match(body)
        report.with(verdict: match[:surface] ? [surface_of(match[:surface], names), op_of(match[:op])] : :complete)
      in DONE_LINE if report.verdict
        report.with(done: true)
      in STOPPED_LINE if report.stopped.nil?
        report.with(stopped: STOPPED_LINE.match(body)[:reason], done: true)
      else
        raise ReportError, "line #{index + 1} of the campaign is not its grammar here: #{body.inspect}"
      end
    end

    def take_task(report, match)
      number = number(match[:number])
      raise ReportError, "task #{number} follows #{report.task_count}" unless number == report.task_count + 1

      calls = match[:calls].split(' ').map { |pair| pair.split('+').map { |text| number(text) }.freeze }
      raise ReportError, "task #{number} names #{calls.size} threads, not #{report.threads}" unless calls.size == report.threads

      calls.each_with_index do |(first, _count), thread|
        raise ReportError, "task #{number} starts thread #{thread} at #{first}, not #{report.nexts[thread]}" unless first == report.nexts[thread]
      end
      ended = match[:ended].to_sym
      raise ReportError, "task #{number} was refused but made calls" if ended == :refused && calls.any? { |_first, count| count.positive? }

      task = Task.new(number: number, ended: ended, calls: calls.freeze)
      report.with(tasks: [*report.tasks, task].freeze, task_count: number, nexts: calls.map(&:sum).freeze)
    end

    # The round's line closes the tasks since the last one.
    def take_round(report, match)
      number = number(match[:number])
      raise ReportError, "round #{number} follows #{report.rounds.size}" unless number == report.rounds.size + 1

      raise ReportError, "round #{number}'s neighbour answered but its memory is unknown" if match[:why].nil? && match[:other] == 'unknown'

      round = Round.new(number: number, tasks: report.tasks, neighbour: match[:why] || :ok,
                        root_memory: MEMORY.fetch(match[:root]), neighbour_memory: MEMORY.fetch(match[:other]))
      report.with(rounds: [*report.rounds, round].freeze, tasks: [].freeze)
    end

    def take_reach(report, match, names)
      key = [surface_of(match[:surface], names), op_of(match[:op])]
      raise ReportError, "reach #{key.join(' ')} twice" if report.reach.key?(key)

      report.with(reach: report.reach.merge(key => number(match[:count])).freeze)
    end

    def surface_of(text, names)
      raise ReportError, "no surface #{text}" unless names.include?(text)

      text
    end

    def op_of(text)
      op = Integer(text, 10)
      raise ReportError, "operation #{op} is past #{OPS_MAX - 1}" unless op < OPS_MAX

      op
    end

    def finish(report)
      raise ReportError, 'no seed line' if report.seed.nil? && report.stopped.nil?

      report
    end

    # Judges a run: the kernel's findings and the campaign's failures, as an Outcome.
    # ended is how QEMU ended when it did not reach the done line, or nil.
    def judge(serial, rounds:, threads:, names:, seed:, cell:, path:, ended: nil)
      frame = CrashFrame.read(serial)
      findings = []
      findings << "kernel stop: #{CrashFrame.report(frame).join(' / ')}" unless frame.status == :absent
      report, failures = begin
        [parse(serial, names: names), []]
      rescue ReportError => error
        [nil, ["the guest's lines: #{error.message}"]]
      end
      unless report
        findings << "hang or end: #{ended}" if ended
        return Outcome.new(seed: seed, cell: cell, serial: path, findings: findings, failures: failures, report: nil)
      end

      # A run the root stopped itself ends early by its own choice, which is the campaign's failure.
      findings << "hang or end: #{ended}" if ended && report.stopped.nil?
      findings.concat(report.rounds.flat_map { |round| round_findings(round) })
      failures.concat(campaign_failures(report, rounds: rounds, threads: threads, seed: seed))
      Outcome.new(seed: seed, cell: cell, serial: path, findings: findings, failures: failures, report: report)
    end

    # A round's findings, each with the round's tasks, whose lines name each thread's calls.
    def round_findings(round)
      tasks = round.tasks.empty? ? 'no tasks' : "tasks #{round.tasks.first.number} to #{round.tasks.last.number}"
      [("the neighbour #{round.neighbour}" unless round.neighbour == :ok),
       ('memory outside the domain changed in the root' if round.root_memory == :changed),
       ('memory outside the domain changed in the neighbour' if round.neighbour_memory == :changed)]
        .compact.map { |what| "round #{round.number}: #{what}; #{tasks}" }
    end

    # The threads of the seed line that no task's line shows a call of.
    def idle_threads(report)
      calls = report.rounds.flat_map(&:tasks).map(&:calls)
      (0...report.threads.to_i).select { |thread| calls.sum { |pairs| pairs.fetch(thread).last }.zero? }
    end

    def campaign_failures(report, rounds:, threads:, seed:)
      unreached = report.reach.select { |_key, count| count.zero? }.keys.map { |key| key.join(' ') }
      [("the root stopped: #{report.stopped}" if report.stopped),
       ("the seed line says #{report.seed}" unless report.seed == format('%016x', seed)),
       ("the seed line says #{report.threads} threads, not #{threads}" unless report.threads == threads),
       *idle_threads(report).map { |thread| "thread #{thread} made no call" },
       ("#{report.rounds.size} rounds, not #{rounds}" unless report.rounds.size == rounds),
       ('no reach lines' if report.reach.empty?),
       ("no input reached #{unreached.join(', ')}" unless unreached.empty?),
       ("the guest's verdict is #{report.verdict.inspect}" unless report.verdict == :complete),
       ('no done line' unless report.done)].compact
    end

    class Run
      # source is the tree the C comes from, which a test may seed with a fault.
      def initialize(root:, source: root, runner: Runner.new(owner_root: root, log_dir: File.join(root, 'build/logs')),
                     compiler: ENV.fetch('ERX_CLANG', ''), linker: ENV.fetch('ERX_LLD', ''), platform: Platform.development(root))
        @root = File.expand_path(root)
        @source = File.expand_path(source)
        @platform = platform
        @runner = runner
        @compiler = compiler
        @linker = linker
        @build = File.join(@root, 'build/native-syscall-fuzz')
      end

      # Runs the campaign for a budget of seconds under accel on cpus CPUs, with threads
      # fuzz threads in each task, from seed or a random one, on the release test kernel
      # built from the tree, and returns its Outcome.
      def call(accel:, seconds:, cpus: 1, threads: 4, seed: Random.new_seed & NativeSyscallFuzz::COUNT_MAX, jobs: 4, build: true)
        rounds = NativeSyscallFuzz.rounds_for(@source, seconds: seconds)
        unless threads.is_a?(Integer) && threads.between?(1, NativeSyscallFuzz.threads_max(@source))
          raise Error, "a task runs 1 to #{NativeSyscallFuzz.threads_max(@source)} threads, not #{threads.inspect}"
        end

        fiasco = Fiasco.new(root: @root, runner: @runner, compiler: @compiler)
        fiasco.build(jobs: jobs) if build
        kernel = fiasco.build_test_kernel(name: 'syscall-fuzz', defines: [], kind: BuildKind::RELEASE, jobs: jobs)
        image = image(fiasco, kernel)
        cell = "#{accel}-#{cpus}cpu"
        directory = File.join(@build, "qemu-#{cell}")
        ended = boot(image: image, accel: accel, cpus: cpus, command_line: NativeSyscallFuzz.command_line(seed, rounds, threads),
                     rounds: rounds, directory: directory)
        serial = Qemu.serial_log(directory)
        NativeSyscallFuzz.judge(File.binread(serial), rounds: rounds, threads: threads, names: NativeSyscallFuzz.surfaces(@source),
                                                      seed: seed, cell: cell, path: serial, ended: ended)
      end

      private

      # Boots the image; nil when the run reached its done line, else how it ended.
      def boot(image:, accel:, cpus:, command_line:, rounds:, directory:)
        Qemu.new(root: @root, runner: @runner)
            .run(platform: @platform, accel: accel, cpus: cpus, image: image.single, memory_mib: MEMORY_MIB,
                 checkpoints: NativeSyscallFuzz.checkpoints(rounds), machine_end: true,
                 command_line: command_line, directory: directory)
        nil
      rescue Error => error
        error.message
      end

      def image(fiasco, kernel)
        native = NativeRoot.new(root: @root, source: @source, runner: @runner, compiler: @compiler, linker: @linker, platform: @platform,
                                fiasco: fiasco)
        program = native.build_task(name: 'syscall-fuzz', sources: PROGRAM_SOURCES, directory: File.join(@build, 'program'), flags: FLAGS)
        root_task = native.build(name: 'syscall-fuzz-root', sources: ROOT_SOURCES, directory: File.join(@build, 'root'), flags: FLAGS)
        BootImage.new(root: @root, runner: @runner, compiler: @compiler, linker: @linker, kernel: kernel)
                 .build(directory: File.join(@build, 'image'), stand_in_root: root_task, programs: { PROGRAM_PATH => program })
      end
    end
  end
end

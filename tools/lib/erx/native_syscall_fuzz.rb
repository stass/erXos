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
  # runs rounds of fuzz tasks beside a neighbour task and prints one line a round, then
  # each operation's reach. A run's outcome holds its findings, which are the kernel's
  # (a stop's crash frame, a missed round line, the neighbour no longer answered), apart
  # from its failures, which are the campaign's own (an operation no input reached, a line
  # that is not the guest's grammar), each with the run's seed, which regenerates every
  # call (test/guest/syscall_fuzz/gen.c).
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

    # One round's line. neighbour is :ok, or what the root said of it: 'timeout',
    # 'negative' or the status it ended with.
    Round = Data.define(:number, :next_index, :tasks, :faults, :exits, :stops, :refused, :neighbour)
    # The run's lines read whole. reach maps [surface, op] to its count; verdict is
    # :complete or [surface, op]; stopped is the root's reason, or nil.
    Report = Data.define(:seed, :rounds_asked, :rounds, :reach, :verdict, :done, :stopped)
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
    SEED_LINE = /\Aseed (?<seed>[0-9a-f]{16}) rounds (?<rounds>[1-9][0-9]{0,6})\z/n
    ROUND_LINE = /\Around (?<number>#{NUMBER}) next (?<next>#{NUMBER}) tasks (?<tasks>#{NUMBER}) faults (?<faults>#{NUMBER}) exits (?<exits>#{NUMBER}) stops (?<stops>#{NUMBER}) refused (?<refused>#{NUMBER}) neighbour (?:ok 0|FAILED (?<why>timeout|negative|[1-9][0-9]{0,18}))\z/n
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

    def command_line(seed, rounds) = format('erx.arg=%016x erx.arg=%d', seed, rounds)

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
    # order (the seed, rounds numbered from 1, then reach lines, the verdict and done),
    # with every number within 64 bits and every surface one of names. Raises
    # ReportError on the first that is not.
    def parse(serial, names:)
      lines = serial.b.split("\n").filter_map { |line| LINE.match(line)&.[](:body) }
      raise ReportError, 'no seed line' if lines.empty?

      lines.each_with_index.reduce(empty_report) { |report, (body, index)| take(report, body, index, names) }.then { |report| finish(report) }
    end

    def empty_report = Report.new(seed: nil, rounds_asked: nil, rounds: [].freeze, reach: {}.freeze, verdict: nil, done: false, stopped: nil)

    # The report with one more line, which must come where it does.
    def take(report, body, index, names)
      raise ReportError, "a line after done: #{body.inspect}" if report.done
      raise ReportError, 'the first line is not the seed' if index.zero? && !SEED_LINE.match?(body) && !STOPPED_LINE.match?(body)

      case body
      in SEED_LINE if index.zero?
        match = SEED_LINE.match(body)
        report.with(seed: match[:seed], rounds_asked: number(match[:rounds]))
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

    def take_round(report, match)
      number = number(match[:number])
      raise ReportError, "round #{number} follows #{report.rounds.size}" unless number == report.rounds.size + 1

      neighbour = match[:why] || :ok
      round = Round.new(number: number, next_index: number(match[:next]), tasks: number(match[:tasks]),
                        faults: number(match[:faults]), exits: number(match[:exits]), stops: number(match[:stops]),
                        refused: number(match[:refused]),
                        neighbour: neighbour)
      report.with(rounds: [*report.rounds, round].freeze)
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
    def judge(serial, rounds:, names:, seed:, cell:, path:, ended: nil)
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
      findings.concat(report.rounds.reject { |round| round.neighbour == :ok }.map { |round| neighbour_finding(report, round) })
      failures.concat(campaign_failures(report, rounds: rounds, seed: seed))
      Outcome.new(seed: seed, cell: cell, serial: path, findings: findings, failures: failures, report: report)
    end

    # A neighbour that stopped answering, with the calls of its round: the run's thread 0
    # from the round before's next index to this one's.
    def neighbour_finding(report, round)
      first = round.number == 1 ? 0 : report.rounds.fetch(round.number - 2).next_index
      "round #{round.number}: the neighbour #{round.neighbour}; calls #{first} to #{round.next_index} of thread 0"
    end

    def campaign_failures(report, rounds:, seed:)
      unreached = report.reach.select { |_key, count| count.zero? }.keys.map { |key| key.join(' ') }
      [("the root stopped: #{report.stopped}" if report.stopped),
       ("the seed line says #{report.seed}" unless report.seed == format('%016x', seed)),
       ("#{report.rounds.size} rounds, not #{rounds}" unless report.rounds.size == rounds),
       ('no reach lines' if report.reach.empty?),
       ("no input reached #{unreached.join(', ')}" unless unreached.empty?),
       ("the guest's verdict is #{report.verdict.inspect}" unless report.verdict == :complete),
       ('no done line' unless report.done)].compact
    end

    class Run
      def initialize(root:, runner: Runner.new(owner_root: root, log_dir: File.join(root, 'build/logs')),
                     compiler: ENV.fetch('ERX_CLANG', ''), linker: ENV.fetch('ERX_LLD', ''), platform: Platform.development(root))
        @root = File.expand_path(root)
        @platform = platform
        @runner = runner
        @compiler = compiler
        @linker = linker
        @build = File.join(@root, 'build/native-syscall-fuzz')
      end

      # Runs the campaign for a budget of seconds under accel on cpus CPUs, from seed or a
      # random one, on the release test kernel built from the tree, and returns its Outcome.
      def call(accel:, seconds:, cpus: 1, seed: Random.new_seed & NativeSyscallFuzz::COUNT_MAX, jobs: 4, build: true)
        rounds = NativeSyscallFuzz.rounds_for(@root, seconds: seconds)
        fiasco = Fiasco.new(root: @root, runner: @runner, compiler: @compiler)
        fiasco.build(jobs: jobs) if build
        kernel = fiasco.build_test_kernel(name: 'syscall-fuzz', defines: [], kind: BuildKind::RELEASE, jobs: jobs)
        image = image(fiasco, kernel)
        cell = "#{accel}-#{cpus}cpu"
        directory = File.join(@build, "qemu-#{cell}")
        ended = boot(image: image, accel: accel, cpus: cpus, rounds: rounds, seed: seed, directory: directory)
        serial = Qemu.serial_log(directory)
        NativeSyscallFuzz.judge(File.binread(serial), rounds: rounds, names: NativeSyscallFuzz.surfaces(@root), seed: seed,
                                                      cell: cell, path: serial, ended: ended)
      end

      private

      # Boots the image; nil when the run reached its done line, else how it ended.
      def boot(image:, accel:, cpus:, rounds:, seed:, directory:)
        Qemu.new(root: @root, runner: @runner)
            .run(platform: @platform, accel: accel, cpus: cpus, image: image.single, memory_mib: MEMORY_MIB,
                 checkpoints: NativeSyscallFuzz.checkpoints(rounds), machine_end: true,
                 command_line: NativeSyscallFuzz.command_line(seed, rounds), directory: directory)
        nil
      rescue Error => error
        error.message
      end

      def image(fiasco, kernel)
        native = NativeRoot.new(root: @root, runner: @runner, compiler: @compiler, linker: @linker, platform: @platform,
                                fiasco: fiasco)
        program = native.build_task(name: 'syscall-fuzz', sources: PROGRAM_SOURCES, directory: File.join(@build, 'program'), flags: FLAGS)
        root_task = native.build(name: 'syscall-fuzz-root', sources: ROOT_SOURCES, directory: File.join(@build, 'root'), flags: FLAGS)
        BootImage.new(root: @root, runner: @runner, compiler: @compiler, linker: @linker, kernel: kernel)
                 .build(directory: File.join(@build, 'image'), stand_in_root: root_task, programs: { PROGRAM_PATH => program })
      end
    end
  end
end

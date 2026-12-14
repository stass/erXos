# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'digest'
require 'fileutils'
require_relative 'abi'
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
  # prints one line a task, with each thread's calls and whether the root's service
  # thread's UTCB past its message registers changed while it ran, and one a round, with
  # whether the neighbour still answered and whether memory outside the fuzz task changed,
  # then each operation's reach. A run's outcome holds its findings, which are the kernel's
  # (a stop's crash frame, a missed round line, the neighbour no longer answered, memory
  # outside the domain changed), apart from its failures, which are the campaign's own (an operation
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
    # The seeded kernel's define (docs/design-fiasco.md, "Verification", the fuzz campaign's
    # row): the bound removed from L4_snd_item_iter::next (fiasco/kernel/src/kern/l4_buf_iter.cpp);
    # the first void item it lets the kernel write past a receiver's message registers prints
    # KERNEL_SEED_PASSED (Thread::transfer_msg_items, thread-ipc.cpp).
    KERNEL_SEED = 'ERX_TEST_SND_ITEM_BOUND'
    KERNEL_SEED_PASSED = 'erx: test seed: the send item bound passed'
    # The committed corpus of findings (docs/design-fiasco.md, "The system-call fuzz
    # campaign"): one Record a file, NAME.txt, which every run replays before it fuzzes.
    CORPUS = "#{GUEST}/corpus"
    CORPUS_NAME = /\A[a-z0-9][a-z0-9-]{0,62}\.txt\z/
    # The draw's sources: the generator, the limits and operation tables the program gives
    # it, and how the program makes a drawn call, which together decide what call a seed,
    # a thread and an index make (limits.h). Their hash, the draw, is printed in the seed line and kept by a record,
    # whose replay under another draw would make other calls.
    DRAW_SOURCES = %w[call.h gen.c gen.h limits.h ops.h].map { |name| "#{GUEST}/#{name}" }.freeze
    # A corpus record's replay makes its calls again in each of this many rounds.
    CORPUS_ROUNDS = 2

    # One fuzz task: its number from 1 through the run, how it ended (:fault, :exit, :stop
    # or :refused, when it never started, or :running, when no line says it ended), and
    # each thread's calls as [first, count]: the thread's calls first to first + count - 1
    # were made, the last perhaps still in flight. A call's number is its place in the
    # thread's list (test/guest/syscall_fuzz/share.h), its index in a fuzz run; a running
    # task's count is unknown and given as UNENDED_CALLS. utcb is :ok, or :changed when the
    # root found its service thread's UTCB past the message registers changed after the
    # task (test/guest/syscall_fuzz/guest.c), and nil while the task runs.
    Task = Data.define(:number, :ended, :calls, :utcb)
    UNENDED_CALLS = 1_000_000
    # One round: its tasks; neighbour is :ok, or what the root said of it: 'timeout',
    # 'negative' or the status it ended with; root_memory and neighbour_memory are :ok,
    # :changed, or for the neighbour's :unknown when it did not answer.
    Round = Data.define(:number, :tasks, :neighbour, :root_memory, :neighbour_memory)
    # The run's lines read whole. draw is the seed line's, the hash of the guest's draw
    # sources it was built from. replay is whether the seed line says the run replays a
    # record. tasks holds the tasks after the last round's line, the one started and not
    # ended among them; reach maps [surface, op] to its count; verdict is :complete or
    # [surface, op]; stopped is the root's reason, or nil.
    # nexts is where each thread's next task starts, as the guest carries it.
    Report = Data.define(:seed, :rounds_asked, :threads, :draw, :replay, :tasks, :task_count, :nexts, :rounds, :reach, :verdict, :done,
                         :stopped)
    # What a run found: findings are the kernel's, failures the campaign's; records holds
    # a Record for each finding, of the calls of the round or of the tasks it names.
    Outcome = Data.define(:seed, :cell, :serial, :findings, :failures, :report, :records) do
      def clean? = findings.empty? && failures.empty?

      # The reach table, per operation of each surface, then each finding and failure with the seed.
      def lines
        table = report ? report.reach.map { |(surface, op), count| format('reach %-9s %2d %d', surface, op, count) } : []
        [*table, *verdicts]
      end

      # Each finding and failure with the cell and the seed, without the reach table.
      def verdicts
        [*findings.map { |text| "FINDING #{cell} seed #{format('%016x', seed)}: #{text}" },
         *failures.map { |text| "FAILED #{cell} seed #{format('%016x', seed)}: #{text}" }]
      end

      # This run's outcome after the corpus's replays, each [name, Outcome]: their findings,
      # failures and records come first, each finding and failure named by its record's file
      # and seed.
      def after_corpus(replays)
        named = lambda do |list|
          replays.flat_map do |name, outcome|
            outcome.public_send(list).map { |text| "corpus #{name} seed #{format('%016x', outcome.seed)}: #{text}" }
          end
        end
        with(findings: [*named.call(:findings), *findings].freeze, failures: [*named.call(:failures), *failures].freeze,
             records: [*replays.flat_map { |_name, outcome| outcome.records }, *records].freeze)
      end
    end

    class ReportError < Error; end

    NUMBER = '(?:0|[1-9][0-9]{0,19})'
    LINE = /\Aerx: sysfuzz: (?<body>.*?)\r?\z/n
    SEED_LINE = /\Aseed (?<seed>[0-9a-f]{16}) rounds (?<rounds>[1-9][0-9]{0,6}) threads (?<threads>[1-9][0-9]?) draw (?<draw>[0-9a-f]{16})(?<replay> replay)?\z/n
    STARTS_LINE = /\Atask (?<number>#{NUMBER}) starts (?<firsts>#{NUMBER}(?: #{NUMBER}){0,98})\z/n
    TASK_LINE = /\Atask (?<number>#{NUMBER}) ended (?<ended>fault|exit|stop|refused) calls (?<calls>#{NUMBER}\+#{NUMBER}(?: #{NUMBER}\+#{NUMBER}){0,98}) utcb (?<utcb>ok|CHANGED)\z/n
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

    # Every record of the corpus in the tree root, in name order, each as [name, Record]. A
    # file of another name, or a record out of its grammar, is refused, never skipped, so no
    # entry of the corpus goes unreplayed; so is a tree without the corpus directory, an
    # entry that is not a file, and a record of more threads than the guest runs, before
    # any record boots.
    def corpus(root)
      directory = File.join(root, CORPUS)
      raise Error, "#{CORPUS} is not a directory" unless File.directory?(directory)

      Dir.children(directory).sort.map do |name|
        raise Error, "#{CORPUS}/#{name} is not named as a record (NAME.txt: lower case, digits, dashes)" unless CORPUS_NAME.match?(name)

        path = File.join(directory, name)
        raise Error, "#{CORPUS}/#{name} is not a file" unless File.file?(path)

        record = begin
          Record.parse(File.binread(path))
        rescue ReportError => error
          raise Error, "#{CORPUS}/#{name}: #{error.message}"
        end
        raise Error, "#{CORPUS}/#{name} names #{record.threads} threads, past #{threads_max(root)}" if record.threads > threads_max(root)

        [name, record]
      end
    end

    # A campaign run: every corpus record of the tree root replayed, in name order, through
    # replay, a callable from the record's file name and the Record to its Outcome, then the
    # fuzzing, through fuzz, a callable to its Outcome, which it returns with the replays'
    # findings, failures and records before its own.
    def campaign(root, replay:, fuzz:)
      replays = corpus(root).map { |name, record| [name, replay.call(name, record)] }
      fuzz.call.after_corpus(replays)
    end

    # The tree's draw: the first 64 bits of the SHA-256 of DRAW_SOURCES, each its path,
    # its length and its bytes, as sixteen lowercase hexadecimal digits.
    def draw(root)
      digest = DRAW_SOURCES.each_with_object(Digest::SHA256.new) do |name, sha|
        bytes = File.binread(File.join(root, name))
        sha << "#{name}\0#{bytes.bytesize}\0" << bytes
      end
      digest.hexdigest[0, 16]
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

    # A fuzz run's command line, or with a record a replay's, whose lists follow as one word a thread.
    def command_line(seed, rounds, threads, record: nil)
      [format('erx.arg=%016x erx.arg=%d erx.arg=%d', seed, rounds, threads),
       *record&.calls&.map { |runs| "erx.arg=#{Record.list_word(runs)}" }].join(' ')
    end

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
    # order (the seed; each round's tasks, each a starts line with one first call per
    # thread and an ended line with one pair of calls per thread, numbered from 1 through
    # the run, then its round line, rounds numbered from 1; then reach lines, the verdict
    # and done), with every number within 64 bits and every surface one of names. Raises
    # ReportError on the first that is not. A task with a starts line and no ended line is
    # kept as :running.
    def parse(serial, names:)
      lines = serial.b.split("\n").filter_map { |line| LINE.match(line)&.[](:body) }
      raise ReportError, 'no seed line' if lines.empty?

      lines.each_with_index.reduce(empty_report) { |report, (body, index)| take(report, body, index, names) }.then { |report| finish(report) }
    end

    def empty_report = Report.new(seed: nil, rounds_asked: nil, threads: nil, draw: nil, replay: false, tasks: [].freeze, task_count: 0, nexts: nil,
                                  rounds: [].freeze, reach: {}.freeze, verdict: nil, done: false, stopped: nil)

    # The report with one more line, which must come where it does.
    def take(report, body, index, names)
      raise ReportError, "a line after done: #{body.inspect}" if report.done
      raise ReportError, 'the first line is not the seed' if index.zero? && !SEED_LINE.match?(body) && !STOPPED_LINE.match?(body)

      case body
      in SEED_LINE if index.zero?
        match = SEED_LINE.match(body)
        threads = number(match[:threads])
        report.with(seed: match[:seed], rounds_asked: number(match[:rounds]), threads: threads, draw: match[:draw], replay: !match[:replay].nil?,
                    nexts: Array.new(threads, 0).freeze)
      in STARTS_LINE if report.verdict.nil? && report.reach.empty? && running(report).nil?
        take_starts(report, STARTS_LINE.match(body))
      in TASK_LINE if report.verdict.nil? && report.reach.empty? && running(report)
        take_task(report, TASK_LINE.match(body))
      in ROUND_LINE if report.verdict.nil? && report.reach.empty? && running(report).nil?
        take_round(report, ROUND_LINE.match(body))
      in REACH_LINE if report.verdict.nil? && running(report).nil?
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

    # The task started and not yet ended, or nil.
    def running(report) = report.tasks.last&.then { |task| task if task.ended == :running }

    # A task's starts line: the next task, each thread at the call it carries on from.
    def take_starts(report, match)
      number = number(match[:number])
      raise ReportError, "task #{number} follows #{report.task_count}" unless number == report.task_count + 1

      firsts = match[:firsts].split(' ').map { |text| number(text) }
      raise ReportError, "task #{number} starts #{firsts.size} threads, not #{report.threads}" unless firsts.size == report.threads

      firsts.each_with_index do |first, thread|
        raise ReportError, "task #{number} starts thread #{thread} at #{first}, not #{report.nexts[thread]}" unless first == report.nexts[thread]
      end
      task = Task.new(number: number, ended: :running, calls: firsts.map { |first| [first, UNENDED_CALLS].freeze }.freeze, utcb: nil)
      report.with(tasks: [*report.tasks, task].freeze, task_count: number)
    end

    # A task's ended line, which follows its starts line and starts each thread where that did.
    def take_task(report, match)
      started = running(report)
      number = number(match[:number])
      raise ReportError, "task #{number} ends while task #{started.number} runs" unless number == started.number

      calls = match[:calls].split(' ').map { |pair| pair.split('+').map { |text| number(text) }.freeze }
      raise ReportError, "task #{number} names #{calls.size} threads, not #{report.threads}" unless calls.size == report.threads

      calls.zip(started.calls).each_with_index do |((first, _count), (start, _unknown)), thread|
        raise ReportError, "task #{number} ends thread #{thread} from #{first}, not #{start}" unless first == start
      end
      ended = match[:ended].to_sym
      raise ReportError, "task #{number} was refused but made calls" if ended == :refused && calls.any? { |_first, count| count.positive? }

      task = Task.new(number: number, ended: ended, calls: calls.freeze, utcb: MEMORY.fetch(match[:utcb]))
      report.with(tasks: [*report.tasks[0...-1], task].freeze, nexts: calls.map(&:sum).freeze)
    end

    # The round's line closes the tasks since the last one; a replay's threads start their lists again.
    def take_round(report, match)
      number = number(match[:number])
      raise ReportError, "round #{number} follows #{report.rounds.size}" unless number == report.rounds.size + 1

      raise ReportError, "round #{number}'s neighbour answered but its memory is unknown" if match[:why].nil? && match[:other] == 'unknown'

      round = Round.new(number: number, tasks: report.tasks, neighbour: match[:why] || :ok,
                        root_memory: MEMORY.fetch(match[:root]), neighbour_memory: MEMORY.fetch(match[:other]))
      report.with(rounds: [*report.rounds, round].freeze, tasks: [].freeze,
                  nexts: report.replay ? Array.new(report.threads, 0).freeze : report.nexts)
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

    # Judges a run: the kernel's findings and the campaign's failures, as an Outcome, with
    # a record of each finding's calls. ended is how QEMU ended when it did not reach the
    # done line, or nil. replayed is the record a replay ran, whose lists the task lines
    # count calls of, or nil for a fuzz run. draw is the tree's (NativeSyscallFuzz.draw), which the
    # seed line must print: an image built from other draw sources made other calls.
    def judge(serial, rounds:, threads:, names:, seed:, draw:, cell:, path:, ended: nil, replayed: nil)
      frame = CrashFrame.read(serial)
      stop = ("kernel stop: #{CrashFrame.report(frame).join(' / ')}" unless frame.status == :absent)
      report, failures = begin
        [parse(serial, names: names), []]
      rescue ReportError => error
        [nil, ["the guest's lines: #{error.message}"]]
      end
      hang = ("hang or end: #{ended}" if ended && report&.stopped.nil?)
      unless report
        return Outcome.new(seed: seed, cell: cell, serial: path, findings: [stop, hang].compact, failures: failures, report: nil,
                           records: [].freeze)
      end

      # A run the root stopped itself ends early by its own choice, which is the campaign's failure.
      # Each finding with its tasks and the short kind its record keeps, which a replay's finding matches.
      found = report.rounds.flat_map { |round| [*task_findings(round.tasks, round.number), *round_findings(round).map { |text| [text, round.tasks, text] }] }
      found += task_findings(report.tasks, report.rounds.size + 1)
      found += [[stop, 'kernel stop'], [hang, 'hang or end']].select(&:first).map do |text, kind|
        named = tasks_named(report.tasks)
        ["#{text}; #{named}", report.tasks, "#{kind}; #{named}"]
      end
      failures.concat(campaign_failures(report, rounds: rounds, threads: threads, seed: seed, draw: draw, replay: !replayed.nil?))
      # A seed line of other threads or another draw than asked is a failure already, and its tasks name no
      # thread of the record, or calls the tree would not make again.
      records = report.threads == threads && report.draw == draw ? found.filter_map do |_text, tasks, kind|
        Record.of_tasks(seed: seed, threads: threads, draw: report.draw, tasks: tasks, found: kind, replayed: replayed)
      end : []
      Outcome.new(seed: seed, cell: cell, serial: path, findings: found.map(&:first), failures: failures, report: report,
                  records: records.freeze)
    end

    def tasks_named(tasks) = tasks.empty? ? 'no tasks' : "tasks #{tasks.first.number} to #{tasks.last.number}"

    # The tasks of round after which the root found its service thread's UTCB changed, each
    # a finding of its own task alone, whose record holds just that task's calls.
    def task_findings(tasks, round)
      tasks.select { |task| task.utcb == :changed }.map do |task|
        text = "round #{round}: memory outside the domain changed in the root's service thread's UTCB; #{tasks_named([task])}"
        [text, [task], text]
      end
    end

    # A round's findings, each with the round's tasks, whose lines name each thread's calls.
    def round_findings(round)
      [("the neighbour #{round.neighbour}" unless round.neighbour == :ok),
       ('memory outside the domain changed in the root' if round.root_memory == :changed),
       ('memory outside the domain changed in the neighbour' if round.neighbour_memory == :changed)]
        .compact.map { |what| "round #{round.number}: #{what}; #{tasks_named(round.tasks)}" }
    end

    # What a finding says, without its round and its tasks, and of a kernel stop or a hang
    # only which it was, so a replay's finding matches the record's.
    def finding_kind(text)
      text.sub(/\Around [0-9]+: /, '').sub(/; (?:no tasks|tasks [0-9]+ to [0-9]+)\z/, '').sub(/\A(kernel stop|hang or end)(?::.*)?\z/m, '\1')
    end

    # Whether a replay's outcome finds what the record found. Only a run whose seed line
    # says it replayed the record's seed with its threads and draw counts: a boot that never started
    # the guest, or ran another run, ends as a "hang or end" that replayed nothing.
    def reproduces(record, outcome)
      report = outcome.report
      return false unless report&.replay && report.seed == format('%016x', record.seed) && report.threads == record.threads &&
                          report.draw == record.draw

      kind = finding_kind(record.found)
      outcome.findings.any? { |text| finding_kind(text) == kind }
    end

    # The record shrunk to calls whose replay still finds what it found (Minimizer);
    # replay is a callable from a Record to its replay's Outcome, such as Run#replay's.
    # A record whose own replay does not find it is refused, since no drop could be judged.
    def minimize(record, replay:, log: ->(_line) {})
      whole = replay.call(record)
    raise Error, "the record does not reproduce: its replay (#{whole.serial}) does not find #{record.found}" unless reproduces(record, whole)

      Minimizer.new(reproduces: ->(candidate) { reproduces(candidate, replay.call(candidate)) }, log: log).call(record)
    end

    # The threads of the seed line that no task's line shows a call of.
    def idle_threads(report)
      calls = report.rounds.flat_map(&:tasks).map(&:calls)
      (0...report.threads.to_i).select { |thread| calls.sum { |pairs| pairs.fetch(thread).last }.zero? }
    end

    # The campaign's failures; a replay's few calls need not reach every operation or call from every thread.
    def campaign_failures(report, rounds:, threads:, seed:, draw:, replay:)
      unreached = report.reach.select { |_key, count| count.zero? }.keys.map { |key| key.join(' ') }
      [("the root stopped: #{report.stopped}" if report.stopped),
       ("the seed line says #{report.seed}" unless report.seed == format('%016x', seed)),
       ("the seed line says #{report.threads} threads, not #{threads}" unless report.threads == threads),
       ("the seed line says draw #{report.draw}, not the tree's #{draw}" unless report.draw == draw || report.stopped),
       ("the seed line says replay #{report.replay}, not #{replay}" unless report.replay == replay || report.stopped),
       *(replay ? [] : idle_threads(report).map { |thread| "thread #{thread} made no call" }),
       ("#{report.rounds.size} rounds, not #{rounds}" unless report.rounds.size == rounds),
       ('no reach lines' if report.reach.empty?),
       ("no input reached #{unreached.join(', ')}" unless replay || unreached.empty?),
       ("the guest's verdict is #{report.verdict.inspect}" unless replay || report.verdict == :complete),
       ('no done line' unless report.done)].compact
    end

    RECORD_TEXT = /\Asysfuzz finding\nseed (?<seed>[0-9a-f]{16})\ndraw (?<draw>[0-9a-f]{16})\nfound (?<found>[ -~]{1,300})\n(?<threads>(?:thread [0-9] [0-9+,]{3,4096}\n){1,9})\z/n
    RECORD_THREAD = /\Athread (?<thread>[0-9]) (?<word>[0-9]{1,19}\+[0-9]{1,19}(?:,[0-9]{1,19}\+[0-9]{1,19})*)\z/n

    # A finding's record: the run's seed, its threads, the draw the guest made its calls
    # with (NativeSyscallFuzz.draw), and each thread's calls in the
    # order that thread made them, as runs [first, count] of gen.c's indices; found is
    # what the run found (docs/design-fiasco.md, "The system-call fuzz campaign"). Its text
    # is lines of the grammar below, its replay the command line's list words.
    Record = Data.define(:seed, :threads, :draw, :calls, :found) do
      # The list word of one thread: FIRST+COUNT runs joined by commas, 0+0 for none.
      def self.list_word(runs) = runs.empty? ? '0+0' : runs.map { |first, count| "#{first}+#{count}" }.join(',')

      # The record of the tasks' calls, in a fuzz run their numbers, in a replay the
      # replayed record's calls at those numbers; nil for no tasks.
      def self.of_tasks(seed:, threads:, draw:, tasks:, found:, replayed:)
        return nil if tasks.empty?

        calls = (0...threads).map do |thread|
          first = tasks.first.calls.fetch(thread).first
          count = tasks.sum { |task| task.calls.fetch(thread).last }
          replayed ? Runs.take(replayed.calls.fetch(thread), first, count) : Runs.normal([[first, count]])
        end
        new(seed: seed, threads: threads, draw: draw, calls: calls.freeze, found: found)
      end

      # A record from its text, which must be the grammar's whole, each thread once in order.
      def self.parse(text)
        match = RECORD_TEXT.match(text.b) or raise ReportError, 'a finding record is not its grammar'
        calls = match[:threads].split("\n").each_with_index.map do |line, thread|
          words = RECORD_THREAD.match(line)
          raise ReportError, "a finding record's line #{line.inspect} is not thread #{thread}'s" unless words && Integer(words[:thread], 10) == thread

          Runs.normal(words[:word].split(',').map { |run| run.split('+').map { |text| NativeSyscallFuzz.number(text) } })
        end
        new(seed: Integer(match[:seed], 16), threads: calls.size, draw: match[:draw], calls: calls.freeze, found: match[:found])
      end

      def text
        ["sysfuzz finding\n", format("seed %016x\n", seed), "draw #{draw}\n", "found #{found}\n",
         *calls.each_with_index.map { |runs, thread| "thread #{thread} #{Record.list_word(runs)}\n" }].join
      end

      def size = calls.sum { |runs| Runs.size(runs) }

      def with_thread(thread, runs) = with(calls: calls.each_with_index.map { |old, index| index == thread ? runs : old }.freeze)
    end

    # A thread's list as runs [first, count] of indices, in order: the pure operations the
    # record and the minimizer need.
    module Runs
      module_function

      def size(runs) = runs.sum(&:last)

      # Without empty runs, and with each run that ends where the next starts joined to it.
      def normal(runs)
        runs.reject { |_first, count| count.zero? }.each_with_object([]) do |(first, count), out|
          if out.any? && out.last.sum == first
            out[-1] = [out.last.first, out.last.last + count].freeze
          else
            out << [first, count].freeze
          end
        end.freeze
      end

      # The calls from number from to from + count - 1 of the list, as runs.
      def take(runs, from, count)
        at = 0
        normal(runs.filter_map do |first, length|
          start = from.clamp(at, at + length)
          stop = (from + count).clamp(at, at + length)
          at += length
          [first + start - (at - length), stop - start] if stop > start
        end)
      end

      # The list without its calls from number from to from + count - 1.
      def drop(runs, from, count) = normal(take(runs, 0, from) + take(runs, from + count, size(runs)))
    end

    # Shrinks a finding's record to calls that still reproduce it, by dropping calls and
    # running the rest in order again (docs/design-fiasco.md, "The system-call fuzz
    # campaign"): first each thread's whole list, then for each thread chunks of its list,
    # halving the chunk when no chunk can go, until no single call can; last the threads
    # past the last that still calls, which a thread's number keeps from renumbering.
    # reproduces is a callable from a Record to whether its replay finds what it found;
    # log, if given, is told each step.
    class Minimizer
      def initialize(reproduces:, log: ->(_line) {})
        @reproduces = reproduces
        @log = log
      end

      def call(record)
        record = (0...record.threads).reduce(record) { |kept, thread| try(kept, kept.with_thread(thread, [].freeze), "thread #{thread} whole") }
        record = (0...record.threads).reduce(record) { |kept, thread| shrink(kept, thread) }
        last = record.calls.rindex { |runs| !runs.empty? }
        return record if last.nil? || last + 1 == record.threads

        try(record, record.with(threads: last + 1, calls: record.calls.take(last + 1).freeze), "threads to #{last + 1}")
      end

      private

      def try(kept, candidate, what)
        kept_it = @reproduces.call(candidate)
        @log.call("#{kept_it ? 'dropped' : 'kept'} #{what}: #{candidate.size} calls")
        kept_it ? candidate : kept
      end

      # ddmin's complement steps over one thread's list.
      def shrink(record, thread)
        chunks = 2
        loop do
          runs = record.calls.fetch(thread)
          size = Runs.size(runs)
          return record if size.zero?

          length = (size + chunks - 1) / chunks
          dropped = (0...size).step(length).lazy.map do |from|
            candidate = record.with_thread(thread, Runs.drop(runs, from, length))
            try(record, candidate, "thread #{thread} calls #{from}+#{length}").then { |kept| kept.equal?(candidate) ? kept : nil }
          end.find(&:itself)
          if dropped
            record = dropped
            chunks = [chunks - 1, 2].max
          else
            return record if length == 1

            chunks = [chunks * 2, size].min
          end
        end
      end
    end

    class Run
      # source is the tree the C comes from, which a test may seed with a fault; seeded
      # boots the kernel built with KERNEL_SEED, in directories of its own. A Run builds
      # its kernel and boot image at its first boot and boots that image every time after,
      # so a minimizer's replays differ only in their command lines.
      def initialize(root:, source: root, runner: Runner.new(owner_root: root, log_dir: File.join(root, 'build/logs')),
                     compiler: ENV.fetch('ERX_CLANG', ''), linker: ENV.fetch('ERX_LLD', ''), platform: Platform.development(root),
                     seeded: false)
        @root = File.expand_path(root)
        @source = File.expand_path(source)
        @seeded = seeded
        @platform = platform
        @runner = runner
        @compiler = compiler
        @linker = linker
        @build = File.join(@root, 'build/native-syscall-fuzz')
      end

      # Runs the campaign under accel on cpus CPUs on the release test kernel built from
      # the tree (seeded when asked): first each record of the tree's corpus, replayed
      # for CORPUS_ROUNDS rounds, then fuzzing for a budget of seconds with threads fuzz
      # threads in each task, from seed or a random one. Returns the fuzzing's Outcome
      # with the replays' findings and failures before its own. Each finding's record is
      # written into the directory findings, if given.
      def call(accel:, seconds:, cpus: 1, threads: 4, seed: Random.new_seed & NativeSyscallFuzz::COUNT_MAX, jobs: 4, build: true,
               findings: nil)
        rounds = NativeSyscallFuzz.rounds_for(@source, seconds: seconds)
        replay = lambda do |name, record|
          run(accel: accel, cpus: cpus, seed: record.seed, rounds: CORPUS_ROUNDS, threads: record.threads, record: record, jobs: jobs,
              build: build, findings: findings, place: "-corpus-#{File.basename(name, '.txt')}")
        end
        fuzz = -> { run(accel: accel, cpus: cpus, seed: seed, rounds: rounds, threads: threads, record: nil, jobs: jobs, build: build, findings: findings) }
        NativeSyscallFuzz.campaign(@source, replay: replay, fuzz: fuzz)
      end

      # Replays a finding's record for rounds rounds, each making every thread's list
      # again from its first call, and returns its Outcome. place names its boot's directory
      # beside its cell's, as run's does.
      def replay(record, accel:, rounds:, cpus: 1, jobs: 4, build: true, findings: nil, place: '')
        unless rounds.is_a?(Integer) && rounds.between?(1, ROUNDS_MAX)
          raise Error, "a replay runs 1 to #{ROUNDS_MAX} rounds, not #{rounds.inspect}"
        end

        run(accel: accel, cpus: cpus, seed: record.seed, rounds: rounds, threads: record.threads, record: record, jobs: jobs, build: build,
            findings: findings, place: place)
      end

      # Shrinks a finding's record by replaying it for rounds rounds after each drop
      # (NativeSyscallFuzz.minimize) and returns the smallest record that still reproduces.
      # Its boots have a directory of this process's own, so no other run writes their serial log.
      def minimize(record, accel:, rounds: CORPUS_ROUNDS, cpus: 1, jobs: 4, build: true, log: ->(_line) {})
        place = "-minimize-#{Process.pid}"
        replayer = ->(candidate) { replay(candidate, accel: accel, rounds: rounds, cpus: cpus, jobs: jobs, build: build, place: place) }
        NativeSyscallFuzz.minimize(record, replay: replayer, log: log)
      end

      private

      # place names the boot's directory beside its cell's, so no boot's serial log overwrites another's.
      def run(accel:, cpus:, seed:, rounds:, threads:, record:, jobs:, build:, findings:, place: '')
        unless threads.is_a?(Integer) && threads.between?(1, NativeSyscallFuzz.threads_max(@source))
          raise Error, "a task runs 1 to #{NativeSyscallFuzz.threads_max(@source)} threads, not #{threads.inspect}"
        end

        refuse_other_draw(record) if record
        command_line = NativeSyscallFuzz.command_line(seed, rounds, threads, record: record)
        limit = ABI::Codec.new(ABI::Generator.plan(root: @root).schema).constant('boot_strings_max')
        raise Error, "the command line takes #{command_line.bytesize} bytes, past the boot's #{limit}" if command_line.bytesize > limit

        image = @image ||= begin
          fiasco = Fiasco.new(root: @root, runner: @runner, compiler: @compiler)
          fiasco.build(jobs: jobs) if build
          image(fiasco, kernel(fiasco, jobs))
        end
        cell = "#{accel}-#{cpus}cpu"
        directory = File.join(@build, "qemu-#{cell}#{suffix}#{place}")
        ended = boot(image: image, accel: accel, cpus: cpus, command_line: command_line, rounds: rounds, directory: directory)
        serial = Qemu.serial_log(directory)
        outcome = NativeSyscallFuzz.judge(File.binread(serial), rounds: rounds, threads: threads, names: NativeSyscallFuzz.surfaces(@source),
                                                                seed: seed, draw: NativeSyscallFuzz.draw(@source), cell: cell, path: serial, ended: ended, replayed: record)
        write_records(outcome, findings) if findings
        outcome
      end

      # A record's calls are what its draw made of its indices; the tree's draw would make
      # others, so its replay could pass without the calls that found it.
      def refuse_other_draw(record)
        draw = NativeSyscallFuzz.draw(@source)
        return if record.draw == draw

        raise Error, "the record of seed #{format('%016x', record.seed)} was drawn by draw #{record.draw}, and this tree's " \
                     "#{DRAW_SOURCES.join(', ')} make draw #{draw}, which would replay other calls: re-record it: remove it, " \
                     'find its defect again with this tree on a kernel that has it (the syscall_fuzz_full suite, or ' \
                     'Run.new(seeded: true) for the seeded kernel, with findings:), shrink the finding with ' \
                     'tools/syscall_fuzz_minimize.rb (--seeded for the seeded kernel) and commit it under the old name'
      end

      # Each record into its own file, named by the seed, the cell and the time.
      def write_records(outcome, directory)
        FileUtils.mkdir_p(directory)
        stamp = Time.now.utc.strftime('%Y%m%dT%H%M%S')
        outcome.records.each_with_index do |record, index|
          File.write(File.join(directory, format('finding-%016x-%s-%s-%d.txt', record.seed, outcome.cell, stamp, index + 1)), record.text)
        end
      end

      # The seeded run's part of the kernel's and the cell's directory names.
      def suffix = @seeded ? '-seeded' : ''

      def kernel(fiasco, jobs)
        defines = @seeded ? ["-D#{KERNEL_SEED}"] : []
        fiasco.build_test_kernel(name: "syscall-fuzz#{suffix}", defines: defines, kind: BuildKind::RELEASE, jobs: jobs)
      end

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
        root_task = native.build(name: 'syscall-fuzz-root', sources: ROOT_SOURCES, directory: File.join(@build, 'root'),
                                 flags: [*FLAGS, "-DSYSFUZZ_DRAW=UINT64_C(0x#{NativeSyscallFuzz.draw(@source)})"])
        BootImage.new(root: @root, runner: @runner, compiler: @compiler, linker: @linker, kernel: kernel)
                 .build(directory: File.join(@build, 'image'), stand_in_root: root_task, programs: { PROGRAM_PATH => program })
      end
    end
  end
end

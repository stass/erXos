# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'digest'
require 'fileutils'
require 'securerandom'
require 'time'
require_relative 'bench_record'
require_relative 'bench_session'
require_relative 'bench_side_by_side'
require_relative 'bench_suite'
require_relative 'card_settings'
require_relative 'board_record'
require_relative 'board_run'
require_relative 'board_walk'
require_relative 'boot_partition'
require_relative 'bounded_file'
require_relative 'error'
require_relative 'ipcbench'
require_relative 'json_input'
require_relative 'l4re_bench'
require_relative 'line_escape'
require_relative 'native_bench'
require_relative 'netboot'
require_relative 'netboot_entry'
require_relative 'output_directory'
require_relative 'sel4_bench'
require_relative 'sel4_build'

module Erx
  # L4Re on the Raspberry Pi 4 (docs/design-bench.md, "L4Re on the board"). The board
  # build's bootstrap.raw is laid out as a bench set whose device tree keeps one CPU, and
  # netbooted as a queue of one entry with the found target as the way back. The run asks
  # the board to reboot, reads the console to `Benchmarks done.` or the run's deadline,
  # types the kernel debugger's reboot (ESC, ^, Return), and waits for erXos's banner from
  # the way back; the link is pointed back at the found target however the run ends. The
  # run's log is imported as a record of environment pi4-4gb-l4re, its cells through
  # L4Re's importer (Ipcbench), and set beside erXos's newest board record of the
  # benchmark.
  #
  # seL4 Microkit's guest runs the same way as a Guest of its own (SEL4,
  # docs/design-bench.md, "seL4 Microkit on the board"): its loader image laid out at the
  # address it is linked for, its client's lines read by its own importer (Sel4Bench), and
  # no keys typed after its done line, since the client resets the board itself.
  #
  # Every byte of the board's is untrusted: lines are only classified, and what the run
  # shows of them goes through LineEscape.
  module L4ReBoard
    # A system the board run boots in erXos's place: its name, the build it boots (a
    # Build of root answering built?, record, record_path and bootable), its done
    # checkpoint (a pattern and its seconds), the keys typed after the done line or its
    # deadline to bring the board back, the address its bootable is loaded at (nil:
    # erXos's), whether the board's tree keeps one CPU, and its importer of console lines
    # (lines, benchmark:, cells:) answering cells and refusals.
    Guest = Data.define(:system, :build, :done, :return_keys, :load_address, :boot_cpu_only, :importer) do
      def environment = BenchRecord::Environment.new(kind: 'pi4', model: nil, cpus: 1, system: system, details: {}).name
    end
    # L4Re's bootable, as Build#bootable names it for both guests.
    L4ReBootable = Data.define(:build) do
      def built? = build.built?
      def record = build.record
      def record_path = build.record_path
      def bootable = build.bootstrap
    end
    Sel4Bootable = Data.define(:build) do
      def built? = build.built? && File.file?(bootable)
      def record = build.record
      def record_path = build.record_path
      def bootable = build.loader
    end
    DEBUGGER_REBOOT_KEYS = ["\e", '^', "\r"].freeze
    # The board build's output (L4ReBuild::TARGETS).
    BUILD = 'build/l4re-raspi4b'
    BOOTABLE = 'bootstrap.raw'
    LOG = 'console.log'
    L4RE = Guest.new(
      system: 'l4re', build: ->(root) { L4ReBootable.new(build: L4ReBench::Build.new(directory: File.join(root, BUILD), bootable: BOOTABLE)) },
      done: L4ReBench::DONE, return_keys: DEBUGGER_REBOOT_KEYS, load_address: nil, boot_cpu_only: true,
      importer: Ipcbench.method(:import)
    )
    SEL4 = Guest.new(
      system: Sel4Bench::SYSTEM,
      build: ->(root) { Sel4Bootable.new(build: Sel4Bench::Build.new(directory: File.join(root, Erx::Sel4Build.board('raspi4b').output))) },
      done: Sel4Bench::DONE, return_keys: [], load_address: Erx::Sel4Build.board('raspi4b').load_address, boot_cpu_only: false,
      importer: Sel4Bench.method(:import)
    )
    GUESTS = [L4RE, SEL4].to_h { |guest| [guest.environment, guest] }.freeze
    ENVIRONMENT = L4RE.environment
    # From the debugger's reboot to erXos's banner.
    RETURN_SECONDS = BoardRun::BOOT_SECONDS
    # Fiasco's kernel debugger's reboot, key by key: ESC enters the debugger from the
    # console, ^ asks for the reboot, and Return confirms it (the debugger answers ^ with
    # `Return reboots, "k" enters L4 kernel debugger...`). The pause before each key after
    # the first lets the debugger take the one before.
    TYPE_PAUSE_SECONDS = 1
    # A line Fiasco prints for each CPU it starts: the boot CPU's identification
    # registers, or a further CPU that has the boot CPU's.
    STARTED_CPU = /\ACPU(?<cpu>\d{1,4})(?:: ID_PFR| booted \(same IDs as CPU)/n
    NOT_RETURNED = 'the board did not come back to erXos by the deadline: reset it by hand (a power cycle); ' \
                   'the link names the found target again, so it comes back on it'

    # The run's state: its phase (:running to the done line, :returning to the banner), the
    # phase's deadline in the clock's seconds, whether the done line came, and how the run
    # ended (nil while it runs).
    State = Data.define(:phase, :deadline, :done, :ending) do
      def ended? = !ending.nil?
    end
    # What a run left: its directory and log, whether `Benchmarks done.` came, and how it
    # ended: returned, not_returned, or the console's or a signal's ending.
    Ran = Data.define(:directory, :log, :done, :ending)

    module_function

    # What the run keeps of a console line: :done, :banner (erXos's), or nil.
    def classify(text, _stop, guest: L4RE)
      if guest.done.fetch(:pattern).match?(text) then :done
      elsif BoardLog::BANNER.match?(text) then :banner
      end
    end

    def start(at:, guest: L4RE) = State.new(phase: :running, deadline: at + guest.done.fetch(:seconds), done: false, ending: nil)

    # The next state after event (a BoardWalk event whose lines carry classify's value)
    # and the action it asks for: :reboot when the debugger's reboot is to be typed, else
    # nil. The run's deadline types the reboot too, since the debugger may still answer
    # when ipcbench has not finished. erXos's banner before the done line means the board
    # came back to erXos without the guest finishing: the queue's entry did not boot it, or
    # the guest stopped and the board reset (seL4's client arms the watchdog as it starts).
    # The run ends there, typing nothing into erXos. Pure.
    def step(state, event)
      case [state.phase, event]
      in [_, BoardWalk::Stop] then [state.with(ending: event.ending), nil]
      in [:running, BoardWalk::Line] if event.kept == :done then [returning(state, event.at, done: true), :reboot]
      in [:running, BoardWalk::Line] if event.kept == :banner then [state.with(ending: 'banner_first'), nil]
      in [:running, _] if event.at >= state.deadline then [returning(state, event.at, done: false), :reboot]
      in [:returning, BoardWalk::Line] if event.kept == :banner then [state.with(ending: 'returned'), nil]
      in [:returning, _] if event.at >= state.deadline then [state.with(ending: 'not_returned'), nil]
      else [state, nil]
      end
    end

    def returning(state, at, done:) = state.with(phase: :returning, deadline: at + RETURN_SECONDS, done: done)

    # What the run says of its ended state for guest. Pure.
    def said(state, guest:)
      line = "done line (#{guest.done.fetch(:name)})"
      seen = state.done ? "the #{line}" : "no #{line} by the deadline"
      by_hand = guest.return_keys.empty? ? 'a power cycle' : "its kernel debugger's reboot (ESC then ^) or a power cycle"
      case state.ending
      when 'returned' then "#{seen}; erXos's banner came from the way back"
      when 'not_returned' then "#{seen}; #{NOT_RETURNED}"
      when 'banner_first'
        "no #{line}; erXos's banner came before it: #{guest.system} did not boot from the queue's entry, " \
          'or stopped and the board reset; nothing was typed'
      else "#{seen}; the run ended: #{state.ending}; if the board is still in #{guest.system}, #{by_hand} resets it"
      end
    end

    # The lines of L4Re's run: the log's up to its first done line, which the run's log
    # runs past to erXos's return boot and its own CPUs; all of them when none is done.
    def run_lines(lines, guest: L4RE)
      done = lines.index { |line| guest.done.fetch(:pattern).match?(line) }
      done ? lines.first(done + 1) : lines
    end

    # The CPUs lines say Fiasco started, in order.
    def started_cpus(lines) = lines.filter_map { |line| STARTED_CPU.match(line.b)&.[](:cpu)&.to_i }.uniq.sort

    # The cells of benchmark L4Re's board run asks: the landing cells with an l4re
    # counterpart, as a session asks them.
    def asked(benchmark, guest: L4RE) = BenchSuite::BOOTS.keys.flat_map { |boot| BenchSession.cells(benchmark, boot, guest.system) }

    # Lays bootstrap.raw out as a bench set whose tree keeps one CPU, in a fresh
    # directory under build/bench-board/l4re; answers its boot set (Netboot::BootSet).
    def lay_out(root:, runner:, platform:, compiler:, linker:, guest: L4RE)
      build = guest.build.call(root)
      raise Error, "bench: #{guest.system}'s board run needs #{build.bootable} and its build record: tools/erx build " \
                   "#{guest == L4RE ? 'l4re' : 'sel4'} --platform raspi4b" unless build.built?

      build.record
      directory = OutputDirectory.fresh(root: root, path: File.join(root, NativeBench::BoardSets::DIRECTORY, guest.system))
      set = BootPartition.lay_out_set(root: root, runner: runner, platform: platform, build_kind: BuildKind::DEVELOPMENT,
                                      bootable: build.bootable, directory: directory, compiler: compiler, linker: linker,
                                      boot_cpu_only: guest.boot_cpu_only, load_address: guest.load_address)
      Netboot.boot_set(File.dirname(set.files), record: BootPartition::SET_RECORD)
    end

    # The record of L4Re's board run of benchmark name from its console log and the build
    # record at subject, written under history; answers [the run directory, the record].
    # What the set's config.txt set, the ARM clock and total_mem (CardSettings), comes
    # from the set's build record the run left beside log, whose SHA-256 the run's details
    # keep; a log without it is refused.
    # revision is the harness's (SourceRevision::Revision). A log in which Fiasco started
    # more than one CPU is refused: ipcbench's threads have a known placement only on one.
    def import(name, subject:, log:, root:, history:, revision:, guest: L4RE)
      benchmark = BenchSuite.benchmark(name)
      bytes = BoundedFile.read(log, maximum: BenchRecord::LOG_BYTES)
      lines = run_lines(bytes.split(/\r?\n/n), guest: guest)
      cpus = started_cpus(lines)
      raise Error, "bench import: #{log} shows Fiasco starting CPUs #{cpus.join(', ')}; only a one-CPU boot is imported" if
        cpus.size > 1

      answer = guest.importer.call(lines, benchmark: name, cells: asked(benchmark, guest: guest))
      card, card_sha256 = set_card(log)
      record = BenchRecord::Record.new(
        environment: BenchRecord::Environment.new(kind: 'pi4', model: nil, cpus: 1, system: guest.system,
                                                  details: { CardSettings::MEMORY_KEY => card.memory_mib }.compact),
        subject: BenchRecord::Subject.new(revision: revision.commit, dirty: revision.dirty, details: subject_record(subject)),
        run: BenchRecord::Run.new(date: File.mtime(log).utc, started_by: 'manual', load: nil, host_cpus: nil, reused_from: nil,
                                  details: { CardSettings::CLOCK_KEY => card.arm_clock_hz, 'set_record_sha256' => card_sha256,
                                             'refused' => answer.fetch(:refused) }),
        boots: [BenchRecord::Boot.new(position: 1, clock: nil, cells: answer.fetch(:cells), details: {})]
      )
      [BenchRecord.write(record, history: history, erxos_root: root, logs: [{ serial: bytes }]), record]
    end

    # What the build record of the set the run booted, beside log, states of its card, and
    # that record's SHA-256. A log without the record is refused.
    def set_card(log)
      path = File.join(File.dirname(log), BootPartition::SET_RECORD)
      label = "bench import: #{path}"
      raise Error, "#{label}: no build record of the set the run booted beside its log" unless File.file?(path)

      bytes = BoundedFile.read(path, maximum: BootPartition::RECORD_BYTES)
      [CardSettings.read(JsonInput.parse(bytes, max_bytes: BootPartition::RECORD_BYTES, label: label), label: label),
       Digest::SHA256.hexdigest(bytes)]
    end

    # The build record at path: a JSON object of printable ASCII, as L4ReBench::Build reads it.
    def subject_record(path)
      value = JsonInput.parse(BoundedFile.read(path, maximum: 1 << 20), max_bytes: 1 << 20, label: path)
      raise Error, "#{path} is not a JSON object of printable ASCII" unless BenchRecord.plain_hash?(value) && L4ReBench.printable?(value)

      value
    end

    # The board's side-by-side table of benchmark: record beside erXos's newest board
    # record of it under history, as lines for the terminal (escaped at its sink).
    def table(benchmark, record, history:, guest: L4RE)
      runs = [newest_erxos(benchmark.name, history: history), record].compact
                                                                     .map { |each| BenchSideBySide::Run.new(round: 0, record: each) }
      BenchSideBySide.render(BenchSideBySide.board_tables(benchmark, runs, systems: ['erxos', guest.system]))
    end

    # erXos's newest board record of benchmark name under history, or nil.
    def newest_erxos(name, history:)
      directory = File.join(history, 'bench', BoardRun::ENVIRONMENT)
      return nil unless File.directory?(directory)

      Dir.children(directory).sort.reverse_each do |run|
        next unless File.file?(File.join(directory, run, BenchRecord::MANIFEST))

        record = BenchRecord.read(File.join(directory, run))
        return record if record.boots.any? { |boot| boot.cells.any? { |cell| cell.benchmark == name } }
      end
      nil
    end

    # L4Re's board run: effects around step. www is the served link; shell asks the board
    # to reboot (BoardRun::Ssh); prepare makes the queue as Netboot.prepare does, given its
    # keywords but runner and fsimg; console opens the console with a log path and the
    # classifier (BoardConsole.open); clock gives monotonic seconds; pause sleeps; out
    # takes the run's lines.
    class Run
      def initialize(root:, www:, shell:, prepare:, console:, clock:, out:, pause: Kernel.method(:sleep), guest: L4RE)
        @guest = guest
        @root = File.expand_path(root)
        @link = File.expand_path(www)
        @shell = shell
        @prepare = prepare
        @console = console
        @clock = clock
        @out = out
        @pause = pause
      end

      # Runs set, the boot set lay_out answered, signed with the key at key; answers Ran.
      def call(set:, key:)
        Netboot.locked(@link) do
          found = Netboot.found(@link)
          raise Error, "bench: #{BoardRun::QUEUE_LEFT}" if found.target && NetbootEntry.entries(found.target) > 1

          queue = @prepare.call(root: @link, sets: [set], names: [SecureRandom.hex(16)], key: key, found: found)
          begin
            served(queue, set)
          ensure
            point_back(found, queue)
          end
        end
      end

      private

      def served(queue, set)
        directory = run_directory
        log = File.join(directory, LOG)
        # The set's build record goes beside the log, where the import reads what its card set.
        record = File.join(File.dirname(set.directory), BootPartition::SET_RECORD)
        raise Error, "bench: #{@guest.system}'s set #{set.directory} has no build record beside it" unless File.file?(record)

        FileUtils.cp(record, directory)
        console = @console.call(log: log, classify: ->(text, stop) { L4ReBoard.classify(text, stop, guest: @guest) })
        begin
          Netboot.point(root: @link, target: queue)
          say("bench: #{LineEscape.escape(@link)} serves #{@guest.system}'s queue; the log is #{log}")
          state = walk(console)
        ensure
          console.close
        end
        say("bench: #{L4ReBoard.said(state, guest: @guest)}")
        Ran.new(directory: directory, log: log, done: state.done, ending: state.ending)
      end

      # Asks erXos to reboot into the queue, then steps the console's events until the run
      # ends. A console that cannot be written ends the run as closed: neither reboot could
      # be asked through it.
      def walk(console)
        state = L4ReBoard.start(at: @clock.call, guest: @guest)
        state = closed(state) unless ask_reboot(console)
        until state.ended?
          console.read(state.deadline).each do |event|
            state, action = L4ReBoard.step(state, event)
            state = closed(state) if action == :reboot && !debugger_reboot(console)
            break if state.ended?
          end
        end
        state
      end

      def closed(state) = L4ReBoard.step(state, BoardWalk::Stop.new(ending: 'console_closed', at: @clock.call)).first

      # Asks erXos over ssh, or, when ssh cannot, types reboot on the console, as root's
      # console session takes it (BoardRun#reboot); whether either could be asked.
      def ask_reboot(console)
        return true if @shell.reboot

        typed = console.type(BoardRun::CONSOLE_REBOOT)
        say(typed ? 'bench: ssh could not ask the board to reboot; the run typed reboot on its console' :
                    'bench: ssh could not ask the board to reboot, and the console could not be written')
        typed
      end

      # Types the guest's return keys (Guest#return_keys), stopping at the first key
      # that cannot be written; whether every key was.
      def debugger_reboot(console)
        return true if @guest.return_keys.empty?

        say("bench: typing the kernel debugger's reboot (ESC, ^, Return)")
        @guest.return_keys.each_with_index.all? do |key, index|
          @pause.call(TYPE_PAUSE_SECONDS) if index.positive?
          console.type(key)
        end
      end

      # Points the link back at the found target, or removes it when there was none, and
      # removes the queue; says what restores the link when that fails.
      def point_back(found, queue)
        Netboot.point(root: @link, target: found.target)
        FileUtils.rm_rf(queue)
      rescue Error, SystemCallError => e
        restore = found.target ? ['ln', '-sfh', File.basename(found.target), @link] : ['rm', @link]
        say("bench: the link could not be pointed back (#{LineEscape.escape(e.message)}); restore it with: #{Netboot.shell_line(restore)}")
      end

      def run_directory
        parent = OutputDirectory.prepare(root: @root, path: NativeBench::BoardSets::DIRECTORY)
        directory = File.join(parent, "#{@guest.system}-walk-#{Time.now.utc.strftime('%Y%m%dT%H%M%SZ')}-#{SecureRandom.hex(2)}")
        Dir.mkdir(directory, 0o755)
        directory
      end

      def say(line) = @out.call(line)
    end
  end
end

# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'digest'
require 'fileutils'
require 'json'
require 'time'
require 'tmpdir'
require_relative 'boot_partition'
require_relative 'bounded_file'
require_relative 'dev_key'
require_relative 'error'
require_relative 'line_escape'
require_relative 'qmp'
require_relative 'quotes_fixture'
require_relative 'runner'
require_relative 'source_revision'
require_relative 'soak_judge'

module Erx
  # The soak's driver (docs/design-platforms.md, "The soak"): rounds of logins run against
  # the machine as its user would, over SSH as root, each a command of the command shell
  # (Rounds), their record kept in a directory of their own (Record), and the judge run
  # over that record and the machine's console log (judge_directory). The machine runs
  # nothing for the soak; what a login prints is untrusted and kept for the judge as it
  # came, except the read-back's bytes, of which only their evidence is kept.
  module Soak
    # Rounds start one slot apart: 10 s on QEMU, 60 s on the board.
    SLOTS = { 'qemu' => 10, 'board' => 60 }.freeze
    # The growth rule needs quarters of at least 30 rounds.
    MIN_SLOTS = SoakJudge::MIN_ROUNDS
    # The longest soak on each target: the QEMU boot runs under one Erx::Runner deadline
    # that holds the length, the soak's tails and the boot's own points, so half the
    # deadline cap leaves them room; the board runs under no such deadline, and its soak
    # lasts a day. A longer length is refused before anything is built. The default
    # lengths are a QEMU soak of four hours and the board's day.
    MAX_LENGTHS = { 'qemu' => Runner::MAX_DEADLINE / 2, 'board' => 86_400 }.freeze
    DEFAULT_LENGTHS = { 'qemu' => 4 * 3600, 'board' => 86_400 }.freeze
    LOGIN_DEADLINE = 60
    # What a login's output may hold before it is cut: the read-back's payload with room.
    MAX_OUTPUT = 1 << 20
    MAX_ERROR = 4096
    DIRECTORY = 'soak'
    # On QEMU: what the operator would type at the console's `%` prompt after the closing
    # round, the console line it prints, which no echo of the typed line matches, and how
    # long the command shell checkpoint's verify, which runs the rounds, may take beyond the
    # soak's length (the setup and closing logins, the wait for the daemon, the end mark).
    END_MARK = "echo soak: end\r"
    END_LINE = /\Asoak: end\r*\n/n
    TAIL_SECONDS = 600
    END_SECONDS = 60
    # On QEMU: the screenshots the verify keeps after the closing round, for a person to
    # look at and never judged, and how far apart they are, so the dashboard's minute moves.
    SCREENS = 2
    SCREEN_GAP = 61
    # On the board: the card is named by its image's SHA-256, which its build record (the
    # card's receipt, BootPartition::RECORD) must name as its artifact's, and the commit
    # that record names the card built from is a git object name.
    CARD_SHA256 = /\A[0-9a-f]{64}\z/
    CARD_COMMIT = /\A(?:[0-9a-f]{40}|[0-9a-f]{64})\z/
    # How long the driver waits for the machine's SSH daemon to admit root, probing every
    # ADMISSION_PAUSE s with a login that only echoes.
    ADMISSION_SECONDS = 240
    ADMISSION_PAUSE = 5
    # The start table and the dashboard's record. The tree's /proc serves the start table
    # at /proc/apps, which docs/design-platforms.md names /proc/svc.
    START_TABLE = '/proc/apps/status'
    DASHBOARD = '/proc/apps/dashboard/status'
    # The inspect login: each part after an `echo soak: SECTION` line, so the judge splits
    # the output at them (SoakJudge.sections).
    INSPECT = ['echo soak: ps; ps', 'echo soak: top; top -b', 'echo soak: status; cat /proc/status',
               "echo soak: apps; cat #{START_TABLE}", "echo soak: dashboard; cat #{DASHBOARD}",
               'for (d in /proc/domains/*/status) { echo soak: domain $d; cat $d }'].join('; ')

    # A login's outcome: :succeeded, :failed (a non-zero exit), :timed_out (its deadline)
    # or :host_error (a tool of the host's failed), its exit status, its output's bytes
    # and its error output's.
    Outcome = Data.define(:state, :exit, :output, :error)

    # Error output of ssh's own that it never reached the machine: its configuration, its
    # identity file or the name it was given was refused on the host. Only these make a
    # failed ssh the host's; every other failure, an unlisted message or none among them,
    # is the machine's, so a machine that drops a login can never pass for the host.
    HOST_SIGNS = ['Could not resolve hostname', 'Load key ', 'Bad configuration option', 'no argument after keyword',
                  'are too open', 'Warning: Identity file', 'command-line line ', 'Bad port '].freeze
    # A line gtimeout writes of its own failure: it could not start or run the command.
    TIMEOUT_TOOL = /^g?timeout: /

    module_function

    # Whose a finished login's outcome is, from Erx::Runner's state, the exit status and
    # what the login printed: :timed_out at its deadline; :host_error when a tool of the
    # host failed, gtimeout's own failure (125 to 127 with its own line) or ssh's local
    # error (255 with no output and one of HOST_SIGNS); and :failed otherwise, the
    # machine's non-zero exit, ssh refused, dropped or not answered among them.
    def login_state(state:, exit:, output:, error:)
      case state
      when 'succeeded' then :succeeded
      when 'timed_out' then :timed_out
      when 'failed'
        tool = (125..127).cover?(exit) && TIMEOUT_TOOL.match?(error)
        local = exit == 255 && output.empty? && HOST_SIGNS.any? { |sign| error.include?(sign) }
        tool || local ? :host_error : :failed
      else :host_error
      end
    end

    # The set-time command of the setup login: FreeBSD's date with a UTC time to the second.
    def set_time(time) = "date -u #{time.utc.strftime('%Y%m%d%H%M.%S')}"

    # Refuses a length under MIN_SLOTS of target's slots, since the growth rule needs
    # quarters of 30 rounds, or over target's MAX_LENGTHS.
    def check_length(length, target:)
      slot = SLOTS.fetch(target)
      maximum = MAX_LENGTHS.fetch(target)
      return if length.is_a?(Integer) && length.between?(MIN_SLOTS * slot, maximum)

      raise Error, "a soak on #{target} lasts at least #{MIN_SLOTS} slots of #{slot} s and at most #{maximum} s"
    end

    # `tools/erx soak qemu` (docs/design-platforms.md, "On QEMU"): a new record at
    # build/soak/RUN, the kiosk's soak boot (Kiosk::Run#soak) with the rounds in its command
    # shell's verify (qemu_points), then the judge over the record and the boot's serial
    # log, whatever the boot's end. Returns the report and the harness's error, or nil.
    # leak boots the leaking fixture (Kiosk.leaking), which record.json names.
    def qemu(root:, run:, length:, kiosk:, runner:, build: true, leak: false)
      slot = SLOTS.fetch('qemu')
      check_length(length, target: 'qemu')
      record = Record.new(directory: File.join(root, 'build', DIRECTORY, run))
      revision = SourceRevision.read(root: root, runner: runner)
      serial = nil
      begin
        kiosk.soak(build: build, leak: leak) do |shell, key:, port:, image:, serial_log:, socket:, quotes:|
          serial = serial_log
          record.start(target: 'qemu', commit: revision&.to_s, image_sha256: Digest::SHA256.file(image).hexdigest, slot: slot, length: length,
                       quotes: quotes, seed: leak ? 'leaking' : nil)
          login = SshLogin.new(identity: key.private_path, port: port, known_hosts: record.known_hosts, runner: runner)
          rounds = Rounds.new(record: record, login: login, clock: HostClock, target: 'qemu', length: length)
          qemu_points(shell, rounds: rounds, admitted: -> { await_admission(login, clock: HostClock) },
                             screens: -> { qemu_screenshots(socket, record: record) }, length: length)
        end
      rescue Error => e
        failure = e.message
      end
      harness = failure && LineEscape.escape(failure.byteslice(0, MAX_ERROR))
      raise Error, harness || 'the soak boot ran no rounds' unless File.file?(record.path('logins.jsonl'))

      # A boot that ended timed out or failed is kept in the record, so the judge, now and
      # on any later judgment, leaves a soak that passed incomplete.
      record.harness(failure) if failure
      console = serial && File.file?(serial) ? record.console(serial) : nil
      [judge_directory(record.directory, console: console), harness]
    end

    # The QEMU points from the command shell's on: its verify waits for the daemon to admit
    # root, runs the rounds and keeps the screenshots, and the end mark is typed once it
    # returns; the last point waits for the mark's line.
    def qemu_points(shell, rounds:, admitted:, screens:, length:)
      [shell.merge(verify: lambda { |_line|
        admitted.call
        rounds.call
        screens.call
      }, verify_seconds: length + TAIL_SECONDS, type: END_MARK).freeze,
       { name: 'soak-end', pattern: END_LINE, seconds: END_SECONDS }.freeze]
    end

    # The QEMU machine's screenshots through its QMP socket (screenshots). QEMU writes each
    # into the socket's own directory, the only place Qmp lets it write, and the record
    # keeps it from there.
    # Since the screenshots are not judged, one that fails is noted in the record's
    # screens.txt, which the judge does not read, and the soak goes on to its end mark.
    def qemu_screenshots(socket, record:)
      client = Qmp.connect(socket)
      begin
        screenshots(->(index) { client.screendump_image(File.join(File.dirname(socket), "soak-screen-#{index}.ppm")) },
                    record: record, clock: HostClock)
      ensure
        client.close
      end
    rescue Error, SystemCallError => e
      record.screens_failure(e.message)
    end

    # Keeps SCREENS screenshots, SCREEN_GAP s apart, in the record as screen-I.ppm; screen
    # answers screenshot I as a Ppm::Image.
    def screenshots(screen, record:, clock:)
      SCREENS.times do |index|
        clock.sleep(SCREEN_GAP) if index.positive?
        record.screen(index, screen.call(index))
      end
    end

    # `tools/erx soak board` (docs/design-platforms.md, "On QEMU", its last paragraph):
    # the same rounds and judge as on QEMU, one slot a minute, against a board the operator
    # booted by hand from the card whose image's SHA-256 is card_sha256 and whose build
    # record is at receipt. login, given the record's known-hosts path, makes the login
    # that reaches the board's daemon (SshLogin, with the board's address and the
    # operator's key). The record names that card and the commit its build record names,
    # and expects every quote fresh. The console is the operator's to keep, so the report
    # this returns leaves the quotes unknown until the record is judged again with it
    # (judge_directory). Everything is refused before the record's directory is made and
    # before any login: the length, the card's name, its build record, and the address
    # and key path the login refuses.
    def board(directory:, receipt:, card_sha256:, length:, login:, clock: HostClock)
      check_length(length, target: 'board')
      commit = card_commit(receipt, sha256: card_sha256)
      login = login.call(known_hosts: File.join(directory, DevKey::KNOWN_HOSTS))
      record = Record.new(directory: directory)
      record.start(target: 'board', commit: commit, image_sha256: card_sha256, slot: SLOTS.fetch('board'), length: length,
                   quotes: QuotesFixture.all_fresh)
      await_admission(login, clock: clock)
      Rounds.new(record: record, login: login, clock: clock, target: 'board', length: length).call
      judge_directory(record.directory, console: nil)
    end

    # The commit the card's build record at path names it built from, its full object
    # name, with `-dirty` after it for a tree with changes; raises unless the record names
    # the card whose image's SHA-256 is sha256 (BootPartition.card_record) and a commit.
    def card_commit(path, sha256:)
      raise Error, 'the card is named by its SHA-256, 64 lowercase hexadecimal digits' unless CARD_SHA256.match?(sha256.to_s)

      source = BootPartition.card_record(BoundedFile.read(path, maximum: BootPartition::RECORD_BYTES), sha256: sha256)['source']
      commit, dirty = source.is_a?(Hash) ? source.values_at('commit', 'dirty') : []
      unless commit.is_a?(String) && CARD_COMMIT.match?(commit) && [true, false].include?(dirty)
        raise Error, "the card's build record names no commit it was built from"
      end

      dirty ? "#{commit}-dirty" : commit
    end

    # Waits until a login that only echoes succeeds, which no round counts; raises when none
    # has within ADMISSION_SECONDS.
    def await_admission(login, clock:)
      started = clock.now
      (1..).each do |attempt|
        return attempt if login.call(name: "soak-probe-#{attempt}", command: 'echo soak: up', input: nil).state == :succeeded
        raise Error, "the machine's SSH daemon admitted no login within #{ADMISSION_SECONDS} s" if clock.now - started >= ADMISSION_SECONDS

        clock.sleep(ADMISSION_PAUSE)
      end
    end

    def write_command(number) = "cat > /data/soak/#{number}"
    def read_command(number) = "cat /data/soak/#{number} && rm /data/soak/#{number}"

    # The judge's report for the record at directory and the console log at console (nil
    # when there is none), written to the record as report.txt and returned.
    def judge_directory(directory, console:)
      files = %w[record.json logins.jsonl end.json harness.txt].to_h { |name| [name, read_kept(File.join(directory, name))] }
      raise SoakJudge::Refused, "#{directory}: no record.json or logins.jsonl" unless files['record.json'] && files['logins.jsonl']

      text = console && File.binread(console)
      report = SoakJudge.judge(SoakJudge.parse(files), console: text)
      File.open(File.join(directory, 'report.txt'), 'w', 0o600) { |file| file.write(SoakJudge.text(report)) }
      report
    end

    def read_kept(path) = File.file?(path) ? File.read(path, encoding: Encoding::UTF_8) : nil

    # A soak's record directory: made new, readable by its owner alone, refusing one that
    # already holds files. Its known-hosts file is made empty and owner-only with its facts
    # (start), before any login, since ssh would create it with the umask's mode; a boot
    # that fails before then leaves the directory empty, so its name can be used again.
    class Record
      attr_reader :directory

      def initialize(directory:)
        if File.directory?(directory) && !Dir.empty?(directory)
          raise Error, "the soak record #{Terminal.escape(directory)} already holds files"
        end

        FileUtils.mkdir_p(directory, mode: 0o700)
        File.chmod(0o700, directory)
        @directory = directory
      end

      def path(name) = File.join(@directory, name)
      def known_hosts = path(DevKey::KNOWN_HOSTS)

      # Writes the record's facts: target, commit and the image's SHA-256 (on QEMU the
      # slot image's, on the board the card image's), never the
      # machine's address, each quote's expected last state as the boot's sources leave it
      # (Kiosk::SOAK_STATES on QEMU), and the seeded fault the image carries, if any.
      def start(target:, commit:, image_sha256:, slot:, length:, quotes:, seed: nil)
        facts = { 'target' => target, 'commit' => commit, 'image_sha256' => image_sha256, 'slot_seconds' => slot,
                  'length_seconds' => length, 'quotes' => quotes, 'seed' => seed }.compact
        write('record.json', JSON.pretty_generate(facts) + "\n")
        File.open(known_hosts, File::WRONLY | File::CREAT | File::EXCL, 0o600) {}
      end

      def login(login) = File.open(path('logins.jsonl'), 'a', 0o600) { |file| file.puts(JSON.generate(SoakJudge.row_of(login))) }

      def finish(row) = write('end.json', JSON.pretty_generate(row) + "\n")

      # Keeps the harness's failure message, its first MAX_ERROR bytes escaped through
      # Erx::LineEscape, so one line of printable text.
      def harness(message) = write('harness.txt', "#{LineEscape.escape(message.byteslice(0, MAX_ERROR))}\n")

      # Keeps why the screenshots failed, escaped as the harness's failure is; no judge reads it.
      def screens_failure(message) = write('screens.txt', "#{LineEscape.escape(message.byteslice(0, MAX_ERROR))}\n")

      # Keeps screenshot index, a Ppm::Image, as screen-INDEX.ppm.
      def screen(index, image) = write("screen-#{index}.ppm", image.to_ppm)

      # Copies the console log into the record.
      def console(source)
        FileUtils.cp(source, path('console.log'))
        File.chmod(0o600, path('console.log'))
        path('console.log')
      end

      private

      def write(name, bytes) = File.open(path(name), 'wb', 0o600) { |file| file.write(bytes) }
    end

    # The rounds of one soak: login is a callable (name:, command:, input:) returning an
    # Outcome; clock answers now, the host's UTC time, and sleep(seconds). Elapsed time
    # ends the soak: the last round is the first that ends once length seconds have
    # passed since round 1 started, and a closing round then makes the inspect and
    # read-back logins of the next round. The first round with a login that did not
    # succeed, or that the judge's per-round findings fail, stops the rounds.
    class Rounds
      def initialize(record:, login:, clock:, target:, length:)
        Soak.check_length(length, target: target)

        @record = record
        @login = login
        @clock = clock
        @slot = SLOTS.fetch(target)
        @length = length
        @overruns = []
        @first = nil
        @before = nil
      end

      # Runs the setup login, the rounds and the closing round and writes the record's
      # end; returns the end row.
      def call
        stop = run('setup', round: 0, command: "mkdir /data/soak && #{Soak.set_time(@clock.now)}")
        return finish(stop: stop, closing: false, rounds: 0) if stop

        started = @clock.now
        number = 1
        loop do
          stop = round(number)
          return finish(stop: stop, closing: false, rounds: number) if stop
          break if @clock.now - started >= @length

          wait(started + (number * @slot), number: number)
          number += 1
        end
        stop = run('inspect', round: number + 1, command: INSPECT) || run_read(number + 1)
        finish(stop: stop, closing: stop.nil?, rounds: number)
      end

      private

      def round(number)
        run('inspect', round: number, command: INSPECT) ||
          run('write', round: number, command: Soak.write_command(number), input: SoakJudge.payload(number)) ||
          (number >= 2 ? run_read(number) : nil)
      end

      def run_read(number) = run('read', round: number, command: Soak.read_command(number - 1))

      # Waits for the next slot, or records the overrun when the round ran past it.
      def wait(at, number:)
        late = @clock.now - at
        late.positive? ? @overruns << { 'round' => number, 'seconds' => late.round(3) } : @clock.sleep(-late)
      end

      # Runs one login and records it; returns the stop it makes, or nil.
      def run(kind, round:, command:, input: nil)
        outcome = @login.call(name: "soak-#{kind}-#{round}", command: command, input: input)
        login = login_of(kind, round, outcome)
        @record.login(login)
        return { 'cause' => outcome.state == :host_error ? 'host' : 'machine', 'round' => round, 'login' => kind } unless outcome.state == :succeeded

        check, = failure(login)
        check && { 'cause' => 'machine', 'round' => round, 'login' => kind, 'check' => check }
      end

      # The check the judge fails a succeeded login's round on, or nil: an inspect against
      # the first and the previous inspect, a read-back against its payload.
      def failure(login)
        case login.kind
        when 'inspect'
          inspect = SoakJudge.inspect_of(login)
          found = SoakJudge.round_failure(inspect, first: @first || inspect, before: @before)
          @first ||= inspect
          @before = inspect
          found
        when 'read' then SoakJudge.readback_finding(login.readback, number: login.round - 1)&.then { |finding| ['data', finding] }
        end
      end

      def login_of(kind, round, outcome)
        done = outcome.state == :succeeded
        SoakJudge::Login.new(
          round: round, kind: kind, state: outcome.state, exit: outcome.exit, ended: @clock.now.utc.iso8601(3),
          output: done && kind == 'inspect' ? outcome.output.to_s.b : nil,
          readback: done && kind == 'read' ? SoakJudge.readback(outcome.output.to_s, number: round - 1) : nil,
          error: done ? nil : LineEscape.escape(outcome.error.to_s.byteslice(0, MAX_ERROR)),
          raw: done || kind == 'read' ? nil : LineEscape.escape(outcome.output.to_s.byteslice(0, MAX_ERROR))
        )
      end

      def finish(stop:, closing:, rounds:)
        row = { 'ended' => @clock.now.utc.iso8601(3), 'rounds' => rounds, 'closing' => closing, 'stop' => stop,
                'overruns' => @overruns }
        @record.finish(row)
        row
      end
    end

    # The host's clock for the rounds.
    module HostClock
      module_function

      def now = Time.now.utc
      def sleep(seconds) = Kernel.sleep(seconds)
    end

    # A login as root over SSH with the private key at identity, the development login
    # key on QEMU and the operator's on the board, to the daemon on host's port, by
    # default the host's loopback port that reaches QEMU's machine, each under
    # Erx::Runner with the login deadline. The host key the first login sees is kept in the record's
    # known-hosts file, and ssh refuses a changed one, which fails that login. ssh's
    # error output names what it was given and where it went (the identity file, the
    # known-hosts file, the home directory it looked in, the machine's name or address); each is
    # replaced by the name of what it was before the outcome leaves the login, so no
    # record keeps one, and the login's log and report in Erx::Runner's log directory,
    # which hold the same text and the command line, are removed once read.
    class SshLogin
      OPTIONS = ['-T', '-e', 'none', '-o', 'BatchMode=yes', '-o', 'ConnectTimeout=30', '-o', 'LogLevel=ERROR'].freeze
      # An IPv4 address, or an IPv6 one with its zone: what ssh prints of the machine's.
      ADDRESS = /\b(?:[0-9]{1,3}\.){3}[0-9]{1,3}\b|(?:[0-9A-Fa-f]{0,4}:){2,7}[0-9A-Fa-f]{0,4}(?:%[0-9A-Za-z]+)?/n

      def initialize(identity:, port:, known_hosts:, runner:, host: DevKey::LOOPBACK)
        DevKey.plain_path(identity, what: 'the identity file')
        DevKey.plain_path(known_hosts, what: 'the known-hosts file')
        DevKey.machine(host)
        @identity = identity
        @host = host
        @port = port
        @known_hosts = known_hosts
        @runner = runner
        # Longest first, so a path is replaced before the home directory it lies under.
        @names = { identity => 'IDENTITY', known_hosts => 'KNOWN_HOSTS', File.dirname(known_hosts) => 'RECORD',
                   ENV.fetch('HOME', '') => '~', host => 'MACHINE',
                   # ssh prints a host name in lower case.
                   host.downcase => 'MACHINE' }.reject { |word, _| word.length < 2 }
                                              .sort_by { |word, _| -word.length }.map { |word, name| [word.b, name] }
      end

      def call(name:, command:, input:)
        Dir.mktmpdir('erx-soak-login') do |work|
          stdin = File.join(work, 'input')
          File.binwrite(stdin, input.to_s)
          stdout = File.join(work, 'output')
          argv = DevKey.ssh_argv(identity: @identity, host: @host, port: @port, known_hosts: @known_hosts, options: OPTIONS,
                                 command: command)
          begin
            forget(@runner.run(argv, name: name, deadline: LOGIN_DEADLINE, stdin: stdin, stdout: stdout, output_limit: MAX_OUTPUT))
            Outcome.new(state: :succeeded, exit: 0, output: read(stdout), error: nil)
          rescue CommandError => e
            result = e.result
            output = read(stdout)
            error = read(result.fetch('log'))
            forget(result)
            # Whose the failure is is read from ssh's own words; only what is kept is redacted.
            state = Soak.login_state(state: result.fetch('state'), exit: result['exit_status'], output: output, error: error)
            Outcome.new(state: state, exit: result['exit_status'], output: output, error: redact(error))
          rescue Error, SystemCallError => e
            Outcome.new(state: :host_error, exit: nil, output: nil, error: redact(e.message))
          end
        end
      end

      private

      def redact(text)
        @names.reduce(text.b) { |kept, (word, name)| kept.gsub(word, name) }.gsub(ADDRESS, 'MACHINE')
      end

      def forget(result) = FileUtils.rm_f(result.values_at('log', 'report').compact)

      def read(path) = File.file?(path) ? File.binread(path, MAX_OUTPUT) || '' : ''
    end
  end
end

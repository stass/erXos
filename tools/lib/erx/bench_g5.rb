# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'fileutils'
require 'json'
require 'tmpdir'
require_relative 'app_boot'
require_relative 'bench'
require_relative 'bench_g3'
require_relative 'error'
require_relative 'image_apps'
require_relative 'json_input'
require_relative 'kernel_words'
require_relative 'output_directory'
require_relative 'production_image'
require_relative 'session_domain'

module Erx
  # Gate G5's BeamAsm measurements on Fiasco (docs/plan.md, G5): BeamAsm's speedup over
  # the interpreter on one workload, each flavour's footprint and how long a session takes
  # to reach its app, in app sessions, the one way a domain other than a configured one
  # runs BeamAsm (property 21 of docs/design-system.md). Two fixture packages of one Erlang
  # application (test/fixtures/app_g5, erx_g5): g5emu, whose declaration leaves `runtime`
  # out, and g5jit, which declares `runtime jit`, each holding the plan's length and
  # samples at PLAN_FILE. Both are installed and not enabled on the production image of
  # the board's own manifest, booted from its release medium as the kiosk suite's cells
  # boot (AppBoot), at one CPU under HVF. At root's Erlang shell one expression starts the
  # plan's sessions in turn through the start tree's ctl, as `service NAME onestart`
  # does, interpreter and BeamAsm alternating; each session's app measures and logs one
  # line to the kernel log, and once it is there the expression stops that session before
  # it starts the next, then prints G5DONE with each run's answers. The serial log is
  # the only channel out.
  #
  # The workload is compiled code of the session's release (stdlib's lists, json and
  # erl_scan), the same beam bytes in both flavours, called from erx_g5's own compiled
  # code. Building the expression, reading the log and the report are pure; the image
  # build and QEMU are the effects at the edge.
  class BenchG5 < AppBoot
    # What one run asks: the length of the workload's list, the samples of each workload
    # and the rounds, each one session of each flavour, and how long each session may
    # take to log its line. The sessions boot as the kiosk suite's cells do, under HVF alone.
    Plan = Data.define(:accel, :length, :samples, :rounds, :wait_seconds)
    PLANS = { 'hvf' => Plan.new(accel: 'hvf', length: 100_000, samples: 5, rounds: 2, wait_seconds: 300) }.freeze
    FLAVOURS = %w[emu jit].freeze
    WORKLOADS = %w[sort json_encode json_decode scan].freeze
    # The fixture and its packages, one per flavour, each with its declaration there.
    FIXTURE = 'test/fixtures/app_g5'
    App = Data.define(:name, :declaration)
    APPS = FLAVOURS.to_h { |flavour| [flavour, App.new(name: "g5#{flavour}", declaration: "#{flavour}.txt")] }.freeze
    # Where each package holds the plan, as the one term {Length, Samples}.
    PLAN_FILE = 'share/plan'
    CELL = 'hvf-1cpu-g5'
    # The fields of a session's line after {g5, Flavour, in order, then one list of samples
    # per workload, in microseconds:
    # * start_us: from the runtime's start to erx_g5's start/2, which spans the session's
    #   boot: its release's code (adopted from the shared-code image by the interpreter,
    #   loaded and translated by BeamAsm, docs/design-shared-code.md) and the
    #   applications started before erx_g5;
    # * modules, beam_bytes: the modules loaded then whose object code the code path holds,
    #   and that code's size;
    # * prepare_us: erlang:prepare_loading of each of them once more, from the bytes in
    #   memory: decoding, and for BeamAsm translation, without a file read or a purge;
    #   prepare_errors counts the ones refused, and a run with any is not complete;
    # * memory_*: erlang:memory() then.
    SCALARS = %w[start_us modules beam_bytes prepare_us prepare_errors memory_total memory_code memory_system
                 memory_processes].freeze
    SAMPLES = '\[[0-9]+(?:,[0-9]+)*\]'
    # A session's line (erx_g5) as root's shell prints it from /proc/kernel/log: its
    # package, then the term ~w prints. The console's own copy of the record, which
    # nothing orders against the shell's output, is not read.
    LINE = /\AG5LINE\ [^\r\n]*?erx_g5:\ (?<package>#{APPS.values.map(&:name).join('|')})\ \{g5,(?<flavour>emu|jit),
            (?<scalars>[0-9]+(?:,[0-9]+){#{SCALARS.size - 1}}),
            (?<lists>#{SAMPLES}(?:,#{SAMPLES}){#{WORKLOADS.size - 1}})\}\r*\n?\z/nx
    DONE = /\AG5DONE (?<ends>.*?)\r*\n?\z/n
    # The benchmark's kernel words, which the boot's QEMU appends after the host link's
    # word: QEMU hands the kernel its -append line in place of the firmware tree's /chosen
    # bootargs.
    KERNEL_WORDS = KernelWords.bench_line
    BOOTARGS = /\Aerx: boot image build .* bootargs (?<length>[0-9]+)\r*\n?\z/n
    # The expression's polls of /proc/kernel/log for a session's line, this far apart, and
    # the start tree's deadline for each command.
    POLL_MS = 500
    COMMAND_MS = 5000

    def initialize(root:, runner: nil, compiler: ENV.fetch('ERX_CLANG', ''), linker: ENV.fetch('ERX_LLD', ''),
                   qemu: 'qemu-system-aarch64', platform: Platform.development(root))
      runner ||= Runner.new(owner_root: File.realpath(root), log_dir: File.join(File.realpath(root), 'build/logs'))
      super(root: File.realpath(root), shell_seconds: 0, runner: runner, compiler: compiler, linker: linker, qemu: qemu,
            platform: platform)
      @bench = Bench.new(root: @root, runner: @runner)
    end

    # Builds the image, boots it, and writes build/bench/g5-<accel>-*/result.json however
    # far the guest got. The report's 'complete' says whether every session measured and
    # every start and stop was answered ok.
    def run(accel:, jobs: 4)
      plan = PLANS.fetch(accel) { raise Error, "no G5 plan for accelerator #{accel}: G5's sessions boot under HVF alone" }
      build = build_record
      fiasco = kernel(jobs: jobs, build: true)
      work = ProductionImage.clear_directory(root: @root, path: File.join(@root, 'build/bench/g5'))
      sdk = ImageApps.exported_sdk(FileUtils.mkdir_p(File.join(work, 'sdk')).first, root: @root, runner: @runner,
                                                                                     compiler: @compiler, linker: @linker)
      _directory, packages = packed(CELL, APPS.values, fixture: FIXTURE, work: work, sdk: sdk,
                                                       files: { PLAN_FILE => self.class.plan_term(plan) })
      before = @bench.load_average
      failure = begin
        boot(CELL, packages, fiasco, work, enable: [], command_line: KERNEL_WORDS) { |shell, *| self.class.points(shell, plan: plan) }
        nil
      rescue Error => e
        e
      end
      guest = guest_result(directory: File.join(work, CELL, 'boot'), failure: failure)
      write(self.class.report(plan: plan, guest: guest, build: build, host: @bench.host_description,
                              load: { 'before' => before, 'after' => @bench.load_average }, now: Time.now.utc), accel)
    end

    # The plan as the file erx_g5 reads with file:consult.
    def self.plan_term(plan) = "{#{plan.length},#{plan.samples}}.\n"

    # The runs of a plan, as [flavour, round], in the order the guest makes them.
    def self.runs(plan) = (1..plan.rounds).flat_map { |round| FLAVOURS.map { |flavour| [flavour, round] } }

    # The points from root's session's command shell on: erl typed there, the expression
    # at its Erlang shell, and its G5DONE line.
    def self.points(shell, plan:)
      [*SessionDomain.root_shell([shell], ProductionImage::Run::ERL_LINE),
       ProductionImage::Run::ERLANG_SHELL.merge(type: expression(plan)).freeze,
       { name: 'g5-done', pattern: /\AG5DONE /n, seconds: (runs(plan).size * plan.wait_seconds) + 60 }.freeze]
    end

    # Typed at root's Erlang shell, its whitespace collapsed to single spaces, so its
    # strings hold no other. For each run, Run(Name) counts the session lines of package
    # Name in /proc/kernel/log, starts the package through the start tree's ctl, polls
    # until one more line is there, and stops the session, answering
    # {Name, StartAnswer, Logged, StopAnswer}, and prints the newest such record after
    # G5LINE. A run that starts no session or logs no line still stops, so the next run
    # starts beside nothing of it. The needle's
    # "erx_g5:" and " " are two segments so that no text of the echo reads as a line.
    def self.expression(plan)
      names = runs(plan).map { |flavour, _round| "<<\"#{APPS.fetch(flavour).name}\">>" }
      <<~ERLANG.split.join(' ').concat("\r")
        (fun() ->
           Read = fun() ->
                    case file:read_file("/proc/kernel/log") of
                      {ok, Log} when is_binary(Log) -> Log;
                      _ -> <<>>
                    end
                  end,
           Count = fun(Needle) -> length(binary:matches(Read(), Needle)) end,
           Print = fun(Needle) ->
                     Log = Read(),
                     case binary:matches(Log, Needle) of
                       [] -> ok;
                       Found ->
                         {At, _} = lists:last(Found),
                         [Record | _] = binary:split(binary:part(Log, At, byte_size(Log) - At), <<"\\n">>),
                         io:format("G5LINE ~ts~n", [Record])
                     end
                   end,
           Seen = fun Poll(_Needle, _Before, 0) -> false;
                      Poll(Needle, Before, N) ->
                        case Count(Needle) > Before of
                          true -> true;
                          false -> timer:sleep(#{POLL_MS}), Poll(Needle, Before, N - 1)
                        end
                  end,
           Run = fun(Name) ->
                   Needle = <<"erx_g5:", " ", Name/binary, " ">>,
                   Before = Count(Needle),
                   Started = erx_svc_client:command(<<"start">>, <<"start ", Name/binary, "\\n">>, #{COMMAND_MS}),
                   Logged = Started =:= ok andalso Seen(Needle, Before, #{plan.wait_seconds * 1000 / POLL_MS}),
                   Logged andalso Print(Needle),
                   Stopped = erx_svc_client:command(<<"start">>, <<"stop ", Name/binary, "\\n">>, #{COMMAND_MS}),
                   {Name, Started, Logged, Stopped}
                 end,
           io:format("G5DONE ~0p~n", [lists:map(Run, [#{names.join(',')}])])
         end)().
      ERLANG
    end

    # The G5DONE line of a run in which every start and stop answered ok and every
    # session logged its line.
    def self.ends(plan) = "[#{runs(plan).map { |flavour, _round| "{<<\"#{APPS.fetch(flavour).name}\">>,ok,true,ok}" }.join(',')}]"

    # The sessions' measurements and the G5DONE line's ends from the serial log's text. The
    # ends are guest text, kept as valid UTF-8 for the report.
    def self.read_log(text)
      lines = text.each_line.map(&:b)
      sessions = lines.filter_map { |line| LINE.match(line) }.map do |match|
        scalars = SCALARS.zip(match[:scalars].split(',').map { |value| Integer(value, 10) }).to_h
        lists = match[:lists].scan(/\[([0-9,]*)\]/).map { |(body)| body.split(',').map { |value| Integer(value, 10) } }
        { 'package' => match[:package], 'flavour' => match[:flavour] }.merge(scalars).merge('samples_us' => WORKLOADS.zip(lists).to_h)
      end
      done = lines.filter_map { |line| DONE.match(line) }.first
      bootargs = lines.filter_map { |line| BOOTARGS.match(line) }.first
      { 'sessions' => sessions, 'ends' => done && done[:ends].dup.force_encoding(Encoding::UTF_8).scrub('?'),
        'bootargs' => bootargs && Integer(bootargs[:length], 10),
        'trace_rings_on' => lines.any? { |line| line.start_with?(ProductionImage::Run::TRACE_ON_LINE) } }
    end

    # The kernel line a boot's QEMU argv appends, or nil for none.
    def self.appended(argv)
      at = argv.is_a?(Array) ? argv.index('-append') : nil
      at && argv[at + 1]
    end

    # Whether the run measured all it asked: rounds sessions of each flavour reported, each
    # from its flavour's package and with no refused prepare, the G5DONE line is ends', the
    # kernel reported a line of kernel_line's length (the line the boot appended), and its
    # trace rings were off.
    def self.complete?(plan, guest, by, kernel_line)
      by.all? do |flavour, entries|
        entries.size == plan.rounds &&
          entries.all? { |entry| entry.fetch('package') == APPS.fetch(flavour).name && entry.fetch('prepare_errors').zero? }
      end && guest['ends'] == ends(plan) && !kernel_line.nil? && guest['bootargs'] == kernel_line.bytesize &&
        guest['trace_rings_on'] == false
    end

    # The report: each workload's median per flavour over every session of that flavour, and
    # BeamAsm's speedup, the interpreter's median over BeamAsm's; unknown where a side is
    # missing. Pure.
    def self.report(plan:, guest:, build:, host:, load:, now:)
      by = FLAVOURS.to_h { |flavour| [flavour, guest.fetch('sessions').select { |entry| entry.fetch('flavour') == flavour }] }
      medians = by.transform_values do |entries|
        next nil if entries.empty?

        WORKLOADS.to_h { |name| [name, median(entries.flat_map { |entry| entry.fetch('samples_us').fetch(name) })] }
          .merge(SCALARS.to_h { |name| [name, median(entries.map { |entry| entry.fetch(name) })] })
      end
      kernel_line = appended(guest['qemu_argv'])
      speedup = WORKLOADS.to_h { |name| [name, ratio(medians['emu']&.fetch(name), medians['jit']&.fetch(name))] }
      { 'gate' => 'G5', 'date' => now.strftime('%F'), 'host' => host, 'host_load' => load, 'accel' => plan.accel,
        'plan' => plan.to_h, 'kernel_line' => kernel_line, 'build' => build, 'complete' => complete?(plan, guest, by, kernel_line), 'medians' => medians,
        'speedup' => speedup, 'guest' => guest }
    end

    def self.median(values)
      sorted = values.sort
      return nil if sorted.empty?

      middle = sorted.size / 2
      sorted.size.odd? ? sorted[middle] : (sorted[middle - 1] + sorted[middle]) / 2.0
    end

    # slow over fast, or nil when either is unknown or fast is zero.
    def self.ratio(slow, fast) = slow.nil? || fast.nil? || fast.zero? ? nil : (slow.to_f / fast).round(2)

    private

    # The compiler that builds the image and the ERTS build's flags, as G3's report states them.
    def build_record
      raise Error, 'no compiler is named; G5 needs ERX_CLANG to build and describe the image' if @compiler.empty?

      version = File.read(@runner.run([@compiler, '--version'], name: 'bench-g5-compiler', deadline: 10).fetch('log')).lines.first.to_s.strip
      text = File.read(File.join(@root, BenchG3::CROSS_FILE))
      { 'compiler' => version, 'flags' => BenchG3::FLAG_VARIABLES.to_h { |name| [name, text[/^#{name}="([^"]*)"/, 1]] } }
    end

    # What the guest did: QEMU's report of how the run ended and the serial log's measurements.
    def guest_result(directory:, failure:)
      report_path = File.join(directory, 'report.json')
      qemu = File.file?(report_path) ? JsonInput.parse(File.binread(report_path, 1 << 20), max_bytes: 1 << 20, label: 'QEMU report') : {}
      serial = File.join(directory, 'serial.log')
      text = File.file?(serial) ? File.binread(serial) : ''.b
      { 'state' => qemu.fetch('state', 'failed'), 'error' => failure&.message, 'qemu_version' => qemu['qemu_version'],
        'image_sha256' => qemu['image_sha256'], 'serial_log' => serial, 'qemu_argv' => qemu['argv'] }
        .merge(self.class.read_log(text))
    end

    def write(report, accel)
      parent = OutputDirectory.prepare(root: @root, path: File.join(@root, 'build/bench'))
      path = File.join(Dir.mktmpdir("g5-#{accel}-", parent), 'result.json')
      File.write(path, JSON.pretty_generate(report) + "\n")
      report.merge('report' => path)
    end
  end
end

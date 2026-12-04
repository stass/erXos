# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'json'
require 'time'
require_relative 'abi'
require_relative 'bench'
require_relative 'bench_g3'
require_relative 'bench_guest'
require_relative 'bench_measurement'
require_relative 'bench_suite'
require_relative 'error'
require_relative 'fiasco'
require_relative 'kernel_words'
require_relative 'manifest_edit'
require_relative 'medium_boot'
require_relative 'native_bench'
require_relative 'output_directory'
require_relative 'production_image'
require_relative 'qemu'
require_relative 'runner'
require_relative 'system_domain'
require_relative 'xdomain_bench'

module Erx
  # tools/erx bench lockhold (docs/design-bench.md, "7. `lockhold`: a runtime's locks beside
  # another runtime"): W6 of docs/design-scheduler.md, the cells of the lockhold boot
  # (benches/lockhold.rb). One run boots the system domain suite's test image on QEMU's
  # virt under HVF at the CPUs asked, with MediumBoot's configured domain, which halts at
  # once, and the system and users shares' rates exchanged (manifest). At the
  # system's Erlang shell the harness loads the two bench modules and types one line;
  # the guest, erx_lockhold_bench, creates the victim domain and each load's neighbour
  # with erx_domain:create on that grant narrowed to the machine's CPUs, so both
  # domains start one scheduler per CPU and their runs cover the same CPUs at the same
  # base level.
  #
  # Everything the guest prints is untrusted: the BENCH and CLOCK lines go through
  # BenchMeasurement, and the report holds no guest text beyond what it judges.
  module LockholdBench
    BOOT = 'lockhold'
    BENCHMARK = 'lockhold'
    MODULES = %w[erx_bench_hist erx_lockhold_bench].freeze
    DONE = 'erx: bench: done'
    LOAD_SECONDS = 120
    # The run line's deadline, and the margin of it the guest keeps for the calls it
    # does not cut to it (its few domain stops, each at most 10 s, and printing the BENCH
    # lines): every other wait of the guest is cut to RUN_SECONDS less RUN_MARGIN_SECONDS
    # from the run's start, so a failing run still prints every cell before the harness
    # gives up. erx_domain:create has no bound of its own.
    RUN_SECONDS = 1800
    RUN_MARGIN_SECONDS = 120
    # The service domain this boot leaves out, as the narrow manifest does
    # (ProductionImage::Run::NARROW_DROPPED): its grant of the users share counts against
    # the system share (dom_system_reserve, liberx/system/dom_core.c), and no cell uses
    # the network.
    DROPPED = 'network'
    # The service domain this boot keeps, since it serves the system partition's windows,
    # moved to the share of MediumBoot's configured domain: on the users share it would
    # take that share's exchanged rate and outgrow the system share less its reserve.
    MOVED = 'storage'

    module_function

    def benchmark = BenchSuite.benchmark(BENCHMARK)

    # Every lockhold cell at its landing profile, on the counter.
    def asked
      BenchMeasurement::Asked.new(benchmarks: [NativeBench.wanted(benchmark, boot: BOOT)], clock: 'counter', pairs: [])
    end

    # The site manifest of platform made MediumBoot's, with room for its configured
    # domain and two created at once, less DROPPED, with MOVED on the configured domain's
    # share, and with the system and users shares'
    # rates exchanged: the users share, which the system principal's grant names, takes
    # the system share's rate and the system share the users share's. The manifest check
    # keeps every principal's grant inside the users share and the two shares together
    # within the machine's CPUs, so a grant of more than a CPU's rate for the created
    # domains has to come from the system share. Requested domains fit their principal's
    # grant one by one (liberx/system/dom_core.c, dom_check_grants), so two such domains
    # share the same CPUs. The system domain itself runs on the smaller share, a
    # condition of the bench (docs/design-bench.md, section 7).
    def manifest(platform, root:)
      medium = Manifest::Edit.without_domain(MediumBoot.manifest(platform.site_manifest_source(root), domains: 3), DROPPED,
                                             units: platform.record.fetch('units'))
      small = Manifest::Edit.referenced(medium, record: 'limits erts', field: 'grant')
      base = Manifest::Edit.repoint(medium, record: "limits #{MOVED}", field: 'grant', from: '@share.users', to: "@share.#{small.name}")
      system, users = %w[system users].map { |name| Manifest::Edit.referenced(base, record: 'machine', field: "#{name}_share") }
      Manifest::Edit.set(base, %w[quota_ns capacity_mcpu].flat_map do |field|
        [[[system.header, field], users.decimal(field)], [[users.header, field], system.decimal(field)]]
      end.to_h)
    end

    # The request erx_domain:create takes for each created domain, without its name: the
    # release at domain's indexes, the system principal's grant narrowed to the machine's cpus CPUs and
    # MediumBoot's arguments that keep the domain up. Its runtime starts a scheduler on each
    # whole CPU of the grant's rate (erx_boot_pool_plan), so the arguments name none.
    def spec(manifest, domain, cpus:)
      share = Manifest::Edit.referenced(manifest, record: 'principal system', field: 'grant')
      grant = MediumBoot.erlang_map(**ProductionImage::Run.narrowed(share, cpuset: (1 << cpus) - 1))
      MediumBoot.erlang_map(runtime: domain.runtime, release: domain.release, release_files: domain.release_files,
                            boot: "<<\"#{MediumBoot::DOMAIN_BOOT.name}\">>", memory: MediumBoot::DOMAIN_MEMORY,
                            outer: MediumBoot::DOMAIN_OUTER, grant: grant, lane: 4096,
                            args: MediumBoot.binary_args(MediumBoot::UP_ARGS), env: '<<>>')
    end

    # The map erx_lockhold_bench:cells/2 takes: the profile's sizes, the cells' one ops
    # parameter, the run's own deadline (run_ms), spec, the beam the shell bound (beam)
    # and each declared cell.
    def arguments(asked, spec:, beam:)
      wanted = asked.find(BENCHMARK)
      profile = only(wanted.cells.map { |cell| wanted.profiles.fetch(cell.operation) }, 'lockhold cells mix profiles')
      ops = only(wanted.cells.map { |cell| cell.parameters.fetch('ops') }, 'lockhold cells ask for different ops')
      cells = wanted.cells.map { |cell| "\#{operation=><<\"#{cell.operation}\">>,load=><<\"#{cell.load}\">>}" }
      "\#{warmup=>#{profile.warmup},samples=>#{profile.samples},ops=>#{Integer(ops)}," \
        "run_ms=>#{(RUN_SECONDS - RUN_MARGIN_SECONDS) * 1000},spec=>#{spec},beam=>#{beam}," \
        "cells=>[#{cells.join(',')}]}"
    end

    def only(values, mixed) = values.uniq.then { |found| found.one? ? found.first : raise(Error, mixed) }

    # Everything typed at the system's Erlang shell: each module's load lines, then the
    # run line, whose beam is the guest's pieces the shell bound.
    def exchanges(beams, asked, spec:)
      prefixes = MODULES.each_index.map { |index| "Lh#{index}x" }
      loads = MODULES.zip(prefixes).map do |name, prefix|
        BenchGuest.load_lines(beams.fetch(name), module_name: name, prefix: prefix)
      end
      guest = MODULES.index('erx_lockhold_bench')
      beam = BenchGuest.bound_beam(beams.fetch('erx_lockhold_bench'), prefix: prefixes[guest])
      steps = MODULES.zip(loads).flat_map do |name, lines|
        lines.each_with_index.map do |line, step|
          answer = step == lines.size - 1 ? BenchGuest::BEAM_DIGEST : BenchGuest::SHELL_OK
          BenchGuest::Exchange.new("load-#{name}-#{step}", line, answer, LOAD_SECONDS)
        end
      end
      run = "[io:put_chars([LhL,$\\n])||LhL<-erx_bench_hist:run([{erx_lockhold_bench," \
            "#{arguments(asked, spec: spec, beam: beam)}}])],io:format(\"#{DONE}~n\").\r"
      [*steps, BenchGuest::Exchange.new('cells', run, /\A#{Regexp.escape(DONE)}\r*\n\z/n, RUN_SECONDS)]
    end

    # A cell's figures from its raw samples: the median round in microseconds and the
    # operations a second at the median, every process's ops over the round.
    def figures(cell, cpus:)
      raw = cell.detail['raw']
      return {} unless cell.status == 'measured' && raw.is_a?(Array) && !raw.empty?

      hz = cell.detail.fetch('frequency_hz')
      median = raw.sort[(raw.size - 1) / 2]
      return {} unless median.positive?

      operations = 2 * cpus * cell.conditions.parameters.fetch('ops')
      { 'median_us' => (median.to_r / hz * 1_000_000).to_f.round(1), 'max_us' => (raw.max.to_r / hz * 1_000_000).to_f.round(1),
        'ops_per_second' => (operations * hz / median.to_r).to_f.round }
    end

    def report(serial, context:, timed_out:)
      judged = BenchMeasurement.boot(XdomainBench.lines(serial, timed_out: timed_out), asked, timed_out: timed_out)
      cells = judged.fetch(:cells).map do |cell|
        { 'operation' => cell.operation, 'load' => cell.conditions.load, 'status' => cell.status, 'reason' => cell.reason,
          **figures(cell, cpus: context.fetch('cpus')) }.compact
      end
      { 'benchmark' => BENCHMARK, 'context' => context, 'cells' => cells, 'refused' => judged.fetch(:refused),
        'complete' => cells.all? { |cell| %w[measured unsupported].include?(cell['status']) } }
    end

    private_class_method :only

    # One run on QEMU's virt under HVF at cpus CPUs: the image's boot with the
    # checkpoints above, then its report, written to build/bench/lockhold-<time>/result.json.
    class Run
      ACCEL = 'hvf'

      def initialize(root:, runner: Runner.new(owner_root: root, log_dir: File.join(root, 'build/logs')),
                     compiler: ENV.fetch('ERX_CLANG', ''), linker: ENV.fetch('ERX_LLD', ''), kernel_words: [])
        @root = File.realpath(root)
        @runner = runner
        @compiler = compiler
        @linker = linker
        @machine = SystemDomain.machine(Platform.development(@root))
        @command_line = KernelWords.bench_line(nil, kernel_words)
        @manifest = LockholdBench.manifest(@machine.platform, root: @root)
        @bench = Bench.new(root: @root, runner: @runner)
      end

      def call(cpus:)
        build_record = BenchG3.new(root: @root, runner: @runner).build_record(nil)
        built = SystemDomain.test_image(root: @root, runner: @runner, compiler: @compiler, linker: @linker, machine: @machine,
                                        fiasco: Fiasco.new(root: @root, runner: @runner, compiler: @compiler),
                                        directory: File.join(@root, 'build/lockhold-bench/image'), manifest: @manifest)
        domain = MediumBoot.domain_in(built.archive, codec: ABI::Codec.new(ABI::Generator.plan(root: @root).schema))
        beams = MODULES.to_h { |name| [name, @bench.compile_beam(name: name)] }
        steps = LockholdBench.exchanges(beams.transform_values(&:bytes), LockholdBench.asked,
                                        spec: LockholdBench.spec(@manifest, domain, cpus: cpus))
        booted = boot(built, steps, cpus: cpus)
        serial = File.binread(File.expand_path(booted.fetch(:serial), @root))
        context = context(booted, build_record, cpus: cpus, workload: beams.transform_values(&:sha256))
        write(LockholdBench.report(serial, context: context, timed_out: !booted[:timed_out].nil?))
      end

      private

      def boot(built, steps, cpus:)
        points = ProductionImage::Run.checkpoints(built, root: @root, watchdog: MediumBoot::Run::WATCHDOG, cpus: cpus,
                                                         manifest_source: @manifest, memory_mib: @machine.memory_mib, test_image: true)
        directory = File.join(@root, 'build/qemu', "lockhold-bench-#{cpus}cpu-#{Process.pid}-#{Random.bytes(8).unpack1('H*')}")
        report, timed_out = begin
          [Qemu.new(root: @root, runner: @runner)
               .run(platform: @machine.platform, accel: ACCEL, cpus: cpus, image: built.single, memory_mib: @machine.memory_mib,
                    checkpoints: XdomainBench.checkpoints(points, steps), directory: directory, command_line: @command_line), nil]
        rescue TranscriptTimeout => e
          [JsonInput.parse(File.binread(File.join(directory, 'report.json'), 1024 * 1024 + 1), max_bytes: 1024 * 1024, label: 'QEMU report'),
           e.message]
        end
        { serial: report.fetch('serial_log'), qemu_version: report['qemu_version'], image_sha256: report['image_sha256'],
          timed_out: timed_out }
      end

      def context(booted, build_record, cpus:, workload:)
        { 'host' => @bench.host_description, 'platform' => 'qemu-virt', 'accelerator' => ACCEL, 'cpus' => cpus,
          'qemu' => booted[:qemu_version], 'image_sha256' => booted[:image_sha256], 'command_line' => @command_line,
          'compiler' => build_record.fetch('compiler'), 'erts_build_flags' => build_record.fetch('flags'),
          'workload' => workload, 'baseline' => 'none', 'serial' => booted.fetch(:serial), 'timed_out' => booted[:timed_out] }.compact
      end

      def write(report)
        stamp = "lockhold-#{Time.now.utc.strftime('%Y%m%dT%H%M%S')}-#{Random.bytes(4).unpack1('H*')}"
        directory = OutputDirectory.prepare(root: @root, path: File.join(@root, 'build/bench', stamp))
        path = File.join(directory, 'result.json')
        File.write(path, "#{JSON.pretty_generate(report)}\n")
        report.merge('report' => path)
      end
    end
  end
end

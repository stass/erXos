# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'digest'
require 'fileutils'
require 'json'
require_relative 'abi'
require_relative 'bench'
require_relative 'bench_corpus'
require_relative 'bench_landing'
require_relative 'bench_measurement'
require_relative 'bench_suite'
require_relative 'error'
require_relative 'fiasco'
require_relative 'kernel_words'
require_relative 'manifest_edit'
require_relative 'medium_boot'
require_relative 'medium_image'
require_relative 'native_bench'
require_relative 'production_image'
require_relative 'programs'
require_relative 'qemu'
require_relative 'release_files'
require_relative 'runner'
require_relative 'typed_bench'

module Erx
  # The erl boot (docs/design-bench.md, "Workloads: real work and the wire"): the erl
  # benchmark's whole jobs (tar-extract, compile, kv-fsync) and erl-start's node, timed by
  # bench/erx_erl_bench.erl under erx_bench_hist on erXos and on stock OTP in Linux's
  # Erlang guest (LinuxErlangGuest), from the generator's inputs (BenchCorpus).
  #
  # erXos's side is a test image booted with a fresh medium, so the storage domain mounts
  # /data, at whose system Erlang shell the harness types the bench modules' beams and the
  # run line, as FsBench does. The system domain runs every cell: erl-start's because only
  # the system domain creates domains, and erl's beside it in QEMU, where root's session
  # has no data partition of its own. The image carries the inputs under GUEST_PATH and
  # erl-start's boot script, bin/erx_bench_start.boot, in its domain release, made when the
  # image is packed (START_BOOT), since
  # erx_domain:create/1 boots only a script the domain release holds.
  module ErlBench
    BOOT = 'erl'
    MODULES = %w[erx_bench_hist erx_erl_bench].freeze
    # A whole job takes seconds, so its cells take their own sizes under the expensive
    # profile: one warm-up act and twenty timed, the fewest a median takes; kv-fsync's act
    # takes milliseconds and keeps the profile's own (docs/design-bench.md, "Seconds, not
    # microseconds").
    WORKLOAD = BenchRecord::Profile.new(name: 'expensive', warmup: 1, samples: 20, runs: 1)
    OWN_SIZES = %w[kv-fsync].freeze
    # The generator's inputs by the guest's argument that names each, as file names.
    INPUTS = { archive: 'erx_net.tar', digests: 'erx_net.digests', rel: "#{BenchCorpus::START_RELEASE}.rel" }.freeze
    GUEST_PATH = '/test/erl'
    # The system domain's /tmp cap: the archive extracted (about 1 MiB) and its beams.
    TMP_MIB = 32
    # erl-start's domain: its budget, the words its ERTS runs, those
    # of MediumBoot's domain that stays up, and its boot script. The build refuses a domain
    # boot script without what every domain's kernel starts (ReleaseFiles::DOMAIN_BASE:
    # erx, the carrier the ready report crosses, erx_files and erx_net_client), so on erXos
    # the script boots those beside the .rel's kernel and stdlib.
    DOMAIN_MEMORY = 64 << 20
    DOMAIN_ARGS = MediumBoot::UP_ARGS
    START_BOOT = ReleaseFiles.domain_boot(BenchCorpus::START_RELEASE, applications: ReleaseFiles::DOMAIN_BASE)
    # How long the shell waits for the run's lines.
    RUN_SECONDS = 3600
    PLAIN = %r{\A[A-Za-z0-9_./-]{1,200}\z}

    module_function

    # Each operation's sizes: WORKLOAD, or the landing profile for OWN_SIZES.
    def profiles(benchmark)
      NativeBench.profiles(benchmark).to_h { |name, profile| [name, OWN_SIZES.include?(name) ? profile : WORKLOAD] }
    end

    # What a boot of benchmark asks: its erl cells at their sizes, on clock.
    def asked(benchmark, clock:)
      wanted = BenchMeasurement::Wanted.new(benchmark: benchmark, cells: benchmark.landing.fetch(BOOT), profiles: profiles(benchmark))
      BenchMeasurement::Asked.new(benchmarks: [wanted], clock: clock, pairs: [])
    end

    # The guest list erx_bench_hist's run/1 and main/1 take, as Erlang text: one
    # erx_erl_bench entry for each size its cells take, each with the arguments given
    # (paths as plain strings, Erlang text as Text). The text holds no space and no double
    # quote, since Linux's /init takes it from the kernel's command line, so a binary is
    # written atom_to_binary('...').
    Text = Data.define(:text)

    def guests(asked, arguments)
      terms = asked.benchmarks.flat_map do |wanted|
        wanted.cells.group_by { |cell| wanted.profiles.fetch(cell.operation) }.map do |profile, cells|
          guest('erx_erl_bench', benchmark: wanted.benchmark.name, warmup: profile.warmup, samples: profile.samples,
                                 cells: cells_text(cells), **arguments)
        end
      end
      "[#{terms.join(',')}]"
    end

    # One guest's term, {Module,Arguments}, as Erlang text: each field's value an Integer,
    # Text, or a plain name or path written as a binary. The wire rows' guest
    # (WireBench.board_guests) is made here too.
    def guest(module_name, **fields)
      values = fields.transform_values do |value|
        case value
        in Text then value.text
        in Integer then value.to_s
        else binary(value)
        end
      end
      "{#{module_name},#{map_text(values)}}"
    end

    # The cells' list, as Text.
    def cells_text(cells) = Text.new(text: "[#{cells.map { |cell| cell_text(cell) }.join(',')}]")

    # erl's guest list on the board (docs/design-bench.md, "The program rows on the board"):
    # root's session's /tmp and its home at /root on the card's data partition for the
    # scratch directories, and the inputs the typed set carries under guest_path.
    def board_guests(asked, guest_path:)
      guests(asked, { tmp: '/tmp', data: '/root',
                      **INPUTS.slice(:archive, :digests).transform_values { |name| "#{guest_path}/#{name}" } })
    end

    def binary(value)
      raise Error, "erl bench: #{value.inspect} is not a plain name or path" unless PLAIN.match?(value.to_s)

      "atom_to_binary('#{value}')"
    end

    def cell_text(cell)
      parameters = cell.parameters.map do |key, value|
        raise Error, "erl bench: parameter #{key.inspect} is not a plain integer" unless key.match?(/\A[a-z][a-z_-]*\z/) && value.is_a?(Integer)

        [key.include?('-') ? "'#{key}'" : key, value]
      end
      "\#{operation=>#{binary(cell.operation)},parameters=>#{map_text(parameters.to_h)}}"
    end

    def map_text(fields) = "\#{#{fields.map { |key, value| "#{key}=>#{value}" }.join(',')}}"

    private_class_method :binary, :cell_text, :map_text

    # The image's added entries of inputs, file name to bytes, as files under guest_path,
    # in the system release when system (ReleaseFiles.test_file), each written into directory with a receipt naming sources, the
    # paths under root its bytes are made from; id prefixes each entry's id.
    def added_inputs(root:, directory:, inputs:, system:, guest_path:, sources:, id:)
      codec = ABI::Codec.new(ABI::Generator.plan(root: root).schema)
      references = sources.map { |path| reference(root, File.join(root, path)) }
      files = inputs.map do |name, bytes|
        path = File.join(directory, name)
        File.binwrite(path, bytes)
        receipt = File.join(directory, "#{name}.receipt.json")
        File.write(receipt, JSON.pretty_generate('version' => 1, 'kind' => 'compiled', 'artifact' => reference(root, path),
                                                 'sources' => references))
        [path, receipt, { **ReleaseFiles.test_file("#{guest_path}/#{name}", system: system, codec: codec),
                          'kind' => codec.member('entry_kind', 'file'), 'id' => "#{id}-#{name.tr('.', '-')}",
                          'artifact' => path, 'receipt' => receipt }]
      end
      ProductionImage::Added.new(entries: files.map(&:last),
                                 inputs: files.flat_map { |path, receipt, _| [path, receipt] } + sources.map { |path| File.join(root, path) },
                                 imports: {})
    end

    def reference(root, path) = { 'path' => path.delete_prefix("#{root}/"), 'sha256' => Digest::SHA256.file(path).hexdigest }

    # The sources erl's inputs are made from.
    INPUT_SOURCES = ['tools/lib/erx/bench_corpus.rb', "#{BenchCorpus::SOURCE_APP}/src/erx_net.app.src"].freeze

    private_class_method :reference

    # The generator's inputs, file name to bytes, from the tree under root.
    def inputs(root)
      tree = BenchCorpus.source_tree(root)
      { INPUTS.fetch(:archive) => BenchCorpus.archive(tree), INPUTS.fetch(:digests) => BenchCorpus.digest_list(tree),
        INPUTS.fetch(:rel) => BenchCorpus.start_rel(root) }.transform_values { |bytes| bytes.b.freeze }.freeze
    end

    # The image's manifest: source with room for erl-start's one domain at a time and the
    # system domain's /tmp cap at TMP_MIB.
    def manifest(source)
      MediumBoot.manifest(Manifest::Edit.set(source, { ['runtime_limits system', 'tmp'] => TMP_MIB << 20 }),
                          row: '', domains: 1, domain_memory: DOMAIN_MEMORY)
    end

    # erXos's arguments beside the cells: the scratch directories, the inputs under
    # GUEST_PATH and erl-start's spec (start_spec).
    def erxos_arguments(artifacts, grant:)
      { tmp: '/tmp', data: '/data', **INPUTS.slice(:archive, :digests).transform_values { |name| "#{GUEST_PATH}/#{name}" },
        spec: start_spec(artifacts, grant: grant) }
    end

    # erl-start's spec, erx_domain:create/1's request less the name and boot timeout the
    # guest sets, as Text: its runtime and its release are the entries the archive's
    # artifacts map names (ProductionImage.resolve), the domain runtime and the start
    # boot script's run of the domain release.
    def start_spec(artifacts, grant:)
      runtime = artifacts[ProductionImage::DOMAIN_RUNTIME_ARTIFACT]
      run = artifacts[START_BOOT.name]
      raise Error, 'erl bench: the image lacks the domain runtime or the start boot script' unless runtime && run

      Text.new(text: MediumBoot.erlang_map(runtime: runtime.fetch('entry'), release: run.fetch('entry'),
                                           release_files: run.fetch('files'), memory: DOMAIN_MEMORY,
                                           outer: MediumBoot::DOMAIN_OUTER, grant: grant, lane: 4096,
                                           args: MediumBoot.binary_args(DOMAIN_ARGS), env: '<<>>', connections: 1,
                                           boot: "<<\"#{START_BOOT.name}\">>"))
    end

    # erl-start in a started system set (docs/design-bench.md, "The system set"): its
    # one cell at the system domain's own node, the one whose processes may create
    # domains, in an image that adds what the erl boot's adds for it (ErlBench.manifest,
    # START_BOOT). SystemBench reads it as it reads BlkBench.
    module Start
      BENCHMARK = 'erl-start'
      # The slowest of the board and raspi4b's model under TCG, as blk's: the hour the
      # harness gives a TCG run, an estimate the first runs revise.
      ERPC_SECONDS = 3600

      module_function

      def asked = ErlBench.asked(BenchSuite.benchmark(BENCHMARK), clock: 'counter')

      # A boot reads no log, so it has no details of its own.
      def details(_own) = {}

      # The plan's guest list: erx_erl_bench with the scratch directories and the start
      # domain's spec, its indexes from artifacts and its grant from the image's manifest.
      def plan_guests(asked, artifacts:, manifest:)
        ErlBench.guests(asked, { tmp: '/tmp', data: '/data',
                                 spec: ErlBench.start_spec(artifacts, grant: MediumBoot.created_grant(manifest)) })
      end
    end

    # One boot of the erl image for one benchmark: built once, booted on a fresh medium.
    class Run
      def initialize(root:, runner: Runner.new(owner_root: root, log_dir: File.join(root, 'build/logs')),
                     compiler: ENV.fetch('ERX_CLANG', ''), linker: ENV.fetch('ERX_LLD', ''),
                     platform: Platform.development(root), kernel_words: [])
        @root = File.expand_path(root)
        @runner = runner
        @compiler = compiler
        @linker = linker
        @machine = MediumBoot.machine(platform)
        @command_line = KernelWords.bench_line(nil, kernel_words)
        @manifest = ErlBench.manifest(platform.site_manifest_source(@root))
      end

      def memory_mib = @machine.memory_mib

      def call(benchmark, accel:, cpus:)
        image = built
        asked = ErlBench.asked(benchmark, clock: 'counter')
        run_line = TypedBench.run_line("[io:put_chars([ElL,$\\n])||ElL<-erx_bench_hist:run(#{ErlBench.guests(asked, image.fetch(:arguments))})]")
        steps = TypedBench.exchanges(modules: MODULES, beams: image.fetch(:beams).transform_values(&:bytes), prefix: 'El',
                                     run_line: run_line, run_seconds: RUN_SECONDS)
        points = ProductionImage::Run.checkpoints(image.fetch(:built), root: @root, watchdog: MediumBoot::Run::WATCHDOG, cpus: cpus,
                                                                       manifest_source: @manifest, memory_mib: memory_mib, test_image: true)
        directory = OutputDirectory.prepare(root: @root, path: File.join(@root, 'build/qemu', "erl-bench-#{accel}-#{cpus}cpu-#{Process.pid}-#{Random.bytes(8).unpack1('H*')}"))
        disk = MediumImage.create(directory: directory, name: 'erl-bench-medium', pieces: {})
        report, timed_out = begin
          [Qemu.new(root: @root, runner: @runner)
               .run(platform: @machine.platform, accel: accel, cpus: cpus, image: image.fetch(:built).single, memory_mib: memory_mib,
                    checkpoints: TypedBench.checkpoints(points, steps), directory: File.join(directory, 'boot'),
                    disks: [QemuPlan::Disk.new(path: disk)], command_line: @command_line), nil]
        rescue TranscriptTimeout => e
          [BenchGuest.read_report(File.join(directory, 'boot', 'report.json')), e.message]
        end
        serial = File.expand_path(report.fetch('serial_log'), @root)
        { serial: serial, seconds: report['elapsed_seconds'], lines: TypedBench.lines(File.binread(serial), timed_out: timed_out),
          image_sha256: report.fetch('image_sha256'), workloads: image.fetch(:beams).transform_values(&:sha256), compiler: @compiler,
          qemu_version: report['qemu_version'], command_line: @command_line, reused_from: report['reused_from'],
          timed_out: timed_out }.freeze
      end

      private

      # The test image, its bench modules' beams and erXos's guest arguments, made once.
      # Built by Programs.test_image with no programs: the bench inputs added to the system
      # release, and erl-start's boot script in the domain release.
      def built
        @built ||= begin
          image, = Programs.test_image(root: @root, runner: @runner, compiler: @compiler, linker: @linker, machine: @machine,
                                       fiasco: Fiasco.new(root: @root, runner: @runner, compiler: @compiler),
                                       build: File.join(@root, 'build/erl-bench'), programs: {}, manifest_source: @manifest,
                                       domains: [START_BOOT], added: added)
          bench = Bench.new(root: @root, runner: @runner)
          { built: image, beams: MODULES.to_h { |name| [name, bench.compile_beam(name: name)] },
            arguments: ErlBench.erxos_arguments(image.artifacts, grant: MediumBoot.created_grant(@manifest)) }.freeze
        end
      end

      # The inputs as system files under GUEST_PATH, each with a receipt naming the
      # generator and the application its bytes come from.
      def added
        code = OutputDirectory.prepare(root: @root, path: ProductionImage.clear_directory(root: @root, path: File.join(@root, 'build/erl-bench/inputs')))
        ErlBench.added_inputs(root: @root, directory: code, inputs: ErlBench.inputs(@root), system: true,
                              guest_path: GUEST_PATH,
                              sources: INPUT_SOURCES, id: 'erl-bench')
      end
    end

    # erXos's guest of the erl boot in a comparison session (BenchSystem): one boot of the
    # image, at one CPU, its lines judged against the one benchmark the session runs.
    class Guest
      def initialize(run:)
        @run = run
      end

      def system = 'erxos'
      def boot = BOOT
      def accelerators = %w[hvf]
      def forms(cpus) = [1, cpus].uniq
      def refusal = nil

      def call(benchmark, cells:, cpus:, accel:)
        measured = @run.call(benchmark, accel: accel, cpus: cpus)
        asked = ErlBench.asked(benchmark, clock: 'counter')
        answer = BenchMeasurement.boot(measured.fetch(:lines), asked, timed_out: !measured.fetch(:timed_out).nil?)
        BenchLanding.booted(measured, answer, memory_mib: @run.memory_mib, pinned: false)
      end
    end
  end
end

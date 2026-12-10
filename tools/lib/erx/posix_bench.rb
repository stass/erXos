# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'digest'
require 'fileutils'
require 'json'
require_relative 'abi'
require_relative 'bench_landing'
require_relative 'bench_corpus'
require_relative 'bench_measurement'
require_relative 'bench_toybox'
require_relative 'compiler_rt'
require_relative 'dependency_status'
require_relative 'error'
require_relative 'fiasco'
require_relative 'kernel_words'
require_relative 'manifest_edit'
require_relative 'medium_boot'
require_relative 'native_bench'
require_relative 'native_root'
require_relative 'native_runtime'
require_relative 'peer_bench'
require_relative 'platform'
require_relative 'production_image'
require_relative 'programs'
require_relative 'qemu'
require_relative 'release_files'
require_relative 'runtime'
require_relative 'session_domain'

module Erx
  # erXos's side of the posix benchmark (docs/design-bench.md, "How erXos runs the
  # program"): the programs suite's test image (Programs.test_image) with erx_peer_bench
  # added, the one C file Linux's guest also runs, built for erXos (-DERX_PEER_ERXOS) with
  # PeerBench's flags. Root's session types the program's command at its command shell,
  # the program writes its BENCH lines and its CLOCK line to the session's terminal, and
  # the serial log is read as every guest's is (NativeBench.guest_lines), judged by
  # BenchMeasurement.boot against what a posix run asks (PeerBench.asked).
  module PosixBench
    PROGRAM = 'erx_peer_bench'
    OUTPUT = 'build/posix-bench'
    # Root's session's /tmp cap: the largest cell's files, rate.copy-blocks's eight files
    # of 8,000 KiB, 62.5 MiB, fit under it (docs/design-bench.md, "How erXos runs the
    # program"), and the development manifest's 2 MiB holds none of read-seq's.
    TMP_MIB = 64
    # What the manifest grows root's session, and every budget that holds it, by: twice
    # the cap, since the session keeps half its budget for its own services, which /tmp
    # is charged to, and carves the other half as its programs' pool
    # (docs/design-system.md, "Resource policy").
    GROWTH_MIB = 2 * TMP_MIB
    # The program's defines on erXos, beside PeerBench.flags and a seed's: erXos's own,
    # and the path a copy of the program is started from, the release's /bin, where
    # Programs.test_image puts it and rc finds it (erx_shell_program:find/1).
    ERXOS_FLAGS = ['-DERX_PEER_ERXOS', %(-DERX_PEER_SELF="/bin/#{PROGRAM}")].freeze
    # The bench's toybox in the release's /bin (BenchToybox::ERXOS_PATH), by its name there.
    TOYBOX = File.basename(BenchToybox::ERXOS_PATH)
    # Where the image holds BenchCorpus's tree and archive, as Linux's initramfs does.
    CORPUS = "#{ReleaseFiles::DOMAIN_PREFIX}bench".freeze
    # The name of root's session's own limits and runtime limits in the image's manifest.
    ROOT_SESSION = 'root_session'
    # Where the typed set carries its Erlang guests, plan and inputs, which the system
    # domain's start words and root's session's node both have in their code paths.
    GUEST_PATH = '/test/bench'

    module_function

    # The image's manifest: source, the development manifest, with root's session's /tmp
    # cap set to TMP_MIB. Root's session alone takes it: the system principal's session
    # template is pointed at copies of the session limits and their runtime limits, called
    # ROOT_SESSION, and only the copies change, so every other template of the session
    # limits (a board's ntpd and bleuart, whose principals hold one such session each)
    # keeps them. Root's session's memory grows by GROWTH_MIB, and so do the system
    # principal's memory, which admits the session, and the machine's root_memory, which
    # holds the principal's. A session's runtime limits stay within its principal's
    # ceiling (dom_limits_within, liberx/system/dom_core.c), the system principal's native
    # limits, whose runtime limits are the system domain's own, so their /tmp cap is
    # raised to TMP_MIB too: a cap, charged only as the system domain's /tmp is used,
    # which nothing here uses. Root's session's node, where the walk types a typed run's
    # Erlang line, takes `-pa GUEST_PATH` after its own arguments.
    def manifest(source)
      tmp = TMP_MIB << 20
      growth = GROWTH_MIB << 20
      with_root_session = Manifest::Edit.copy(source, record: 'runtime_limits session', name: ROOT_SESSION)
                                        .then { |text| Manifest::Edit.copy(text, record: 'limits session', name: ROOT_SESSION) }
                                        .then { |text| repointed(text, record: "limits #{ROOT_SESSION}", field: 'runtime_limits') }
                                        .then { |text| repointed(text, record: 'session system', field: 'limits') }
      grown = Manifest::Edit.grow(with_root_session, { ["limits #{ROOT_SESSION}", 'memory'] => growth,
                                                       ['principal system', 'memory'] => growth,
                                                       %w[machine root_memory] => growth })
      capped = Manifest::Edit.set(grown, { ["runtime_limits #{ROOT_SESSION}", 'tmp'] => tmp, ['runtime_limits system', 'tmp'] => tmp })
      Manifest::Edit.with_args(capped, record: 'session system', words: ['-pa', GUEST_PATH])
    end

    # text with field of record, which names the session's record of the field's own kind
    # (a limits field names limits, a runtime_limits field runtime limits), naming
    # ROOT_SESSION's instead.
    def repointed(text, record:, field:)
      Manifest::Edit.repoint(text, record: record, field: field, from: "@#{field}.session", to: "@#{field}.#{ROOT_SESSION}")
    end
    private_class_method :repointed

    # The machine the image boots on: the platform's own. QEMU virt's RAM is whatever -m
    # gives, so it grows by GROWTH_MIB for the root_memory the manifest adds; any other
    # platform's RAM is its hardware's, and the manifest's check proves the grown
    # root_memory within it.
    def machine(platform)
      development = ProductionImage::Machine.development(platform)
      return development unless platform.name == Platform::DEVELOPMENT_NAME

      development.with(memory_mib: platform.memory_mib + GROWTH_MIB)
    end

    # The program's flags beyond the tree's for runs of benchmark under accel: erXos's
    # define, PeerBench's and seeded, a seeded fault's.
    def flags(accel:, benchmark:, seeded: [])
      [*ERXOS_FLAGS, *PeerBench.flags(accel: accel, benchmark: benchmark, toybox: BenchToybox::ERXOS_PATH), *seeded].freeze
    end

    # The line typed at root's command shell: the program's benchmark (posix or rate) at
    # the boot's CPU count, which the program places its threads and copies by and never
    # asks the system for.
    def command(benchmark, cpus) = "#{[PROGRAM, *PeerBench.arguments(benchmark, cpus: cpus)].join(' ')}\r"

    # The boot's checkpoints: the production boot to the system's command shell (points),
    # root's session's command shell, which the command is typed at, and the program's
    # first and last lines, its last due within its own deadline under accel and
    # NativeBench's margin.
    def checkpoints(points, benchmark:, cpus:, accel:)
      [*SessionDomain.root_shell(points, command(benchmark, cpus)),
       { name: 'bench-timing', pattern: /\Aerx: bench: timing/n, seconds: 60 },
       { name: 'bench-done', pattern: /\Aerx: bench: done/n,
         seconds: PeerBench.run_deadline(accel, benchmark: benchmark) + NativeBench::DEADLINE_MARGIN_SECONDS }].freeze
    end

    # Builds the image under OUTPUT on platform for runs of benchmark under accel, on fiasco as last
    # built, holding the bench's toybox and corpus (bench_parts) and added, the caller's
    # parts. Answers the built image, its machine and manifest, and the program's flags,
    # SHA-256 and compiler (PeerBench.compiler_version, as Linux's record names it), and the
    # toybox's SHA-256.
    def build(root:, runner:, compiler:, linker:, platform:, accel:, benchmark:, seeded: [], added: nil,
              fiasco: Fiasco.new(root: root, runner: runner, compiler: compiler))
      named = PeerBench.compiler_version(runner, compiler)
      on = machine(platform)
      source = manifest(platform.manifest_source(root))
      directory = File.join(root, OUTPUT, benchmark)
      bench = bench_parts(root: root, runner: runner, compiler: compiler, linker: linker, platform: on.platform, fiasco: fiasco,
                          directory: File.join(directory, 'bench'))
      built, programs = Programs.test_image(root: root, runner: runner, compiler: compiler, linker: linker, machine: on,
                                            fiasco: fiasco, build: directory, programs: { PROGRAM => PeerBench::SOURCE },
                                            manifest_source: source,
                                            flags: flags(accel: accel, benchmark: benchmark, seeded: seeded),
                                            added: joined(bench.fetch(:added), added))
      { built: built, machine: on, manifest: source, benchmark: benchmark,
        flags: flags(accel: accel, benchmark: benchmark, seeded: seeded),
        program_sha256: Digest::SHA256.file(programs.fetch(PROGRAM).fetch(:program)).hexdigest,
        toybox_sha256: Digest::SHA256.file(bench.fetch(:toybox)).hexdigest, compiler: named }.freeze
    end

    # The bench's toybox and corpus as the image's parts, built under directory
    # (docs/design-bench.md, "How erXos runs the program"): toybox (BenchToybox) as the
    # program TOYBOX of the release's /bin, the one place a session's program starts
    # programs from, as PosixBench.toybox builds it and attributed whole under toybox's
    # license (ProductionImage::Archive); and BenchCorpus's tree and archive under CORPUS, read-only.
    # Answers the parts (ProductionImage::Added) and the toybox program's path.
    def bench_parts(root:, runner:, compiler:, linker:, platform:, fiasco:, directory:)
      codec = ABI::Codec.new(ABI::Generator.plan(root: root).schema)
      runtime = NativeRuntime.new(root: root, runner: runner, compiler: compiler, linker: linker, fiasco: fiasco,
                                  platform: platform).build
      program, library = toybox(root: root, runner: runner, compiler: compiler, linker: linker, platform: platform,
                                fiasco: fiasco, libc: runtime.libc, headers: runtime.headers, directory: directory)
      corpus = corpus_entries(root: root, directory: File.join(directory, 'corpus'), codec: codec)
      attributed = ProductionImage::Archive.new(path: library, label: 'toybox libbenchtoybox.a', license: BenchToybox::LICENSE,
                                                status: DependencyStatus::PERMANENT, notices: BenchToybox::NOTICES)
      { added: ProductionImage::Added.new(entries: [ProductionImage.program_entry(TOYBOX, program, codec: codec), *corpus].freeze,
                                          inputs: [*program.fetch(:inputs), *corpus.flat_map { |entry| entry.values_at('artifact', 'receipt') },
                                                   File.join(root, BenchCorpus::SOURCE)].uniq.freeze,
                                          imports: {}.freeze, archives: [attributed].freeze),
        toybox: program.fetch(:program) }.freeze
    end

    # The bench's toybox (BenchToybox) for erXos, built under directory: its archive
    # (toybox_archive), compiled against headers, the runtime's musl header tree, and linked
    # as the program TOYBOX from NativeRoot::PROGRAM against libc, the runtime's musl. Answers the program
    # (NativeRoot#build_task_receipted) and the archive.
    def toybox(root:, runner:, compiler:, linker:, platform:, fiasco:, libc:, headers:, directory:)
      Runtime.reading(root: root) do
        native = NativeRoot.new(root: root, runner: runner, compiler: compiler, linker: linker, platform: platform, fiasco: fiasco)
        archive = toybox_archive(root: root, runner: runner, native: native, headers: headers, directory: directory)
        [native.build_task_receipted(name: TOYBOX, sources: NativeRoot::PROGRAM, directory: File.join(directory, 'toybox'),
                                     archives: [archive, libc, CompilerRt.archive(root: root, runner: runner, compiler: compiler)]),
         archive]
      end
    end

    # toybox's sources for erXos, compiled under directory against headers, a musl header
    # tree (Musl#merge_headers), as inherited C (NativeRoot#inherited_archive), which an
    # image attributes whole under toybox's license. Answers the archive.
    def toybox_archive(root:, runner:, native:, headers:, directory:)
      tree = BenchToybox.generate(root: root, runner: runner, directory: File.join(directory, 'toybox-generated'))
      native.inherited_archive(name: 'benchtoybox', base: tree.root, sources: tree.sources,
                               flags: [*BenchToybox::FLAGS, *BenchToybox::ERXOS_FLAGS, '-I', tree.root],
                               headers: headers, directory: File.join(directory, 'toybox-objects'))
    end

    # BenchCorpus's tree and archive written under directory, each a file entry under
    # CORPUS with a receipt naming the generator, BenchCorpus::SOURCE, as its source.
    def corpus_entries(root:, directory:, codec:)
      FileUtils.rm_rf(directory)
      tree = BenchCorpus.tree
      files = [*tree.map { |entry| ["tree/#{entry.path}", entry.bytes] }, ['tree.tar', BenchCorpus.archive(tree)]]
      reference = ->(path) { { 'path' => path.delete_prefix("#{root}/"), 'sha256' => Digest::SHA256.file(path).hexdigest } }
      generator = reference.call(File.join(root, BenchCorpus::SOURCE))
      files.each_with_index.map do |(name, bytes), index|
        artifact = File.join(directory, name)
        FileUtils.mkdir_p(File.dirname(artifact))
        File.binwrite(artifact, bytes)
        receipt = File.join(directory, 'receipts', "#{index}.json")
        FileUtils.mkdir_p(File.dirname(receipt))
        File.write(receipt, JSON.pretty_generate('version' => 1, 'kind' => 'compiled', 'artifact' => reference.call(artifact),
                                                 'sources' => [generator]))
        { 'path' => "#{CORPUS}/#{name}", 'kind' => codec.member('entry_kind', 'file'), 'flags' => 0,
          'id' => "bench-corpus-#{index}", 'artifact' => artifact, 'receipt' => receipt }.freeze
      end
    end

    # Two images' parts as one, either of them absent (nil).
    def joined(first, second)
      parts = [first, second].compact
      ProductionImage::Added.new(entries: parts.flat_map(&:entries).freeze, inputs: parts.flat_map(&:inputs).uniq.freeze,
                                 imports: parts.map(&:imports).reduce({}, :merge).freeze,
                                 archives: parts.flat_map(&:archives).freeze)
    end

    # One boot of the built image (build's answer) at cpus CPUs under accel with the kernel
    # command line command_line, running the benchmark it was built for, its serial log in
    # directory: QEMU's report.
    def boot(root:, runner:, built:, cpus:, accel:, directory:, command_line:)
      machine = built.fetch(:machine)
      image = built.fetch(:built)
      points = ProductionImage::Run.checkpoints(image, root: root, watchdog: MediumBoot::Run::WATCHDOG, cpus: cpus,
                                                       manifest_source: built.fetch(:manifest),
                                                       memory_mib: machine.memory_mib, test_image: true)
      Qemu.new(root: root, runner: runner)
          .run(platform: machine.platform, accel: accel, cpus: cpus, image: image.single, memory_mib: machine.memory_mib,
               checkpoints: checkpoints(points, benchmark: built.fetch(:benchmark), cpus: cpus, accel: accel),
               directory: directory, command_line: command_line)
    end

    # erXos's posix guest for a comparison session (BenchSystem): one boot of the image,
    # whose program prints a BENCH line for every cell of the posix boot and one CLOCK
    # line. It boots in one CPU and in the landing boot's count, is built with the landing
    # profiles, as Linux's guest it is set beside, and is built once per session, at
    # its first boot.
    class Guest
      def initialize(root:, runner:, compiler: ENV.fetch('ERX_CLANG', ''), linker: ENV.fetch('ERX_LLD', ''),
                     platform: Platform.development(root), kernel_words: [])
        @root = File.expand_path(root)
        @runner = runner
        @compiler = compiler
        @linker = linker
        @platform = platform
        @kernel_words = kernel_words
      end

      def system = 'erxos'
      def boot = 'posix'
      def accelerators = %w[hvf tcg]
      def forms(cpus) = [1, cpus].uniq
      def refusal = nil

      def call(benchmark, cells:, cpus:, accel:)
        # A session boots every guest under one accelerator (BenchSession), so the image
        # built for the first boot of a benchmark is every boot's of it.
        built = (@built ||= {})[benchmark.name] ||=
          PosixBench.build(root: @root, runner: @runner, compiler: @compiler, linker: @linker, platform: @platform,
                           accel: accel, benchmark: benchmark.name)
        directory = File.join(@root, 'build/qemu', "posix-bench-#{accel}-#{cpus}cpu-#{Process.pid}-#{Random.bytes(8).unpack1('H*')}")
        # Every benchmark boot's words with the caller's (bench --kernel-words), which the run's record keeps.
        line = KernelWords.bench_line(ProductionImage::Run::COMMAND_LINES[accel], @kernel_words)
        report = PosixBench.boot(root: @root, runner: @runner, built: built, cpus: cpus, accel: accel, directory: directory,
                                 command_line: line)
        serial = report.fetch('serial_log')
        answer = BenchMeasurement.boot(NativeBench.guest_lines(File.binread(serial)),
                                       PeerBench.asked(benchmark.name, cpus: cpus, clock: 'counter'))
        measured = { serial: serial, image_sha256: report.fetch('image_sha256'), flags: built.fetch(:flags),
                     compiler: built.fetch(:compiler),
                     workloads: { PROGRAM => built.fetch(:program_sha256), TOYBOX => built.fetch(:toybox_sha256) },
                     qemu_version: report['qemu_version'], command_line: line, reused_from: report['reused_from'] }
        BenchLanding.booted(measured, answer, memory_mib: built.fetch(:machine).memory_mib, pinned: PeerBench.pins?(benchmark.name))
      end
    end
  end
end

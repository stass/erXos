# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'digest'
require 'json'
require_relative 'abi'
require_relative 'boot_file'
require_relative 'boot_partition'
require_relative 'build_kind'
require_relative 'erlang_apps'
require_relative 'error'
require_relative 'fiasco'
require_relative 'kernel_words'
require_relative 'native_bench'
require_relative 'oracle'
require_relative 'output_directory'
require_relative 'production_image'
require_relative 'runner'
require_relative 'runtime'
require_relative 'blk_bench'
require_relative 'peer_bench'
require_relative 'posix_bench'
require_relative 'erl_bench'
require_relative 'wire_bench'

module Erx
  # The system set (docs/design-bench.md, "The system set"): a benchmark that needs the
  # development system, blk first, runs on the board from the boot set of a development
  # test image that carries, under GUEST_PATH, its guests, its plan (erx_bench_plan,
  # generated here from the benchmark's declaration) and erx_bench_boot, which the set's
  # command line starts (START_WORDS). Nothing is typed at the console: the image names
  # its boot from the entry's command line and writes the same naming, BENCH and CLOCK
  # lines a bench root's boot writes, so the walk, the console and the log's reader take
  # the set unchanged.
  #
  # The image is test code and is built only through ProductionImage's test entry point,
  # which marks its archive ERX_PACK_TEST_CODE; the kernel refuses such an archive in any
  # build but a development one. check_set refuses a set handed to a board run whose
  # kernel8.img does not carry both marks, before anything is served.
  module SystemBench
    GUEST_PATH = PosixBench::GUEST_PATH
    STARTER = 'erx_bench_boot'
    PLAN = 'erx_bench_plan'
    START_WORDS = ['-pa', GUEST_PATH, '-run', STARTER, 'main'].freeze
    # A typed set's image only names its boot; the walk types the run at root's command
    # shell (docs/design-bench.md, "The program rows on the board").
    TYPED_START_WORDS = ['-pa', GUEST_PATH, '-run', STARTER, 'announce'].freeze
    # The typed benchmarks this tree builds: rate joins once its sets are laid apart from
    # posix's (each program is built with its own benchmark's run deadline, and every call
    # lays its set in the one typed directory), and erl-rate once it is declared; steps
    # already knows it.
    TYPED = %w[posix erl wire].freeze
    # The typed benchmarks whose run is an Erlang module's main/1 at root's Erlang shell,
    # each with the module that owns its cells: its asked, its guest modules (MODULES, the
    # run's last), the guest list the image's plan gives (board_guests), its inputs and its
    # run's deadline (RUN_SECONDS).
    ERLANG = { 'erl' => ErlBench, 'wire' => WireBench }.freeze
    # The module whose main/1 each Erlang run line calls.
    RUN_MODULES = { 'erl' => 'erx_erl_bench', 'erl-rate' => 'erx_erl_bench', 'wire' => 'erx_wire_bench' }.freeze
    # A step a typed entry's walk types: line, ending with a carriage return, once it has
    # read the banner after names, the session's command shell's or the Erlang shell's.
    Step = Data.define(:after, :line)
    STEP_BANNERS = %i[session erlang].freeze
    RUN_LINE_BYTES = 70
    BOOT_NAME = /\A[0-9a-f]{32}\z/
    REFUSED = 'a system set runs test code, which only a development test image carries'
    # A benchmark the system set runs: the module that owns its cells (asked, the plan's
    # guest list, plan_guests, its boots' details and ERPC_SECONDS), its guest modules under
    # bench/ in load order, the node they run at (OWN_NODE: the system domain's own), the application that node runs before
    # the work starts, the prefixes of the kernel log's lines the boot writes, none for a
    # benchmark whose boot reads no log, and what its image adds beside the code: the
    # domain boot scripts it carries in place of the manifest's own, and manifest, the
    # edit of the board's development test manifest it boots.
    Declared = Data.define(:owner, :guests, :node, :application, :log_filters, :domains, :manifest)
    UNEDITED = ->(source) { source }
    # The node erx_bench_boot runs at, the system domain's, whose processes may create
    # domains: the plan names it as node(), so no name is written down.
    OWN_NODE = :own
    ERLC_DEADLINE = 120

    module_function

    def declared?(name) = declarations.key?(name)

    def declared(name) = declarations.fetch(name) { raise Error, "bench: #{name} is not a system benchmark" }

    def declarations
      { BlkBench::BENCHMARK => Declared.new(owner: BlkBench, guests: BlkBench::MODULES, node: BlkBench::NODE_NAME,
                                            application: 'erx_storage', log_filters: [BlkBench::START_QUERY], domains: [],
                                            manifest: UNEDITED),
        ErlBench::Start::BENCHMARK => Declared.new(owner: ErlBench::Start, guests: ErlBench::MODULES, node: OWN_NODE,
                                                   application: 'erx_domain', log_filters: [],
                                                   domains: [ErlBench::START_BOOT], manifest: ErlBench.method(:manifest)) }.freeze
    end

    def typed?(name) = TYPED.include?(name)

    # The words a typed entry's run is given, the QEMU boot's (PeerBench.arguments) with
    # the entry's name last: the one source of the line typed and of what the judge holds
    # the run's CLOCK line to.
    def typed_arguments(name, cpus:, boot_name:)
      raise Error, "bench: #{boot_name.inspect} is not a boot's name" unless BOOT_NAME.match?(boot_name.to_s)

      case name
      in 'posix' | 'rate' then [*PeerBench.arguments(name, cpus: cpus), boot_name]
      in 'erl' | 'erl-rate' | 'wire' then [name, boot_name]
      else raise Error, "bench: #{name} is not a typed benchmark"
      end
    end

    # What a typed entry of name asks of its boot: the run's cells and its words.
    def typed_asked(name, cpus:, boot_name:)
      owner = ERLANG[name]
      asked = owner ? owner.asked(BenchSuite.benchmark(name), clock: 'counter') : PeerBench.asked(name, cpus: cpus, clock: 'counter')
      asked.with(arguments: typed_arguments(name, cpus: cpus, boot_name: boot_name))
    end

    # The seconds a typed run of name under accel is given: an Erlang run's own, the
    # program's (PeerBench.run_deadline) otherwise.
    def typed_deadline(name, accel:) = ERLANG[name]&.const_get(:RUN_SECONDS) || PeerBench.run_deadline(accel, benchmark: name)

    # erx_bench_plan's source for a typed Erlang run of name: the guest list its main/1
    # runs (erx_bench_hist:typed/2), with the inputs under GUEST_PATH.
    def typed_plan_source(name)
      owner = ERLANG.fetch(name) { raise Error, "bench: #{name} is not a typed Erlang benchmark" }
      guests = owner.board_guests(owner.asked(BenchSuite.benchmark(name), clock: 'counter'), guest_path: GUEST_PATH)
      <<~ERLANG
        %% SPDX-License-Identifier: BSD-2-Clause
        %% Generated by tools/lib/erx/system_bench.rb from the #{name} benchmark's declaration
        %% (docs/design-bench.md, "The program rows on the board"). Do not edit.
        -module(#{PLAN}).
        -export([plan/0]).

        -spec plan() -> map().
        plan() ->
            \#{arguments => #{guests}}.
      ERLANG
    end

    # A typed entry's steps, a pure function of the benchmark, the board's CPU count and
    # the queue's own name for the entry, never bytes read from the board.
    def steps(name, cpus:, boot_name:)
      words = typed_arguments(name, cpus: cpus, boot_name: boot_name)
      lines = if RUN_MODULES.key?(name)
                [[:session, 'erl'], [:erlang, "#{RUN_MODULES.fetch(name)}:main(#{JSON.generate(words)})."]]
              else
                [[:session, [PosixBench::PROGRAM, *words].join(' ')]]
              end
      lines.map do |after, text|
        raise Error, "bench: #{name}'s run line is longer than #{RUN_LINE_BYTES} bytes" if text.bytesize > RUN_LINE_BYTES

        Step.new(after: after, line: "#{text}\r")
      end.freeze
    end

    # What a system set of name asks of its boots.
    def asked(name) = declared(name).owner.asked

    # The guest's deadline the plan carries, which the walk's end deadline adds its margin to.
    def deadline_seconds(name) = declared(name).owner::ERPC_SECONDS

    # The start words as the set's kernel command line carries them.
    def start_words(words = START_WORDS) = words.map { |word| "#{NativeBench::NAME_WORD}#{word}" }.freeze

    # erx_bench_plan's source for name at what asked asks, in the archive whose artifacts
    # map is artifacts (ProductionImage.resolve) and whose manifest is manifest: one
    # function that returns the plan's data, ASCII and generated, never checked in.
    def plan_source(name, artifacts:, manifest:, asked: asked(name))
      declared = declared(name)
      owner = declared.owner
      <<~ERLANG
        %% SPDX-License-Identifier: BSD-2-Clause
        %% Generated by tools/lib/erx/system_bench.rb from the #{name} benchmark's declaration
        %% (docs/design-bench.md, "The system set"). Do not edit.
        -module(#{PLAN}).
        -export([plan/0]).

        -spec plan() -> map().
        plan() ->
            \#{guests => [#{declared.guests.join(', ')}],
              node => #{declared.node == OWN_NODE ? 'node()' : "'#{declared.node}'"},
              application => #{declared.application},
              arguments => #{owner.plan_guests(asked, artifacts: artifacts, manifest: manifest)},
              log_filters => [#{declared.log_filters.map { |filter| "<<\"#{filter}\">>" }.join(', ')}],
              deadline_ms => #{owner::ERPC_SECONDS * 1000}}.
      ERLANG
    end

    # Raises unless the set in directory boots a development test image: its kernel8.img's
    # archive carries ERX_PACK_DEVELOPMENT and ERX_PACK_TEST_CODE.
    def check_set(directory, codec:)
      header = BootFile.archive_header(codec: codec, path: File.join(directory, BootPartition::KERNEL))
      marks = codec.member('pack_flags', 'development') | codec.member('pack_flags', 'test_code')
      raise Error, "bench: #{directory}: #{REFUSED}" unless header.fetch('flags').allbits?(marks)
    end

    # The system set of a benchmark for a board's platform, laid out under
    # NativeBench::BoardSets::DIRECTORY as a bench set is: the development test image on
    # machine (the board's by default, QEMU's model's for a set QEMU boots) with the
    # benchmark's code added, and the development set's files with the bench words
    # (KernelWords.bench) and the start words on its line. Answers Laid: the bench set's
    # facts (NativeBench::BoardSets::Laid, whose root flags are none) and the SHA-256 of
    # each module the image carries under GUEST_PATH, by name.
    Laid = Data.define(:set, :image, :deadline_seconds, :root_flags, :image_beams)

    class Sets
      def initialize(root:, platform:, runner: Runner.new(owner_root: root, log_dir: File.join(root, 'build/logs')),
                     compiler: ENV.fetch('ERX_CLANG', ''), linker: ENV.fetch('ERX_LLD', ''), kernel_words: [],
                     start_words: SystemBench.start_words, machine: ProductionImage::Machine.development(platform))
        raise Error, "bench: #{platform.name} boots no boot partition" unless BootPartition.boot_partition_medium?(platform)

        @root = File.expand_path(root)
        @platform = platform
        @machine = machine
        @runner = runner
        @compiler = compiler
        @linker = linker
        @words = [*KernelWords.bench(kernel_words), *start_words].freeze
      end

      # Builds the kernel and the platform's first stage (Fiasco#build_for), then lays out
      # benchmark name's set (laid_out, which takes options). Every set's image boots that
      # first stage, and on a fresh tree a board's own bootstrap exists only after this
      # build; subclasses override only laid_out, so none skips it.
      def call(name, jobs: 4, **options)
        fiasco = Fiasco.new(root: @root, runner: @runner, compiler: @compiler)
        fiasco.build_for(@platform, jobs: jobs)
        laid_out(fiasco, name, **options)
      end

      private

      # Benchmark name's set on fiasco as built.
      def laid_out(fiasco, name)
        build = File.join(@root, 'build', "system-bench-#{@platform.name}-#{name}")
        image = image(fiasco, name, build)
        directory = OutputDirectory.fresh(root: @root, path: File.join(@root, NativeBench::BoardSets::DIRECTORY, name))
        set = BootPartition.lay_out_set(root: @root, runner: @runner, platform: @platform, build_kind: BuildKind::DEVELOPMENT,
                                        bootable: image.single, directory: directory, compiler: @compiler, linker: @linker,
                                        kernel_words: @words)
        Laid.new(set: set, image: image, deadline_seconds: SystemBench.deadline_seconds(name), root_flags: nil,
                 image_beams: Dir.glob(File.join(build, 'code', '*.beam')).sort
                                 .to_h { |beam| [File.basename(beam, '.beam'), Digest::SHA256.file(beam).hexdigest] })
      end

      # The development test image of the declared manifest, carrying the declared domain
      # boot scripts, with the starter, the guests and the plan added to the system release
      # under GUEST_PATH, each a system file with a compiled receipt. The plan is written by
      # its writer (planned), within the pack.
      def image(fiasco, name, build)
        declared = SystemBench.declared(name)
        code = OutputDirectory.prepare(root: @root, path: ProductionImage.clear_directory(root: @root, path: File.join(build, 'code')))
        codec = ABI::Codec.new(ABI::Generator.plan(root: @root).schema)
        manifest = declared.manifest.call(@machine.test_manifest(@root))
        sources = [STARTER, *declared.guests].map { |module_name| File.join(@root, 'bench', "#{module_name}.erl") }
        added = [entries(code, sources, codec, system: true), planned(code, name, codec, manifest)]
        ProductionImage.new(root: @root, runner: @runner, compiler: @compiler, linker: @linker, machine: @machine, fiasco: fiasco)
                       .build_test_image(directory: ProductionImage.clear_directory(root: @root, path: File.join(build, 'image')),
                                         added: ProductionImage::Added.join(*added),
                                         domains: declared.domains, manifest_source: manifest)
      end

      # The plan's entry, declared by its path, and its writer, which the pack calls with
      # the archive's artifacts map (ProductionImage.resolve) before it hashes its inputs:
      # the plan's source from that map and manifest, compiled into code, with its receipt.
      def planned(code, name, codec, manifest)
        source = File.join(code, "#{PLAN}.erl")
        beam = File.join(code, "#{PLAN}.beam")
        writer = lambda do |artifacts|
          File.write(source, SystemBench.plan_source(name, artifacts: artifacts, manifest: manifest))
          receipt(compile(code, source), source)
        end
        ProductionImage::Added.new(entries: [row(beam, codec, system: true)], inputs: [beam, source, receipt_path(beam)],
                                   imports: {}, writers: [writer])
      end

      # Each of sources compiled into code, as a file under GUEST_PATH in the system
      # release when system, else the domain release (ReleaseFiles.test_file), with a
      # compiled receipt.
      def entries(code, sources, codec, system:)
        beams = sources.map { |source| [compile(code, source), source] }
        beams.each { |beam, source| receipt(beam, source) }
        ProductionImage::Added.new(entries: beams.map { |beam, _| row(beam, codec, system: system) },
                                   inputs: beams.flat_map { |beam, source| [beam, source, receipt_path(beam)] }, imports: {})
      end

      # beam's entry row, which names its bytes and its receipt by path.
      def row(beam, codec, system:)
        name = File.basename(beam, '.beam')
        { **ReleaseFiles.test_file("#{GUEST_PATH}/#{name}.beam", system: system, codec: codec),
          'kind' => codec.member('entry_kind', 'file'), 'id' => "system-bench-#{name.tr('_', '-')}", 'artifact' => beam,
          'receipt' => receipt_path(beam) }
      end

      def receipt_path(beam) = "#{beam.delete_suffix('.beam')}.receipt.json"

      # beam's compiled receipt, naming source.
      def receipt(beam, source)
        File.write(receipt_path(beam), JSON.pretty_generate('version' => 1, 'kind' => 'compiled', 'artifact' => reference(beam),
                                                            'sources' => [reference(source)]))
      end

      # source's beam, compiled into directory by the stock oracle's erlc with the flags
      # of erXos's own applications.
      def compile(directory, source)
        erlc = File.join(File.dirname(Oracle.new(root: @root, runner: @runner).erl_path(Runtime::HOST_OTP_FLAVOUR)), 'erlc')
        name = File.basename(source, '.erl')
        @runner.run([erlc, *ErlangApps::FLAGS, '-o', directory, source], name: "erlc-system-bench-#{name}",
                                                                          deadline: ERLC_DEADLINE, chdir: @root,
                                                                          env: Oracle::CLEAN_ERLANG_ENV)
        File.join(directory, "#{name}.beam")
      end

      def reference(path) = { 'path' => path.delete_prefix("#{@root}/"), 'sha256' => Digest::SHA256.file(path).hexdigest }
    end

    # A typed set: the posix image of docs/design-bench.md, "How erXos runs the program",
    # built through PosixBench for the board's platform with erx_bench_boot added under
    # GUEST_PATH, laid out as a system set is, its line starting only announce/0. A set
    # serves the one typed benchmark name it is built for, which the walk types. accel (a key of
    # PeerBench::DEADLINE_FACTORS) is the one fact behind both run deadlines: the one the
    # program is compiled with and the laid set's, which the walk holds the run to. The
    # board's walk runs native; the QEMU stand-in's runs under TCG.
    class TypedSets < Sets
      def initialize(**options) = super(**options, start_words: SystemBench.start_words(TYPED_START_WORDS))

      private

      # Benchmark name's typed set for accel, its image built on fiasco.
      def laid_out(fiasco, name, accel:)
        raise Error, "bench: #{name} is not a typed benchmark" unless SystemBench.typed?(name)

        build = File.join(@root, 'build', "typed-bench-#{@platform.name}")
        code = OutputDirectory.prepare(root: @root, path: ProductionImage.clear_directory(root: @root, path: File.join(build, 'code')))
        built = PosixBench.build(root: @root, runner: @runner, compiler: @compiler, linker: @linker, platform: @platform,
                                 accel: accel, benchmark: name, added: added_entries(code, name), fiasco: fiasco)
        directory = OutputDirectory.fresh(root: @root, path: File.join(@root, NativeBench::BoardSets::DIRECTORY, 'typed'))
        set = BootPartition.lay_out_set(root: @root, runner: @runner, platform: @platform, build_kind: BuildKind::DEVELOPMENT,
                                        bootable: built.fetch(:built).single, directory: directory, compiler: @compiler,
                                        linker: @linker, kernel_words: @words)
        Laid.new(set: set, image: built.fetch(:built), deadline_seconds: SystemBench.typed_deadline(name, accel: accel), root_flags: nil,
                 image_beams: Dir.glob(File.join(code, '*.beam')).sort
                                 .to_h { |beam| [File.basename(beam, '.beam'), Digest::SHA256.file(beam).hexdigest] })
      end

      # The image's added entries, all under GUEST_PATH: STARTER compiled into code in the
      # system release, whose domain runs it, and for an Erlang run its guests, its plan
      # and its inputs in the domain release, root's session's / (and every
      # other domain's of the test image), where the walk types the
      # run's line and the session template's -pa GUEST_PATH (PosixBench.manifest) puts
      # them in its node's code path.
      def added_entries(code, name)
        codec = ABI::Codec.new(ABI::Generator.plan(root: @root).schema)
        starter = entries(code, [File.join(@root, 'bench', "#{STARTER}.erl")], codec, system: true)
        owner = ERLANG[name]
        return starter unless owner

        plan = File.join(code, "#{PLAN}.erl")
        File.write(plan, SystemBench.typed_plan_source(name))
        beams = entries(code, [*owner::MODULES.map { |module_name| File.join(@root, 'bench', "#{module_name}.erl") }, plan], codec,
                        system: false)
        inputs = ErlBench.added_inputs(root: @root, directory: code, inputs: owner.inputs(@root), system: false,
                                       guest_path: GUEST_PATH, sources: owner::INPUT_SOURCES, id: "typed-bench-#{name}")
        added = [starter, beams, inputs]
        ProductionImage::Added.new(entries: added.flat_map(&:entries), inputs: added.flat_map(&:inputs), imports: {})
      end
    end
  end
end

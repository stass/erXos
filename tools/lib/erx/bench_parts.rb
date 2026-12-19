# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'digest'
require 'fileutils'
require 'json'
require_relative 'abi'
require_relative 'bench_corpus'
require_relative 'bench_toybox'
require_relative 'compiler_rt'
require_relative 'dependency_status'
require_relative 'native_root'
require_relative 'native_runtime'
require_relative 'production_image'
require_relative 'release_files'
require_relative 'runtime'

module Erx
  # The posix benchmark's toybox and corpus as an erXos image's parts (docs/design-bench.md,
  # "How erXos runs the program"): what the benchmark's image (PosixBench) and the programs
  # suite's untar cases (Programs) add to the programs suite's test image.
  module BenchParts
    # The bench's toybox in the release's /bin (BenchToybox::ERXOS_PATH), by its name there.
    TOYBOX = File.basename(BenchToybox::ERXOS_PATH)
    # Where the image holds BenchCorpus's tree and archive, as Linux's initramfs does.
    CORPUS = "#{ReleaseFiles::DOMAIN_PREFIX}bench".freeze

    module_function

    # The bench's toybox and corpus as the image's parts, built under directory: toybox
    # (BenchToybox) as the program TOYBOX of the release's /bin, the one place a session's
    # program starts programs from, as toybox builds it and attributed whole under toybox's
    # license (ProductionImage::Archive); and tree, BenchCorpus's by default, and its archive
    # under CORPUS, read-only. Answers the parts (ProductionImage::Added) and the toybox
    # program's path.
    def build(root:, runner:, compiler:, linker:, platform:, fiasco:, directory:, tree: BenchCorpus.tree)
      codec = ABI::Codec.new(ABI::Generator.plan(root: root).schema)
      runtime = NativeRuntime.new(root: root, runner: runner, compiler: compiler, linker: linker, fiasco: fiasco,
                                  platform: platform).build
      program, library = toybox(root: root, runner: runner, compiler: compiler, linker: linker, platform: platform,
                                fiasco: fiasco, libc: runtime.libc, headers: runtime.headers, directory: directory)
      corpus = corpus_entries(root: root, directory: File.join(directory, 'corpus'), codec: codec, tree: tree)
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

    # tree, BenchCorpus's by default, and its archive written under directory, each a file
    # entry under CORPUS with a receipt naming the generator, BenchCorpus::SOURCE, as its source.
    def corpus_entries(root:, directory:, codec:, tree: BenchCorpus.tree)
      FileUtils.rm_rf(directory)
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
  end
end

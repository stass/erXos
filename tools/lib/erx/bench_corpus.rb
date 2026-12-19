# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'digest'
require 'zlib'
require_relative 'error'

module Erx
  # The corpus the posix benchmark's workloads read (docs/design-bench.md, "Whole
  # workloads"): a tree of DIRS directories of FILES files each, made from a fixed seed so
  # every system reads the same bytes, of which some hold KEY (pipeline's grep counts them),
  # and the same tree as a ustar archive (untar's tar extracts it). Each system's image
  # carries both as files of its read-only file service, at the paths erx_peer_bench names
  # (/bench/tree, /bench/tree.tar); the program is told the corpus's shape by flags.
  module BenchCorpus
    SEED = 20_261_204
    # This generator, which an image's receipt for the corpus names as its source.
    SOURCE = 'tools/lib/erx/bench_corpus.rb'
    DIRS = 50
    FILES = 20
    KEY = 'ERXKEY'
    # A file's length: its filler is lowercase text, so KEY appears only where placed.
    SIZES = (64..4095)
    LETTERS = [*'a'..'z', "\n"].freeze
    BLOCK = 512
    # The Erlang tree the compile row builds, its parts, and the start domain's release.
    SOURCE_APP = 'erlang/apps/erx_net'
    SOURCE_GLOBS = %w[src/*.erl include/*.hrl].freeze
    START_RELEASE = 'erx_bench_start'
    # The wire rows' inputs (docs/design-bench.md, "Workloads: real work and the wire"):
    # the stream pattern, the generator's 64 KiB block repeated to STREAM_BYTES, and the
    # 1 KiB HTTP body, each from the seed.
    STREAM_BLOCK_BYTES = 65_536
    STREAM_BYTES = 256 * 1_048_576
    BODY_BYTES = 1024

    # A file of the tree: its path relative to the tree's root, and its bytes.
    Entry = Data.define(:path, :bytes)

    module_function

    # The tree from seed, dirs directories of files files each: every file, directory by
    # directory, named dNN/fNN, a quarter of them holding KEY.
    def tree(seed: SEED, dirs: DIRS, files: FILES)
      random = Random.new(seed)
      (0...dirs).flat_map do |dir|
        (0...files).map do |file|
          text = Array.new(random.rand(SIZES)) { LETTERS[random.rand(LETTERS.size)] }.join
          text[random.rand(text.size - KEY.size), KEY.size] = KEY if random.rand(4).zero?
          Entry.new(path: format('d%02d/f%02d', dir, file), bytes: text.b.freeze)
        end
      end.freeze
    end

    # How many files of entries hold KEY: the count pipeline's wc -l prints.
    def matches(entries) = entries.count { |entry| entry.bytes.include?(KEY) }

    # entries as a ustar archive (POSIX.1-2024, pax, "ustar Interchange Format"): each
    # directory, then its files, owned by 0, dated 0, and two zero blocks at the end.
    def archive(entries)
      directories = entries.map { |entry| File.dirname(entry.path) }.uniq
      members = entries.group_by { |entry| File.dirname(entry.path) }
      blocks = directories.flat_map do |dir|
        [header("#{dir}/", size_field: octal(0, 12), mode: 0o755, type: '5'),
         *members.fetch(dir).flat_map do |entry|
           [header(entry.path, size_field: octal(entry.bytes.bytesize, 12), mode: 0o644, type: '0'), padded(entry.bytes)]
         end]
      end
      (blocks.join + ("\0" * (2 * BLOCK))).b
    end

    # The Erlang workload rows' source archive (docs/design-bench.md, "Workloads: real work
    # and the wire"): src/ and include/ of erx_net, read from the tree under root, in name
    # order, as archive/1 packs them.
    def source_tree(root)
      SOURCE_GLOBS.flat_map { |glob| Dir.glob(glob, base: File.join(root, SOURCE_APP)) }.sort.map do |path|
        Entry.new(path: path, bytes: File.binread(File.join(root, SOURCE_APP, path)).freeze)
      end.freeze
    end

    # The digest list erx_erl_bench checks an extraction against: one Erlang term a member,
    # {Name, Md5Hex}, which file:consult/1 reads.
    def digest_list(entries)
      entries.map { |entry| %({"#{entry.path}",<<"#{Digest::MD5.hexdigest(entry.bytes)}">>}.\n) }.join
    end

    # The start domain's .rel: kernel and stdlib of the tree's OTP and no other
    # application, at the versions its vsn.mk files give, which stock OTP 29.1.2 shares.
    def start_rel(root)
      erts, kernel, stdlib = [%w[erts VSN], %w[lib/kernel KERNEL_VSN], %w[lib/stdlib STDLIB_VSN]].map do |dir, name|
        File.read(File.join(root, 'otp', dir, 'vsn.mk'))[/^#{name} = ([0-9.]+)$/, 1] or
          raise Error, "bench corpus: otp/#{dir}/vsn.mk gives no #{name}"
      end
      %({release, {"#{START_RELEASE}", "1"}, {erts, "#{erts}"}, [{kernel, "#{kernel}"}, {stdlib, "#{stdlib}"}]}.\n)
    end

    # The stream pattern's block, which every write and read of a stream repeats.
    def stream_block(seed: SEED) = Random.new(seed + 1).bytes(STREAM_BLOCK_BYTES).freeze

    # The CRC-32 of the pattern of bytes, whole blocks, as erlang:crc32/2 and Zlib.crc32 take it.
    def stream_crc(block, bytes: STREAM_BYTES)
      raise Error, "bench corpus: #{bytes} is not whole stream blocks" unless (bytes % block.bytesize).zero?

      (bytes / block.bytesize).times.reduce(0) { |crc, _| Zlib.crc32(block, crc) }
    end

    # The HTTP body httpd's module serves from memory.
    def body(seed: SEED) = Random.new(seed + 2).bytes(BODY_BYTES).freeze

    # The program's flags for the corpus's shape (PeerBench.flags), from the tree itself; the
    # key is a bare word, which the program makes a string, so no build system's quoting can
    # change it.
    def flags(seed: SEED)
      ["-DERX_PEER_CORPUS_DIRS=#{DIRS}u", "-DERX_PEER_CORPUS_FILES=#{FILES}u",
       "-DERX_PEER_CORPUS_MATCHES=#{matches(tree(seed: seed))}", "-DERX_PEER_CORPUS_KEY=#{KEY}"].freeze
    end

    # A member's ustar header, owned by 0 and dated 0: size_field is its 12-byte size field,
    # octal (octal(size, 12)) or, as a test of a reader writes it, base-256, and prefix its
    # 155-byte prefix field, where a GNU sparse member keeps its map.
    def header(name, size_field:, mode:, type:, prefix: '')
      raise Error, "bench corpus: #{name} is too long for a ustar name" if name.bytesize > 100

      fields = [name, octal(mode, 8), octal(0, 8), octal(0, 8), size_field, octal(0, 12), ' ' * 8, type,
                '', "ustar\0", '00', 'root', 'root', octal(0, 8), octal(0, 8), prefix]
      block = fields.pack('a100a8a8a8a12a12a8a1a100a6a2a32a32a8a8a155').ljust(BLOCK, "\0")
      sum = block.bytes.sum
      block[148, 8] = format("%06o\0 ", sum)
      block
    end

    def octal(value, width) = format("%0#{width - 1}o\0", value)
    def padded(bytes) = bytes.ljust((bytes.bytesize + BLOCK - 1) / BLOCK * BLOCK, "\0")

    private_class_method :octal, :padded
  end
end

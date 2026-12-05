# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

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
    DIRS = 50
    FILES = 20
    KEY = 'ERXKEY'
    # A file's length: its filler is lowercase text, so KEY appears only where placed.
    SIZES = (64..4095)
    LETTERS = [*'a'..'z', "\n"].freeze
    BLOCK = 512

    # A file of the tree: its path relative to the tree's root, and its bytes.
    Entry = Data.define(:path, :bytes)

    module_function

    # The tree from seed: every file, directory by directory, named dNN/fNN, a quarter of them holding KEY.
    def tree(seed: SEED)
      random = Random.new(seed)
      (0...DIRS).flat_map do |dir|
        (0...FILES).map do |file|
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
        [header("#{dir}/", size: 0, mode: 0o755, type: '5'),
         *members.fetch(dir).flat_map { |entry| [header(entry.path, size: entry.bytes.bytesize, mode: 0o644, type: '0'), padded(entry.bytes)] }]
      end
      (blocks.join + ("\0" * (2 * BLOCK))).b
    end

    # The program's flags for the corpus's shape (PeerBench.flags), from the tree itself; the
    # key is a bare word, which the program makes a string, so no build system's quoting can
    # change it.
    def flags(seed: SEED)
      ["-DERX_PEER_CORPUS_DIRS=#{DIRS}u", "-DERX_PEER_CORPUS_FILES=#{FILES}u",
       "-DERX_PEER_CORPUS_MATCHES=#{matches(tree(seed: seed))}", "-DERX_PEER_CORPUS_KEY=#{KEY}"].freeze
    end

    def header(name, size:, mode:, type:)
      raise Error, "bench corpus: #{name} is too long for a ustar name" if name.bytesize > 100

      fields = [name, octal(mode, 8), octal(0, 8), octal(0, 8), octal(size, 12), octal(0, 12), ' ' * 8, type,
                '', "ustar\0", '00', 'root', 'root', octal(0, 8), octal(0, 8), '']
      block = fields.pack('a100a8a8a8a12a12a8a1a100a6a2a32a32a8a8a155').ljust(BLOCK, "\0")
      sum = block.bytes.sum
      block[148, 8] = format("%06o\0 ", sum)
      block
    end

    def octal(value, width) = format("%0#{width - 1}o\0", value)
    def padded(bytes) = bytes.ljust((bytes.bytesize + BLOCK - 1) / BLOCK * BLOCK, "\0")

    private_class_method :header, :octal, :padded
  end
end

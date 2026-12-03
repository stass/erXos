#!/usr/bin/env ruby
# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true
# erx-gate: fuzz timed

require 'optparse'
require 'stringio'
require 'tmpdir'
require_relative '../lib/erx/debug'
require_relative '../lib/erx/memory_image'
require_relative 'debug_record'

# The memory image reader and tools/erx debug over memory images
# (docs/design-debugger.md, "Targets"). Half the inputs are ELF cores built
# from random segments, some of them overlapping or past the file's end, and
# random register notes; half are byte mutations of the seeds. For each:
# opening raises nothing but MemoryImage::Refused; an image opened from
# random segments is refused exactly when two segments overlap or one lies
# past the file's end; every read of an accepted image gives exactly the
# bytes asked or "not here", and for a built image the bytes of the one
# segment that holds them; and every line the tool prints is escaped text.
module Erx
  module MemoryImageFuzz
    CODEC = ABI::Generated::CODEC
    COMMANDS = ['regs', 'regs 1', 'regs 63', 'cpus', 'report', 'x 0', 'help'].freeze
    EHDR_SIZE = CODEC.layout_size('erx_elf64_ehdr')
    PHDR_SIZE = CODEC.layout_size('erx_elf64_phdr')
    NHDR_SIZE = CODEC.layout_size('erx_elf64_nhdr')
    REGISTERS = %w[gpr sp pc state].freeze
    # A segment of a built image: its physical address, its bytes in the file,
    # and how much more memsz claims; past_end makes its file extent run past
    # the file's end by that many bytes when it is the file's last.
    Segment = Data.define(:physical, :bytes, :extra, :past_end) do
      def initialize(physical:, bytes:, extra: 0, past_end: 0) = super
    end

    module_function

    # One CPU's erx_regs: x0 to x30 from base, then sp, pc and state.
    def registers(base)
      { 'gpr' => Array.new(31) { |index| base + index }, 'sp' => base + 0x100, 'pc' => base + 0x200, 'state' => 0x3c5 }
    end

    # A note of name, type and desc, each part padded to four bytes.
    def note(name, type, desc)
      name0 = "#{name}\0".b
      CODEC.encode_layout('erx_elf64_nhdr', { 'n_namesz' => name0.bytesize, 'n_descsz' => desc.bytesize, 'n_type' => type }) +
        pad4(name0) + pad4(desc.b)
    end

    def pad4(bytes) = bytes + ("\0" * (-bytes.bytesize % 4))

    # A CPU's register note as QEMU's dump writes it.
    def register_note(regs)
      note('CORE', CODEC.constant('elf_nt_prstatus'), CODEC.encode_layout('erx_elf64_prstatus', { 'pr_reg' => regs }))
    end

    # An ELF core of segments (Segment values) and one PT_NOTE holding notes
    # (each note's bytes), the register notes of cpus first. header merges
    # into the ELF header's values, so a sample can be wrong in one field.
    def core(segments:, cpus: [], notes: [], header: {})
      note_bytes = (cpus.map { |regs| register_note(regs) } + notes).join.b
      data_at = EHDR_SIZE + (PHDR_SIZE * (segments.size + 1))
      offsets = segments.each_with_object([data_at + note_bytes.bytesize]) { |segment, list| list << (list.last + segment.bytes.bytesize) }
      phdrs = [phdr(type: 'elf_pt_note', offset: data_at, physical: 0, size: note_bytes.bytesize)] +
              segments.zip(offsets).map do |segment, offset|
                phdr(type: 'elf_pt_load', offset: offset, physical: segment.physical, size: segment.bytes.bytesize + segment.past_end,
                     memsz: segment.bytes.bytesize + segment.past_end + segment.extra)
              end
      (ehdr(segments.size + 1, header) + phdrs.join + note_bytes + segments.map(&:bytes).join).b
    end

    def ehdr(phnum, header)
      ident = CODEC.fixed_bytes('elf_magic').b + [CODEC.constant('elf_class64'), CODEC.constant('elf_data_lsb'),
               CODEC.constant('elf_version_current'), *Array.new(9, 0)].pack('C*')
      CODEC.encode_layout('erx_elf64_ehdr', { 'e_ident' => ident, 'e_type' => CODEC.constant('elf_et_core'),
                                              'e_machine' => CODEC.constant('arch_elf_machine'),
                                              'e_version' => CODEC.constant('elf_version_current'), 'e_entry' => 0,
                                              'e_phoff' => EHDR_SIZE, 'e_shoff' => 0, 'e_flags' => 0, 'e_ehsize' => EHDR_SIZE,
                                              'e_phentsize' => PHDR_SIZE, 'e_phnum' => phnum, 'e_shentsize' => 0,
                                              'e_shnum' => 0, 'e_shstrndx' => 0 }.merge(header))
    end

    def phdr(type:, offset:, physical:, size:, memsz: size)
      CODEC.encode_layout('erx_elf64_phdr', { 'p_type' => CODEC.constant(type), 'p_flags' => 0, 'p_offset' => offset,
                                              'p_vaddr' => 0, 'p_paddr' => physical, 'p_filesz' => size,
                                              'p_memsz' => memsz, 'p_align' => 0 })
    end

    # Each seed's bytes and the segments it was built from.
    def seeds
      touching = [Segment.new(physical: 0x4000_0000, bytes: 'a'.b * 64), Segment.new(physical: 0x4000_0040, bytes: 'b'.b * 32)]
      hostile = [Segment.new(physical: 0, bytes: "\e[31m\u202e".b, extra: 8)]
      [[core(segments: touching, cpus: [registers(0x1000), registers(0x2000)]), touching],
       [core(segments: hostile, cpus: [registers(0)], notes: [note('QEMU', 1, 'x' * 7)]), hostile]]
    end

    # A random image: its bytes, and its segments when it was built from them.
    def sample(random)
      return [mutate(seeds.sample(random: random).first, random), nil] if random.rand(2).zero?

      segments = Array.new(random.rand(0..5)) { random_segment(random) }
      # Only the last segment in the file can run past its end.
      segments[-1] = segments.last.with(past_end: random.rand(1..8)) if !segments.empty? && random.rand(8).zero?
      cpus = Array.new(random.rand(0..3)) { registers(random.rand(2**48)) }
      [core(segments: segments, cpus: cpus), segments]
    end

    def random_segment(random)
      Segment.new(physical: [random.rand(0x200), random.rand(2**64 - 0x100), 2**64 - random.rand(1..0x40)].sample(random: random),
                  bytes: random.bytes(random.rand(0..0x40)), extra: random.rand(3).zero? ? random.rand(0x20) : 0)
    end

    def mutate(bytes, random)
      result = bytes.b.dup
      random.rand(1..4).times do
        next if result.empty?

        case random.rand(3)
        when 0 then result.setbyte(random.rand(result.bytesize), random.rand(256))
        when 1 then result = result.byteslice(0, random.rand(result.bytesize))
        else result[random.rand(result.bytesize), 8] = [random.rand(2**64)].pack('Q<')
        end
      end
      result
    end

    # Whether a built image's segments are what the reader must refuse: two
    # that share a byte, one past the file's end, or one past the top of the
    # physical address space.
    def refusable?(segments)
      return true if segments.any? { |segment| segment.past_end.positive? || segment.physical + segment.bytes.bytesize > 2**64 }

      spans = segments.reject { |segment| segment.bytes.empty? }.sort_by(&:physical)
      spans.each_cons(2).any? { |low, high| low.physical + low.bytes.bytesize > high.physical }
    end

    # Opens bytes as an image and holds the reader to its promises; raises on a broken one.
    def check_reader(bytes, segments)
      image = MemoryImage.open(MemoryImage::Bytes.new(bytes))
      raise "accepted an image whose segments overlap or run past its end: #{segments.inspect}" if segments && refusable?(segments)

      probes(segments).each do |address, length|
        found = image.read(address, length)
        raise "read 0x#{address.to_s(16)},#{length} gave #{found.bytesize} bytes" unless found.nil? || found.bytesize == length
        next if segments.nil?

        expected = model_read(segments, address, length)
        raise "read 0x#{address.to_s(16)},#{length} gave #{found.inspect}, not #{expected.inspect}" unless found == expected
      end
    rescue MemoryImage::Refused
      raise "refused an image the reader must accept: #{segments.inspect}" if segments && !refusable?(segments)
    end

    # Addresses to read: each segment's whole range and its edges, and a few others.
    def probes(segments)
      edges = (segments || []).flat_map do |segment|
        stop = segment.physical + segment.bytes.bytesize
        [[segment.physical, segment.bytes.bytesize], [stop - 1, 2], [segment.physical - 1, 1], [stop, 1]]
      end
      (edges + [[0, 8], [0x4000_0000, 0x60], [2**64 - 4, 4]]).select { |address, _| address.between?(0, 2**64 - 1) }
    end

    # The bytes the built segments hold at address, or nil when any is not in one.
    def model_read(segments, address, length)
      (address...(address + length)).map do |at|
        holder = segments.find { |segment| at >= segment.physical && at < segment.physical + segment.bytes.bytesize }
        return nil if holder.nil?

        holder.bytes.getbyte(at - holder.physical)
      end.pack('C*')
    end

    # Runs every command over bytes as a target; raises when a line is not escaped.
    def check_tool(bytes)
      Dir.mktmpdir('memory-image-fuzz') do |directory|
        path = File.join(directory, 'image')
        File.binwrite(path, bytes)
        COMMANDS.each do |command|
          out = StringIO.new
          err = StringIO.new
          Debug.run(['-n', path, *command.split], out: out, err: err, root: directory)
          [out.string, err.string].each do |text|
            raise "#{command}: unescaped output #{text.inspect}" if DebugRecordFuzz.unsafe?(text.b.force_encoding(Encoding::UTF_8).delete("\n"))
          end
        end
      end
    end

    def exercise(bytes, segments)
      check_reader(bytes, segments)
      check_tool(bytes)
    end

    def run(seconds:, seed:)
      random = Random.new(seed)
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + seconds
      count = 0
      while Process.clock_gettime(Process::CLOCK_MONOTONIC) < deadline
        exercise(*sample(random))
        count += 1
      end
      count
    end
  end
end

if $PROGRAM_NAME == __FILE__
  options = { seconds: 3, seed: 1 }
  OptionParser.new do |arguments|
    arguments.on('--seconds N', Integer) { |value| options[:seconds] = value }
    arguments.on('--seed N', Integer) { |value| options[:seed] = value }
  end.parse!(ARGV)
  raise OptionParser::InvalidArgument, 'budget of 1..60 seconds' unless options[:seconds].between?(1, 60)

  puts "memory images: #{Erx::MemoryImageFuzz.run(**options)} inputs"
end

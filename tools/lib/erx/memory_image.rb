# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require_relative 'generated_abi'
require_relative 'error'

module Erx
  # A memory image (docs/design-debugger.md, "Targets"): an ELF core of a
  # machine's physical memory, the form QEMU's dump-guest-memory writes with
  # paging false. Its loadable segments are physical memory at their physical
  # addresses, and its register notes give each CPU's registers, one note a
  # CPU in the file's order.
  #
  # Every byte of an image is untrusted. open checks the header, every program
  # header and every note once, and refuses at the first fault with Refused,
  # naming it; what it accepts holds by construction afterwards: segments lie
  # inside the file, none shares a physical byte with another, and each
  # register note is whole. A byte no segment holds in the file is "not
  # here", never a zero: a segment whose memsz claims more than its file
  # holds keeps the rest out of the image. The file is read by position,
  # never loaded whole; only the program headers and the notes are held.
  module MemoryImage
    # An image refused, with the reason named.
    class Refused < Error; end

    CODEC = ABI::Generated::CODEC
    EHDR_SIZE = CODEC.layout_size('erx_elf64_ehdr')
    PHDR_SIZE = CODEC.layout_size('erx_elf64_phdr')
    NHDR_SIZE = CODEC.layout_size('erx_elf64_nhdr')
    PRSTATUS_SIZE = CODEC.layout_size('erx_elf64_prstatus')
    ELF_MAGIC = CODEC.fixed_bytes('elf_magic').b
    PT_LOAD = CODEC.constant('elf_pt_load')
    PT_NOTE = CODEC.constant('elf_pt_note')
    CPU_LIMIT = CODEC.constant('cpu_limit')
    # The note name of a CPU's register note, with its terminating zero.
    CORE_NAME = "CORE\0".b
    # The most program headers and note bytes an image may have: QEMU writes
    # one PT_LOAD a RAM region and one PT_NOTE of a few notes a CPU.
    PHDRS_MAX = 1024
    NOTE_BYTES_MAX = 1024 * 1024
    ADDRESS_SPACE = 2**64

    # Bytes held in memory as an image's source: a fuzz input or a test's image.
    Bytes = Data.define(:bytes) do
      def size = bytes.bytesize
      def pread(length, offset) = bytes.byteslice(offset, length) || ''.b
    end

    # A loadable segment: the physical address of its first byte, where its
    # bytes start in the file, and how many the file holds.
    Segment = Data.define(:physical, :offset, :size) do
      def stop = physical + size
    end

    # An opened image: its segments sorted by physical address and disjoint,
    # and its CPUs' registers (erx_regs values) in the order of their notes.
    class Image
      attr_reader :cpus

      def initialize(source:, segments:, cpus:)
        @source = source
        @segments = segments
        @cpus = cpus
      end

      # The length bytes of physical memory from address, or nil when any of
      # them is not here. A read may cross from one segment into the next only
      # where the two touch.
      def read(address, length)
        raise ArgumentError, 'a read of a negative length' if length.negative?

        index = @segments.bsearch_index { |segment| segment.stop > address }
        parts = []
        at = address
        while at < address + length
          segment = index && @segments[index]
          return nil if segment.nil? || segment.physical > at

          count = [segment.stop, address + length].min - at
          parts << MemoryImage.read_whole(@source, segment.offset + (at - segment.physical), count)
          at += count
          index += 1
        end
        parts.join.b
      end

      # Each address that is a multiple of page_size and starts a page the
      # image holds whole, in order; a page may span segments that touch.
      def pages(page_size)
        return enum_for(:pages, page_size) unless block_given?

        @segments.slice_when { |before, after| before.stop != after.physical }.each do |run|
          first = -(-run.first.physical / page_size) * page_size
          first.step(run.last.stop - page_size, page_size) { |address| yield address }
        end
      end
    end

    module_function

    # The Image source holds, a File or Bytes (anything with size and
    # pread(length, offset)); raises Refused naming the first fault.
    def open(source)
      size = source.size
      raise Refused, "shorter than an ELF header: #{size} bytes" if size < EHDR_SIZE

      header = CODEC.decode_layout('erx_elf64_ehdr', read_whole(source, 0, EHDR_SIZE))
      check_header(header)
      phdrs = program_headers(source, header, size)
      notes = phdrs.select { |phdr| phdr.fetch('p_type') == PT_NOTE }
      Image.new(source: source, segments: segments(phdrs.select { |phdr| phdr.fetch('p_type') == PT_LOAD }, size),
                cpus: cpus(source, notes, size))
    end

    # The length bytes of source at offset; refuses fewer, which only a file
    # that shrank after its headers were checked gives.
    def read_whole(source, offset, length)
      bytes = begin
        source.pread(length, offset)
      rescue EOFError
        ''.b
      end
      raise Refused, "the image ends before byte #{offset + length}: it changed while read" unless bytes.bytesize == length

      bytes
    end

    def check_header(header)
      ident = header.fetch('e_ident')
      raise Refused, 'not an ELF file' unless ident.byteslice(0, 4) == ELF_MAGIC

      expect(ident.getbyte(CODEC.constant('elf_ei_class')), CODEC.constant('elf_class64'), 'class')
      expect(ident.getbyte(CODEC.constant('elf_ei_data')), CODEC.constant('elf_data_lsb'), 'byte order')
      expect(header.fetch('e_version'), CODEC.constant('elf_version_current'), 'ELF version')
      raise Refused, "not a core file: type #{header.fetch('e_type')}" unless header.fetch('e_type') == CODEC.constant('elf_et_core')

      expect(header.fetch('e_machine'), CODEC.constant('arch_elf_machine'), 'machine')
      expect(header.fetch('e_phentsize'), PHDR_SIZE, 'program header size')
      phnum = header.fetch('e_phnum')
      raise Refused, "#{phnum} program headers, more than #{PHDRS_MAX}" if phnum > PHDRS_MAX
    end

    # Refuses value unless it is expected, naming what.
    def expect(value, expected, what)
      raise Refused, "#{what} #{value}, not #{expected}" unless value == expected
    end

    def program_headers(source, header, size)
      offset = header.fetch('e_phoff')
      count = header.fetch('e_phnum')
      raise Refused, 'the program headers lie past the end of the file' if offset + (count * PHDR_SIZE) > size

      table = read_whole(source, offset, count * PHDR_SIZE)
      Array.new(count) { |index| CODEC.decode_layout('erx_elf64_phdr', table, offset: index * PHDR_SIZE) }
    end

    # The loadable segments that hold bytes, sorted by physical address; refuses
    # one that holds more in the file than it claims as memory, one past the
    # file's end or the address space's, and two that overlap.
    def segments(loads, size)
      loads.each do |phdr|
        next unless phdr.fetch('p_filesz') > phdr.fetch('p_memsz')

        raise Refused, format('the segment at physical 0x%x holds more bytes in the file than in memory', phdr.fetch('p_paddr'))
      end
      list = loads.map { |phdr| Segment.new(physical: phdr.fetch('p_paddr'), offset: phdr.fetch('p_offset'), size: phdr.fetch('p_filesz')) }
                  .reject { |segment| segment.size.zero? }.sort_by(&:physical)
      list.each do |segment|
        where = format('segment at physical 0x%x', segment.physical)
        raise Refused, "the #{where} lies past the end of the file" if segment.offset + segment.size > size
        raise Refused, "the #{where} runs past the physical address space" if segment.stop > ADDRESS_SPACE
      end
      list.each_cons(2) do |low, high|
        raise Refused, format('segments at physical 0x%x and 0x%x overlap', low.physical, high.physical) if low.stop > high.physical
      end
      list
    end

    # The registers of each CPU's register note, in the notes' order; other notes are skipped.
    def cpus(source, notes, size)
      total = notes.sum { |phdr| phdr.fetch('p_filesz') }
      raise Refused, "#{total} bytes of notes, more than #{NOTE_BYTES_MAX}" if total > NOTE_BYTES_MAX

      found = notes.flat_map do |phdr|
        offset = phdr.fetch('p_offset')
        raise Refused, 'a note segment lies past the end of the file' if offset + phdr.fetch('p_filesz') > size

        register_notes(read_whole(source, offset, phdr.fetch('p_filesz')))
      end
      raise Refused, "#{found.size} register notes: more than #{CPU_LIMIT} CPUs" if found.size > CPU_LIMIT

      found
    end

    # The registers of the register notes in one note segment's bytes, read
    # through a cursor: a header, then its name and its description, each
    # padded to four bytes.
    def register_notes(bytes)
      cursor = 0
      found = []
      while cursor < bytes.bytesize
        at = cursor
        raise Refused, "a note at #{at} runs past the end of its segment" if at + NHDR_SIZE > bytes.bytesize

        header = CODEC.decode_layout('erx_elf64_nhdr', bytes, offset: at)
        desc_at = at + NHDR_SIZE + align4(header.fetch('n_namesz'))
        cursor = desc_at + align4(header.fetch('n_descsz'))
        raise Refused, "a note at #{at} runs past the end of its segment" if cursor > bytes.bytesize
        next unless bytes.byteslice(at + NHDR_SIZE, header.fetch('n_namesz')) == CORE_NAME &&
                    header.fetch('n_type') == CODEC.constant('elf_nt_prstatus')

        length = header.fetch('n_descsz')
        raise Refused, "a register note of #{length} bytes, not #{PRSTATUS_SIZE}" unless length == PRSTATUS_SIZE

        found << CODEC.decode_layout('erx_elf64_prstatus', bytes, offset: desc_at).fetch('pr_reg')
      end
      found
    end

    def align4(value) = (value + 3) & ~3

    private_class_method :check_header, :expect, :program_headers, :segments, :cpus, :register_notes, :align4
  end
end

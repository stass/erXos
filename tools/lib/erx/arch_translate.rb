# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require_relative 'abi'
require_relative 'generated_abi'

module Erx
  # The architecture layer of tools/erx debug's memory reads
  # (docs/design-debugger.md, "Translation"; docs/design-arch-aarch64.md,
  # "Stopping every CPU"): the translation-table walk of AArch64's stage 1,
  # a pure function of a root, the anchor's translation word (TCR_EL1) and a
  # virtual address, which reads each descriptor through the checked read
  # and is bounded by the tables' depth; and the checked read itself, which
  # reads a physical range only when one range of the anchor's readable-RAM
  # map holds it whole. Every read of a target's memory goes through
  # CheckedRead, the walk's descriptors and the bytes it ends at alike, so
  # nothing outside readable RAM is ever read. The two public reads take
  # the map and the target's raw reader and build the checked read
  # themselves, so no caller can hand the walk an unchecked one.
  #
  # Two answers come back. A line that cannot be read raises Unread with
  # its why, `not mapped` (the tables give no translation) or `not memory`
  # (the address is outside the map), which x prints as the line's answer;
  # or `not here`, where the map allows the range and the target does not
  # hold it. A translation word or root the walk cannot use raises Refused,
  # which refuses the command before anything is read.
  #
  # The fields come from Arm's TCR_EL1 and TTBR0_EL1 records
  # (build/third_party/arm-registers/Registers.json) and the descriptor
  # kinds and encodings from FreeBSD's sys/arm64/include/pte.h and
  # armreg.h at release/15.1.0 (SHA-256 963ca32e... and the armreg.h of
  # ~/erxos-ref/sources/freebsd-15.1.0-arm64-pte/SHA256SUMS). The walk reads
  # the 48-bit output form, the one erXos's kernels configure; a word that
  # names the 52-bit forms (DS, or an output size past 48 bits) is refused.
  module ArchTranslate
    NOT_MAPPED, NOT_MEMORY = ABI::DebugUnits::NOT_READ
    NOT_HERE = 'not here'

    class Refused < Error; end

    # A line that cannot be read: its message is why.
    class Unread < Error; end

    # The one read of a target's memory: length bytes at a physical address,
    # only when one range of ram (DebugAnchor::RamRange values) holds them
    # all, and only from memory, which answers read(address, length) with
    # the bytes or nil.
    CheckedRead = Data.define(:ram, :memory) do
      def read(physical, length)
        raise Unread, NOT_MEMORY unless ram.any? { |range| physical >= range.base && physical + length <= range.stop }

        memory.read(physical, length) || raise(Unread, NOT_HERE)
      end
    end
    private_constant :CheckedRead

    # The two halves of the address space: the kernel's, under TTBR1_EL1 and
    # TCR_EL1's T1SZ, TG1 and EPD1, whose addresses have their top bits set;
    # and a space's, under TTBR0_EL1 and T0SZ, TG0 and EPD0, whose top bits
    # are clear. granules maps each TGn encoding to its page shift; the
    # other encodings are reserved.
    Half = Data.define(:size_at, :granule_at, :disabled_at, :granules, :top)
    HALVES = {
      kernel: Half.new(size_at: 16, granule_at: 30, disabled_at: 23, granules: { 1 => 14, 2 => 12, 3 => 16 }.freeze, top: :ones),
      space: Half.new(size_at: 0, granule_at: 14, disabled_at: 7, granules: { 0 => 12, 1 => 16, 2 => 14 }.freeze, top: :zeros)
    }.freeze
    # The smallest page any granule gives: a range inside one such page lies
    # in one page of every half, so a reader that cuts its reads at its
    # multiples knows which page a read that fails was of, whatever the
    # translation word says.
    PAGE_MIN = 1 << HALVES.values.flat_map { |half| half.granules.values }.min
    # TnSZ's range: 16 gives 48-bit addresses, 39 the smallest the walk
    # takes without the small-table extension.
    SIZE_FIELDS = (16..39)
    # TCR_EL1.IPS's encodings of the output size the walk reads.
    OUTPUT_BITS = { 0 => 32, 1 => 36, 2 => 40, 3 => 42, 4 => 44, 5 => 48 }.freeze
    OUTPUT_AT = 32
    DS_BIT = 59
    # TTBRn_EL1.BADDR: the root without its ASID and CnP.
    ROOT_MASK = 0x0000_ffff_ffff_fffe
    # The output address a descriptor holds: bits 47 down to the granule's.
    ADDRESS_BITS = 48
    # The levels a block descriptor may sit at, by granule, in the 48-bit
    # form; anywhere else its encoding is a fault.
    BLOCK_LEVELS = { 12 => [1, 2], 14 => [2], 16 => [2] }.freeze
    LAST_LEVEL = 3
    DESCRIPTOR = 8

    # Where an address translates to: its physical address, and the bytes
    # from it to the end of the page or block that holds it.
    Mapped = Data.define(:address, :left)
    private_constant :Mapped

    # How a half's addresses are translated: input bits, granule's page
    # shift, the output size, and whether the half's walks are disabled.
    Form = Data.define(:half, :size, :granule, :output, :disabled) do
      # The bits each level resolves, and the level the walk starts at.
      def stride = granule - 3
      def start = LAST_LEVEL + 1 - (size - granule).ceildiv(stride)
      # The lowest bit of the address a level's index takes.
      def shift(level) = granule + (stride * (LAST_LEVEL - level))

      # Whether address lies in the half: its bits above size all set, or all clear.
      def covers?(address)
        top = address >> size
        half.top == :ones ? top == (1 << (64 - size)) - 1 : top.zero?
      end
    end

    module_function

    # length bytes at address of the half (:kernel or :space) whose tables
    # start at root, under the translation word, from memory through the
    # map ram: for each page or block the range crosses, the walk to it and
    # the checked read of the part that lies in it. The first part that
    # cannot be read raises.
    def read(ram:, memory:, root:, translation:, half:, address:, length:)
      checked = CheckedRead.new(ram: ram, memory: memory)
      bytes = ''.b
      while bytes.bytesize < length
        at = address + bytes.bytesize
        mapped = physical(checked, root: root, translation: translation, half: half, address: at)
        bytes << checked.read(mapped.address, [mapped.left, length - bytes.bytesize].min)
      end
      bytes
    end

    # length bytes at a physical address, from memory through the map ram.
    def read_physical(ram:, memory:, address:, length:) = CheckedRead.new(ram: ram, memory: memory).read(address, length)

    # Where address translates to: the physical address and how many bytes
    # of the page or block the walk ends at lie from it on. Each descriptor
    # is read through checked; at most one read a level, four levels at most.
    def physical(checked, root:, translation:, half:, address:)
      form = form(translation, half)
      raise Unread, NOT_MAPPED if form.disabled || !form.covers?(address)

      table = root & ROOT_MASK & ~(DESCRIPTOR - 1)
      (form.start..LAST_LEVEL).each do |level|
        shift = form.shift(level)
        # A level takes stride bits of the address, the first only those left below size.
        index = (address >> shift) & ((1 << [form.stride, form.size - shift].min) - 1)
        entry = checked.read(table + (index * DESCRIPTOR), DESCRIPTOR).unpack1('Q<')
        case kind(entry, level, form.granule)
        when :table then table = output(entry, form.granule, form)
        when :block, :page
          inside = address & ((1 << shift) - 1)
          return Mapped.new(address: output(entry, shift, form) | inside, left: (1 << shift) - inside)
        else raise Unread, NOT_MAPPED
        end
      end
    end

    # The kind of a descriptor at level: invalid, table, block or page, or
    # reserved, an encoding that is a fault where it sits.
    def kind(entry, level, granule)
      return :invalid if entry.nobits?(1)

      table_bits = entry.anybits?(2)
      if level == LAST_LEVEL
        table_bits ? :page : :reserved
      elsif table_bits
        :table
      else
        BLOCK_LEVELS.fetch(granule).include?(level) ? :block : :reserved
      end
    end

    # The output address of a descriptor from bit low up, checked against
    # the output size: an address past it is a fault, not a translation.
    def output(entry, low, form)
      address = entry & ((1 << ADDRESS_BITS) - 1) & ~((1 << low) - 1)
      raise Unread, NOT_MAPPED if address >> form.output != 0

      address
    end

    # The Form of half under the translation word, or a refusal naming what
    # the walk cannot use.
    def form(translation, half)
      fields = HALVES.fetch(half)
      raise Refused, format('the translation word 0x%016x names the 52-bit form, which this walk does not read', translation) \
        if translation[DS_BIT] == 1

      output = OUTPUT_BITS.fetch((translation >> OUTPUT_AT) & 7) do |code|
        raise Refused, format('the translation word 0x%016x names output size %d, which this walk does not read', translation, code)
      end
      granule = fields.granules.fetch((translation >> fields.granule_at) & 3) do
        raise Refused, format('the translation word 0x%016x names no granule for the %s half', translation, half)
      end
      size = 64 - ((translation >> fields.size_at) & 0x3f)
      raise Refused, format('the translation word 0x%016x gives the %s half %d-bit addresses, outside %d..%d', translation, half,
                            size, 64 - SIZE_FIELDS.last, 64 - SIZE_FIELDS.first) unless SIZE_FIELDS.cover?(64 - size)

      Form.new(half: fields, size: size, granule: granule, output: output, disabled: translation[fields.disabled_at] == 1)
    end
    private_class_method :physical, :kind, :output, :form
  end
end

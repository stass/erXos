# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require_relative 'crash_frame'
require_relative 'error'
require_relative 'memory_image'

module Erx
  # The debug anchor of a machine's memory (docs/design-debugger.md, "The
  # anchor", "Finding the anchor", "Stop slots"): the one page from which the
  # host's debugger finds the stop slots, the crash buffer and the build.
  #
  # Every byte of a target is untrusted. read checks one page whole before
  # anything trusts it: its magic, its version, its CRC-32C (a crc of zero is
  # a page the kernel has not sealed, refused), its stop word and the shape of
  # its readable-RAM map. search takes the one page of a memory that passes
  # read and names a build with a debug bundle; it refuses none, and several
  # that bear the magic and name such a build even when read would refuse
  # one, since a domain can forge an anchor in its own memory but cannot
  # remove the kernel's. cpus and record read what an
  # anchor names. Each raises Refused at the first fault, naming it; memory
  # is anything with read(address, length) that gives exactly length bytes
  # or nil for "not here" (MemoryImage::Image).
  module DebugAnchor
    # An anchor, or what it names, refused with the reason named.
    class Refused < Error; end

    CODEC = ABI::Generated::CODEC
    PAGE = CODEC.constant('page_size')
    MAGIC = CODEC.fixed_bytes('debug_anchor_magic').b
    VERSION = CODEC.constant('debug_anchor_version')
    RANGES_MAX = CODEC.constant('debug_ram_ranges')
    CPU_LIMIT = CODEC.constant('cpu_limit')
    CRC_AT = CrashFrame.offset('erx_debug_anchor', 'crc')
    STOP_AT = CrashFrame.offset('erx_debug_anchor', 'stop')
    SLOT_SIZE = CODEC.layout_size('erx_machine_stop_slot')
    STATES = CrashFrame::STATES
    BUILD_AT = CrashFrame.offset('erx_debug_anchor', 'build_id')
    BUILD_SIZE = CODEC.constant('build_id_size')
    # The most addresses one refusal names; it counts the rest.
    NAMED_MAX = 16

    # One range of the readable-RAM map: whole pages from base.
    RamRange = Data.define(:base, :length) do
      def stop = base + length
    end

    # A checked anchor: the physical address of its page and its fields, the
    # build identifier as 16 hexadecimal digits and ram as RamRange values;
    # walkers is the physical address of the kernel's walker words, zero when
    # the kernel keeps none.
    Anchor = Data.define(:address, :build_id, :image_virtual, :image_physical, :kernel_root, :root_task_root,
                         :translation, :slots, :record, :walkers, :stop, :ram) do
      # Whether the machine stopped itself: its stop word names a leader.
      def stopped? = stop.positive?
      def leader = stop - 1
    end

    # One CPU's stop slot as its CPU published it: its number, its state (a
    # stop_cpu_state value), the auxiliary word and, for a state with
    # registers, the kernel address of the thread it was running, its
    # erx_regs values and the translation root of the space it was in, the
    # register word as the CPU read it; nil for a state without, which no
    # CPU publishes for itself.
    Slot = Data.define(:cpu, :state, :aux, :thread, :regs, :root)

    module_function

    # The Anchor page (PAGE bytes of physical memory at address) holds.
    def read(page, address:)
      refuse(address, 'does not hold the anchor magic') unless page.byteslice(0, MAGIC.bytesize) == MAGIC
      fields = CODEC.decode_layout('erx_debug_anchor', page)
      refuse(address, "is of version #{fields.fetch('version')}, not #{VERSION}") unless fields.fetch('version') == VERSION
      refuse(address, 'has a crc of zero: the kernel has not sealed it') if fields.fetch('crc').zero?
      refuse(address, format('has a crc of 0x%08x, not 0x%08x', fields.fetch('crc'), crc(page))) unless fields.fetch('crc') == crc(page)
      refuse(address, "has a stop word of #{fields.fetch('stop')}, past cpu_limit #{CPU_LIMIT}") if fields.fetch('stop') > CPU_LIMIT

      Anchor.new(address: address, build_id: fields.fetch('build_id').unpack1('H*'), ram: ram(fields.fetch('ram'), address),
                 **fields.slice('image_virtual', 'image_physical', 'kernel_root', 'root_task_root', 'translation', 'slots', 'record',
                                'walkers', 'stop').transform_keys(&:to_sym))
    end

    # CRC-32C of page with its crc and stop words read as zero.
    def crc(page)
      sealed = page.b.dup
      sealed[CRC_AT, 4] = "\0" * 4
      sealed[STOP_AT, 4] = "\0" * 4
      CrashFrame.crc32c(sealed)
    end

    # The one Anchor of memory, looked for at every page of addresses (a
    # page-aligned address each, of a page memory holds whole). A page that
    # bears the magic and names a build bundle? accepts is a candidate,
    # whether or not it would pass read, so a forgery beside a kernel anchor
    # that read refuses still makes two; only a lone candidate is read.
    def search(memory, addresses:, bundle:)
      known = Hash.new { |cache, build| cache[build] = bundle.call(build) }
      candidates = []
      others = 0
      first_other = nil
      addresses.each do |address|
        head = memory.read(address, BUILD_AT + BUILD_SIZE)
        next unless head&.start_with?(MAGIC)

        build = head.byteslice(BUILD_AT, BUILD_SIZE).unpack1('H*')
        next candidates << address if known[build]

        others += 1
        first_other ||= "#{address_of(address)} names build #{build}"
      end
      if candidates.size > 1
        raise Refused, "#{candidates.size} pages bear the anchor magic and name a build with a debug bundle, and a domain can " \
                       "forge one: #{named(candidates.map { |address| address_of(address) })}"
      end
      if candidates.empty?
        raise Refused, 'no page holds the anchor magic' if others.zero?

        raise Refused, "no page that bears the anchor magic names a build with a debug bundle: #{others}, the first #{first_other}"
      end
      read(memory.read(candidates.first, PAGE), address: candidates.first)
    end

    # The Slot of every CPU whose stop slot is published, in CPU order, read
    # from the array of cpu_limit slots the anchor names.
    def cpus(memory, anchor)
      bytes = memory.read(anchor.slots, SLOT_SIZE * CPU_LIMIT)
      raise Refused, "the stop slots at #{address_of(anchor.slots)} are not in the image" if bytes.nil?

      (0...CPU_LIMIT).filter_map do |cpu|
        slot = CODEC.decode_layout('erx_machine_stop_slot', bytes.byteslice(cpu * SLOT_SIZE, SLOT_SIZE))
        state = slot.fetch('state')
        next if state.zero?
        raise Refused, "the stop slot of cpu #{cpu} holds state #{state}, which is no stop state" unless STATES.key?(state)

        Slot.new(cpu: cpu, state: state, aux: slot.fetch('aux'), **published(state, slot))
      end
    end

    def published(state, slot)
      return { thread: nil, regs: nil, root: nil } unless CrashFrame::WITH_REGISTERS.include?(state)

      regs = slot.fetch('regs')
      { thread: slot.fetch('thread'), regs: regs.fetch('regs'), root: regs.fetch('space_root') }
    end
    private_class_method :published

    # The crash record's bytes in the crash buffer the anchor names, as far
    # as its length says, at most crash_size; CrashFrame.read_record checks them.
    def record(memory, anchor)
      header = memory.read(anchor.record, CrashFrame::BRIEF_SIZE)
      length = header && CODEC.decode_layout('erx_crash_brief', header, prefix: true).fetch('length')
      raise Refused, "the crash buffer at #{address_of(anchor.record)} is not in the image" if header.nil?
      # A length of zero is a buffer the boot zeroed and no stop has written yet.
      raise Refused, "the crash buffer at #{address_of(anchor.record)} holds no record" if length.zero?
      raise Refused, "the crash buffer at #{address_of(anchor.record)} holds a length of #{length}" \
        unless length.between?(CrashFrame::BRIEF_SIZE, CrashFrame::CRASH_SIZE)

      bytes = memory.read(anchor.record, length)
      raise Refused, "the crash buffer at #{address_of(anchor.record)} ends outside the image" if bytes.nil?

      bytes
    end

    # The ranges of the map that hold some: whole pages, sorted, apart and
    # never touching, none past the address space.
    def ram(map, address)
      count = map.fetch('nranges')
      refuse(address, "has a map of #{count} ranges, past debug_ram_ranges #{RANGES_MAX}") if count > RANGES_MAX

      ranges = map.fetch('range').first(count).map { |range| RamRange.new(base: range.fetch('base'), length: range.fetch('length')) }
      ranges.each_with_index do |range, index|
        unless (range.base % PAGE).zero? && (range.length % PAGE).zero? && range.length.positive?
          refuse(address, "has a map whose range #{index} is not whole pages")
        end
        refuse(address, "has a map whose range #{index} runs past the address space") if range.stop > MemoryImage::ADDRESS_SPACE
      end
      ranges.each_cons(2).with_index(1) do |(before, range), index|
        refuse(address, "has a map whose range #{index} is not after range #{index - 1} and apart from it") unless before.stop < range.base
      end
      ranges
    end
    private_class_method :ram

    def refuse(address, why) = raise(Refused, "the page at #{address_of(address)} #{why}")
    private_class_method :refuse

    def address_of(address) = format('p:0x%016x', address)
    private_class_method :address_of

    # At most NAMED_MAX of items, and how many more there are.
    def named(items)
      more = items.size - NAMED_MAX
      [*items.first(NAMED_MAX), *(more.positive? ? ["and #{more} more"] : [])].join('; ')
    end
    private_class_method :named
  end
end

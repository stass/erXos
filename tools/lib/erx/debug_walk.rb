# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require_relative 'arch_translate'
require_relative 'debug_walkers'
require_relative 'error'
require_relative 'memory_image'

module Erx
  # The walk of a stopped kernel's memory (docs/design-debugger.md,
  # "Walkers" and "A thread's registers"): the rows a resolved walker
  # (DebugWalkers::Resolved, read from the bundle's walkers.txt by
  # DebugWalkers.read) finds, and a backtrace by frame pointers.
  # Memory is the target's and untrusted: every byte comes through the
  # read the caller gives (ArchTranslate's checked read, which raises
  # ArchTranslate::Unread for an address it cannot read), every walk is
  # bounded, and each ends in one End that says how: at the list's
  # sentinel or a null frame (`end`), at a row it has already read
  # (`cyclic`), at its bound (`truncated`) or at an address it could not
  # read or that leaves the stack (`cut`).
  module DebugWalk
    class Refused < Error; end

    TOP = MemoryImage::ADDRESS_SPACE
    WORD = 8
    FRAMES_MAX = 64

    # One row the walk kept: its object's address, most derived class,
    # identifier, saved context word (nil without a context line) and each
    # attribute's value by key.
    Row = Data.define(:address, :klass, :id, :context, :attributes)
    # How a walk ended, and where: nil for `end`, else the address of the
    # row met again, the link past the bound, or the address not read; why
    # is the checked read's word for a cut.
    End = Data.define(:kind, :address, :why)
    Rows = Data.define(:rows, :end)
    Frames = Data.define(:pcs, :end)

    module_function

    # A read the walk could not make: where, and the checked read's why.
    class Cut < Error
      attr_reader :address

      def initialize(address, why)
        @address = address
        super(why)
      end
    end

    # A value whose memory could not be read: shown as unknown, never as a number.
    Unknown = Data.define(:address, :why)

    # The rows of walk over the list whose object starts at start (its
    # symbol's address in the kernel's space), read through read. The head
    # is a sentinel inside that object, and each link points at the node
    # part of the next row's TYPE part, which so lies at the link less node.
    # The word at the TYPE part's start is the row's virtual table pointer,
    # which classes maps to the only class whose objects carry it; a row of
    # no class in classes is stepped past, and counts toward the bound,
    # which counts the rows read, so a cycle the row test misses still ends.
    def rows(walk, start:, read:, classes:)
      sentinel = (start + walk.head) % TOP
      kept = []
      seen = {}
      count = 0
      at = word(read, sentinel + walk.link - walk.node)
      loop do
        return Rows.new(rows: kept, end: End.new(kind: :end, address: nil, why: nil)) if at == sentinel
        return Rows.new(rows: kept, end: End.new(kind: :cyclic, address: at, why: nil)) if seen.key?(at)
        return Rows.new(rows: kept, end: End.new(kind: :truncated, address: at, why: nil)) if count == walk.bound

        seen[at] = true
        count += 1
        part = (at - walk.node) % TOP
        only = walk.only[classes[word(read, part)]]
        kept << row(walk, only, (part - only.parts.fetch(walk.type)) % TOP, read) if only
        at = word(read, part + walk.link)
      end
    rescue Cut => e
      Rows.new(rows: kept, end: End.new(kind: :cut, address: e.address, why: e.message))
    end

    def row(walk, only, object, read)
      value = ->(field) { value(read, (object + only.parts.fetch(field.type) + field.offset) % TOP, field) }
      Row.new(address: object, klass: only.name, id: value.call(walk.id), context: walk.context && value.call(walk.context.field),
              attributes: walk.attributes.to_h { |each| [each.key, value.call(each.field)] })
    end

    # A field's value at address: its bytes little-endian, a bit field's
    # bits shifted down; Unknown where they cannot be read.
    def value(read, address, field)
      number = bytes(read, address, field.length).bytes.reverse.reduce(0) { |sum, byte| (sum << 8) | byte }
      field.bits ? (number >> field.bits.shift) & ((1 << field.bits.width) - 1) : number
    rescue Cut => e
      Unknown.new(address: e.address, why: e.message)
    end

    # The stack of size bytes, a power of two, that holds address: the
    # block of that size aligned to it (Fiasco's context_of).
    def block(address, size)
      start = address & ~(size - 1)
      start...(start + size)
    end

    # The backtrace of a thread switched out, whose saved context word is
    # saved and whose stack is stack: under switch_stack, the continuation
    # address at saved and the frame pointer a word above it, then the
    # frames, each above that pair.
    def switched(context, saved:, read:, stack:)
      return Frames.new(pcs: [], end: End.new(kind: :cut, address: saved, why: 'outside the stack')) unless inside?(stack, saved, 2 * WORD)

      frames(pc: word(read, saved), fp: word(read, saved + WORD), read: read, stack: (saved + (2 * WORD))...stack.end)
    rescue Cut => e
      Frames.new(pcs: [], end: End.new(kind: :cut, address: e.address, why: e.message))
    end

    # The backtrace from pc and the frame pointer fp: pc, then each frame
    # record's return address. A record is two words, the caller's frame
    # pointer and the return address; each lies above the one before and
    # inside stack, or the backtrace is cut at it; a null frame pointer or
    # a zero return address ends it, the outermost frame's record holding
    # zeros, and FRAMES_MAX addresses truncate it. stack is a range that
    # excludes its end.
    def frames(pc:, fp:, read:, stack:)
      pcs = [pc]
      below = nil
      loop do
        return Frames.new(pcs: pcs, end: End.new(kind: :end, address: nil, why: nil)) if fp.zero?
        return Frames.new(pcs: pcs, end: End.new(kind: :cut, address: fp, why: 'outside the stack')) \
          unless inside?(stack, fp, 2 * WORD) && (fp % WORD).zero? && (below.nil? || fp > below)
        return Frames.new(pcs: pcs, end: End.new(kind: :truncated, address: fp, why: nil)) if pcs.size == FRAMES_MAX

        below = fp
        back = word(read, fp + WORD)
        return Frames.new(pcs: pcs, end: End.new(kind: :end, address: nil, why: nil)) if back.zero?

        pcs << back
        fp = word(read, fp)
      end
    rescue Cut => e
      Frames.new(pcs: pcs, end: End.new(kind: :cut, address: e.address, why: e.message))
    end

    def inside?(stack, address, length) = address >= stack.begin && address + length <= stack.end

    def word(read, address) = bytes(read, address % TOP, WORD).unpack1('Q<')

    def bytes(read, address, length)
      read.call(address, length)
    rescue ArchTranslate::Unread => e
      raise Cut.new(address, e.message)
    end
  end
end

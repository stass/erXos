# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require_relative 'arch_translate'
require_relative 'error'
require_relative 'memory_image'

module Erx
  # The walk of a stopped kernel's memory (docs/design-debugger.md,
  # "Walkers" and "A thread's registers"): the rows a resolved walker
  # (DebugWalkers' walkers.txt) finds, and a backtrace by frame pointers.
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

    # A field resolved in its TYPE (DebugWalkers::Field, read back).
    Field = Data.define(:type, :path, :offset, :size, :encoding, :bits)
    Bits = Data.define(:shift, :width)
    Only = Data.define(:name, :size, :parts)
    Attribute = Data.define(:key, :reporter, :field, :flags)
    Context = Data.define(:field, :layout)
    Walk = Data.define(:kind, :symbol, :head, :type, :link, :node, :only, :bound, :id, :context, :attributes)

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

    # The walks of the bundle's walkers.txt text, by kind. The file is the
    # build's own output, so a line of another shape means a bundle from
    # another generator, refused naming the line.
    def parse(text)
      walks = {}
      open = nil
      text.each_line.with_index(1) do |raw, number|
        words = raw.sub(/#.*/, '').split
        next if words.empty?

        if open && words == ['end']
          walks[open.fetch(:kind)] = close(open, number)
          open = nil
        else
          open = begin
            add(open, words)
          rescue ArgumentError, NoMatchingPatternError
            nil
          end
          raise Refused, "walkers.txt:#{number}: `#{words.join(' ')}` is not a resolved walker line; take the bundle again" unless open
        end
      end
      raise Refused, 'walkers.txt: the last walk has no end line; take the bundle again' if open

      walks
    end

    # The open walk (a hash of its lines so far) with words added, or nil
    # for words of no known shape.
    def add(open, words)
      case [open, words]
      in [nil, ['walk', kind]] then { kind: kind, only: {}, attributes: [], flags: {}, context: nil }
      in [nil, _] then nil
      in [_, ['from', 'symbol', symbol, 'head', head]] then open.merge(symbol: symbol, head: decimal(head))
      in [_, ['step', 'list', path, 'link', link, 'node', node]]
        open.merge(type: path.split('.').first, link: decimal(link), node: decimal(node))
      in [_, ['base', _]] then open
      in [_, ['only', name, 'size', size, *parts]] if parts.size.even?
        parts = parts.each_slice(2).to_h { |type, at| [type, decimal(at)] }
        open.merge(only: open[:only].merge(name => Only.new(name: name, size: decimal(size), parts: parts)))
      in [_, ['bound', bound]] then open.merge(bound: decimal(bound))
      in [_, ['id', *words]] then open.merge(id: field(words))
      in [_, ['context', *words, layout]] then open.merge(context: Context.new(field: field(words), layout: layout))
      in [_, ['attr', key, reporter, *words, 'flags', enum]]
        open.merge(attributes: [*open[:attributes], Attribute.new(key: key, reporter: reporter, field: field(words), flags: enum)])
      in [_, ['flag', enum, value, name]] then open.merge(flags: open[:flags].merge(enum => [*open[:flags][enum], [Integer(value, 16), name]]))
      else nil
      end
    end

    def close(open, number)
      missing = %i[symbol type bound id].reject { |key| open.key?(key) }
      raise Refused, "walkers.txt:#{number}: the walk of #{open[:kind]} has no #{missing.join(', ')}; take the bundle again" unless missing.empty?
      raise Refused, "walkers.txt:#{number}: the walk of #{open[:kind]} keeps no class; take the bundle again" if open[:only].empty?
      types = [open[:type], open[:id].type, *open[:context]&.field&.type, *open[:attributes].map { |each| each.field.type }]
      open[:only].each_value do |only|
        lacking = types - only.parts.keys
        raise Refused, "walkers.txt:#{number}: #{only.name} gives no offset of #{lacking.join(', ')}; take the bundle again" unless lacking.empty?
      end

      flags = open.delete(:flags)
      Walk.new(**open, attributes: open[:attributes].map { |each| each.with(flags: flags.fetch(each.flags, []).freeze) })
    end

    def decimal(word) = Integer(word, 10)

    def field(words)
      case words
      in [name, offset, size, encoding]
        type, path = name.split('.', 2)
        Field.new(type: type, path: path, offset: decimal(offset), size: decimal(size), encoding: encoding, bits: nil)
      in [name, offset, size, encoding, 'bits', shift, width]
        field([name, offset, size, encoding]).with(bits: Bits.new(shift: decimal(shift), width: decimal(width)))
      end
    end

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
      number = bytes(read, address, field.size).bytes.reverse.reduce(0) { |sum, byte| (sum << 8) | byte }
      field.bits ? (number >> field.bits.shift) & ((1 << field.bits.width) - 1) : number
    rescue Cut => e
      Unknown.new(address: e.address, why: e.message)
    end

    # The backtrace of a thread switched out under layout, whose saved
    # context word is saved: under switch_stack, the continuation address
    # at saved and the frame pointer a word above it, then the frames.
    def switched(layout, saved:, read:, stack:)
      raise Refused, "#{layout} is not a context layout this tool reads" unless layout == 'switch_stack'
      return Frames.new(pcs: [], end: End.new(kind: :cut, address: saved, why: 'outside the stack')) unless inside?(stack, saved, 2 * WORD)

      frames(pc: word(read, saved), fp: word(read, saved + WORD), read: read, stack: stack)
    rescue Cut => e
      Frames.new(pcs: [], end: End.new(kind: :cut, address: e.address, why: e.message))
    end

    # The backtrace from pc and the frame pointer fp: pc, then each frame
    # record's return address. A record is two words, the caller's frame
    # pointer and the return address; each lies above the one before and
    # inside stack, or the backtrace is cut at it; a null frame pointer
    # ends it, and FRAMES_MAX addresses truncate it. stack is a range that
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
        pcs << word(read, fp + WORD)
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

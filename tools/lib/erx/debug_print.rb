# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require_relative 'arch_translate'
require_relative 'debug_x'
require_relative 'error'
require_relative 'memory_image'
require_relative 'type_layout'

module Erx
  # The lines of print and list (docs/design-debugger.md, "The lines of
  # print" and "The lines of list"), as the host's tool prints them: memory
  # read as a TypeLayout, one line for each value the type holds, and a list
  # followed through one pointer field. The memory is untrusted: every byte
  # comes through read, the target's checked read, which raises
  # ArchTranslate::Unread for a range it cannot read, and that range's x
  # line ends the command. A printer reads nothing else.
  module DebugPrint
    class Refused < Error; end

    # One step of a path: a member's name, a base part's class name, or [I].
    Step = Data.define(:text, :base)
    # A class, structure or union around a value: how many of the value's
    # steps lie outside it, its qualified name (nil for an anonymous one)
    # and its offset in the type printed.
    Part = Data.define(:depth, :name, :offset)
    # One value print shows: its path, its offset in the type printed, its
    # Scalar, its bits when it is a bit field, and the parts around it, the
    # type printed first.
    Value = Data.define(:path, :offset, :type, :bits, :parts) do
      def label = DebugPrint.label(path)
      # How many bytes from offset hold the value.
      def length = bits ? (bits.shift + bits.width).ceildiv(8) : type.size
    end

    # list's N when none is given, and the most it takes.
    LIST_DEFAULT = 32
    LIST_MAX = 1024
    PAGE = ArchTranslate::PAGE_MIN
    TOP = MemoryImage::ADDRESS_SPACE

    # A range of the node that read could not give: where it starts and why.
    class Gap < Error
      attr_reader :address

      def initialize(address, why)
        @address = address
        super(why)
      end
    end

    # The bytes of one node, read a piece at a time, each piece the part of
    # one PAGE the node covers, read once, when a value first needs it.
    class Memory
      def initialize(address:, size:, read:)
        @address = address
        @size = size
        @read = read
        @pieces = {}
      end

      # length bytes from offset in the node.
      def bytes(offset, length)
        first = @address + offset
        stop = first + length
        return ''.b if length.zero?

        (first / PAGE..((stop - 1) / PAGE)).map { |page| piece(page * PAGE) }.join
                                         .byteslice(first - [first / PAGE * PAGE, @address].max, length)
      end

      private

      def piece(page) = @pieces[page] ||= read_piece([page, @address].max, [page + PAGE, @address + @size].min)

      def read_piece(start, stop)
        raise Gap.new(start, 'past the top of the address space') if stop > TOP

        @read.call(start, stop - start)
      rescue ArchTranslate::Unread => error
        raise Gap.new(start, error.message)
      end
    end

    module_function

    # A path's text: its names joined by dots, each [I] after its array's name.
    def label(steps) = steps.map { |step| step.text.start_with?('[') ? step.text : ".#{step.text}" }.join.delete_prefix('.')

    # Every value record holds, in the order of their offsets, a bit field
    # by its first bit, and otherwise as the type declares them.
    def values(record)
      found = []
      walk(record, offset: 0, path: [], parts: [], bits: nil) { |value| found << value }
      found.each_with_index.sort_by { |value, index| [value.offset, value.bits&.shift || 0, index] }.map(&:first)
    end

    # print's lines: the head line and each value of the node at address,
    # ended by x's line for the first range read cannot give. symbol gives
    # a pointer into the kernel's code its [name, offset], or nil.
    def print(record, name:, space:, address:, read:, symbol:)
      node(record, values(record), name: name, space: space, address: address, read: read, symbol: symbol).first
    end

    # list's lines: each node as print prints it, from the node at address
    # through the pointer field names, at most count nodes, and the line
    # that says how the list ended.
    def list(record, name:, space:, address:, field:, count:, read:, symbol:)
      all = values(record)
      chain, adjustment = link(all, record: record, name: name, field: field)
      lines = []
      shown = {}
      at = address
      loop do
        printed, memory = node(record, all, name: name, space: space, address: at, read: read, symbol: symbol)
        lines.concat(printed)
        return lines unless memory

        shown[at] = true
        pointer = number(chain, memory)
        following = (pointer - adjustment) % TOP
        ending = if pointer.zero? then 'end: null'
                 elsif following == address then 'end: the first node'
                 elsif shown.key?(following) then "cyclic: #{DebugX.address(space, following)}"
                 elsif shown.size == count then "truncated: #{DebugX.address(space, following)}"
                 end
        return lines << ending if ending

        at = following
      end
    end

    # The one value of values (those of the type name) that field names: a
    # path of members, base parts and [I]s, from which base parts may be left
    # out. The walkers resolve their fields through it too.
    def field(values, name:, field:)
      steps = field.scan(/\[[^\]]*\]|[^.\[]+/).map { |text| Step.new(text: text, base: false) }
      raise Refused, "not a field path: #{field}" unless label(steps) == field

      texts = steps.map(&:text)
      # A path written whole names its value before any that leaves a base part out,
      # as C++ finds a derived class's member before its base's of the same name.
      whole = values.select { |value| value.path.map(&:text) == texts }
      found = whole.empty? ? values.select { |value| names?(texts, value.path) } : whole
      raise Refused, "#{field} names no member of #{name}" if found.empty?
      raise Refused, "#{field} names #{found.size} members of #{name}: #{found.first(2).map(&:label).join(', ')}" if found.size > 1

      found.first
    end

    # The value field names and the offset in record of the part its
    # pointer points at, the part of that type innermost around the field.
    def link(values, record:, name:, field:)
      value = field(values, name: name, field: field)
      raise Refused, "#{field} is not a pointer" unless value.type.encoding == 'pointer'

      part = value.parts.reverse.find { |each| each.name && each.name == value.type.target } ||
             raise(Refused, "#{field} points at #{value.type.target || 'void'}, which encloses it nowhere in #{name}")
      [value, part.offset]
    end

    # The head line and the value lines of one node, and the node's Memory;
    # the lines up to x's line for the first range that cannot be read, and
    # nil, when one cannot.
    def node(record, values, name:, space:, address:, read:, symbol:)
      memory = Memory.new(address: address, size: record.size, read: read)
      lines = ["#{DebugX.at(space, address)}#{name} #{record.size}"]
      values.each { |value| lines << "#{DebugX.at(space, (address + value.offset) % TOP)}#{value.label} #{shown(value, memory, symbol)}" }
      [lines, memory]
    rescue Gap => gap
      [lines << DebugX.unread(space: space, address: gap.address, why: gap.message), nil]
    end

    # A value as print shows it (docs/design-debugger.md, "The lines of print").
    def shown(value, memory, symbol)
      type = value.type
      case type.encoding
      when 'char' then "|#{DebugX.text(memory.bytes(value.offset, type.size))}|"
      when 'bytes' then memory.bytes(value.offset, type.size).unpack1('H*')
      when 'pointer'
        pointer = number(value, memory)
        [format('0x%016x', pointer), *symbol.call(pointer)&.then { |at| format('%s+0x%x', *at) }].join(' ')
      when 'bool' then { 0 => 'false', 1 => 'true' }.fetch(number(value, memory)) { |other| hexadecimal(type, other) }
      else number(value, memory).then { |bits| [hexadecimal(type, bits), *type.enumerators[bits]].join(' ') }
      end
    end

    # A value's bits as a number at its type's size: a bit field's shifted
    # down and, for a signed type, its sign extended to that size.
    def number(value, memory)
      bytes = memory.bytes(value.offset, value.length)
      whole = bytes.bytes.each_with_index.sum { |byte, at| byte << (8 * at) }
      return whole unless (bits = value.bits)

      field = (whole >> bits.shift) & ((1 << bits.width) - 1)
      negative = value.type.signed && field[bits.width - 1] == 1
      negative ? field | (((1 << (8 * value.type.size)) - 1) ^ ((1 << bits.width) - 1)) : field
    end

    def hexadecimal(type, number) = format('0x%0*x', 2 * type.size, number)

    # Whether a path's steps name the value at path, base parts left out as the field leaves them out.
    def names?(texts, path)
      return texts.empty? if path.empty?

      step, *rest = path
      (step.base && names?(texts, rest)) || (texts.first == step.text && names?(texts.drop(1), rest))
    end

    def walk(type, offset:, path:, parts:, bits:, &found)
      case type
      when TypeLayout::Record
        inside = [*parts, Part.new(depth: path.size, name: type.name, offset: offset)]
        type.members.each do |member|
          steps = member.name ? [*path, Step.new(text: member.name, base: member.base)] : path
          walk(member.type, offset: offset + member.offset, path: steps, parts: inside, bits: member.bits, &found)
        end
      when TypeLayout::Elements then elements(type, offset: offset, path: path, parts: parts, &found)
      else found.call(Value.new(path: path, offset: offset, type: type, bits: bits, parts: parts))
      end
    end

    # Each element of an array at its index; an array of char is one value
    # for each index of its other dimensions.
    def elements(type, offset:, path:, parts:, &found)
      text = type.element.is_a?(TypeLayout::Scalar) && type.element.encoding == 'char'
      counts = text ? type.counts[0...-1] : type.counts
      element = text ? TypeLayout::Scalar.new(encoding: 'char', size: type.counts.last * type.element.size) : type.element
      counts.map { |count| (0...count).to_a }.reduce([[]]) { |indices, range| indices.product(range).map(&:flatten) }
            .each_with_index do |index, at|
        steps = [*path, *index.map { |each| Step.new(text: "[#{each}]", base: false) }]
        walk(element, offset: offset + (at * element.size), path: steps, parts: parts, bits: nil, &found)
      end
    end
    private_class_method :link, :node, :shown, :number, :hexadecimal, :names?, :walk, :elements
  end
end

# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'digest'

module Erx
  module ABI
    # The record's binary form (docs/design-file-requests.md#the-records-binary-form),
    # derived from a record protocol's model (abi_records.rb): where every byte of
    # each operation's head and reply head lies, how the tail packs its varying
    # fields, and the version. Pure: the emitters (abi_emit_record_codec.rb for
    # Erlang, abi_emit_record_c.rb for C) render what this computes, so each
    # offset and size has one derivation.
    #
    # A layout is a tree of nodes, each at its absolute offset in the head:
    # an integer, a boolean, a union of atoms, a set of flags, a union with
    # fields, a tuple, a map, and a text or a list, whose head holds the u32
    # count of its bytes in the tail. A tuple a list holds packs as 9P2000.L
    # packs it, its members one after another and a text as a u16 length and
    # its bytes, so a packed element is a tree of its own (Packed).
    module RecordLayout
      # An unsigned or signed integer of width bytes; named: [[value, atom, mark]].
      Int = Data.define(:offset, :width, :signed, :max, :named)
      Bool = Data.define(:offset)
      # A union of bare atoms: [[number, atom, mark]].
      Atoms = Data.define(:offset, :cases)
      # A set of flags at its type's base width: [[name, mask]] in the order of their bits.
      Flags = Data.define(:offset, :width, :bits)
      # A union with fields: the case's number at offset, its fields from fields_offset;
      # cases [[number, atom, mark, [node...]]], a bare case with no nodes.
      Union = Data.define(:offset, :fields_offset, :cases)
      Tuple = Data.define(:members)
      # A map: mask_offset the u32 of its optional fields' bits, or nil;
      # fields [[key, bit or nil, node]].
      Map = Data.define(:mask_offset, :fields)
      # A text: its byte count at offset, its bytes in the tail. rules: what its
      # kind refuses (Protocols.text_kind); read: whether any reader interprets
      # its bytes, which only a text with a rule over them needs.
      Text = Data.define(:offset, :max, :utf8, :refuse)
      # A list: its bytes' count at offset; its elements packed as element.
      List = Data.define(:offset, :max, :packed_max, :element)
      # A packed element: an integer, a text with a u16 length, or a tuple of them.
      PackedInt = Data.define(:width, :max)
      PackedText = Data.define(:max, :utf8, :refuse)
      PackedTuple = Data.define(:members)
      # A record's or a reply's member: its name, its kind's name, its form's mark (nil in both)
      # and, for a reply field answered "when" a boolean request field, that field.
      Member = Data.define(:name, :kind, :mark, :node, :when_field)
      # An operation: its number, name and mark, the head's size and members
      # after the word of its number and version, and the ok reply's.
      Operation = Data.define(:number, :name, :mark, :size, :fields, :reply_size, :reply, :places)

      # The word before every head's fields: the operation, a u16, and the version, a u16.
      HEAD_FIELDS = 4
      # A reply head's status word: an i32 and four zero bytes.
      REPLY_FIELDS = 8
      # Every head is padded to a message word.
      WORD = 8
      WIDTHS = { 'u8' => 1, 'u16' => 2, 'u32' => 4, 'u64' => 8, 'i64' => 8 }.freeze
      SIZE_WORD = 4
      # A stopped walk's body: the place field, a u8; the count walked, a u8; what
      # it met, an i32; the qids' bytes, a u32 (docs/design-file-requests.md#the-records-binary-form).
      WALKED = [[:field, 1], [:count, 1], [:met, 4], [:qids, 4]].freeze
      # The cell a program's reply lands in: 16 to a page, the sequence word in its last 8 bytes.
      CELL = 256
      # A record lane's memory object (docs/design-domains.md, "Record lanes"): one
      # position for each work entry and one for each wait entry, records of each, its
      # positions' cells filling its first pages and its slots, slot_bytes each, following
      # at the next page boundary. The C header and the manifest's outer budgets
      # (Manifest#record_lane_shares) both take it from here.
      Lane = Data.define(:positions, :cells_bytes, :bytes)

      module_function

      def align(value, alignment) = (value + alignment - 1) / alignment * alignment

      # The lane of the record protocol erx_SHORT, whose pools hold SHORT_records entries each.
      def lane(schema, short)
        value = ->(name) { schema.constants.fetch(name).value }
        positions = 2 * value.call("#{short}_records")
        cells_bytes = align(positions * CELL, value.call('page_size'))
        Lane.new(positions: positions, cells_bytes: cells_bytes,
                 bytes: cells_bytes + positions * value.call('prog_data_slot_bytes'))
      end

      # The layout of one record protocol: { operations:, walked:, version:, by_number: }.
      def of(protocol)
        kinds = protocol.fetch(:kinds)
        operations = protocol.fetch(:records).map { |record| operation(record, kinds) }
        walked_offsets = WALKED.each_with_object([REPLY_FIELDS]) { |(_, width), at| at << align(at.last, width) + width }
        walked = WALKED.each_with_index.to_h { |(name, width), index| [name, align(walked_offsets[index], width)] }
        { operations: operations.freeze, walked: walked.freeze,
          walked_size: align(walked_offsets.last, WORD), version: version(protocol) }.freeze
      end

      def operation(record, kinds)
        fields, size = members(record.fetch(:fields), kinds, HEAD_FIELDS, marks: record.fetch(:field_marks))
        reply, reply_size = members(record.fetch(:reply), kinds, REPLY_FIELDS, marks: record.fetch(:reply_marks),
                                                                               whens: record.fetch(:reply_when))
        Operation.new(number: record.fetch(:number), name: record.fetch(:name), mark: record.fetch(:mark),
                      size: align(size, WORD), fields: fields, reply_size: align(reply_size, WORD),
                      reply: reply, places: record.fetch(:places))
      end

      # Members placed in order from start, each at a multiple of its alignment.
      def members(pairs, kinds, start, marks:, whens: {})
        at = start
        list = pairs.map do |name, kind|
          size, alignment = measure(kind, kinds)
          offset = align(at, alignment)
          at = offset + size
          Member.new(name: name, kind: kind, mark: marks[name], node: node(kind, kinds, offset), when_field: whens[name])
        end
        [list.freeze, at]
      end

      # A kind's size and alignment in a head, as C lays out a structure.
      def measure(kind_name, kinds)
        return [WIDTHS.fetch(kind_name), WIDTHS.fetch(kind_name)] if WIDTHS.key?(kind_name)
        return [1, 1] if kind_name == 'boolean'

        kind = kinds.fetch(kind_name)
        case kind.fetch(:form)
        when 'integer' then [WIDTHS.fetch(kind.fetch(:base))] * 2
        when 'flags' then [WIDTHS.fetch(kind.fetch(:base))] * 2
        when 'text', 'list' then [SIZE_WORD, SIZE_WORD]
        when 'tuple' then structure(kind.fetch(:elements), kinds)
        when 'map' then structure(map_kinds(kind), kinds)
        when 'union'
          cases = kind.fetch(:cases).map { |item| structure(item.fetch(:fields), kinds) }
          alignment = cases.map(&:last).max
          return [1, 1] if alignment.nil? || cases.all? { |size, _| size.zero? }

          [align(align(1, alignment) + cases.map(&:first).max, alignment), alignment]
        end
      end

      def map_kinds(kind) = (kind.fetch(:optional).empty? ? [] : ['u32']) + kind.fetch(:fields).map(&:last)

      # A structure of kinds: its size, rounded to its alignment, and its alignment.
      def structure(kind_names, kinds)
        return [0, 1] if kind_names.empty?

        measured = kind_names.map { |kind_name| measure(kind_name, kinds) }
        alignment = measured.map(&:last).max
        size = measured.reduce(0) { |at, (width, item_alignment)| align(at, item_alignment) + width }
        [align(size, alignment), alignment]
      end

      # The offsets of a structure's members from start.
      def offsets(kind_names, kinds, start)
        at = start
        kind_names.map do |kind_name|
          size, alignment = measure(kind_name, kinds)
          offset = align(at, alignment)
          at = offset + size
          offset
        end
      end

      def node(kind_name, kinds, offset)
        return Int.new(offset: offset, width: WIDTHS.fetch(kind_name), signed: kind_name == 'i64', max: nil, named: []) if WIDTHS.key?(kind_name)
        return Bool.new(offset: offset) if kind_name == 'boolean'

        kind = kinds.fetch(kind_name)
        case kind.fetch(:form)
        when 'integer'
          Int.new(offset: offset, width: WIDTHS.fetch(kind.fetch(:base)), signed: kind.fetch(:base) == 'i64',
                  max: kind[:max]&.fetch(:value),
                  named: kind.fetch(:named, []).map { |item| [item.dig(:value, :value), item.fetch(:name), item.fetch(:mark)] })
        when 'flags'
          Flags.new(offset: offset, width: WIDTHS.fetch(kind.fetch(:base)), bits: kind.fetch(:masks).sort_by(&:last))
        when 'text'
          Text.new(offset: offset, max: kind.dig(:max, :value), utf8: kind.fetch(:utf8), refuse: kind.fetch(:refuse))
        when 'list'
          List.new(offset: offset, max: kind.dig(:max, :value), packed_max: kind.dig(:packed, :value),
                   element: packed(kind.fetch(:element), kinds))
        when 'tuple'
          elements = kind.fetch(:elements)
          Tuple.new(members: elements.zip(offsets(elements, kinds, offset)).map { |item, at| node(item, kinds, at) })
        when 'map' then map_node(kind, kinds, offset)
        when 'union' then union_node(kind, kinds, offset)
        end
      end

      def map_node(kind, kinds, offset)
        at = offsets(map_kinds(kind), kinds, offset)
        at = at.drop(1) unless kind.fetch(:optional).empty?
        fields = kind.fetch(:fields).zip(at).map do |(key, field_kind), field_offset|
          [key, kind.fetch(:bits, {})[key], node(field_kind, kinds, field_offset)]
        end
        Map.new(mask_offset: kind.fetch(:optional).empty? ? nil : offset, fields: fields)
      end

      def union_node(kind, kinds, offset)
        cases = kind.fetch(:cases)
        if cases.all? { |item| item.fetch(:fields).empty? }
          return Atoms.new(offset: offset, cases: cases.map { |item| [item.fetch(:number), item.fetch(:atoms).first, item[:mark]] })
        end

        alignment = cases.map { |item| structure(item.fetch(:fields), kinds).last }.max
        start = offset + align(1, alignment)
        Union.new(offset: offset, fields_offset: start, cases: cases.map do |item|
          fields = item.fetch(:fields)
          [item.fetch(:number), item.fetch(:atoms).first, item[:mark],
           fields.zip(offsets(fields, kinds, start)).map { |field, at| node(field, kinds, at) }]
        end)
      end

      def packed(kind_name, kinds)
        return PackedInt.new(width: WIDTHS.fetch(kind_name), max: nil) if WIDTHS.key?(kind_name)

        kind = kinds.fetch(kind_name)
        case kind.fetch(:form)
        when 'integer'
          raise ArgumentError, "a list element's integer #{kind_name} has named values" unless kind.fetch(:named, []).empty?

          PackedInt.new(width: WIDTHS.fetch(kind.fetch(:base)), max: kind[:max]&.fetch(:value))
        when 'text' then PackedText.new(max: kind.dig(:max, :value), utf8: kind.fetch(:utf8), refuse: kind.fetch(:refuse))
        when 'tuple' then PackedTuple.new(members: kind.fetch(:elements).map { |item| packed(item, kinds) })
        else raise ArgumentError, "a list element of form #{kind.fetch(:form)} has no packing"
        end
      end

      # The leading 16 bits of the SHA-256 of the protocol's canonical text:
      # every record, case, flag, field, kind, mark, named value and status
      # with its number, each flags type a kind names with its bits, the value
      # of each limit a bound takes, and the errno numbers a reply carries.
      def version(protocol)
        canonical = canonical(protocol.slice(:kinds, :records, :statuses, :errnos))
        Digest::SHA256.digest(canonical).unpack1('n')
      end

      def canonical(value)
        case value
        when Hash then "{#{value.sort_by { |key, _| key.to_s }.map { |key, item| "#{key}=#{canonical(item)}" }.join(',')}}"
        when Array then "[#{value.map { |item| canonical(item) }.join(',')}]"
        when String, Symbol, Integer, true, false, nil then value.inspect
        else raise ArgumentError, "no canonical text for #{value.class}"
        end
      end
    end
  end
end

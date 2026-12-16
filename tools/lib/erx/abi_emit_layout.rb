# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require_relative 'abi_model'
require_relative 'abi_emit_packed'

module Erx
  module ABI
    # Emits erx_abi_layout, the typed codec of every fixed wire_le layout
    # (docs/design-abi.md, "Layouts in Erlang"), on erx_abi_packed's model.
    # Each layout has a decoder of its own, decode_<layout>/1: a binary
    # pattern of exactly the layout's size. record/2 dispatches a layout's
    # name to its decoder, and a nested layout's field calls the nested
    # decoder directly, so no decoder recurses through record/2, whose result
    # is the union of every layout's map: Dialyzer would iterate that union
    # around the recursion, which grows with the number of layouts. encode/2
    # may recurse through itself, since its result is always a binary. Each
    # layout is one clause of encode/2, and a nested layout is a nested map.
    #
    # Beyond erx_abi_packed's shapes, an enum field decodes to
    # its member's atom and a flags field to the ordset of its bit names, both
    # through erx_abi_enums:name/2, so no input creates an atom; a signed
    # integer is read signed; an integer field with bits ranges is a map of
    # its ranges' values, each as C's getter gives it; and the codec refuses
    # what the layout does not admit: padding that is not zeros, a bit of a
    # bits field that no range names set, a scalar outside its range, and
    # bytes of a fixed value that differ from it. Each layout is also a -type
    # of its map, field for field under its declared names.
    #
    # Each direction has one failure path: a refused value throws
    # {?MODULE, Error} out of a decoder or an encoder clause, and decode/2
    # catches it once and returns it, encode/2 once and raises it as an
    # error, the class of its guards' refusals, so a caller that catches
    # error exceptions catches every refusal of encode/2.
    module LayoutEmitter
      ERLANG_PATH = 'erlang/apps/erx/src/generated/erx_abi_layout.erl'
      # The variable an encode/2 clause binds its whole map to.
      FIELDS = 'Fields'
      # The atoms of decode/2's own errors; no checked type may share one.
      OWN_ERRORS = %w[size padding].freeze

      # A layout's padding run: its offset and its byte count.
      Padding = Data.define(:offset, :bytes) do
        def variable = "Padding#{offset}"
      end

      # One bits range of a field, as C's accessors read it: the range's
      # width bits at its low bit hold its value shifted down by its shift;
      # its maximum, the largest value it holds, is the model's.
      BitRange = Data.define(:name, :low, :width, :shift, :maximum) do
        # The range's bits at bit 0.
        def mask = (1 << width) - 1
        # The range's bits in its word.
        def placed = mask << low
      end

      module_function

      def outputs(schema)
        layouts = schema.type_order.map { |name| schema.types.fetch(name) }
                        .select { |type| type.is_a?(Layout) && type.storage == 'wire_le' && !type.tail }
        return {} if layouts.empty?

        { ERLANG_PATH => erlang(layouts) }.freeze
      end

      def atom(name) = PackedEmitter.atom(name)
      def variable(field) = PackedEmitter.variable(field)
      def paddings(layout) = layout.padding.map { |offset, bytes| Padding.new(offset:, bytes:) }

      # Every field and padding run in offset order.
      def members(layout) = (layout.fields + paddings(layout)).sort_by(&:offset)

      def check_variables(layout)
        names = layout.fields.map { |field| variable(field) } + paddings(layout).map(&:variable)
        clash = names.tally.find { |name, count| count > 1 || [PackedEmitter::ELEMENT, FIELDS].include?(name) }
        return unless clash

        raise SchemaError, "layout #{layout.name}: members share the variable #{clash.first}" if clash.last > 1

        raise SchemaError, "layout #{layout.name}: the variable #{clash.first} is the generated code's own"
      end

      # How a field is held in the map: an integer (a scalar checked against
      # its range), a map of its bits ranges' values, a list of integers, a
      # binary (an unsigned byte array or a bytes field, a fixed one checked
      # against its value), a list of binaries, an enum or flags name, a
      # nested map, or a list of maps. An array of a checked type has no
      # shape, and bits ranges have one only in a single plain integer.
      def shape(field)
        type = field.type
        if field.array? && (type.is_a?(EnumType) || type.is_a?(ScalarType) || (type.is_a?(BytesType) && type.fixed))
          raise SchemaError, "#{field.name}: erx_abi_layout holds no array of #{type.name}"
        end
        unless field.bits.empty?
          return :bits if type.is_a?(IntegerType) && !field.array?

          raise SchemaError, "#{field.name}: erx_abi_layout holds bits only of a single integer field"
        end

        case type
        in EnumType then :coded
        in ScalarType then :scalar
        in BytesType if type.fixed then :fixed
        in BytesType then field.array? ? :binaries : :bytes
        in Layout then field.array? ? :layouts : :layout
        in IntegerType if !field.array? then :integer
        in IntegerType if type.size == 1 && !type.signed then :bytes
        in IntegerType then :integers
        end
      end

      def integer(field) = field.type.integer
      # A field's width in bits.
      def word_bits(field) = field.type.size * 8

      # A bits field's ranges, in their declared order.
      def ranges(field)
        field.bits.map do |bits|
          BitRange.new(name: bits.fetch(:name), low: bits.fetch(:low),
                       width: bits.fetch(:high) - bits.fetch(:low) + 1, shift: bits.fetch(:shift),
                       maximum: bits.fetch(:maximum))
        end
      end

      # The bits of a bits field's word that no range names.
      def unnamed(field) = ((1 << word_bits(field)) - 1) & ~ranges(field).map(&:placed).reduce(0, :|)

      def hex(value) = "16##{value.to_s(16)}"

      # A range's value read from its field's word, as C's getter reads it.
      def range_value(word, range)
        shifted = range.low.zero? ? word : "(#{word} bsr #{range.low})"
        value = "#{shifted} band #{hex(range.mask)}"
        range.shift.zero? ? value : "(#{value}) bsl #{range.shift}"
      end

      # A bits field's map from its word: one key per range, one range a line.
      def ranges_map(field, indent)
        values = ranges(field).map { |range| "#{atom(range.name)} => #{range_value(variable(field), range)}" }
        "\#{#{values.join(",\n#{' ' * (indent + 2)}")}}"
      end

      # A bits field's word from its map: each range's value placed by bits/4,
      # which refuses what C's setter refuses, and the ranges or'ed together.
      def ranges_word(field)
        placed = ranges(field).map do |range|
          "bits(map_get(#{atom(range.name)}, #{variable(field)}), #{range.low}, #{hex(range.mask)}, #{range.shift})"
        end
        placed.join("\n       bor ")
      end

      # An integer segment of a little-endian layout; a byte has no order. A
      # bits field's word is unsigned, as C's accessors read and write it.
      def segment(value, integer, signed: integer.signed)
        modifiers = [integer.size == 1 ? nil : 'little', signed ? 'signed' : nil].compact
        modifiers.empty? ? "#{value}:#{integer.bits}" : "#{value}:#{integer.bits}/#{modifiers.join('-')}"
      end

      # A fixed value as an Erlang binary: its printable runs quoted, other bytes as numbers.
      def binary_literal(bytes)
        runs = bytes.b.scan(/[\x20-\x7e]+|[^\x20-\x7e]/n).map do |run|
          run.match?(/\A[\x20-\x7e]+\z/n) ? %("#{run.gsub(/[\\"]/) { "\\#{_1}" }}") : run.ord.to_s
        end
        "<<#{runs.join(', ')}>>"
      end

      # The call that checks a field's value against its type, the same in either direction.
      def checked_call(field, value)
        type = field.type
        case shape(field)
        in :scalar then "scalar(#{atom(type.name)}, #{value}, #{type.minimum}, #{type.maximum}, #{type.multiple || 1})"
        in :fixed then "fixed(#{atom(type.name)}, #{value}, #{binary_literal(type.fixed)})"
        end
      end

      def pattern_segment(field)
        return segment(variable(field), integer(field), signed: false) if shape(field) == :bits
        return segment(variable(field), integer(field)) if %i[integer scalar coded].include?(shape(field))

        "#{variable(field)}:#{field.size}/binary"
      end

      def decoded_value(field)
        name = variable(field)
        element = PackedEmitter::ELEMENT
        case shape(field)
        in :integer | :bytes then name
        in :bits then ranges_map(field, 6 + "#{atom(field.name)} => ".size)
        in :scalar | :fixed then checked_call(field, name)
        in :coded then "coded(#{atom(field.type.name)}, #{name})"
        in :integers then "[#{element} || <<#{segment(element, integer(field))}>> <= #{name}]"
        in :binaries then "[#{element} || <<#{element}:#{field.type.size}/binary>> <= #{name}]"
        in :layout then "#{decoder(field.type)}(#{name})"
        in :layouts
          "[#{decoder(field.type)}(#{element})\n          || <<#{element}:#{field.type.size}/binary>> <= #{name}]"
        end
      end

      def encoded_segment(field)
        name = variable(field)
        element = PackedEmitter::ELEMENT
        case shape(field)
        in :integer then segment("(#{checker(integer(field))}(#{name}, #{word_bits(field)}))", integer(field))
        in :bits then segment("(#{ranges_word(field)})", integer(field), signed: false)
        in :scalar then segment("(#{checked_call(field, name)})", integer(field))
        in :fixed then byte_run(field, checked_call(field, name))
        in :coded then segment("(erx_abi_enums:value(#{atom(field.type.name)}, #{name}))", integer(field))
        in :integers
          checked = segment("(#{checker(integer(field))}(#{element}, #{word_bits(field)}))", integer(field))
          byte_run(field, "<< <<#{checked}>>\n         || #{element} <- count(#{name}, #{field.count}) >>")
        in :bytes then byte_run(field, "bytes(#{name}, #{field.size})")
        in :binaries then byte_run(field, "binaries(#{name}, #{field.count}, #{field.type.size})")
        in :layout then byte_run(field, "encoded(#{atom(field.type.name)}, #{name})")
        in :layouts then byte_run(field, "layouts(#{atom(field.type.name)}, #{name}, #{field.count})")
        end
      end

      def checker(integer) = integer.signed ? 'sint' : 'uint'

      def wrapped(parts, indent, closing: 0) = PackedEmitter.wrapped(parts, indent, closing: closing)

      def byte_run(field, bytes) = PackedEmitter.byte_run(field, bytes)

      # A layout's decoder function, decode_<layout>.
      def decoder(layout) = atom("decode_#{layout.name}")

      # A layout's clause of record/2, which calls its decoder.
      def record_clause(layout) = "record(#{atom(layout.name)}, Bytes) ->\n    #{decoder(layout)}(Bytes)"

      # A layout's decoder: its bytes, and any other binary as a size error.
      def decoder_function(layout)
        name = atom(layout.name)
        segments = members(layout).map do |member|
          member.is_a?(Padding) ? "#{member.variable}:#{member.bytes}/binary" : pattern_segment(member)
        end
        checks = paddings(layout).map { |padding| "    padding(#{name}, #{padding.variable}),\n" } +
                 layout.fields.select { |field| shape(field) == :bits && !unnamed(field).zero? }
                       .map { |field| "    unnamed(#{name}, #{variable(field)}, #{hex(unnamed(field))}),\n" }
        values = layout.fields.map { |field| "#{atom(field.name)} => #{decoded_value(field)}" }
        "#{decoder(layout)}(\n       <<#{wrapped(segments, 9, closing: 6)}>>) ->\n" \
          "#{checks.join}    #\{#{values.join(",\n      ")}};\n" \
          "#{decoder(layout)}(_Bytes) ->\n    fail({size, #{name}})."
      end

      # The call that refuses a key of Map that none of names names.
      def known_call(layout, map, names)
        "known(#{atom(layout.name)}, #{map}, [#{names.map { |name| atom(name) }.join(', ')}])"
      end

      # A layout's clause of encoded/2: its map holds its fields' keys and no
      # other, and each bits field's map its ranges' names and no other.
      def encode_clause(layout)
        name = atom(layout.name)
        keys = layout.fields.map { |field| "#{atom(field.name)} := #{variable(field)}" }
        known = [known_call(layout, FIELDS, layout.fields.map(&:name))] +
                layout.fields.select { |field| shape(field) == :bits }
                      .map { |field| known_call(layout, variable(field), ranges(field).map(&:name)) }
        segments = members(layout).map do |member|
          member.is_a?(Padding) ? "0:#{member.bytes * 8}" : encoded_segment(member)
        end
        "encoded(#{name},\n        #\{#{wrapped(keys, 10, closing: 5)}} = #{FIELDS}) ->\n" \
          "#{known.map { |call| "    #{call},\n" }.join}" \
          "    <<#{segments.join(",\n      ")}>>"
      end

      # A field's type in its layout's map type.
      def field_type(field)
        type = field.type
        case shape(field)
        in :coded then "erx_abi_enums:#{atom(type.name)}()"
        in :scalar then "#{type.minimum}..#{type.maximum}"
        in :fixed | :bytes then "<<_:#{field.size * 8}>>"
        in :binaries then "[<<_:#{type.size * 8}>>]"
        in :layout then "#{atom(type.name)}()"
        in :layouts then "[#{atom(type.name)}()]"
        in :integer then "#{atom(type.name)}()"
        in :integers then "[#{atom(type.name)}()]"
        in :bits
          ranges = ranges(field).map { |range| "#{atom(range.name)} := 0..#{range.maximum}" }
          "\#{#{ranges.join(",\n#{' ' * (8 + "#{atom(field.name)} := ".size)}")}}"
        end
      end

      def layout_type(layout)
        head = "-type #{atom(layout.name)}() ::"
        fields = layout.fields.map { |field| "#{atom(field.name)} := #{field_type(field)}" }
        "#{head}\n    \#{#{fields.join(",\n      ")}}."
      end

      # The integer types the layouts' map types name, each the range of its width.
      def integer_types(layouts)
        integers = layouts.flat_map(&:fields).select { |field| %i[integer integers].include?(shape(field)) }
                          .map(&:type)
        integers.uniq(&:name).sort_by(&:name).map do |integer|
          range = if integer.signed
                    "-#{1 << (integer.bits - 1)}..#{(1 << (integer.bits - 1)) - 1}"
                  else
                    "0..#{(1 << integer.bits) - 1}"
                  end
          "-type #{atom(integer.name)}() :: #{range}."
        end
      end

      # The types whose values decode/2 checks, by name: each is an error's first element.
      def checked_types(layouts)
        checked = layouts.flat_map(&:fields).select { |field| %i[coded scalar fixed].include?(shape(field)) }
        checked.map { |field| atom(field.type.name) }.uniq.sort.tap do |names|
          clash = names & OWN_ERRORS
          raise SchemaError, "type #{clash.first} shares a name with an erx_abi_layout error" unless clash.empty?
        end
      end

      def checked_error(checked)
        return '' if checked.empty?

        "\n               | {#{checked.join("\n                  | ")},\n                  integer() | binary()}"
      end

      HELPERS = {
        'uint' => PackedEmitter::HELPERS.fetch('uint'),
        'sint' => <<~ERLANG,
          sint(Value, Bits) when is_integer(Value), Value >= -(1 bsl (Bits - 1)), Value < 1 bsl (Bits - 1) ->
              Value.
        ERLANG
        'count' => PackedEmitter::HELPERS.fetch('count'),
        'bytes' => PackedEmitter::HELPERS.fetch('bytes'),
        'binaries' => PackedEmitter::HELPERS.fetch('binaries'),
        'layouts' => <<~ERLANG,
          layouts(Layout, Values, Count) when length(Values) =:= Count ->
              << <<(encoded(Layout, Value))/binary>> || Value <- Values >>.
        ERLANG
        'coded' => <<~ERLANG,
          %% An enum or flags field's name; a value its type does not admit fails.
          coded(Type, Value) ->
              case erx_abi_enums:name(Type, Value) of
                  {ok, Name} -> Name;
                  error -> fail({Type, Value})
              end.
        ERLANG
        'scalar' => <<~ERLANG,
          %% A scalar within its range and a multiple of its step; any other fails.
          scalar(_Type, Value, Minimum, Maximum, Multiple)
            when is_integer(Value), Value >= Minimum, Value =< Maximum, Value rem Multiple =:= 0 ->
              Value;
          scalar(Type, Value, _Minimum, _Maximum, _Multiple) ->
              fail({Type, Value}).
        ERLANG
        'fixed' => <<~ERLANG,
          %% Bytes of a fixed value are that value; any other fails.
          fixed(_Type, Expected, Expected) ->
              Expected;
          fixed(Type, Bytes, _Expected) ->
              fail({Type, Bytes}).
        ERLANG
        'padding' => <<~ERLANG,
          %% Padding is zeros; any other byte fails.
          padding(Layout, Bytes) ->
              Bits = bit_size(Bytes),
              case Bytes of
                  <<0:Bits>> -> ok;
                  _ -> fail({padding, Layout})
              end.
        ERLANG
        'unnamed' => <<~ERLANG,
          %% The bits of a word that no bits range names are zeros, as padding is;
          %% any other bit fails.
          unnamed(_Layout, Word, Mask) when Word band Mask =:= 0 ->
              ok;
          unnamed(Layout, _Word, _Mask) ->
              fail({padding, Layout}).
        ERLANG
        'known' => <<~ERLANG,
          %% A map of Layout holds no key but Keys; another key fails, named.
          known(Layout, Map, Keys) ->
              case maps:keys(maps:without(Keys, Map)) of
                  [] -> ok;
                  [Key | _] -> fail({key, Layout, Key})
              end.
        ERLANG
        'bits' => <<~ERLANG
          %% A bits range's value in its word: a multiple of 1 bsl Shift whose
          %% bits shifted down fit Mask, placed at bit Low; any other fails, as
          %% C's setter refuses it.
          bits(Value, Low, Mask, Shift)
            when is_integer(Value), Value >= 0, Value band ((1 bsl Shift) - 1) =:= 0,
                 Value bsr Shift =< Mask ->
              (Value bsr Shift) bsl Low.
        ERLANG
      }.freeze

      # The helpers a field of each shape calls beyond erx_abi_packed's, whose
      # SHAPE_HELPERS names the rest; 'uint' stands for the field's checker.
      SHAPE_HELPERS = PackedEmitter::SHAPE_HELPERS.merge(coded: %w[coded], scalar: %w[scalar], fixed: %w[fixed],
                                                         bits: %w[bits]).freeze

      def helpers(layouts)
        used = layouts.flat_map(&:fields).flat_map do |field|
          SHAPE_HELPERS.fetch(shape(field)).map { |name| name == 'uint' ? checker(integer(field)) : name }
        end
        used << 'known'
        used << 'padding' if layouts.any? { |layout| !layout.padding.empty? }
        used << 'unnamed' if layouts.flat_map(&:fields).any? { |field| shape(field) == :bits && !unnamed(field).zero? }
        HELPERS.select { |name, _text| used.include?(name) }.values
      end

      def erlang(layouts)
        layouts.each { |layout| check_variables(layout) }
        names = layouts.map { |layout| atom(layout.name) }
        <<~ERLANG
          %% Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
          %% SPDX-License-Identifier: BSD-2-Clause
          %% Generated by tools/gen_abi.rb from the wire_le layouts of
          %% abi/erx_abi.txt. Do not edit this file.

          -module(erx_abi_layout).
          -moduledoc """
          The ABI's fixed wire_le layouts as typed maps (docs/design-abi.md,
          "Layouts in Erlang").

          decode/2 turns a layout's bytes into a map of its fields under their
          declared names, and encode/2 the map back into the same bytes. An
          integer field is an integer, an enum field its member's atom, a flags
          field the ordset of its bit names, an integer field with bits ranges a
          map of each range's value, a nested layout a map, an unsigned byte
          array or a bytes field a binary, and any other array a list. A value
          the layout does not admit is refused, never guessed: an enum value no
          member holds, a flags bit its type does not declare, a scalar outside
          its range, bytes that differ from their fixed value, padding that is
          not zeros, a bit of a bits field that no range names, or bytes of
          another size than the layout's.
          Sentinels, such as an unused slot of zeros, stay as their fields hold
          them: what they mean is their reader's.
          """.
          -export([decode/2, encode/2]).
          -export_type([layout/0, error/0,
                        #{names.map { |name| "#{name}/0" }.join(",\n              ")}]).

          -type layout() :: #{names.join("\n                | ")}.

          -doc """
          Why bytes are refused: {size, Layout}, not the layout's size; {padding,
          Layout}, a padding byte of Layout or a layout it embeds is not zero,
          or a bit of a bits field that no range names is set;
          {Type, Value}, a field of Type holds Value, which its type does not
          admit.
          """.
          -type error() :: {size | padding, layout()}#{checked_error(checked_types(layouts))}.

          #{integer_types(layouts).join("\n")}

          #{layouts.map { |layout| layout_type(layout) }.join("\n\n")}

          -doc """
          The map of a layout's bytes, which must be exactly the layout's size.
          A layout this module does not know is a function_clause error.
          """.
          -spec decode(layout(), binary()) -> {ok, \#{atom() => term()}} | {error, error()}.
          decode(Layout, Bytes) when is_binary(Bytes) ->
              try
                  {ok, record(Layout, Bytes)}
              catch
                  throw:{?MODULE, Error} -> {error, Error}
              end.

          -doc """
          A layout's bytes from a map holding each of its fields; a missing field
          or bits range, a value wider than its field or range or of the wrong
          length, a range's value that is not a multiple of its shift, a value
          its type does not admit, or a name its enum or flags type does not
          have, is an error exception, and so is every refusal: a key that no
          field of the layout, or no range of a bits field, names is the error
          {key, Layout, Key}, and a value a scalar or fixed type does not admit
          the error {Type, Value}, as decode/2 names them. A flags
          field may list its bit names in any order.
          """.
          -spec encode(layout(), \#{atom() => term()}) -> binary().
          encode(Layout, Fields) ->
              try
                  encoded(Layout, Fields)
              catch
                  throw:{?MODULE, Error} -> error(Error)
              end.

          #{layouts.map { |layout| encode_clause(layout) }.join(";\n")}.

          #{layouts.map { |layout| record_clause(layout) }.join(";\n")}.

          #{layouts.map { |layout| decoder_function(layout) }.join("\n\n")}

          fail(Error) ->
              throw({?MODULE, Error}).

          #{helpers(layouts).join("\n")}
        ERLANG
      end
    end
  end
end

# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'tmpdir'
require_relative 'bounded_file'
require_relative 'error'

module Erx
  # The layout of a class, structure or union of a kernel image's debug
  # information, as print and list read memory by it (docs/design-debugger.md,
  # "Walkers"): its size, and each value it holds with its offset and
  # encoding. TypeLayout.project is the one projection from LLVM's DWARF
  # dumper's text to layouts; TypeLayout.read finds the units that define a
  # name, dumps each and folds their layouts into one. The dumper's text is
  # the build's own output, read as it is written; the memory a layout reads
  # is the untrusted input, and DebugPrint reads it.
  #
  # A type is one of three values. A Scalar is one value of an encoding:
  # unsigned, signed, bool, char (only the base type char; signed char and
  # unsigned char are integers), pointer (also a reference, with the
  # qualified name of the type it points at), enum (with its enumerators by
  # value) or bytes (a float, a pointer to member, anything else). A Record
  # is a class, structure or union: its qualified name and its members at
  # their offsets, a union's all at zero. Elements are an array: its element
  # and its count in each dimension. A Member is a named member, an
  # anonymous one (name nil) or a base part, named by its class; a bit field
  # carries its Bits. Typedefs, const and volatile resolve away; static
  # members are left out, and a virtual base is refused.
  module TypeLayout
    class Refused < Error; end

    # signed says a value's bits are two's complement: a signed integer's, or
    # an enumeration's whose underlying type is signed.
    Scalar = Data.define(:encoding, :size, :enumerators, :target, :signed) do
      def initialize(encoding:, size:, enumerators: {}, target: nil, signed: false) = super
    end
    Record = Data.define(:name, :size, :members)
    Elements = Data.define(:element, :counts) do
      def size = element.size * counts.reduce(1, :*)
    end
    Member = Data.define(:name, :offset, :type, :base, :bits)
    # A bit field's first bit, counted from the low bit of the byte at its
    # member's offset, and its width.
    Bits = Data.define(:shift, :width)
    # One definition of a name: the unit (its DW_AT_name) and its layout.
    Definition = Data.define(:unit, :layout)

    # Every architecture erXos targets is 64-bit; the dumper gives a pointer no size of its own.
    POINTER_BYTES = 8
    # A word that names a type: what C++ names are made of, without spaces.
    NAME = /\A[A-Za-z_][A-Za-z0-9_:<>,*&()-]{0,255}\z/
    # A unit's dump is a few MiB; anything far past it is not the dumper's.
    DUMP_BYTES_MAX = 256 << 20
    RECORDS = %w[DW_TAG_class_type DW_TAG_structure_type DW_TAG_union_type].freeze
    SCOPES = [*RECORDS, 'DW_TAG_namespace'].freeze
    NAMED = [*RECORDS, 'DW_TAG_typedef', 'DW_TAG_enumeration_type'].freeze
    POINTERS = %w[DW_TAG_pointer_type DW_TAG_reference_type DW_TAG_rvalue_reference_type].freeze
    PARTS = %w[DW_TAG_inheritance DW_TAG_member].freeze
    # A class's static member: a variable it declares (DWARF 5), or a member it declares (DWARF 4).
    STATICS = %w[DW_TAG_variable DW_TAG_member].freeze
    QUALIFIERS = %w[DW_TAG_typedef DW_TAG_const_type DW_TAG_volatile_type DW_TAG_restrict_type DW_TAG_atomic_type].freeze
    INTEGERS = { 'DW_ATE_unsigned' => 'unsigned', 'DW_ATE_unsigned_char' => 'unsigned', 'DW_ATE_UTF' => 'unsigned',
                 'DW_ATE_signed' => 'signed', 'DW_ATE_signed_char' => 'signed', 'DW_ATE_boolean' => 'bool' }.freeze

    # One entry of the dumper's text: its tag, its attributes' text as the
    # dumper prints each inside its parentheses, its parent's offset (nil at
    # a unit) and its children's offsets.
    Entry = Data.define(:tag, :attributes, :parent, :children)
    # How a single dump lays out a class it only declares: it cannot, and refuses.
    UNDEFINED = ->(name) { raise Refused, "#{name} is only declared in the dump" }
    ENTRY = /\A0x(\h{8,16}):( +)(DW_TAG_\w+|NULL)\z/
    ATTRIBUTE = /\A +(DW_AT_\w+)\t\((.*)\)\z/

    module_function

    # The definitions of name in a unit's dump (--debug-info=UNIT
    # --show-children), each with its layout. A class the unit only declares
    # is laid out by declared, from its name; by default it is refused.
    # Refuses a name that is not a class, structure or union, and a layout
    # the dumper's text cannot give.
    def project(dump, name:, declared: UNDEFINED) = Tree.new(dump, declared: declared).definitions(name)

    # The offsets of the units that define each of names, by name, from one
    # listing of their entries with their parents (--name=PATTERN...
    # --regex --show-parents).
    def units(listing, names:)
      tree = Tree.new(listing, declared: UNDEFINED)
      names.to_h { |name| [name, tree.defining(name).map { |offset| tree.unit(offset) }.uniq] }
    end

    # The one layout of name: its definitions folded when their layouts are
    # equal, refused naming two units when they differ.
    def fold(definitions, name:)
      raise Refused, "#{name}: no definition in the image's debug information" if definitions.empty?

      first, other = definitions.uniq(&:layout).first(2)
      raise Refused, "#{name} has definitions that differ, in #{first.unit} and in #{other.unit}" if other

      first.layout
    end

    # The layout of name in the image at path, read with the toolchain's
    # llvm-dwarfdump run as subprocesses of runner (Library).
    def read(path, name:, toolchain:, runner:)
      raise Refused, "not a type name: #{name}" unless NAME.match?(name)

      Library.new(path, dumper: toolchain.program('dwarfdump'), runner: runner).layout(name)
    end

    # A name compared as typed: without its spaces.
    def bare(name) = name.delete(' ')

    # The layouts of one image's types, each read once: each unit's dump
    # once, and a class a unit only declares (clang describes a class with a
    # vtable whole only where its key function is) from the units that define
    # it. A name's units come from a listing of the dumper's, which costs a
    # pass over the whole image however many names it looks up, so the names
    # a layout needs are looked up together, one pass for each depth of
    # classes declared in one unit and defined in another.
    class Library
      def initialize(path, dumper:, runner:)
        @path = path
        @dumper = dumper
        @runner = runner
        @layouts = {}
        @trees = {}
        @units = {}
      end

      # The layout of name, typed without spaces.
      def layout(name)
        @layouts[name] ||= begin
          look_up(name)
          TypeLayout.fold(@units.fetch(name).flat_map { |unit| tree(unit).definitions(name) }, name: name)
        end
      end

      private

      # Records the units that define name and every class their definitions
      # only declare, the names of one depth in one listing. The dumper looks
      # a name up exactly by its last part where that has no character but a
      # word's or a unit's declaration gives it as the dumper spells it, and
      # otherwise alone, by a pattern that allows the spaces a typed name
      # lacks: a pattern costs a pass for each name. Tree#declared only saves
      # passes: a class it misses is looked up when its layout is asked for.
      def look_up(name)
        own = last(name)
        wanted = { name => (own if own.match?(/\A\w+\z/)) }
        until (wanted = wanted.reject { |known, _| @units.key?(known) }).empty?
          lookup = wanted.values.all? ? wanted.values.map { |exact| "--name=#{exact}" } : ["--name=#{pattern(own)}", '--regex']
          @units.merge!(TypeLayout.units(dump([@dumper, *lookup, '--show-parents', @path]), names: wanted.keys))
          wanted = wanted.keys.flat_map { |each| @units[each].flat_map { |unit| tree(unit).declared(each) } }.to_h
        end
      end

      def tree(unit)
        @trees[unit] ||= Tree.new(dump([@dumper, format('--debug-info=0x%x', unit), '--show-children', @path]), declared: method(:layout))
      end

      def dump(argv)
        Dir.mktmpdir('erx-type-layout-') do |directory|
          out = File.join(directory, 'dump')
          @runner.run(argv, name: 'type-layout-dwarfdump', deadline: 120, stdout: out)
          BoundedFile.read(out, maximum: DUMP_BYTES_MAX)
        end
      end

      # The last part of a qualified name: after its last :: outside angle brackets.
      def last(name)
        depth = 0
        cut = 0
        name.each_char.with_index do |char, at|
          depth += { '<' => 1, '>' => -1 }.fetch(char, 0)
          cut = at + 1 if depth.zero? && name[at - 1, 2] == '::' && at.positive?
        end
        name[cut..]
      end

      # The dumper's regular expression for a name typed without spaces: each
      # character literal, a letter or digit as itself and any other in a
      # bracket, with any spaces between, since the dumper's names have them
      # (Dyn_castable<Thread, Kobject>). The match is then taken exactly.
      def pattern(name) = "^#{name.chars.map { |char| char.match?(/\w/) ? char : "[#{char}]" }.join(' *')}$"
    end

    # Every type of one image from one dump of its whole debug information,
    # parsed once: for a build step that needs many types and the inheritance
    # of every class (the walkers), where Library's dumps of single units
    # would cost more. A class one unit only declares comes from the units
    # that define it, in the same text.
    class Image
      def initialize(path, dumper:, runner:)
        @layouts = {}
        text = Dir.mktmpdir('erx-type-layout-') do |directory|
          out = File.join(directory, 'dump')
          runner.run([dumper, '--debug-info', '--show-children', path], name: 'type-layout-dwarfdump', deadline: 300, stdout: out)
          BoundedFile.read(out, maximum: DUMP_BYTES_MAX)
        end
        @tree = Tree.new(text, declared: method(:layout))
      end

      # The one layout of a class, structure or union, typed without spaces.
      def layout(name) = @layouts[name] ||= TypeLayout.fold(@tree.definitions(name), name: name)

      # The one layout of any type name names.
      def type(name) = TypeLayout.fold(@tree.types(name), name: name)

      # The one layout of the type of name's static member member.
      def static_member(name, member) = TypeLayout.fold(@tree.static_member(name, member), name: "#{name}::#{member}")

      def derived(base) = @tree.derived(base)
      
      # The value of the enumerator name of an enumeration scope declares, an
      # anonymous one included (Fiasco's Context_base::Size), the same in
      # every definition of scope.
      def constant(scope, name)
        values = @tree.constants(scope, name).uniq
        raise Refused, "#{scope} declares no enumerator #{name}" if values.empty?
        raise Refused, "#{scope}::#{name} has #{values.size} values: #{values.join(' and ')}" if values.size > 1
      
        values.first
      end
    end

    # The entries of a dumper's text by offset, and the layouts they give.
    class Tree
      def initialize(text, declared:)
        @declared = declared
        @entries = {}
        @types = {}
        stack = []
        text.each_line(chomp: true) do |line|
          if (match = ENTRY.match(line))
            depth = (match[2].size - 1) / 2
            stack = stack.first(depth)
            entry = enter(match[1].hex, match[3], stack.last) unless match[3] == 'NULL'
            stack << entry
          elsif (match = ATTRIBUTE.match(line)) && stack.last
            @entries.fetch(stack.last).attributes[match[1]] = match[2]
          end
        end
      end

      # The definitions of name in the text, each with its layout.
      def definitions(name)
        types(name).each { |each| raise Refused, "#{name} is not a class, structure or union" unless each.layout.is_a?(Record) }
      end

      # The definitions of name of any type, each with its layout.
      def types(name) = defining(name).map { |offset| Definition.new(unit: unit_name(offset), layout: type(offset)) }

      # The definitions of the type of name's static member member, a
      # variable each definition of name declares.
      def static_member(name, member)
        defining(name).filter_map do |offset|
          found = fetch(offset).children.find { |child| STATICS.include?(fetch(child).tag) && string(fetch(child), 'DW_AT_name') == member }
          found && Definition.new(unit: unit_name(offset), layout: type(reference(fetch(found))))
        end
      end

      # The qualified names, typed without spaces, of the classes the text
      # defines that derive from base, directly or through other classes, by
      # the inheritance entries of every definition.
      def derived(base)
        bases = @entries.each_value.select { |entry| entry.tag == 'DW_TAG_inheritance' && !fetch(entry.parent).attributes.key?('DW_AT_declaration') }
                        .group_by { |entry| bare_name(reference(entry)) }
                        .transform_values { |entries| entries.filter_map { |entry| bare_name(entry.parent) }.uniq }
        found = []
        pending = [base]
        until pending.empty?
          bases.fetch(pending.shift, []).reject { |name| found.include?(name) }.each do |name|
            found << name
            pending << name
          end
        end
        found
      end

      # The values of every enumerator name of an enumeration that a
      # definition of scope declares.
      def constants(scope, name)
        defining(scope).flat_map { |offset| fetch(offset).children.map { |child| fetch(child) } }
                       .select { |child| child.tag == 'DW_TAG_enumeration_type' }
                       .flat_map { |enumeration| enumeration.children.map { |child| fetch(child) } }
                       .select { |child| child.tag == 'DW_TAG_enumerator' && string(child, 'DW_AT_name') == name }
                       .map { |child| number(child, 'DW_AT_const_value') }
      end
      
      # The offsets of the entries that define name: a class, structure,
      # union or typedef of that qualified name that is not a declaration.
      # The text's every definition is indexed by name once, when the first
      # name is asked for.
      def defining(name)
        @defining ||= @entries.keys.select { |offset| NAMED.include?(fetch(offset).tag) && !fetch(offset).attributes.key?('DW_AT_declaration') }
                              .group_by { |offset| qualified(offset)&.then { |found| TypeLayout.bare(found) } }.transform_values(&:freeze)
        @defining.fetch(name, [])
      end

      # The offset of the unit an entry lies in, and that unit's name.
      def unit(offset) = (parent = fetch(offset).parent) ? unit(parent) : offset
      def unit_name(offset) = string(fetch(unit(offset)), 'DW_AT_name')

      # The classes this unit only declares that the layouts of name's
      # definitions reach through bases, members, arrays, typedefs and
      # qualifiers, as resolve does: each its qualified name typed without
      # spaces and its own name as the dumper spells it.
      def declared(name)
        seen = {}
        pending = [*defining(name)]
        found = []
        until pending.empty?
          offset = pending.pop
          next if seen.key?(offset)

          seen[offset] = true
          entry = fetch(offset)
          case entry.tag
          when *RECORDS
            next found << [TypeLayout.bare(named(offset)), string(entry, 'DW_AT_name')] if entry.attributes.key?('DW_AT_declaration')

            pending.concat(entry.children.map { |child| fetch(child) }.select { |child| PARTS.include?(child.tag) && !child.attributes.key?('DW_AT_declaration') }
                                .map { |child| reference(child) })
          when *QUALIFIERS, 'DW_TAG_array_type' then pending << reference(entry) if entry.attributes.key?('DW_AT_type')
          end
        end
        found
      end

      # The type the entry at offset gives, once per entry.
      def type(offset) = @types[offset] ||= resolve(offset)

      private

      # An entry once: a listing prints a parent again before each of its
      # matching children, and the first printing records the child.
      def enter(offset, tag, parent)
        return offset if @entries.key?(offset)

        @entries[parent].children << offset if parent
        @entries[offset] = Entry.new(tag: tag, attributes: {}, parent: parent, children: [])
        offset
      end

      def fetch(offset) = @entries.fetch(offset) { raise Refused, format("the dump holds no entry at 0x%08x", offset) }

      def resolve(offset)
        entry = fetch(offset)
        case entry.tag
        when *QUALIFIERS then type(reference(entry))
        when 'DW_TAG_base_type' then base(entry)
        when *POINTERS then Scalar.new(encoding: 'pointer', size: number(entry, 'DW_AT_byte_size') || POINTER_BYTES, target: target(entry))
        when 'DW_TAG_ptr_to_member_type' then Scalar.new(encoding: 'bytes', size: member_pointer_size(entry))
        when 'DW_TAG_enumeration_type' then enumeration(entry)
        when *RECORDS then record(offset, entry)
        when 'DW_TAG_array_type' then elements(entry)
        else Scalar.new(encoding: 'bytes', size: size(entry))
        end
      end

      def base(entry)
        encoding = string(entry, 'DW_AT_name') == 'char' ? 'char' : INTEGERS.fetch(word(entry, 'DW_AT_encoding'), 'bytes')
        Scalar.new(encoding: encoding, size: size(entry), signed: encoding == 'signed')
      end

      # A pointer to a data member is one offset; to a member function, an
      # address and an adjustment (the Itanium C++ ABI's "Member Pointers").
      def member_pointer_size(entry)
        pointee = fetch(reference(entry))
        pointee.tag == 'DW_TAG_subroutine_type' ? 2 * POINTER_BYTES : POINTER_BYTES
      end

      # The enumerators' names by their value's bits at the enumeration's
      # size, so a negative one matches the bytes memory holds; names that
      # share a value in the order the enumeration declares them.
      def enumeration(entry)
        size = size(entry)
        enumerators = entry.children.map { |child| fetch(child) }.select { |child| child.tag == 'DW_TAG_enumerator' }
                           .group_by { |child| number(child, 'DW_AT_const_value') & ((1 << (8 * size)) - 1) }
                           .transform_values { |children| children.map { |child| string(child, 'DW_AT_name') }.freeze }
        signed = entry.attributes.key?('DW_AT_type') && type(reference(entry)).signed
        Scalar.new(encoding: 'enum', size: size, enumerators: enumerators.freeze, signed: signed)
      end

      def record(offset, entry)
        return @declared.call(TypeLayout.bare(named(offset))) if entry.attributes.key?('DW_AT_declaration')

        members = entry.children.map { |child| fetch(child) }.filter_map do |child|
          case child.tag
          when 'DW_TAG_inheritance' then base_part(child)
          when 'DW_TAG_member' then member(child) unless child.attributes.key?('DW_AT_declaration')
          end
        end
        Record.new(name: qualified(offset), size: size(entry), members: members.freeze)
      end

      def base_part(entry)
        part = reference(entry)
        raise Refused, "#{named(part)} is a virtual base, which print does not lay out" if entry.attributes.key?('DW_AT_virtuality')

        Member.new(name: TypeLayout.bare(named(part)), offset: location(entry), type: type(part), base: true, bits: nil)
      end

      # A member at its byte offset; a bit field at the byte its first bit
      # lies in, with its shift in that byte and its width.
      def member(entry)
        width = number(entry, 'DW_AT_bit_size')
        bit = width && (number(entry, 'DW_AT_data_bit_offset') || raise(Refused, "bit field #{string(entry, 'DW_AT_name')} has no data bit offset"))
        Member.new(name: string(entry, 'DW_AT_name'), offset: bit ? bit / 8 : location(entry), type: type(reference(entry)),
                   base: false, bits: bit && Bits.new(shift: bit % 8, width: width))
      end

      def elements(entry)
        counts = entry.children.map { |child| fetch(child) }.select { |child| child.tag == 'DW_TAG_subrange_type' }.map do |range|
          number(range, 'DW_AT_count') || number(range, 'DW_AT_upper_bound')&.then { |upper| upper - (number(range, 'DW_AT_lower_bound') || 0) + 1 } || 0
        end
        Elements.new(element: type(reference(entry)), counts: counts.freeze)
      end

      # The qualified name of what a pointer points at, its typedefs and
      # qualifiers resolved; nil for void.
      def target(entry)
        offset = entry.attributes.key?('DW_AT_type') ? reference(entry) : nil
        offset = reference(fetch(offset)) while offset && QUALIFIERS.include?(fetch(offset).tag) && fetch(offset).attributes.key?('DW_AT_type')
        offset && !QUALIFIERS.include?(fetch(offset).tag) ? qualified(offset) : nil
      end

      # A name with the namespaces and classes around it, joined by ::; nil
      # for an anonymous type.
      def qualified(offset)
        entry = fetch(offset)
        own = string(entry, 'DW_AT_name')
        return nil if own.nil? && entry.tag != 'DW_TAG_namespace'

        scope = entry.parent && SCOPES.include?(fetch(entry.parent).tag) ? qualified(entry.parent) : nil
        [scope, own || '(anonymous namespace)'].compact.join('::')
      end

      # The qualified name of a type that must have one: a class a unit only
      # declares, looked up by it, and a base part, shown by it.
      def bare_name(offset) = qualified(offset)&.then { |found| TypeLayout.bare(found) }
      def named(offset) = qualified(offset) || raise(Refused, format('the %s at 0x%08x has no name', fetch(offset).tag, offset))

      def size(entry) = number(entry, 'DW_AT_byte_size') || raise(Refused, "#{entry.tag} has no size")
      def location(entry) = number(entry, 'DW_AT_data_member_location') || 0
      def reference(entry) = /\A0x(\h+)/.match(entry.attributes.fetch('DW_AT_type', ''))&.then { |match| match[1].hex } ||
                             raise(Refused, "#{entry.tag} names no type")
      def string(entry, name) = entry.attributes[name]&.then { |text| /\A"(.*)"\z/.match(text)&.[](1) }
      def word(entry, name) = entry.attributes[name]

      # A constant the dumper prints in hexadecimal after 0x, or in decimal.
      def number(entry, name)
        text = entry.attributes[name] or return nil
        case text
        when /\A0x(\h+)\z/ then Regexp.last_match(1).hex
        when /\A-?\d+\z/ then Integer(text, 10)
        else raise Refused, "#{name} of #{entry.tag} is #{text}, not a constant"
        end
      end
    end
  end
end

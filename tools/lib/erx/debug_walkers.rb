# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'digest'
require 'fileutils'
require_relative 'build_memo'
require_relative 'debug_print'
require_relative 'error'
require_relative 'generated'
require_relative 'generated_abi'
require_relative 'generated_abi_inspection'
require_relative 'type_layout'

module Erx
  # The walkers of a kernel image (docs/design-debugger.md, "Walkers"):
  # declarations of where an inspection kind's rows lie in the kernel's
  # memory and which field holds each attribute, read from a walker file
  # (fiasco/erx_walkers.txt), checked against the inspection schema and the
  # image's debug information, and written resolved, each field with its
  # offset, size and encoding, as the debug bundle's one type file. The walker
  # file is erXos's own; the debug information is the build's.
  #
  # A walker file is lines of words, a # starting a comment. A walk is a
  # `walk KIND` line and the lines after it, each once except `only` and
  # `attr`:
  #
  #   from symbol CLASS::MEMBER   the list object, a static member of CLASS
  #   step list TYPE.LINK         the pointer to the next row, in TYPE's part
  #   base CLASS                  the class every row's class derives from
  #   only CLASS                  a class whose objects are rows
  #   bound N                     the most rows the walk reads
  #   id TYPE.FIELD               the row's identifier
  #   attr KEY REPORTER TYPE.FIELD flags ENUM
  #   context TYPE.FIELD LAYOUT stack CLASS::NAME
  #                               where a thread's saved registers lie
  #
  # A walk has at most one context line. LAYOUT is one of LAYOUTS: switch_stack,
  # a pointer to the stack a switched-out thread left at its last switch, the
  # continuation address at it and the frame pointer eight bytes above
  # (Fiasco's Context._kernel_sp; docs/design-debugger.md, "A thread's registers").
  # CLASS::NAME is the enumerator that gives a thread's stack its size: the
  # stack is the block of that many bytes, a power of two, aligned to its
  # size, that holds the thread (Fiasco's Context_base::Size, context_of).
  #
  # A field is TYPE.PATH: a path as print and list take one (DebugPrint.field)
  # in TYPE, a class that is a part of every `only` class once.
  module DebugWalkers
    class Refused < Error; end

    # Fiasco's kernel's walker file, and the bundle's type file it resolves to.
    SOURCE = 'fiasco/erx_walkers.txt'
    RESOLVED = 'walkers.txt'
    BOUND_MAX = 65_536
    SWITCH_STACK = 'switch_stack'
    LAYOUTS = [SWITCH_STACK].freeze
    INSPECTION = 'abi/inspection.txt'
    # The tree this generator is part of, whose inspection schema it checks against.
    TREE = File.expand_path('../../..', __dir__)
    MEMO_STEP = 'debug-walkers'
    CLASS = /\A[A-Za-z_][A-Za-z0-9_:<>,]*\z/
    INSPECTION_KINDS = ABI::Generated::Inspection::KINDS
    # The kernel records one word for each only class, in a table this long
    # (erx_debug_walkers, abi/kernel.txt).
    CLASSES_MAX = ABI::Generated::CODEC.constant('debug_walker_classes')

    Line = Data.define(:number, :words)
    Walk = Data.define(:kind, :line, :lines)
    # A field resolved in its TYPE: where it lies and how its value reads;
    # bits is a bit field's TypeLayout::Bits, nil for a whole value.
    Field = Data.define(:type, :path, :offset, :size, :encoding, :bits) do
      # The bytes the value occupies from offset: a bit field's, as print reads them.
      def length = bits ? (bits.shift + bits.width).ceildiv(8) : size
    end

    # The resolved file read back (docs/design-debugger.md, "The resolved
    # file"): a class of the rows with its size and the offset in it of each
    # TYPE; an attribute with its flags as [value, name] pairs; the saved
    # context with its layout and the size of a thread's stack; and a walk.
    Only = Data.define(:name, :size, :parts)
    Attribute = Data.define(:key, :reporter, :field, :flags)
    Context = Data.define(:field, :layout, :stack)
    Resolved = Data.define(:kind, :symbol, :head, :type, :link, :node, :only, :bound, :id, :context, :attributes)

    module_function

    # The walks of a walker file's text, each with its lines by keyword;
    # refuses a line out of place, at its number.
    def parse(text, source:)
      walks = []
      text.each_line.with_index(1) do |raw, number|
        words = raw.sub(/#.*/, '').split
        next if words.empty?

        line = Line.new(number: number, words: words.freeze)
        if words.first == 'walk'
          refuse(source, line, 'a walk line is `walk KIND`') unless words.size == 2
          walks << Walk.new(kind: words[1], line: line, lines: Hash.new { |hash, key| hash[key] = [] })
        else
          refuse(source, line, "#{words.first} before any walk line") if walks.empty?
          walks.last.lines[words.first] << line
        end
      end
      walks
    end

    # The resolved text of the walker file at source (its text, text) over
    # image (TypeLayout::Image), refused at the line that does not resolve.
    def resolve(text, source:, image:)
      walks = parse(text, source: source)
      walks.group_by(&:kind).each_value { |same| refuse(source, same[1].line, "a second walk of #{same[1].kind}") if same.size > 1 }
      header = "# Generated by tools/lib/erx/debug_walkers.rb from #{shown_source(source)} and the kernel's debug information.\n"
      header + walks.map { |walk| Resolver.new(walk, source: source, image: image).text }.join
    end

    # The bundle's type file at output for the image with debug information
    # debug, from the walker file at source: copied from root's memo when the
    # image, the walker file, the inspection schema, the running tools'
    # code and the dumper are those of a run it kept, and resolved and kept
    # otherwise. The code is every Ruby file of the tools library
    # (Generated::CODE), which holds the generator, the type reader and the
    # emitter of the inspection table it checks against. inspection and code
    # are the tree's own; a test names others to see each one in the key.
    def write(root:, source:, debug:, output:, toolchain:, runner:, inspection: File.join(TREE, INSPECTION), code: Generated::CODE)
      dumper = toolchain.program('dwarfdump')
      memo = BuildMemo.new(root: root)
      key = BuildMemo.key({ 'image' => Digest::SHA256.file(debug).hexdigest, 'dumper' => BuildMemo.program_identity(dumper),
                            'walkers' => Digest::SHA256.file(source).hexdigest, 'source' => shown_source(source),
                            'inspection' => Digest::SHA256.file(inspection).hexdigest, 'code' => code })
      return output if memo.restore(MEMO_STEP, key: key, outputs: [output])

      text = File.read(source)
      image = parse(text, source: source).empty? ? nil : TypeLayout::Image.new(debug, dumper: dumper, runner: runner)
      File.write(output, resolve(text, source: source, image: image))
      memo.store(MEMO_STEP, key: key, outputs: [output])
      output
    end

    # The Resolved walks of a resolved file's text, by kind: the one reader
    # of what resolve writes. The file is the build's own output, so a line
    # of another shape means a bundle from another generator, refused
    # naming the line.
    def read(text)
      walks = {}
      open = nil
      text.each_line.with_index(1) do |raw, number|
        words = raw.sub(/#.*/, '').split
        next if words.empty?

        if open && words == ['end']
          walks[open.fetch(:kind)] = closed(open, number)
          open = nil
        else
          open = begin
            read_line(open, words)
          rescue ArgumentError, NoMatchingPatternError
            nil
          end
          raise Refused, "#{RESOLVED}:#{number}: `#{words.join(' ')}` is not a resolved walker line; take the bundle again" unless open
        end
      end
      raise Refused, "#{RESOLVED}: the last walk has no end line; take the bundle again" if open

      walks
    end

    # The open walk (a hash of its lines so far) with words added, or nil
    # for words of no known shape.
    def read_line(open, words)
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
      in [_, ['id', *words]] then open.merge(id: resolved_field(words))
      in [_, ['context', *words, layout, 'stack', stack]] if LAYOUTS.include?(layout)
        open.merge(context: Context.new(field: resolved_field(words), layout: layout, stack: decimal(stack)))
      in [_, ['attr', key, reporter, *words, 'flags', enum]]
        open.merge(attributes: [*open[:attributes], Attribute.new(key: key, reporter: reporter, field: resolved_field(words), flags: enum)])
      in [_, ['flag', enum, value, name]] then open.merge(flags: open[:flags].merge(enum => [*open[:flags][enum], [Integer(value, 16), name]]))
      else nil
      end
    end
    private_class_method :read_line

    def closed(open, number)
      missing = %i[symbol type bound id].reject { |key| open.key?(key) }
      raise Refused, "#{RESOLVED}:#{number}: the walk of #{open[:kind]} has no #{missing.join(', ')}; take the bundle again" unless missing.empty?
      raise Refused, "#{RESOLVED}:#{number}: the walk of #{open[:kind]} keeps no class; take the bundle again" if open[:only].empty?
      types = [open[:type], open[:id].type, *open[:context]&.field&.type, *open[:attributes].map { |each| each.field.type }]
      open[:only].each_value do |only|
        lacking = types - only.parts.keys
        raise Refused, "#{RESOLVED}:#{number}: #{only.name} gives no offset of #{lacking.join(', ')}; take the bundle again" unless lacking.empty?
      end

      flags = open.delete(:flags)
      Resolved.new(**open, attributes: open[:attributes].map { |each| each.with(flags: flags.fetch(each.flags, []).freeze) })
    end
    private_class_method :closed

    def decimal(word) = Integer(word, 10)
    private_class_method :decimal

    def resolved_field(words)
      case words
      in [name, offset, size, encoding]
        type, path = name.split('.', 2)
        Field.new(type: type, path: path, offset: decimal(offset), size: decimal(size), encoding: encoding, bits: nil)
      in [name, offset, size, encoding, 'bits', shift, width]
        resolved_field([name, offset, size, encoding]).with(bits: TypeLayout::Bits.new(shift: decimal(shift), width: decimal(width)))
      end
    end
    private_class_method :resolved_field

    def refuse(source, line, why) = raise(Refused, "#{source}:#{line.number}: #{why}")

    # The walker file's name as the resolved file's header gives it: its
    # path in the tree, so no host path reaches the bundle.
    def shown_source(source)
      path = File.expand_path(source)
      path.start_with?("#{TREE}/") ? path.delete_prefix("#{TREE}/") : File.basename(path)
    end

    # One walk's resolution: every line's shape checked once, up front, so
    # the steps after it destructure words freely; then each line resolved
    # and written in a fixed order.
    class Resolver
      # Each line's shape: a lowercase word is itself, an uppercase one any word.
      SHAPES = { 'from' => 'from symbol CLASS::MEMBER', 'step' => 'step list TYPE.FIELD', 'base' => 'base CLASS',
                 'only' => 'only CLASS', 'bound' => 'bound N', 'id' => 'id TYPE.FIELD',
                 'attr' => 'attr KEY REPORTER TYPE.FIELD flags ENUM', 'context' => 'context TYPE.FIELD LAYOUT stack CLASS::NAME' }.transform_values(&:split).freeze
      ONCE = %w[from step base bound id].freeze

      def initialize(walk, source:, image:)
        @walk = walk
        @source = source
        @image = image
        @attributes = INSPECTION_KINDS.fetch(walk.kind) { refuse(walk.line, "#{walk.kind} is not a kind abi/inspection.txt declares") }
        walk.lines.each do |word, lines|
          shape = SHAPES.fetch(word) { refuse(lines.first, "#{word} is not a walker line") }
          lines.each { |line| refuse(line, "expected `#{shape.join(' ')}`") unless shaped?(line.words, shape) }
        end
        ONCE.each do |word|
          refuse(walk.line, "the walk of #{walk.kind} has no #{word} line") if walk.lines[word].empty?
          refuse(walk.lines[word][1], "a second #{word} line") if walk.lines[word].size > 1
        end
        refuse(walk.line, "the walk of #{walk.kind} has no only line") if walk.lines['only'].empty?
        past = walk.lines['only'][CLASSES_MAX]
        refuse(past, "only line #{CLASSES_MAX + 1}, past debug_walker_classes #{CLASSES_MAX}") if past
        refuse(walk.lines['context'][1], 'a second context line') if walk.lines['context'].size > 1
        walk.lines['attr'].group_by { |line| line.words[1] }.each_value do |lines|
          refuse(lines[1], "a second attr #{lines[1].words[1]} line") if lines.size > 1
        end
      end

      def text
        step, target, node = link
        lines = ["walk #{@walk.kind}", head(step, target), "step list #{step.type}.#{step.path} link #{step.offset} node #{node}", "base #{base}",
                 *only, "bound #{bound}", "id #{shown(id)}", *context, *attributes, 'end']
        "#{lines.join("\n")}\n"
      end

      private

      def one(word) = @walk.lines[word].first

      def refuse(line, why) = DebugWalkers.refuse(@source, line, why)

      # Runs block, refusing at line whatever the image refuses.
      def at(line)
        yield
      rescue TypeLayout::Refused, DebugPrint::Refused => e
        refuse(line, e.message)
      end

      # The field TYPE.PATH names, in TYPE's layout.
      def field(line, text)
        type, path = text.split('.', 2)
        refuse(line, "#{text} is not TYPE.FIELD") unless path && CLASS.match?(type)
        at(line) do
          layout = @image.layout(type)
          value = DebugPrint.field(DebugPrint.values(layout), name: type, field: path)
          Field.new(type: type, path: path, offset: value.offset, size: value.type.size, encoding: value.type.encoding, bits: value.bits)
        end
      end

      # The link, a pointer field, with the type it points at and the offset
      # in TYPE of the part of that type that encloses it (DebugPrint.link,
      # as `list` finds it).
      def link
        line = one('step')
        found = field(line, line.words[2])
        value, node = at(line) { DebugPrint.link(DebugPrint.values(@image.layout(found.type)), name: found.type, field: found.path) }
        [found, value.type.target, node]
      end

      # The list object's head: the one part of the symbol's object of
      # target, the type the link points at.
      def head(step, target)
        line = one('from')
        symbol = line.words[2]
        name, _, member = symbol.rpartition('::')
        refuse(line, "#{symbol} is not CLASS::MEMBER") unless CLASS.match?(name) && member.match?(/\A\w+\z/)
        parts = at(line) { DebugPrint.values(@image.static_member(name, member)) }.flat_map(&:parts)
                .select { |part| part.name && part.name == target }.uniq
        refuse(line, "#{symbol} holds no #{target} for #{step.type}.#{step.path} to start from") if parts.empty?
        refuse(line, "#{symbol} holds #{parts.size} parts of #{target}, at #{parts.map(&:offset).join(' and ')}: which is the head is not given") if parts.size > 1
        "from symbol #{symbol} head #{parts.first.offset}"
      end

      def shaped?(words, shape) = words.size == shape.size && shape.zip(words).all? { |want, word| want.match?(/[A-Z]/) || want == word }

      # The base, after checking that every class the image defines that
      # derives from it is an only class, and every only class derives from it.
      def base
        line = one('base')
        refuse(line, "#{line.words[1]} is not a class name") unless CLASS.match?(line.words[1])
        name = line.words[1]
        derived = at(line) { @image.derived(name) }
        listed = @walk.lines['only'].map { |each| each.words[1] }
        (derived - listed).each { |missing| refuse(line, "#{missing} derives from #{name} and no only line names it") }
        @walk.lines['only'].each { |each| refuse(each, "#{each.words[1]} does not derive from #{name}") unless derived.include?(each.words[1]) }
        name
      end

      # Each only class with its size and the offset in it of each TYPE a field names.
      def only
        types = [one('step').words[2], one('id').words[1], *@walk.lines['context'].map { |each| each.words[1] },
                 *@walk.lines['attr'].map { |each| each.words[3] }].map { |each| each.split('.').first }.uniq
        @walk.lines['only'].map do |line|
          layout = at(line) { @image.layout(line.words[1]) }
          parts = DebugPrint.values(layout).flat_map(&:parts)
          offsets = types.map do |type|
            found = parts.select { |part| part.name && TypeLayout.bare(part.name) == type }.uniq
            refuse(line, "#{type} is a part of #{line.words[1]} #{found.size} times") unless found.size == 1
            "#{type} #{found.first.offset}"
          end
          "only #{line.words[1]} size #{layout.size} #{offsets.join(' ')}"
        end
      end

      def bound
        line = one('bound')
        number = line.words[1]
        refuse(line, "a bound is a number from 1 to #{BOUND_MAX}") unless number.match?(/\A[1-9]\d*\z/) && Integer(number, 10) <= BOUND_MAX
        number
      end

      def id
        line = one('id')
        found = field(line, line.words[1])
        refuse(line, "#{line.words[1]} is #{found.encoding}, not an unsigned integer") unless found.encoding == 'unsigned' && !found.bits
        found
      end

      # The context line, if the walk has one: a pointer field, its layout
      # and the size of a thread's stack.
      def context
        @walk.lines['context'].map do |line|
          _, text, layout, _, constant = line.words
          refuse(line, "#{layout} is not a context layout: #{LAYOUTS.join(', ')}") unless LAYOUTS.include?(layout)
          found = field(line, text)
          refuse(line, "#{text} is #{found.encoding}, not a pointer to a saved stack") unless found.encoding == 'pointer'
          scope, _, name = constant.rpartition('::')
          refuse(line, "#{constant} is not CLASS::NAME") unless CLASS.match?(scope) && name.match?(/\A\w+\z/)
          stack = at(line) { @image.constant(scope, name) }
          refuse(line, "#{constant} is #{stack}, not a power of two") unless stack.positive? && (stack & (stack - 1)).zero?
          "context #{shown(found)} #{layout} stack #{stack}"
        end
      end

      # Each attribute with its field, and for flags each single-bit
      # enumerator of its enumeration by value.
      def attributes
        @walk.lines['attr'].flat_map do |line|
          key, reporter, text, _, enum = line.words.drop(1)
          declared = @attributes.find { |attribute| attribute.fetch(:key) == key } ||
                     refuse(line, "#{key} is not an attribute of #{@walk.kind} in abi/inspection.txt")
          refuse(line, "#{reporter} does not report #{@walk.kind} #{key}") unless declared.fetch(:reporters).include?(reporter)
          found = field(line, text)
          refuse(line, "#{text} is #{found.encoding}, which holds no flags") unless %w[unsigned enum].include?(found.encoding)
          enumeration = at(line) { @image.type(enum) }
          refuse(line, "#{enum} is not an enumeration") unless enumeration.is_a?(TypeLayout::Scalar) && enumeration.encoding == 'enum'
          flags = enumeration.enumerators.select { |value, _| value.positive? && (value & (value - 1)).zero? }.sort
          ["attr #{key} #{reporter} #{shown(found)} flags #{enum}", *flags.flat_map { |value, names| names.map { |each| format('flag %s 0x%x %s', enum, value, each) } }]
        end
      end

      def shown(found)
        bits = found.bits ? " bits #{found.bits.shift} #{found.bits.width}" : ''
        "#{found.type}.#{found.path} #{found.offset} #{found.size} #{found.encoding}#{bits}"
      end
    end
  end
end

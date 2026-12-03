# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require_relative 'abi_source'

module Erx
  module ABI
    # One command of the debugger (docs/design-debugger.md, "Commands"): the
    # words it is typed as, FreeBSD ddb's name for it where that differs or
    # nil, the unit letters it takes after a slash (x's bhlg) or nil, its
    # arguments as help shows them, what it needs of a target (a key of
    # DebugCommands::NEEDS), what it reads of the build beyond the kernel's own
    # image (a key of DebugCommands::BUILDS), whether a held machine's prompt
    # has it, and its help text. The tool's table is every row, the kernel's
    # the prompt's.
    DebugCommand = Struct.new(:name, :ddb, :units, :arguments, :need, :build, :prompt, :help,
                              keyword_init: true) do
      # The most arguments it takes: each word of its arguments is one.
      def arity = arguments.size

      # What it needs, in the words a refusal and help say.
      def need_words = DebugCommands::NEEDS.fetch(need)

      # Its line of help, which the tool's help and the prompt's print alike.
      def help_line
        usage = ["#{name}#{"[/#{units}]" if units}", *arguments].join(' ')
        "#{usage}: #{help}#{" (also #{ddb})" if ddb}; needs #{need_words}"
      end
    end

    # The command rows of abi/kernel.txt, one line each:
    #
    #   command NAME NEED BUILD PLACE DDB ARGUMENTS HELP
    #
    # NAME and DDB are one or two lower-case words, quoted when two, DDB - for
    # none; NEED is a key of NEEDS and BUILD of BUILDS; PLACE is prompt for a
    # row the held machine's prompt has as well as the tool, tool for the
    # tool's alone; ARGUMENTS is - or the words help shows, one space apart
    # and quoted when more than one, the first of which may be [/LETTERS], the
    # unit letters typed after the name and a slash; HELP is quoted printable
    # ASCII. QUOTED_COLUMNS are the columns that may be quoted.
    module DebugCommands
      # What a command can need of a target, a closed set, each with its words.
      NEEDS = { 'nothing' => 'nothing', 'cpus' => 'CPUs', 'memory' => 'memory', 'control' => 'control',
                'time' => 'time', 'held' => 'a held board' }.freeze
      # The needs a held machine's prompt can serve: it neither controls the
      # machine nor moves it in time.
      PROMPT_NEEDS = %w[nothing cpus memory held].freeze
      # The most a command reads of the build beyond the kernel's own image for
      # the lines it prints with -n, a closed set, each with its words: nothing,
      # the kernel symbol table the boot image carries beside the kernel, or the
      # debug bundle's types, walkers, source lines and other images, which only
      # the host has.
      BUILDS = { 'nothing' => 'nothing', 'symbols' => 'the kernel symbol table',
                 'bundle' => 'the debug bundle' }.freeze
      # What of the build a held machine's prompt can read: the kernel's own
      # image and the symbol table beside it, nothing of the bundle.
      PROMPT_BUILDS = %w[nothing symbols].freeze
      PLACES = %w[prompt tool].freeze
      # The columns of a row, after the word command, that may be quoted: NAME,
      # DDB, ARGUMENTS and HELP, which hold spaces.
      QUOTED_COLUMNS = [0, 4, 5, 6].freeze
      NAME = /\A[a-z]+(?: [a-z]+)?\z/
      UNITS = %r{\A\[/([a-z]+)\]\z}
      # An argument as help shows it, inside brackets when it may be left out:
      # an upper-case name, with an optional ,NAME after it (x's
      # ADDRESS[,COUNT]), or a choice of lower-case words (read|write|access).
      ARGUMENT = /\A(?:[A-Z]+(?:\[,[A-Z]+\])?|[a-z]+(?:\|[a-z]+)+)\z/
      HELP = /\A[ -~]+\z/

      module_function

      # The rows in name order; a refusal at the second row that answers to a
      # name an earlier row answers to, or at the first row that breaks a rule.
      def validate(by_kind)
        seen = {}
        by_kind.fetch('command', []).map do |declaration|
          command = row(declaration)
          [command.name, command.ddb].compact.each do |name|
            declaration.fail!("duplicate command name #{name}") if seen.key?(name)
            seen[name] = true
          end
          command.freeze
        end.sort_by(&:name).freeze
      end

      def row(declaration)
        declaration.fail!('command does not take members') unless declaration.members.empty?
        name, need, build, place, ddb, arguments, help, *rest = declaration.args
        declaration.fail!('expected command NAME NEED BUILD PLACE DDB ARGUMENTS HELP') unless help && rest.empty?
        name = name_of(name, declaration)
        declaration.fail!("unknown need #{need}: one of #{NEEDS.keys.join(', ')}") unless NEEDS.key?(need)
        declaration.fail!("unknown build #{build}: one of #{BUILDS.keys.join(', ')}") unless BUILDS.key?(build)
        declaration.fail!("unknown place #{place}: prompt or tool") unless PLACES.include?(place)
        prompt = place == 'prompt'
        if prompt && !PROMPT_NEEDS.include?(need)
          declaration.fail!("the prompt cannot serve #{name}, which needs #{NEEDS.fetch(need)}")
        end
        if prompt && !PROMPT_BUILDS.include?(build)
          declaration.fail!("the prompt cannot serve #{name}, which reads #{BUILDS.fetch(build)}")
        end
        declaration.fail!("invalid help text #{help.inspect}") unless help.match?(HELP)
        units, words = argument_words(arguments, declaration)
        DebugCommand.new(name: name, ddb: ddb == '-' ? nil : name_of(ddb, declaration), units: units,
                         arguments: words, need: need.freeze, build: build.freeze, prompt: prompt,
                         help: help.freeze)
      end

      def name_of(value, declaration)
        declaration.fail!("invalid command name #{value.inspect}") unless value.match?(NAME)
        value.freeze
      end

      # The unit letters, or nil, and the argument words after them.
      def argument_words(value, declaration)
        return [nil, [].freeze] if value == '-'

        words = value.split(/ /, -1)
        declaration.fail!("arguments #{value.inspect} are not words one space apart") if words.empty? || words.include?('')
        units = UNITS.match(words.first)&.[](1)
        words = words.drop(1) if units
        words.each do |word|
          optional = word.start_with?('[') && word.end_with?(']')
          declaration.fail!("invalid argument #{word.inspect}") unless (optional ? word[1...-1] : word).match?(ARGUMENT)
        end
        [units&.freeze, words.map(&:freeze).freeze]
      end
    end

    # One unit of x (docs/design-debugger.md, "The lines of x"): its letter,
    # its size in bytes, the most of it a line holds, what the line shows
    # beside the units (nil, text or symbol) and whether x takes it when no
    # letter is given. A line is the units of one aligned block of span bytes
    # that the range holds.
    DebugUnit = Struct.new(:letter, :bytes, :per_line, :beside, :default, keyword_init: true) do
      # The hexadecimal digits of one unit.
      def digits = bytes * 2

      # The bytes of the block one line shows.
      def span = bytes * per_line

      # The width of a whole block's units, one space apart: the column /b pads to.
      def column = (per_line * (digits + 1)) - 1
    end

    # The unit rows of abi/kernel.txt, one line each:
    #
    #   unit LETTER BYTES PER_LINE BESIDE [default]
    #
    # LETTER is one lower-case letter; BYTES 1, 2, 4 or 8; PER_LINE a count
    # whose block, BYTES * PER_LINE, divides 16, so no line crosses a multiple
    # of 16 bytes; BESIDE is -, text for a 1-byte unit or symbol for an 8-byte
    # one; one row is the default. The letters are exactly those the command
    # rows take after a slash, and the rows are kept in their order.
    module DebugUnits
      SIZES = [1, 2, 4, 8].freeze
      BESIDE = { '-' => nil, 'text' => 'text', 'symbol' => 'symbol' }.freeze
      # The size of a unit each BESIDE needs: text is a byte's, symbol an address's.
      BESIDE_BYTES = { 'text' => 1, 'symbol' => 8 }.freeze
      LETTER = /\A[a-z]\z/
      COUNT = /\A[1-9][0-9]?\z/
      # The spaces an address may be typed in before its colon, the longest
      # of which is cpuN with the highest CPU number.
      SPACES = %w[p root].freeze
      NOT_READ = ['not mapped', 'not memory'].freeze

      module_function

      def validate(by_kind, commands)
        units = by_kind.fetch('unit', []).map { |declaration| row(declaration) }
        declarations = by_kind.fetch('unit', [])
        letters = units.map(&:letter)
        taken = commands.filter_map(&:units).uniq
        declarations.first&.fail!("unit letters #{letters.join} are not the command rows' #{taken.join(', ')}") \
          unless taken == [letters.join] || (taken.empty? && letters.empty?)
        declarations.first&.fail!('exactly one unit row is the default') unless units.count(&:default) == 1 || units.empty?
        units.map(&:freeze).freeze
      end

      def row(declaration)
        declaration.fail!('unit does not take members') unless declaration.members.empty?
        letter, bytes, per_line, beside, default, *rest = declaration.args
        declaration.fail!('expected unit LETTER BYTES PER_LINE BESIDE [default]') unless beside && rest.empty?
        declaration.fail!("invalid unit letter #{letter.inspect}") unless letter.match?(LETTER)
        declaration.fail!("invalid unit size #{bytes}: one of #{SIZES.join(', ')}") unless SIZES.map(&:to_s).include?(bytes)
        declaration.fail!("invalid units a line #{per_line}") unless per_line.match?(COUNT)
        declaration.fail!("unknown beside #{beside}: one of #{BESIDE.keys.join(', ')}") unless BESIDE.key?(beside)
        declaration.fail!("unknown word #{default}: default or nothing") unless default.nil? || default == 'default'
        unit = DebugUnit.new(letter: letter.freeze, bytes: Integer(bytes), per_line: Integer(per_line),
                             beside: BESIDE.fetch(beside), default: !default.nil?)
        declaration.fail!("a line of #{letter} spans #{unit.span} bytes, which do not divide 16") unless (16 % unit.span).zero?
        needs = BESIDE_BYTES[beside]
        declaration.fail!("#{beside} beside needs #{needs}-byte units") if needs && needs != unit.bytes
        unit
      end

      # The longest line of x: the address in its longest space, two spaces,
      # then the longest of the units' lines and the lines of what was not read.
      def line_max(units, cpu_limit:, name_max:)
        space = [*SPACES, "cpu#{cpu_limit - 1}"].map { |word| word.size + 1 }.max
        address = space + 2 + 16
        bodies = units.map do |unit|
          unit.column + { nil => 0, 'text' => 2 + 1 + unit.span + 1, 'symbol' => 1 + name_max + 3 + 16 }.fetch(unit.beside)
        end
        address + 2 + [*bodies, *NOT_READ.map(&:size)].max
      end
    end
  end
end

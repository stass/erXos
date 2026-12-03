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
    # DebugCommands::NEEDS), whether a held machine's prompt has it, and its
    # help text. The tool's table is every row, the kernel's the prompt's.
    DebugCommand = Struct.new(:name, :ddb, :units, :arguments, :need, :prompt, :help, keyword_init: true) do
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
    #   command NAME NEED PLACE DDB ARGUMENTS HELP
    #
    # NAME and DDB are one or two lower-case words, quoted when two, DDB - for
    # none; NEED is a key of NEEDS; PLACE is prompt for a row the held
    # machine's prompt has as well as the tool, tool for the tool's alone;
    # ARGUMENTS is - or the words help shows, one space apart and quoted when
    # more than one, the first of which may be [/LETTERS], the unit letters
    # typed after the name and a slash; HELP is quoted printable ASCII.
    module DebugCommands
      # What a command can need of a target, a closed set, each with its words.
      NEEDS = { 'nothing' => 'nothing', 'cpus' => 'CPUs', 'memory' => 'memory', 'control' => 'control',
                'time' => 'time', 'held' => 'a held board' }.freeze
      # The needs a held machine's prompt can serve: it neither controls the
      # machine nor moves it in time.
      PROMPT_NEEDS = %w[nothing cpus memory held].freeze
      PLACES = %w[prompt tool].freeze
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
        name, need, place, ddb, arguments, help, *rest = declaration.args
        declaration.fail!('expected command NAME NEED PLACE DDB ARGUMENTS HELP') unless help && rest.empty?
        name = name_of(name, declaration)
        declaration.fail!("unknown need #{need}: one of #{NEEDS.keys.join(', ')}") unless NEEDS.key?(need)
        declaration.fail!("unknown place #{place}: prompt or tool") unless PLACES.include?(place)
        prompt = place == 'prompt'
        if prompt && !PROMPT_NEEDS.include?(need)
          declaration.fail!("the prompt cannot serve #{name}, which needs #{NEEDS.fetch(need)}")
        end
        declaration.fail!("invalid help text #{help.inspect}") unless help.match?(HELP)
        units, words = argument_words(arguments, declaration)
        DebugCommand.new(name: name, ddb: ddb == '-' ? nil : name_of(ddb, declaration), units: units,
                         arguments: words, need: need.freeze, prompt: prompt, help: help.freeze)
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
  end
end

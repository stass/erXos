# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require_relative 'abi_emit_c'

module Erx
  module ABI
    # The kernel's half of the debugger's command table (docs/design-debugger.md,
    # "Commands" and "The prompt"): the prompt rows of abi/kernel.txt as a C
    # table for the prompt's core, kernel/core/hold_commands.c. The tool's half
    # is the schema's commands, which tools/generated/abi.rb carries
    # (RubyEmitter), and both print DebugCommand#help_line, so the two say the
    # same line of help for every row the prompt has.
    module CommandEmitter
      HEADER = 'include/erx/core/abi_hold_commands.h'
      # The struct's members in order, each a declaration and the row's value for it:
      # the struct and every positional entry come from this one list, so they agree.
      Field = Data.define(:declaration, :value)
      FIELDS = [Field.new(declaration: 'const char *name', value: ->(row) { literal(row.name) }),
                Field.new(declaration: 'const char *ddb', value: ->(row) { literal(row.ddb) }),
                Field.new(declaration: 'const char *units', value: ->(row) { literal(row.units) }),
                Field.new(declaration: 'uint8_t arity', value: ->(row) { row.arity.to_s }),
                Field.new(declaration: 'const char *help', value: ->(row) { literal(row.help_line) })].freeze

      module_function

      def outputs(schema)
        rows = schema.commands.select(&:prompt)
        raise SchemaError, 'the command table has no prompt rows' if rows.empty?

        { HEADER => header(rows, schema) }
      end

      def header(rows, schema)
        [CEmitter::NOTICE,
         '/*',
         " * The commands of a held machine's prompt, abi/kernel.txt's prompt rows in",
         ' * name order. A command answers to name and, where it is not NULL, to ddb;',
         ' * units, where it is not NULL, holds the letters it takes after a slash;',
         ' * arity is the most arguments it takes; help is its line of help, the',
         ' * same line the tool prints for it, text to print as data. Each entry lists',
         ' * those fields in that order, at the index its identifier names: the table',
         ' * is plain C17 and C++17, as every seam header is.',
         ' */',
         '#ifndef ERX_CORE_ABI_HOLD_COMMANDS_H', '#define ERX_CORE_ABI_HOLD_COMMANDS_H', '',
         '#include <stddef.h>', '#include <stdint.h>', '',
         'typedef enum {',
         *rows.each_with_index.map { |row, index| "\t#{identifier(row)} = #{index}," },
         '} erx_hold_command_id_t;', '',
         "#define ERX_HOLD_COMMANDS #{rows.size}", '',
         'typedef struct erx_hold_command {',
         *FIELDS.map { |field| "\t#{field.declaration};" },
         '} erx_hold_command_t;', '',
         'static const erx_hold_command_t erx_hold_commands[ERX_HOLD_COMMANDS] = {',
         *rows.flat_map { |row| entry(row) },
         '};', '',
         *units(schema),
         '#endif /* ERX_CORE_ABI_HOLD_COMMANDS_H */', ''].join("\n")
      end

      # Positional, not designated: C++17 has no designated initializers. The entries
      # follow the enum because both come from the same rows in order, and the values
      # follow the struct because both come from FIELDS. The help, the last and
      # longest, takes a line of its own.
      def entry(row)
        *short, help = FIELDS.map { |field| field.value.call(row) }
        ["\t/* #{identifier(row)} */", "\t{ #{short.join(', ')},", "\t    #{help} },"]
      end

      BESIDE = { nil => 'ERX_HOLD_BESIDE_NOTHING', 'text' => 'ERX_HOLD_BESIDE_TEXT',
                 'symbol' => 'ERX_HOLD_BESIDE_SYMBOL' }.freeze

      # x's units (DebugUnits) and its longest line, for the prompt's printer
      # of a line, kernel/core/hold_x.c.
      def units(schema)
        units = schema.units
        line_max = DebugUnits.line_max(units, cpu_limit: schema.constants.fetch('cpu_limit').value,
                                              name_max: schema.constants.fetch('hold_symbol_name_max').value)
        ['/*',
         " * The units of x, abi/kernel.txt's unit rows in their order: a unit's letter,",
         ' * its size, its hexadecimal digits, the most of it a line holds, the bytes',
         " * of the aligned block a line shows, the width of a whole block's units one",
         ' * space apart, and what the line shows beside them. ERX_HOLD_UNIT_DEFAULT is',
         ' * the unit x takes when no letter is given, and ERX_HOLD_X_LINE_MAX the bytes',
         " * of x's longest line, without its NUL.",
         ' */',
         'typedef enum {', *BESIDE.values.map { |name| "\t#{name}," }, '} erx_hold_beside_t;', '',
         'typedef struct erx_hold_unit {',
         "\tchar letter;", "\tuint8_t bytes;", "\tuint8_t digits;", "\tuint8_t per_line;", "\tuint8_t span;",
         "\tuint8_t column;", "\terx_hold_beside_t beside;",
         '} erx_hold_unit_t;', '',
         "#define ERX_HOLD_UNITS #{units.size}",
         "#define ERX_HOLD_UNIT_DEFAULT #{units.index(&:default)}",
         "#define ERX_HOLD_X_LINE_MAX #{line_max}", '',
         '/* letter, bytes, digits, per_line, span, column, beside: positional, as the commands are. */',
         'static const erx_hold_unit_t erx_hold_units[ERX_HOLD_UNITS] = {',
         *units.map do |unit|
           "\t{ '#{unit.letter}', #{unit.bytes}, #{unit.digits}, #{unit.per_line}, #{unit.span}, #{unit.column}, " \
             "#{BESIDE.fetch(unit.beside)} },"
         end,
         '};', '']
      end

      def identifier(row) = "ERX_HOLD_COMMAND_#{row.name.upcase.tr(' ', '_')}"

      def literal(text) = text.nil? ? 'NULL' : "\"#{CEmitter.c_string_content(text)}\""
    end
  end
end

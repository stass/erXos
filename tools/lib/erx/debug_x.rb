# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require_relative 'abi'
require_relative 'generated_abi'

module Erx
  # The lines of x (docs/design-debugger.md, "The lines of x"), as the host's
  # tool prints them; kernel/core/hold_x.c is the held machine's prompt's
  # printer, and test/fixtures/hold_x_lines.txt holds the two to the same
  # lines. The units are abi/kernel.txt's unit rows. A printer is a pure
  # function of the bytes read and the name found; it reads nothing.
  module DebugX
    UNITS = ABI::Generated::SCHEMA.units
    BY_LETTER = UNITS.to_h { |unit| [unit.letter, unit] }.freeze
    DEFAULT = UNITS.find(&:default)
    PRINTABLE = (0x20..0x7e)

    module_function

    # The line of the units at address: bytes are what was read there, a
    # whole number of units inside the unit's block, in the machine's
    # little-endian order; space is nil or the word before the colon; symbol
    # is nil or a [name, offset] pair for a symbol unit's value.
    def line(unit:, space:, address:, bytes:, symbol: nil)
      values = bytes.b.bytes.each_slice(unit.bytes).first(unit.per_line)
                    .map { |slice| format('%0*x', unit.digits, slice.each_with_index.sum { |byte, at| byte << (8 * at) }) }
      units = values.join(' ')
      tail = case unit.beside
             when 'text' then "#{' ' * (unit.column - units.size)}  |#{text(bytes.b.byteslice(0, values.size))}|"
             when 'symbol' then symbol && !values.empty? ? format(' %s+0x%x', *symbol) : ''
             else ''
             end
      "#{at(space, address)}#{units}#{tail}"
    end

    # The line that ends x where it could not read: why is "not mapped" or
    # "not memory".
    def unread(space:, address:, why:) = "#{at(space, address)}#{why}"

    def at(space, address) = format('%s0x%016x  ', space ? "#{space}:" : '', address)

    def text(bytes) = bytes.bytes.map { |byte| PRINTABLE.cover?(byte) ? byte.chr : '.' }.join
    private_class_method :at, :text
  end
end

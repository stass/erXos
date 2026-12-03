# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require_relative 'abi'
require_relative 'arch_translate'
require_relative 'memory_image'
require_relative 'generated_abi'

module Erx
  # The lines of x (docs/design-debugger.md, "The lines of x"), as the host's
  # tool prints them; kernel/core/hold_x.c is the held machine's prompt's
  # printer, and test/fixtures/hold_x_lines.txt holds the two to the same
  # lines. The units are abi/kernel.txt's unit rows. A printer is a pure
  # function of the bytes read and the name found; it reads nothing.
  #
  # request reads x's argument (`[SPACE:]ADDRESS[,COUNT]`) and refuses, before
  # anything is read, what the design refuses; lines splits the range at
  # the unit's span, so each line lies in one page, and reads and prints
  # one line at a time until the first that cannot be read, whose answer
  # ends the command.
  module DebugX
    UNITS = ABI::Generated::SCHEMA.units
    BY_LETTER = UNITS.to_h { |unit| [unit.letter, unit] }.freeze
    DEFAULT = UNITS.find(&:default)
    PRINTABLE = (0x20..0x7e)
    READ_MAX = ABI::Generated::SCHEMA.constants.fetch('hold_read_max').value
    CPU_LIMIT = ABI::Generated::SCHEMA.constants.fetch('cpu_limit').value
    # [SPACE:]ADDRESS[,COUNT]: the space p, root or cpuN, N without leading
    # zeros, so it prints as the prompt sizes it; the address in
    # hexadecimal, with 0x or without; the count decimal, or hexadecimal
    # after 0x.
    LOCATION = /(?:(?<space>p|root|cpu(?<cpu>0|[1-9]\d{0,3})):)?(?:0x)?(?<address>\h{1,16})/
    ARGUMENT = /\A#{LOCATION}(?:,(?<count>0x\h{1,16}|\d{1,20}))?\z/
    # An address alone, as print and list take one.
    PLACE = /\A#{LOCATION}\z/

    class Refused < Error; end

    # One x: its unit, the space typed before the colon (nil for a kernel
    # virtual address, p, root or cpuN), the address of its first unit and
    # its count of units.
    Request = Data.define(:unit, :space, :address, :count) do
      def stop = address + (unit.bytes * count)
      def cpu = space.delete_prefix('cpu').to_i

      # Each line's address and the address after it: the range cut at every
      # multiple of the unit's span.
      def spans
        first = ((address / unit.span) + 1) * unit.span
        [address, *first.step(stop - 1, unit.span), stop].each_cons(2)
      end
    end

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

    # The Request of a unit letter (nil for the default) and x's argument;
    # a refusal for a malformed one, a count of zero, more than hold_read_max
    # bytes, a range past the top of the address space, or an address that
    # is not a multiple of its unit.
    def request(letter, word)
      raise Refused, 'needs an address' if word.nil?

      match = ARGUMENT.match(word) || raise(Refused, "not an address: #{word}")
      unit = letter ? BY_LETTER.fetch(letter) : DEFAULT
      count = match[:count]&.then { |text| Integer(text, text.start_with?('0x') ? 16 : 10) } || 1
      request = Request.new(unit: unit, space: space(match), address: match[:address].hex, count: count)
      raise Refused, 'a count of zero reads nothing' if count.zero?
      raise Refused, "#{count} units of #{unit.bytes} bytes are more than hold_read_max, #{READ_MAX} bytes" if unit.bytes * count > READ_MAX
      raise Refused, format('the range from 0x%016x runs past the top of the address space', request.address) if request.stop > MemoryImage::ADDRESS_SPACE
      raise Refused, format('0x%016x is not a multiple of %d bytes', request.address, unit.bytes) unless (request.address % unit.bytes).zero?

      request
    end

    # The lines of request: read gives the bytes of each line's address and
    # length, or raises ArchTranslate::Unread, whose line ends them; symbol
    # gives a symbol unit's value its [name, offset], or nil.
    def lines(request, symbol:, &read)
      request.spans.each_with_object([]) do |(address, stop), lines|
        bytes = read.call(address, stop - address)
        named = request.unit.beside == 'symbol' ? symbol.call(bytes.unpack1('Q<')) : nil
        lines << line(unit: request.unit, space: request.space, address: address, bytes: bytes, symbol: named)
      rescue ArchTranslate::Unread => error
        break lines << unread(space: request.space, address: address, why: error.message)
      end
    end

    # The space and address of a word that names one place, as print and
    # list take it: [SPACE:]ADDRESS, refused as x refuses its address.
    def place(word)
      raise Refused, 'needs an address' if word.nil?

      match = PLACE.match(word) || raise(Refused, "not an address: #{word}")
      [space(match), match[:address].hex]
    end

    # The line that ends x where it could not read: why is "not mapped",
    # "not memory" or the target's "not here" (ArchTranslate).
    def unread(space:, address:, why:) = "#{at(space, address)}#{why}"

    # An address as x prints it, with the two spaces that follow it.
    def at(space, address) = "#{address(space, address)}  "

    # An address as x prints it: its space and a colon, when it has one, then 0x and 16 digits.
    def address(space, address) = format('%s0x%016x', space ? "#{space}:" : '', address)

    # Bytes as the text column x prints between | marks: printable ASCII, and a dot for any other byte.
    def text(bytes) = bytes.bytes.map { |byte| PRINTABLE.cover?(byte) ? byte.chr : '.' }.join

    # The space a match names, nil for a kernel virtual address; cpuN past the CPU limit is refused.
    def space(match)
      raise Refused, "cpu#{match[:cpu]} is past the CPU limit #{CPU_LIMIT}" if match[:cpu] && match[:cpu].to_i >= CPU_LIMIT

      match[:space]
    end
    private_class_method :space
  end
end

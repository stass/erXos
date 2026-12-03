# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'tmpdir'
require_relative 'abi'
require_relative 'bounded_file'
require_relative 'error'
require_relative 'generated'

module Erx
  # The kernel's functions by address (docs/design-debugger.md, "Symbols"):
  # every function symbol of a kernel's text, from the image that holds its
  # symbols, with what a code address falls in. KernelSymbols.project is the
  # one projection from LLVM's listing to the functions, which the host's
  # tool names frames by and the kernel symbol table is made from, so the
  # two give the same function and offset for an address.
  class KernelSymbols
    # One function: its first address, its size in bytes and its demangled name.
    Function = Data.define(:start, :size, :name) do
      def cover?(address) = address >= start && address - start < size
    end

    # A listing that does not project: its line, or the two functions that overlap.
    class Refused < Error; end

    # llvm-nm's letters for a symbol of the text, global and local, strong and weak.
    TEXT = %w[T t W w].freeze
    WEAK = %w[W w].freeze
    # One line of llvm-nm --defined-only --print-size, its name demangled by
    # llvm-cxxfilt: address, size, letter and name.
    LINE = /\A(\h{1,16}) (\h{1,16}) (\S) (.+)\z/
    PRINTABLE = /\A[\x20-\x7e]+\z/
    # The prompt's and -n's cut of a name (abi/kernel.txt).
    NAME_MAX = ABI::Generated::SCHEMA.constants.fetch('hold_symbol_name_max').value
    # A kernel's listing is a few hundred KiB; anything far past it is not a kernel's.
    LISTING_BYTES_MAX = 64 << 20

    # The functions of a listing: each text symbol with a size, sorted by
    # address. Two symbols of one range are one function with several names (a
    # constructor's two ABI names, a weak alias of a C function), named by a
    # strong one where there is one, then by the first in byte order. A symbol of
    # size zero, an assembly label, covers no address and is left out. Refuses a
    # line that is not llvm-nm's, a name with a byte outside printable ASCII,
    # and two functions that overlap otherwise.
    def self.project(listing)
      symbols = listing.each_line.with_index(1).filter_map { |line, number| text_symbol(line.chomp, number) }
      functions = symbols.group_by { |start, size, _| [start, size] }.map do |(start, size), aliases|
        Function.new(start: start, size: size, name: aliases.min_by { |_, _, name, weak| [weak ? 1 : 0, name] }[2])
      end.sort_by(&:start)
      functions.each_cons(2) do |before, after|
        raise Refused, "#{after.name} at #{format('0x%x', after.start)} overlaps #{before.name}" if before.cover?(after.start)
      end
      new(functions)
    end

    # [start, size, name, weak] of one listing line of the text with a size; nil for any other symbol.
    def self.text_symbol(line, number)
      match = LINE.match(line)
      raise Refused, "line #{number} of the symbol listing is not ADDRESS SIZE TYPE NAME" if match.nil?

      address, size, letter, name = match.captures
      return nil unless TEXT.include?(letter) && size.hex.positive?
      raise Refused, "line #{number} of the symbol listing names a function with a byte outside printable ASCII" unless PRINTABLE.match?(name)

      [address.hex, size.hex, name, WEAK.include?(letter)]
    end
    private_class_method :text_symbol

    # The functions of the image at path, read by tools' llvm-nm and llvm-cxxfilt
    # as subprocesses of runner (LLVM's binary tools, beside its clang).
    def self.read(path, tools:, runner:)
      Dir.mktmpdir('erx-kernel-symbols-') do |directory|
        listed = File.join(directory, 'listed')
        demangled = File.join(directory, 'demangled')
        runner.run([File.join(tools, 'llvm-nm'), '--defined-only', '--print-size', path],
                   name: 'kernel-symbols-nm', deadline: 60, stdout: listed)
        runner.run([File.join(tools, 'llvm-cxxfilt'), '--no-strip-underscore'],
                   name: 'kernel-symbols-cxxfilt', deadline: 60, stdin: listed, stdout: demangled)
        project(BoundedFile.read(demangled, maximum: LISTING_BYTES_MAX))
      end
    end

    attr_reader :functions

    def initialize(functions)
      @functions = functions.freeze
      freeze
    end

    # The function address falls in, or nil.
    def function_at(address)
      after = @functions.bsearch_index { |function| function.start > address } || @functions.size
      candidate = after.positive? ? @functions[after - 1] : nil
      candidate if candidate&.cover?(address)
    end

    # NAME+0xOFFSET for an address inside a function, nil for any other; with
    # cut, the name as the kernel symbol table keeps it (NAME_MAX bytes).
    def name(address, cut: false)
      function = function_at(address)
      function && format('%s+0x%x', cut ? function.name.byteslice(0, NAME_MAX) : function.name, address - function.start)
    end
  end
end

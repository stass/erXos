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
  # two give the same function and offset for an address. KernelSymbols.listed
  # is the one reader of that listing, which the machine stop judge takes its
  # lock objects from too.
  class KernelSymbols
    # One function: its first address, its size in bytes and its demangled name.
    Function = Data.define(:start, :size, :name) do
      def cover?(address) = address >= start && address - start < size
    end

    # A listing that does not project: its line, or the two functions that overlap.
    class Refused < Error; end

    # One symbol of a listing: its address, its size in bytes, llvm-nm's letter for its
    # kind and its name.
    Listed = Data.define(:address, :size, :letter, :name) do
      # A symbol of the text with a size, global or local, strong or weak: a function.
      def function? = TEXT.include?(letter) && size.positive?
      def weak? = WEAK.include?(letter)
      def range = address...(address + size)
    end

    # llvm-nm's letters for a symbol of the text, global and local, strong and weak.
    TEXT = %w[T t W w].freeze
    WEAK = %w[W w].freeze
    # One line of llvm-nm --defined-only --print-size: address, size, letter and name.
    LINE = /\A(\h{1,16}) (\h{1,16}) (\S) (.+)\z/
    PRINTABLE = /\A[\x20-\x7e]+\z/
    # The prompt's and -n's cut of a name (abi/kernel.txt).
    NAME_MAX = ABI::Generated::SCHEMA.constants.fetch('hold_symbol_name_max').value
    # A kernel's listing is a few hundred KiB; anything far past it is not a kernel's.
    LISTING_BYTES_MAX = 64 << 20

    # Every symbol of a listing, in its order. Refuses a line that is not llvm-nm's
    # and a name with a byte outside printable ASCII.
    def self.listed(listing)
      listing.each_line.with_index(1).map do |line, number|
        match = LINE.match(line.chomp)
        raise Refused, "line #{number} of the symbol listing is not ADDRESS SIZE TYPE NAME" if match.nil?

        address, size, letter, name = match.captures
        raise Refused, "line #{number} of the symbol listing names a symbol with a byte outside printable ASCII" unless PRINTABLE.match?(name)

        Listed.new(address: address.hex, size: size.hex, letter: letter, name: name)
      end
    end

    # The functions of a listing, its names demangled: each text symbol with a
    # size, sorted by address. Two symbols of one range are one function with
    # several names (a constructor's two ABI names, a weak alias of a C function),
    # named by its preferred alias. A symbol of size zero, an assembly label,
    # covers no address and is left out. Refuses what listed refuses, and two
    # functions that overlap otherwise.
    def self.project(listing)
      functions = listed(listing).select(&:function?).group_by(&:range).map do |range, aliases|
        Function.new(start: range.begin, size: range.size, name: preferred(aliases).name)
      end.sort_by(&:start)
      functions.each_cons(2) do |before, after|
        raise Refused, "#{after.name} at #{format('0x%x', after.start)} overlaps #{before.name}" if before.cover?(after.start)
      end
      new(functions)
    end

    # The alias a function goes by: a strong symbol where there is one, then the
    # first name in byte order.
    def self.preferred(aliases) = aliases.min_by { |symbol| [symbol.weak? ? 1 : 0, symbol.name] }
    private_class_method :preferred

    # The address of the one symbol of a listing named name, a static
    # object's (Kobject_dbg::_kobjects); refuses none and two.
    def self.object(listing, name:)
      found = listed(listing).select { |symbol| symbol.name == name }.map(&:address).uniq
      raise Refused, "the kernel's symbols hold no #{name}" if found.empty?
      raise Refused, "the kernel's symbols hold #{found.size} addresses of #{name}" if found.size > 1

      found.first
    end

    # The functions of the image at path, its names demangled.
    def self.read(path, toolchain:, runner:) = project(listing(path, toolchain: toolchain, runner: runner, demangled: true))

    # The listing listed reads of the image at path, from the toolchain's llvm-nm
    # and, when demangled, llvm-cxxfilt, run as subprocesses of runner.
    def self.listing(path, toolchain:, runner:, demangled: false)
      Dir.mktmpdir('erx-kernel-symbols-') do |directory|
        listed = File.join(directory, 'listed')
        runner.run([toolchain.program('nm'), '--defined-only', '--print-size', path],
                   name: 'kernel-symbols-nm', deadline: 60, stdout: listed)
        if demangled
          names = File.join(directory, 'demangled')
          runner.run([toolchain.program('cxxfilt'), '--no-strip-underscore'],
                     name: 'kernel-symbols-cxxfilt', deadline: 60, stdin: listed, stdout: names)
          listed = names
        end
        BoundedFile.read(listed, maximum: LISTING_BYTES_MAX)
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
    def name(address, cut: false) = at(address, cut: cut)&.then { |name, offset| format('%s+0x%x', name, offset) }

    # [NAME, OFFSET] for an address inside a function, nil for any other,
    # the name cut as name cuts it.
    def at(address, cut: false)
      function = function_at(address)
      function && [cut ? function.name.byteslice(0, NAME_MAX) : function.name, address - function.start]
    end
  end
end

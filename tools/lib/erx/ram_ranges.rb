# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require_relative 'error'

module Erx
  # A board's RAM as its firmware's memory node lists it (docs/design-fiasco.md, "The
  # Raspberry Pi 4"): ranges of a first address and a length in bytes, each a whole number
  # of MiB, sorted by address and not overlapping, such as the 4 GB Raspberry Pi 4's two, below the
  # VideoCore's memory and below the peripherals. The platform record states them
  # (Platform), a machine fits them to its own RAM (ProductionImage::Machine), and the
  # manifest check asks whether a window meets them; each reads them through this module.
  module RamRanges
    MIB = 1 << 20

    module_function

    # ranges checked and frozen: a non-empty list of [first, bytes] pairs, both whole MiB,
    # bytes positive, each range starting at or past the end of the one before. A list of
    # another shape raises Error naming the range at fault.
    def read(ranges)
      raise Error, 'ram must be a non-empty list of [first, bytes] ranges' unless ranges.is_a?(Array) && !ranges.empty?

      ranges.each_with_object([]) do |range, seen|
        first, bytes = range if range.is_a?(Array) && range.size == 2
        raise Error, "ram range #{range.inspect} is not a first address and a positive length, each a whole number of MiB" unless
          [first, bytes].all? { |value| value.is_a?(Integer) && (value % MIB).zero? } && !first.negative? && bytes.positive?
        raise Error, "ram range #{range.inspect} starts before the end of the range before it" if
          !seen.empty? && first < finish(seen.last)

        seen << [first, bytes].freeze
      end.freeze
    end

    # The bytes of RAM the ranges hold.
    def bytes(ranges) = ranges.sum { |_first, length| length }

    # The address just past a range.
    def finish(range) = range.fetch(0) + range.fetch(1)

    # Whether the window [base, limit) meets any range.
    def meets?(ranges, base, limit) = ranges.any? { |first, length| base < first + length && first < limit }

    # The ranges cut at address limit: a range across it shortened, those past it dropped.
    def below(ranges, limit)
      ranges.filter_map { |first, length| [first, [length, limit - first].min].freeze if first < limit }.freeze
    end

    # The ranges cut from the top to hold total bytes, as a machine with less RAM than its
    # record's has them; total must be positive and no more than the ranges hold.
    def cut(ranges, total)
      raise Error, "a machine's RAM must be a positive number of bytes, at most #{bytes(ranges)}, not #{total.inspect}" unless
        total.is_a?(Integer) && total.positive? && total <= bytes(ranges)

      ranges.each_with_object([]) do |(first, length), out|
        left = total - bytes(out)
        out << [first, [length, left].min].freeze if left.positive?
      end.freeze
    end

    # The ranges with the last grown to hold total bytes, as a machine whose RAM QEMU's -m
    # sets has them; total must be at least what the ranges hold.
    def grown(ranges, total)
      raise Error, "a machine's RAM must be at least #{bytes(ranges)} bytes, not #{total.inspect}" unless
        total.is_a?(Integer) && total >= bytes(ranges)

      *rest, (last_first, last_bytes) = ranges
      [*rest, [last_first, last_bytes + total - bytes(ranges)].freeze].freeze
    end
  end
end

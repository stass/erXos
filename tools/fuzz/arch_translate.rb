#!/usr/bin/env ruby
# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true
# erx-gate: fuzz timed

require 'optparse'
require_relative '../lib/erx/arch_translate'
require_relative '../lib/erx/debug_anchor'

# The translation walk and the checked read of tools/erx debug
# (tools/lib/erx/arch_translate.rb). Each input is one walk over tables a
# builder lays out level by level, choosing each level's descriptor kind
# (invalid, table, block, page, or an encoding that is a fault where it
# sits) and where it points (held RAM, RAM the target does not hold, a hole
# in the readable-RAM map, past the output size), so the builder knows the
# answer: the bytes at the address it mapped, or why there are none, or a
# refusal of a translation word the walk cannot use. Half the inputs are
# walks over random tables instead, whose answer is unknown. For every
# input: the walk answers as the builder says; it raises nothing but Unread
# and Refused; it reads at most a descriptor a level and the bytes it ends
# at; and Memory raises on any read outside the map, so a read that skipped
# the map check is caught.
module Erx
  module ArchTranslateFuzz
    T = ArchTranslate
    PAGE = 4096
    # Two ranges of readable RAM with a hole of 1 GiB between them, aligned
    # to the largest block, and the second past 32 bits of output.
    RAM = [DebugAnchor::RamRange.new(base: 0x4000_0000, length: 0x4000_0000),
           DebugAnchor::RamRange.new(base: 0x1_4000_0000, length: 0x4000_0000)].freeze
    HOLE = 0xc000_0000
    # Tables lie in the first 64 MiB of RAM, the bytes a walk ends at above
    # them or in the second range, so no write of one lands on the other.
    TABLES = 0x4000_0000
    DATA = { RAM[0] => 0x4400_0000, RAM[1] => RAM[1].base }.freeze
    DATA_SHIFT_MAX = 26
    GRANULES = [12, 14, 16].freeze
    # TGn's encoding of each granule, by half.
    GRANULE_CODES = { kernel: { 12 => 2, 14 => 1, 16 => 3 }, space: { 12 => 0, 14 => 2, 16 => 1 } }.freeze
    OUTPUT_CODES = { 32 => 0, 36 => 1, 40 => 2, 42 => 3, 44 => 4, 48 => 5 }.freeze
    # Where a descriptor points: RAM the target holds, RAM it does not, the
    # hole, or past the output size.
    TARGETS = %i[held held held absent hole past].freeze
    READS_MAX = 5

    # Physical memory of 4 KiB pages, zero where held; with noise, every
    # other page of RAM reads as bytes derived from its address. A read
    # outside RAM raises: the map check must have refused it.
    class Memory
      attr_reader :reads

      def initialize(noise: nil)
        @pages = {}
        @noise = noise
        @reads = 0
      end

      def hold(address, length) = (address / PAGE).upto((address + length - 1) / PAGE) { |page| @pages[page] ||= "\0".b * PAGE }

      def write(address, bytes)
        hold(address, bytes.bytesize)
        @pages.fetch(address / PAGE)[address % PAGE, bytes.bytesize] = bytes
      end

      def read(address, length)
        @reads += 1
        raise Error, format('a read of %d bytes at 0x%x outside the map', length, address) \
          unless RAM.any? { |range| address >= range.base && address + length <= range.stop }

        page = @pages[address / PAGE] || @noise&.then { |seed| Random.new(seed ^ (address / PAGE)).bytes(PAGE) }
        page&.byteslice(address % PAGE, length)
      end
    end

    # One walk: its inputs, its memory and the answer the builder knows
    # (the 8 bytes mapped, a why, :refused, or nil for an unknown answer).
    Walk = Data.define(:translation, :half, :root, :address, :memory, :answer)

    # Lays out one walk's tables. choose picks from a list of options, so a
    # test can script the kinds and targets a random input draws.
    class Builder
      def initialize(choose:, rand:)
        @choose = choose
        @rand = rand
        @tables = TABLES
      end

      # A Walk of a half with granule and size-bit addresses whose output
      # size is output bits.
      def walk(half:, granule:, size:, output:, address:)
        memory = Memory.new
        translation = word(half, granule: granule, size: size, output: output)
        root = table(granule)
        memory.hold(root, 1 << granule)
        answer = descend(memory, levels(granule, size), table: root, granule: granule, output: output, address: address)
        Walk.new(translation: translation, half: half, root: root | asid, address: address, memory: memory, answer: answer)
      end

      # The levels a walk passes, as [level, shift, bits], from the first:
      # the last level takes the bits above the page offset, each one above
      # it granule - 3 more, until the address's size is reached.
      def levels(granule, size)
        stride = granule - 3
        list = [[3, granule]]
        list.unshift([list.first.first - 1, list.first.last + stride]) while list.first.last + stride < size
        list.map { |level, shift| [level, shift, [stride, size - shift].min] }
      end

      private

      def descend(memory, levels, table:, granule:, output:, address:)
        levels.each do |level, shift, bits|
          slot = table + (((address >> shift) & ((1 << bits) - 1)) * 8)
          kind = @choose.call(kinds(level, granule))
          return put(memory, slot, @rand.call(1 << 63) << 1) if kind == :invalid

          target = @choose.call(kind == :reserved ? [:held] : TARGETS)
          target = :hole if target == :past && output == T::ADDRESS_BITS
          base = kind == :table ? place_table(target, granule, output) : place(target, shift, output)
          memory.write(slot, [base | attributes | (%i[table page].include?(kind) ? 3 : 1)].pack('Q<'))
          return T::NOT_MAPPED if kind == :reserved

          why = base >> output == 0 ? { absent: T::NOT_HERE, hole: T::NOT_MEMORY }[target] : T::NOT_MAPPED
          if kind == :table
            return why if why

            memory.hold(base, 1 << granule)
            table = base
          else
            physical = base | (address & ((1 << shift) - 1))
            return why if why

            memory.write(physical, [physical].pack('Q<'))
            return [physical].pack('Q<')
          end
        end
      end

      def put(memory, slot, word)
        memory.write(slot, [word].pack('Q<'))
        T::NOT_MAPPED
      end

      # The kinds a level may hold: a block only where the granule allows
      # one, otherwise its encoding is reserved, as at the last level.
      def kinds(level, granule)
        return %i[invalid page reserved] if level == 3

        blocks = { 12 => [1, 2], 14 => [2], 16 => [2] }.fetch(granule)
        [:invalid, :table, blocks.include?(level) ? :block : :reserved]
      end

      # The base of the bytes a walk ends at, aligned to 1 << shift: held
      # and absent are both RAM, of which the builder holds only the first;
      # past is past the output size.
      def place(target, shift, output)
        case target
        when :held, :absent then DATA.fetch(shift > DATA_SHIFT_MAX ? RAM[1] : RAM[0])
        when :hole then HOLE
        when :past then 1 << output
        end
      end

      # A next table's base: a new table for held and absent RAM, else as place.
      def place_table(target, granule, output) = %i[held absent].include?(target) ? table(granule) : place(target, granule, output)

      def table(granule)
        base = -(-@tables / (1 << granule)) * (1 << granule)
        @tables = base + (1 << granule)
        base
      end

      def attributes = (@rand.call(1 << 10) << 2) | (@rand.call(1 << 12) << 52)
      def asid = @rand.call(1 << 16) << 48

      def word(half, granule:, size:, output:)
        fields = T::HALVES.fetch(half)
        other = T::HALVES.fetch(half == :kernel ? :space : :kernel)
        word = (OUTPUT_CODES.fetch(output) << T::OUTPUT_AT) | ((64 - size) << fields.size_at) |
               (GRANULE_CODES.fetch(half).fetch(granule) << fields.granule_at)
        word | (16 << other.size_at) | (other.granules.keys.first << other.granule_at)
      end
    end

    module_function

    # The answer of the walk: the bytes read, why none were, or :refused.
    def answer(walk)
      checked = ArchTranslate::CheckedRead.new(ram: RAM, memory: walk.memory)
      ArchTranslate.read(checked, root: walk.root, translation: walk.translation, half: walk.half, address: walk.address, length: 8)
    rescue ArchTranslate::Unread => error
      error.message
    rescue ArchTranslate::Refused
      :refused
    end

    def check(walk)
      got = answer(walk)
      raise Error, "the walk read #{walk.memory.reads} times, past #{READS_MAX}" if walk.memory.reads > READS_MAX
      raise Error, "the walk answered #{got.inspect}, the builder #{walk.answer.inspect}" unless walk.answer.nil? || got == walk.answer
    end

    # A random address of size bits in half, 8-byte aligned.
    def address(random, half, size)
      low = random.rand(1 << size) & ~7
      half == :kernel ? ((1 << 64) - (1 << size)) | low : low
    end

    # A random input: a built walk, maybe with its word or address spoiled
    # so the answer is a refusal or not mapped; or a walk over noise.
    def sample(random)
      half = %i[kernel space].sample(random: random)
      granule = GRANULES.sample(random: random)
      size = random.rand(25..48)
      builder = Builder.new(choose: ->(options) { options.sample(random: random) }, rand: ->(limit) { random.rand(limit) })
      walk = builder.walk(half: half, granule: granule, size: size, output: OUTPUT_CODES.keys.sample(random: random),
                          address: address(random, half, size))
      spoil(random, walk)
    end

    # The walk, unchanged or with one thing spoiled and its answer to match.
    def spoil(random, walk)
      fields = T::HALVES.fetch(walk.half)
      case random.rand(10)
      when 0 then walk.with(translation: walk.translation | (1 << T::DS_BIT), answer: :refused)
      when 1 then walk.with(translation: walk.translation | (6 << T::OUTPUT_AT), answer: :refused)
      when 2 then walk.with(translation: walk.translation | (1 << fields.disabled_at), answer: T::NOT_MAPPED)
      when 3 then walk.with(address: walk.address ^ (1 << 63), answer: T::NOT_MAPPED)
      when 4, 5 then walk.with(memory: Memory.new(noise: random.rand(2**32)), translation: walk.translation, answer: nil)
      else walk
      end
    end

    def run(seconds:, seed:)
      random = Random.new(seed)
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + seconds
      count = 0
      while Process.clock_gettime(Process::CLOCK_MONOTONIC) < deadline
        check(sample(random))
        count += 1
      end
      count
    end
  end
end

if $PROGRAM_NAME == __FILE__
  options = { seconds: 3, seed: 1 }
  OptionParser.new do |arguments|
    arguments.on('--seconds N', Integer) { |value| options[:seconds] = value }
    arguments.on('--seed N', Integer) { |value| options[:seed] = value }
  end.parse!(ARGV)
  raise OptionParser::InvalidArgument, 'budget of 1..60 seconds' unless options[:seconds].between?(1, 60)

  puts "translation walks: #{Erx::ArchTranslateFuzz.run(**options)} inputs"
end

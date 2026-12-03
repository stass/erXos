# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require_relative '../../tools/fuzz/arch_translate'

# The host model of the translation walk (docs/design-arch-aarch64.md,
# "Stopping every CPU"): every descriptor kind at every level of each
# granule, over tables the fuzz target's builder lays out as each case
# scripts it, so the builder knows the answer; the map's answers (a hole,
# RAM the target does not hold, past the output size); and each refusal
# of a translation word.
class ArchTranslateTest < Minitest::Test
  FUZZ = Erx::ArchTranslateFuzz
  T = Erx::ArchTranslate

  # The walk a script of choices builds: kinds and targets in the order the
  # builder draws them, every random word at its largest, so the
  # descriptors' attribute bits and the root's ASID are all set.
  def walk(script, half: :kernel, granule: 12, size: 48, output: 40, address: nil)
    choices = script.dup
    choose = lambda do |options|
      choice = choices.shift
      raise "the script's #{choice.inspect} is not among #{options.inspect}" unless options.include?(choice)

      choice
    end
    builder = FUZZ::Builder.new(choose: choose, rand: ->(limit) { limit - 1 })
    built = builder.walk(half: half, granule: granule, size: size, output: output,
                         address: address || FUZZ.address(Random.new(script.size), half, size))
    assert_empty choices, 'the walk drew fewer choices than the script gives'
    built
  end

  def answer(built) = FUZZ.answer(built)

  # The script of a walk that passes tables at every level above the last
  # and ends in kind there, every target held.
  def through(levels, last, targets: nil)
    tables = Array.new(levels - 1) { [:table, :held] }.flatten
    [*tables, last, *(targets || [:held])]
  end

  def levels(granule, size) = FUZZ::Builder.new(choose: nil, rand: nil).levels(granule, size)

  def test_a_page_is_reached_through_a_table_at_every_level_of_each_granule_and_half
    { 12 => 4, 14 => 4, 16 => 3 }.each do |granule, count|
      assert_equal count, levels(granule, 48).size
      %i[kernel space].each do |half|
        built = walk(through(count, :page), half: half, granule: granule)
        assert_equal 8, built.answer.bytesize, "#{granule} #{half}"
        assert_equal built.answer, answer(built), "#{granule} #{half}"
      end
    end
  end

  def test_a_block_where_the_granule_allows_one_ends_the_walk
    { 12 => [1, 2], 14 => [2], 16 => [2] }.each do |granule, allowed|
      all = levels(granule, 48)
      allowed.each do |level|
        depth = all.index { |each| each.first == level } + 1
        built = walk(through(depth, :block), granule: granule)
        assert_equal 8, built.answer.bytesize, "#{granule} level #{level}"
        assert_equal built.answer, answer(built)
      end
    end
  end

  def test_a_block_encoding_anywhere_else_and_at_the_last_level_is_not_mapped
    { 12 => [0, 3], 14 => [0, 1, 3], 16 => [1, 3] }.each do |granule, refused|
      all = levels(granule, 48)
      refused.each do |level|
        depth = all.index { |each| each.first == level } + 1
        built = walk(through(depth, :reserved), granule: granule)
        assert_equal T::NOT_MAPPED, answer(built), "#{granule} level #{level}"
      end
    end
  end

  def test_an_invalid_descriptor_at_any_level_is_not_mapped
    (1..4).each do |depth|
      built = walk([*Array.new(depth - 1) { [:table, :held] }.flatten, :invalid])
      assert_equal T::NOT_MAPPED, answer(built), "level #{depth - 1}"
    end
  end

  def test_the_map_answers_for_a_table_or_page_outside_it_or_not_held
    { hole: T::NOT_MEMORY, absent: T::NOT_HERE, past: T::NOT_MAPPED }.each do |target, why|
      page = walk(through(4, :page, targets: [target]))
      table = walk([:table, :held, :table, target])
      assert_equal [why, why], [page.answer, table.answer], target.to_s
      assert_equal [why, why], [answer(page), answer(table)], target.to_s
    end
  end

  def test_the_smallest_addresses_start_lower
    assert_equal [[2, 21, 4], [3, 12, 9]], levels(12, 25)
    assert_equal [[3, 16, 9]], levels(16, 25)
    built = walk(through(1, :page), granule: 16, size: 25, half: :space)
    assert_equal built.answer, answer(built)
  end

  def test_a_disabled_half_and_an_address_outside_its_half_are_not_mapped
    built = walk(through(4, :page))
    fields = T::HALVES.fetch(:kernel)
    assert_equal T::NOT_MAPPED, answer(built.with(translation: built.translation | (1 << fields.disabled_at)))
    assert_equal T::NOT_MAPPED, answer(built.with(address: built.address & ((1 << 48) - 1)))
    assert_equal T::NOT_MAPPED, answer(built.with(half: :space))
  end

  # A range that runs off the end of its page continues in the next virtual
  # page, whatever lies physically after the first: here the next page is
  # not mapped, while the physical page after the first holds bytes.
  def test_a_range_past_its_page_is_read_through_the_next_page_s_translation
    built = walk(through(4, :page))
    physical = built.answer.unpack1('Q<')
    built.memory.write((physical | 0xfff) + 1, 'NEIGHBOUR'.b)
    last = built.address | 0xfff
    read = ->(length) { T.read(ram: FUZZ::RAM, memory: built.memory, root: built.root, translation: built.translation, half: :kernel,
                               address: last - 3, length: length) }
    error = assert_raises(T::Unread) { read.call(8) }
    assert_equal T::NOT_MAPPED, error.message
    assert_equal "\0".b * 4, read.call(4)
  end

  # Two virtual pages mapped to physical pages that are not adjacent: a
  # range across them reads exactly its bytes, half from each.
  def test_a_range_across_two_mapped_pages_reads_each_page_s_part
    memory = FUZZ::Memory.new
    tables = [0x4000_0000, 0x4000_1000, 0x4000_2000, 0x4000_3000]
    tables.each_cons(2) { |table, below| memory.write(table, [below | 3].pack('Q<')) }
    memory.write(tables.last, [0x4001_0000 | 3, 0x4000_8000 | 3].pack('Q<2'))
    memory.write(0x4001_0ffc, 'AAAA'.b)
    memory.write(0x4000_8000, 'BBBB'.b)
    memory.write(0x4001_1000, 'XXXX'.b)
    translation = built_translation
    assert_equal 'AAAABBBB'.b, T.read(ram: FUZZ::RAM, memory: memory, root: tables.first, translation: translation,
                                      half: :kernel, address: 0xffff_0000_0000_0ffc, length: 8)
  end

  # The translation word of a walk of 4 KiB pages and 48-bit addresses.
  def built_translation = walk(through(4, :page)).translation

  def test_a_word_the_walk_cannot_use_is_refused_naming_what
    built = walk(through(4, :page))
    kernel = T::HALVES.fetch(:kernel)
    spoiled = { 'the 52-bit form' => built.translation | (1 << T::DS_BIT),
                'output size 6' => built.translation | (6 << T::OUTPUT_AT),
                'no granule for the kernel half' => built.translation & ~(3 << kernel.granule_at),
                '49-bit addresses' => (built.translation & ~(0x3f << kernel.size_at)) | (15 << kernel.size_at),
                '24-bit addresses' => (built.translation & ~(0x3f << kernel.size_at)) | (40 << kernel.size_at) }
    spoiled.each do |said, word|
      error = assert_raises(T::Refused) do
        T.read(ram: FUZZ::RAM, memory: built.memory, root: built.root, translation: word, half: :kernel, address: built.address, length: 8)
      end
      assert_match(/#{said}/, error.message)
      assert_equal 0, built.memory.reads, said
    end
  end
end

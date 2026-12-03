# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require_relative '../../tools/lib/erx/memory_image'
require_relative '../../tools/fuzz/memory_image'

# The memory image reader (docs/design-debugger.md, "Targets"): an ELF core's
# loadable segments are physical memory, a byte no segment holds in the file
# is "not here", each CPU's register note gives its registers, and every
# malformed header, segment or note is refused by name.
class MemoryImageTest < Minitest::Test
  FUZZ = Erx::MemoryImageFuzz
  Segment = FUZZ::Segment
  LOW = ('a'.b * 0x40) + ('b'.b * 0x40)
  # Two segments that touch, one apart, and one whose memsz claims more than its file holds.
  SEGMENTS = [Segment.new(physical: 0x4000_0000, bytes: LOW), Segment.new(physical: 0x4000_0080, bytes: 'c'.b * 0x40),
              Segment.new(physical: 0x5000_0000, bytes: 'd'.b * 0x10, extra: 0x10)].freeze

  def open(bytes) = Erx::MemoryImage.open(Erx::MemoryImage::Bytes.new(bytes))

  def refusal(**fields)
    error = assert_raises(Erx::MemoryImage::Refused) { open(FUZZ.core(**{ segments: SEGMENTS }.merge(fields))) }
    error.message
  end

  def test_reads_the_segments_and_the_register_notes
    image = open(FUZZ.core(segments: SEGMENTS, cpus: [FUZZ.registers(0x1000), FUZZ.registers(0x2000)]))
    assert_equal [0x1200, 0x2200], image.cpus.map { |regs| regs.fetch('pc') }
    assert_equal 0x2000 + 30, image.cpus[1].fetch('gpr')[30]
    assert_equal "#{'b' * 8}#{'c' * 8}", image.read(0x4000_0078, 16), 'a read across two segments that touch'
    assert_equal 'a' * 4, image.read(0x4000_0000, 4)
    assert_nil image.read(0x4000_00bc, 8), 'past the second segment'
    assert_nil image.read(0x3fff_ffff, 2), 'before the first'
    assert_nil image.read(0x5000_000c, 8), 'past the bytes the file holds of the third'
    assert_equal '', image.read(0x6000_0000, 0)
  end

  def test_other_notes_are_not_cpus
    image = open(FUZZ.core(segments: SEGMENTS, notes: [FUZZ.note('QEMU', 1, 'x' * 7), FUZZ.note('CORE', 2, 'y' * 512)]))
    assert_empty image.cpus
  end

  def test_each_malformed_header_is_refused_by_name
    { { 'e_type' => 2 } => /not a core file/, { 'e_machine' => 62 } => /machine 62/,
      { 'e_phentsize' => 32 } => /program header size 32/, { 'e_phnum' => 0xffff } => /65535 program headers/,
      { 'e_phoff' => 1 << 40 } => /program headers lie past the end/, { 'e_version' => 2 } => /ELF version 2/ }.each do |header, reason|
      assert_match reason, refusal(header: header)
    end
    core = FUZZ.core(segments: SEGMENTS)
    { 4 => /class 1/, 5 => /byte order 2/ }.each do |at, reason|
      bytes = core.dup
      bytes.setbyte(at, bytes.getbyte(at) ^ 3)
      assert_match reason, assert_raises(Erx::MemoryImage::Refused) { open(bytes) }.message
    end
    assert_match(/shorter than an ELF header/, assert_raises(Erx::MemoryImage::Refused) { open(core.byteslice(0, 63)) }.message)
    assert_match(/not an ELF file/, assert_raises(Erx::MemoryImage::Refused) { open("\0#{core.byteslice(1..)}") }.message)
  end

  def test_segments_past_the_file_overlapping_or_past_the_address_space_are_refused
    assert_match(/segment at physical 0x50000000 lies past the end/,
                 refusal(segments: [*SEGMENTS.first(2), SEGMENTS.last.with(past_end: 1)]))
    assert_match(/segments at physical 0x40000000 and 0x4000007f overlap/,
                 refusal(segments: [SEGMENTS.first, SEGMENTS[1].with(physical: 0x4000_007f)]))
    assert_match(/past the physical address space/, refusal(segments: [Segment.new(physical: 2**64 - 4, bytes: 'x' * 5)]))
    assert_match(/segment at physical 0x1000 holds more bytes in the file than in memory/,
                 refusal(segments: [Segment.new(physical: 0x1000, bytes: 'x' * 8, extra: -1)]))
  end

  def test_notes_that_lie_or_hold_too_much_are_refused
    short = FUZZ.note('CORE', 1, 'x' * 300)
    assert_match(/register note of 300 bytes/, refusal(notes: [short]))
    torn = FUZZ.note('CORE', 1, 'x' * 392).byteslice(0, 100)
    assert_match(/note .* past the end of its segment/, refusal(notes: [torn]))
    big = FUZZ.note('QEMU', 1, 'x' * Erx::MemoryImage::NOTE_BYTES_MAX)
    assert_match(/bytes of notes, more than #{Erx::MemoryImage::NOTE_BYTES_MAX}/, refusal(notes: [big]))
    core = FUZZ.core(segments: [], notes: [FUZZ.note('QEMU', 1, 'x' * 7)])
    assert_match(/note segment lies past the end/,
                 assert_raises(Erx::MemoryImage::Refused) { open(core.byteslice(0, core.bytesize - 4)) }.message)
    cpus = Array.new(Erx::MemoryImage::CPU_LIMIT + 1) { FUZZ.registers(0) }
    assert_match(/more than #{Erx::MemoryImage::CPU_LIMIT} CPUs/, refusal(cpus: cpus))
  end

  def test_the_fuzz_target_runs_its_seeds
    FUZZ.seeds.each { |bytes, segments| FUZZ.exercise(bytes, segments) }
    assert_operator FUZZ.run(seconds: 1, seed: 7), :>, 0
  end
end

# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require_relative '../../tools/lib/erx/debug_anchor'
require_relative '../../tools/fuzz/debug_anchor'

# The debug anchor's reader and search (docs/design-debugger.md, "The
# anchor", "Finding the anchor", "Stop slots"): a sealed page gives its
# fields; each broken rule is refused by name; the stop word is outside the
# CRC; the search takes the one anchor of a build with a bundle and refuses
# none or two; the slots and the crash buffer are read only where the image
# holds them.
class DebugAnchorTest < Minitest::Test
  FUZZ = Erx::DebugAnchorFuzz
  ANCHOR = Erx::DebugAnchor
  PAGE = ANCHOR::PAGE
  RAM = FUZZ::RAM

  def read(page) = ANCHOR.read(page, address: RAM)

  def refusal(page)
    assert_raises(ANCHOR::Refused) { read(page) }.message
  end

  def image(bytes) = Erx::MemoryImage.open(Erx::MemoryImage::Bytes.new(bytes))

  def search(bytes, bundle: ->(build) { build == FUZZ::BUILD })
    memory = image(bytes)
    ANCHOR.search(memory, addresses: memory.pages(PAGE), bundle: bundle)
  end

  def test_a_sealed_page_gives_its_fields
    anchor = read(FUZZ.anchor_page('ram' => [[RAM, PAGE], [RAM + (2 * PAGE), 3 * PAGE]]))
    assert_equal FUZZ::BUILD, anchor.build_id
    assert anchor.stopped?
    assert_equal 2, anchor.leader
    assert_equal [RAM + 0x4000, RAM + 0xa000, RAM + 0x9800, RAM + 0x1000],
                 [anchor.slots, anchor.record, anchor.walkers, anchor.kernel_root]
    assert_equal 0, read(FUZZ.anchor_page('walkers' => 0)).walkers
    assert_equal [[RAM, PAGE], [RAM + (2 * PAGE), 3 * PAGE]], anchor.ram.map { |range| [range.base, range.length] }
    refute read(FUZZ.anchor_page('stop' => 0)).stopped?
  end

  # The kernel stores the stop word after it seals the page, so the CRC reads it as zero.
  def test_the_stop_word_is_outside_the_crc
    page = FUZZ.anchor_page('stop' => 0)
    page[ANCHOR::STOP_AT, 4] = [5].pack('L<')
    assert_equal 4, read(page).leader
  end

  def test_each_broken_rule_is_refused_by_name
    flipped = FUZZ.anchor_page
    flipped.setbyte(200, 1)
    {
      FUZZ.anchor_page('magic' => 'ERX DEBUG ANCHOS') => 'does not hold the anchor magic',
      FUZZ.anchor_page('version' => ANCHOR::VERSION - 1) => "is of version #{ANCHOR::VERSION - 1}, not #{ANCHOR::VERSION}",
      FUZZ.anchor_page('crc' => 0) => 'has a crc of zero: the kernel has not sealed it',
      flipped => /has a crc of 0x\h{8}, not 0x\h{8}/,
      FUZZ.anchor_page('stop' => 65) => 'has a stop word of 65, past cpu_limit 64',
      FUZZ.anchor_page('ram' => [[0, PAGE]] * 17) => 'has a map of 17 ranges, past debug_ram_ranges 16',
      FUZZ.anchor_page('ram' => [[RAM + 1, PAGE]]) => 'has a map whose range 0 is not whole pages',
      FUZZ.anchor_page('ram' => [[RAM, 0]]) => 'has a map whose range 0 is not whole pages',
      FUZZ.anchor_page('ram' => [[2**64 - PAGE, 2 * PAGE]]) => 'has a map whose range 0 runs past the address space',
      FUZZ.anchor_page('ram' => [[RAM + PAGE, PAGE], [RAM, PAGE]]) => 'has a map whose range 1 is not after range 0 and apart from it',
      FUZZ.anchor_page('ram' => [[RAM, PAGE], [RAM + PAGE, PAGE]]) => 'has a map whose range 1 is not after range 0 and apart from it'
    }.each do |page, said|
      message = refusal(page)
      assert_match(said.is_a?(Regexp) ? said : /\Athe page at p:0x0000000040000000 #{Regexp.escape(said)}\z/, message)
    end
  end

  # A sealed forgery beside the kernel's anchor makes two candidates even
  # while the kernel's is unsealed, so it is never taken.
  def test_the_search_takes_the_one_anchor_of_a_build_with_a_bundle
    stopped, = FUZZ.seeds.first
    assert_equal RAM + FUZZ::AT.fetch(:anchor), search(stopped).address
    forged, = FUZZ.seeds[1]
    [forged, FUZZ.seeds[4].first].each do |bytes|
      assert_match(/\A2 pages bear the anchor magic .*: p:0x0000000040002000; p:0x000000004000f000\z/,
                   assert_raises(ANCHOR::Refused) { search(bytes) }.message)
    end
    assert_match(/no page that bears the anchor magic names a build with a debug bundle: 1, the first p:0x0000000040002000 names build #{FUZZ::BUILD}\z/,
                 assert_raises(ANCHOR::Refused) { search(stopped, bundle: ->(_) { false }) }.message)
    empty = Erx::MemoryImageFuzz.core(segments: [Erx::MemoryImageFuzz::Segment.new(physical: RAM, bytes: "\0" * PAGE)])
    assert_equal 'no page holds the anchor magic', assert_raises(ANCHOR::Refused) { search(empty) }.message
  end

  # An anchor on a page that two touching segments hold between them is found;
  # a page the image holds only in part is not looked at.
  def test_the_search_looks_at_every_whole_page_of_touching_segments
    page = FUZZ.anchor_page
    split = [Erx::MemoryImageFuzz::Segment.new(physical: RAM - 0x800, bytes: ("\0" * 0x800) + page.byteslice(0, 0x800)),
             Erx::MemoryImageFuzz::Segment.new(physical: RAM + 0x800, bytes: page.byteslice(0x800, PAGE - 0x800))]
    assert_equal RAM, search(Erx::MemoryImageFuzz.core(segments: split)).address
    assert_equal [RAM], image(Erx::MemoryImageFuzz.core(segments: split)).pages(PAGE).to_a
    partial = [Erx::MemoryImageFuzz::Segment.new(physical: RAM, bytes: page.byteslice(0, PAGE - 1))]
    assert_empty image(Erx::MemoryImageFuzz.core(segments: partial)).pages(PAGE).to_a
  end

  def test_the_slots_give_each_published_cpu_and_refuse_an_unknown_state
    stopped, = FUZZ.seeds.first
    memory = image(stopped)
    anchor = search(stopped)
    slots = ANCHOR.cpus(memory, anchor)
    assert_equal [1, 2, 3], slots.map(&:cpu)
    assert_equal [0xdead00, 0x1000, nil], [slots.first.aux, slots.first.regs.fetch('gpr').first, slots.last.regs]
    # Each CPU that published names the thread it was running; one without registers names none.
    assert_equal [0xffff_0000_8101_0000, 0xffff_0000_8102_0000, nil], slots.map(&:thread)
    broken = FUZZ.slots_bytes(FUZZ::SLOTS)
    broken[ANCHOR::SLOT_SIZE * 5, 4] = [9].pack('L<')
    bytes = FUZZ.stop_image(page: FUZZ.anchor_page, slots: {}, record: FUZZ.record)
    bytes[bytes.index(FUZZ.slots_bytes({})), broken.bytesize] = broken
    assert_equal 'the stop slot of cpu 5 holds state 9, which is no stop state',
                 assert_raises(ANCHOR::Refused) { ANCHOR.cpus(image(bytes), anchor) }.message
    away = anchor.with(slots: 0x1000)
    assert_match(/the stop slots at p:0x0000000000001000 are not in the image/, assert_raises(ANCHOR::Refused) { ANCHOR.cpus(memory, away) }.message)
  end

  def test_the_crash_buffer_is_read_as_far_as_its_length_says
    stopped, = FUZZ.seeds.first
    memory = image(stopped)
    anchor = search(stopped)
    assert_equal FUZZ.record, ANCHOR.record(memory, anchor)
    assert_match(/holds no record\z/, assert_raises(ANCHOR::Refused) { ANCHOR.record(memory, anchor.with(record: RAM)) }.message)
    edge = anchor.with(record: RAM + (FUZZ::RAM_PAGES * PAGE) - Erx::CrashFrame::BRIEF_SIZE)
    bytes = stopped.dup
    bytes[bytes.index(FUZZ.record), Erx::CrashFrame::BRIEF_SIZE] = "\0" * Erx::CrashFrame::BRIEF_SIZE
    tail = stopped.bytesize - Erx::CrashFrame::BRIEF_SIZE
    bytes[tail, Erx::CrashFrame::BRIEF_SIZE] = FUZZ.record.byteslice(0, Erx::CrashFrame::BRIEF_SIZE)
    assert_match(/ends outside the image/, assert_raises(ANCHOR::Refused) { ANCHOR.record(image(bytes), edge) }.message)
  end

  def test_the_fuzz_target_runs_its_seeds
    FUZZ.seeds.each { |seed| FUZZ.exercise(*seed) }
    FUZZ.run(seconds: 2, seed: 7)
  end
end

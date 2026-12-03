# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'fileutils'
require 'minitest/autorun'
require 'stringio'
require 'tmpdir'
require_relative '../../tools/lib/erx/debug'
require_relative '../../tools/fuzz/debug_anchor'
require_relative '../fixtures/type_layout_fixture'

# print and list of tools/erx debug over a stop image (docs/design-debugger.md,
# "The lines of print", "The lines of list"): the types of
# test/fixtures/type_layout_*.cpp, built as the bundle's kernel image, laid
# over physical memory the test writes, every encoding's line exact; lists
# through the node itself and through a base part, each of their endings;
# and the refusals of a field and of a name whose definitions differ.
class DebugPrintTest < Minitest::Test
  ANCHOR = Erx::DebugAnchorFuzz
  RAM = ANCHOR::RAM
  # Where the nodes lie, in RAM the image holds; the image ends at IMAGE_END,
  # and the anchor's map allows 64 pages, so past it reads are "not here".
  NODES = 0x16000
  IMAGE_END = ANCHOR::RAM_PAGES * ANCHOR::PAGE

  def p(offset) = format('p:0x%x', RAM + offset)
  def at(offset) = format('p:0x%016x  ', RAM + offset)

  # The lines tools/erx debug prints for command over a stop image whose RAM
  # holds writes, in a tree whose bundle holds the fixture's image, and what
  # it said on standard error.
  def debug(*command, writes: {})
    skip 'print needs ERX_CLANG, ERX_LLD and their LLVM tools' if ENV.fetch('ERX_CLANG', '').empty?
    Dir.mktmpdir('debug-print-test') do |root|
      bundle = Erx::DebugBundle.directory(root: root, build_id: ANCHOR::BUILD)
      FileUtils.mkdir_p(bundle)
      TypeLayoutFixture.build(File.join(bundle, Erx::DebugBundle::KERNEL))
      page = ANCHOR.anchor_page('ram' => [[RAM, 64 * ANCHOR::PAGE]])
      target = File.join(root, 'image')
      File.binwrite(target, ANCHOR.stop_image(page: page, slots: ANCHOR::SLOTS, record: ANCHOR.record, writes: writes))
      out = StringIO.new
      err = StringIO.new
      Erx::Debug.run([target, *command], out: out, err: err, root: root)
      [out.string.lines.map(&:chomp).drop(1).grep_v(/\Asymbols: none: /), err.string]
    end
  end

  NODE = [0x1111, -2, 0x2222, 7].pack('Q<l<x4Q<s<x6') + [0, 0x1004].pack('Q<2') +
         [0x1f, 2].pack('C2') + "erx\0\0\0" + [1, 2, 3, 4, 5, 6].pack('S<6') + "ab\x01cd\x7f".b + "\0\0" +
         [0x04030201, 2, 0xff].pack('L<C2') + "\0" * 6 + [0].pack('Q<') + [1.0].pack('e') + "\0" * 4 +
         [-8].pack('q<') + [0x10, 0].pack('Q<2') + [0xcafe].pack('L<x4')

  def test_print_shows_every_value_of_the_type_in_the_order_of_their_offsets
    lines, err = debug('print', 'Node', p(NODES), writes: { NODES => NODE })
    assert_equal '', err
    assert_equal ["#{at(NODES)}Node 136",
                  "#{at(NODES)}Left.Shared.id 0x0000000000001111", "#{at(NODES + 8)}Left.left 0xfffffffe",
                  "#{at(NODES + 16)}Right.Shared.id 0x0000000000002222", "#{at(NODES + 24)}Right.right 0x0007",
                  "#{at(NODES + 32)}link.next 0x0000000000000000", "#{at(NODES + 40)}link.prev 0x0000000000001004 layout_probe+0x4",
                  "#{at(NODES + 48)}flag 0x00000001", "#{at(NODES + 48)}level 0xffffffff", "#{at(NODES + 48)}on true",
                  "#{at(NODES + 49)}colour 0x02 green", "#{at(NODES + 50)}name |erx...|",
                  *(0..5).map { |i| "#{at(NODES + 56 + (2 * i))}grid[#{i / 3}][#{i % 3}] 0x000#{i + 1}" },
                  "#{at(NODES + 68)}rows[0] |ab.|", "#{at(NODES + 71)}rows[1] |cd.|",
                  "#{at(NODES + 76)}word.whole 0x04030201", *(0..3).map { |i| "#{at(NODES + 76 + i)}word.bytes[#{i}] 0x0#{i + 1}" },
                  "#{at(NODES + 80)}ready 0x02", "#{at(NODES + 81)}small 0xff", "#{at(NODES + 88)}self 0x0000000000000000",
                  "#{at(NODES + 96)}ratio 0000803f", "#{at(NODES + 104)}member f8ffffffffffffff",
                  "#{at(NODES + 112)}method 10000000000000000000000000000000", "#{at(NODES + 128)}inner 0x0000cafe"], lines
  end

  # The type runs past the end of the image: the values before it are shown,
  # then x's line for the first range that cannot be read, and nothing after.
  def test_print_ends_at_the_first_range_it_cannot_read
    lines, = debug('print', 'Plain', p(IMAGE_END - 16), writes: { IMAGE_END - 16 => [0, 3, 9].pack('Q<Cx3L<') })
    assert_equal ["#{at(IMAGE_END - 16)}Plain 32", "#{at(IMAGE_END - 16)}Base.next 0x0000000000000000", "#{at(IMAGE_END - 8)}sign 0xffffffff minus",
                  "#{at(IMAGE_END - 4)}value 0x00000009", "#{at(IMAGE_END)}not here"], lines
  end

  def plain(value, following) = [0, 3, value, following, 0].pack('Q<Cx3L<Q<2')
  def node_lines(offset, value, following)
    ["#{at(offset)}Plain 32", "#{at(offset)}Base.next 0x0000000000000000", "#{at(offset + 8)}sign 0xffffffff minus",
     "#{at(offset + 12)}value 0x#{format('%08x', value)}", "#{at(offset + 16)}next 0x#{format('%016x', following)}",
     "#{at(offset + 24)}owner 0x0000000000000000"]
  end

  # Three nodes through Plain's next, which points at the node itself; each
  # ending of a list from the same nodes, relinked.
  def test_list_follows_a_link_to_the_node_and_says_how_the_list_ended
    a, b, c = [NODES, NODES + 0x40, NODES + 0x80]
    chain = { a => plain(1, RAM + b), b => plain(2, RAM + c), c => plain(3, 0) }
    assert_equal [[*node_lines(a, 1, RAM + b), *node_lines(b, 2, RAM + c), *node_lines(c, 3, 0), 'end: null'], ''],
                 debug('list', 'Plain', p(a), 'next', writes: chain)
    assert_equal [*node_lines(a, 1, RAM + b), *node_lines(b, 2, RAM + c), "truncated: #{format('p:0x%016x', RAM + c)}"],
                 debug('list', 'Plain', p(a), 'next', '2', writes: chain).first
    cyclic = chain.merge(c => plain(3, RAM + b))
    assert_equal "cyclic: #{format('p:0x%016x', RAM + b)}", debug('list', 'Plain', p(a), 'next', writes: cyclic).first.last
    lost = chain.merge(b => plain(2, RAM + 0x30000))
    assert_equal [*node_lines(b, 2, RAM + 0x30000), "#{at(0x30000)}Plain 32", "#{at(0x30000)}not here"],
                 debug('list', 'Plain', p(a), 'next', writes: lost).first.drop(6)
  end

  # Entry's link is its Item part's next, which points at the next node's
  # Item part, 8 bytes in: each node starts at the link less 8, and a field
  # path may leave the base part out.
  def test_list_through_a_base_parts_link_starts_each_node_at_the_part_less_its_offset
    a, b = [NODES, NODES + 0x40]
    entry = ->(tag, following, value) { [tag, following, value].pack('Q<2L<x4') }
    nodes = { a => entry.(0xa, RAM + b + 8, 1), b => entry.(0xb, RAM + a + 8, 2) }
    lines, err = debug('list', 'Entry', p(a), 'next', writes: nodes)
    assert_equal '', err
    assert_equal ["#{at(a)}Entry 24", "#{at(a)}Head.tag 0x000000000000000a", "#{at(a + 8)}Item.next 0x#{format('%016x', RAM + b + 8)}",
                  "#{at(a + 16)}value 0x00000001", "#{at(b)}Entry 24", "#{at(b)}Head.tag 0x000000000000000b",
                  "#{at(b + 8)}Item.next 0x#{format('%016x', RAM + a + 8)}", "#{at(b + 16)}value 0x00000002", 'end: the first node'], lines
    assert_equal lines, debug('list', 'Entry', p(a), 'Item.next', writes: nodes).first
  end

  def test_a_field_that_names_no_one_pointer_and_a_name_whose_definitions_differ_are_refused
    { %w[nope] => 'nope names no member of Plain', %w[value] => 'value is not a pointer',
      %w[owner] => 'owner points at Node, which encloses it nowhere in Plain', %w[next.] => 'not a field path: next.',
      %w[next 0] => 'list N 0 is outside 1..1024', %w[next 1025] => 'list N 1025 is outside 1..1024' }.each do |words, said|
      assert_equal "#{'list: ' unless said.start_with?('list N')}#{said}\n", debug('list', 'Plain', p(NODES), *words).last, words.inspect
    end
    assert_equal "list: id names 2 members of Node: Left.Shared.id, Right.Shared.id\n", debug('list', 'Node', p(NODES), 'id').last
    assert_equal "print: Clash has definitions that differ, in type_layout_a.cpp and in type_layout_b.cpp\n",
                 debug('print', 'Clash', p(NODES)).last
    assert_equal "print needs a TYPE and an ADDRESS\n", debug('print', 'Plain').last
  end
end

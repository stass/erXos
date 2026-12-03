# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'minitest/autorun'
require 'tmpdir'
require_relative '../../tools/lib/erx/debug_print'
require_relative '../../tools/lib/erx/runner'
require_relative '../fixtures/type_layout_fixture'

# The layouts print and list read memory by (docs/design-debugger.md,
# "Walkers"): test/fixtures/type_layout_a.cpp and type_layout_b.cpp built
# with ERX_CLANG, linked into one image of two units, and read back through
# llvm-dwarfdump as a debug bundle's kernel image is; and Thread of the
# tree's own kernel image, where a bundle has been built.
class TypeLayoutTest < Minitest::Test
  L = Erx::TypeLayout
  ROOT = File.expand_path('../..', __dir__)

  def scalar(encoding, size, **rest) = L::Scalar.new(encoding: encoding, size: size, signed: encoding == 'signed', **rest)
  def member(name, offset, type, bits: nil) = L::Member.new(name: name, offset: offset, type: type, base: false, bits: bits)
  def base(record, offset) = L::Member.new(name: record.name, offset: offset, type: record, base: true, bits: nil)

  def layout(name)
    skip 'layouts need ERX_CLANG, ERX_LLD and their LLVM tools' if ENV.fetch('ERX_CLANG', '').empty?
    Dir.mktmpdir('type-layout-test') do |directory|
      image = File.join(directory, 'image.debug')
      toolchain = TypeLayoutFixture.build(image)
      L.read(image, name: name, toolchain: toolchain, runner: Erx::Runner.new(owner_root: directory, log_dir: File.join(directory, 'logs')))
    end
  end

  # Node's layout as the fixture declares it, written out by hand: two bases
  # that share Shared, a member class, bit fields of each encoding, a char
  # array, nested arrays, a union, the encodings print shows as bytes, and an
  # anonymous structure; the static member left out.
  def test_a_class_lays_out_exactly
    u32 = scalar('unsigned', 4)
    shared = L::Record.new(name: 'Shared', size: 8, members: [member('id', 0, scalar('unsigned', 8))])
    link = L::Record.new(name: 'fx::Link', size: 16, members: [member('next', 0, scalar('pointer', 8, target: 'fx::Link')),
                                                                member('prev', 8, scalar('pointer', 8, target: 'fx::Link'))])
    word = L::Record.new(name: 'Word', size: 4, members: [member('whole', 0, u32), member('bytes', 0, L::Elements.new(element: scalar('unsigned', 1), counts: [4]))])
    colour = scalar('enum', 1, enumerators: { 1 => %w[red crimson], 2 => %w[green], 0xff => %w[blue] })
    expected = L::Record.new(name: 'Node', size: 136, members: [
      base(L::Record.new(name: 'Left', size: 16, members: [base(shared, 0), member('left', 8, scalar('signed', 4))]), 0),
      base(L::Record.new(name: 'Right', size: 16, members: [base(shared, 0), member('right', 8, scalar('signed', 2))]), 16),
      member('link', 32, link),
      member('flag', 48, u32, bits: L::Bits.new(shift: 0, width: 1)),
      member('level', 48, scalar('signed', 4), bits: L::Bits.new(shift: 1, width: 3)),
      member('on', 48, scalar('bool', 1), bits: L::Bits.new(shift: 4, width: 1)),
      member('colour', 49, colour, bits: L::Bits.new(shift: 0, width: 4)),
      member('name', 50, L::Elements.new(element: scalar('char', 1), counts: [6])),
      member('grid', 56, L::Elements.new(element: scalar('unsigned', 2), counts: [2, 3])),
      member('rows', 68, L::Elements.new(element: scalar('char', 1), counts: [2, 3])),
      member('word', 76, word),
      member('ready', 80, scalar('bool', 1)),
      member('small', 81, scalar('signed', 1)),
      member('self', 88, scalar('pointer', 8, target: 'Node')),
      member('ratio', 96, scalar('bytes', 4)),
      member('member', 104, scalar('bytes', 8)),
      member('method', 112, scalar('bytes', 16)),
      member(nil, 128, L::Record.new(name: nil, size: 4, members: [member('inner', 0, u32)]))
    ])
    assert_equal expected, layout('Node')
  end

  # Shared is defined alike in both units and folds; Clash is not and is
  # refused with both units named; a typedef names its record.
  def test_definitions_fold_only_when_their_layouts_are_equal
    assert_equal 8, layout('Shared').size
    error = assert_raises(L::Refused) { layout('Clash') }
    assert_equal 'Clash has definitions that differ, in type_layout_a.cpp and in type_layout_b.cpp', error.message
    assert_equal 'Plain', layout('Plain_alias').name
    assert_equal 'Colour is not a class, structure or union', assert_raises(L::Refused) { layout('Colour') }.message
    assert_equal "Nope: no definition in the image's debug information", assert_raises(L::Refused) { layout('Nope') }.message
    assert_equal 'not a type name: a b', assert_raises(L::Refused) { L.read('-', name: 'a b', toolchain: nil, runner: nil) }.message
  end

  # A class that is only declared, and has no name to look its definition
  # up by, is refused naming the entry, as is a base part without a name,
  # virtual or not.
  def test_an_unnamed_type_a_layout_must_name_is_refused
    unit = "0x0000000b: DW_TAG_compile_unit\n              DW_AT_name\t(\"u.cpp\")\n\n" \
           "0x00000010:   DW_TAG_structure_type\n                DW_AT_name\t(\"Holder\")\n                DW_AT_byte_size\t(0x08)\n\n"
    unnamed = "0x00000030:   DW_TAG_structure_type\n                DW_AT_declaration\t(true)\n\n"
    { 'member' => "DW_TAG_member\n                  DW_AT_name\t(\"inner\")",
      'base' => "DW_TAG_inheritance\n                  DW_AT_accessibility\t(DW_ACCESS_public)",
      'virtual base' => "DW_TAG_inheritance\n                  DW_AT_virtuality\t(DW_VIRTUALITY_virtual)" }.each do |what, entry|
      dump = "#{unit}0x00000020:     #{entry}\n                  DW_AT_type\t(0x00000030 \"\")\n" \
             "                  DW_AT_data_member_location\t(0x00)\n\n#{unnamed}"
      error = assert_raises(L::Refused, what) { L.project(dump, name: 'Holder') }
      assert_equal 'the DW_TAG_structure_type at 0x00000030 has no name', error.message
    end
  end

  # Thread of the kernel image of the tree's newest debug bundle: its size
  # is the one the dumper gives Thread's definition, every value lies inside
  # it, and its bases are laid out from the units that define them.
  def test_the_kernels_thread_lays_out
    kernel = Dir.glob(File.join(ROOT, 'build/debug/*/kernel.debug')).max_by { |path| File.mtime(path) }
    skip 'the tree holds no debug bundle' if kernel.nil?

    toolchain = Erx::FiascoToolchain.from_environment
    Dir.mktmpdir('type-layout-kernel') do |directory|
      thread = L.read(kernel, name: 'Thread', toolchain: toolchain, runner: Erx::Runner.new(owner_root: directory, log_dir: directory))
      listed = IO.popen([toolchain.program('dwarfdump'), '--name=Thread', kernel], &:read)
      size = listed.scan(/DW_TAG_class_type\n(?:\s+DW_AT_(?!declaration)\w+\t\(.*\)\n)*?\s+DW_AT_byte_size\t\((0x\h+)\)/).flatten.uniq
      assert_equal [thread.size], size.map(&:hex)
      values = Erx::DebugPrint.values(thread)
      assert(values.all? { |value| value.offset + value.length <= thread.size })
      assert_includes thread.members.select(&:base).map(&:name), 'Receiver'
      assert(values.any? { |value| value.parts.any? { |part| part.name == 'Kobject' } })
    end
  end
end

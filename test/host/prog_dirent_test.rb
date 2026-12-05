# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true
# erx-gate: sanitizers

require 'minitest/autorun'
require 'open3'
require 'tmpdir'
require_relative '../../tools/lib/erx/generated'

# liberx's conversion of a native program's listing page into getdents64's records
# (liberx/program/dirent.c, docs/design-programs.md, "Listing a directory") through
# test/fixtures/prog_dirent_driver.c, under the address and undefined sanitizers: each
# packed entry becomes a record of d_ino from the qid's path, d_off, a d_reclen rounded to
# 8 and d_type, its name NUL-terminated; a page that is not whole entries, a bad name, an
# offset past OFF_MAX or records that do not fit is EIO; and getdents64's Count is eight
# ninths of the buffer, none below what one entry of a 255-byte name needs. The seeded
# fault, an entry length off by one, must fail the cases.
class ProgDirentTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)
  Erx::Generated.ensure(root: ROOT)
  DIRENT = 'liberx/program/dirent.c'
  SOURCES = [DIRENT, 'test/fixtures/prog_dirent_driver.c'].freeze
  FLAGS = ['-std=c17', '-Wall', '-Wextra', '-Werror', '-pedantic', '-O1', '-g',
           '-fsanitize=address,undefined', '-fno-sanitize-recover=undefined'].freeze
  COMPILER = ENV.fetch('ERX_CLANG', 'clang')
  EIO = "-#{Errno::EIO::Errno}"
  MOUNT = (1 << 62) + 1

  def packed(name, offset: 1, type: 8, path: 7, length: name.bytesize)
    ([0x80, 0, path, offset, type, length].pack('CVQ<Q<CS<') + name.b).unpack1('H*')
  end

  CASES = {
    'two entries' => [2048, [['a', { offset: 1 }], ['bc', { offset: 2 }]], ['48', '7 1 24 8 a', '7 2 24 8 bc']],
    'a 255-byte name' => [2048, [['n' * 255]], ['280', "7 1 280 8 #{'n' * 255}"]],
    'a mount entry' => [2048, [['tmp', { offset: MOUNT, type: 4, path: 0 }]], ['24', "0 #{MOUNT} 24 4 tmp"]],
    'the end' => [2048, [], ['0']],
    'a name of five rounds up' => [2048, %w[abcde], ['32', '7 1 32 8 abcde']]
  }.freeze

  REFUSED = {
    'a cut entry' => ->(t) { t.packed('ab')[0, 40] },
    'a length past the page' => ->(t) { t.packed('abc', length: 9) },
    'an empty name' => ->(t) { t.packed('') },
    'a NUL in a name' => ->(t) { t.packed("a\0b") },
    'a slash in a name' => ->(t) { t.packed('a/b') },
    'an offset past OFF_MAX' => ->(t) { t.packed('a', offset: 1 << 63) },
    'trailing bytes' => ->(t) { "#{t.packed('a')}00" }
  }.freeze

  def page(names)
    names.map { |name, options| packed(name, **(options || {})) }.join
  end

  def test_pages_convert_into_records
    with_driver(File.read(File.join(ROOT, DIRENT))) do |driver|
      CASES.each { |name, (length, names, lines)| assert_equal lines, answers(driver, length, page(names)), name }
    end
  end

  def test_malformed_pages_are_eio
    with_driver(File.read(File.join(ROOT, DIRENT))) do |driver|
      REFUSED.each { |name, make| assert_equal [EIO], answers(driver, 2048, make.call(self)), name }
      assert_equal [EIO], answers(driver, 47, page(%w[a bc])), 'records one byte past the buffer'
    end
  end

  # The handler's Count for a buffer: 8/9 of it, 0 below 279 (24 bytes and a 255-byte name),
  # at most a slot.
  def test_count_is_eight_ninths_of_the_buffer
    with_driver(File.read(File.join(ROOT, DIRENT))) do |driver|
      { 313 => '0', 314 => '279', 2048 => '1820', 1 << 20 => 'slot' }.each do |length, want|
        got = answers(driver, length, 'count').first
        want == 'slot' ? assert_operator(got.to_i, :<, 1 << 20) : assert_equal(want, got, length.to_s)
      end
    end
  end

  def test_an_entry_length_off_by_one_is_caught
    source = File.read(File.join(ROOT, DIRENT))
    original = "\t\tat += ERX_P9_DIRENT_FIXED + len;\n"
    assert_equal 1, source.scan(original).size
    with_driver(source.sub(original, "\t\tat += ERX_P9_DIRENT_FIXED + len + 1;\n")) do |driver|
      refute_equal CASES['two entries'].last, answers(driver, 2048, page(%w[a bc]))
    end
  end

  private

  def answers(driver, length, hex)
    output, = Open3.capture2e(driver, length.to_s, hex, stdin_data: '')
    output.lines.map(&:chomp)
  end

  def with_driver(dirent)
    Dir.mktmpdir('erx-prog-dirent-') do |directory|
      source = File.join(directory, 'dirent.c')
      File.write(source, dirent)
      driver_source = File.join(ROOT, SOURCES.last)
      binary = File.join(directory, 'driver')
      includes = ['-I', ROOT, '-I', File.join(ROOT, 'include'), '-I', File.join(ROOT, 'build/gen/include')]
      output, status = Open3.capture2e(COMPILER, *FLAGS, *includes, source, driver_source, '-o', binary, stdin_data: '')
      assert status.success?, "compiling the driver failed:\n#{output}"
      yield binary
    end
  end
end

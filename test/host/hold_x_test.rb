# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true
# erx-gate: sanitizers

require 'fileutils'
require 'minitest/autorun'
require 'open3'
require 'tmpdir'
require_relative '../../tools/lib/erx/abi'
require_relative '../../tools/lib/erx/debug_x'

# The lines of x (docs/design-debugger.md, "The lines of x"): the tool's
# printer and a host build of the prompt's, kernel/core/hold_x.c over the
# generated unit table, each print every line of one golden file.
class HoldXTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)
  GOLDEN = File.join(ROOT, 'test/fixtures/hold_x_lines.txt')
  Row = Data.define(:kind, :space, :address, :data, :name, :offset, :line)

  def rows
    File.readlines(GOLDEN, chomp: true).reject { |text| text.start_with?('#') }.map do |text|
      Row.new(*text.split("\t", -1).map { |field| field == '-' ? nil : field })
    end
  end

  def test_the_tools_printer_gives_every_golden_line
    rows.each do |row|
      address = Integer(row.address, 16)
      printed = if row.kind == 'unread'
                  Erx::DebugX.unread(space: row.space, address: address, why: row.data)
                else
                  Erx::DebugX.line(unit: Erx::DebugX::BY_LETTER.fetch(row.kind), space: row.space, address: address,
                                   bytes: [row.data].pack('H*'), symbol: row.name && [row.name, Integer(row.offset, 16)])
                end
      assert_equal row.line, printed
    end
  end

  def test_the_prompts_printer_gives_every_golden_line
    assert_equal rows.map(&:line), run_driver(File.read(GOLDEN)).lines(chomp: true)
  end

  # The longest line the units allow fits the prompt's buffer: a symbol of
  # hold_symbol_name_max bytes at the largest offset, in the longest space.
  def test_the_longest_line_fits_the_prompts_buffer
    max = Erx::ABI::Generated::SCHEMA.constants
    name = 'n' * max.fetch('hold_symbol_name_max').value
    space = "cpu#{max.fetch('cpu_limit').value - 1}"
    input = ['g', space, 'ffffffffffffffff', 'ff' * 8, name, 'ffffffffffffffff', 'x'].join("\t")
    line = run_driver("#{input}\n").chomp
    assert_equal Erx::ABI::Generated::SCHEMA.then { |s| line_max(s) }, line.size
    assert_equal line, Erx::DebugX.line(unit: Erx::DebugX::DEFAULT, space: space, address: 2**64 - 1,
                                        bytes: "\xff".b * 8, symbol: [name, 2**64 - 1])
  end

  # Without a letter x takes the 8-byte unit, which shows a symbol; a byte
  # unit's line shows its block's bytes beside it.
  def test_the_units_are_the_rows
    assert_equal %w[b h l g], Erx::DebugX::UNITS.map(&:letter)
    assert_equal 'g', Erx::DebugX::DEFAULT.letter
    assert_equal [16, 16, 16, 8], Erx::DebugX::UNITS.map(&:span)
    assert_equal 4096, Erx::ABI::Generated::SCHEMA.constants.fetch('hold_read_max').value
  end

  private

  def line_max(schema)
    Erx::ABI::DebugUnits.line_max(schema.units, cpu_limit: schema.constants.fetch('cpu_limit').value,
                                                name_max: schema.constants.fetch('hold_symbol_name_max').value)
  end

  def run_driver(input)
    plan = Erx::ABI::Generator.plan(root: ROOT)
    Dir.mktmpdir('hold-x-test') do |directory|
      FileUtils.mkdir_p(File.join(directory, 'erx/core'))
      File.write(File.join(directory, 'erx/core/abi_hold_commands.h'), plan.files.fetch('include/erx/core/abi_hold_commands.h'))
      binary = File.join(directory, 'driver')
      sanitizers = ENV.fetch('ERX_SANITIZERS', '').split(',').reject(&:empty?)
      flags = sanitizers.empty? ? [] : ["-fsanitize=#{sanitizers.join(',')}", '-fno-omit-frame-pointer', '-fno-sanitize-recover=all']
      execute(ENV.fetch('ERX_CLANG', 'clang'), '-std=c17', '-D_DEFAULT_SOURCE', '-Wall', '-Wextra', '-Werror',
              *flags, '-I', directory, '-I', File.join(ROOT, 'include'), '-o', binary,
              File.join(ROOT, 'kernel/core/hold_x.c'), File.join(ROOT, 'test/fixtures/hold_x_driver.c'))
      output, status = Open3.capture2('gtimeout', '-k', '10', '60', binary, stdin_data: input)
      assert status.success?, "the driver failed:\n#{output}"
      output
    end
  end

  def execute(*argv)
    output, status = Open3.capture2e(*argv)
    assert status.success?, "#{argv.first} failed:\n#{output}"
  end
end

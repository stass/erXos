# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

require 'fileutils'
require 'minitest/autorun'
require 'open3'
require 'stringio'
require 'tmpdir'
require_relative '../../tools/lib/erx/abi'
require_relative '../../tools/lib/erx/debug'
require_relative '../../tools/fuzz/debug_record'

# The debugger's command table (docs/design-debugger.md, "Commands"): the
# command rows of abi/kernel.txt reach the tool through tools/generated/abi.rb
# and the prompt through include/erx/core/abi_hold_commands.h, each table
# agrees with the rows, and the generator refuses a row that breaks a rule.
class AbiCommandsTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)
  LIMIT = ['gtimeout', '-k', '10', '60'].freeze
  # Prints each row of the prompt's table, a field a tab-separated column, NULL as -.
  PRINTER = <<~C
    #include <stdio.h>
    #include <erx/core/abi_hold_commands.h>

    static const char *
    shown(const char *text)
    {
    \treturn (text == NULL ? "-" : text);
    }

    int
    main(void)
    {
    \tfor (size_t i = 0; i < ERX_HOLD_COMMANDS; i++) {
    \t\tconst erx_hold_command_t *command = &erx_hold_commands[i];

    \t\tprintf("%s\\t%s\\t%s\\t%u\\t%s\\n", shown(command->name), shown(command->ddb),
    \t\t    shown(command->units), (unsigned)command->arity, shown(command->help));
    \t}
    \tprintf("%d %d\\n", (int)ERX_HOLD_COMMAND_SHOW_PANIC, (int)ERX_HOLD_COMMAND_X);
    \treturn (0);
    }
  C

  def setup
    @plan = Erx::ABI::Generator.plan(root: ROOT)
    @rows = @plan.schema.commands
  end

  # The tool's table is the rows as the plan validated them, and its help
  # prints each row's line in the table's order; each name and ddb name finds its row,
  # and a name with a unit letter its row and the letter.
  def test_the_tools_table_is_the_rows
    assert_equal @rows, Erx::ABI::Generated::SCHEMA.commands
    assert_equal @rows.map(&:help_line), help_of_the_tool
    assert_equal @rows.map(&:name), @rows.map(&:name).sort
    @rows.flat_map { |row| [row.name, row.ddb].compact.map { |name| [name, row] } }.each do |name, row|
      assert_equal [row, [], nil], Erx::Debug.send(:lookup, name.split), name
    end
    assert_equal [@rows.find { |row| row.name == 'x' }, ['0'], 'b'], Erx::Debug.send(:lookup, %w[x/b 0])
  end

  # The kernel's table, compiled as C17 and printed, holds the prompt's rows
  # and no others, each with its names, unit letters, arity and the line of
  # help the tool prints for it.
  def test_the_kernels_table_is_the_prompts_rows
    prompt = @rows.select(&:prompt)
    expected = prompt.map { |row| [row.name, row.ddb || '-', row.units || '-', row.arity.to_s, row.help_line].join("\t") }
    lines = run_printer
    assert_equal expected, lines[0...-1]
    assert_equal [prompt.index { |row| row.name == 'show panic' }, prompt.index { |row| row.name == 'x' }].join(' '), lines.last
    assert_equal %w[bt bt\ thread cpus help log regs reset show\ panic thread threads trace x], prompt.map(&:name)
  end

  def test_x_takes_its_unit_letters_and_reset_needs_a_held_board
    x = @rows.find { |row| row.name == 'x' }
    assert_equal ['bhlg', ['ADDRESS[,COUNT]'], 1], [x.units, x.arguments, x.arity]
    assert_equal 'a held board', @rows.find { |row| row.name == 'reset' }.need_words
  end

  # Each row says what it reads of the build: help nothing, bt the kernel
  # symbol table, inspect the debug bundle's walkers.
  def test_each_row_says_what_it_reads_of_the_build
    builds = @rows.to_h { |row| [row.name, row.build] }
    assert_equal %w[nothing symbols bundle], builds.values_at('help', 'bt', 'inspect')
  end

  # Seeded faults: each breaks one rule of the rows, and the generator
  # refuses the whole plan at that row.
  def test_rows_that_break_a_rule_are_refused
    {
      ->(text) { text.sub('command now time nothing tool', 'command now hours nothing tool') } => /unknown need hours/,
      ->(text) { text.sub('command now time nothing tool', 'command now time disk tool') } => /unknown build disk/,
      ->(text) { text.sub('command now time nothing tool', 'command now time nothing "tool"') } =>
        /quoted token is not permitted here/,
      ->(text) { text.sub('command now time nothing tool', 'command now time nothing shell') } => /unknown place shell/,
      ->(text) { text.sub('command stop control nothing tool', 'command cpus control nothing tool') } =>
        /duplicate command name cpus/,
      ->(text) { text.sub('command detach control nothing tool -', 'command detach control nothing tool where') } =>
        /duplicate command name where/,
      ->(text) { text.sub('command back time nothing tool', 'command back time nothing prompt') } =>
        /the prompt cannot serve back, which needs time/,
      ->(text) { text.sub('command threads memory symbols prompt', 'command threads memory bundle prompt') } =>
        /the prompt cannot serve threads, which reads the debug bundle/,
      ->(text) { text.sub('"ADDRESS LENGTH read|write|access"', '"ADDRESS length"') } => /invalid argument "length"/,
      ->(text) { text.sub('"TYPE ADDRESS"', '"TYPE  ADDRESS"') } => /not words one space apart/,
      ->(text) { text.sub('command "show panic"', 'command "show  panic"') } => /invalid command name/,
      ->(text) { text.sub('command stop control nothing tool', 'command "\\x1b]0;t\\x07" control nothing prompt') } =>
        /invalid command name/,
      ->(text) { text.sub('command detach control nothing tool - - "', 'command detach control nothing tool - "') } =>
        /expected command NAME NEED BUILD PLACE DDB ARGUMENTS HELP/,
      ->(text) { text.gsub(/^command (\S+|"[^"]*") (\S+) (\S+) prompt /, 'command \1 \2 \3 tool ') } => /no prompt rows/
    }.each do |seed, message|
      error = assert_raises(Erx::ABI::SchemaError) { seeded_plan(&seed) }
      assert_match message, error.message
    end
  end

  private

  def help_of_the_tool
    Dir.mktmpdir('abi-commands-test') do |directory|
      path = File.join(directory, 'record')
      File.binwrite(path, Erx::DebugRecordFuzz.stop_record(leader: 0, cpus: [{ 'state' => 'leader' }], trace: [],
                                                           frames: [], text: ''))
      out = StringIO.new
      assert_equal 0, Erx::Debug.run(['-n', path, 'help'], out: out, err: StringIO.new)
      out.string.lines.map(&:chomp).drop(1)
    end
  end

  def run_printer
    Dir.mktmpdir('abi-commands-test') do |directory|
      FileUtils.mkdir_p(File.join(directory, 'erx/core'))
      File.write(File.join(directory, 'erx/core/abi_hold_commands.h'),
                 @plan.files.fetch('include/erx/core/abi_hold_commands.h'))
      File.write(File.join(directory, 'printer.c'), PRINTER)
      binary = File.join(directory, 'printer')
      execute(clang, '-std=c17', '-Wall', '-Wextra', '-Werror', '-pedantic', '-I', directory, '-o', binary,
              File.join(directory, 'printer.c'))
      execute(binary).lines.map(&:chomp)
    end
  end

  def clang = ENV.fetch('ERX_CLANG', 'clang')

  def execute(*argv)
    output, status = Open3.capture2e(*LIMIT, *argv, stdin_data: '')
    assert status.success?, "#{argv.first} failed:\n#{output}"
    output
  end

  # The plan of a copy of abi/ whose kernel.txt seed rewrote.
  def seeded_plan(&seed)
    Dir.mktmpdir('erx-abi-commands-seed-') do |root|
      FileUtils.cp_r(File.join(ROOT, 'abi'), root)
      FileUtils.mkdir_p(File.join(root, File.dirname(Erx::Kconfig::FIASCO_KERNEL_DEFCONFIG)))
      FileUtils.cp(File.join(ROOT, Erx::Kconfig::FIASCO_KERNEL_DEFCONFIG), File.join(root, Erx::Kconfig::FIASCO_KERNEL_DEFCONFIG))
      path = File.join(root, 'abi/kernel.txt')
      text = File.read(path)
      seeded = seed.call(text)
      refute_equal text, seeded
      File.write(path, seeded)
      Erx::ABI::Generator.plan(root: root)
    end
  end
end

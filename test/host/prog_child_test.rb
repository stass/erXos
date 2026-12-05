# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true
# erx-gate: sanitizers

require 'minitest/autorun'
require 'open3'
require 'tmpdir'
require_relative '../../tools/lib/erx/generated'

# The child table (liberx/program/child.c), a pure state machine, through
# test/fixtures/prog_child_driver.c: every table of three entries over every
# state and a small set of pids, and a full one, each wait, start and exit
# checked against child.h, under the address and undefined sanitizers
# (docs/design-programs.md, "The event executor"). Each seeded fault must
# fail the driver.
class ProgChildTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)
  Erx::Generated.ensure(root: ROOT)
  TABLE = 'liberx/program/child.c'
  DRIVER = 'test/fixtures/prog_child_driver.c'
  FLAGS = ['-std=c17', '-Wall', '-Wextra', '-Werror', '-pedantic', '-O1', '-g',
           '-fsanitize=address,undefined', '-fno-sanitize-recover=undefined'].freeze
  COMPILER = ENV.fetch('ERX_CLANG', 'clang')

  # A seeded fault and the edit that plants it.
  MUTANTS = {
    'a wait sees a child that liberx reaps' =>
      ['(child->state != ERX_PROG_CHILD_RUNS && child->state != ERX_PROG_CHILD_ENDED)',
       '(child->state == ERX_PROG_CHILD_FREE)'],
    'an end is not final' => ['c->at[at].state != ERX_PROG_CHILD_RUNS', 'c->at[at].state == ERX_PROG_CHILD_FREE'],
    'a start overwrites an exit it came after' =>
      ["\tif (entry_of(c, pid) < ERX_PROG_CHILDREN_MAX)\n\t\treturn (true);\n", ''],
    'a wait with nothing ended takes a running child' =>
      ['if (exited && child->state == ERX_PROG_CHILD_ENDED) {', 'if (exited) {']
  }.freeze

  def test_every_table_agrees_with_the_header
    with_driver(File.join(ROOT, TABLE)) { |driver| assert_equal "ok\n", run_driver(driver) }
  end

  def test_seeded_faults_are_caught
    source = File.read(File.join(ROOT, TABLE))
    Dir.mktmpdir('erx-prog-child-mutant-') do |directory|
      MUTANTS.each do |name, (original, replacement)|
        assert_equal 1, source.scan(original).size, "mutant #{name} must edit exactly one place"
        path = File.join(directory, "#{name.tr(' ', '-')}.c")
        File.write(path, source.sub(original, replacement))
        with_driver(path) { |driver| refute_equal "ok\n", run_driver(driver), "seeded fault not caught: #{name}" }
      end
    end
  end

  private

  def with_driver(table)
    Dir.mktmpdir('erx-prog-child-') do |directory|
      binary = File.join(directory, 'driver')
      includes = ['-I', ROOT, '-I', File.join(ROOT, 'include'), '-I', File.join(ROOT, 'build/gen/include')]
      output, status = Open3.capture2e(COMPILER, *FLAGS, *includes, table, File.join(ROOT, DRIVER),
                                       '-o', binary)
      assert status.success?, "compiling the driver failed:\n#{output}"
      yield binary
    end
  end

  def run_driver(driver)
    output, = Open3.capture2e({ 'ASAN_OPTIONS' => 'detect_leaks=0' }, driver, stdin_data: '')
    output
  end
end

# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true
# erx-gate: sanitizers

require 'minitest/autorun'
require 'open3'
require 'tmpdir'
require_relative '../../tools/lib/erx/sanitizer_environment'

# The file core's two shared modules (docs/design-file-requests.md, "Pages, cells and ordered
# lookups are one module each"): liberx/erx_file_reserve.c, the reserve and its cell sets, and
# liberx/erx_avl.c, the balanced tree and the order of names, driven directly by
# test/fixtures/file_reserve_driver.c under the address and undefined sanitizers, and the row
# "One reserve for /tmp and the owners" of "Tests", /tmp's tree beside a bare cell set standing
# in for an owner over one reserve. Seeded faults: a spare page left unzeroed, a cell set that
# counts one page short, an owner's end that keeps its cell pages, and a link that never
# rebalances must each make a mode fail.
class ErxFileReserveTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)
  COMPILER = ENV.fetch('ERX_CLANG', 'clang')
  RESERVE = File.join(ROOT, 'liberx/erx_file_reserve.c')
  AVL = File.join(ROOT, 'liberx/erx_avl.c')
  SOURCES = [File.join(ROOT, 'liberx/erx_tmp_tree.c'), RESERVE, AVL].freeze
  FLAGS = ['-std=c17', '-Wall', '-Wextra', '-Werror', '-pedantic', '-O1', '-g',
           '-fsanitize=address,undefined', '-fno-sanitize-recover=undefined'].freeze

  # A seeded fault: its file, the edit that plants it, and the modes that must fail on it.
  MUTANTS = {
    'a spare page left unzeroed' =>
      [RESERVE, "\t\tbzero(page, ERX_FILE_RESERVE_PAGE);\n", '', %w[reserve shared]],
    'a cell set that counts one page short' =>
      [RESERVE, '(n - c->nfree + c->per_page - 1) / c->per_page', '(n - c->nfree) / c->per_page', %w[reserve]],
    "an owner's end that keeps its cell pages" =>
      [RESERVE, "\twhile (c->pages != NULL)\n\t\terx_file_reserve_give(r, pop(&c->pages));\n", "\t(void)r;\n",
       %w[reserve shared]],
    'a link that never rebalances' =>
      [AVL, "\t\t\trebalance(root, p);\n\t\t\treturn;\n",
       "\t\t\t(void)root;\n\t\t\treturn;\n", %w[avl]]
  }.freeze

  def test_reserve_and_cells = assert_equal("reserve ok\n", run_mode(SOURCES, 'reserve'))
  def test_balanced_tree_and_names = assert_equal("avl ok\n", run_mode(SOURCES, 'avl'))
  def test_one_reserve_for_tmp_and_the_owners = assert_equal("shared ok\n", run_mode(SOURCES, 'shared'))

  def test_seeded_faults_are_caught
    Dir.mktmpdir('erx-file-reserve-mutant-') do |work|
      MUTANTS.each do |name, (file, original, replacement, modes)|
        source = File.read(file)
        assert_equal 1, source.scan(original).size, "mutant #{name} must edit exactly one place"
        seeded = File.join(work, "#{name.delete('^a-z')}.c")
        File.write(seeded, source.sub(original, replacement))
        sources = SOURCES.map { |path| path == file ? seeded : path }
        modes.each do |mode|
          refute_equal "#{mode} ok\n", run_mode(sources, mode), "seeded fault not caught by #{mode}: #{name}"
        end
      end
    end
  end

  private

  # What the driver built over sources prints in mode, or its errors when it fails.
  def run_mode(sources, mode)
    Dir.mktmpdir('erx-file-reserve-') do |work|
      program = File.join(work, 'driver')
      output, status = Open3.capture2e(COMPILER, *FLAGS, '-I', File.join(ROOT, 'include'),
                                       '-I', File.join(ROOT, 'liberx'),
                                       File.join(ROOT, 'test/fixtures/file_reserve_driver.c'), *sources,
                                       '-o', program, stdin_data: '')
      assert status.success?, output
      output, errors, status = Open3.capture3(Erx::SanitizerEnvironment.call(compiler: COMPILER),
                                              'gtimeout', '-k', '10', '300', program, mode, stdin_data: '')
      status.success? ? output : "#{output}#{errors}"
    end
  end
end

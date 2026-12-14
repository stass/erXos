# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true
# erx-gate: sanitizers

require 'minitest/autorun'
require 'open3'
require 'tmpdir'
require_relative '../fixtures/erlang_build'
require_relative '../../tools/lib/erx/pack_fuzz'
require_relative '../../tools/lib/erx/sanitizer_environment'

# /tmp's tree in C (liberx/erx_tmp_tree.c, docs/design-file-requests.md, "Trees") against
# erx_ramfs_core, the same tree in Erlang, which stays in the tree as its oracle
# ("The step against the oracle"): test/erlang/erx_tmp_tree_diff.erl steps random request
# sequences through erx_ramfs_core and writes down each reply and each sequence's final tree,
# and test/fixtures/tmp_tree_driver.c, under the address and undefined sanitizers, replays them
# through the C tree, meeting each short answer with pages, which must give the same replies
# and the same trees. The driver's counting mode runs the rows of "Counting tests" that concern
# the tree, and its "handles" mode the row "A handle is answered once". Seeded faults: an append
# that writes at the handle's offset, a cap that is not checked, a rename that skips the
# ancestor check, a clunk that keeps its charge and inode numbers drawn from a counter in the
# tree state must each make the trees differ; a write that takes pages the reserve lacks must
# make the fuzz target fail; an open's handle made of its node's inode number must end the other
# open; and a freed cell that is never taken again must pass the memory bound.
class ErxTmpTreeTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)
  COMPILER = ENV.fetch('ERX_CLANG', 'clang')
  TREE = File.join(ROOT, 'liberx/erx_tmp_tree.c')
  # The tree and the modules it is built with (docs/design-file-requests.md, "Pages, cells and
  # ordered lookups are one module each").
  RESERVE = File.join(ROOT, 'liberx/erx_file_reserve.c')
  SOURCES = [TREE, RESERVE, File.join(ROOT, 'liberx/erx_avl.c')].freeze
  FLAGS = ['-std=c17', '-Wall', '-Wextra', '-Werror', '-pedantic', '-O1', '-g',
           '-fsanitize=address,undefined', '-fno-sanitize-recover=undefined'].freeze
  CASES = 400
  # docs/design-tmp.md, "The tree's memory": the cell a node, an entry or a short link text
  # takes and is charged, ten to a page, and the index cells of chunks and opens, 63 to a page.
  CELL = 384
  CELLS_PER_PAGE = 10
  INDEX_CELLS_PER_PAGE = 63

  # A seeded fault, the edit that plants it, how it must be caught and, past the tree, its file.
  MUTANTS = {
    'an append that writes at the offset' =>
      ['at = o->append ? (uint64_t)n->size : (uint64_t)q->u.write.offset;',
       'at = (uint64_t)q->u.write.offset;', :differential],
    'the cap not checked on a make' =>
      ["\t\treturn error;\n\tif (!fits(t, demand_charge(&need)))\n\t\treturn ENOSPC;\n", "\t\treturn error;\n", :differential],
    'a rename that skips the ancestor check' =>
      ['if (moved->kind == ERX_TMP_DIRECTORY && ancestor(t, moved, nd))', 'if (false)', :differential],
    'a write that takes pages the reserve lacks' =>
      ["\tif (!covered(t, reserve, &need, lack))\n\t\treturn SHORT;\n\tfor (done = 0;",
       "\tif (!covered(t, reserve, &need, lack) && false)\n\t\treturn SHORT;\n\tfor (done = 0;", :fuzz],
    'a clunk that keeps its charge' =>
      ["\tn->opens--;\n\trelease(t, reserve, n);\n", "\tn->opens--;\n\t(void)reserve;\n", :differential],
    'inode numbers drawn from a counter in the tree state' =>
      ['n->ino = n->version = stamp;', 'n->version = stamp; n->ino = t->counts.steps;', :differential],
    "an open's handle made of its node's inode number" =>
      ['o->handle = stamp;', 'o->handle = n->ino;', :handles],
    'a freed cell never taken again' =>
      ["\tpush(&c->free, cell);\n\tc->nfree++;\n", "\t(void)c;\n\t(void)cell;\n", :memory, RESERVE]
  }.freeze

  # What the "handles" mode prints when each handle names its own open.
  HANDLES_ANSWERED_ONCE = <<~TEXT
    the second open reads: error 0 count 4
    before its clunk the node: error 0
    after its clunk the node: error 2 held 0
  TEXT

  def test_c_tree_answers_as_erx_ramfs_core
    Dir.mktmpdir('erx-tmp-tree-') do |work|
      cases, expected = erlang_cases(work)
      mismatch = differ(driver(work, SOURCES), cases, expected)
      assert_nil mismatch, mismatch
    end
  end

  # docs/design-file-requests.md, "Counting tests": the tree's share of each row. A read and
  # a write copy the bytes once each, the core's one copy of the row's two; every other row
  # is one step with no copy and no short answer; a write into a new page with the reserve
  # empty is answered short once and then fetches one page; an unlink of a closed 64 KiB file
  # with the reserve full returns its 16 pages. And "The tree's memory per cap": the most pages
  # the tree holds in use are within the bound of "The tree's memory".
  def test_counting_rows
    Dir.mktmpdir('erx-tmp-tree-') do |work|
      output, errors, status = Open3.capture3(sanitizer_env, 'gtimeout', '-k', '10', '60',
                                              driver(work, SOURCES), 'counts', stdin_data: '')
      assert status.success?, errors
      rows = output.lines.to_h { |line| line.chomp.split(': ', 2) }
      expect = lambda do |name, steps:, copies:, shorts: 0, fetched: 0, returned: 0|
        assert_equal "steps #{steps} shorts #{shorts} copies #{copies} fetched #{fetched} returned #{returned}",
                     rows.fetch(name), name
      end
      expect.call('a 4 KiB read', steps: 1, copies: 1)
      %w[getattr open mkdir rename].each { |name| expect.call(name, steps: 1, copies: 0) }
      expect.call('unlink of an empty file', steps: 1, copies: 0)
      expect.call('a 4 KiB write into a new page, the reserve empty', steps: 2, shorts: 1, copies: 1, fetched: 1)
      expect.call('an unlink of a closed 64 KiB file, the reserve full', steps: 1, copies: 0, returned: 16)
      assert_within_memory_bound rows.fetch('memory per cap')
    end
  end

  # docs/design-file-requests.md, "Tests", the row "A handle is answered once".
  def test_a_handle_is_answered_once
    Dir.mktmpdir('erx-tmp-tree-') { |work| assert_equal HANDLES_ANSWERED_ONCE, handles_output(work, SOURCES) }
  end

  def test_fuzz_seeds_pass
    Dir.mktmpdir('erx-tmp-tree-fuzz-') do |work|
      output, status = run_fuzz(work, SOURCES, fuzz_target.seeds.keys)
      assert status.success?, output
    end
  end

  def test_seeded_faults_are_caught
    Dir.mktmpdir('erx-tmp-tree-mutant-') do |work|
      cases, expected = erlang_cases(work)
      # A seeded copy includes liberx's private headers from beside it, as the tree does.
      %w[erx_tmp_tree_impl.h erx_avl.h].each do |header|
        File.write(File.join(work, header), File.read(File.join(ROOT, 'liberx', header)))
      end
      MUTANTS.each do |name, (original, replacement, catcher, file)|
        file ||= TREE
        source = File.read(file)
        assert_equal 1, source.scan(original).size, "mutant #{name} must edit exactly one place"
        seeded = File.join(work, "#{name.delete('^a-z')}.c")
        File.write(seeded, source.sub(original, replacement))
        mutant = SOURCES.map { |path| path == file ? seeded : path }
        caught = case catcher
                 when :differential then !differ(driver(work, mutant), cases, expected).nil?
                 when :fuzz then !run_fuzz(work, mutant, fuzz_target.seeds.keys).last.success?
                 when :memory then memory_bound_exceeded?(work, mutant)
                 when :handles then handles_output(work, mutant) != HANDLES_ANSWERED_ONCE
                 end
        assert caught, "seeded fault not caught: #{name}"
      end
    end
  end

  private

  def sanitizer_env = Erx::SanitizerEnvironment.call(compiler: COMPILER)

  # The memory row's count against the bound: the cell pages the cap's charges can fill, and
  # one; the chunk and text pages the cap can pay for; one index cell per chunk and per open.
  def assert_within_memory_bound(counted)
    cap, pages, opens = counted.scan(/\d+/).map(&:to_i)
    assert_operator pages, :<=, memory_bound(cap, opens), "the tree's memory per cap: #{pages} pages under a cap of #{cap}"
  end

  def memory_bound(cap, opens)
    cap.fdiv(CELL * CELLS_PER_PAGE).ceil + 1 + cap / 4096 + (cap / 4096 + opens).fdiv(INDEX_CELLS_PER_PAGE).ceil
  end

  # What the driver's "handles" mode over sources prints, or its errors when it fails.
  def handles_output(work, sources)
    output, errors, status = Open3.capture3(sanitizer_env, 'gtimeout', '-k', '10', '60',
                                            driver(work, sources), 'handles', stdin_data: '')
    status.success? ? output : errors
  end

  # Whether the tree's memory row printed and its pages passed the bound; a driver that fails
  # before the row judges nothing, so it counts as not caught.
  def memory_bound_exceeded?(work, sources)
    output, _errors, status = Open3.capture3(sanitizer_env, 'gtimeout', '-k', '10', '120',
                                             driver(work, sources), 'counts', stdin_data: '')
    row = output.lines.find { |line| line.start_with?('memory per cap') }
    return false unless status.success? && row

    cap, pages, opens = row.scan(/\d+/).map(&:to_i)
    pages > memory_bound(cap, opens)
  end

  def fuzz_target = Erx::PackFuzz.targets.find { |target| target.kind == 'tmp_tree' }

  # Compiles erx_files and the generator, then writes the cases and erx_ramfs_core's replies
  # and trees; their paths.
  def erlang_cases(work)
    beams = File.join(work, 'beams')
    Dir.mkdir(beams)
    ErlangBuild.compile(beams, applications: %w[erx_files], tests: %w[test/erlang/erx_tmp_tree_diff.erl])
    cases = File.join(work, 'tree.cases')
    expected = File.join(work, 'tree.expected')
    output, status = Open3.capture2e('gtimeout', '-k', '10', '300', ENV.fetch('ERX_ERL'), '-noshell', '-pa', beams,
                                     '-run', 'erx_tmp_tree_diff', 'write', '1', CASES.to_s, cases, expected,
                                     '-s', 'init', 'stop', stdin_data: '')
    assert status.success? && File.exist?(expected), output
    [cases, expected]
  end

  # The seeded file's name among sources, or the tree's.
  def label(sources) = File.basename(sources.find { |path| !SOURCES.include?(path) } || TREE, '.c')

  # Builds the driver over sources, SOURCES or SOURCES with one file a seeded copy.
  def driver(work, sources)
    program = File.join(work, "driver-#{label(sources)}")
    output, status = Open3.capture2e(COMPILER, *FLAGS, '-I', File.join(ROOT, 'include'), '-I', File.join(ROOT, 'liberx'),
                                     File.join(ROOT, 'test/fixtures/tmp_tree_driver.c'), *sources, '-o', program,
                                     stdin_data: '')
    assert status.success?, output
    program
  end

  # The first case whose C replies or tree differ from erx_ramfs_core's, or nil.
  def differ(program, cases, expected)
    output, errors, status = Open3.capture3(sanitizer_env, 'gtimeout', '-k', '10', '300', program,
                                            stdin_data: File.binread(cases))
    return "driver failed: #{errors}" unless status.success?

    got = blocks(output)
    want = blocks(File.read(expected))
    return "#{got.size} cases replayed, #{want.size} expected" unless got.size == want.size

    index = want.zip(got).index { |w, g| w != g }
    return nil unless index

    line = want[index].zip(got[index]).index { |w, g| w != g }
    "case #{index + 1}, line #{line}:\nerx_ramfs_core: #{want[index][line]}C: #{got[index][line]}\n" \
      "requests:\n#{blocks(File.read(cases))[index].first(line).join}"
  end

  def blocks(text) = text.lines.slice_before(/^case /).to_a

  # Builds the fuzz target over sources and runs it once over the named seeds.
  def run_fuzz(work, sources, names)
    program = File.join(work, "fuzz-#{label(sources)}")
    seeded = SOURCES.zip(sources).to_h
    command = Erx::PackFuzz.compile_command(fuzz_target, root: ROOT, compiler: COMPILER, program: program)
    output, status = Open3.capture2e(*command.map { |arg| seeded.fetch(arg, arg) }, stdin_data: '')
    assert status.success?, output
    seeds = names.map do |name|
      File.join(work, "seed-#{name}").tap { |path| File.binwrite(path, fuzz_target.seeds.fetch(name)) }
    end
    Open3.capture2e(sanitizer_env, program, *seeds, stdin_data: '', chdir: work)
  end
end

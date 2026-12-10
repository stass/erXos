# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

# The serving core's rows (liberx/erx_file_serve.c, docs/design-file-requests.md,
# "The serving core"): grants, owner opens, the checks a lane's record passes and
# the end records that hand each row's word back, driven over real record lanes
# with stand-in owners by test/fixtures/file_serve_driver.c, one mode per case of
# the design's tests, each with the seeded faults the case must fail on.

require 'minitest/autorun'
require 'open3'
require 'tmpdir'
require_relative '../../tools/lib/erx/generated'
require_relative '../../tools/lib/erx/sanitizer_environment'

class ErxFileServeTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)
  Erx::Generated.ensure(root: ROOT)
  GEN = File.join(ROOT, Erx::Generated::OUTPUT)
  SERVE = File.join(ROOT, 'liberx/erx_file_serve.c')
  SOURCES = [File.join(ROOT, 'liberx/erx_file_core.c'), File.join(ROOT, 'liberx/erx_file_lane.c'),
             File.join(ROOT, 'liberx/erx_file_record.c'), File.join(ROOT, 'liberx/erx_utf8.c'),
             File.join(GEN, 'liberx/generated/file_record.c'), File.join(ROOT, 'test/fixtures/file_serve_driver.c')].freeze
  COMPILER = ENV.fetch('ERX_CLANG', 'clang')
  FLAGS = ['-std=c17', '-Wall', '-Wextra', '-Werror', '-O1', '-g', '-fsanitize=address,undefined',
           '-fno-sanitize-recover=undefined'].freeze
  MODES = %w[grants owners bounded words outlives exdev later moves generations lanes labels qids].freeze

  # Each seeded fault: the text it replaces, its replacement, the mode that must fail on it, and the
  # file it edits when that is not liberx/erx_file_serve.c.
  MUTANTS = {
    'the grant row looked up without its lane' =>
      ['return (*g == ROW_NONE || c->grant[*g].lane != label ? EACCES : 0);', 'return (*g == ROW_NONE ? EACCES : 0);',
       'grants'],
    'a grant number reused' => ["\t\tgr->number = c->grant_next++;\n", "\t\tgr->number = g + 1;\n", 'grants'],
    'a number drawn from a counter of each owner' =>
      ["\t\tgr->number = c->grant_next++;\n", "\t\tgr->number = (c->grant_next++, 1u);\n", 'owners'],
    'an ended owner\'s open answering EBADF' => ["\tif (o->row.state == ROW_ORPHAN)\n\t\treturn (EIO);\n", '', 'owners'],
    'one table for the lane shared by its grants' =>
      ['f->open = open_take(c, at.grant);', 'f->open = open_take(c, 0);', 'bounded'],
    'a closed row not given out again' => ['} else if (gr->free_head != ROW_NONE) {', '} else if (false) {', 'bounded'],
    'an ending open sent a second close' =>
      ['if (open_at(c, g, i)->row.state == ROW_LIVE)',
       'if (open_at(c, g, i)->row.state == ROW_LIVE || open_at(c, g, i)->row.state == ROW_ENDING)', 'words'],
    'an open answered after its grant\'s end freed with no end record' =>
      ["\t\topen_end(c, f->grant, f->open);\n\t\treturn (true);", "\t\topen_free(c, f->grant, f->open);\n\t\treturn (true);",
       'words'],
    'a rename_open\'s replaced word handed back as clunk' =>
      ['done->back = (erx_file_back_t){ .kind = ERX_FILE_BACK_FREE, .word = *word };',
       'done->back = (erx_file_back_t){ .kind = ERX_FILE_BACK_CLUNK, .word = *word };', 'words'],
    'the owner\'s end queuing nothing' =>
      ["\tif (r->holds)\n\t\tqueue(c, open_id(c, g, place), ERX_FILE_BACK_FREE);\n", '', 'words'],
    'a row\'s word kept after its end record left' => ["\tr->holds = false;\n\tr->word = 0;\n", '', 'words'],
    'a remove that crossed its open\'s end sends its own end record' => ["\t\tif (ok && same)\n", "\t\tif (ok)\n", 'words'],
    'the lane\'s end leaving its grants live' => ["\t\t\tgrant_end(c, g);\n\t\t\tcontinue;\n", "\t\t\tcontinue;\n", 'words'],
    'a grant\'s end record sent with opens left' =>
      ['if (gr->used != 0 || gr->row.queued)', 'if (gr->row.queued)', 'outlives'],
    'a later place looked up beyond the first place\'s grant' =>
      ["\t\telse if (g != at->grant)\n", "\t\telse if (false)\n", 'exdev'],
    'a later place looked up only among the first grant\'s rows' =>
      ["\t\tif (error != 0)\n\t\t\treturn (error);\n", "\t\tif (error != 0)\n\t\t\treturn (k == 0 ? error : EXDEV);\n",
       'later'],
    'a rename_open\'s new word dropped' =>
      ["\t\t\tdone->back.word = o->row.word;\n\t\t\to->row.word = *word;\n", "\t\t\tdone->back.word = o->row.word;\n",
       'moves'],
    'the retirement dropped' => ['if (o->row.generation == OPEN_GENERATION_LAST) {', 'if (false) {', 'generations'],
    'the generations started again when the grant row is made again' =>
      ["\t\tgr->root = root;\n", "\t\tgr->root = root;\n\t\tgr->fresh = 0;\n", 'generations'],
    'the lane check removed' => ["\tif (li == c->lanes)\n\t\treturn (ENOTCONN);\n", "\tif (li == c->lanes)\n\t\tli = 0;\n", 'lanes'],
    'a second live lane for a domain' =>
      ["\t\tif (c->lane[i].caller.state == CALLER_LIVE && c->lane[i].domain == domain)\n\t\t\treturn (false);\n", '',
       'lanes'],
    'images and lanes in two tables' =>
      ['return (caller_label(c, c->images + (uint32_t)(l - c->lane)));',
       'return (caller_label(c, (uint32_t)(l - c->lane)));', 'labels'],
    'the first qid of the reply\'s list kept' =>
      ['(size_t)(s->count - 1) * (s->len / s->count)', '(size_t)0 * (s->len / s->count)', 'qids',
       'liberx/erx_file_record.c']
  }.freeze

  MODES.each do |mode|
    define_method("test_#{mode}") do
      Dir.mktmpdir('erx-file-serve-') do |work|
        output, status = run_mode(build(work, SERVE), mode)
        assert status.success?, output
        assert_equal "ok #{mode}\n", output.lines.grep(/\Aok /).join
      end
    end
  end

  def test_seeded_faults_are_caught
    Dir.mktmpdir('erx-file-serve-mutant-') do |work|
      MUTANTS.each do |name, (original, replacement, mode, file)|
        edited = File.join(ROOT, file || 'liberx/erx_file_serve.c')
        source = File.read(edited)
        assert_equal 1, source.scan(original).size, "mutant #{name} must edit exactly one place"
        mutant = File.join(work, "#{name.delete('^a-z')}.c")
        File.write(mutant, source.sub(original, replacement))
        _, status = run_mode(build(work, mutant, replaces: edited), mode)
        refute status.success?, "seeded fault not caught by #{mode}: #{name}"
      end
    end
  end

  private

  # Builds the driver with source in place of the file it replaces, the serving core by default.
  def build(work, source, replaces: SERVE)
    program = File.join(work, "driver-#{File.basename(source, '.c')}")
    sources = [SERVE, *SOURCES].map { |file| file == replaces ? source : file }
    output, status = Open3.capture2e(COMPILER, *FLAGS, '-I', File.join(ROOT, 'include'), '-I', File.join(GEN, 'include'),
                                     '-I', File.join(ROOT, 'liberx'), *sources, '-o', program, stdin_data: '')
    assert status.success?, output
    program
  end

  def run_mode(program, mode)
    env = Erx::SanitizerEnvironment.call(compiler: COMPILER)
    Open3.capture2e(env, 'gtimeout', '-k', '10', '300', program, mode, stdin_data: '')
  end
end

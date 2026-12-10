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
  MODES = %w[grants owners bounded words outlives exdev moves generations].freeze

  MUTANTS = {
    'the grant row looked up without its domain' =>
      ['if (at->grant == ROW_NONE || c->grant[at->grant].domain != l->domain)', 'if (at->grant == ROW_NONE)', 'grants'],
    'a grant number reused' => ['.number = c->grant_next++,', '.number = g + 1,', 'grants'],
    'a number drawn from a counter of each owner' =>
      ['.number = c->grant_next++,', '.number = (c->grant_next++, 1u),', 'owners'],
    'the opens counted for the domain' =>
      ['bool spent = g->count >= ERX_FILE_GRANT_OPENS;', 'bool spent = l->used >= ERX_FILE_GRANT_OPENS + 0 * g->count;', 'bounded'],
    'the count not lowered at a close' => ["\tc->grant[g].count--;\n", '', 'bounded'],
    'an ending open sent a second close' =>
      ['if (l->row[i].state == ROW_LIVE && l->row[i].grant == g)',
       'if ((l->row[i].state == ROW_LIVE || l->row[i].state == ROW_ENDING) && l->row[i].grant == g)', 'words'],
    'an open made after its grant ended freed without its word' =>
      ["\t\tdone->back = true;\n\t\tdone->word = *word;\n\t\topen_free(c, l, f->open);\n\t\treturn (true);",
       "\t\topen_free(c, l, f->open);\n\t\treturn (true);", 'words'],
    'a remove that crossed its open\'s end sends its own end record' => ["\t\tif (ok && same)\n", "\t\tif (ok)\n", 'words'],
    'the lane\'s end leaves its domain\'s grants live' =>
      ["\t\tif (c->grant[g].state == ROW_LIVE && c->grant[g].domain == l->domain)\n\t\t\tgrant_end(c, g);\n", '', 'words'],
    'a grant\'s end record sent with opens left' =>
      ['if (gr->state != ROW_ENDING || gr->count != 0 || gr->sent)', 'if (gr->state != ROW_ENDING || gr->sent)', 'outlives'],
    'a later place looked up beyond the first place\'s grant' =>
      ['} else if (p->number != c->grant[at->grant].number) {', '} else if (live_grant(c, p->number) == ROW_NONE) {', 'exdev'],
    'a rename_open\'s new word dropped' =>
      ["\t\t\tdone->word = o->word;\n\t\t\to->word = *word;\n", "\t\t\tdone->word = o->word;\n", 'moves'],
    'the retirement dropped' => ['if (o->generation == OPEN_GENERATION_LAST) {', 'if (false) {', 'generations']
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
    source = File.read(SERVE)
    Dir.mktmpdir('erx-file-serve-mutant-') do |work|
      MUTANTS.each do |name, (original, replacement, mode)|
        assert_equal 1, source.scan(original).size, "mutant #{name} must edit exactly one place"
        mutant = File.join(work, "#{name.delete('^a-z')}.c")
        File.write(mutant, source.sub(original, replacement))
        _, status = run_mode(build(work, mutant), mode)
        refute status.success?, "seeded fault not caught by #{mode}: #{name}"
      end
    end
  end

  private

  def build(work, serve)
    program = File.join(work, "driver-#{File.basename(serve, '.c')}")
    output, status = Open3.capture2e(COMPILER, *FLAGS, '-I', File.join(ROOT, 'include'), '-I', File.join(GEN, 'include'),
                                     '-I', File.join(ROOT, 'liberx'), serve, *SOURCES, '-o', program, stdin_data: '')
    assert status.success?, output
    program
  end

  def run_mode(program, mode)
    env = Erx::SanitizerEnvironment.call(compiler: COMPILER)
    Open3.capture2e(env, 'gtimeout', '-k', '10', '300', program, mode, stdin_data: '')
  end
end

# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true
# erx-gate: sanitizers

require 'minitest/autorun'
require 'open3'
require 'tmpdir'
require_relative '../../tools/lib/erx/generated'
require_relative '../../tools/lib/erx/sanitizer_environment'

# The client core over record lanes (liberx/erx_file_client.c, docs/design-file-requests.md,
# "Record lanes", "Admission" and "Tests") through test/fixtures/file_client_driver.c under
# the address and undefined sanitizers: a session's core whose programs' records go to a
# stand-in serving core at the other end of a pair of lanes. Its modes are the lane variants
# of "One count of work entries", "A held read holds up nothing", "A stopped reader stops no
# owner" (its client's half: replies a client has not taken never hold up the server's answers,
# and replies taken out of order are each taken once) and "A reply is held to its request", and the owner's and the server domain's ends.
# Each seeded fault must make its mode fail.
class ErxFileClientTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)
  Erx::Generated.ensure(root: ROOT)
  GEN = File.join(ROOT, Erx::Generated::OUTPUT)
  CLIENT = File.join(ROOT, 'liberx/erx_file_client.c')
  CORE = File.join(ROOT, 'liberx/erx_file_core.c')
  SOURCES = [CORE, *%w[erx_file_serve.c erx_file_lane.c erx_file_record.c erx_utf8.c erx_file_reserve.c erx_avl.c
                       erx_file_desc.c erx_resolve.c erx_tmp_tree.c release_fs.c].map { |f| File.join(ROOT, 'liberx', f) },
             File.join(GEN, 'liberx/generated/file_record.c'), File.join(ROOT, 'test/fixtures/file_client_driver.c')].freeze
  COMPILER = ENV.fetch('ERX_CLANG', 'clang')
  FLAGS = ['-std=c17', '-Wall', '-Wextra', '-Werror', '-O1', '-g',
           '-fsanitize=address,undefined', '-fno-sanitize-recover=undefined'].freeze
  MODES = %w[count held stopped replies ends].freeze

  # A seeded fault: the file it edits, the edit, and the mode that must catch it.
  MUTANTS = {
    'an entry freed at its cancel' =>
      [CLIENT, "\t\tc->bells |= UINT64_C(1) << f->server;\n",
       "\t\tc->bells |= UINT64_C(1) << f->server, c->server[f->server].flight[f->position] = FLIGHT_NONE;\n", 'count'],
    'a record past its pool refused: no wait in the client' =>
      [CLIENT, "\twait_append(c, &c->server[server], e, p);\n",
       "\tif (entry_free(&c->server[server], p) == POSITION_NONE) {\n\t\t(void)erx_file_image_status(c, e, ERX_FILE_EAGAIN);\n" \
       "\t\treturn;\n\t}\n\twait_append(c, &c->server[server], e, p);\n", 'count'],
    "a record waiting in the core left on its list at its caller's end" =>
      [CLIENT, "\tunwait(c, &c->server[f->server], e);\n", "\t(void)unwait;\n", 'count'],
    "a program's cancel of a wait entry's record not written" =>
      [CLIENT, 'f->position >= ERX_FILE_RECORDS)', 'f->position < ERX_FILE_RECORDS)', 'held'],
    'a held record sent again on a work entry' =>
      [CLIENT, 'wait_append(c, sv, e, POOL_WAIT);', 'wait_append(c, sv, e, POOL_WORK);', 'held'],
    "one entry's missing reply holds up the rest" =>
      [CLIENT, "\t\tif (erx_file_lane_reply(sv->end, i, &r, &slot, c->answer_copy, &out) == ERX_FILE_LANE_REPLIED)\n" \
                "\t\t\treplied(c, server, i, &out, slot, ring, nring);\n",
       "\t\tif (erx_file_lane_reply(sv->end, i, &r, &slot, c->answer_copy, &out) != ERX_FILE_LANE_REPLIED)\n" \
       "\t\t\tbreak;\n\t\treplied(c, server, i, &out, slot, ring, nring);\n", 'stopped'],
    "another party's reply completes a lane's record" =>
      [CORE, 'f->queued || f->server != SERVER_NONE ||', 'f->queued ||', 'replies'],
    "the domain's end leaves the records waiting" =>
      [CLIENT, "\t\t\tanswer_eio(c, e, ring, nring);\n", "\t\t\t(void)e;\n", 'ends']
  }.freeze

  MODES.each do |mode|
    define_method("test_#{mode}") do
      Dir.mktmpdir('erx-file-client-') do |work|
        output, status = run_mode(build(work, {}), mode)
        assert status.success?, output
        assert_equal "ok #{mode}\n", output.lines.grep(/\Aok /).join
      end
    end
  end

  def test_seeded_faults_are_caught
    Dir.mktmpdir('erx-file-client-mutant-') do |work|
      MUTANTS.each do |name, (file, original, replacement, mode)|
        source = File.read(file)
        assert_equal 1, source.scan(original).size, "mutant #{name} must edit exactly one place"
        mutant = File.join(work, "#{name.delete('^a-z')}-#{File.basename(file)}")
        File.write(mutant, source.sub(original, replacement))
        _, status = run_mode(build(work, { file => mutant }), mode)
        refute status.success?, "seeded fault not caught by #{mode}: #{name}"
      end
    end
  end

  private

  def build(work, replaced)
    sources = [CLIENT, *SOURCES].map { |file| replaced.fetch(file, file) }
    program = File.join(work, "driver-#{replaced.values.map { |f| File.basename(f, '.c') }.join('-')}")
    output, status = Open3.capture2e(COMPILER, *FLAGS, '-I', File.join(ROOT, 'include'), '-I', File.join(GEN, 'include'),
                                     '-I', File.join(ROOT, 'liberx'), *sources, '-o', program, stdin_data: '')
    assert status.success?, output
    program
  end

  def run_mode(program, mode)
    env = Erx::SanitizerEnvironment.call(compiler: COMPILER)
    Open3.capture2e(env, 'gtimeout', '-k', '10', '600', program, mode, stdin_data: '')
  end
end

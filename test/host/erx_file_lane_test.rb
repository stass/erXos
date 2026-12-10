# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true
# erx-gate: sanitizers

require 'minitest/autorun'
require 'open3'
require 'tmpdir'
require_relative '../../tools/lib/erx/generated'
require_relative '../../tools/lib/erx/sanitizer_environment'

# A pair of record lanes (liberx/erx_file_lane.c, docs/design-file-requests.md, "Record
# lanes" to "A generation never wraps") through test/fixtures/file_lane_driver.c under the
# address and undefined sanitizers: "position" is the design's "A position, exhaustively",
# every interleaving of one wait entry's two ends from generation 2^63 - 3 to the last with
# a peer that writes any of the window's words at any time; "reads" holds the lane reader
# to one load of each word of a lane in each call and to its slot's bound, and the decoder to
# reading a tail in place: a field it interprets once, its other bytes never. Every source is
# built with test/fixtures/file_lane_loads.h forced in, which hands each atomic load to the
# driver. Each seeded fault must make its mode fail.
class ErxFileLaneTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)
  Erx::Generated.ensure(root: ROOT)
  GEN = File.join(ROOT, Erx::Generated::OUTPUT)
  LANE = File.join(ROOT, 'liberx/erx_file_lane.c')
  IMPL = File.join(ROOT, 'liberx/erx_file_lane_impl.h')
  LOADS = File.join(ROOT, 'test/fixtures/file_lane_loads.h')
  SOURCES = [File.join(ROOT, 'liberx/erx_file_record.c'), File.join(ROOT, 'liberx/erx_utf8.c'),
             File.join(GEN, 'liberx/generated/file_record.c'), File.join(ROOT, 'test/fixtures/file_lane_driver.c')].freeze
  COMPILER = ENV.fetch('ERX_CLANG', 'clang')
  FLAGS = ['-std=c17', '-Wall', '-Wextra', '-Werror', '-O1', '-g',
           '-fsanitize=address,undefined', '-fno-sanitize-recover=undefined'].freeze
  MODES = %w[position reads].freeze

  # The lane reader's tail pass over a position's slot, which two seeded faults edit.
  TAIL_DECODE = "\t    erx_file_record_tail_decode(r, slot_of(in, i), ERX_PROG_DATA_SLOT_BYTES));"

  # The client's tail pass over a reply's slot, which one seeded fault edits.
  REPLY_DECODE = "\t    erx_file_reply_tail_decode(r, out, slot_of(in, i), ERX_PROG_DATA_SLOT_BYTES));"

  # A seeded fault, the edit that plants it, and the mode that must catch it.
  MUTANTS = {
    'a double fetch: the held record\'s word loaded again' =>
      ['if (w != 2 * t->generation + 1)', 'if (word_load(&s->lanes.in, i) != 2 * t->generation + 1)', 'reads'],
    'an unbounded slot: a record past its slot taken' =>
      [TAIL_DECODE, TAIL_DECODE.sub('ERX_PROG_DATA_SLOT_BYTES', '2 * ERX_PROG_DATA_SLOT_BYTES'), 'reads'],
    'an unbounded slot: a reply past its slot taken' =>
      [REPLY_DECODE, REPLY_DECODE.sub('ERX_PROG_DATA_SLOT_BYTES', '2 * ERX_PROG_DATA_SLOT_BYTES'), 'reads'],
    'a tail copied whole before the decoder reads it' =>
      [TAIL_DECODE, "\t    r->tail.len <= ERX_PROG_DATA_SLOT_BYTES && (erx_shm_copy((const _Atomic uint64_t *)\n" \
                    "\t    (const void *)slot_of(in, i), ERX_PROG_DATA_SLOT_BYTES, 0,\n" \
                    "\t    (uint8_t[ERX_PROG_DATA_SLOT_BYTES]){ 0 }, r->tail.len), true) &&\n#{TAIL_DECODE}", 'reads'],
    'a wrapped position: the last generation not retired' =>
      ['e->state = e->generation == ERX_FILE_LANE_GENERATION_LAST ? ENTRY_RETIRED : ENTRY_FREE;',
       'e->state = ENTRY_FREE;', 'position'],
    'a cancel acted on twice' => ["\tcase TAKEN_HELD:\n", "\tcase TAKEN_HELD:\n\tcase TAKEN_HELD_CANCELLED:\n", 'position'],
    'a slot freed early: a record admitted over one not answered' =>
      ['switch (t->state) {', 'switch (w >> 1 > t->generation ? TAKEN_IDLE : t->state) {', 'position'],
    'a reply taken without its generation' =>
      ['&& w == 2 * e->generation) {', '&& (w & 1) == 0) {', 'position'],
    'a cancel of a generation not held' => ['if (w != 2 * t->generation + 1)', 'if ((w & 1) == 0)', 'position'],
    'a head copied before its word' =>
      ["\tw = word_load(&c->lanes.in, entry);\n",
       "\t{ uint64_t early[HEAD_BYTES / 8]; read_head(&c->lanes.in, entry, early); }\n\tw = word_load(&c->lanes.in, entry);\n", 'reads'],
    'an answer not held to its generation' =>
      [" ||\n\t    s->position[tag.entry].generation != tag.generation", '', 'position'],
    'held taken on a wait entry' => ['(out->status != ERX_FILE_STATUS_HELD || entry < ERX_FILE_RECORDS)', 'true', 'reads']
  }.freeze

  MODES.each do |mode|
    define_method("test_#{mode}") do
      Dir.mktmpdir('erx-file-lane-') do |work|
        output, status = run_mode(build(work, LANE), mode)
        assert status.success?, output
        assert_equal "ok #{mode}\n", output.lines.grep(/\Aok /).join
      end
    end
  end

  def test_seeded_faults_are_caught
    source = File.read(LANE)
    Dir.mktmpdir('erx-file-lane-mutant-') do |work|
      # A seeded copy includes the lane's private header from beside it, as the lane does.
      File.write(File.join(work, 'erx_file_lane_impl.h'), File.read(IMPL))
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

  def build(work, lane)
    program = File.join(work, "driver-#{File.basename(lane, '.c')}")
    output, status = Open3.capture2e(COMPILER, *FLAGS, '-include', LOADS, '-I', File.join(ROOT, 'include'),
                                     '-I', File.join(GEN, 'include'), '-I', File.dirname(lane), '-I',
                                     File.join(ROOT, 'liberx'), lane, *SOURCES, '-o', program, stdin_data: '')
    assert status.success?, output
    program
  end

  def run_mode(program, mode)
    env = Erx::SanitizerEnvironment.call(compiler: COMPILER)
    output, status = Open3.capture2e(env, 'gtimeout', '-k', '10', '600', program, mode, stdin_data: '')
    [output, status]
  end
end

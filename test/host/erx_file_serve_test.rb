# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true

# The serving core's rows (liberx/erx_file_serve.c, docs/design-file-requests.md,
# "The serving core"): grants, owner opens, the checks a lane's record passes and
# the end records that hand each row's word back, driven over real record lanes
# with stand-in owners by the driver of test/fixtures/file_serve_driver.h, one mode per case of
# the design's tests, each with the seeded faults the case must fail on.

require 'etc'
require 'fileutils'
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
  # The driver (test/fixtures/file_serve_driver.h): its world, its offers, and its modes by concern.
  DRIVER = %w[driver offers grants lanes rows owner_end fills answers model].freeze
  SOURCES = [File.join(ROOT, 'liberx/erx_file_core.c'), File.join(ROOT, 'liberx/erx_file_lane.c'), File.join(ROOT, 'liberx/erx_file_client.c'),
             File.join(ROOT, 'liberx/erx_file_record.c'), File.join(ROOT, 'liberx/erx_utf8.c'),
             File.join(ROOT, 'liberx/erx_file_reserve.c'), File.join(ROOT, 'liberx/erx_avl.c'),
             File.join(ROOT, 'liberx/erx_file_desc.c'), File.join(ROOT, 'liberx/erx_resolve.c'), File.join(ROOT, 'liberx/erx_tmp_tree.c'),
             File.join(GEN, 'liberx/generated/file_record.c'),
             *DRIVER.map { |part| File.join(ROOT, "test/fixtures/file_serve_#{part}.c") }].freeze
  COMPILER = ENV.fetch('ERX_CLANG', 'clang')
  FLAGS = ['-std=c17', '-Wall', '-Wextra', '-Werror', '-O1', '-g', '-fsanitize=address,undefined',
           '-fno-sanitize-recover=undefined'].freeze
MODES = %w[grants owners bounded words outlives exdev later moves generations lanes labels qids rows orphans rings
           ending table triggers release nodewords names lanecancel takes
           lanedown ownerlane fills meets installs answers nonames reportfirst ownerend refill model].freeze

# The modes whose driver carries a hook in the lane: "reportfirst" and "model" see each reply as the lane
# publishes it.
LANE = File.join(ROOT, 'liberx/erx_file_lane.c')
PUBLISHED = ["\tt = &s->position[tag.entry];\n\tt->state = TAKEN_IDLE;\n",
             "\tvoid driver_published(void);\n\n\tdriver_published();\n\tt = &s->position[tag.entry];\n\tt->state = TAKEN_IDLE;\n"].freeze
HOOKED = %w[reportfirst model].freeze

# Each seeded fault: the text it replaces, its replacement, the mode that must fail on it, and the
# file it edits when that is not liberx/erx_file_serve.c.
MUTANTS = {
  'the grant row looked up without its lane' =>
    ['return (*g == ROW_NONE || c->grant[*g].lane != label ? EACCES : 0);', 'return (*g == ROW_NONE ? EACCES : 0);',
     'grants'],
  'a grant number reused' => ["\t\tgr->number = c->counter++;\n", "\t\tgr->number = g + 1;\n", 'grants'],
  'a number drawn from a counter of each owner' =>
    ["\t\tgr->number = c->counter++;\n", "\t\tgr->number = (c->counter++, 1u);\n", 'owners'],
  'a close of an open the core does not have answered EIO' =>
    ['error == EIO && r.op->number == ERX_FILE_OP_CLOSE ? 0 : error', 'error', 'owners'],
  'one table for the lane shared by its grants' =>
    ['f->open = open_take(c, at.grant);', 'f->open = open_take(c, 0);', 'bounded'],
  'a closed row not given out again' => ["\tif (r->state == ROW_RETIRED)\n\t\treturn;\n", "\tif (true)\n\t\treturn;\n",
                                         'bounded'],
  'an open answered after its grant\'s end freed with no end record' =>
    ["\t\trow_step(c, id, ROW_MADE_LATE);\n", "\t\trow_step(c, id, ROW_UNMADE);\n", 'words'],
  'a rename_open\'s replaced word handed back as clunk' =>
    ['word->back = (erx_file_back_t){ .kind = ERX_FILE_BACK_FREE, .word = word->word };',
     'word->back = (erx_file_back_t){ .kind = ERX_FILE_BACK_CLUNK, .word = word->word };', 'words'],
  'the owner\'s end queuing nothing' =>
    ['return (TO(ROW_DEAD_QUEUED, ROW_QUEUE));', 'return (TO(ROW_DEAD_QUEUED, ROW_STAY));', 'words'],
  'the lane\'s end leaving its grants live' =>
    ["\t\t\tgrant_end(c, g);\n\t/* Its end goes", "\t\t\tcontinue;\n\t/* Its end goes", 'words'],
  "a lane's end cancelling none of its records" =>
    ["\t\terx_file_cancel_queue(c, l->entry[p]);\n", '', 'words'],
  'a grant\'s end record sent with opens left' => ["\tif (c->grant[g].used == 0)\n", "\tif (true)\n", 'outlives'],
  'a later place looked up beyond the first place\'s grant' =>
    ["\t\telse if (g != at->grant)\n", "\t\telse if (false)\n", 'exdev'],
  'a later place looked up only among the first grant\'s rows' =>
    ["\t\t\treturn (error);\n\t\tif (k == 0)\n", "\t\t\treturn (k == 0 ? error : EXDEV);\n\t\tif (k == 0)\n", 'later'],
  'a rename_open\'s new word dropped' =>
    ["\t\t\tword->back.word = o->row.word;\n\t\t\to->row.word = word->word;\n", "\t\t\tword->back.word = o->row.word;\n",
     'moves'],
  'the retirement dropped' =>
    ['r->state = r->generation == GENERATION_LAST ? ROW_RETIRED : ROW_FREE;', 'r->state = ROW_FREE;', 'generations'],
  'the generations started again when the grant row is made again' =>
    ["\t\tgr->root = root;\n", "\t\tgr->root = root;\n\t\tgr->fresh = 0;\n", 'generations'],
  'a retired grant row given out again' =>
    ["\t\tif (gr->row.state != ROW_FREE)\n", "\t\tif (gr->row.state != ROW_FREE && gr->row.state != ROW_RETIRED)\n",
     'generations'],
  'the lane check removed' => ["\tif (li == c->lanes)\n\t\treturn (ENOTCONN);\n", "\tif (li == c->lanes)\n\t\tli = 0;\n", 'lanes'],
  'a second live lane for a domain' =>
    ["\t\tif (c->lane[i].caller.state == CALLER_LIVE && c->lane[i].domain == domain)\n\t\t\treturn (false);\n", '',
     'lanes'],
  'images and lanes in two tables' =>
    ['return (erx_file_caller_label(c, c->images + (uint32_t)(l - c->lane)));',
     'return (erx_file_caller_label(c, (uint32_t)(l - c->lane)));', 'labels'],
  'the first qid of the reply\'s list kept' =>
    ['(size_t)(s->count - 1) * (s->len / s->count)', '(size_t)0 * (s->len / s->count)', 'qids',
     'liberx/erx_file_record.c'],
  'an owner\'s end leaving a live row without its word' =>
    ['return (TO(ROW_DEAD_QUEUED, ROW_QUEUE));', 'return (TO(ROW_DEAD, ROW_STAY));', 'rows'],
  'a grant\'s end record not queued when its table empties' =>
    ['ev == ROW_EMPTY && !open ? TO(ROW_QUEUED, ROW_QUEUE) : stay', 'ev == ROW_EMPTY && !open ? TO(ROW_QUEUED, ROW_STAY) : stay',
     'rows'],
  'an ending open sent a second close' =>
    ['return (ev == ROW_ANSWERED ? go : stay);', 'return (ev == ROW_ANSWERED ? go : ev == ROW_END ? TO(ROW_QUEUED, ROW_QUEUE) : stay);',
     'rows'],
  'a row whose end record is with its owner freed at its grant\'s end' =>
    ['return (ev == ROW_ANSWERED ? go : stay);', 'return (ev == ROW_ANSWERED || ev == ROW_END ? go : stay);', 'rows'],
  'the opens of an ended owner kept until their client closes them' =>
    ["\t\tfor (uint32_t i = 0; i < c->grant[g].fresh; i++)\n\t\t\trow_step(c, open_id(c, g, i), ROW_OWNER_END);\n", '',
     'orphans'],
  'an owner\'s end ringing no lane' =>
    ["\t\tif (wrote)\n", "\t\tif (wrote && false)\n", 'rings'],
  'an owner\'s end ringing a lane for each record' =>
    ["\t\t\twrote = true;\n", "\t\t\tring[(*nring)++] = label_of_lane(c, l);\n", 'rings'],
  'an open being made kept at its owner\'s end' =>
    ['if (s == ROW_MAKING || s == ROW_SENT || s == ROW_CLOSE_SENT)', 'if (s == ROW_SENT || s == ROW_CLOSE_SENT)', 'ending'],
  'an end record answered as any operation' =>
    ['if (op != ERX_FILE_OP_CLOSE || it.kind != QUEUE_ROW || id >= nodes_from(c) + c->node_fresh)', 'if ((void)op, it.kind != QUEUE_ROW || id >= nodes_from(c) + c->node_fresh)',
     'ending'],
  'an end record answered past every row' =>
    ['if (op != ERX_FILE_OP_CLOSE || it.kind != QUEUE_ROW || id >= nodes_from(c) + c->node_fresh)', 'if (op != ERX_FILE_OP_CLOSE || (id = tag.entry - c->flights, false))', 'ending'],
  'an end record answered before it was taken' =>
    ['if (r->state != ROW_SENT || r->generation', 'if (r->state == ROW_FREE || r->generation', 'ending'],
  'an end record answered with another generation' =>
    [' || r->generation != tag.generation || ', ' || ', 'ending'],
  'an end record answered by another owner' =>
    ['r->generation != tag.generation || row_owner(c, id) != owner)', 'r->generation != tag.generation || ((void)owner, row_owner(c, id) == UINT32_MAX))', 'ending'],
  'a node row ending queued at once' =>
    ['return (open ? TO(ROW_QUEUED, ROW_QUEUE) : TO(ROW_ENDING, ROW_STAY));',
     'return (kind != ROW_GRANT ? TO(ROW_QUEUED, ROW_QUEUE) : TO(ROW_ENDING, ROW_STAY));', 'rows'],
  'the node table giving out its never-written rows first' =>
    ["\tif (c->node_free != ROW_NONE) {\n", "\tif (c->node_free != ROW_NONE && c->node_fresh == c->nodes) {\n", 'table'],
  'the told mark never cleared' => ["\t\t\tc->told = false;\n\t\t\treturn (false);\n", "\t\t\treturn (false);\n", 'triggers'],
  'connection_down leaving by a way of its own' =>
    ['return (erx_file_leave(c, lane_down(c, label)));', 'return ((erx_file_effects_t){ .ok = lane_down(c, label).ok });',
     'triggers'],
  'a node row looked up by its index alone' =>
    ['if (nr->row.generation != name.generation || nr->row.state == ROW_FREE', 'if (nr->row.state == ROW_FREE', 'names'],
  'a record taken with its cancel handed on without it' =>
    ["\tif (took == ERX_FILE_LANE_RECORD_CANCELLED)\n\t\terx_file_cancel_queue(c, e);\n", '', 'lanecancel'],
  'a lane\'s cancel of a queued record dropped' =>
    ["\t\terx_file_cancel_queue(c, e);\n\t\treturn ((done_t){ .ok = true });\n", "\t\treturn ((done_t){ .ok = true });\n",
     'lanecancel'],
  'a node row closing while a record on its row\'s open is with the owner' =>
    ['return (nr->cores == 0 && nr->with == 0);', 'return (nr->cores == 0);', 'triggers'],
  'release/1\'s choice ignoring records on a row\'s open with the owner' =>
    ['return (nr->cores == 0 && nr->with == 0);', 'return (nr->cores == 0);', 'release'],
  'a released row also sent a close' =>
    ['return (kind == ROW_NODE ? go : stay);', 'return (kind == ROW_NODE ? TO(ROW_QUEUED, ROW_QUEUE) : stay);', 'release'],
  'a released row left closing' =>
    ['return (kind == ROW_NODE ? go : stay);', 'return (kind == ROW_NODE ? TO(ROW_SENT, ROW_STAY) : stay);', 'release'],
  'a change report emptying node rows with no close' =>
    ['return (ev == ROW_EMPTY && !open ? TO(ROW_QUEUED, ROW_QUEUE) : stay);', 'return (ev == ROW_EMPTY && kind == ROW_GRANT ? TO(ROW_QUEUED, ROW_QUEUE) : stay);', 'nodewords'],
  'an ended owner\'s node rows left live' =>
    ["\t\tif (c->node[n].owner == owner)\n", "\t\tif (c->node[n].owner == owner && false)\n", 'nodewords'],
  'an open\'s word handed at the take with no generation check' =>
    ['return (o->row.generation == number >> 32 && erx_file_row_holds(', 'return (erx_file_row_holds(', 'takes'],
  'a longer message\'s bytes left past a shorter record' =>
    ["\tif (m->extent > t->len)\n", "\tif (false && m->extent > t->len)\n", 'takes'],
  'a lane\'s index freed at its taken end with a record still in flight' =>
    ["\tif (--k->detached == 0)\n", "\tif (--k->detached == 0 || k->next == QUEUE_NONE)\n", 'lanedown',
     'liberx/erx_file_core.c'],
  "an offer's names' order not checked" =>
    ["\t\tif (i > 0 && erx_name_cmp(", "\t\tif (false && erx_name_cmp(", 'fills'],
  "a fill's page index checked against the page count plus one" =>
    ['if (f->pages[i].index >= pages ||', 'if (f->pages[i].index > pages ||', 'fills'],
  "a not-taken row's open answered free" =>
    ['f->open.back = (erx_file_back_t){ .kind = ERX_FILE_BACK_CLUNK, .word = f->open.word };',
     'f->open.back = (erx_file_back_t){ .kind = ERX_FILE_BACK_FREE, .word = f->open.word };', 'fills'],
  'each fill checked against the share alone' =>
    ['if (cost > o->share - *charged)', 'if (cost > o->share + 0 * *charged)', 'meets'],
  'a fill whose attributes name another path taken' =>
    ["\tif (f->attr.qid.e2 != f->path)\n\t\treturn (false);\n", '', 'installs'],
  'a name past 255 bytes taken' =>
    ['if (n->len == 0 || n->len > ERX_FILE_FILL_NAME_MAX)', 'if (n->len == 0 || n->len > ERX_FILE_FILL_NAME_MAX + 1)', 'installs'],
  'read access taken on a directory' =>
    ['(f->access != ERX_FILE_FILL_READ || type != ERX_P9_S_IFREG)', '(f->access != ERX_FILE_FILL_READ)', 'installs'],
  'pages taken on a directory' =>
    ['if (f->npages != 0 && type != ERX_P9_S_IFREG)', 'if (false)', 'installs'],
  'stale names kept after a report' =>
    ["\tvalues_empty(c, n);\n\tused(c, n, NULL);\n}", "\tused(c, n, NULL);\n}", 'installs'],
  'a dropped page\'s charge leaving early' =>
    ["\to->drop_tail = p;\n}", "\to->drop_tail = p;\n\to->charged -= ERX_FILE_FILL_CELL + ERX_FILE_FILL_PAGE;\n}", 'installs'],
  'a taken page\'s word handed back as well' =>
    ["if (!take || cost == 0 || !fill_take(c, o, f, cost))", "if (!take || cost == 0 || !fill_take(c, o, f, cost) || f->npages > 0)",
     'installs'],
  'a report not applied before the reply' =>
    ["\toffer_settle(c, o, offer, true);\n\tif (f->attached) {", "\tif (f->attached) {", 'installs'],
  'the core answering nothing itself' =>
    ["\tif (core_answers(c, l, ltag, &r, &at))\n", "\tif (false && core_answers(c, l, ltag, &r, &at))\n", 'answers'],
  'an answer from a row whose report has not applied' =>
    ["\treturn (n != ROW_NONE && c->node[n].row.state == ROW_LIVE && c->node[n].filled ? n : ROW_NONE);\n}\n\n/* The resident row open",
     "\treturn (n != ROW_NONE && c->node[n].row.state == ROW_LIVE ? n : ROW_NONE);\n}\n\n/* The resident row open", 'answers'],
  'a read past the cached pages answered' =>
    ["\t\tif (t == NULL)\n\t\t\treturn (false);\n\t\tused(c, n, p);\n\t\tmemcpy(", "\t\tif (t == NULL)\n\t\t\tbreak;\n\t\tused(c, n, p);\n\t\tmemcpy(", 'answers'],
  'a core open that grants write' =>
    ['return (!erx_file_record_writes(r) && (h.flags', 'return ((h.flags', 'answers'],
  'a create of a name complete names lack answered ENOENT at the core' =>
    ['return (!erx_file_record_writes(r) && (h.flags & ~(uint32_t)(ERX_FILE_OPEN_DIRECTORY | ERX_FILE_OPEN_APPEND)) == 0 &&',
     'return (', 'answers'],
  'a core open within its row\'s open but past its last fill' =>
    [' && nr->named == ERX_FILE_FILL_READ));', '));', 'answers'],
  'a core open with no access walked to by a name' =>
    ["(h.access != ERX_FILE_ACCESS_NONE || p->names == 0)", "(h.access != ERX_FILE_ACCESS_NONE || (p->names | 1) != 0)", 'answers'],
  'a record on a core open sent with the open\'s own word' =>
    ["\t\tif (f->node[k] != ROW_NONE)\n\t\t\t/* A core open", "\t\tif (false)\n\t\t\t/* A core open", 'answers'],
  'a name fill taken from an owner whose tree fills none' =>
    ['if (!fill_formed(f) || ((f->complete || f->nnames != 0) && !o->names))', 'if (!fill_formed(f))', 'nonames'],
  'a refill that takes its fill without first dropping the row\'s old values' =>
    ["\t\tcost -= ERX_FILE_FILL_CELL + o->price;\n\t\tvalues_empty(c, n);\n", "\t\tcost -= ERX_FILE_FILL_CELL + o->price;\n",
     'model'],
  'a refill reckoned before its old values go, so they count against it' =>
    ["\t\tvalues_empty(c, n);\n\t\tused(c, n, NULL);\n\t}\n\tif (o->charged + cost > o->share) {\n\t\troom_make(c, o, cost);\n\t\treturn (false);\n\t}\n",
     "\t}\n\tif (o->charged + cost > o->share) {\n\t\troom_make(c, o, cost);\n\t\treturn (false);\n\t}\n\tif (n != ROW_NONE) {\n\t\tvalues_empty(c, n);\n\t\tused(c, n, NULL);\n\t}\n",
     'refill'],
  'a fill reckoned without what is leaving, so a refill passes the share by its old pages' =>
    ["\tif (o->charged + cost > o->share) {\n\t\troom_make(c, o, cost);", "\tif (o->charged - o->leaving + cost > o->share) {\n\t\troom_make(c, o, cost);",
     'model'],
  'a report applied before the fills, so a fill read before its change keeps stale bytes' =>
    ["\tuint64_t counted = 0, cost;\n\n\tfor (uint32_t i = 0; i < offer->nfills; i++) {",
     "\tuint64_t counted = 0, cost;\n\n\tfor (uint32_t i = 0, n; o != NULL && i < rp->npaths; i++)\n\t\tif ((n = node_by_path(c, o, rp->paths[i])) != ROW_NONE && c->node[n].row.state == ROW_LIVE)\n\t\t\treported(c, n);\n\trp = &(erx_file_report_t){ 0 };\n\tfor (uint32_t i = 0; i < offer->nfills; i++) {",
     'model'],
  'a dropped page\'s charge leaving at its drop, seen by the model' =>
    ["\to->drop_tail = p;\n}", "\to->drop_tail = p;\n\to->charged -= ERX_FILE_FILL_CELL + ERX_FILE_FILL_PAGE;\n}", 'model'],
  'a held row taken as idle, so the share evicts it' =>
    ['return (nr->cores == 0 && nr->with == 0);', 'return (nr->with == 0);', 'model'],
  'a read that leaves its page\'s place by use as it was' =>
    ["\t\tused(c, n, p);\n\t\tmemcpy(", "\t\tmemcpy(", 'model'],
  'what is leaving left out of the room eviction makes' =>
    ['while (o->charged - o->leaving + cost > o->share) {', 'while (o->charged + cost > o->share) {', 'model'],
  'eviction that drops before it plans, so a fill no eviction can make room for still drops every page' =>
    ["\tif (o->charged - o->leaving - room_could(c, o) + cost > o->share)\n\t\treturn;\n", "\t(void)room_could(c, o);\n", 'model'],
  'a report applied after the reply is published' =>
    ["\toffer_settle(c, o, offer, true);\n\tif (f->attached) {\n\t\tif (instead != 0)\n\t\t\t*out = status_reply(instead);\n\t\t(void)erx_file_lane_answer(l->end, f->lane_tag, out, slot);\n",
     "\tif (f->attached) {\n\t\tif (instead != 0)\n\t\t\t*out = status_reply(instead);\n\t\t(void)erx_file_lane_answer(l->end, f->lane_tag, out, slot);\n\t\toffer_settle(c, o, offer, true);\n", 'reportfirst'],
  'an owner\'s end leaving the records of an ended lane in flight' =>
    ["\t\tif (f->kind == FLIGHT_LANE) {\n\t\t\tlane_finish(c, e);\n\t\t\tcontinue;\n",
     "\t\tif (f->kind == FLIGHT_LANE) {\n\t\t\tcontinue;\n", 'ownerlane'],
  'an answered lane record finished plainly, the node rows its core opens rest on kept' =>
    ["\tlane_finish(c, tag.entry);\n", "\terx_file_flight_finish(c, tag.entry);\n", 'answers'],
}.freeze

  # Every source is compiled once per run into WORK, and each driver is linked from those objects: the modes share
  # two drivers, one with the plain lane and one with the hooked lane, and a seeded fault compiles again only the
  # one file it edits. The compiles and the seeded faults' builds and runs go JOBS at a time.
  WORK = Dir.mktmpdir('erx-file-serve-')
  Minitest.after_run { FileUtils.remove_entry(WORK) }
  JOBS = Etc.nprocessors

  MODES.each do |mode|
    define_method("test_#{mode}") do
      output, status = run_mode(driver(hooked: hooked?(mode)), mode)
      assert status.success?, output
      assert_equal "ok #{mode}\n", output.lines.grep(/\Aok /).join
    end
  end

  def test_seeded_faults_are_caught
    seeded = MUTANTS.each_with_index.map do |(name, (original, replacement, mode, file)), index|
      edited = File.join(ROOT, file || 'liberx/erx_file_serve.c')
      source = text(edited, hooked: hooked?(mode))
      assert_equal 1, source.scan(original).size, "mutant #{name} must edit exactly one place"
      [name, mode, edited, write("mutant-#{index}.c", source.sub(original, replacement))]
    end
    # The workers share the objects, so they are built here first, on this thread.
    objects(hooked: true)
    failures = in_parallel(seeded) do |name, mode, edited, mutant|
      object, output, status = compile(mutant)
      next "seeded fault #{name} does not build:\n#{output}" unless status.success?

      objects = objects(hooked: hooked?(mode)).merge(edited => object)
      program, output, status = link(objects, "driver-#{File.basename(mutant, '.c')}")
      next "seeded fault #{name} does not link:\n#{output}" unless status.success?

      "seeded fault not caught by #{mode}: #{name}" if run_mode(program, mode).last.success?
    end
    assert failures.none?, failures.compact.join("\n\n")
  end

  # Values computed once per run and shared by every test: the objects and the two drivers.
  def self.once(key)
    (@once ||= {}).fetch(key) { @once[key] = yield }
  end

  private

  def hooked?(mode) = HOOKED.include?(mode)

  # The text a driver compiles from file: the hooked lane carries the publish hook.
  def text(file, hooked:)
    source = File.read(file)
    return source unless file == LANE && hooked

    original, replacement = PUBLISHED
    assert_equal 1, source.scan(original).size, 'the lane hook must edit exactly one place'
    source.sub(original, replacement)
  end

  # The objects of a driver, by the source file each stands for.
  def objects(hooked:)
    plain, lane = self.class.once(:objects) { compile_all }
    hooked ? plain.merge(LANE => lane) : plain
  end

  # The objects of every source and of the hooked lane, the plain ones by source file.
  def compile_all
    lane = write('lane-hooked.c', text(LANE, hooked: true))
    built = in_parallel([SERVE, *SOURCES, lane]) { |source| [source, *compile(source)] }
    built.each { |source, _, output, status| assert status.success?, "#{source}:\n#{output}" }
    objects = built.to_h { |source, object| [source, object] }
    [objects.except(lane), objects.fetch(lane)]
  end

  def driver(hooked:)
    self.class.once([:driver, hooked]) do
      program, output, status = link(objects(hooked: hooked), "driver-#{hooked ? 'hooked' : 'plain'}")
      assert status.success?, output
      program
    end
  end

  def write(name, source) = File.join(WORK, name).tap { |path| File.write(path, source) }

  # Compiles one source into WORK, its object named by its path so that two files of one basename cannot meet.
  def compile(source)
    name = source.delete_prefix("#{WORK}/").delete_prefix("#{ROOT}/").tr('/', '-')
    object = File.join(WORK, "#{name}.o")
    output, status = Open3.capture2e(COMPILER, *FLAGS, '-I', File.join(ROOT, 'include'), '-I', File.join(GEN, 'include'),
                                     '-I', File.join(ROOT, 'liberx'), '-c', source, '-o', object, stdin_data: '')
    [object, output, status]
  end

  def link(objects, name)
    program = File.join(WORK, name)
    output, status = Open3.capture2e(COMPILER, *FLAGS, *objects.values, '-o', program, stdin_data: '')
    [program, output, status]
  end

  # The block's result for each item, in the items' order, computed JOBS at a time.
  def in_parallel(items)
    queue = Queue.new
    items.each_with_index { |item, index| queue << [item, index] }
    queue.close
    workers = Array.new([JOBS, items.size].min) do
      Thread.new do
        done = []
        while (job = queue.pop)
          done << [job.last, yield(job.first)]
        end
        done
      end
    end
    workers.flat_map(&:value).sort_by(&:first).map(&:last)
  end

  def run_mode(program, mode)
    env = Erx::SanitizerEnvironment.call(compiler: COMPILER)
    Open3.capture2e(env, 'gtimeout', '-k', '10', '300', program, mode, stdin_data: '')
  end
end

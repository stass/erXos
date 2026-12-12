# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true
# erx-gate: sanitizers

require 'minitest/autorun'
require 'open3'
require 'tmpdir'
require_relative '../../tools/lib/erx/generated'
require_relative '../../tools/lib/erx/sanitizer_environment'

# The session's file core (liberx/erx_file_core.c, docs/design-file-requests.md, "The file
# core" and "Waiting") through test/fixtures/file_core_driver.c, one mode for each of the
# design's host tests: "A call runs once" over the request slot's states exhaustively, "A
# step that does not answer changes nothing else", "A record held between the receive and
# the step" and "A reply is held to its request" under the address and undefined
# sanitizers, "A reply is published once" under ThreadSanitizer, and the hand-on queue's
# "Whatever queues triggers the port", "A cancel never overtakes its record", at a slot and at
# an image's end, and a queued write that outlives its image and is copied once, at the take. Each seeded fault must make its mode fail.
class ErxFileCoreTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)
  Erx::Generated.ensure(root: ROOT)
  GEN = File.join(ROOT, Erx::Generated::OUTPUT)
  CORE = File.join(ROOT, 'liberx/erx_file_core.c')
  IMPL = File.join(ROOT, 'liberx/erx_file_core_impl.h')
  SERVE = File.join(ROOT, 'liberx/erx_file_serve.c')
  DESC = File.join(ROOT, 'liberx/erx_file_desc.c')
  SOURCES = [SERVE, File.join(ROOT, 'liberx/erx_file_reserve.c'), File.join(ROOT, 'liberx/erx_avl.c'),
             DESC, File.join(ROOT, 'liberx/erx_resolve.c'), File.join(ROOT, 'liberx/erx_tmp_tree.c'),
             File.join(ROOT, 'liberx/erx_file_lane.c'), File.join(ROOT, 'liberx/erx_file_client.c'), File.join(ROOT, 'liberx/erx_file_record.c'),
             File.join(ROOT, 'liberx/erx_utf8.c'),
             File.join(GEN, 'liberx/generated/file_record.c'), File.join(ROOT, 'test/fixtures/file_core_driver.c')].freeze
  COMPILER = ENV.fetch('ERX_CLANG', 'clang')
  FLAGS = ['-std=c17', '-Wall', '-Wextra', '-Werror', '-O1', '-g'].freeze
  SANITIZERS = { address: ['-fsanitize=address,undefined', '-fno-sanitize-recover=undefined'],
                 thread: ['-fsanitize=thread'] }.freeze
  MODES = { 'states' => :address, 'quiet' => :address, 'held' => :address, 'replies' => :address, 'area' => :address, 'whole' => :address,
            'publish' => :thread, 'trigger' => :address, 'cancels' => :address, 'ended' => :address,
            'endcancels' => :address, 'detached' => :address, 'session' => :address, 'receiver' => :address,
            'authority' => :address, 'shared' => :address, 'unlinked' => :address, 'tables' => :address,
            'short' => :address, 'owners' => :address, 'namespaces' => :address, 'starts' => :address,
            'gate' => :address, 'erlang' => :address, 'links' => :address, 'setattr' => :address, 'paths' => :address,
            'gateopen' => :address }.freeze

  # A seeded fault, the edit that plants it, the mode that must catch it, and the file it edits
  # when that is not liberx/erx_file_core.c.
  MUTANTS = {
    'the slot check removed: a record runs again' =>
      ['switch (slot_decide(s->state, s->number, w.sequence)) {', 'switch (slot_decide(s->state, s->number, w.sequence) | DECIDE_RUN) {',
       'states'],
    'a refused record moves its slot' =>
      ["\ts = &im->slot[w.slot];\n", "\ts = &im->slot[w.slot];\n\ts->number = w.sequence;\n", 'quiet'],
    'the label without its generation' =>
      ['k->state == CALLER_LIVE && k->generation == label >> INDEX_BITS', 'k->state == CALLER_LIVE', 'held'],
    'the owner not compared' => [' f->owner != owner ||', ' (owner & 0) != 0 ||', 'replies'],
    'a data area of the wrong size laid out' =>
      [' || bytes != erx_file_area_bytes(nslots))', ' || bytes < ERX_PROG_DATA_CELLS_BYTES)', 'area'],
    'a whole reply not split at its head' =>
      ["head = erx_file_reply_head_size(&f->record, status);", "head = len + (status & 0);", 'whole'],
    'a byte past a whole reply\'s tail taken' =>
      ['(fit == TAIL_EXACT && out->tail.len != slot_len)', '(fit == TAIL_EXACT && out->tail.len > slot_len)', 'whole'],
    'the generation not compared' => [' f->generation != tag.generation ||', '', 'replies'],
    'the sequence word stored before the reply' =>
      ["\t(void)erx_file_tail_write(&out->tail, slot,",
       "\tatomic_store_explicit(&cell->sequence, s->number, memory_order_release);\n" \
       "\t(void)erx_file_tail_write(&out->tail, slot,", 'publish'],
    'the told mark cleared at each take' =>
      ["\t\tuint32_t id = c->queue_head, *link;\n", "\t\tuint32_t id = c->queue_head, *link;\n\n\t\tc->told = false;\n",
       'trigger', SERVE],
    'the port not marked told' => ["\tif (fx.port)\n\t\tc->told = true;\n", '', 'trigger', SERVE],
    'a cancel sent ahead of its record' =>
      ["\t\terx_file_handon(c, QUEUE_CELL, cell);\n",
       "\t\tc->cell[cell].next = c->queue_head;\n\t\tc->queue_head = erx_file_queue_id(c, QUEUE_CELL, cell);\n" \
       "\t\tif (c->queue_tail == QUEUE_NONE)\n\t\t\tc->queue_tail = c->queue_head;\n", 'cancels', SERVE],
    'one cancel cell a slot' => ['for (uint32_t k = 0; k < CELLS_A_PLACE; k++) {', 'for (uint32_t k = 0; k < 1; k++) {',
                                 'cancels', SERVE],
    'the caller\'s end linked at the queue\'s head' =>
      ["\terx_file_handon(c, QUEUE_CALLER, index);\n",
       "\terx_file_caller_at(c, index)->next = c->queue_head;\n" \
       "\tc->queue_head = erx_file_queue_id(c, QUEUE_CALLER, index);\n" \
       "\tif (c->queue_tail == QUEUE_NONE)\n\t\tc->queue_tail = c->queue_head;\n", 'ended', SERVE],
    'a cancel that names no caller, which the core\'s port cannot hand on' =>
      ["\t    .caller = flight_caller(c, f) };\n\treturn (true);", "\t};\n\treturn (true);", 'ended', SERVE],
    'the image\'s area let go at its exit record' =>
      ["\tmemset(im->slot, 0, sizeof(im->slot));\n", "\tmemset(im->slot, 0, sizeof(im->slot));\n" \
       "\tim->area = (erx_file_area_t){ 0 };\n", 'ended'],
    'an image\'s end cancelling only records the core marks waiting' =>
      ["\t\t\terx_file_cancel_queue(c, e);\n", "\t\t\t(void)e;\n", 'endcancels'],
    "an ended image's index not freed by its last detached record" =>
      ["\tif (--k->detached == 0)\n\t\tk->state = CALLER_FREE;\n", "\t--k->detached;\n", 'detached'],
    "an owner's end skipping the records handed to it from images" =>
      ["\t\tif (!f->live || f->owner != owner)\n", "\t\tif (!f->live || f->owner != owner || f->kind == FLIGHT_IMAGE)\n",
       'receiver', SERVE],
    "a record of an image whose owner ended queued for it" =>
      ["\tif (!erx_file_owner_live(c, im->owner) && op", "\tif (im->owner == UINT32_MAX && op", 'receiver'],
    'the authority check made against the access mode' =>
      ['return (d->authority == ERX_FILE_RW ? 0 : EROFS);', 'return ((d->access & ERX_TMP_WRITE) != 0 ? 0 : EROFS);',
       'authority', DESC],
    'the share made as a copy of the description' =>
      ["\t\ta->open = open_take(c, to_label, from->description);\n",
       "\t{ const description_t *src = &c->description[from->description];\n" \
       "\tconst uint32_t copy = description_take(c, to_label, (description_kind_t)src->kind, (enum erx_tmp_access)src->access,\n" \
       "\t    (erx_file_entry_t){ .rights = (erx_file_rights_t)src->authority, .dev = src->dev });\n\tc->description[copy].file = src->file;\n" \
       "\ta->open = open_take(c, to_label, copy); }\n", 'shared', DESC],
    'an open that holds no open of the tree: the node freed at the unlink' =>
      ['q = (erx_tmp_request_t){ .op = ERX_TMP_OPEN,', 'q = (erx_tmp_request_t){ .op = ERX_TMP_GETATTR,', 'unlinked', DESC],
    "an open's image not compared" =>
      ['o->label != 0 && o->label == label && o->generation', 'o->label != 0 && (label | 1) != 0 && o->generation', 'tables', DESC],
    "an open's generation not compared: a closed number names a later open" =>
      ['o->label == label && o->generation == number >> 32 ?', 'o->label == label ?', 'tables', DESC],
    "an ended image's opens left open" => ["\terx_file_image_opens_end(c, label);\n", '', 'tables'],
    "an image's opens limit off by one" => ['im->opens >= c->image_opens', 'im->opens > c->image_opens', 'tables', DESC],
    "a share that answers more access than its description's" =>
      ["\t\ta->access = (enum erx_tmp_access)description_of(c, from)->access;\n", "\t\ta->access = ERX_TMP_READ_WRITE;\n",
       'authority', DESC],
    "a share made the starter's open, so the receiver's descriptor names another image's row" =>
      ["\t\ta->open = open_take(c, to_label, from->description);\n", "\t\ta->open = open_take(c, label, from->description);\n",
       'authority', DESC],
    "a share into the session's Erlang, outside the programs' pool" =>
      ["\telse if (erlang_image(to))\n\t\terror = EINVAL;\n", '', 'tables', DESC],
    "a share counted against the starter, not the receiver" =>
      ["\telse if ((error = open_room(c, to_label)) == 0) {\n", "\telse if ((error = open_room(c, label)) == 0) {\n", 'tables', DESC],
    "a close that gives an image's count nothing back" => ["\tim->opens--;\n", '', 'tables', DESC],
    "the programs' rows past the Erlang's reserve" =>
      ["\t    (!erlang_image(im) && c->program_opens >= programs_pool(c)))\n", "\t    false)\n", 'tables', DESC],
    'the programs at their pool answered EMFILE' =>
      ["programs_pool(c)))\n\t\treturn (ENFILE);", "programs_pool(c)))\n\t\treturn (EMFILE);", 'tables', DESC],
    "a program's limit applied to the Erlang" =>
      ["\tif (!erlang_image(im) && im->opens >= c->image_opens)", "\tif (im->opens >= c->image_opens)", 'tables', DESC],
    'the pages past the keep left in the reserve' =>
      ['.spare = erx_file_reserve_spare(&c->reserve), .let_go', '.spare = { 0 }, .let_go', 'short', SERVE],
    "an owner open's record answered after its owner's end" =>
      ["\t\tif (!erx_file_owner_live(c, (*d)->file.owner.owner))\n\t\t\treturn (EIO);\n", '', 'owners', DESC],
    "a description's last share leaving its owner open open" =>
      ["\tif (d->kind == DESCRIPTION_OWNER) {\n\t\towner_close(c, dn);", "\tif (d->kind == DESCRIPTION_OWNER) {\n\t\tdescription_free(c, dn);",
       'owners', DESC],
    "a description's authority not the entry's" =>
      ['.authority = (uint8_t)entry.rights,', '.authority = (uint8_t)ERX_FILE_RW,', 'owners', DESC],
    'a close handed to an ended owner' =>
      ['const bool live = erx_file_owner_live(c, d->file.owner.owner);', 'const bool live = true;', 'owners', DESC],
    "a replace letting the old table go before it holds the new" =>
      ["\tns->holds++;\n\told = im->ns;", "\told = im->ns;", 'namespaces'],
    "a resolution's hold not counted" => ["\tim->ns->holds++;\n\treturn (im->ns);", "\treturn (im->ns);", 'namespaces'],
    "an image's end keeping its table" => ['let_go = erx_file_ns_let(im->ns);', 'let_go = NULL;', 'namespaces'],
    "an fstat's dev not the description's" => ["\tr.dev = dev;\n", "\tr.dev = dev & 0;\n", 'gate', DESC],
    "an fstat answering the asking image's user" => ["\tr.attr.uid = ERX_TMP_OWNER;", "\tr.attr.uid = 1001;", 'gate', DESC],
    "a mkdir's rights not checked" => ["\t} else if (rights != ERX_FILE_RW) {\n\t\terror = EROFS;\n\t} else if (names.len == 0) {\n\t\terror = EEXIST;\n\t} else {\n\t\tconst size_t parent = split(names, &q.u.make.name);\n\n\t\tq.u.make.what = ERX_TMP_MAKE_DIRECTORY;",
                                       "\t} else if ((rights & 0) != 0) {\n\t\terror = EROFS;\n\t} else if (names.len == 0) {\n\t\terror = EEXIST;\n\t} else {\n\t\tconst size_t parent = split(names, &q.u.make.name);\n\n\t\tq.u.make.what = ERX_TMP_MAKE_DIRECTORY;",
                                       'erlang', DESC],
    'a place check that lets .. through' => ["(n == 2 && text[at] == '.' && text[at + 1] == '.')", 'false', 'starts'],
    "a readdir's names not copied" => ["memcpy(out[i].name, rows[i].name.p, rows[i].name.len);", '', 'erlang', DESC],
    "a write that answers no place, so an append takes it from a getattr" => ["\t\t\ta->at = r.at;\n", '', 'erlang', DESC],
    "a link's open answering the tree's ELOOP" =>
      ["\t\treturn (error == ELOOP ? EMLINK : error);\n", "\t\treturn (error);\n", 'setattr', DESC],
    'a setattr by names not held to its entry' =>
      ["\telse if (rights != ERX_FILE_RW)\n\t\terror = EROFS;\n\telse if ((error = look_up(c, names.text, names.len, now, &q.u.setattr.ino",
       "\telse if ((rights & 0) != 0)\n\t\terror = EROFS;\n\telse if ((error = look_up(c, names.text, names.len, now, &q.u.setattr.ino", 'setattr', DESC],
    'a hard link to the wrong node' => ["&q.u.make.target, &lack)) == 0) {", "&q.u.make.dir, &lack)) == 0) {", 'links', DESC],
    "a name no entry places answered ENOENT" =>
      ['return (ELSEWHERE);	/* the handler', 'return (ENOENT);	/* the handler', 'paths', DESC],
    'a target the core judges whole by its own walk' =>
      ['erx_resolve_reached(&c->resolve, &reply)', 'reply.end == 0', 'paths', DESC],
    "an owner's entry walked on /tmp's tree" =>
      ["kind != ERX_FILE_PROVIDER_TREE ||", "kind == 0 ||", 'paths', DESC],
    'a stale generation names the row' => ['o->generation == number >> 32 ?', 'true ?', 'gateopen', DESC],
    "another image's number names its open" => ['o->label != 0 && o->label == label &&', 'o->label != 0 && label != 0 &&', 'gateopen', DESC],
    "a gate's close leaves the open" => ["\t\topen_end(c, (uint32_t)(o - c->image_open), now);\n\t} else if (r->op->number == ERX_FILE_OP_READ",
                                        "\t\t(void)o;\n\t} else if (r->op->number == ERX_FILE_OP_READ", 'gateopen', DESC],
    "an open wider than its entry's rights" =>
      ['if (entry.rights != ERX_FILE_RW && ((access & ERX_TMP_WRITE) != 0', 'if ((entry.rights & 0) != 0 && ((access & ERX_TMP_WRITE) != 0',
       'gateopen', DESC],
    "a create's empty-root EROFS answered" => ['return (action.error == EROFS ? ELSEWHERE : action.error);', 'return (action.error);',
                                               'gateopen', DESC],
    "a gate's setattr wider than its entry's rights" =>
      ["if ((error = setattr_authority(d)) != 0)\n\t\treturn (error);\n\tq.u.setattr", "if ((error = 0) != 0)\n\t\treturn (error);\n\tq.u.setattr", 'gateopen', DESC],
    "a gate's EROFS answered ahead of its time's EINVAL" =>
      ['return (error != 0 ? error : description_setattr(c, d, ch, now, lack));',
       'return (setattr_authority(d) != 0 ? EROFS : error != 0 ? error : description_setattr(c, d, ch, now, lack));',
       'gateopen', DESC],
    "a gate's seconds past INT64_MAX taken as a time before the epoch" =>
      ['sec > INT64_MAX || __builtin_mul_overflow', '__builtin_mul_overflow', 'gateopen', DESC],
    "a gate's now taken as the record's seconds" =>
      ["\t\t*set |= bit | now_bit;\n", "\t\t*set |= bit | (now_bit & 0);\n", 'gateopen', DESC],
    "a gate's time past the tree's nanoseconds wrapped" =>
      ['__builtin_mul_overflow((int64_t)sec, INT64_C(1000000000), &ns) ||', '((ns = (int64_t)(sec * 1000000000u)) & 0) ||',
       'gateopen', DESC],
    "a gate answer not kept for the record's retry" => ["\tpublish(im, index, &out, NULL);\n}\n", "\tim->slot[index].state = SLOT_KEPT;\n}\n", 'gate']
  }.freeze

  MODES.each_key do |mode|
    define_method("test_#{mode}") do
      Dir.mktmpdir('erx-file-core-') do |work|
        output, status = run_mode(build(work, CORE, MODES.fetch(mode)), mode)
        assert status.success?, output
        assert_equal "ok #{mode}\n", output.lines.grep(/\Aok /).join
      end
    end
  end

  def test_seeded_faults_are_caught
    Dir.mktmpdir('erx-file-core-mutant-') do |work|
      # A seeded copy includes the core's private header from beside it, as the core does.
      File.write(File.join(work, 'erx_file_core_impl.h'), File.read(IMPL))
      MUTANTS.each do |name, (original, replacement, mode, file)|
        edited = file || CORE
        source = File.read(edited)
        assert_equal 1, source.scan(original).size, "mutant #{name} must edit exactly one place"
        mutant = File.join(work, "#{name.delete('^a-z')}.c")
        File.write(mutant, source.sub(original, replacement))
        _, status = run_mode(build(work, mutant, MODES.fetch(mode), replaces: edited), mode)
        refute status.success?, "seeded fault not caught by #{mode}: #{name}"
      end
    end
  end

  private

  # Builds the driver with source in place of the file it replaces, the session core by default.
  def build(work, source, sanitizer, replaces: CORE)
    program = File.join(work, "driver-#{File.basename(source, '.c')}-#{sanitizer}")
    return program if File.exist?(program)

    sources = [CORE, *SOURCES].map { |file| file == replaces ? source : file }
    output, status = Open3.capture2e(COMPILER, *FLAGS, *SANITIZERS.fetch(sanitizer), '-I', File.join(ROOT, 'include'),
                                     '-I', File.join(GEN, 'include'), '-I', File.dirname(source), '-I',
                                     File.join(ROOT, 'liberx'), *sources, '-o', program, stdin_data: '')
    assert status.success?, output
    program
  end

  def run_mode(program, mode)
    env = Erx::SanitizerEnvironment.call(compiler: COMPILER)
    output, status = Open3.capture2e(env, 'gtimeout', '-k', '10', '300', program, mode, stdin_data: '')
    [output, status]
  end
end

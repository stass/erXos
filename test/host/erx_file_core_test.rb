# Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
# SPDX-License-Identifier: BSD-2-Clause
# frozen_string_literal: true
# erx-gate: sanitizers

require 'minitest/autorun'
require_relative '../../tools/lib/erx/generated'
require_relative 'driver_build_helper'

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
  SERVE = File.join(ROOT, 'liberx/erx_file_serve.c')
  DESC = File.join(ROOT, 'liberx/erx_file_desc.c')
  SOURCES = [SERVE, File.join(ROOT, 'liberx/erx_file_reserve.c'), File.join(ROOT, 'liberx/erx_avl.c'),
             DESC, File.join(ROOT, 'liberx/erx_resolve.c'), File.join(ROOT, 'liberx/release_fs.c'), File.join(ROOT, 'liberx/erx_tmp_tree.c'),
             File.join(ROOT, 'liberx/erx_file_lane.c'), File.join(ROOT, 'liberx/erx_file_client.c'), File.join(ROOT, 'liberx/erx_file_record.c'),
             File.join(ROOT, 'liberx/erx_utf8.c'),
             File.join(GEN, 'liberx/generated/file_record.c'), File.join(ROOT, 'test/fixtures/file_core_driver.c')].freeze
  FLAGS = ['-std=c17', '-Wall', '-Wextra', '-Werror', '-O1', '-g'].freeze
  SANITIZERS = { address: ['-fsanitize=address,undefined', '-fno-sanitize-recover=undefined'],
                 thread: ['-fsanitize=thread'] }.freeze
  MODES = { 'states' => :address, 'quiet' => :address, 'held' => :address, 'replies' => :address, 'area' => :address, 'whole' => :address,
            'publish' => :thread, 'trigger' => :address, 'cancels' => :address, 'ended' => :address,
            'endcancels' => :address, 'detached' => :address, 'session' => :address, 'receiver' => :address,
            'authority' => :address, 'shared' => :address, 'unlinked' => :address, 'tables' => :address,
            'short' => :address, 'owners' => :address, 'namespaces' => :address, 'starts' => :address,
            'gate' => :address, 'erlang' => :address, 'links' => :address, 'setattr' => :address, 'paths' => :address, 'release' => :address,
            'gateopen' => :address, 'dirs' => :address, 'cwd' => :address, 'names' => :address }.freeze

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
    "a mkdir's rights not checked" => ["\tif (rights != ERX_FILE_RW)\n\t\treturn (EROFS);\n\tif (names.len == 0)\n\t\treturn (EEXIST);\n\tq.u.make.what = ERX_TMP_MAKE_DIRECTORY;",
                                       "\tif ((rights & 0) != 0)\n\t\treturn (EROFS);\n\tif (names.len == 0)\n\t\treturn (EEXIST);\n\tq.u.make.what = ERX_TMP_MAKE_DIRECTORY;",
                                       'erlang', DESC],
    'a place check that lets .. through' => ["(n == 2 && text[at] == '.' && text[at + 1] == '.')", 'false', 'starts'],
    "a readdir's names not copied" => ["memcpy(out[i].name, rows[i].name.p, rows[i].name.len);", '', 'erlang', DESC],
    "a write that answers no place, so an append takes it from a getattr" => ["\t\t\ta->at = r.at;\n", '', 'erlang', DESC],
    "a link's open answering the tree's ELOOP" =>
      ["\t\treturn (error == ELOOP ? EMLINK : error);\n", "\t\treturn (error);\n", 'setattr', DESC],
    'a setattr by names not held to its entry' =>
      ["\tif (rights != ERX_FILE_RW)\n\t\treturn (EROFS);\n\tq.u.setattr.changes = *changes;",
       "\tif ((rights & 0) != 0)\n\t\treturn (EROFS);\n\tq.u.setattr.changes = *changes;", 'setattr', DESC],
    'a hard link to the wrong node' => ["\tq.u.make.target = target;\n", "\tq.u.make.target = target + 1;\n", 'links', DESC],
    'a name no entry places resent' =>
      ["case ERX_RESOLVE_NOWHERE:\n\t\t\treturn (ENOENT);", "case ERX_RESOLVE_NOWHERE:\n\t\t\treturn (RESEND);", 'paths', DESC],
    "an ended entry's records resent" =>
      ["\t\tif (tree == ERX_FILE_PROVIDER_ENDED)\n\t\t\treturn (EIO);", "\t\tif (tree == ERX_FILE_PROVIDER_ENDED)\n\t\t\treturn (RESEND);", 'paths', DESC],
    "a fixed tree's entry walked on /tmp's tree" =>
      ['!(tree == ERX_FILE_PROVIDER_TMP && c->tmp != NULL)', '!(tree <= ERX_FILE_PROVIDER_BIN && c->tmp != NULL)', 'paths', DESC],
    'a whole table past its bound read' => ['count > ERX_NS_WHOLE_MAX || ', '', 'starts'],
    'a provider kind read by its low byte' => ['kind > UINT8_MAX || ', '', 'starts'],
    "a fixed tree's dev taken from the text" => ['.dev = fixed ? ERX_FILE_TREE_DEV(kind) : dev', '.dev = dev', 'starts'],
    'a target the core judges whole by its own walk' =>
      ['erx_resolve_reached(&c->resolve, &reply)', 'reply.end == 0', 'paths', DESC],
    "an owner's entry walked on /tmp's tree" =>
      ['!(tree == ERX_FILE_PROVIDER_TMP && c->tmp != NULL)', '!(tree != 0 && c->tmp != NULL)', 'paths', DESC],
    'a release file opened before its check' =>
      ['kind == ERX_RELEASE_FS_FILE && !erx_release_fs_checked(c->release, file)', 'false', 'release', DESC],
    'the core sets its own mode' => ['.mode = r.mode, .nlink = 1', '.mode = S_IFREG | 0444, .nlink = 1', 'release', DESC],
    'a release read past the file' => ['n = offset < f->size ? f->size - offset : 0;', 'n = h.count;', 'release', DESC],
    'a release write open taken' => ["\tif (changes)\n\t\treturn (EROFS);\n", '', 'release', DESC],
    "a path from an open looked up in the opener's table" =>
      ['open_of(c, erx_file_caller_label(c, (uint32_t)(im - c->image)), w.open)', 'open_of(c, erx_file_caller_label(c, 0), w.open)', 'dirs', DESC],
    'a path from an open resolved from the working directory' =>
      ['*base = (erx_ns_names_t){ c->place_text, place_gather(d, c->place_text) };', '*base = (erx_ns_names_t){ im->cwd, im->cwd_len };', 'dirs', DESC],
    'a place kept in its last cell alone' => ["\t\ttail = &cell->next;\n", "\t\ttail = &head;\n", 'dirs', DESC],
    'a readdir that never advances the offset' =>
      ['d->offset = p->last;', 'd->offset = 0;', 'dirs', DESC],
    'a mount point below a directory ignored' =>
      ["point.text[place.len] != '/'", "point.text[place.len] == '/'", 'dirs', DESC],
    'a mount point hides no name' =>
      ['below.len == len &&', 'below.len == len + 1 &&', 'release', DESC],
    'an offset in the mount entries lists its own again' =>
      ['MOUNT_BASE + ++k <= from', 'MOUNT_BASE + ++k < from', 'release', DESC],
    'a stale generation names the row' => ['o->generation == number >> 32 ?', 'true ?', 'gateopen', DESC],
    "another image's number names its open" => ['o->label != 0 && o->label == label &&', 'o->label != 0 && label != 0 &&', 'gateopen', DESC],
    "a gate's close leaves the open" => ["\t\topen_end(c, (uint32_t)(o - c->image_open), now);\n\t} else if (r->op->number == ERX_FILE_OP_READ",
                                        "\t\t(void)o;\n\t} else if (r->op->number == ERX_FILE_OP_READ", 'gateopen', DESC],
    "an open wider than its entry's rights" =>
      ['if (entry.rights != ERX_FILE_RW && ((access & ERX_TMP_WRITE) != 0', 'if ((entry.rights & 0) != 0 && ((access & ERX_TMP_WRITE) != 0',
       'gateopen', DESC],
    "a create's empty-root EROFS answered" => ['return (action.error == EROFS ? RESEND : action.error);', 'return (action.error);',
                                               'gateopen', DESC],
    "a gate's setattr wider than its entry's rights" =>
      ["if ((error = setattr_authority(d)) != 0)\n\t\treturn (error);\n\tq.u.setattr", "if ((error = 0) != 0)\n\t\treturn (error);\n\tq.u.setattr", 'gateopen', DESC],
    "a gate's EROFS answered ahead of its time's EINVAL" =>
      ["\tif ((error = changes_of(&h, &ch)) != 0)\n\t\treturn (error);\n\treturn (description_setattr(",
       "\tif ((error = setattr_authority(d) != 0 ? EROFS : changes_of(&h, &ch)) != 0)\n\t\treturn (error);\n\treturn (description_setattr(",
       'gateopen', DESC],
    "a gate's seconds past INT64_MAX taken as a time before the epoch" =>
      ['sec > INT64_MAX || __builtin_mul_overflow', '__builtin_mul_overflow', 'gateopen', DESC],
    "a gate's now taken as the record's seconds" =>
      ["\t\t*set |= bit | now_bit;\n", "\t\t*set |= bit | (now_bit & 0);\n", 'gateopen', DESC],
    "a gate's time past the tree's nanoseconds wrapped" =>
      ['__builtin_mul_overflow((int64_t)sec, INT64_C(1000000000), &ns) ||', '((ns = (int64_t)(sec * 1000000000u)) & 0) ||',
       'gateopen', DESC],
    "a chdir that takes a file for its working directory" =>
      ["\tif (attr.kind != ERX_TMP_DIRECTORY)\n\t\treturn (ENOTDIR);\n", "", 'cwd', DESC],
    "a chdir answered but not kept" => ["\terx_file_cwd_keep(im, place);\n\treturn (0);", "\treturn (0);", 'cwd', DESC],
    "a rename's source taken through a read-only entry" =>
      ["\tif (provider.entry.rights != ERX_FILE_RW)\n\t\treturn (EROFS);\n\tif (from.len == 0)\n\t\treturn (EBUSY);\n\tif ((error = look_up(",
       "\tif (from.len == 0)\n\t\treturn (EBUSY);\n\tif ((error = look_up(", 'names', DESC],
    "a link made through an rx entry" =>
      ["\tif (rights != ERX_FILE_RW)\n\t\treturn (EROFS);\n\tif (to.len == 0)\n\t\treturn (EEXIST);\n\tq.u.make.what = ERX_TMP_MAKE_LINK;",
       "\tif (rights == ERX_FILE_RO)\n\t\treturn (EROFS);\n\tif (to.len == 0)\n\t\treturn (EEXIST);\n\tq.u.make.what = ERX_TMP_MAKE_LINK;", 'names', DESC],
    "a link between entries of other rights performed" =>
      ['to_provider.entry.rights == ERX_FILE_RW && from_provider.entry.rights != to_provider.entry.rights', 'to_provider.entry.rights == ERX_FILE_RW && false', 'names', DESC],
    "a link's EEXIST answered as EXDEV" =>
      ["\t\tif (error == 0)\n\t\t\terror = EEXIST;\n\t\telse if (error == ENOENT)", "\t\tif (error == 0 || error == ENOENT)",
       'names', DESC],
    "a link's directory left for the tree to refuse" =>
      ["\tif (error == 0 && t->attr.kind == ERX_TMP_DIRECTORY)\n\t\terror = EPERM;\n", '', 'names', DESC],
    "X_OK of a file without the owner's read bit" =>
      ['(directory ? S_IXUSR : S_IXUSR | S_IRUSR)', 'S_IXUSR', 'names', DESC],
    "X_OK of a file without the owner's execute bit" =>
      ['(directory ? S_IXUSR : S_IXUSR | S_IRUSR)', '(directory ? S_IXUSR : S_IRUSR)', 'names', DESC],
    "X_OK of a file through an entry that allows no execution" =>
      ['(attr->kind != ERX_TMP_FILE || rights != ERX_FILE_RX)', '(attr->kind != ERX_TMP_FILE)', 'names', DESC],
    "a link's existing path followed past its own link" =>
      ['ERX_RESOLVE_LOOKUP, link_flags(WHERE(h.place).link), &from', 'ERX_RESOLVE_LOOKUP, ERX_RESOLVE_FOLLOW, &from', 'names', DESC],
    "a link's new name made through a link" =>
      ['ERX_RESOLVE_CREATE, 0, &to, &to_provider', 'ERX_RESOLVE_CREATE, ERX_RESOLVE_FOLLOW, &to, &to_provider', 'names', DESC],
    "a gate answer not kept for the record's retry" => ["\tpublish(im, index, &out, NULL);\n}\n", "\tim->slot[index].state = SLOT_KEPT;\n}\n", 'gate']
  }.freeze

  # Every source compiles once per run under each sanitizer, and the modes of a sanitizer share one driver linked
  # from its objects; a seeded fault compiles again only the one file it edits.
  BUILDS = SANITIZERS.to_h do |sanitizer, flags|
    [sanitizer, DriverBuild.new(name: "file-core-#{sanitizer}", root: ROOT, flags: FLAGS + flags,
                                includes: [File.join(ROOT, 'include'), File.join(GEN, 'include'), File.join(ROOT, 'liberx')])]
  end.freeze

  MODES.each_key do |mode|
    define_method("test_#{mode}") do
      build = BUILDS.fetch(MODES.fetch(mode))
      output, status = build.run(driver(build), mode)
      assert status.success?, output
      assert_equal "ok #{mode}\n", output.lines.grep(/\Aok /).join
    end
  end

  def test_seeded_faults_are_caught
    seeded = MUTANTS.each_with_index.map do |(name, (original, replacement, mode, file)), index|
      edited = file || CORE
      source = File.read(edited)
      assert_equal 1, source.scan(original).size, "mutant #{name} must edit exactly one place"
      build = BUILDS.fetch(MODES.fetch(mode))
      [name, mode, build, edited, build.write("mutant-#{index}.c", source.sub(original, replacement))]
    end
    failures = DriverBuild.in_parallel(seeded) do |name, mode, build, edited, mutant|
      object, output, status = build.compile(mutant)
      next "seeded fault #{name} does not build:\n#{output}" unless status.success?

      program, output, status = build.link(objects(build).merge(edited => object).values, "driver-#{File.basename(mutant, '.c')}")
      next "seeded fault #{name} does not link:\n#{output}" unless status.success?

      "seeded fault not caught by #{mode}: #{name}" if build.run(program, mode).last.success?
    end
    assert failures.none?, failures.compact.join("\n\n")
  end

  private

  # The objects of a sanitizer's driver, by the source file each stands for; a seeded copy of the core includes
  # the core's private header through the liberx include path, as the core does from beside it.
  def objects(build)
    build.once(:objects) do
      built = DriverBuild.in_parallel([CORE, *SOURCES]) { |source| [source, *build.compile(source)] }
      built.each { |source, _, output, status| assert status.success?, "#{source}:\n#{output}" }
      built.to_h { |source, object| [source, object] }
    end
  end

  def driver(build)
    build.once(:driver) do
      program, output, status = build.link(objects(build).values, 'driver')
      assert status.success?, output
      program
    end
  end
end

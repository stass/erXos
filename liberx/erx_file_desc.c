/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The images' descriptions and /tmp's tree in the file core
 * (docs/design-file-requests.md, "Descriptions" and "Trees").
 *
 * An image's open is a row of the core's image open table naming a
 * description; a description names a node of /tmp's tree, held by the
 * tree's open record under its handle, or an owner open, by the owner that
 * made it and the number that owner gave it.  A description lives while an
 * open names it.  At its last share a node's description clunks its handle,
 * which frees an unlinked node at its last open, and an owner open's
 * description queues the open's close for its owner, which the hand-on
 * gives the owner only while it lives.  A record on an owner open whose
 * owner has ended answers EIO.
 *
 * Each step decides whole under the caller's lock: its checks, then at most
 * one request of the tree that changes it, then the rows.  The core's
 * lookups set no walked mark and a request short of pages changes nothing,
 * and the rows are taken only once the tree has answered, so a short or
 * refused step leaves the rows and the tree as it found them.  Every step
 * leaves through erx_file_leave, whose effects carry a short step's lack
 * and the pages past the reserve's keep.
 */

#include <sys/stat.h>

#include <errno.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <string.h>

#include <erx/file_core.h>
#include <erx/release_fs.h>
#include <erx/resolve.h>
#include <erx/tmp_tree.h>

#include "erx_file_core_impl.h"

#define	GENERATION_LAST	UINT32_MAX
/* What a tree request answers when the reserve lacks pages, its count in *lack. */
#define	SHORT		(-1)

/* What a step did: its errno, or SHORT and the pages it lacks. */
static done_t
answered(int error, uint32_t lack, erx_file_tmp_answer_t *a)
{
	a->error = error == SHORT ? 0 : error;
	return ((done_t){ .ok = error == 0, .lack = error == SHORT ? lack : 0 });
}

static bool
image_live(erx_file_core_t *c, uint64_t label)
{
	return (erx_file_live_image(c, label) != NULL);
}

/* One request of /tmp's tree under a fresh value of the core's counter: 0, its errno, or SHORT. */
static int
tree_step(erx_file_core_t *c, const erx_tmp_request_t *q, int64_t now, erx_tmp_reply_t *r, uint32_t *lack)
{
	if (erx_tmp_step(c->tmp, &c->reserve, q, c->counter++, now, r, lack) == ERX_TMP_SHORT)
		return (SHORT);
	return (r->error);
}

/*
 * Looks len bytes of names up from the tree's root, a name at a time,
 * following no link and marking nothing: 0 with the node in *ino, or an
 * errno, or SHORT should the tree ever want a page for one.
 */
static int
look_up(erx_file_core_t *c, const char *text, size_t len, int64_t now, uint64_t *ino, uint32_t *lack)
{
	erx_tmp_request_t q = { .op = ERX_TMP_LOOKUP };
	erx_tmp_reply_t r;
	size_t at = 0;
	int error;

	if (c->tmp == NULL)
		return (ENOENT);
	*ino = erx_tmp_tree_root(c->tmp);
	while (at < len) {
		const char *slash = memchr(text + at, '/', len - at);
		const size_t n = slash != NULL ? (size_t)(slash - (text + at)) : len - at;

		q.u.walk.dir = *ino;
		q.u.walk.name = (erx_tmp_bytes_t){ (const uint8_t *)text + at, n };
		if ((error = tree_step(c, &q, now, &r, lack)) != 0)
			return (error);
		*ino = r.ino;
		at += n + 1;
	}
	return (0);
}

/* The length of the parent's names of names, and its last name: names holds at least one. */
static size_t
split(erx_ns_names_t names, erx_tmp_bytes_t *last)
{
	size_t at = names.len;

	while (at > 0 && names.text[at - 1] != '/')
		at--;
	*last = (erx_tmp_bytes_t){ (const uint8_t *)names.text + at, names.len - at };
	return (at > 0 ? at - 1 : 0);
}

/* ------------------------------------------------------------------------
 * The image open table and the descriptions
 * --------------------------------------------------------------------- */

/* The session's own Erlang, whose image starts for ERX_FILE_OWNER_SESSION; every other image is a program's. */
static bool
erlang_image(const image_t *im)
{
	return (im->owner == ERX_FILE_OWNER_SESSION);
}

/*
 * The rows of the table, and the descriptions, that the programs together
 * hold at most: the table less the Erlang's reserve, which keeps the rows
 * of the standard descriptors rc redirects through the Erlang from any
 * program.  The Erlang holds the rest of the table without a limit of its
 * own.
 */
static uint32_t
programs_pool(const erx_file_core_t *c)
{
	return (c->opens - c->erlang_reserve);
}

/*
 * Whether one more open of label's image fits, 0, or what refuses it, in
 * FreeBSD's order (falloc_noinstall, then fdalloc): ENFILE when no row is
 * free or the programs together hold their pool, as past maxfiles, where
 * the Erlang is the holder that PRIV_MAXFILES lets past the users' share;
 * EMFILE when a program's image holds image_opens, as past getmaxfd.
 */
static int
open_room(erx_file_core_t *c, uint64_t label)
{
	const image_t *im = erx_file_live_image(c, label);

	if (im == NULL)
		return (EBADF);
	if ((c->open_fresh == c->opens && c->open_free_head == ROW_NONE) ||
	    (!erlang_image(im) && c->program_opens >= programs_pool(c)))
		return (ENFILE);
	if (!erlang_image(im) && im->opens >= c->image_opens)
		return (EMFILE);
	return (0);
}

/*
 * Whether a description row is free: a description in use has a share, or
 * waits on the hand-on queue with its owner open's close, so a free open
 * row does not promise a free description.
 */
static bool
description_row_free(const erx_file_core_t *c)
{
	return (c->description_fresh < c->opens || c->description_free != ROW_NONE);
}

/*
 * Whether one more description of label's image fits its pool: the
 * Erlang's always, a program's or an ended image's below the programs'.
 */
static bool
description_pooled(erx_file_core_t *c, uint64_t label)
{
	const image_t *im = erx_file_live_image(c, label);

	return ((im != NULL && erlang_image(im)) || c->program_descriptions < programs_pool(c));
}

/*
 * The open of label's table that number names, or NULL: another image's
 * number, a closed one's or one never given names nothing.
 */
static image_open_t *
open_of(erx_file_core_t *c, uint64_t label, uint64_t number)
{
	const uint32_t i = (uint32_t)number;
	image_open_t *o;

	if (i >= c->open_fresh)
		return (NULL);
	o = &c->image_open[i];
	return (o->label != 0 && o->label == label && o->generation == number >> 32 ? o : NULL);
}

static description_t *
description_of(erx_file_core_t *c, const image_open_t *o)
{
	return (&c->description[o->description]);
}

/* A new open of label naming description d, open_room having seen room for it: its number. */
static uint64_t
open_take(erx_file_core_t *c, uint64_t label, uint32_t d)
{
	image_t *im = erx_file_live_image(c, label);
	uint32_t i, generation;

	if (c->open_fresh < c->opens) {
		/* A row never written, free since the core began: its first open has generation 1. */
		i = c->open_fresh++;
		generation = 1;
	} else {
		i = c->open_free_head;
		generation = c->image_open[i].generation + 1;
		c->open_free_head = c->image_open[i].next;
		if (c->open_free_head == ROW_NONE)
			c->open_free_tail = ROW_NONE;
	}
	c->image_open[i] = (image_open_t){ .label = label, .generation = generation, .description = d,
	    .next = ROW_NONE };
	c->description[d].shares++;
	im->opens++;
	if (!erlang_image(im))
		c->program_opens++;
	return ((uint64_t)c->image_open[i].generation << 32 | i);
}

/* Frees open row i behind the longest free, or retires it at its last generation. */
static void
open_free(erx_file_core_t *c, uint32_t i)
{
	image_open_t *o = &c->image_open[i];
	image_t *im = erx_file_live_image(c, o->label);

	/* An image's opens end while it lives (erx_file_image_opens_end), so its counts meet each. */
	im->opens--;
	if (!erlang_image(im))
		c->program_opens--;
	o->label = 0;
	o->next = ROW_NONE;
	if (o->generation == GENERATION_LAST)
		return;
	if (c->open_free_tail == ROW_NONE)
		c->open_free_head = i;
	else
		c->image_open[c->open_free_tail].next = i;
	c->open_free_tail = i;
}

/* A new description with no share for a request of label's image, a description row being free. */
static uint32_t
description_take(erx_file_core_t *c, uint64_t label, description_kind_t kind, enum erx_tmp_access access,
    erx_file_entry_t entry)
{
	const image_t *im = erx_file_live_image(c, label);
	const bool program = im == NULL || !erlang_image(im);
	uint32_t d;

	if (c->description_free != ROW_NONE) {
		d = c->description_free;
		c->description_free = c->description[d].next;
	} else {
		d = c->description_fresh++;
	}
	c->description[d] = (description_t){ .kind = (uint8_t)kind, .access = (uint8_t)access,
	    .authority = (uint8_t)entry.rights, .program = program, .dev = entry.dev, .next = ROW_NONE };
	c->program_descriptions += program;
	return (d);
}

/*
 * A directory description's place is a chain of the core's place cells
 * (erx_file_core_impl.h): place_cells counts the cells a place of len
 * bytes takes, one at least, so the root's empty place is held too;
 * place_make writes place into a new chain, once the step has made sure
 * the reserve covers the pages the set cuts for them; place_gather copies
 * a description's place whole to out; place_drop gives a chain's cells
 * back to the set.
 */
static uint64_t
place_cells(size_t len)
{
	return (len == 0 ? 1 : (len + PLACE_CELL_TEXT - 1) / PLACE_CELL_TEXT);
}

/* The bytes of a place's text, left bytes of it still to go, that its next cell holds. */
static size_t
cell_part(size_t left)
{
	return (left < PLACE_CELL_TEXT ? left : PLACE_CELL_TEXT);
}

static place_cell_t *
place_make(erx_file_core_t *c, erx_ns_names_t place)
{
	place_cell_t *head = NULL, **tail = &head;

	for (size_t at = 0; at == 0 || at < place.len; at += PLACE_CELL_TEXT) {
		place_cell_t *cell = erx_cells_take(&c->places, &c->reserve);

		memcpy(cell->text, place.text + at, cell_part(place.len - at));
		cell->next = NULL;
		*tail = cell;
		tail = &cell->next;
	}
	return (head);
}

static size_t
place_gather(const description_t *d, char out[ERX_PATH_MAX])
{
	size_t at = 0;

	for (const place_cell_t *cell = d->place; cell != NULL; cell = cell->next, at += PLACE_CELL_TEXT)
		memcpy(out + at, cell->text, cell_part(d->place_len - at));
	return (d->place_len);
}

static void
place_drop(erx_file_core_t *c, place_cell_t *cell)
{
	while (cell != NULL) {
		place_cell_t *next = cell->next;

		erx_cells_free(&c->places, cell);
		cell = next;
	}
}

static void
description_free(erx_file_core_t *c, uint32_t dn)
{
	c->program_descriptions -= c->description[dn].program;
	place_drop(c, c->description[dn].place);
	c->description[dn] = (description_t){ .next = c->description_free };
	c->description_free = dn;
}

/*
 * An owner open's description with no share: its close is queued for its
 * owner, or, its owner having ended with the open, it is free at once.
 */
static void
owner_close(erx_file_core_t *c, uint32_t dn)
{
	if (erx_file_owner_live(c, c->description[dn].file.owner.owner))
		erx_file_handon(c, QUEUE_DESCRIPTION, dn);
	else
		description_free(c, dn);
}

/*
 * Ends open row i: a description no other open shares ends with it, a
 * /tmp node's handle clunked, or its owner open's close queued for its owner.
 */
static void
open_end(erx_file_core_t *c, uint32_t i, int64_t now)
{
	const uint32_t dn = c->image_open[i].description;
	description_t *d = &c->description[dn];
	erx_tmp_request_t q = { .op = ERX_TMP_CLUNK };
	erx_tmp_reply_t r;
	uint32_t lack;

	open_free(c, i);
	if (--d->shares > 0)
		return;
	if (d->kind == DESCRIPTION_OWNER) {
		owner_close(c, dn);
		return;
	}
	if (d->kind == DESCRIPTION_TMP) {
		q.u.clunk.handle = d->file.tmp.handle;
		/* A clunk takes no page, and the handle is this description's alone. */
		(void)tree_step(c, &q, now, &r, &lack);
	}
	description_free(c, dn);
}

bool
erx_file_desc_handed(erx_file_core_t *c, uint32_t index, erx_file_message_t *m)
{
	const description_t *d = &c->description[index];
	const bool live = erx_file_owner_live(c, d->file.owner.owner);

	/* Its tag names no entry: nothing waits for the close's answer, which the core drops. */
	if (live)
		m->carry = (erx_file_carry_t){ .owner = d->file.owner.owner, .tag = { .entry = QUEUE_NONE },
		    .op = ERX_FILE_OP_CLOSE, .end = ERX_FILE_END_DESCRIPTION, .nwords = 1, .word = { d->file.owner.number } };
	description_free(c, index);
	return (live);
}

void
erx_file_image_opens_end
(erx_file_core_t *c, uint64_t label)
{
	for (uint32_t i = 0; i < c->open_fresh; i++)
		if (c->image_open[i].label == label)
			open_end(c, i, 0);
}

/* ------------------------------------------------------------------------
 * The steps
 * --------------------------------------------------------------------- */

void
erx_file_core_release(erx_file_core_t *c, const erx_release_fs_t *fs, const uint8_t *base)
{
	c->release = fs;
	c->release_base = base;
}

/*
 * A release file's or directory's attributes in the tree's form, from the
 * table's one source of them (erx_release_fs_attr): file NULL for a
 * directory; no time, since an archive records none.
 */
static erx_tmp_attr_t
release_attr(const erx_release_fs_file_t *file, uint32_t inode)
{
	const erx_release_fs_attr_t r = erx_release_fs_attr(file, inode);

	return ((erx_tmp_attr_t){ .kind = file == NULL ? ERX_TMP_DIRECTORY : ERX_TMP_FILE, .mode = r.mode, .nlink = 1,
	    .size = (int64_t)r.size, .blocks = (r.size + 511) / 512, .ino = r.inode });
}

/*
 * The attributes of a description's file: a /tmp node's from the tree,
 * never from a value kept, and a release file's or directory's from the
 * table.  0, or SHORT should the tree want a page.
 */
static int
description_attr(erx_file_core_t *c, const description_t *d, int64_t now, erx_tmp_attr_t *attr, uint32_t *lack)
{
	erx_tmp_request_t q = { .op = ERX_TMP_GETATTR };
	erx_tmp_reply_t t;
	int error;

	if (d->kind == DESCRIPTION_RELEASE) {
		*attr = release_attr(d->file.release.directory ? NULL : &c->release->files[d->file.release.file],
		    d->file.release.inode);
		return (0);
	}
	q.u.node.ino = d->file.tmp.ino;
	if ((error = tree_step(c, &q, now, &t, lack)) == 0)
		*attr = t.attr;
	return (error);
}

erx_file_effects_t
erx_file_tmp_start(erx_file_core_t *c, uint64_t cap, int64_t now)
{
	uint32_t lack = 0;

	if (c->tmp != NULL)
		return (erx_file_leave(c, (done_t){ .ok = false }));
	if (!erx_file_reserve_covers(&c->reserve, 1, &lack))
		return (erx_file_leave(c, (done_t){ .ok = false, .lack = lack }));
	c->tmp = erx_tmp_tree_new(erx_file_reserve_take(&c->reserve), cap, c->counter++, now);
	return (erx_file_leave(c, (done_t){ .ok = true }));
}

static int
tmp_open(erx_file_core_t *c, uint64_t label, erx_ns_names_t names, enum erx_tmp_access access,
    unsigned int options, uint32_t mode, erx_file_entry_t entry, int64_t now, erx_file_tmp_answer_t *a, uint32_t *lack)
{
	const bool create = (options & ERX_FILE_O_CREAT) != 0;
	const unsigned int tree_options = options & ~(ERX_FILE_O_CREAT | ERX_TMP_O_EXCL);
	erx_tmp_request_t q;
	erx_tmp_reply_t r;
	uint64_t ino;
	int error;

	if (!image_live(c, label))
		return (EBADF);
	if ((options & ~(ERX_TMP_O_ALL | ERX_FILE_O_CREAT)) != 0)
		return (EINVAL);
	if (entry.rights != ERX_FILE_RW && ((access & ERX_TMP_WRITE) != 0 || (options & ERX_TMP_O_TRUNC) != 0))
		return (EROFS);
	if (!description_row_free(c) || !description_pooled(c, label))
		return (ENFILE);
	if ((error = open_room(c, label)) != 0)
		return (error);
	error = look_up(c, names.text, names.len, now, &ino, lack);
	if (error == 0 && create && (options & ERX_TMP_O_EXCL) != 0)
		return (EEXIST);
	if (error == 0) {
		q = (erx_tmp_request_t){ .op = ERX_TMP_OPEN,
		    .u.open = { .ino = ino, .access = access, .options = tree_options } };
	} else if (error == ENOENT && create && names.len > 0) {
		erx_tmp_bytes_t last;
		const size_t parent = split(names, &last);

		if (entry.rights != ERX_FILE_RW)
			return (EROFS);
		if ((error = look_up(c, names.text, parent, now, &ino, lack)) != 0)
			return (error);
		q = (erx_tmp_request_t){ .op = ERX_TMP_MAKE, .u.make = { .dir = ino, .name = last,
		    .what = ERX_TMP_MAKE_FILE, .mode = mode, .access = access, .options = tree_options } };
	} else {
		return (error);
	}
	/*
	 * The tree answers ELOOP at a link, its one ELOOP, since 9P's client follows
	 * one; an open answers EMLINK there, as vn_open_vnode does
	 * (design-file-requests.md, "The file record").
	 */
	if ((error = tree_step(c, &q, now, &r, lack)) != 0)
		return (error == ELOOP ? EMLINK : error);
	{
		const uint32_t d = description_take(c, label, DESCRIPTION_TMP, access, entry);

		c->description[d].file.tmp.handle = r.handle;
		c->description[d].file.tmp.ino = q.op == ERX_TMP_OPEN ? ino : r.ino;
		a->open = open_take(c, label, d);
	}
	return (0);
}

erx_file_effects_t
erx_file_tmp_open(erx_file_core_t *c, uint64_t label, erx_ns_names_t names, enum erx_tmp_access access,
    unsigned int options, uint32_t mode, erx_file_entry_t entry, int64_t now, erx_file_tmp_answer_t *a)
{
	uint32_t lack = 0;
	int error;

	memset(a, 0, sizeof(*a));
	/* Its own statement, so lack is read after tmp_open sets it. */
	error = tmp_open(c, label, names, access, options, mode, entry, now, a, &lack);
	return (erx_file_leave(c, answered(error, lack, a)));
}

/*
 * The description of the open number owner's answer made: its authority is
 * the entry's rights, narrowed, never a grant row of this core, which a
 * session's core has none of.  A description refused once its row is taken
 * (the image ended, a write through an entry that is not rw, the programs'
 * descriptions at their pool, no open row)
 * queues the open's close as a last share's does; an owner that ended has
 * ended its open with it.
 */
erx_file_effects_t
erx_file_desc_owner(erx_file_core_t *c, uint64_t label, uint32_t owner, uint64_t number, enum erx_tmp_access access,
    erx_file_entry_t entry, erx_file_tmp_answer_t *a)
{
	uint32_t d;
	bool pooled;
	int error = 0;

	memset(a, 0, sizeof(*a));
	if (!erx_file_owner_live(c, owner))
		return (erx_file_leave(c, answered(EIO, 0, a)));
	if (!description_row_free(c))
		return (erx_file_leave(c, answered(ENFILE, 0, a)));
	pooled = description_pooled(c, label);
	d = description_take(c, label, DESCRIPTION_OWNER, access, entry);
	c->description[d].file.owner.owner = owner;
	c->description[d].file.owner.number = number;
	if (!image_live(c, label))
		error = EBADF;
	else if (entry.rights != ERX_FILE_RW && (access & ERX_TMP_WRITE) != 0)
		error = EROFS;
	else if (!pooled)
		error = ENFILE;
	else
		error = open_room(c, label);
	if (error == 0)
		a->open = open_take(c, label, d);
	else
		owner_close(c, d);
	return (erx_file_leave(c, answered(error, 0, a)));
}

/*
 * A spawn, a fork or a passed descriptor: to_label's new open shares the
 * description, its offset and authority, and a->access is the description's,
 * which the new open has, never more.  The receiver is a program's image:
 * a share into the session's Erlang would take a row outside the programs'
 * pool and its cap, so it is refused with EINVAL; the Erlang opens its own.
 */
erx_file_effects_t
erx_file_open_share(erx_file_core_t *c, uint64_t label, uint64_t open, uint64_t to_label, erx_file_tmp_answer_t *a)
{
	const image_open_t *from = open_of(c, label, open);
	const image_t *to;
	int error = 0;

	memset(a, 0, sizeof(*a));
	if (from == NULL || (to = erx_file_live_image(c, to_label)) == NULL)
		error = EBADF;
	else if (erlang_image(to))
		error = EINVAL;
	else if ((error = open_room(c, to_label)) == 0) {
		a->access = (enum erx_tmp_access)description_of(c, from)->access;
		a->open = open_take(c, to_label, from->description);
	}
	return (erx_file_leave(c, answered(error, 0, a)));
}

erx_file_effects_t
erx_file_open_close(erx_file_core_t *c, uint64_t label, uint64_t open, int64_t now, erx_file_tmp_answer_t *a)
{
	const image_open_t *o = open_of(c, label, open);

	memset(a, 0, sizeof(*a));
	if (o != NULL)
		open_end(c, (uint32_t)(o - c->image_open), now);
	return (erx_file_leave(c, answered(o != NULL ? 0 : EBADF, 0, a)));
}

/*
 * Where a record on a description's file goes: 0 with the description, its
 * owner open carried in a when the file is an owner's, or the errno to
 * answer.  An owner open whose owner has ended is one the server ended: EIO.
 * The record goes to the owner the description names, never to the image's
 * own, so a description shared with a child outlives its parent's owner.
 */
static int
reach(erx_file_core_t *c, uint64_t label, uint64_t open, const description_t **d, erx_file_tmp_answer_t *a)
{
	const image_open_t *o = open_of(c, label, open);

	if (o == NULL)
		return (EBADF);
	*d = description_of(c, o);
	if ((*d)->kind == DESCRIPTION_OWNER) {
		if (!erx_file_owner_live(c, (*d)->file.owner.owner))
			return (EIO);
		a->carry = true;
		a->owner = (*d)->file.owner.owner;
		a->owner_open = (*d)->file.owner.number;
	}
	return (0);
}

/* fstat: a /tmp node or a release file is answered here (description_attr); an owner's open is carried. */
erx_file_effects_t
erx_file_open_getattr(erx_file_core_t *c, uint64_t label, uint64_t open, int64_t now, erx_file_tmp_answer_t *a)
{
	const description_t *d;
	uint32_t lack = 0;
	int error;

	memset(a, 0, sizeof(*a));
	if ((error = reach(c, label, open, &d, a)) == 0 && d->kind != DESCRIPTION_OWNER)
		error = description_attr(c, d, now, &a->attr, &lack);
	return (erx_file_leave(c, answered(error, lack, a)));
}

/*
 * Whether description d may be changed by an fchmod, an ftruncate or a
 * change of times: rw in its authority, whatever its access mode, else EROFS.
 */
static int
setattr_authority(const description_t *d)
{
	return (d->authority == ERX_FILE_RW ? 0 : EROFS);
}

/*
 * An fchmod, an ftruncate or a change of times through /tmp description d,
 * the tree's changes, once setattr_authority allows it: the tree's answer
 * through d's handle, 0, an errno or SHORT.
 */
static int
description_setattr(erx_file_core_t *c, const description_t *d, const erx_tmp_changes_t *changes, int64_t now,
    uint32_t *lack)
{
	erx_tmp_request_t q = { .op = ERX_TMP_SETATTR };
	erx_tmp_reply_t r;
	int error;

	if ((error = setattr_authority(d)) != 0)
		return (error);
	q.u.setattr.via_handle = true;
	q.u.setattr.handle = d->file.tmp.handle;
	q.u.setattr.changes = *changes;
	return (tree_step(c, &q, now, &r, lack));
}

/*
 * fchmod, ftruncate and a change of times through a description: a /tmp
 * one's in the tree (description_setattr), an owner's carried to its owner
 * once setattr_authority allows it; a refused one is not carried.
 */
erx_file_effects_t
erx_file_open_setattr(erx_file_core_t *c, uint64_t label, uint64_t open, const erx_tmp_changes_t *changes,
    int64_t now, erx_file_tmp_answer_t *a)
{
	const description_t *d;
	uint32_t lack = 0;
	int error;

	memset(a, 0, sizeof(*a));
	if ((error = reach(c, label, open, &d, a)) == 0) {
		error = d->kind == DESCRIPTION_TMP ? description_setattr(c, d, changes, now, &lack) :
		    setattr_authority(d);
		if (error != 0)
			a->carry = false;
	}
	return (erx_file_leave(c, answered(error, lack, a)));
}

/* stat by names, of the node they lead to, its last link not followed. */
erx_file_effects_t
erx_file_tmp_getattr(erx_file_core_t *c, uint64_t label, erx_ns_names_t names, int64_t now, erx_file_tmp_answer_t *a)
{
	erx_tmp_request_t q = { .op = ERX_TMP_GETATTR };
	erx_tmp_reply_t r;
	uint32_t lack = 0;
	int error;

	memset(a, 0, sizeof(*a));
	if (!image_live(c, label))
		error = EBADF;
	else if ((error = look_up(c, names.text, names.len, now, &q.u.node.ino, &lack)) == 0 &&
	    (error = tree_step(c, &q, now, &r, &lack)) == 0)
		a->attr = r.attr;
	return (erx_file_leave(c, answered(error, lack, a)));
}

/*
 * The calls by names on /tmp's tree, each the one implementation of its
 * operation for the session's Erlang, whose names prim_file resolved, and for
 * a program's record, whose path the step resolved (A program's calls by
 * name, below): rights are the entry's the names were reached through, and
 * every call that writes needs ERX_FILE_RW, EROFS otherwise.  Each answers 0
 * with the tree's reply in *r, an errno, or SHORT.
 */

/* The node of a call's parent: the directory before names' last name, looked up, and that name in *last. */
static int
parent_of(erx_file_core_t *c, erx_ns_names_t names, int64_t now, uint64_t *dir, erx_tmp_bytes_t *last, uint32_t *lack)
{
	return (look_up(c, names.text, split(names, last), now, dir, lack));
}

/* unlink or rmdir by names, by kind. */
static int
names_unlink(erx_file_core_t *c, erx_ns_names_t names, enum erx_tmp_unlink kind, erx_file_rights_t rights,
    int64_t now, erx_tmp_reply_t *r, uint32_t *lack)
{
	erx_tmp_request_t q = { .op = ERX_TMP_UNLINK };
	int error;

	if (rights != ERX_FILE_RW)
		return (EROFS);
	if (names.len == 0 || kind == ERX_TMP_UNLINK_NODE)
		return (EINVAL);
	q.u.unlink.kind = kind;
	if ((error = parent_of(c, names, now, &q.u.unlink.dir, &q.u.unlink.name, lack)) != 0)
		return (error);
	return (tree_step(c, &q, now, r, lack));
}

/* mkdir by names: the directory's parent looked up, its last name made. */
static int
names_mkdir(erx_file_core_t *c, erx_ns_names_t names, uint32_t mode, erx_file_rights_t rights, int64_t now,
    erx_tmp_reply_t *r, uint32_t *lack)
{
	erx_tmp_request_t q = { .op = ERX_TMP_MAKE };
	int error;

	if (rights != ERX_FILE_RW)
		return (EROFS);
	if (names.len == 0)
		return (EEXIST);
	q.u.make.what = ERX_TMP_MAKE_DIRECTORY;
	q.u.make.mode = mode;
	if ((error = parent_of(c, names, now, &q.u.make.dir, &q.u.make.name, lack)) != 0)
		return (error);
	return (tree_step(c, &q, now, r, lack));
}

/*
 * rename within the tree of the name from_name of the directory from_dir to
 * the names to, whose parent is looked up: the tree moves the one name to
 * the other.
 */
static int
names_rename(erx_file_core_t *c, uint64_t from_dir, erx_tmp_bytes_t from_name, erx_ns_names_t to,
    erx_file_rights_t rights, int64_t now, erx_tmp_reply_t *r, uint32_t *lack)
{
	erx_tmp_request_t q = { .op = ERX_TMP_RENAME };
	int error;

	if (rights != ERX_FILE_RW)
		return (EROFS);
	if (to.len == 0)
		return (EBUSY);
	q.u.rename.dir = from_dir;
	q.u.rename.name = from_name;
	if ((error = parent_of(c, to, now, &q.u.rename.new_dir, &q.u.rename.new_name, lack)) != 0)
		return (error);
	return (tree_step(c, &q, now, r, lack));
}

/* readlink by names, the link they lead to not followed: its text, the tree's own bytes, in r->text. */
static int
names_readlink(erx_file_core_t *c, erx_ns_names_t names, int64_t now, erx_tmp_reply_t *r, uint32_t *lack)
{
	erx_tmp_request_t q = { .op = ERX_TMP_READLINK };
	int error;

	if ((error = look_up(c, names.text, names.len, now, &q.u.node.ino, lack)) != 0 ||
	    (error = tree_step(c, &q, now, r, lack)) != 0)
		return (error);
	return (r->text.len > ERX_PATH_MAX ? ENAMETOOLONG : 0);
}

/*
 * chmod, truncate or a change of times by names, the node they lead to not
 * followed, with no open: the owner changes a mode whatever bits it has, as
 * chmod(2) lets the owner, and the tree holds a size to the owner's write bit.
 */
static int
names_setattr(erx_file_core_t *c, erx_ns_names_t names, const erx_tmp_changes_t *changes, erx_file_rights_t rights,
    int64_t now, erx_tmp_reply_t *r, uint32_t *lack)
{
	erx_tmp_request_t q = { .op = ERX_TMP_SETATTR };
	int error;

	if (rights != ERX_FILE_RW)
		return (EROFS);
	q.u.setattr.changes = *changes;
	if ((error = look_up(c, names.text, names.len, now, &q.u.setattr.ino, lack)) != 0)
		return (error);
	return (tree_step(c, &q, now, r, lack));
}

/*
 * The mode of a symbolic link: ACCESSPERMS less the session's umask, 022, as
 * kern_symlinkat makes one and as erx_core_file makes a directory.
 */
#define	SYMLINK_MODE	0755u

/* symlink by names: the link's parent looked up, its last name made a link holding text, which the tree checks. */
static int
names_symlink(erx_file_core_t *c, erx_ns_names_t names, erx_tmp_bytes_t text, erx_file_rights_t rights, int64_t now,
    erx_tmp_reply_t *r, uint32_t *lack)
{
	erx_tmp_request_t q = { .op = ERX_TMP_MAKE };
	int error;

	if (rights != ERX_FILE_RW)
		return (EROFS);
	if (names.len == 0)
		return (EEXIST);
	q.u.make.what = ERX_TMP_MAKE_SYMLINK;
	q.u.make.mode = SYMLINK_MODE;
	q.u.make.text = text;
	if ((error = parent_of(c, names, now, &q.u.make.dir, &q.u.make.name, lack)) != 0)
		return (error);
	return (tree_step(c, &q, now, r, lack));
}

/* link of the node target, already looked up, named again at the names to; the tree refuses a directory with EPERM. */
static int
names_link(erx_file_core_t *c, uint64_t target, erx_ns_names_t to, erx_file_rights_t rights, int64_t now,
    erx_tmp_reply_t *r, uint32_t *lack)
{
	erx_tmp_request_t q = { .op = ERX_TMP_MAKE };
	int error;

	if (rights != ERX_FILE_RW)
		return (EROFS);
	if (to.len == 0)
		return (EEXIST);
	q.u.make.what = ERX_TMP_MAKE_LINK;
	q.u.make.target = target;
	if ((error = parent_of(c, to, now, &q.u.make.dir, &q.u.make.name, lack)) != 0)
		return (error);
	return (tree_step(c, &q, now, r, lack));
}

erx_file_effects_t
erx_file_tmp_unlink(erx_file_core_t *c, uint64_t label, erx_ns_names_t names, enum erx_tmp_unlink kind,
    erx_file_rights_t rights, int64_t now, erx_file_tmp_answer_t *a)
{
	erx_tmp_reply_t r;
	uint32_t lack = 0;
	const int error = image_live(c, label) ? names_unlink(c, names, kind, rights, now, &r, &lack) : EBADF;

	memset(a, 0, sizeof(*a));
	return (erx_file_leave(c, answered(error, lack, a)));
}

erx_file_effects_t
erx_file_tmp_mkdir(erx_file_core_t *c, uint64_t label, erx_ns_names_t names, uint32_t mode, erx_file_rights_t rights,
    int64_t now, erx_file_tmp_answer_t *a)
{
	erx_tmp_reply_t r;
	uint32_t lack = 0;
	const int error = image_live(c, label) ? names_mkdir(c, names, mode, rights, now, &r, &lack) : EBADF;

	memset(a, 0, sizeof(*a));
	return (erx_file_leave(c, answered(error, lack, a)));
}

/* rename by names, within the tree: the source's parent looked up, then names_rename's. */
erx_file_effects_t
erx_file_tmp_rename(erx_file_core_t *c, uint64_t label, erx_ns_names_t from, erx_ns_names_t to,
    erx_file_rights_t rights, int64_t now, erx_file_tmp_answer_t *a)
{
	erx_tmp_bytes_t name;
	erx_tmp_reply_t r;
	uint64_t dir;
	uint32_t lack = 0;
	int error;

	memset(a, 0, sizeof(*a));
	if (!image_live(c, label))
		error = EBADF;
	else if (rights != ERX_FILE_RW)
		error = EROFS;
	else if (from.len == 0)
		error = EBUSY;
	else if ((error = parent_of(c, from, now, &dir, &name, &lack)) == 0)
		error = names_rename(c, dir, name, to, rights, now, &r, &lack);
	return (erx_file_leave(c, answered(error, lack, a)));
}

/* readlink by names: names_readlink's text copied into out, ERX_PATH_MAX bytes. */
erx_file_effects_t
erx_file_tmp_readlink(erx_file_core_t *c, uint64_t label, erx_ns_names_t names, char *out, int64_t now,
    erx_file_tmp_answer_t *a)
{
	erx_tmp_reply_t r;
	uint32_t lack = 0;
	const int error = image_live(c, label) ? names_readlink(c, names, now, &r, &lack) : EBADF;

	memset(a, 0, sizeof(*a));
	if (error == 0) {
		memcpy(out, r.text.p, r.text.len);
		a->count = r.text.len;
	}
	return (erx_file_leave(c, answered(error, lack, a)));
}

erx_file_effects_t
erx_file_tmp_setattr(erx_file_core_t *c, uint64_t label, erx_ns_names_t names, const erx_tmp_changes_t *changes,
    erx_file_rights_t rights, int64_t now, erx_file_tmp_answer_t *a)
{
	erx_tmp_reply_t r;
	uint32_t lack = 0;
	const int error = image_live(c, label) ? names_setattr(c, names, changes, rights, now, &r, &lack) : EBADF;

	memset(a, 0, sizeof(*a));
	return (erx_file_leave(c, answered(error, lack, a)));
}

erx_file_effects_t
erx_file_tmp_symlink(erx_file_core_t *c, uint64_t label, erx_ns_names_t names, erx_tmp_bytes_t text,
    erx_file_rights_t rights, int64_t now, erx_file_tmp_answer_t *a)
{
	erx_tmp_reply_t r;
	uint32_t lack = 0;
	const int error = image_live(c, label) ? names_symlink(c, names, text, rights, now, &r, &lack) : EBADF;

	memset(a, 0, sizeof(*a));
	return (erx_file_leave(c, answered(error, lack, a)));
}

/* link by names: from looked up first, as kern_linkat does, then names_link's. */
erx_file_effects_t
erx_file_tmp_link(erx_file_core_t *c, uint64_t label, erx_ns_names_t from, erx_ns_names_t to,
    erx_file_rights_t rights, int64_t now, erx_file_tmp_answer_t *a)
{
	erx_tmp_reply_t r;
	uint64_t target;
	uint32_t lack = 0;
	int error;

	memset(a, 0, sizeof(*a));
	if (!image_live(c, label))
		error = EBADF;
	else if (rights != ERX_FILE_RW)
		error = EROFS;
	else if ((error = look_up(c, from.text, from.len, now, &target, &lack)) == 0)
		error = names_link(c, target, to, rights, now, &r, &lack);
	return (erx_file_leave(c, answered(error, lack, a)));
}

/* statfs of /tmp's tree: its cap and what it holds. */
erx_file_effects_t
erx_file_tmp_statfs(erx_file_core_t *c, uint64_t label, erx_tmp_statfs_t *out, int64_t now, erx_file_tmp_answer_t *a)
{
	const erx_tmp_request_t q = { .op = ERX_TMP_STATFS };
	erx_tmp_reply_t r;
	uint32_t lack = 0;
	int error;

	memset(a, 0, sizeof(*a));
	if (!image_live(c, label))
		error = EBADF;
	else if (c->tmp == NULL)
		error = ENOENT;
	else if ((error = tree_step(c, &q, now, &r, &lack)) == 0)
		*out = r.statfs;
	return (erx_file_leave(c, answered(error, lack, a)));
}

/*
 * The /tmp description open names, for a step on its handle: 0, or EBADF
 * for a number that names none or names an owner's open, which only the
 * gate's records reach.
 */
static int
reach_tmp(erx_file_core_t *c, uint64_t label, uint64_t open, const description_t **d, erx_file_tmp_answer_t *a)
{
	if (reach(c, label, open, d, a) != 0 || (*d)->kind != DESCRIPTION_TMP) {
		a->carry = false;
		return (EBADF);
	}
	return (0);
}

/* A read of an open at offset: the tree checks the open's access, and its bytes land in out. */
erx_file_effects_t
erx_file_open_read(erx_file_core_t *c, uint64_t label, uint64_t open, int64_t offset, void *out, uint64_t count,
    int64_t now, erx_file_tmp_answer_t *a)
{
	erx_tmp_request_t q = { .op = ERX_TMP_READ_OP };
	const description_t *d;
	erx_tmp_reply_t r;
	uint32_t lack = 0;
	int error;

	memset(a, 0, sizeof(*a));
	if ((error = reach_tmp(c, label, open, &d, a)) == 0) {
		q.u.read.handle = d->file.tmp.handle;
		q.u.read.offset = offset;
		q.u.read.count = count > ERX_TMP_READ_MAX ? ERX_TMP_READ_MAX : (int64_t)count;
		q.u.read.out = out;
		if ((error = tree_step(c, &q, now, &r, &lack)) == 0)
			a->count = r.count;
	}
	return (erx_file_leave(c, answered(error, lack, a)));
}

/* A write of count bytes of data to an open at offset; the tree checks the open's access. */
erx_file_effects_t
erx_file_open_write(erx_file_core_t *c, uint64_t label, uint64_t open, int64_t offset, const void *data,
    uint64_t count, int64_t now, erx_file_tmp_answer_t *a)
{
	erx_tmp_request_t q = { .op = ERX_TMP_WRITE_OP };
	const description_t *d;
	erx_tmp_reply_t r;
	uint32_t lack = 0;
	int error;

	memset(a, 0, sizeof(*a));
	if ((error = reach_tmp(c, label, open, &d, a)) == 0 && count > ERX_TMP_WRITE_MAX) {
		error = EINVAL;
	} else if (error == 0) {
		q.u.write.handle = d->file.tmp.handle;
		q.u.write.offset = offset;
		q.u.write.data = (erx_tmp_bytes_t){ data, (size_t)count };
		if ((error = tree_step(c, &q, now, &r, &lack)) == 0) {
			a->count = r.count;
			a->at = r.at;
		}
	}
	return (erx_file_leave(c, answered(error, lack, a)));
}

/* The most rows one readdir step lists: the tree's own rows are on the step's stack. */
#define	DIRENTS_MAX	64u

/* A readdir of a directory's open after the cookie offset: at most count rows, DIRENTS_MAX, their names copied. */
erx_file_effects_t
erx_file_open_readdir(erx_file_core_t *c, uint64_t label, uint64_t open, int64_t offset, erx_file_dirent_t *out,
    uint64_t count, int64_t now, erx_file_tmp_answer_t *a)
{
	erx_tmp_request_t q = { .op = ERX_TMP_READDIR };
	erx_tmp_dirent_t rows[DIRENTS_MAX];
	const description_t *d;
	erx_tmp_reply_t r;
	uint32_t lack = 0;
	int error;

	memset(a, 0, sizeof(*a));
	if ((error = reach_tmp(c, label, open, &d, a)) == 0) {
		q.u.readdir.handle = d->file.tmp.handle;
		q.u.readdir.offset = offset;
		q.u.readdir.max = count > DIRENTS_MAX ? DIRENTS_MAX : (int64_t)count;
		q.u.readdir.out = rows;
		if ((error = tree_step(c, &q, now, &r, &lack)) == 0) {
			for (uint64_t i = 0; i < r.count; i++) {
				/* Its padding too, so no byte of the step's stack leaves with a row. */
				memset(&out[i], 0, sizeof(out[i]));
				out[i] = (erx_file_dirent_t){ .ino = rows[i].qid.ino, .seq = rows[i].seq,
				    .kind = (uint8_t)rows[i].qid.kind, .len = (uint8_t)rows[i].name.len };
				memcpy(out[i].name, rows[i].name.p, rows[i].name.len);
			}
			a->count = r.count;
		}
	}
	return (erx_file_leave(c, answered(error, lack, a)));
}

/* ------------------------------------------------------------------------
 * The gate's answers on /tmp's descriptions
 * --------------------------------------------------------------------- */

#define	NSEC	INT64_C(1000000000)

/* A time in nanoseconds as seconds, floored, and the nanoseconds past them. */
static void
time_of(int64_t ns, uint64_t *sec, uint32_t *nsec)
{
	int64_t s = ns / NSEC, n = ns % NSEC;

	if (n < 0) {
		s--;
		n += NSEC;
	}
	*sec = (uint64_t)s;
	*nsec = (uint32_t)n;
}

/*
 * The getattr reply of a node of /tmp's tree, from the tree's attributes in
 * the step: every node's user and group are the tree's one owner, whatever
 * image asks, and dev is the description's, from its entry.  Every
 * byte of the head is written, its padding zero, so no byte of the core
 * reaches the program.
 */
/* A qid's type by the kind of a node of /tmp's tree. */
static const uint8_t qid_type[] = { [ERX_TMP_FILE] = 0, [ERX_TMP_DIRECTORY] = ERX_P9_QTDIR,
    [ERX_TMP_SYMLINK] = ERX_P9_QTSYMLINK };

static void
attr_reply(const erx_tmp_attr_t *t, uint64_t dev, void *head)
{
	static const uint32_t type[] = { [ERX_TMP_FILE] = S_IFREG, [ERX_TMP_DIRECTORY] = S_IFDIR,
	    [ERX_TMP_SYMLINK] = S_IFLNK };
	erx_file_getattr_reply_t r;

	memset(&r, 0, sizeof(r));
	r.dev = dev;
	r.attr.valid = ERX_P9_GETATTR_MASK_MODE | ERX_P9_GETATTR_MASK_NLINK | ERX_P9_GETATTR_MASK_UID |
	    ERX_P9_GETATTR_MASK_GID | ERX_P9_GETATTR_MASK_INO | ERX_P9_GETATTR_MASK_SIZE | ERX_P9_GETATTR_MASK_BLOCKS |
	    ERX_P9_GETATTR_MASK_ATIME | ERX_P9_GETATTR_MASK_MTIME | ERX_P9_GETATTR_MASK_CTIME |
	    ERX_P9_GETATTR_MASK_DATA_VERSION;
	r.attr.mode = type[t->kind] | (t->mode & 07777);
	r.attr.uid = ERX_TMP_OWNER;
	r.attr.gid = ERX_TMP_OWNER;
	r.attr.nlink = t->nlink;
	r.attr.qid.e0 = qid_type[t->kind];
	r.attr.qid.e1 = (uint32_t)t->data_version;
	r.attr.qid.e2 = t->ino;
	r.attr.size = (uint64_t)t->size;
	r.attr.blksize = ERX_PROG_DATA_SLOT_BYTES;
	r.attr.blocks = t->blocks;
	time_of(t->atime, &r.attr.atime.e0, &r.attr.atime.e1);
	time_of(t->mtime, &r.attr.mtime.e0, &r.attr.mtime.e1);
	time_of(t->ctime, &r.attr.ctime.e0, &r.attr.ctime.e1);
	r.attr.data_version = t->data_version;
	memcpy(head, &r, sizeof(r));
}

_Static_assert(sizeof(erx_file_getattr_reply_t) <= sizeof(((erx_file_answer_t *)0)->head),
    "a getattr reply fits the gate's answer");

/* ------------------------------------------------------------------------
 * A program's path, resolved over its image's table
 * --------------------------------------------------------------------- */

/*
 * What a resolution answers beside 0 and an errno: the path leaves the
 * core's trees, and the handler resolves the whole call again
 * (docs/design-file-requests.md, "The handler's places").
 */
#define	RESEND	(-2)
_Static_assert(RESEND != SHORT, "resend is no short step");

/*
 * What an open answers beside them when it meets a release file whose
 * check has not passed: the step is short, c->check names the file, and
 * nothing has changed (erx_file_core_release).
 */
#define	UNCHECKED	(-3)
_Static_assert(UNCHECKED != SHORT && UNCHECKED != RESEND, "unchecked is a short step of its own");

/* The most names a walk of an entry's root and a place's names passes. */
#define	WALK_NAMES_MAX	(2u * ERX_NS_NAMES_MAX)

/* Joins an entry's root and names below it, each plain names, in c->names: the names on the tree, or none when they do not fit. */
static bool
joined(erx_file_core_t *c, erx_ns_names_t root, erx_ns_names_t names, erx_ns_names_t *out)
{
	const size_t sep = root.len > 0 && names.len > 0 ? 1 : 0;

	if (root.len + sep + names.len > sizeof(c->names))
		return (false);
	memcpy(c->names, root.text, root.len);
	memcpy(c->names + root.len, "/", sep);
	memcpy(c->names + root.len + sep, names.text, names.len);
	*out = (erx_ns_names_t){ c->names, root.len + sep + names.len };
	return (true);
}

/*
 * Walks names from /tmp's root as the resolver asks a walk: the kind of
 * each name until the first that is no directory, and in reply->end the
 * errno the walk stopped with.  0, or SHORT should the tree want a page.
 */
static int
tmp_walk(erx_file_core_t *c, erx_ns_names_t names, uint8_t kinds[WALK_NAMES_MAX], erx_resolve_reply_t *reply,
    uint32_t *lack)
{
	erx_tmp_request_t q = { .op = ERX_TMP_LOOKUP };
	erx_tmp_reply_t r;
	size_t at = 0;
	int error;

	*reply = (erx_resolve_reply_t){ .kinds = kinds };
	q.u.walk.dir = erx_tmp_tree_root(c->tmp);
	while (at < names.len && reply->count < WALK_NAMES_MAX) {
		const char *slash = memchr(names.text + at, '/', names.len - at);
		const size_t n = slash != NULL ? (size_t)(slash - (names.text + at)) : names.len - at;

		q.u.walk.name = (erx_tmp_bytes_t){ (const uint8_t *)names.text + at, n };
		if ((error = tree_step(c, &q, 0, &r, lack)) != 0) {
			if (error == SHORT)
				return (SHORT);
			reply->end = error;
			return (0);
		}
		kinds[reply->count++] = r.qid.kind == ERX_TMP_DIRECTORY ? ERX_RESOLVE_DIRECTORY :
		    r.qid.kind == ERX_TMP_SYMLINK ? ERX_RESOLVE_LINK : ERX_RESOLVE_OTHER;
		if (r.qid.kind != ERX_TMP_DIRECTORY)
			return (0);
		q.u.walk.dir = r.ino;
		at += n + 1;
	}
	return (0);
}

/*
 * Walks names on the release from its top, each name's path looked up in
 * the table: as walk answers, with no link, since the release has none.
 */
static void
release_walk(const erx_release_fs_t *fs, erx_ns_names_t names, uint8_t kinds[WALK_NAMES_MAX],
    erx_resolve_reply_t *reply)
{
	size_t at = 0;
	uint32_t file;

	*reply = (erx_resolve_reply_t){ .kinds = kinds };
	while (at < names.len && reply->count < WALK_NAMES_MAX) {
		const char *slash = memchr(names.text + at, '/', names.len - at);
		const size_t end = slash != NULL ? (size_t)(slash - names.text) : names.len;
		const erx_release_fs_kind_t kind = erx_release_fs_lookup(fs, (const uint8_t *)names.text, end, &file);

		if (kind == ERX_RELEASE_FS_MISSING || kind == ERX_RELEASE_FS_NOT_DIRECTORY) {
			reply->end = kind == ERX_RELEASE_FS_MISSING ? ENOENT : ENOTDIR;
			return;
		}
		kinds[reply->count++] = kind == ERX_RELEASE_FS_DIRECTORY ? ERX_RESOLVE_DIRECTORY : ERX_RESOLVE_OTHER;
		if (kind != ERX_RELEASE_FS_DIRECTORY)
			return;
		at = end + 1;
	}
}

/*
 * Walks names from the root of the tree of kind, /tmp's or the release's,
 * as the resolver asks a walk: the kind of each name until the first that
 * is no directory, and in reply->end the errno the walk stopped with.  0,
 * or SHORT should /tmp's tree want a page.
 */
static int
walk(erx_file_core_t *c, erx_file_provider_kind_t tree, erx_ns_names_t names, uint8_t kinds[WALK_NAMES_MAX],
    erx_resolve_reply_t *reply, uint32_t *lack)
{
	if (tree == ERX_FILE_PROVIDER_RELEASE) {
		release_walk(c->release, names, kinds, reply);
		return (0);
	}
	return (tmp_walk(c, names, kinds, reply, lack));
}

/* Reads the link at names on the tree for the resolution: its text, or the errno of the look-up, handed on. */
static int
read_link(erx_file_core_t *c, erx_ns_names_t names, erx_resolve_action_t *action, uint32_t *lack)
{
	erx_tmp_request_t q = { .op = ERX_TMP_READLINK };
	erx_tmp_reply_t r;
	int error;

	if ((error = look_up(c, names.text, names.len, 0, &q.u.node.ino, lack)) == 0)
		error = tree_step(c, &q, 0, &r, lack);
	if (error == SHORT)
		return (SHORT);
	erx_resolve_read(&c->resolve, error, error == 0 ? (const char *)r.text.p : NULL, error == 0 ? r.text.len : 0,
	    action);
	return (error);
}

/* The count of plain names in names. */
static size_t
names_count(erx_ns_names_t names)
{
	size_t n = names.len > 0 ? 1 : 0;

	for (size_t i = 0; i < names.len; i++)
		n += names.text[i] == '/';
	return (n);
}

/*
 * A parent's action on the tree of kind tree, dir its names on it in c->names and last the
 * operation's name: walks dir and then last.  0 with *target the names of
 * last on the tree and reply->kinds NULL when the operation is performed
 * there: every name of dir a directory, and last missing, no link, or a link
 * the operation does not follow.  0 with *reply to hand back to the
 * resolver when dir stops short, or last is a link it follows, reported as
 * one more kind.  ENAMETOOLONG, or SHORT.
 */
static int
parent(erx_file_core_t *c, erx_file_provider_kind_t tree, erx_ns_names_t dir, erx_ns_names_t last, bool follow,
    uint8_t kinds[WALK_NAMES_MAX], erx_resolve_reply_t *reply, erx_ns_names_t *target, uint32_t *lack)
{
	const size_t n = names_count(dir);
	const size_t sep = dir.len > 0 ? 1 : 0;

	if (dir.len + sep + last.len > sizeof(c->names))
		return (ENAMETOOLONG);
	/* dir already lies at the start of c->names (joined). */
	memcpy(c->names + dir.len, "/", sep);
	memcpy(c->names + dir.len + sep, last.text, last.len);
	*target = (erx_ns_names_t){ c->names, dir.len + sep + last.len };
	if (walk(c, tree, *target, kinds, reply, lack) == SHORT)
		return (SHORT);
	if (reply->count < n || (n > 0 && kinds[n - 1] != ERX_RESOLVE_DIRECTORY))
		return (0);
	if (reply->count > n && kinds[n] == ERX_RESOLVE_LINK && follow) {
		*reply = (erx_resolve_reply_t){ .kinds = kinds, .count = n + 1 };
		return (0);
	}
	reply->kinds = NULL;
	return (0);
}

/*
 * Resolves len bytes of path from base, the image's working directory or
 * the place a directory's description holds, over the image's own table,
 * for op under the resolver's flags (ERX_RESOLVE_FOLLOW,
 * ERX_RESOLVE_WILLBEDIR), performing
 * each walk and link read on the tree of the entry it passes, /tmp's or the
 * release's: 0 with the target's names on that
 * tree in *target and its entry in *entry; an errno the core answers; SHORT;
 * or RESEND.  The image's table is its whole table, so a name no entry
 * places is placed by none and answers ENOENT, and an entry whose
 * provider has ended answers EIO (docs/design-file-requests.md, "One
 * resolver").  An action on an entry of any other kind, bin,
 * grant, row or handler, is RESEND, the handler's, as are the empty root
 * and a path above the root, until the core serves them.  A create's or a delete's EROFS comes from the
 * empty root and is RESEND too.
 */
static int
resolve(erx_file_core_t *c, const image_t *im, erx_ns_names_t base, const char *path, size_t len, enum erx_resolve_op op,
    unsigned int flags, erx_ns_names_t *target, size_t *entry, uint32_t *lack)
{
	const erx_file_ns_t *ns = im->ns;
	uint8_t kinds[WALK_NAMES_MAX];
	erx_resolve_action_t action;
	erx_resolve_reply_t reply;
	erx_file_provider_kind_t tree;
	erx_ns_names_t names;

	erx_resolve_start(&c->resolve, &ns->table, base, path, len, op, flags, &action);
	for (;;) {
		switch (action.step) {
		case ERX_RESOLVE_ERROR:
			/* The resolver's one EROFS is a create's or a delete's in the empty root, which the handler answers. */
			return (action.error == EROFS ? RESEND : action.error);
		case ERX_RESOLVE_WALK:
		case ERX_RESOLVE_READ_LINK:
		case ERX_RESOLVE_TARGET:
		case ERX_RESOLVE_PARENT:
			break;
		case ERX_RESOLVE_TOP:
		case ERX_RESOLVE_EMPTY_ROOT:
			return (RESEND);
		case ERX_RESOLVE_NOWHERE:
			return (ENOENT);
		}
		tree = ns->providers[action.entry].kind;
		if (tree == ERX_FILE_PROVIDER_ENDED)
			return (EIO);
		if (!(tree == ERX_FILE_PROVIDER_TMP && c->tmp != NULL) &&
		    !(tree == ERX_FILE_PROVIDER_RELEASE && c->release != NULL))
			return (RESEND);
		if (!joined(c, action.root, action.names, &names))
			return (ENAMETOOLONG);
		/* Only /tmp's walk reports a link, so only its links are read. */
		if (action.step == ERX_RESOLVE_READ_LINK) {
			if (read_link(c, names, &action, lack) == SHORT)
				return (SHORT);
			continue;
		}
		if (action.step == ERX_RESOLVE_PARENT) {
			const int done = parent(c, tree, names, action.last, (flags & ERX_RESOLVE_FOLLOW) != 0, kinds, &reply,
			    target, lack);

			if (done != 0)
				return (done);
			if (reply.kinds == NULL) {
				*entry = action.entry;
				return (0);
			}
			erx_resolve_walked(&c->resolve, &reply, &action);
			continue;
		}
		if (walk(c, tree, names, kinds, &reply, lack) == SHORT)
			return (SHORT);
		/* A target the walk reached, as the resolver judges it, is the place. */
		if (action.step == ERX_RESOLVE_TARGET && erx_resolve_reached(&c->resolve, &reply)) {
			*target = names;
			*entry = action.entry;
			return (0);
		}
		erx_resolve_walked(&c->resolve, &reply, &action);
	}
}

/*
 * The bytes of span i of r's tail, a path or a link's text, copied by the
 * decoder: false for a span the record has not or did not copy.
 */
static bool
span_text(const erx_file_record_t *r, size_t i, erx_ns_names_t *text)
{
	if (i >= r->tail.nspans || r->tail.copy == NULL || r->tail.span[i].copy == ERX_FILE_NOT_COPIED)
		return (false);
	*text = (erx_ns_names_t){ (const char *)r->tail.copy + r->tail.span[i].copy, r->tail.span[i].len };
	return (true);
}

/* The resolver's flags for a place's link: ERX_RESOLVE_FOLLOW when the record asks its last link followed. */
static unsigned int
link_flags(uint8_t link)
{
	return (link == ERX_FILE_LINK_FOLLOW ? ERX_RESOLVE_FOLLOW : 0);
}

/*
 * A program's place as its record's head gives it: a path from "/" or the
 * working directory (ERX_FILE_PLACE_CWD) or from open, an open of the
 * image's table (ERX_FILE_PLACE_AT), and the link its last name follows.
 * Each head's place is a type of its own, so WHERE reads the same fields
 * of any of them.
 */
typedef struct where {
	uint8_t		number;
	uint8_t		link;
	uint64_t	open;
} where_t;

#define	WHERE(place)	((where_t){ .number = (place).number,				\
	.link = (place).number == ERX_FILE_PLACE_AT ? (place).u.at.f2 : (place).u.cwd.f1,	\
	.open = (place).number == ERX_FILE_PLACE_AT ? (place).u.at.f0 : 0 })

/*
 * Where a path of image im starts, w its place: the image's working
 * directory, or the place the description of the open w names holds,
 * which im's own table then resolves from, whoever opened the directory
 * (docs/design-file-requests.md, "Descriptions").  0 with the names in
 * *base; EBADF for an open the image's table does not hold, ENOTDIR for a
 * file's, a release directory's always holding its place, and ENOTSUP for a description that holds no place: an owner's
 * open, or a directory the session's own Erlang opened.  A place of
 * another kind is an owner's record's, never a program's: RESEND.
 */
static int
base_of(erx_file_core_t *c, const image_t *im, where_t w, erx_ns_names_t *base, uint32_t *lack)
{
	erx_tmp_request_t q = { .op = ERX_TMP_GETATTR };
	const image_open_t *o;
	const description_t *d;
	erx_tmp_reply_t t;
	int error;

	if (w.number == ERX_FILE_PLACE_CWD) {
		*base = (erx_ns_names_t){ im->cwd, im->cwd_len };
		return (0);
	}
	if (w.number != ERX_FILE_PLACE_AT)
		return (RESEND);
	if ((o = open_of(c, erx_file_caller_label(c, (uint32_t)(im - c->image)), w.open)) == NULL)
		return (EBADF);
	d = description_of(c, o);
	if (d->place != NULL) {
		*base = (erx_ns_names_t){ c->place_text, place_gather(d, c->place_text) };
		return (0);
	}
	if (d->kind == DESCRIPTION_RELEASE)
		return (ENOTDIR);
	if (d->kind != DESCRIPTION_TMP)
		return (ENOTSUP);
	q.u.node.ino = d->file.tmp.ino;
	if ((error = tree_step(c, &q, 0, &t, lack)) != 0)
		return (error);
	return (t.attr.kind == ERX_TMP_DIRECTORY ? ENOTSUP : ENOTDIR);
}

/*
 * Resolves the path of span i of r, w its place, from where w starts over
 * the image's own table, for op under flags: 0 with the names it reached
 * on /tmp's tree in *target, which lie in c->names until the next
 * resolution, and the entry it resolved through in *entry; else as
 * base_of and resolve answer.  A path the record did not copy, and an
 * empty one, which liberx never sends, are RESEND.
 */
static int
resolve_place(erx_file_core_t *c, const image_t *im, const erx_file_record_t *r, where_t w, size_t i,
    enum erx_resolve_op op, unsigned int flags, erx_ns_names_t *target, size_t *entry, uint32_t *lack)
{
	erx_ns_names_t base, path;
	int error;

	if (!span_text(r, i, &path) || path.len == 0)
		return (RESEND);
	if ((error = base_of(c, im, w, &base, lack)) != 0)
		return (error);
	return (resolve(c, im, base, path.text, path.len, op, flags, target, entry, lack));
}

/*
 * The attributes of target, names on the tree of kind tree as a
 * resolution reached them: looked up on /tmp's tree and its node's asked,
 * or looked up in the release's table.  0, an errno, or SHORT.
 */
static int
target_attr(erx_file_core_t *c, erx_file_provider_kind_t tree, erx_ns_names_t target, int64_t now,
    erx_tmp_attr_t *attr, uint32_t *lack)
{
	const uint8_t *path = (const uint8_t *)target.text;
	erx_tmp_request_t q = { .op = ERX_TMP_GETATTR };
	erx_tmp_reply_t t;
	uint32_t file;
	int error;

	if (tree == ERX_FILE_PROVIDER_RELEASE) {
		switch (erx_release_fs_lookup(c->release, path, target.len, &file)) {
		case ERX_RELEASE_FS_FILE:
			*attr = release_attr(&c->release->files[file],
			    erx_release_fs_inode(c->release, path, target.len));
			return (0);
		case ERX_RELEASE_FS_DIRECTORY:
			*attr = release_attr(NULL, erx_release_fs_inode(c->release, path, target.len));
			return (0);
		case ERX_RELEASE_FS_NOT_DIRECTORY:
			return (ENOTDIR);
		case ERX_RELEASE_FS_MISSING:
			return (ENOENT);
		}
	}
	if ((error = look_up(c, target.text, target.len, now, &q.u.node.ino, lack)) != 0 ||
	    (error = tree_step(c, &q, now, &t, lack)) != 0)
		return (error);
	*attr = t.attr;
	return (0);
}

/*
 * A stat by path, from "/", the image's working directory or a directory's
 * open, resolved over its table: 0 with the node's attributes and the
 * entry's dev, an errno, SHORT or RESEND.
 */
static int
stat_path(erx_file_core_t *c, const image_t *im, const erx_file_record_t *r, erx_tmp_attr_t *attr, uint64_t *dev,
    uint32_t *lack)
{
	erx_file_getattr_head_t g;
	erx_ns_names_t target;
	size_t entry;
	int error;

	memcpy(&g, r->head, sizeof(g));
	error = resolve_place(c, im, r, WHERE(g.place), 0, ERX_RESOLVE_LOOKUP, link_flags(WHERE(g.place).link), &target,
	    &entry, lack);
	if (error != 0)
		return (error);
	if ((error = target_attr(c, im->ns->providers[entry].kind, target, 0, attr, lack)) != 0)
		return (error);
	*dev = im->ns->providers[entry].entry.dev;
	return (0);
}

/*
 * A chdir by path, from "/", the image's working directory or a directory's
 * open, fchdir's with the path ".", resolved over its table (docs/design-file-requests.md, "The working directory has
 * one keeper, the core"): 0 once the working directory is the place the
 * path reached, its absolute text in slot and that text's length in *len;
 * ENOTDIR for a place that is no directory and EACCES for a directory
 * without its search bit, as erx_core_file:set_cwd answers; else an errno,
 * SHORT or RESEND, as a stat by path answers.  Nothing changes unless it
 * answers 0.
 */
static int
chdir_path(erx_file_core_t *c, image_t *im, const erx_file_record_t *r, uint8_t *slot, uint32_t *len,
    uint32_t *lack)
{
	erx_file_chdir_head_t h;
	erx_ns_names_t target, place;
	erx_tmp_attr_t attr;
	size_t entry;
	int error;

	memcpy(&h, r->head, sizeof(h));
	error = resolve_place(c, im, r, WHERE(h.place), 0, ERX_RESOLVE_LOOKUP, link_flags(WHERE(h.place).link), &target,
	    &entry, lack);
	if (error != 0)
		return (error);
	if ((error = target_attr(c, im->ns->providers[entry].kind, target, 0, &attr, lack)) != 0)
		return (error);
	if (attr.kind != ERX_TMP_DIRECTORY)
		return (ENOTDIR);
	/* /tmp and the release keep one owner, so the search bit is the owner's, as erx_core_file:set_cwd reads it. */
	if ((attr.mode & S_IXUSR) == 0)
		return (EACCES);
	/* The resolver's place is plain names within ERX_PATH_MAX, so "/" and it fit a slot. */
	place = erx_resolve_place(&c->resolve);
	slot[0] = '/';
	memcpy(slot + 1, place.text, place.len);
	*len = (uint32_t)place.len + 1;
	erx_file_cwd_keep(im, place);
	return (0);
}

_Static_assert(ERX_PATH_MAX + 1 <= ERX_PROG_DATA_SLOT_BYTES, "a chdir's answer fits its slot");

/*
 * An open of target, names on the release, resolved through entry, as
 * open_path makes one, in open(2)'s order with O_CREAT: the walk's errors
 * first (ENOENT, ENOTDIR), then EEXIST for an exclusive create of a name
 * that exists, EISDIR for a directory created or opened to write, and only
 * then EROFS for any other create, write or truncation, which the release
 * never takes; and ENOTDIR for a file with O_DIRECTORY.  A file is opened
 * only once its check has passed (erx_file_core_release), else UNCHECKED
 * with nothing changed.  A directory's description holds its place, as a
 * /tmp directory's does, whatever lies below it, and the first entry at
 * or below it with its names' length, which its listing reads.
 */
static int
release_open(erx_file_core_t *c, uint32_t image, const erx_file_open_head_t *h, erx_ns_names_t target,
    erx_file_entry_t entry, uint64_t *open, uint32_t *lack)
{
	const uint64_t label = erx_file_caller_label(c, image);
	const bool create = (h->flags & ERX_FILE_OPEN_CREATE) != 0;
	const bool changes = h->access == ERX_FILE_ACCESS_WRITE || h->access == ERX_FILE_ACCESS_RDWR ||
	    (h->flags & ERX_FILE_OPEN_TRUNC) != 0;
	const uint8_t *path = (const uint8_t *)target.text;
	erx_ns_names_t place = { 0 };
	place_cell_t *cells = NULL;
	erx_release_fs_kind_t kind;
	uint32_t file = 0, d;
	int error;

	kind = erx_release_fs_lookup(c->release, path, target.len, &file);
	if (kind == ERX_RELEASE_FS_MISSING || kind == ERX_RELEASE_FS_NOT_DIRECTORY)
		return (kind == ERX_RELEASE_FS_NOT_DIRECTORY ? ENOTDIR : create ? EROFS : ENOENT);
	if (create && (h->flags & ERX_FILE_OPEN_EXCL) != 0)
		return (EEXIST);
	if (kind == ERX_RELEASE_FS_DIRECTORY && (create || changes))
		return (EISDIR);
	if (changes)
		return (EROFS);
	if (kind == ERX_RELEASE_FS_FILE && (h->flags & ERX_FILE_OPEN_DIRECTORY) != 0)
		return (ENOTDIR);
	if (!description_row_free(c) || !description_pooled(c, label))
		return (ENFILE);
	if ((error = open_room(c, label)) != 0)
		return (error);
	if (kind == ERX_RELEASE_FS_FILE && !erx_release_fs_checked(c->release, file)) {
		c->check = file + 1;
		return (UNCHECKED);
	}
	/* The place's cells are made first, so an open that succeeds needs nothing it could lack. */
	if (kind == ERX_RELEASE_FS_DIRECTORY) {
		place = erx_resolve_place(&c->resolve);
		if (!erx_file_reserve_covers(&c->reserve, erx_cells_pages(&c->places, place_cells(place.len)), lack))
			return (SHORT);
		cells = place_make(c, place);
	}
	d = description_take(c, label, DESCRIPTION_RELEASE,
	    h->access == ERX_FILE_ACCESS_NONE ? ERX_TMP_NONE : ERX_TMP_READ,
	    entry);
	c->description[d].file.release.file = file;
	c->description[d].file.release.inode = erx_release_fs_inode(c->release, path, target.len);
	c->description[d].file.release.length = (uint16_t)target.len;
	c->description[d].file.release.directory = kind == ERX_RELEASE_FS_DIRECTORY;
	c->description[d].place = cells;
	c->description[d].place_len = (uint16_t)place.len;
	*open = open_take(c, label, d);
	return (0);
}

/*
 * An open by path, from "/", the image's working directory or a
 * directory's open, resolved over the image's table: 0 with the new open's
 * number in *open, an errno, SHORT or RESEND.  Its authority and dev are
 * the entry's the path resolved through, in the core's copy of the image's
 * table, never a field of the record.  A directory's description holds the
 * place the path reached, which openat, fchdir and every *at call from it
 * start at (docs/design-file-requests.md, "Descriptions"); O_CREAT without
 * O_EXCL there is EISDIR, as vn_open_cred answers it.  The core leaves to
 * the handler a create whose path ends in '/'.  O_CREAT with O_EXCL follows no last link, as
 * FreeBSD's vn_open_cred clears FOLLOW for it.
 */
static int
open_path(erx_file_core_t *c, uint32_t image, const erx_file_record_t *r, int64_t now, uint64_t *open,
    uint32_t *lack)
{
	static const uint8_t access_of[] = { [ERX_FILE_ACCESS_READ] = ERX_TMP_READ,
	    [ERX_FILE_ACCESS_WRITE] = ERX_TMP_WRITE, [ERX_FILE_ACCESS_RDWR] = ERX_TMP_READ_WRITE,
	    [ERX_FILE_ACCESS_NONE] = ERX_TMP_NONE };
	const image_t *im = &c->image[image];
	erx_file_tmp_answer_t a = { 0 };
	erx_tmp_request_t q = { .op = ERX_TMP_GETATTR };
	erx_file_open_head_t h;
	erx_ns_names_t target, path, place = { 0 };
	place_cell_t *cells = NULL;
	description_t *d;
	erx_tmp_reply_t t;
	size_t entry;
	bool create, excl, follow, directory = false;
	where_t w;
	unsigned int options;
	int error;

	memcpy(&h, r->head, sizeof(h));
	w = WHERE(h.place);
	if (!span_text(r, 0, &path) || path.len == 0 || h.access >= sizeof(access_of))
		return (RESEND);
	create = (h.flags & ERX_FILE_OPEN_CREATE) != 0;
	excl = create && (h.flags & ERX_FILE_OPEN_EXCL) != 0;
	if (create && path.text[path.len - 1] == '/')
		return (RESEND);
	follow = w.link == ERX_FILE_LINK_FOLLOW && !excl;
	error = resolve_place(c, im, r, w, 0, create ? ERX_RESOLVE_CREATE : ERX_RESOLVE_LOOKUP,
	    follow ? ERX_RESOLVE_FOLLOW : 0, &target, &entry, lack);
	if (error != 0)
		return (error);
	if (im->ns->providers[entry].kind == ERX_FILE_PROVIDER_RELEASE)
		return (release_open(c, image, &h, target, im->ns->providers[entry].entry, open, lack));
	/* A name missing, or anything else the look-up answers, is the open's to answer. */
	if (look_up(c, target.text, target.len, now, &q.u.node.ino, lack) == 0) {
		if ((error = tree_step(c, &q, now, &t, lack)) != 0)
			return (error);
		directory = t.attr.kind == ERX_TMP_DIRECTORY;
	}
	if (directory && create && !excl)
		return (EISDIR);
	/* The place's cells are made first, so an open that succeeds needs nothing it could lack. */
	if (directory) {
		place = erx_resolve_place(&c->resolve);
		if (!erx_file_reserve_covers(&c->reserve, erx_cells_pages(&c->places, place_cells(place.len)), lack))
			return (SHORT);
		cells = place_make(c, place);
	}
	options = (create ? ERX_FILE_O_CREAT : 0) | ((h.flags & ERX_FILE_OPEN_EXCL) != 0 ? ERX_TMP_O_EXCL : 0) |
	    ((h.flags & ERX_FILE_OPEN_TRUNC) != 0 ? ERX_TMP_O_TRUNC : 0) |
	    ((h.flags & ERX_FILE_OPEN_APPEND) != 0 ? ERX_TMP_O_APPEND : 0) |
	    ((h.flags & ERX_FILE_OPEN_DIRECTORY) != 0 ? ERX_TMP_O_DIRECTORY : 0);
	error = tmp_open(c, erx_file_caller_label(c, image), target, (enum erx_tmp_access)access_of[h.access], options,
	    h.mode, im->ns->providers[entry].entry, now, &a, lack);
	if (error == 0 && directory) {
		d = description_of(c, open_of(c, erx_file_caller_label(c, image), a.open));
		d->place = cells;
		d->place_len = (uint16_t)place.len;
	} else {
		place_drop(c, cells);
	}
	*open = a.open;
	return (error);
}

/*
 * The handler's open of below on the tree entry at point of label's table:
 * the entry found by its mount point, never by position, so a replace of
 * the table between the handler's walk and this step finds the same entry;
 * EINVAL for no entry there or one the core does not serve.  A directory
 * stays the handler's, EISDIR, as open_path leaves it.
 */
static int
tmp_open_at(erx_file_core_t *c, uint64_t label, erx_ns_names_t point, erx_ns_names_t below,
    enum erx_tmp_access access, unsigned int options, uint32_t mode, int64_t now, erx_file_tmp_answer_t *a,
    uint32_t *lack)
{
	const image_t *im = erx_file_live_image(c, label);
	erx_tmp_request_t q = { .op = ERX_TMP_GETATTR };
	erx_ns_names_t names;
	erx_tmp_reply_t t;
	size_t i;
	int error;

	if (im == NULL)
		return (EBADF);
	for (i = 0; i < im->ns->table.count; i++) {
		const erx_ns_names_t at = im->ns->table.entries[i].point;

		if (at.len == point.len && memcmp(at.text, point.text, point.len) == 0)
			break;
	}
	if (i == im->ns->table.count || c->tmp == NULL || im->ns->providers[i].kind != ERX_FILE_PROVIDER_TMP)
		return (EINVAL);
	if (!joined(c, im->ns->table.entries[i].root, below, &names))
		return (ENAMETOOLONG);
	if (look_up(c, names.text, names.len, now, &q.u.node.ino, lack) == 0) {
		if ((error = tree_step(c, &q, now, &t, lack)) != 0)
			return (error);
		if (t.attr.kind == ERX_TMP_DIRECTORY)
			return (EISDIR);
	}
	return (tmp_open(c, label, names, access, options, mode, im->ns->providers[i].entry, now, a, lack));
}

erx_file_effects_t
erx_file_tmp_open_at(erx_file_core_t *c, uint64_t label, erx_ns_names_t point, erx_ns_names_t below,
    enum erx_tmp_access access, unsigned int options, uint32_t mode, int64_t now, erx_file_tmp_answer_t *a)
{
	uint32_t lack = 0;
	int error;

	memset(a, 0, sizeof(*a));
	/* Its own statement, so lack is read after tmp_open_at sets it. */
	error = tmp_open_at(c, label, point, below, access, options, mode, now, a, &lack);
	return (erx_file_leave(c, answered(error, lack, a)));
}

/*
 * A read or a write of a /tmp description d: at the record's offset, or at
 * the description's, which the bytes moved advance, the record's `here`.  A
 * read's bytes land in the image's data slot, a write's are taken from it
 * where the record's span lies; the program may rewrite the slot meanwhile,
 * which changes only the bytes it moves.  0 with the count and where a write
 * landed, an errno, or SHORT.
 */
static int
io_open(erx_file_core_t *c, description_t *d, const erx_file_record_t *r, uint8_t *slot, int64_t now,
    uint64_t *count, uint64_t *at, uint32_t *lack)
{
	erx_tmp_request_t q;
	erx_tmp_reply_t t;
	uint64_t offset;
	bool here;
	int error;

	if (r->op->number == ERX_FILE_OP_READ) {
		erx_file_read_head_t h;

		memcpy(&h, r->head, sizeof(h));
		here = h.offset == ERX_FILE_IO_OFFSET_HERE;
		offset = here ? d->offset : h.offset;
		q = (erx_tmp_request_t){ .op = ERX_TMP_READ_OP, .u.read = { .handle = d->file.tmp.handle,
		    .offset = (int64_t)offset, .count = h.count > ERX_TMP_READ_MAX ? ERX_TMP_READ_MAX : h.count,
		    .out = slot } };
	} else {
		erx_file_write_head_t h;
		const erx_file_span_t *data = &r->tail.span[0];

		memcpy(&h, r->head, sizeof(h));
		here = h.offset == ERX_FILE_IO_OFFSET_HERE;
		offset = here ? d->offset : h.offset;
		if (r->tail.nspans < 1 || data->len > ERX_TMP_WRITE_MAX)
			return (EINVAL);
		q = (erx_tmp_request_t){ .op = ERX_TMP_WRITE_OP, .u.write = { .handle = d->file.tmp.handle,
		    .offset = (int64_t)offset, .data = { slot + data->at, data->len } } };
	}
	if ((error = tree_step(c, &q, now, &t, lack)) != 0)
		return (error);
	*count = t.count;
	*at = r->op->number == ERX_FILE_OP_WRITE ? t.at : offset;
	if (here)
		d->offset = *at + t.count;
	return (0);
}

/*
 * lseek of a /tmp or a release description d, as FreeBSD's vn_seek moves a regular
 * file's offset: from the start, the offset, or the file's size
 * (description_attr); EINVAL for a result below 0 and EOVERFLOW past OFF_MAX.
 */
static int
seek_open(erx_file_core_t *c, description_t *d, const erx_file_record_t *r, int64_t now, uint64_t *to,
    uint32_t *lack)
{
	erx_file_seek_head_t h;
	erx_tmp_attr_t attr;
	int64_t base = 0, moved;
	int error;

	memcpy(&h, r->head, sizeof(h));
	if (h.whence == ERX_FILE_WHENCE_CUR) {
		base = (int64_t)d->offset;
	} else if (h.whence == ERX_FILE_WHENCE_EOF) {
		if ((error = description_attr(c, d, now, &attr, lack)) != 0)
			return (error);
		base = (int64_t)attr.size;
	}
	if (__builtin_add_overflow(base, h.offset, &moved))
		return (h.offset > 0 ? EOVERFLOW : EINVAL);
	if (moved < 0)
		return (EINVAL);
	d->offset = (uint64_t)moved;
	*to = d->offset;
	return (0);
}

/*
 * A read of a release description d, as io_open answers one: the file's
 * bytes from the mapped release into the record's slot, at most what a
 * /tmp read moves and none at or past its end; EISDIR for a directory and
 * EBADF for an open with no read.  Its file passed its check at the open.
 */
static int
release_read(const erx_file_core_t *c, description_t *d, const erx_file_record_t *r, uint8_t *slot, uint64_t *count,
    uint64_t *at)
{
	const erx_release_fs_file_t *f = &c->release->files[d->file.release.file];
	erx_file_read_head_t h;
	uint64_t offset, n;
	bool here;

	if (d->file.release.directory)
		return (EISDIR);
	if (d->access == ERX_TMP_NONE)
		return (EBADF);
	memcpy(&h, r->head, sizeof(h));
	here = h.offset == ERX_FILE_IO_OFFSET_HERE;
	offset = here ? d->offset : h.offset;
	n = offset < f->size ? f->size - offset : 0;
	n = n < h.count ? n : h.count;
	n = n < ERX_TMP_READ_MAX ? n : ERX_TMP_READ_MAX;
	if (n > 0)
		memcpy(slot, c->release_base + f->offset + offset, (size_t)n);
	*count = n;
	*at = offset;
	if (here)
		d->offset = offset + n;
	return (0);
}

/*
 * A call by an open on a release description d, the image open o's: close
 * ends the open; read as release_read; lseek as seek_open; fstat the
 * table's attributes and dev the entry's; fsync has nothing to do.  A
 * write is EBADF, the open having taken no write, and every other change
 * EROFS.  A listing is the step's, as every directory's open lists
 * (listing).
 */
static int
release_call(erx_file_core_t *c, const image_open_t *o, description_t *d, const erx_file_record_t *r, uint8_t *slot,
    int64_t now, erx_tmp_attr_t *attr, uint64_t *dev, uint64_t *count, uint64_t *at, uint32_t *lack)
{
	switch (r->op->number) {
	case ERX_FILE_OP_CLOSE:
		open_end(c, (uint32_t)(o - c->image_open), now);
		return (0);
	case ERX_FILE_OP_READ:
		return (release_read(c, d, r, slot, count, at));
	case ERX_FILE_OP_WRITE:
		return (EBADF);
	case ERX_FILE_OP_SEEK:
		return (seek_open(c, d, r, now, at, lack));
	case ERX_FILE_OP_SETATTR:
		return (EROFS);
	case ERX_FILE_OP_FSYNC:
		return (0);
	case ERX_FILE_OP_GETATTR:
		*dev = d->dev;
		return (description_attr(c, d, now, attr, lack));
	default:
		return (EINVAL);
	}
}

/*
 * A record's time to set as the tree takes one: now, or nanoseconds since
 * the epoch, which sets bit and with now now_bit as well (the decoder holds
 * nanoseconds other than now to 999999999).  EINVAL for a time past the
 * tree's int64_t nanoseconds.  The seconds are unsigned, as a file's
 * server keeps them (docs/design-programs.md, "Users and files"), so
 * seconds past INT64_MAX are refused too: cast, they would be a time
 * before the epoch.
 */
static int
change_time(uint64_t sec, uint32_t nsec, unsigned int bit, unsigned int now_bit, int64_t *at, unsigned int *set)
{
	int64_t ns;

	if (nsec == ERX_FILE_SET_NSEC_NOW) {
		*set |= bit | now_bit;
		return (0);
	}
	if (sec > INT64_MAX || __builtin_mul_overflow((int64_t)sec, INT64_C(1000000000), &ns) ||
	    __builtin_add_overflow(ns, (int64_t)nsec, at))
		return (EINVAL);
	*set |= bit;
	return (0);
}

/*
 * A setattr record's set as the tree's changes in *ch: 0, or EINVAL for a
 * time the record cannot carry, which the caller answers first, as
 * FreeBSD's getutimens refuses one before the file system's EROFS.
 */
static int
changes_of(const erx_file_setattr_head_t *h, erx_tmp_changes_t *ch)
{
	int error = 0;

	*ch = (erx_tmp_changes_t){ 0 };
	if ((h->set.present & ERX_FILE_SETATTR_SET_MODE) != 0) {
		ch->set |= ERX_TMP_SET_MODE;
		ch->mode = h->set.mode;
	}
	if ((h->set.present & ERX_FILE_SETATTR_SET_UID) != 0) {
		ch->set |= ERX_TMP_SET_UID;
		ch->uid = h->set.uid;
	}
	if ((h->set.present & ERX_FILE_SETATTR_SET_GID) != 0) {
		ch->set |= ERX_TMP_SET_GID;
		ch->gid = h->set.gid;
	}
	if ((h->set.present & ERX_FILE_SETATTR_SET_SIZE) != 0) {
		/* The decoder holds a size to off_max, INT64_MAX. */
		ch->set |= ERX_TMP_SET_SIZE;
		ch->size = (int64_t)h->set.size;
	}
	if ((h->set.present & ERX_FILE_SETATTR_SET_ATIME) != 0)
		error = change_time(h->set.atime.e0, h->set.atime.e1, ERX_TMP_SET_ATIME, ERX_TMP_SET_ATIME_NOW, &ch->atime,
		    &ch->set);
	if (error == 0 && (h->set.present & ERX_FILE_SETATTR_SET_MTIME) != 0)
		error = change_time(h->set.mtime.e0, h->set.mtime.e1, ERX_TMP_SET_MTIME, ERX_TMP_SET_MTIME_NOW, &ch->mtime,
		    &ch->set);
	return (error);
}

/*
 * An fchmod, an ftruncate or a futimens of a /tmp description d: the
 * record's set as the tree's changes, through description_setattr, which
 * answers EROFS for a description whose authority is not rw; the tree
 * refuses a size through a read-only open and an owner other than the
 * domain's user.  0, an errno, or SHORT.
 */
static int
setattr_open(erx_file_core_t *c, const description_t *d, const erx_file_record_t *r, int64_t now, uint32_t *lack)
{
	erx_file_setattr_head_t h;
	erx_tmp_changes_t ch;
	int error;

	memcpy(&h, r->head, sizeof(h));
	if ((error = changes_of(&h, &ch)) != 0)
		return (error);
	return (description_setattr(c, d, &ch, now, lack));
}

/* ------------------------------------------------------------------------
 * A program's calls by name
 * --------------------------------------------------------------------- */

/* resolve_place with the rights of the entry the path resolved through in *rights. */
static int
resolve_span(erx_file_core_t *c, const image_t *im, const erx_file_record_t *r, where_t w, size_t i,
    enum erx_resolve_op op, unsigned int flags, erx_ns_names_t *target, erx_file_provider_t *provider,
    uint32_t *lack)
{
	size_t entry;
	int error;

	if ((error = resolve_place(c, im, r, w, i, op, flags, target, &entry, lack)) == 0)
		*provider = im->ns->providers[entry];
	return (error);
}

/*
 * access(2)'s answer for a node of /tmp's tree with attributes attr, found
 * through an entry with rights, for the tree's one owner, by the rights
 * function (docs/design-authority-ux.md, "The rights function"): a write
 * asked through an entry that takes no write is EROFS before any bit is
 * read; an execution of anything but a directory needs a regular file
 * through an entry that allows it, rx; then
 * read needs the owner's r bit, write its w bit, a directory's search its x
 * bit and a file's execution both its x and r bits, EACCES otherwise.  mode
 * asks none of them for F_OK, which the look-up has answered.
 */
static int
access_answer(uint32_t mode, erx_file_rights_t rights, const erx_tmp_attr_t *attr)
{
	const bool directory = attr->kind == ERX_TMP_DIRECTORY;
	const bool exec = (mode & ERX_FILE_ACCESS_MODE_EXEC) != 0;
	const uint32_t owner = ((mode & ERX_FILE_ACCESS_MODE_READ) != 0 ? S_IRUSR : 0) |
	    ((mode & ERX_FILE_ACCESS_MODE_WRITE) != 0 ? S_IWUSR : 0) |
	    (exec ? (directory ? S_IXUSR : S_IXUSR | S_IRUSR) : 0);

	if ((mode & ERX_FILE_ACCESS_MODE_WRITE) != 0 && rights != ERX_FILE_RW)
		return (EROFS);
	if (exec && !directory && (attr->kind != ERX_TMP_FILE || rights != ERX_FILE_RX))
		return (EACCES);
	return ((attr->mode & owner) == owner ? 0 : EACCES);
}

/*
 * A rename of two paths, each from "/" or the working directory, resolved
 * one after the other over the image's table as prim_file:erx_rename/4
 * resolves them: the source for a delete, no link followed, and EROFS
 * through an entry that takes no write before the destination is
 * resolved; then the destination for a rename, a missing last name
 * written with "/" allowed only for a directory, whose EISDIR is EINVAL
 * as prim_file answers it, and EROFS through an entry that takes no
 * write.  Each path's own look-up thus answers first, as kern_renameat
 * takes them, and since only rw takes a write, two names that pass both
 * look-ups lie on /tmp's one tree through entries of the same rights, so
 * no rename here is EXDEV (docs/design-file-requests.md, "The handler's
 * places").  The source's last name is copied out of c->names before
 * the second resolution reuses it.
 */
static int
rename_paths(erx_file_core_t *c, const image_t *im, const erx_file_record_t *r, int64_t now, erx_tmp_reply_t *t,
    uint32_t *lack)
{
	erx_tmp_request_t q = { .op = ERX_TMP_GETATTR };
	uint8_t name[ERX_NAME_MAX];
	erx_file_rename_head_t h;
	erx_file_provider_t provider;
	erx_ns_names_t from, to;
	erx_tmp_bytes_t last;
	uint64_t dir;
	bool directory;
	int error;

	memcpy(&h, r->head, sizeof(h));
	if ((error = resolve_span(c, im, r, WHERE(h.place), 0, ERX_RESOLVE_DELETE, 0, &from, &provider, lack)) != 0)
		return (error);
	if (provider.entry.rights != ERX_FILE_RW)
		return (EROFS);
	if (from.len == 0)
		return (EBUSY);
	if ((error = look_up(c, from.text, from.len, now, &q.u.node.ino, lack)) != 0 ||
	    (error = tree_step(c, &q, now, t, lack)) != 0 ||
	    (error = parent_of(c, from, now, &dir, &last, lack)) != 0)
		return (error);
	/* The tree's names are ERX_NAME_MAX bytes at most, as resolve.h states every plain name. */
	_Static_assert(ERX_TMP_NAME_MAX <= ERX_NAME_MAX, "a tree's name fits the copy");
	memcpy(name, last.p, last.len);
	last.p = name;
	directory = t->attr.kind == ERX_TMP_DIRECTORY;
	error = resolve_span(c, im, r, WHERE(h.to), 1, ERX_RESOLVE_RENAME, directory ? ERX_RESOLVE_WILLBEDIR : 0, &to,
	    &provider, lack);
	if (error != 0)
		return (error == EISDIR && directory ? EINVAL : error);
	return (names_rename(c, dir, last, to, provider.entry.rights, now, t, lack));
}

/*
 * A link of two paths, each from "/" or the working directory, each path's
 * own look-up first, as FreeBSD's kern_linkat and kern_linkat_vp take them
 * (docs/design-file-requests.md, "The handler's places"): the existing path
 * for a look-up, its last link followed only when the record asks (linkat's
 * AT_SYMLINK_FOLLOW), and a directory there EPERM before the new name is
 * resolved; then the new name for a create, no link followed, so a link at
 * the new name is EEXIST and never made through, and EROFS through an entry
 * that takes no write; then a name that is there EEXIST, and two entries of
 * other rights EXDEV; else the tree makes the link.
 */
static int
link_paths(erx_file_core_t *c, const image_t *im, const erx_file_record_t *r, int64_t now, erx_tmp_reply_t *t,
    uint32_t *lack)
{
	erx_tmp_request_t q = { .op = ERX_TMP_GETATTR };
	erx_file_provider_t from_provider, to_provider;
	erx_file_link_head_t h;
	erx_ns_names_t from, to;
	uint64_t there;
	int error;

	memcpy(&h, r->head, sizeof(h));
	error = resolve_span(c, im, r, WHERE(h.place), 0, ERX_RESOLVE_LOOKUP, link_flags(WHERE(h.place).link), &from,
	    &from_provider, lack);
	/* A release file is linked nowhere: its rights take no write, so the link below answers EROFS or EXDEV. */
	if (error == 0 && from_provider.kind == ERX_FILE_PROVIDER_RELEASE)
		error = target_attr(c, from_provider.kind, from, now, &t->attr, lack);
	else if (error == 0 && (error = look_up(c, from.text, from.len, now, &q.u.node.ino, lack)) == 0)
		error = tree_step(c, &q, now, t, lack);
	if (error == 0 && t->attr.kind == ERX_TMP_DIRECTORY)
		error = EPERM;
	if (error == 0)
		error = resolve_span(c, im, r, WHERE(h.to), 1, ERX_RESOLVE_CREATE, 0, &to, &to_provider, lack);
	/* Through an rw entry from one of other rights: a name there is EEXIST, as the look-up finds it, else EXDEV. */
	if (error == 0 && to_provider.entry.rights == ERX_FILE_RW && from_provider.entry.rights != to_provider.entry.rights) {
		error = look_up(c, to.text, to.len, now, &there, lack);
		if (error == 0)
			error = EEXIST;
		else if (error == ENOENT)
			error = EXDEV;
	}
	if (error != 0)
		return (error);
	return (names_link(c, q.u.node.ino, to, to_provider.entry.rights, now, t, lack));
}

/*
 * A program's call by name of a path from "/" or the working directory,
 * resolved over the image's table and performed on /tmp's tree in the step
 * (docs/design-file-requests.md, "The handler's places"), each resolved as
 * prim_file resolves the same call: mkdir for a create, a last "/"
 * allowed; unlink and rmdir for a delete; symlink for a create, its text
 * the record's; readlink for a look-up, no link followed, its text in slot
 * and its length in *count; a setattr (chmod, truncate, utimensat) and
 * access for a look-up that follows the last link as the record asks; and
 * rename and link of two paths.  The node a call makes, its qid, and the
 * node access read are in *t.  0, an errno, SHORT, or RESEND for a path
 * that leaves the core's entries, and for a mkdir that holds the
 * directory's open, which the handler makes as it makes every directory's.
 */
static int
by_name(erx_file_core_t *c, const image_t *im, const erx_file_record_t *r, uint8_t *slot, int64_t now,
    erx_tmp_reply_t *t, uint32_t *count, uint32_t *lack)
{
	union {
		erx_file_mkdir_head_t		mkdir;
		erx_file_unlink_head_t		unlink;
		erx_file_symlink_head_t		symlink;
		erx_file_readlink_head_t	readlink;
		erx_file_setattr_head_t		setattr;
		erx_file_access_head_t		access;
	} h;
	erx_file_provider_t provider;
	erx_ns_names_t target, text;
	erx_tmp_changes_t changes;
	int error;

	_Static_assert(sizeof(h) <= sizeof(r->head), "a head by name fits a record's");
	memcpy(&h, r->head, sizeof(h));
	switch (r->op->number) {
	case ERX_FILE_OP_MKDIR:
		if (h.mkdir.hold != 0)
			return (RESEND);
		if ((error = resolve_span(c, im, r, WHERE(h.mkdir.place), 0, ERX_RESOLVE_CREATE, ERX_RESOLVE_WILLBEDIR,
		    &target, &provider, lack)) != 0)
			return (error);
		/* The mode masked to ACCESSPERMS, 0777, as kern_mkdirat masks it and prim_file's erx_call_at/3 does. */
		return (names_mkdir(c, target, h.mkdir.mode & 0777u, provider.entry.rights, now, t, lack));
	case ERX_FILE_OP_UNLINK:
		/*
		 * Without AT_REMOVEDIR, a directory, the tree's EISDIR, and a last ".",
		 * the resolver's EINVAL, are EPERM, as kern_funlinkat answers them and
		 * prim_file's erx_call_at/3 does; the resolver's EISDIR for "/" stays.
		 */
		if ((error = resolve_span(c, im, r, WHERE(h.unlink.place), 0, ERX_RESOLVE_DELETE, 0, &target, &provider,
		    lack)) == 0) {
			error = names_unlink(c, target, h.unlink.directory != 0 ? ERX_TMP_UNLINK_DIRECTORY :
			    ERX_TMP_UNLINK_FILE, provider.entry.rights, now, t, lack);
			if (h.unlink.directory == 0 && error == EISDIR)
				error = EPERM;
		}
		return (h.unlink.directory == 0 && error == EINVAL ? EPERM : error);
	case ERX_FILE_OP_SYMLINK:
		if (!span_text(r, 1, &text))
			return (RESEND);
		if ((error = resolve_span(c, im, r, WHERE(h.symlink.place), 0, ERX_RESOLVE_CREATE, 0, &target, &provider,
		    lack)) != 0)
			return (error);
		return (names_symlink(c, target, (erx_tmp_bytes_t){ (const uint8_t *)text.text, text.len },
		    provider.entry.rights, now, t, lack));
	case ERX_FILE_OP_READLINK:
		if ((error = resolve_span(c, im, r, WHERE(h.readlink.place), 0, ERX_RESOLVE_LOOKUP, 0, &target, &provider,
		    lack)) != 0)
			return (error);
		/* The release holds no link: a name it holds is EINVAL, as readlink answers a file. */
		if (provider.kind == ERX_FILE_PROVIDER_RELEASE) {
			error = target_attr(c, provider.kind, target, now, &t->attr, lack);
			return (error != 0 ? error : EINVAL);
		}
		if ((error = names_readlink(c, target, now, t, lack)) != 0)
			return (error);
		memcpy(slot, t->text.p, t->text.len);
		*count = (uint32_t)t->text.len;
		return (0);
	case ERX_FILE_OP_SETATTR:
		if ((error = changes_of(&h.setattr, &changes)) != 0 ||
		    (error = resolve_span(c, im, r, WHERE(h.setattr.place), 0, ERX_RESOLVE_LOOKUP,
		    link_flags(WHERE(h.setattr.place).link), &target, &provider, lack)) != 0)
			return (error);
		return (names_setattr(c, target, &changes, provider.entry.rights, now, t, lack));
	case ERX_FILE_OP_ACCESS:
		if ((error = resolve_span(c, im, r, WHERE(h.access.place), 0, ERX_RESOLVE_LOOKUP,
		    link_flags(WHERE(h.access.place).link), &target, &provider, lack)) != 0 ||
		    (error = target_attr(c, provider.kind, target, now, &t->attr, lack)) != 0)
			return (error);
		return (access_answer(h.access.mode, provider.entry.rights, &t->attr));
	case ERX_FILE_OP_RENAME:
		return (rename_paths(c, im, r, now, t, lack));
	case ERX_FILE_OP_LINK:
		return (link_paths(c, im, r, now, t, lack));
	default:
		return (RESEND);
	}
}

_Static_assert(ERX_PATH_MAX <= ERX_PROG_DATA_SLOT_BYTES, "a readlink's text fits its slot");

/* Writes the n low bytes of v at p, least significant first, as 9P2000.L packs a number. */
static void
le_put(uint8_t *p, uint64_t v, size_t n)
{
	for (size_t i = 0; i < n; i++)
		p[i] = (uint8_t)(v >> (8 * i));
}

/*
 * A listing's offsets from MOUNT_BASE on are its mount entries', mount
 * point i of k below the directory at MOUNT_BASE + i, which no tree gives:
 * /tmp's positions count a directory's entries from 1 and the release's
 * cursor is an index of its table, both far below it
 * (docs/design-programs.md, "Listing a directory").
 */
#define	MOUNT_BASE	(UINT64_C(1) << 62)

/*
 * A page of a listing being packed into slot, room bytes, at of them used:
 * entries as 9P2000.L packs them (p9_dirent_fixed bytes and the name's),
 * each with its offset, the cookie of the entry after it; last is the
 * last packed entry's offset, and full is set by the first entry that did
 * not fit, which the page leaves for the next.
 */
typedef struct page {
	uint8_t		*slot;
	size_t		 room;
	size_t		 at;
	uint64_t	 last;
	bool		 full;
} page_t;

/* Packs an entry into p, or sets p->full and packs nothing when it does not fit. */
static bool
page_put(page_t *p, const erx_tmp_qid_t *qid, uint64_t offset, uint8_t type, const char *name, size_t len)
{
	uint8_t *const e = p->slot + p->at;

	if (ERX_P9_DIRENT_FIXED + len > p->room - p->at) {
		p->full = true;
		return (false);
	}
	e[0] = qid_type[qid->kind];
	le_put(e + 1, qid->version, 4);
	le_put(e + 5, qid->ino, 8);
	le_put(e + 13, offset, 8);
	e[21] = type;
	le_put(e + 22, len, 2);
	memcpy(e + ERX_P9_DIRENT_FIXED, name, len);
	p->at += ERX_P9_DIRENT_FIXED + len;
	p->last = offset;
	return (true);
}

_Static_assert(ERX_P9_DIRENT_FIXED == 24, "a packed entry's fields lie where page_put writes them");

/*
 * Whether point, a mount point of a table, lies directly below place,
 * plain names both: one name more than place, which *name is.
 */
static bool
point_below(erx_ns_names_t point, erx_ns_names_t place, erx_ns_names_t *name)
{
	const size_t at = place.len == 0 ? 0 : place.len + 1;

	if (point.len <= at || (place.len > 0 && (memcmp(point.text, place.text, place.len) != 0 ||
	    point.text[place.len] != '/')) || memchr(point.text + at, '/', point.len - at) != NULL)
		return (false);
	*name = (erx_ns_names_t){ point.text + at, point.len - at };
	return (true);
}

/* Whether a mount point of ns, if any, directly below place is named name, which hides a tree's entry of that name. */
static bool
hidden(const erx_file_ns_t *ns, erx_ns_names_t place, const char *name, size_t len)
{
	erx_ns_names_t below;

	for (size_t i = 0; ns != NULL && i < ns->table.count; i++)
		if (point_below(ns->table.entries[i].point, place, &below) && below.len == len &&
		    memcmp(below.text, name, len) == 0)
			return (true);
	return (false);
}

/*
 * The entries of /tmp's directory d after the position from, as its tree
 * lists them by the description's handle, less those a mount point below
 * place hides, packed into p until it fills or the directory ends: 0, the
 * tree's errno (ENOTDIR for a file's), or SHORT.
 */
static int
list_tmp(erx_file_core_t *c, const erx_file_ns_t *ns, const description_t *d, erx_ns_names_t place, uint64_t from,
    page_t *p, int64_t now, uint32_t *lack)
{
	static const uint8_t type[] = { [ERX_TMP_FILE] = ERX_P9_DT_REG, [ERX_TMP_DIRECTORY] = ERX_P9_DT_DIR,
	    [ERX_TMP_SYMLINK] = ERX_P9_DT_LNK };
	erx_tmp_request_t q = { .op = ERX_TMP_READDIR };
	erx_tmp_dirent_t rows[DIRENTS_MAX];
	erx_tmp_reply_t t;
	int error;

	q.u.readdir.handle = d->file.tmp.handle;
	q.u.readdir.offset = (int64_t)from;
	q.u.readdir.max = DIRENTS_MAX;
	q.u.readdir.out = rows;
	do {
		if ((error = tree_step(c, &q, now, &t, lack)) != 0)
			return (error);
		for (uint64_t i = 0; i < t.count; i++) {
			const char *const name = (const char *)rows[i].name.p;

			if (!hidden(ns, place, name, rows[i].name.len) &&
			    !page_put(p, &rows[i].qid, rows[i].seq, type[rows[i].qid.kind], name, rows[i].name.len))
				return (0);
			q.u.readdir.offset = (int64_t)rows[i].seq;
		}
	} while (t.count > 0);
	return (0);
}

/*
 * The names of the release's directory d after the position from, the
 * cursor of erx_release_fs_list_next past the entry before, 0 for the
 * start, as the table lists them, less those a mount point below place
 * hides, packed into p until it fills or the directory ends.  A position
 * the table did not give lists from wherever it falls: past the table's
 * end, or outside the directory's run of entries, nothing; inside the
 * run, the directory's own names, a name perhaps twice.
 */
static void
list_release(const erx_release_fs_t *fs, const erx_file_ns_t *ns, const description_t *d, erx_ns_names_t place,
    uint64_t from, page_t *p)
{
	const size_t length = d->file.release.length;
	const size_t at = length == 0 ? 0 : length + 1;
	const uint8_t *const names = length == 0 ? (const uint8_t *)"" : fs->files[d->file.release.file].path;
	uint32_t cursor = from == 0 ? erx_release_fs_list_start(fs, names, length) :
	    from > UINT32_MAX ? UINT32_MAX : (uint32_t)from;
	const uint8_t *name;
	size_t len;
	uint32_t file;

	while (erx_release_fs_list_next(fs, names, length, &cursor, &name, &len)) {
		/* The name points into the path of an entry at or below it, whose first at + len bytes are its path. */
		const uint8_t *const path = name - at;
		const bool directory = erx_release_fs_lookup(fs, path, at + len, &file) == ERX_RELEASE_FS_DIRECTORY;
		const erx_tmp_qid_t qid = { .kind = directory ? ERX_TMP_DIRECTORY : ERX_TMP_FILE,
		    .ino = erx_release_fs_inode(fs, path, at + len) };

		if (!hidden(ns, place, (const char *)name, len) &&
		    !page_put(p, &qid, cursor, directory ? ERX_P9_DT_DIR : ERX_P9_DT_REG, (const char *)name, len))
			return;
	}
}

/*
 * The inode a stat of entry i's mount point answers as st_ino: the root
 * of its tree's for an entry of /tmp or the release, and 0 for any other,
 * the handler's to stat, and where the stat fails.  0, or SHORT.
 */
static int
mount_ino(erx_file_core_t *c, const erx_file_ns_t *ns, size_t i, int64_t now, uint64_t *ino, uint32_t *lack)
{
	const erx_file_provider_kind_t kind = ns->providers[i].kind;
	erx_tmp_attr_t attr;
	int error;

	*ino = 0;
	if (kind != ERX_FILE_PROVIDER_TMP && (kind != ERX_FILE_PROVIDER_RELEASE || c->release == NULL))
		return (0);
	error = target_attr(c, kind, ns->table.entries[i].root, now, &attr, lack);
	if (error == SHORT)
		return (SHORT);
	*ino = error == 0 ? attr.ino : 0;
	return (0);
}

/*
 * The mount entries of table ns directly below place after the position
 * from, each a directory, packed into p until it fills: mount point i (from
 * 1, in the table's order) at the offset MOUNT_BASE + i.  A position past
 * the last lists nothing.  0, or SHORT.
 */
static int
list_mounts(erx_file_core_t *c, const erx_file_ns_t *ns, erx_ns_names_t place, uint64_t from, page_t *p, int64_t now,
    uint32_t *lack)
{
	erx_ns_names_t name;
	erx_tmp_qid_t qid = { .kind = ERX_TMP_DIRECTORY };
	uint64_t k = 0;
	int error;

	for (size_t i = 0; i < ns->table.count; i++) {
		if (!point_below(ns->table.entries[i].point, place, &name) || MOUNT_BASE + ++k <= from)
			continue;
		if ((error = mount_ino(c, ns, i, now, &qid.ino, lack)) != 0)
			return (error);
		if (!page_put(p, &qid, MOUNT_BASE + k, ERX_P9_DT_DIR, name.text, name.len))
			return (0);
	}
	return (0);
}

/*
 * A listing's answer once page p is packed: EINVAL for a page that holds
 * not even the next entry, else 0 with its bytes in *count, the position
 * moved past its last entry for `here`.
 */
static int
paged(description_t *d, const page_t *p, bool here, uint64_t *count)
{
	if (p->at == 0 && p->full)
		return (EINVAL);
	if (here && p->at > 0)
		d->offset = p->last;
	*count = p->at;
	return (0);
}

/*
 * A readdir of directory description d, /tmp's or the release's, for the
 * image im into slot, after the cookie the record's offset gives, or for
 * `here` the description's own, which the entries listed advance, as
 * getdents and lseek share it: the tree's own entries less each whose name
 * is a mount point of im's table directly below d's place, then an entry of
 * kind directory for each such mount point (docs/design-files.md,
 * "Listings across mounts"), as many as the record's count holds.  The
 * mount points are the caller's table's, never the opener's, so a listing
 * shows no mount point the caller's table lacks.  0 with the bytes packed
 * in *count, none at the end; EINVAL for a count that holds not even the
 * next entry; ENOTDIR for a file's; else the tree's errno, or SHORT.  A
 * /tmp directory the session's Erlang opened holds no place: it lists its
 * tree's entries alone.
 */
static int
listing(erx_file_core_t *c, const image_t *im, description_t *d, const erx_file_record_t *r, uint8_t *slot,
    int64_t now, uint64_t *count, uint32_t *lack)
{
	erx_file_readdir_head_t h;
	erx_ns_names_t place;
	page_t p = { .slot = slot };
	uint64_t from;
	bool here;
	int error = 0;

	memcpy(&h, r->head, sizeof(h));
	here = h.offset == ERX_FILE_IO_OFFSET_HERE;
	from = here ? d->offset : h.offset;
	p.room = h.count < ERX_PROG_DATA_SLOT_BYTES ? h.count : ERX_PROG_DATA_SLOT_BYTES;
	if (d->place == NULL) {
		/* A /tmp file's, its tree's ENOTDIR, or a /tmp directory the session's Erlang opened. */
		if (d->kind != DESCRIPTION_TMP)
			return (ENOTDIR);
		error = list_tmp(c, NULL, d, (erx_ns_names_t){ 0 }, from, &p, now, lack);
		return (error != 0 ? error : paged(d, &p, here, count));
	}
	place = (erx_ns_names_t){ c->place_text, place_gather(d, c->place_text) };
	if (from < MOUNT_BASE && d->kind == DESCRIPTION_TMP)
		error = list_tmp(c, im->ns, d, place, from, &p, now, lack);
	else if (from < MOUNT_BASE)
		list_release(c->release, im->ns, d, place, from, &p);
	if (error == 0 && !p.full)
		error = list_mounts(c, im->ns, place, from, &p, now, lack);
	return (error != 0 ? error : paged(d, &p, here, count));
}

/*
 * The place the handler reads for an image's path it resolves
 * (docs/design-file-requests.md, "The handler's places"): for open 0 the
 * image's working directory, else the place the description of its open
 * holds; plain names to out, their length to *len.  ok false, nothing
 * changed, when label names no live image; else *error is 0, EBADF for an
 * open the image's table does not hold, and ENOTDIR for one whose
 * description holds no place.
 */
erx_file_effects_t
erx_file_place_get(erx_file_core_t *c, uint64_t label, uint64_t open, char out[ERX_PATH_MAX], size_t *len, int *error)
{
	const image_t *im = erx_file_live_image(c, label);
	const image_open_t *o;
	const description_t *d;

	if (im == NULL)
		return (erx_file_leave(c, (done_t){ .ok = false }));
	*error = 0;
	*len = 0;
	if (open == 0) {
		memcpy(out, im->cwd, im->cwd_len);
		*len = im->cwd_len;
	} else if ((o = open_of(c, label, open)) == NULL) {
		*error = EBADF;
	} else if ((d = description_of(c, o))->place == NULL) {
		*error = ENOTDIR;
	} else {
		*len = place_gather(d, out);
	}
	return (erx_file_leave(c, (done_t){ .ok = true }));
}

/* Writes a qid of the node q at offset of a's head, padding zero. */
static void
qid_set(erx_file_answer_t *a, size_t offset, const erx_tmp_qid_t *q)
{
	erx_file_mkdir_reply_t m;

	_Static_assert(sizeof(m.qid) == sizeof(((erx_file_symlink_reply_t *)0)->qid), "one qid in the replies that make");
	memset(&m, 0, sizeof(m));
	m.qid.e0 = qid_type[q->kind];
	m.qid.e1 = (uint32_t)q->version;
	m.qid.e2 = q->ino;
	memcpy((uint8_t *)a->head + offset, &m.qid, sizeof(m.qid));
}

/*
 * The image open a record on an open names, an fstat's, an fchmod's, an
 * ftruncate's and a futimens's place being the open with no path; 0 for any
 * other record.
 */
static uint64_t
open_named(const erx_file_record_t *r)
{
	erx_file_getattr_head_t g;
	erx_file_setattr_head_t s;
	uint64_t open;

	switch (r->op->number) {
	case ERX_FILE_OP_GETATTR:
		memcpy(&g, r->head, sizeof(g));
		return (g.place.number == ERX_FILE_PLACE_AT && g.place.u.at.f1 == 0 ? g.place.u.at.f0 : 0);
	case ERX_FILE_OP_SETATTR:
		memcpy(&s, r->head, sizeof(s));
		return (s.place.number == ERX_FILE_PLACE_AT && s.place.u.at.f1 == 0 ? s.place.u.at.f0 : 0);
	case ERX_FILE_OP_FSYNC:
	case ERX_FILE_OP_CLOSE:
	case ERX_FILE_OP_READ:
	case ERX_FILE_OP_WRITE:
	case ERX_FILE_OP_SEEK:
	case ERX_FILE_OP_READDIR:
		/* Each of these heads begins op, version and open, in that order. */
		memcpy(&open, (const uint8_t *)r->head + offsetof(erx_file_close_head_t, open), sizeof(open));
		return (open);
	default:
		return (0);
	}
}

_Static_assert(offsetof(erx_file_read_head_t, open) == offsetof(erx_file_close_head_t, open) &&
    offsetof(erx_file_write_head_t, open) == offsetof(erx_file_close_head_t, open) &&
    offsetof(erx_file_seek_head_t, open) == offsetof(erx_file_close_head_t, open) &&
    offsetof(erx_file_fsync_head_t, open) == offsetof(erx_file_close_head_t, open) &&
    offsetof(erx_file_readdir_head_t, open) == offsetof(erx_file_close_head_t, open), "an open's place in its head");

/* Writes len bytes of field at offset of a's head, which the step zeroed whole, status and padding too. */
static void
reply_set(erx_file_answer_t *a, size_t offset, const void *field, size_t len)
{
	memcpy((uint8_t *)a->head + offset, field, len);
}

/* Whether r, a getattr or a setattr, has a path for its place: from "/" or the working directory, or from an open. */
static bool
by_path(const erx_file_record_t *r)
{
	erx_file_getattr_head_t g;
	erx_file_setattr_head_t s;

	switch (r->op->number) {
	case ERX_FILE_OP_GETATTR:
		memcpy(&g, r->head, sizeof(g));
		return (g.place.number == ERX_FILE_PLACE_CWD || (g.place.number == ERX_FILE_PLACE_AT && g.place.u.at.f1 != 0));
	case ERX_FILE_OP_SETATTR:
		memcpy(&s, r->head, sizeof(s));
		return (s.place.number == ERX_FILE_PLACE_CWD || (s.place.number == ERX_FILE_PLACE_AT && s.place.u.at.f1 != 0));
	default:
		return (false);
	}
}

/* Whether r is a program's call by name, which by_name answers. */
static bool
named_call(const erx_file_record_t *r)
{
	switch (r->op->number) {
	case ERX_FILE_OP_MKDIR:
	case ERX_FILE_OP_UNLINK:
	case ERX_FILE_OP_RENAME:
	case ERX_FILE_OP_LINK:
	case ERX_FILE_OP_SYMLINK:
	case ERX_FILE_OP_READLINK:
	case ERX_FILE_OP_ACCESS:
		return (true);
	case ERX_FILE_OP_SETATTR:
		return (by_path(r));
	default:
		return (false);
	}
}

/*
 * The step's answer to a program's record, in a: a stat, an open, a chdir
 * (fchdir's too) and each call by name (by_name) of a path resolved over the image's table,
 * answered or resent, a chdir's working directory and a readlink's text
 * in slot; an fstat, a read, a
 * write, a readdir, an lseek, an fsync, a setattr (fchmod, ftruncate, futimens) and a
 * close of an open of the image's table on /tmp's tree,
 * the bytes in slot, the record's data slot.  A number the image's table does
 * not hold answers EBADF, but a number of generation 0, which no open of
 * the core has, is a handler's, which liberx sends only in fstat's record:
 * it goes on to the image's owner, the handler
 * (docs/design-file-requests.md, "The handler's places").  An owner's
 * description answers ENOTSUP until the step carries records to its owner.
 * False, the record handed on, for a handler's number and any other record;
 * or false with *lack when the tree lacks pages, nothing changed.
 */
bool
erx_file_desc_answer(erx_file_core_t *c, uint32_t image, const erx_file_record_t *r, uint8_t *slot, int64_t now,
    erx_file_answer_t *a, uint32_t *lack)
{
	const uint64_t label = erx_file_caller_label(c, image);
	const uint64_t named = open_named(r);
	const image_open_t *o = named != 0 ? open_of(c, label, named) : NULL;
	description_t *d = NULL;
	erx_tmp_request_t q = { .op = ERX_TMP_GETATTR };
	erx_tmp_reply_t t;
	uint64_t dev = 0, open = 0, count = 0, at = 0;
	uint32_t text_len = 0;
	int32_t status = 0;

	*lack = 0;
	if (r->op->number == ERX_FILE_OP_GETATTR && by_path(r)) {
		status = stat_path(c, &c->image[image], r, &t.attr, &dev, lack);
	} else if (r->op->number == ERX_FILE_OP_OPEN) {
		status = open_path(c, image, r, now, &open, lack);
	} else if (r->op->number == ERX_FILE_OP_CHDIR) {
		status = chdir_path(c, &c->image[image], r, slot, &text_len, lack);
	} else if (named_call(r)) {
		status = by_name(c, &c->image[image], r, slot, now, &t, &text_len, lack);
	} else if (named == 0) {
		return (false);
	} else if (o == NULL && named >> 32 == 0) {
		/* A handler's 16-bit number has generation 0, which no open of the core has: fstat's, the handler's own. */
		return (false);
	} else if (o == NULL) {
		status = EBADF;
	} else if ((d = description_of(c, o))->kind == DESCRIPTION_OWNER) {
		/* An owner's open: its records go to the owner it names, which the step does not carry yet, never to the handler. */
		status = ENOTSUP;
	} else if (r->op->number == ERX_FILE_OP_READDIR) {
		status = listing(c, &c->image[image], d, r, slot, now, &count, lack);
	} else if (d->kind == DESCRIPTION_RELEASE) {
		status = release_call(c, o, d, r, slot, now, &t.attr, &dev, &count, &at, lack);
	} else if (r->op->number == ERX_FILE_OP_CLOSE) {
		open_end(c, (uint32_t)(o - c->image_open), now);
	} else if (r->op->number == ERX_FILE_OP_READ || r->op->number == ERX_FILE_OP_WRITE) {
		status = io_open(c, d, r, slot, now, &count, &at, lack);
	} else if (r->op->number == ERX_FILE_OP_SEEK) {
		status = seek_open(c, d, r, now, &at, lack);
	} else if (r->op->number == ERX_FILE_OP_SETATTR) {
		status = setattr_open(c, d, r, now, lack);
	} else if (r->op->number == ERX_FILE_OP_FSYNC) {
		/* /tmp's tree is memory: its bytes are as durable as they will be once written. */
		status = 0;
	} else {
		q.u.node.ino = d->file.tmp.ino;
		status = tree_step(c, &q, now, &t, lack);
		dev = d->dev;
	}
	/* Either short step changed nothing: pages the reserve lacks, or a release file's check, in c->check. */
	if (status == SHORT || status == UNCHECKED)
		return (false);
	*lack = 0;
	status = status == RESEND ? ERX_FILE_STATUS_RESEND : status;
	memset(a, 0, sizeof(*a));
	a->size = (uint16_t)erx_file_reply_head_size(r, status);
	if (status != 0) {
		memcpy(a->head, &status, sizeof(status));
		return (true);
	}
	switch (r->op->number) {
	case ERX_FILE_OP_GETATTR:
		attr_reply(&t.attr, dev, a->head);
		break;
	case ERX_FILE_OP_OPEN:
		reply_set(a, offsetof(erx_file_open_reply_t, open), &open, sizeof(open));
		break;
	case ERX_FILE_OP_READ:
		reply_set(a, offsetof(erx_file_read_reply_t, data), &(uint32_t){ (uint32_t)count }, sizeof(uint32_t));
		break;
	case ERX_FILE_OP_WRITE:
		reply_set(a, offsetof(erx_file_write_reply_t, count), &(uint32_t){ (uint32_t)count }, sizeof(uint32_t));
		reply_set(a, offsetof(erx_file_write_reply_t, at), &at, sizeof(at));
		break;
	case ERX_FILE_OP_SEEK:
		reply_set(a, offsetof(erx_file_seek_reply_t, offset), &at, sizeof(at));
		break;
	case ERX_FILE_OP_READDIR:
		reply_set(a, offsetof(erx_file_readdir_reply_t, entries), &(uint32_t){ (uint32_t)count },
		    sizeof(uint32_t));
		break;
	case ERX_FILE_OP_CHDIR:
		reply_set(a, offsetof(erx_file_chdir_reply_t, path), &text_len, sizeof(text_len));
		break;
	case ERX_FILE_OP_READLINK:
		reply_set(a, offsetof(erx_file_readlink_reply_t, target), &text_len, sizeof(text_len));
		break;
	case ERX_FILE_OP_MKDIR:
		qid_set(a, offsetof(erx_file_mkdir_reply_t, qid), &t.qid);
		break;
	case ERX_FILE_OP_SYMLINK:
		qid_set(a, offsetof(erx_file_symlink_reply_t, qid), &t.qid);
		break;
	default:
		break;
	}
	return (true);
}

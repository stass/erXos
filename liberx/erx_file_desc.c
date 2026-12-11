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
	return (erx_file_caller_live(c, label) < c->images);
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

/* Whether one more open fits. */
static bool
open_room(const erx_file_core_t *c)
{
	return (c->open_fresh < c->opens || c->open_free_head != ROW_NONE);
}

/*
 * Whether one more description fits: a description in use has a share, or
 * waits on the hand-on queue with its owner open's close, so a free open
 * row does not promise a free description.
 */
static bool
description_room(const erx_file_core_t *c)
{
	return (c->description_fresh < c->opens || c->description_free != ROW_NONE);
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

/* A new open of label naming description d, open_room having seen a row: its number. */
static uint64_t
open_take(erx_file_core_t *c, uint64_t label, uint32_t d)
{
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
	return ((uint64_t)c->image_open[i].generation << 32 | i);
}

/* Frees open row i behind the longest free, or retires it at its last generation. */
static void
open_free(erx_file_core_t *c, uint32_t i)
{
	image_open_t *o = &c->image_open[i];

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

/* A new description with no share, description_room having seen room for it. */
static uint32_t
description_take(erx_file_core_t *c, description_kind_t kind, enum erx_tmp_access access, erx_file_entry_t entry)
{
	uint32_t d;

	if (c->description_free != ROW_NONE) {
		d = c->description_free;
		c->description_free = c->description[d].next;
	} else {
		d = c->description_fresh++;
	}
	c->description[d] = (description_t){ .kind = (uint8_t)kind, .access = (uint8_t)access,
	    .authority = (uint8_t)entry.rights, .dev = entry.dev, .next = ROW_NONE };
	return (d);
}

static void
description_free(erx_file_core_t *c, uint32_t dn)
{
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
 * Ends open row i: a description no other open shares ends with it, its
 * node's handle clunked, or its owner open's close queued for its owner.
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
	q.u.clunk.handle = d->file.tmp.handle;
	/* A clunk takes no page, and the handle is this description's alone. */
	(void)tree_step(c, &q, now, &r, &lack);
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
	if (!open_room(c) || !description_room(c))
		return (EMFILE);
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
		const uint32_t d = description_take(c, DESCRIPTION_TMP, access, entry);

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

	memset(a, 0, sizeof(*a));
	return (erx_file_leave(c, answered(tmp_open(c, label, names, access, options, mode, entry, now, a, &lack),
	    lack, a)));
}

/*
 * The description of the open number owner's answer made: its authority is
 * the entry's rights, narrowed, never a grant row of this core, which a
 * session's core has none of.  A description refused once its row is taken
 * (the image ended, a write through an entry that is not rw, no open row)
 * queues the open's close as a last share's does; an owner that ended has
 * ended its open with it.
 */
erx_file_effects_t
erx_file_desc_owner(erx_file_core_t *c, uint64_t label, uint32_t owner, uint64_t number, enum erx_tmp_access access,
    erx_file_entry_t entry, erx_file_tmp_answer_t *a)
{
	uint32_t d;
	int error = 0;

	memset(a, 0, sizeof(*a));
	if (!erx_file_owner_live(c, owner))
		return (erx_file_leave(c, answered(EIO, 0, a)));
	if (!description_room(c))
		return (erx_file_leave(c, answered(EMFILE, 0, a)));
	d = description_take(c, DESCRIPTION_OWNER, access, entry);
	c->description[d].file.owner.owner = owner;
	c->description[d].file.owner.number = number;
	if (!image_live(c, label))
		error = EBADF;
	else if (entry.rights != ERX_FILE_RW && (access & ERX_TMP_WRITE) != 0)
		error = EROFS;
	else if (!open_room(c))
		error = EMFILE;
	if (error == 0)
		a->open = open_take(c, label, d);
	else
		owner_close(c, d);
	return (erx_file_leave(c, answered(error, 0, a)));
}

/* A spawn, a fork or a passed descriptor: to_label's new open shares the description, its offset and authority. */
erx_file_effects_t
erx_file_open_share(erx_file_core_t *c, uint64_t label, uint64_t open, uint64_t to_label, erx_file_tmp_answer_t *a)
{
	const image_open_t *from = open_of(c, label, open);
	int error = 0;

	memset(a, 0, sizeof(*a));
	if (from == NULL || !image_live(c, to_label))
		error = EBADF;
	else if (!open_room(c))
		error = EMFILE;
	else
		a->open = open_take(c, to_label, from->description);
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

/* fstat: a node of /tmp's tree is answered here, from the tree, never from a value kept; an owner's open is carried. */
erx_file_effects_t
erx_file_open_getattr(erx_file_core_t *c, uint64_t label, uint64_t open, int64_t now, erx_file_tmp_answer_t *a)
{
	erx_tmp_request_t q = { .op = ERX_TMP_GETATTR };
	const description_t *d;
	erx_tmp_reply_t r;
	uint32_t lack = 0;
	int error;

	memset(a, 0, sizeof(*a));
	if ((error = reach(c, label, open, &d, a)) == 0 && d->kind == DESCRIPTION_TMP) {
		q.u.node.ino = d->file.tmp.ino;
		if ((error = tree_step(c, &q, now, &r, &lack)) == 0)
			a->attr = r.attr;
	}
	return (erx_file_leave(c, answered(error, lack, a)));
}

/* fchmod, ftruncate and a change of times through a description need rw in its authority, whatever its access mode. */
erx_file_effects_t
erx_file_open_setattr(erx_file_core_t *c, uint64_t label, uint64_t open, const erx_tmp_changes_t *changes,
    int64_t now, erx_file_tmp_answer_t *a)
{
	erx_tmp_request_t q = { .op = ERX_TMP_SETATTR };
	const description_t *d;
	erx_tmp_reply_t r;
	uint32_t lack = 0;
	int error;

	memset(a, 0, sizeof(*a));
	if ((error = reach(c, label, open, &d, a)) == 0 && d->authority != ERX_FILE_RW) {
		error = EROFS;
		a->carry = false;
	} else if (error == 0 && d->kind == DESCRIPTION_TMP) {
		q.u.setattr.via_handle = true;
		q.u.setattr.handle = d->file.tmp.handle;
		q.u.setattr.changes = *changes;
		error = tree_step(c, &q, now, &r, &lack);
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

erx_file_effects_t
erx_file_tmp_unlink(erx_file_core_t *c, uint64_t label, erx_ns_names_t names, enum erx_tmp_unlink kind,
    erx_file_rights_t rights, int64_t now, erx_file_tmp_answer_t *a)
{
	erx_tmp_request_t q = { .op = ERX_TMP_UNLINK };
	erx_tmp_reply_t r;
	uint32_t lack = 0;
	int error;

	memset(a, 0, sizeof(*a));
	if (!image_live(c, label)) {
		error = EBADF;
	} else if (rights != ERX_FILE_RW) {
		error = EROFS;
	} else if (names.len == 0 || kind == ERX_TMP_UNLINK_NODE) {
		error = EINVAL;
	} else {
		const size_t parent = split(names, &q.u.unlink.name);

		q.u.unlink.kind = kind;
		if ((error = look_up(c, names.text, parent, now, &q.u.unlink.dir, &lack)) == 0)
			error = tree_step(c, &q, now, &r, &lack);
	}
	return (erx_file_leave(c, answered(error, lack, a)));
}

/* mkdir by names: the directory's parent looked up, its last name made. */
erx_file_effects_t
erx_file_tmp_mkdir(erx_file_core_t *c, uint64_t label, erx_ns_names_t names, uint32_t mode, erx_file_rights_t rights,
    int64_t now, erx_file_tmp_answer_t *a)
{
	erx_tmp_request_t q = { .op = ERX_TMP_MAKE };
	erx_tmp_reply_t r;
	uint32_t lack = 0;
	int error;

	memset(a, 0, sizeof(*a));
	if (!image_live(c, label)) {
		error = EBADF;
	} else if (rights != ERX_FILE_RW) {
		error = EROFS;
	} else if (names.len == 0) {
		error = EEXIST;
	} else {
		const size_t parent = split(names, &q.u.make.name);

		q.u.make.what = ERX_TMP_MAKE_DIRECTORY;
		q.u.make.mode = mode;
		if ((error = look_up(c, names.text, parent, now, &q.u.make.dir, &lack)) == 0)
			error = tree_step(c, &q, now, &r, &lack);
	}
	return (erx_file_leave(c, answered(error, lack, a)));
}

/* rename by names, within the tree: both parents looked up, the tree moving the one name to the other. */
erx_file_effects_t
erx_file_tmp_rename(erx_file_core_t *c, uint64_t label, erx_ns_names_t from, erx_ns_names_t to,
    erx_file_rights_t rights, int64_t now, erx_file_tmp_answer_t *a)
{
	erx_tmp_request_t q = { .op = ERX_TMP_RENAME };
	erx_tmp_reply_t r;
	uint32_t lack = 0;
	int error;

	memset(a, 0, sizeof(*a));
	if (!image_live(c, label)) {
		error = EBADF;
	} else if (rights != ERX_FILE_RW) {
		error = EROFS;
	} else if (from.len == 0 || to.len == 0) {
		error = EBUSY;
	} else {
		const size_t from_parent = split(from, &q.u.rename.name);
		const size_t to_parent = split(to, &q.u.rename.new_name);

		if ((error = look_up(c, from.text, from_parent, now, &q.u.rename.dir, &lack)) == 0 &&
		    (error = look_up(c, to.text, to_parent, now, &q.u.rename.new_dir, &lack)) == 0)
			error = tree_step(c, &q, now, &r, &lack);
	}
	return (erx_file_leave(c, answered(error, lack, a)));
}

/* readlink by names, the link they lead to not followed: its text copied into out, ERX_PATH_MAX bytes. */
erx_file_effects_t
erx_file_tmp_readlink(erx_file_core_t *c, uint64_t label, erx_ns_names_t names, char *out, int64_t now,
    erx_file_tmp_answer_t *a)
{
	erx_tmp_request_t q = { .op = ERX_TMP_READLINK };
	erx_tmp_reply_t r;
	uint32_t lack = 0;
	int error;

	memset(a, 0, sizeof(*a));
	if (!image_live(c, label))
		error = EBADF;
	else if ((error = look_up(c, names.text, names.len, now, &q.u.node.ino, &lack)) == 0 &&
	    (error = tree_step(c, &q, now, &r, &lack)) == 0 && r.text.len > ERX_PATH_MAX)
		error = ENAMETOOLONG;
	if (error == 0) {
		memcpy(out, r.text.p, r.text.len);
		a->count = r.text.len;
	}
	return (erx_file_leave(c, answered(error, lack, a)));
}

/*
 * chmod, truncate or a change of times by names, the node they lead to not
 * followed, with no open: the owner changes a mode whatever bits it has, as
 * chmod(2) lets the owner, and the tree holds a size to the owner's write bit.
 */
erx_file_effects_t
erx_file_tmp_setattr(erx_file_core_t *c, uint64_t label, erx_ns_names_t names, const erx_tmp_changes_t *changes,
    erx_file_rights_t rights, int64_t now, erx_file_tmp_answer_t *a)
{
	erx_tmp_request_t q = { .op = ERX_TMP_SETATTR };
	erx_tmp_reply_t r;
	uint32_t lack = 0;
	int error;

	memset(a, 0, sizeof(*a));
	q.u.setattr.changes = *changes;
	if (!image_live(c, label))
		error = EBADF;
	else if (rights != ERX_FILE_RW)
		error = EROFS;
	else if ((error = look_up(c, names.text, names.len, now, &q.u.setattr.ino, &lack)) == 0)
		error = tree_step(c, &q, now, &r, &lack);
	return (erx_file_leave(c, answered(error, lack, a)));
}

/*
 * The mode of a symbolic link: ACCESSPERMS less the session's umask, 022, as
 * kern_symlinkat makes one and as erx_core_file makes a directory.
 */
#define	SYMLINK_MODE	0755u

/* symlink by names: the link's parent looked up, its last name made a link holding text, which the tree checks. */
erx_file_effects_t
erx_file_tmp_symlink(erx_file_core_t *c, uint64_t label, erx_ns_names_t names, erx_tmp_bytes_t text,
    erx_file_rights_t rights, int64_t now, erx_file_tmp_answer_t *a)
{
	erx_tmp_request_t q = { .op = ERX_TMP_MAKE };
	erx_tmp_reply_t r;
	uint32_t lack = 0;
	int error;

	memset(a, 0, sizeof(*a));
	if (!image_live(c, label)) {
		error = EBADF;
	} else if (rights != ERX_FILE_RW) {
		error = EROFS;
	} else if (names.len == 0) {
		error = EEXIST;
	} else {
		const size_t parent = split(names, &q.u.make.name);

		q.u.make.what = ERX_TMP_MAKE_SYMLINK;
		q.u.make.mode = SYMLINK_MODE;
		q.u.make.text = text;
		if ((error = look_up(c, names.text, parent, now, &q.u.make.dir, &lack)) == 0)
			error = tree_step(c, &q, now, &r, &lack);
	}
	return (erx_file_leave(c, answered(error, lack, a)));
}

/*
 * link by names: the node from leads to, no link followed, named again at to;
 * from is looked up first, as kern_linkat does, and the tree refuses a
 * directory with EPERM.
 */
erx_file_effects_t
erx_file_tmp_link(erx_file_core_t *c, uint64_t label, erx_ns_names_t from, erx_ns_names_t to,
    erx_file_rights_t rights, int64_t now, erx_file_tmp_answer_t *a)
{
	erx_tmp_request_t q = { .op = ERX_TMP_MAKE };
	erx_tmp_reply_t r;
	uint32_t lack = 0;
	int error;

	memset(a, 0, sizeof(*a));
	if (!image_live(c, label)) {
		error = EBADF;
	} else if (rights != ERX_FILE_RW) {
		error = EROFS;
	} else if ((error = look_up(c, from.text, from.len, now, &q.u.make.target, &lack)) == 0) {
		const size_t parent = split(to, &q.u.make.name);

		q.u.make.what = ERX_TMP_MAKE_LINK;
		if (to.len == 0)
			error = EEXIST;
		else if ((error = look_up(c, to.text, parent, now, &q.u.make.dir, &lack)) == 0)
			error = tree_step(c, &q, now, &r, &lack);
	}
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
		if ((error = tree_step(c, &q, now, &r, &lack)) == 0)
			a->count = r.count;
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
static void
attr_reply(const erx_tmp_attr_t *t, uint64_t dev, void *head)
{
	static const uint32_t type[] = { [ERX_TMP_FILE] = S_IFREG, [ERX_TMP_DIRECTORY] = S_IFDIR,
	    [ERX_TMP_SYMLINK] = S_IFLNK };
	static const uint8_t qid_type[] = { [ERX_TMP_FILE] = 0, [ERX_TMP_DIRECTORY] = ERX_P9_QTDIR,
	    [ERX_TMP_SYMLINK] = ERX_P9_QTSYMLINK };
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
#define	ELSEWHERE	(-2)
_Static_assert(ELSEWHERE != SHORT, "elsewhere is no short step");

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
 * Walks names from the tree's root as the resolver asks a walk: the kind of
 * each name until the first that is no directory, and in reply->end the
 * errno the walk stopped with.  0, or SHORT should the tree want a page.
 */
static int
walk(erx_file_core_t *c, erx_ns_names_t names, uint8_t kinds[WALK_NAMES_MAX], erx_resolve_reply_t *reply,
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

/* The count of plain names in names. */
static size_t
names_in(erx_ns_names_t names)
{
	size_t n = names.len > 0 ? 1 : 0;

	for (size_t i = 0; i < names.len; i++)
		n += names.text[i] == '/' ? 1 : 0;
	return (n);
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

/*
 * Resolves len bytes of path from the image's working directory over its
 * table, for a look-up that follows the last link when follow, performing
 * each walk and link read on /tmp's tree: 0 with the target's names on the
 * tree in *target and its entry in *entry; an errno the core answers; SHORT;
 * or ELSEWHERE.  The core answers only a resolution that stands on entries
 * of its own tree throughout: any other entry, the empty root, and an error
 * no walk or link read of the core's tree gave, a name no entry places among
 * them, is ELSEWHERE, so the core never answers ENOENT for a name the
 * handler's table may place (docs/design-file-requests.md, "The handler's
 * places").
 */
static int
resolve(erx_file_core_t *c, const image_t *im, const char *path, size_t len, bool follow, erx_ns_names_t *target,
    size_t *entry, uint32_t *lack)
{
	const erx_file_ns_t *ns = im->ns;
	uint8_t kinds[WALK_NAMES_MAX];
	erx_resolve_action_t action;
	erx_resolve_reply_t reply;
	erx_ns_names_t names;
	int given = 0;	/* the errno the last walk or link read of the tree ended with */

	erx_resolve_start(&c->resolve, &ns->table, (erx_ns_names_t){ im->cwd, im->cwd_len }, path, len,
	    ERX_RESOLVE_LOOKUP, follow ? ERX_RESOLVE_FOLLOW : 0, &action);
	for (;;) {
		switch (action.step) {
		case ERX_RESOLVE_ERROR:
			return (action.error == given || (action.error != ENOENT && action.error != EROFS) ?
			    action.error : ELSEWHERE);
		case ERX_RESOLVE_WALK:
		case ERX_RESOLVE_READ_LINK:
		case ERX_RESOLVE_TARGET:
			break;
		case ERX_RESOLVE_PARENT:
		case ERX_RESOLVE_TOP:
		case ERX_RESOLVE_EMPTY_ROOT:
			return (ELSEWHERE);
		}
		if (ns->providers[action.entry].kind != ERX_FILE_PROVIDER_TREE || c->tmp == NULL)
			return (ELSEWHERE);
		if (!joined(c, action.root, action.names, &names))
			return (ENAMETOOLONG);
		if (action.step == ERX_RESOLVE_READ_LINK) {
			if ((given = read_link(c, names, &action, lack)) == SHORT)
				return (SHORT);
			continue;
		}
		if (walk(c, names, kinds, &reply, lack) == SHORT)
			return (SHORT);
		/* A target the walk reached whole, and not at a link the look-up follows, is the place. */
		if (action.step == ERX_RESOLVE_TARGET && reply.end == 0 && reply.count == names_in(names) &&
		    (reply.count == 0 || kinds[reply.count - 1] != ERX_RESOLVE_LINK || !follow)) {
			*target = names;
			*entry = action.entry;
			return (0);
		}
		given = reply.end;
		erx_resolve_walked(&c->resolve, &reply, &action);
	}
}

/*
 * A stat by path, from the image's working directory or from "/", resolved
 * over its table: 0 with the node's attributes and the entry's dev, an
 * errno, SHORT or ELSEWHERE.  A place from an open, or a path from one,
 * the core does not resolve in its step: ELSEWHERE.
 */
static int
stat_path(erx_file_core_t *c, const image_t *im, const erx_file_record_t *r, erx_tmp_attr_t *attr, uint64_t *dev,
    uint32_t *lack)
{
	erx_tmp_request_t q = { .op = ERX_TMP_GETATTR };
	erx_file_getattr_head_t g;
	erx_ns_names_t target;
	erx_tmp_reply_t t;
	const erx_file_span_t *path;
	size_t entry;
	int error;

	memcpy(&g, r->head, sizeof(g));
	if (g.place.number != ERX_FILE_PLACE_CWD || r->tail.nspans < 1 || r->tail.copy == NULL)
		return (ELSEWHERE);
	path = &r->tail.span[0];
	if (path->copy == ERX_FILE_NOT_COPIED)
		return (ELSEWHERE);
	error = resolve(c, im, (const char *)r->tail.copy + path->copy, path->len,
	    g.place.u.cwd.f1 == ERX_FILE_LINK_FOLLOW, &target, &entry, lack);
	if (error != 0)
		return (error);
	if ((error = look_up(c, target.text, target.len, 0, &q.u.node.ino, lack)) != 0 ||
	    (error = tree_step(c, &q, 0, &t, lack)) != 0)
		return (error);
	*attr = t.attr;
	*dev = im->ns->providers[entry].entry.dev;
	return (0);
}

/* The image open a program's fstat or close names, an fstat's place being the open with no path; 0 for any other record. */
static uint64_t
open_named(const erx_file_record_t *r)
{
	erx_file_getattr_head_t g;
	erx_file_close_head_t k;

	switch (r->op->number) {
	case ERX_FILE_OP_GETATTR:
		memcpy(&g, r->head, sizeof(g));
		return (g.place.number == ERX_FILE_PLACE_AT && g.place.u.at.f1 == 0 ? g.place.u.at.f0 : 0);
	case ERX_FILE_OP_CLOSE:
		memcpy(&k, r->head, sizeof(k));
		return (k.open);
	default:
		return (0);
	}
}

/* Whether r is a program's stat by path: a getattr whose place is a path. */
static bool
by_path(const erx_file_record_t *r)
{
	erx_file_getattr_head_t g;

	if (r->op->number != ERX_FILE_OP_GETATTR)
		return (false);
	memcpy(&g, r->head, sizeof(g));
	return (g.place.number == ERX_FILE_PLACE_CWD || (g.place.number == ERX_FILE_PLACE_AT && g.place.u.at.f1 != 0));
}

bool
erx_file_desc_answer(erx_file_core_t *c, uint32_t image, const erx_file_record_t *r, erx_file_answer_t *a,
    uint32_t *lack)
{
	const uint64_t label = erx_file_caller_label(c, image);
	const image_open_t *o = open_named(r) != 0 ? open_of(c, label, open_named(r)) : NULL;
	const description_t *d = NULL;
	erx_tmp_request_t q = { .op = ERX_TMP_GETATTR };
	erx_tmp_reply_t t;
	uint64_t dev = 0;
	int32_t status = 0;

	*lack = 0;
	if (by_path(r)) {
		status = stat_path(c, &c->image[image], r, &t.attr, &dev, lack);
		if (status == SHORT)
			return (false);
		status = status == ELSEWHERE ? ERX_FILE_STATUS_ELSEWHERE : status;
	} else if (o == NULL || (d = description_of(c, o))->kind != DESCRIPTION_TMP) {
		return (false);
	} else if (r->op->number == ERX_FILE_OP_CLOSE) {
		open_end(c, (uint32_t)(o - c->image_open), 0);
	} else {
		/* A getattr takes no page of the reserve: a short answer would be the tree's fault, and fails. */
		q.u.node.ino = d->file.tmp.ino;
		status = tree_step(c, &q, 0, &t, lack);
		status = status == SHORT ? EIO : status;
		*lack = 0;
		dev = d->dev;
	}
	memset(a, 0, sizeof(*a));
	a->size = (uint16_t)erx_file_reply_head_size(r, status);
	if (status == 0 && r->op->number == ERX_FILE_OP_GETATTR)
		attr_reply(&t.attr, dev, a->head);
	else
		memcpy(a->head, &status, sizeof(status));
	return (true);
}

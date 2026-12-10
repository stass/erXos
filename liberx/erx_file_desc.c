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
 * tree's open record under its handle, or an owner open, a row of a grant's
 * open table, by that row's number.  A description lives while an open
 * names it.  At its last share a node's description clunks its handle,
 * which frees an unlinked node at its last open, and an owner open's
 * description ends the open by its end record (erx_file_open_end), which
 * carries the owner's word back as every owner open's end does.
 *
 * Each step decides whole under the caller's lock: its checks, then at most
 * one request of the tree that changes it, then the rows.  The core's
 * lookups set no walked mark and a request short of pages changes nothing,
 * and the rows are taken only once the tree has answered, so a short or
 * refused step leaves the rows and the tree as it found them.  Every step
 * leaves through erx_file_leave, whose effects carry a short step's lack
 * and the pages past the reserve's keep.
 */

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
answered(int error, uint32_t lack, desc_answer_t *a)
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

/*
 * Whether one more open fits.  Every description in use has a share, each
 * an open, so a free open row means a free description too.
 */
static bool
open_room(const erx_file_core_t *c)
{
	return (c->open_fresh < c->opens || c->open_free_head != ROW_NONE);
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

/* A new description with no share, open_room having seen room for it. */
static uint32_t
description_take(erx_file_core_t *c, description_kind_t kind, enum erx_tmp_access access, erx_file_rights_t rights)
{
	uint32_t d;

	if (c->description_free != ROW_NONE) {
		d = c->description_free;
		c->description_free = c->description[d].next;
	} else {
		d = c->description_fresh++;
	}
	c->description[d] = (description_t){ .kind = (uint8_t)kind, .access = (uint8_t)access,
	    .authority = (uint8_t)rights, .next = ROW_NONE };
	return (d);
}

/*
 * Ends open row i: a description no other open shares ends with it, its
 * node's handle clunked or its owner open ended by its end record.
 */
static void
open_end(erx_file_core_t *c, uint32_t i, int64_t now)
{
	const uint32_t dn = c->image_open[i].description;
	description_t *d = &c->description[dn];

	open_free(c, i);
	if (--d->shares > 0)
		return;
	if (d->kind == DESCRIPTION_TMP) {
		erx_tmp_request_t q = { .op = ERX_TMP_CLUNK, .u.clunk.handle = d->file.tmp.handle };
		erx_tmp_reply_t r;
		uint32_t lack;

		/* A clunk takes no page, and the handle is this description's alone. */
		(void)tree_step(c, &q, now, &r, &lack);
	} else {
		erx_file_open_end(c, d->file.open);
	}
	*d = (description_t){ .next = c->description_free };
	c->description_free = dn;
}

void
erx_file_image_opens_end(erx_file_core_t *c, uint64_t label)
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
    unsigned int options, uint32_t mode, erx_file_rights_t rights, int64_t now, desc_answer_t *a, uint32_t *lack)
{
	const bool create = (options & DESC_O_CREAT) != 0;
	const unsigned int tree_options = options & ~(DESC_O_CREAT | ERX_TMP_O_EXCL);
	erx_tmp_request_t q;
	erx_tmp_reply_t r;
	uint64_t ino;
	int error;

	if (!image_live(c, label))
		return (EBADF);
	if ((options & ~(ERX_TMP_O_ALL | DESC_O_CREAT)) != 0)
		return (EINVAL);
	if (rights != ERX_FILE_RW && ((access & ERX_TMP_WRITE) != 0 || (options & ERX_TMP_O_TRUNC) != 0))
		return (EROFS);
	if (!open_room(c))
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

		if (rights != ERX_FILE_RW)
			return (EROFS);
		if ((error = look_up(c, names.text, parent, now, &ino, lack)) != 0)
			return (error);
		q = (erx_tmp_request_t){ .op = ERX_TMP_MAKE, .u.make = { .dir = ino, .name = last,
		    .what = ERX_TMP_MAKE_FILE, .mode = mode, .access = access, .options = tree_options } };
	} else {
		return (error);
	}
	if ((error = tree_step(c, &q, now, &r, lack)) != 0)
		return (error);
	{
		const uint32_t d = description_take(c, DESCRIPTION_TMP, access, rights);

		c->description[d].file.tmp.handle = r.handle;
		c->description[d].file.tmp.ino = q.op == ERX_TMP_OPEN ? ino : r.ino;
		a->open = open_take(c, label, d);
	}
	return (0);
}

erx_file_effects_t
erx_file_tmp_open(erx_file_core_t *c, uint64_t label, erx_ns_names_t names, enum erx_tmp_access access,
    unsigned int options, uint32_t mode, erx_file_rights_t rights, int64_t now, desc_answer_t *a)
{
	uint32_t lack = 0;

	memset(a, 0, sizeof(*a));
	return (erx_file_leave(c, answered(tmp_open(c, label, names, access, options, mode, rights, now, a, &lack),
	    lack, a)));
}

/* The rights both a and b allow: the same, the one narrower than rw, or ro for rx beside rw's other. */
static erx_file_rights_t
narrower(erx_file_rights_t a, erx_file_rights_t b)
{
	return (a == b || b == ERX_FILE_RW ? a : a == ERX_FILE_RW ? b : ERX_FILE_RO);
}

/* The description's authority is the entry's rights narrowed by the grant the owner open was made through. */
erx_file_effects_t
erx_file_desc_owner(erx_file_core_t *c, uint64_t label, uint64_t owner_open, enum erx_tmp_access access,
    erx_file_rights_t rights, desc_answer_t *a)
{
	erx_file_rights_t grant = ERX_FILE_RO;
	int error = 0;

	memset(a, 0, sizeof(*a));
	if (!image_live(c, label) || erx_file_open_owner(c, owner_open, &grant) == ROW_NONE) {
		error = EBADF;
	} else if (narrower(rights, grant) != ERX_FILE_RW && (access & ERX_TMP_WRITE) != 0) {
		error = EROFS;
	} else if (!open_room(c)) {
		error = EMFILE;
	} else {
		const uint32_t d = description_take(c, DESCRIPTION_OWNER, access, narrower(rights, grant));

		c->description[d].file.open = owner_open;
		a->open = open_take(c, label, d);
	}
	return (erx_file_leave(c, answered(error, 0, a)));
}

/* A spawn, a fork or a passed descriptor: to_label's new open shares the description, its offset and authority. */
erx_file_effects_t
erx_file_open_share(erx_file_core_t *c, uint64_t label, uint64_t open, uint64_t to_label, desc_answer_t *a)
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
erx_file_open_close(erx_file_core_t *c, uint64_t label, uint64_t open, int64_t now, desc_answer_t *a)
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
 * answer.  An owner open that ended under the description, by its grant's
 * revoke or its owner's end, is one the server ended: EIO.
 */
static int
reach(erx_file_core_t *c, uint64_t label, uint64_t open, const description_t **d, desc_answer_t *a)
{
	const image_open_t *o = open_of(c, label, open);

	if (o == NULL)
		return (EBADF);
	*d = description_of(c, o);
	if ((*d)->kind == DESCRIPTION_OWNER) {
		erx_file_rights_t grant;

		a->owner = erx_file_open_owner(c, (*d)->file.open, &grant);
		if (a->owner == ROW_NONE)
			return (EIO);
		a->carry = true;
		a->owner_open = (*d)->file.open;
	}
	return (0);
}

/* fstat: a node of /tmp's tree is answered here, from the tree, never from a value kept; an owner's open is carried. */
erx_file_effects_t
erx_file_open_getattr(erx_file_core_t *c, uint64_t label, uint64_t open, int64_t now, desc_answer_t *a)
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
    int64_t now, desc_answer_t *a)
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
erx_file_tmp_getattr(erx_file_core_t *c, uint64_t label, erx_ns_names_t names, int64_t now, desc_answer_t *a)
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
    erx_file_rights_t rights, int64_t now, desc_answer_t *a)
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

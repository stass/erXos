/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * /tmp's tree (liberx/erx_tmp_tree.c) over hostile requests: names, link
 * texts, modes, offsets, counts, handles and inode numbers as a domain's
 * records would carry them.  The input's first byte picks the cap; then
 * each request is an operation byte and the bytes its fields take, read
 * through one cursor that answers 0 once the input runs out.  Nodes and
 * handles are named by an index into those earlier replies gave, or are
 * made up: a handle from a node's inode number or 0, which names no open.
 *
 * The target owns the reserve (include/erx/file_reserve.h).  It starts empty,
 * keeps up to ERX_TMP_KEEP pages between steps and is filled only when a
 * step answers short, with the pages it lacks, so a step that takes more
 * pages than it asked for soon finds none.  Checked after every step:
 * erx_tmp_tree_check finds nothing wrong, and a short answer lacked at
 * least a page and left the charges as they were.
 */

#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "erx/file_reserve.h"
#include "erx/tmp_tree.h"

int LLVMFuzzerTestOneInput(const uint8_t *, size_t);

#define KNOWN_MAX	64
#define STEPS_MAX	512

struct cursor {
	const uint8_t	*p;
	size_t		 left;
};

static const uint64_t caps[] = { 0, 900, 20000, 200000, 1u << 20 };
static const int64_t offsets[] = { 0, 1, 4095, 4096, 5000, 40000, -1,
	INT64_MAX - 8, INT64_MAX };
static const int64_t counts[] = { 0, 1, 100, 4096, 4097, 9000, 65536, 70000, -1 };
static const uint32_t modes[] = { 0755, 0644, 0700, 0, 07777, 0100, 0500, 0300 };
static uint8_t long_text[ERX_TMP_LINK_MAX + 1];
static const erx_tmp_bytes_t names[] = {
	{ (const uint8_t *)"a", 1 }, { (const uint8_t *)"b", 1 }, { (const uint8_t *)"c", 1 },
	{ (const uint8_t *)"..", 2 }, { (const uint8_t *)".", 1 }, { (const uint8_t *)"", 0 },
	{ (const uint8_t *)"x/y", 3 }, { (const uint8_t *)"a\0b", 3 },
	{ long_text, ERX_TMP_NAME_MAX }, { long_text, ERX_TMP_NAME_MAX + 1 },
};
static const erx_tmp_bytes_t texts[] = {
	{ (const uint8_t *)"t", 1 }, { (const uint8_t *)"", 0 }, { (const uint8_t *)"a\0b", 3 },
	{ long_text, ERX_TMP_LINK_MAX }, { long_text, ERX_TMP_LINK_MAX + 1 },
};

static uint8_t data[ERX_TMP_READ_MAX];
static uint8_t out[ERX_TMP_READ_MAX];
static erx_tmp_dirent_t dirents[8];
static uint64_t inos[KNOWN_MAX];
static erx_tmp_handle_t handles[KNOWN_MAX];
static size_t ninos, nhandles;

static void
fail(const char *why)
{
	fprintf(stderr, "tmp_tree_fuzz: %s\n", why);
	abort();
}

static uint8_t
next(struct cursor *c)
{
	if (c->left == 0)
		return 0;
	c->left--;
	return *c->p++;
}

#define PICK(c, table)	((table)[next(c) % (sizeof(table) / sizeof((table)[0]))])

static uint64_t
ino(struct cursor *c)
{
	uint8_t b = next(c);

	if (b < ninos)
		return inos[b];
	return b == 255 ? 0 : 999999;
}

static erx_tmp_handle_t
handle(struct cursor *c)
{
	uint8_t b = next(c);

	if (b < nhandles)
		return handles[b];
	return (erx_tmp_handle_t){ b == 255 ? 0 : inos[b % ninos] };
}

static erx_tmp_request_t
request(struct cursor *c)
{
	erx_tmp_request_t q = { .op = (enum erx_tmp_op)(next(c) % (ERX_TMP_LOOKUP + 2)) };

	switch (q.op) {
	case ERX_TMP_WALK:
	case ERX_TMP_LOOKUP:
		q.u.walk.dir = ino(c);
		q.u.walk.name = PICK(c, names);
		break;
	case ERX_TMP_FORGET:
	case ERX_TMP_GETATTR:
	case ERX_TMP_HOLD:
	case ERX_TMP_READLINK:
		q.u.node.ino = ino(c);
		break;
	case ERX_TMP_OPEN:
		q.u.open.ino = ino(c);
		q.u.open.access = (enum erx_tmp_access)(next(c) & 3);
		q.u.open.options = next(c) & 0x1f;
		break;
	case ERX_TMP_MAKE:
		q.u.make.what = (enum erx_tmp_make)(next(c) % 5);
		q.u.make.dir = ino(c);
		q.u.make.name = PICK(c, names);
		q.u.make.mode = PICK(c, modes);
		q.u.make.access = (enum erx_tmp_access)(next(c) & 3);
		q.u.make.options = next(c) & 0x1f;
		q.u.make.text = PICK(c, texts);
		q.u.make.target = ino(c);
		break;
	case ERX_TMP_READ_OP:
		q.u.read.handle = handle(c);
		q.u.read.offset = PICK(c, offsets);
		q.u.read.count = PICK(c, counts);
		q.u.read.out = out;
		break;
	case ERX_TMP_WRITE_OP:
		q.u.write.handle = handle(c);
		q.u.write.offset = PICK(c, offsets);
		q.u.write.data.len = (size_t)(PICK(c, counts) & (int64_t)0xffff);
		memset(data, next(c), q.u.write.data.len);
		q.u.write.data.p = data;
		break;
	case ERX_TMP_READDIR:
		q.u.readdir.handle = handle(c);
		q.u.readdir.offset = (int64_t)(next(c) % 6) - 1;
		q.u.readdir.max = (int64_t)(next(c) % 9) - 1;
		q.u.readdir.out = dirents;
		break;
	case ERX_TMP_SETATTR:
		q.u.setattr.via_handle = (next(c) & 1) != 0;
		q.u.setattr.handle = handle(c);
		q.u.setattr.ino = ino(c);
		q.u.setattr.changes.set = next(c);
		q.u.setattr.changes.mode = PICK(c, modes);
		q.u.setattr.changes.size = PICK(c, offsets);
		q.u.setattr.changes.uid = next(c) & 1;
		q.u.setattr.changes.atime = (int64_t)next(c);
		break;
	case ERX_TMP_UNLINK:
		q.u.unlink.dir = ino(c);
		q.u.unlink.name = PICK(c, names);
		q.u.unlink.kind = (enum erx_tmp_unlink)(next(c) % 4);
		q.u.unlink.ino = ino(c);
		break;
	case ERX_TMP_RENAME:
		q.u.rename.dir = ino(c);
		q.u.rename.name = PICK(c, names);
		q.u.rename.new_dir = ino(c);
		q.u.rename.new_name = PICK(c, names);
		break;
	case ERX_TMP_FSYNC:
	case ERX_TMP_CLUNK:
		q.u.clunk.handle = handle(c);
		break;
	case ERX_TMP_STATFS:
		break;
	}
	return q;
}

static void
learn(const erx_tmp_request_t *q, const erx_tmp_reply_t *r)
{
	if (r->error != 0)
		return;
	if ((q->op == ERX_TMP_WALK || q->op == ERX_TMP_MAKE) && ninos < KNOWN_MAX)
		inos[ninos++] = r->ino;
	if ((q->op == ERX_TMP_OPEN || q->op == ERX_TMP_HOLD ||
	    (q->op == ERX_TMP_MAKE && q->u.make.what == ERX_TMP_MAKE_FILE)) &&
	    nhandles < KNOWN_MAX)
		handles[nhandles++] = r->handle;
}

int
LLVMFuzzerTestOneInput(const uint8_t *input, size_t size)
{
	struct cursor c = { input, size };
	erx_tmp_tree_t *t;
	erx_tmp_request_t q;
	erx_tmp_reply_t r;
	const char *problem;
	uint64_t held, stamp = 1;
	uint32_t lack, k;
	erx_file_reserve_t reserve;
	void *tree_page, *page;
	erx_file_spare_t spare;

	memset(long_text, 't', sizeof(long_text));
	if ((tree_page = aligned_alloc(ERX_TMP_PAGE, ERX_TMP_PAGE)) == NULL)
		return 0;
	t = erx_tmp_tree_new(tree_page, PICK(&c, caps), 1, 1);
	erx_file_reserve_init(&reserve, ERX_TMP_KEEP);
	inos[0] = 1;
	ninos = 1;
	nhandles = 0;
	for (k = 0; k < STEPS_MAX && c.left > 0; k++) {
		q = request(&c);
		stamp++;
		held = erx_tmp_tree_held(t);
		while (erx_tmp_step(t, &reserve, &q, stamp, (int64_t)stamp, &r, &lack) == ERX_TMP_SHORT) {
			if (lack == 0 || erx_tmp_tree_held(t) != held)
				fail("a short answer lacked nothing or changed the charges");
			if ((problem = erx_tmp_tree_check(t)) != NULL)
				fail(problem);
			for (; lack > 0; lack--) {
				if ((page = aligned_alloc(ERX_TMP_PAGE, ERX_TMP_PAGE)) == NULL)
					fail("out of memory");
				erx_file_reserve_give(&reserve, page);
			}
		}
		if ((problem = erx_tmp_tree_check(t)) != NULL)
			fail(problem);
		learn(&q, &r);
		for (spare = erx_file_reserve_spare(&reserve); (page = erx_file_reserve_next(&spare)) != NULL;)
			free(page);
	}
	erx_tmp_tree_end(t, &reserve);
	for (spare = erx_file_reserve_end(&reserve); (page = erx_file_reserve_next(&spare)) != NULL;)
		free(page);
	free(tree_page);
	return 0;
}

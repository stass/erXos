/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The file core's gate input and owners' replies (liberx/erx_file_core.c):
 * a run of events over a core of two images, each of its own owner, each
 * event a kind byte, a 16-bit length and that many bytes.  Kind 0 steps the
 * bytes as a message of image 0, a call word and a head (kind 4 of image 1,
 * whose area is its own), kind 1 writes them into image 0's data slot 0,
 * kind 2 hands them to the core as a reply to the last record carried, the
 * first two bytes its head's length (kind 5 in one piece), kind 3 ends image
 * 0 and starts it again under its owner, and kind 6 ends an owner while its
 * image lives and starts a new one in its place.  A reply's or an owner's
 * end's owner is the first for a kind below 7 and the second for one above
 * (kind / 7 odd), so a reply comes from an image's own owner, the other
 * image's, or one that ended.  Kinds NAMED_KIND and up are a program's calls by
 * name through the gate (fuzz_named), over a namespace that narrows /tmp's
 * tree with each right (NS_TEXT).  The core must answer each step with a head
 * that fits a reply and a tag inside its table, and never touch memory
 * outside the core and the areas it was handed.
 */

#include <stdatomic.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#include <erx/file_core.h>
#include <erx/resolve.h>
#include <erx/tmp_tree.h>

#include "erx_file_core_impl.h"

int LLVMFuzzerTestOneInput(const uint8_t *, size_t);

#define	IMAGES	2
#define	OWNERS	2

#define	OPENS	8
/* The bytes of an event of kinds 8 to 15 before its names. */
#define	DESC_ARGS	4

/* Frees the pages of a list the core handed out. */
static void
pages_free(erx_file_spare_t spare)
{
	void *page;

	while ((page = erx_file_reserve_next(&spare)) != NULL)
		free(page);
}

/* Gives the core n zeroed pages. */
static void
pages_give(erx_file_core_t *core, uint32_t n)
{
	for (uint32_t i = 0; i < n; i++) {
		void *page;

		if (posix_memalign(&page, ERX_TMP_PAGE, ERX_TMP_PAGE) != 0)
			abort();
		memset(page, 0, ERX_TMP_PAGE);
		erx_file_give(core, page);
	}
}

/*
 * One description or /tmp step of kind 8 to 15 by image at, its open numbers
 * and flags from b's first bytes and /tmp's names from the rest: a step
 * short of pages is given them and run again, and the tree must keep its
 * invariants after each.
 */
static void
fuzz_desc(erx_file_core_t *core, const uint64_t label[2], unsigned int kind, const uint8_t *b, size_t len)
{
	const uint64_t at = label[b[0] % 2], to = label[b[0] / 2 % 2];
	const uint64_t open = b[1] % (OPENS + 2) == OPENS + 1 ? UINT64_MAX :
	    (uint64_t)(b[0] / 4 % 4) << 32 | (b[1] % (OPENS + 2));
	const enum erx_tmp_access access = (enum erx_tmp_access)(b[1] % 4);
	const erx_file_rights_t rights = (erx_file_rights_t)(b[3] / 2 % 3 + 1);
	/* Owner b[2] % 4: the session, the two owners or one never started. */
	const erx_file_entry_t entry = { .rights = rights, .dev = b[3] };
	const erx_ns_names_t names = { (const char *)b + DESC_ARGS, len - DESC_ARGS };
	const unsigned int options = (b[2] & ERX_TMP_O_ALL) | ((b[3] & 1) != 0 ? ERX_FILE_O_CREAT : 0);
	erx_tmp_changes_t changes = { .set = b[2], .mode = (uint32_t)b[2] << 4 | b[3], .size = b[3] };
	erx_file_effects_t fx;
	erx_file_tmp_answer_t a;

	for (int round = 0; round < 2; round++) {
		switch (kind) {
		case 8:
			fx = erx_file_tmp_open(core, at, names, access, options, 0644, entry, 1, &a);
			break;
		case 9:
			fx = erx_file_desc_owner(core, at, b[2] % 4, open, access, entry, &a);
			break;
		case 10:
			fx = erx_file_open_share(core, at, open, to, &a);
			break;
		case 11:
			fx = erx_file_open_close(core, at, open, 1, &a);
			break;
		case 12:
			fx = erx_file_open_getattr(core, at, open, 1, &a);
			break;
		case 13:
			fx = erx_file_open_setattr(core, at, open, &changes, 1, &a);
			break;
		case 14:
			fx = erx_file_tmp_getattr(core, at, names, 1, &a);
			break;
		default:
			fx = erx_file_tmp_unlink(core, at, names, (enum erx_tmp_unlink)(b[2] % 3), rights, 1, &a);
			break;
		}
		pages_free(fx.spare);
		if ((fx.lack > 0 && (a.error != 0 || fx.ok)) || fx.lack > ERX_FILE_KEEP || fx.ok != (a.error == 0 && fx.lack == 0) ||
		    (a.error == 0 && fx.lack == 0 && (kind == 8 || kind == 10) && (uint32_t)a.open >= OPENS))
			abort();
		if (erx_tmp_tree_check(core->tmp) != NULL)
			abort();
		pages_give(core, fx.lack);
		if (fx.lack == 0)
			return;
	}
}

/*
 * The namespace both images start with: /tmp, the tree whole and rw, and the
 * tree's directory sub narrowed three times, rw at /w, read-only at /r and
 * rx at /e, beside a grant's /dev and the release slice at /rel, so a
 * program's calls by name reach the tree through entries of each right and
 * leave the core's entries too.
 */
static const char NS_TEXT[] = "6 1 2 0 3 tmp 0  1 2 0 1 w 3 sub 1 1 0 1 r 3 sub 1 3 0 1 e 3 sub 4 2 0 3 dev 0  2 1 0 3 rel 0  ";

/* The bytes of a call by name's event before its texts. */
#define	NAMED_ARGS	4
/* The first kind of a call by name; the calls are named below. */
#define	NAMED_KIND	0xf0

enum named_call { NAMED_MKDIR, NAMED_UNLINK, NAMED_RENAME, NAMED_LINK, NAMED_SYMLINK, NAMED_READLINK, NAMED_ACCESS,
	NAMED_SETATTR, NAMED_CHDIR, NAMED_CALLS };

/* Starts head, every byte zero, for op, its place a path of len bytes from the working directory. */
#define	NAMED(head, which, len, follow)	do {				\
	memset(&(head), 0, sizeof(head));					\
	(head).op = (which);							\
	(head).version = ERX_FILE_RECORD_VERSION;				\
	(head).place.number = ERX_FILE_PLACE_CWD;				\
	(head).place.u.cwd.f0 = (uint32_t)(len);				\
	(head).place.u.cwd.f1 = (follow) ? ERX_FILE_LINK_FOLLOW : ERX_FILE_LINK_NOFOLLOW;	\
} while (0)

/* Sets a rename's or a link's second place: a path of len bytes from the working directory, no link followed. */
#define	NAMED_TO(head, len)	do {					\
	(head).to.number = ERX_FILE_PLACE_CWD;					\
	(head).to.u.cwd.f0 = (uint32_t)(len);					\
	(head).to.u.cwd.f1 = ERX_FILE_LINK_NOFOLLOW;				\
} while (0)

/*
 * A program's call by name, kind NAMED_KIND and up, through the gate of
 * image b[0] % 2 as liberx sends one (liberx/program/file.c): the call
 * (kind - NAMED_KIND) % NAMED_CALLS, its link followed where b[0] & 2 asks,
 * a path of b[1] bytes and a second text of the rest (a rename's or a link's
 * new name, a symlink's target), both in the image's slot 0 as the record's
 * tail; a mode of b[2] and b[3]'s high half, a setattr's set of b[3]'s low
 * half and its size of b[2], and flags of b[2].  Its number is the one after
 * the last its slot's cell holds, as liberx numbers a record (a refused one
 * leaves the number unused).  The tree must keep its invariants
 * after every step, and a short step must change nothing: the tree holds
 * the pages it held, and the record runs again once given the pages it
 * lacked.
 */
static void
fuzz_named(erx_file_core_t *core, const uint64_t label[IMAGES], uint8_t *const slot[IMAGES], erx_file_cell_t *const cell[IMAGES],
    unsigned int kind, const uint8_t *b, size_t len)
{
	const unsigned int image = b[0] % 2;
	const bool follow = (b[0] & 2) != 0;
	const size_t texts = len - NAMED_ARGS < ERX_PROG_DATA_SLOT_BYTES ? len - NAMED_ARGS : ERX_PROG_DATA_SLOT_BYTES;
	const size_t first = b[1] < texts ? b[1] : texts, second = texts - first;
	const uint32_t mode = (uint32_t)b[2] << 4 | b[3] >> 4;
	union {
		erx_file_mkdir_head_t		mkdir;
		erx_file_unlink_head_t		unlink;
		erx_file_rename_head_t		rename;
		erx_file_link_head_t		link;
		erx_file_symlink_head_t		symlink;
		erx_file_readlink_head_t	readlink;
		erx_file_access_head_t		access;
		erx_file_setattr_head_t		setattr;
		erx_file_chdir_head_t		chdir;
	} h;
	uint8_t msg[sizeof(erx_file_call_word_t) + sizeof(h)];
	const erx_file_call_word_t w = { .sequence = (uint32_t)atomic_load_explicit(&cell[image]->sequence,
	    memory_order_relaxed) + 1, .slot = 0 };
	erx_file_effects_t fx;
	erx_file_answer_t a;
	uint64_t held;
	size_t size;

	switch ((kind - NAMED_KIND) % NAMED_CALLS) {
	case NAMED_MKDIR:
		size = sizeof(h.mkdir);
		NAMED(h.mkdir, ERX_FILE_OP_MKDIR, first, false);
		h.mkdir.mode = mode;
		h.mkdir.hold = b[2] & 1;
		break;
	case NAMED_UNLINK:
		size = sizeof(h.unlink);
		NAMED(h.unlink, ERX_FILE_OP_UNLINK, first, false);
		h.unlink.directory = b[2] & 1;
		break;
	case NAMED_RENAME:
		size = sizeof(h.rename);
		NAMED(h.rename, ERX_FILE_OP_RENAME, first, false);
		NAMED_TO(h.rename, second);
		break;
	case NAMED_LINK:
		size = sizeof(h.link);
		NAMED(h.link, ERX_FILE_OP_LINK, first, follow);
		NAMED_TO(h.link, second);
		break;
	case NAMED_SYMLINK:
		size = sizeof(h.symlink);
		NAMED(h.symlink, ERX_FILE_OP_SYMLINK, first, false);
		h.symlink.target = (uint32_t)second;
		break;
	case NAMED_READLINK:
		size = sizeof(h.readlink);
		NAMED(h.readlink, ERX_FILE_OP_READLINK, first, false);
		break;
	case NAMED_ACCESS:
		size = sizeof(h.access);
		NAMED(h.access, ERX_FILE_OP_ACCESS, first, follow);
		h.access.mode = b[2] & 7;
		break;
	case NAMED_SETATTR:
		size = sizeof(h.setattr);
		NAMED(h.setattr, ERX_FILE_OP_SETATTR, first, follow);
		/* A field the set does not name stays zero, as liberx leaves it. */
		h.setattr.set.present = b[3] & (ERX_FILE_SETATTR_SET_MODE | ERX_FILE_SETATTR_SET_SIZE);
		h.setattr.set.mode = (h.setattr.set.present & ERX_FILE_SETATTR_SET_MODE) != 0 ? mode : 0;
		h.setattr.set.size = (h.setattr.set.present & ERX_FILE_SETATTR_SET_SIZE) != 0 ? b[2] : 0;
		break;
	default:
		size = sizeof(h.chdir);
		NAMED(h.chdir, ERX_FILE_OP_CHDIR, first, true);
		break;
	}
	memcpy(slot[image], b + NAMED_ARGS, texts);
	memcpy(msg, &w, sizeof(w));
	memcpy(msg + sizeof(w), &h, size);
	for (int round = 0; round < 2; round++) {
		held = erx_tmp_tree_held(core->tmp);
		fx = erx_file_step(core, label[image], msg, sizeof(w) + size, 1, &a);
		pages_free(fx.spare);
		/* A short step answers nothing, so only a whole one has an answer to check. */
		if ((fx.lack == 0 && a.size > ERX_FILE_REPLY_HEAD_MAX) || fx.lack > ERX_FILE_KEEP ||
		    erx_tmp_tree_check(core->tmp) != NULL || (fx.lack > 0 && erx_tmp_tree_held(core->tmp) != held))
			abort();
		pages_give(core, fx.lack);
		if (fx.lack == 0)
			return;
	}
}

static erx_file_cell_t cells[2][ERX_PROG_DATA_SLOTS_MAX];
static _Alignas(8) uint8_t slots[2][ERX_PROG_DATA_SLOTS_MAX * ERX_PROG_DATA_SLOT_BYTES];
static erx_file_reply_t reply;
static uint8_t reply_copy[ERX_FILE_COPY_MAX];
static erx_file_message_t taken;
/* A reply's slot, 8-byte aligned and read in whole words as erx_file_reply reads it; a part's 16-bit length fits it. */
static _Alignas(8) uint8_t reply_slot[ERX_PROG_DATA_SLOT_BYTES];
static uint64_t rung[IMAGES];
static _Alignas(8) char ns_mem[1 << 12];

int
LLVMFuzzerTestOneInput(const uint8_t *data, size_t size)
{
	erx_file_area_t area = { .cells = cells[0], .slots = slots[0], .nslots = 4 };
	erx_file_area_t area1 = { .cells = cells[1], .slots = slots[1], .nslots = ERX_PROG_DATA_SLOTS_MAX };
	const char *ns_at = NS_TEXT;
	erx_file_ns_t *const ns = erx_file_ns_read(&ns_at, NS_TEXT + strlen(NS_TEXT), ns_mem, sizeof(ns_mem));
	const erx_file_start_t start = { .ns = ns };
	uint8_t *const slot[IMAGES] = { slots[0], slots[1] };
	erx_file_cell_t *const cell[IMAGES] = { &cells[0][0], &cells[1][0] };
	erx_file_tag_t tag = { .entry = 0, .generation = 0 };
	const erx_file_shape_t shape = { .images = IMAGES, .owners = OWNERS, .opens = OPENS,
	    .image_opens = OPENS / 2, .erlang_reserve = OPENS / 4, .label_end = UINT64_C(1) << 20 };
	uint32_t owner[OWNERS], nrung;
	uint64_t label, other, labels[2];
	erx_file_effects_t fx;
	void *tree;
	uint16_t op = 0;
	erx_file_core_t *core;
	void *mem;

	/* Each image starts on a zeroed area, as a session maps one fresh. */
	memset(cells, 0, sizeof(cells));
	if (ns == NULL || erx_file_ns_room(strlen(NS_TEXT)) > sizeof(ns_mem) ||
	    posix_memalign(&mem, 64, erx_file_core_size(&shape)) != 0)
		abort();
	core = erx_file_core_init(mem, &shape);
	if (core == NULL || !erx_file_owner_start(core, &(const erx_file_owner_shape_t){ 0 }, &owner[0]) || !erx_file_owner_start(core, &(const erx_file_owner_shape_t){ 0 }, &owner[1]) ||
	    !erx_file_image_start(core, &area, owner[0], &start, &label) || !erx_file_image_start(core, &area1, owner[1], &start, &other))
		abort();
	pages_give(core, 1);
	fx = erx_file_tmp_start(core, UINT64_C(1) << 20, 1);
	if (!fx.ok)
		abort();
	tree = core->tmp;
	while (size >= 3) {
		uint8_t kind = data[0];
		size_t len = (size_t)(data[1] | data[2] << 8), head_len;
		uint32_t *const by = &owner[(kind / 7) & 1];
		const uint8_t *b = data + 3;
		erx_file_answer_t a;

		if (len > size - 3)
			len = size - 3;
		data += 3 + len;
		size -= 3 + len;
		labels[0] = label;
		labels[1] = other;
		if (kind >= NAMED_KIND) {
			if (len >= NAMED_ARGS)
				fuzz_named(core, labels, slot, cell, kind, b, len);
			continue;
		}
		if (kind % 16 >= 8) {
			if (len >= DESC_ARGS)
				fuzz_desc(core, labels, kind % 16, b, len);
			continue;
		}
		switch (kind % 7) {
		case 0:
		case 4:
			/* The first image's records may wait on the queue across its end; the input task takes at the second's. */
			(void)erx_file_step(core, kind % 7 == 0 ? label : other, b, len, 1, &a);
			if (a.size > ERX_FILE_REPLY_HEAD_MAX)
				abort();
			while (kind % 7 == 4 && erx_file_next(core, &taken)) {
				/* A description's close names no entry: nothing waits for its answer. */
				if ((taken.carry.end == ERX_FILE_END_DESCRIPTION) != (taken.carry.tag.entry == UINT32_MAX) ||
				    (taken.carry.end != ERX_FILE_END_DESCRIPTION && taken.carry.tag.entry >= IMAGES * ERX_PROG_DATA_SLOTS_MAX) ||
				    (taken.carry.record != NULL && taken.carry.record->tail.copy != taken.copy))
					abort();
				if (taken.carry.record != NULL) {
					tag = taken.carry.tag;
					op = taken.carry.op;
				}
			}
			break;
		case 1:
			memcpy(slots[0], b, len < ERX_PROG_DATA_SLOT_BYTES ? len : ERX_PROG_DATA_SLOT_BYTES);
			break;
		case 2:
			if (len < 2)
				break;
			head_len = (size_t)(b[0] | b[1] << 8);
			if (head_len > len - 2)
				head_len = len - 2;
			memcpy(reply_slot, b + 2 + head_len, len - 2 - head_len);
			(void)erx_file_reply(core, *by, tag, op, b + 2, head_len, reply_slot,
			    len - 2 - head_len, &reply, reply_copy);
			break;
		case 3:
			/* The image's index is given out again only once the input task has taken its end. */
			if (erx_file_image_end(core, label).ok) {
				while (erx_file_next(core, &taken) && taken.carry.end != ERX_FILE_END_CALLER)
					;
				memset(cells[0], 0, sizeof(cells[0]));
				if (!erx_file_image_start(core, &area, owner[0], &start, &label))
					label = 0;
			}
			break;
		case 5:
			(void)erx_file_reply_bytes(core, *by, tag, op, b, len, &reply, reply_copy);
			break;
		case 6:
			/* Its images keep the ended owner: their records are answered EIO, its later replies dropped. */
			nrung = 0;
			if (erx_file_owner_end(core, *by, rung, &nrung).ok && nrung > IMAGES)
				abort();
			if (!erx_file_owner_start(core, &(const erx_file_owner_shape_t){ 0 }, by))
				abort();
			break;
		}
	}
	erx_tmp_tree_end(core->tmp, &core->reserve);
	pages_free(erx_file_reserve_end(&core->reserve));
	free(tree);
	free(mem);
	return (0);
}

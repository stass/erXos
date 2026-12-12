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
 * image's, or one that ended.  The core must answer each step with a head
 * that fits a reply and a tag inside its table, and never touch memory
 * outside the core and the areas it was handed.
 */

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

static erx_file_cell_t cells[2][ERX_PROG_DATA_SLOTS_MAX];
static _Alignas(8) uint8_t slots[2][ERX_PROG_DATA_SLOTS_MAX * ERX_PROG_DATA_SLOT_BYTES];
static erx_file_reply_t reply;
static uint8_t reply_copy[ERX_FILE_COPY_MAX];
static erx_file_message_t taken;
/* A reply's slot, 8-byte aligned and read in whole words as erx_file_reply reads it; a part's 16-bit length fits it. */
static _Alignas(8) uint8_t reply_slot[ERX_PROG_DATA_SLOT_BYTES];
static uint64_t rung[IMAGES];

int
LLVMFuzzerTestOneInput(const uint8_t *data, size_t size)
{
	erx_file_area_t area = { .cells = cells[0], .slots = slots[0], .nslots = 4 };
	erx_file_area_t area1 = { .cells = cells[1], .slots = slots[1], .nslots = ERX_PROG_DATA_SLOTS_MAX };
	erx_file_ns_t ns = { 0 };
	const erx_file_start_t start = { .ns = &ns };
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

	if (posix_memalign(&mem, 64, erx_file_core_size(&shape)) != 0)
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
		if (kind % 16 >= 8) {
			labels[0] = label;
			labels[1] = other;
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

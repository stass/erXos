/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The file core's gate input and owners' replies (liberx/erx_file_core.c):
 * a run of events over a core of two images, each a kind byte, a 16-bit
 * length and that many bytes.  Kind 0 steps the bytes as a message of image
 * 0, a call word and a head (kind 4 of image 1, whose area is its own), kind 1 writes them into image 0's data slot
 * 0, kind 2 hands them to the core as the session's reply to the last
 * record carried, the first two bytes its head's length, and kind 3 ends
 * image 0 and starts it again.  The core must answer each step with a head
 * that fits a reply and a tag inside its table, and never touch memory
 * outside the core and the areas it was handed.
 */

#include <stdbool.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#include <erx/file_core.h>

int LLVMFuzzerTestOneInput(const uint8_t *, size_t);

#define	IMAGES	2

static erx_file_cell_t cells[2][ERX_PROG_DATA_SLOTS_MAX];
static _Alignas(8) uint8_t slots[2][ERX_PROG_DATA_SLOTS_MAX * ERX_PROG_DATA_SLOT_BYTES];
static erx_file_record_t record;
static erx_file_reply_t reply;
static uint8_t record_copy[ERX_FILE_COPY_MAX], reply_copy[ERX_FILE_COPY_MAX];
/* A reply's slot, 8-byte aligned and read in whole words as erx_file_reply reads it; a part's 16-bit length fits it. */
static _Alignas(8) uint8_t reply_slot[ERX_PROG_DATA_SLOT_BYTES];

int
LLVMFuzzerTestOneInput(const uint8_t *data, size_t size)
{
	erx_file_area_t area = { .cells = cells[0], .slots = slots[0], .nslots = 4 };
	erx_file_area_t area1 = { .cells = cells[1], .slots = slots[1], .nslots = ERX_PROG_DATA_SLOTS_MAX };
	erx_file_tag_t tag = { .entry = 0, .generation = 0 };
	const erx_file_shape_t shape = { .images = IMAGES, .label_end = UINT64_C(1) << 20 };
	uint64_t label, other, ring;
	erx_file_core_t *core;
	void *mem;

	if (posix_memalign(&mem, 64, erx_file_core_size(&shape)) != 0)
		abort();
	core = erx_file_core_init(mem, &shape);
	if (core == NULL || !erx_file_image_start(core, &area, &label) || !erx_file_image_start(core, &area1, &other))
		abort();
	while (size >= 3) {
		uint8_t kind = data[0];
		size_t len = (size_t)(data[1] | data[2] << 8), head_len;
		const uint8_t *b = data + 3;
		erx_file_answer_t a;

		if (len > size - 3)
			len = size - 3;
		data += 3 + len;
		size -= 3 + len;
		switch (kind % 5) {
		case 0:
		case 4:
			erx_file_step(core, kind % 5 == 0 ? label : other, b, len, &record, record_copy, &a);
			if (a.size > ERX_FILE_REPLY_HEAD_MAX ||
			    (a.then != ERX_FILE_THEN_ANSWER && a.tag.entry >= IMAGES * ERX_PROG_DATA_SLOTS_MAX))
				abort();
			if (a.then == ERX_FILE_THEN_CARRY)
				tag = a.tag;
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
			(void)erx_file_reply(core, ERX_FILE_OWNER_SESSION, tag, record.op != NULL ? record.op->number : 0,
			    b + 2, head_len, reply_slot, len - 2 - head_len, &reply, reply_copy, &ring);
			break;
		case 3:
			if (erx_file_image_end(core, label) && !erx_file_image_start(core, &area, &label))
				label = 0;
			break;
		}
	}
	free(mem);
	return (0);
}

/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The serving core's reader of a client's record lane
 * (liberx/erx_file_lane.c, erx_file_lane_take): the input is a hostile
 * client's position, its head's bytes, then its word, then a second word,
 * then the bytes of its slot.  The serving core takes the record, looks
 * again at the second word as it would at a cancel, copies the record's
 * tail out of the slot as its step would, and answers it; it must never
 * copy past the slot or its own buffers, and must hand on what it took only
 * as the decoder holds it.
 */

#include <stdbool.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#include <erx/file_lane.h>

int LLVMFuzzerTestOneInput(const uint8_t *, size_t);

#define	POSITIONS	ERX_FILE_LANE_POSITIONS
#define	SLOT		ERX_PROG_DATA_SLOT_BYTES
#define	AT		(POSITIONS - 1)
#define	HEAD		(ERX_FILE_CELL_BYTES - 8)

static _Alignas(4096) erx_file_cell_t client_cells[POSITIONS], server_cells[POSITIONS];
static _Alignas(4096) uint8_t client_slots[POSITIONS * SLOT], server_slots[POSITIONS * SLOT];
static _Alignas(16) uint8_t mem[4096];
static _Alignas(8) uint8_t bytes[SLOT], copy[ERX_FILE_COPY_MAX], reply_copy[ERX_FILE_COPY_MAX];
static erx_file_record_t record;
static erx_file_reply_t reply;

int
LLVMFuzzerTestOneInput(const uint8_t *data, size_t size)
{
	const erx_file_area_t client = { .cells = client_cells, .slots = client_slots, .nslots = POSITIONS };
	const erx_file_area_t server = { .cells = server_cells, .slots = server_slots, .nslots = POSITIONS };
	static const int32_t eio[2] = { 5, 0 };
	erx_file_lane_server_t *s;
	erx_file_lane_take_t took;
	erx_file_tag_t tag = { .entry = AT, .generation = 0 };
	const void *slot = NULL;
	uint64_t word = 0, again = 0;
	size_t n;

	if (erx_file_lane_server_size() > sizeof(mem))
		abort();
	memset(client_cells, 0, sizeof(client_cells));
	memset(server_cells, 0, sizeof(server_cells));
	memset(client_slots + (size_t)AT * SLOT, 0, SLOT);
	s = erx_file_lane_server_init(mem, &server, &client);
	if (s == NULL)
		abort();
	n = size < HEAD ? size : HEAD;
	memcpy(client_cells[AT].head, data, n);
	data += n;
	size -= n;
	n = size < sizeof(word) ? size : sizeof(word);
	memcpy(&word, data, n);
	data += n;
	size -= n;
	n = size < sizeof(again) ? size : sizeof(again);
	memcpy(&again, data, n);
	data += n;
	size -= n;
	memcpy(client_slots + (size_t)AT * SLOT, data, size < SLOT ? size : SLOT);
	atomic_store_explicit(&client_cells[AT].sequence, word, memory_order_relaxed);

	took = erx_file_lane_take(s, AT, &slot, copy, &record, &tag);
	if (took == ERX_FILE_LANE_RECORD || took == ERX_FILE_LANE_RECORD_CANCELLED) {
		if (record.op == NULL || record.tail.len > SLOT || record.tail.copied > ERX_FILE_COPY_MAX ||
		    !erx_file_tail_write(&record.tail, slot, bytes, SLOT))
			abort();
		atomic_store_explicit(&client_cells[AT].sequence, again, memory_order_relaxed);
		(void)erx_file_lane_take(s, AT, &slot, copy, &record, &tag);
		if (tag.entry != AT || tag.generation != word >> 1 ||
		    !erx_file_reply_decode(&record, eio, sizeof(eio), bytes, 0, reply_copy, &reply) ||
		    !erx_file_lane_answer(s, tag, &reply, bytes))
			abort();
	} else if (erx_file_lane_answer(s, tag, &reply, bytes)) {
		abort();
	}
	return (0);
}

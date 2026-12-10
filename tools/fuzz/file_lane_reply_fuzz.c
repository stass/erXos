/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The client core's reader of a server's record lane
 * (liberx/erx_file_lane.c, erx_file_lane_reply): the client sends a read of
 * 64 bytes on a wait entry, and the input is a hostile server's position
 * for it, its head's bytes, then its word, then the bytes of its slot.  The
 * client must take a reply only for its record's generation, as the
 * decoder holds it to the read, copy the reply's tail out of the slot as
 * its step would, and never copy past the slot or its own buffers.
 */

#include <stdbool.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#include <erx/file_lane.h>

int LLVMFuzzerTestOneInput(const uint8_t *, size_t);

#define	POSITIONS	ERX_FILE_LANE_POSITIONS
#define	SLOT		ERX_PROG_DATA_SLOT_BYTES
#define	AT		ERX_FILE_RECORDS
#define	HEAD		(ERX_FILE_CELL_BYTES - 8)

static _Alignas(4096) erx_file_cell_t client_cells[POSITIONS], server_cells[POSITIONS];
static _Alignas(4096) uint8_t client_slots[POSITIONS * SLOT], server_slots[POSITIONS * SLOT];
static _Alignas(16) uint8_t mem[4096];
static uint8_t bytes[SLOT], copy[ERX_FILE_COPY_MAX], record_copy[ERX_FILE_COPY_MAX];
static erx_file_record_t record;
static erx_file_reply_t reply;

int
LLVMFuzzerTestOneInput(const uint8_t *data, size_t size)
{
	const erx_file_area_t client = { .cells = client_cells, .slots = client_slots, .nslots = POSITIONS };
	const erx_file_area_t server = { .cells = server_cells, .slots = server_slots, .nslots = POSITIONS };
	erx_file_read_head_t h;
	erx_file_lane_client_t *c;
	uint64_t word = 0;
	const void *slot = NULL;
	size_t n;

	if (erx_file_lane_client_size() > sizeof(mem))
		abort();
	memset(client_cells, 0, sizeof(client_cells));
	memset(server_cells, 0, sizeof(server_cells));
	memset(server_slots + (size_t)AT * SLOT, 0, SLOT);
	c = erx_file_lane_client_init(mem, &client, &server);
	memset(&h, 0, sizeof(h));
	h.op = ERX_FILE_OP_READ;
	h.version = ERX_FILE_RECORD_VERSION;
	h.open = 3;
	h.count = 64;
	if (c == NULL || !erx_file_record_decode(ERX_FILE_OWNER, &h, erx_file_ops[ERX_FILE_OP_READ].size, bytes, 0,
	    record_copy, &record) || !erx_file_lane_send(c, AT, &record, bytes))
		abort();

	n = size < HEAD ? size : HEAD;
	memcpy(server_cells[AT].head, data, n);
	data += n;
	size -= n;
	n = size < sizeof(word) ? size : sizeof(word);
	memcpy(&word, data, n);
	data += n;
	size -= n;
	memcpy(server_slots + (size_t)AT * SLOT, data, size < SLOT ? size : SLOT);
	atomic_store_explicit(&server_cells[AT].sequence, word, memory_order_relaxed);

	if (erx_file_lane_reply(c, AT, &record, &slot, copy, &reply) == ERX_FILE_LANE_REPLIED) {
		if (word != 2 || reply.status == ERX_FILE_STATUS_HELD || reply.size > ERX_FILE_REPLY_HEAD_MAX || reply.tail.len > 64 ||
		    !erx_file_lane_free(c, AT) || !erx_file_tail_write(&reply.tail, slot, bytes, SLOT))
			abort();
	}
	return (0);
}

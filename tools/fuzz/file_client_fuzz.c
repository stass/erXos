/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The client core's look at a server's record lane (liberx/erx_file_client.c,
 * erx_file_server_look): a program's read of 64 bytes goes on a work entry,
 * and the input is a hostile server's position for it, its head's bytes,
 * then its word, then the bytes of its slot, written again at the wait entry
 * the record moves to when the server answers it held.  The core must
 * publish a reply only for its record's generation, held to the read, into
 * the program's cell and data slot, keep its entry until a reply, and never
 * read past the server's slot or write past the program's.
 */

#include <stdatomic.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#include <erx/file_core.h>
#include <erx/file_lane.h>

#include "erx_file_core_impl.h"

int LLVMFuzzerTestOneInput(const uint8_t *, size_t);

#define	POSITIONS	ERX_FILE_LANE_POSITIONS
#define	SLOT		ERX_PROG_DATA_SLOT_BYTES
#define	HEAD		(ERX_FILE_CELL_BYTES - 8)

typedef struct area {
	_Alignas(4096) erx_file_cell_t	cells[ERX_PROG_DATA_SLOTS_MAX];
	uint8_t		slots[ERX_PROG_DATA_SLOTS_MAX * SLOT];
} area_t;

static _Alignas(4096) erx_file_cell_t client_cells[POSITIONS], server_cells[POSITIONS];
static _Alignas(4096) uint8_t client_slots[POSITIONS * SLOT], server_slots[POSITIONS * SLOT];
static _Alignas(4096) area_t area;
static _Alignas(16) uint8_t end_mem[4096];
static _Alignas(64) uint8_t core_mem[1 << 20];
static erx_file_ns_t no_ns;

/* The input as the server's position i: its head, its word, its slot. */
static void
position(uint32_t i, const uint8_t *data, size_t size)
{
	uint64_t word = 0;
	size_t n = size < HEAD ? size : HEAD;

	memset(server_cells[i].head, 0, HEAD);
	memcpy(server_cells[i].head, data, n);
	data += n;
	size -= n;
	n = size < sizeof(word) ? size : sizeof(word);
	memcpy(&word, data, n);
	data += n;
	size -= n;
	memcpy(server_slots + (size_t)i * SLOT, data, size < SLOT ? size : SLOT);
	atomic_store_explicit(&server_cells[i].sequence, word, memory_order_release);
}

int
LLVMFuzzerTestOneInput(const uint8_t *data, size_t size)
{
	const erx_file_shape_t shape = { .images = 1, .servers = 1, .label_end = UINT64_C(4) << 16 };
	const erx_file_area_t out = { .cells = client_cells, .slots = client_slots, .nslots = POSITIONS };
	const erx_file_area_t in = { .cells = server_cells, .slots = server_slots, .nslots = POSITIONS };
	erx_file_read_head_t h = { .op = ERX_FILE_OP_READ, .version = ERX_FILE_RECORD_VERSION, .open = 3, .count = 64 };
	erx_file_core_t *c;
	erx_file_lane_client_t *end;
	erx_file_area_t a;
	erx_file_record_t r;
	uint64_t label, ring[POSITIONS];
	uint32_t server, nring, entry;
	int32_t status;
	erx_file_read_reply_t rh;

	memset(client_cells, 0, sizeof(client_cells));
	memset(server_cells, 0, sizeof(server_cells));
	memset(&area, 0, sizeof(area));
	memset(server_slots, 0, (ERX_FILE_RECORDS + 1) * SLOT);
	if (erx_file_core_size(&shape) > sizeof(core_mem) || erx_file_lane_client_size() > sizeof(end_mem) ||
	    (c = erx_file_core_init(core_mem, &shape)) == NULL ||
	    erx_file_area_of(&area, sizeof(area), ERX_PROG_DATA_SLOTS_MAX, &a) != ERX_OK ||
	    !erx_file_image_start(c, &a, ERX_FILE_OWNER_SESSION, &(const erx_file_start_t){ .ns = &no_ns }, &label) ||
	    (end = erx_file_lane_client_init(end_mem, &out, &in)) == NULL || !erx_file_server_up(c, end, 1, &server) ||
	    !erx_file_record_decode(ERX_FILE_OWNER, &h, sizeof(h), area.slots, SLOT,
	    c->room[erx_file_image_place(c, 0, 0)].copy, &r) || !erx_file_server_run(c, label, 0, 1, server, &r).ok)
		abort();
	entry = c->image[0].slot[0].entry;
	position(0, data, size);
	(void)erx_file_server_look(c, server, ring, &nring);
	/* Held on its work entry, the read goes again on the first wait entry, at its first generation. */
	if (c->flight[entry].live && c->flight[entry].position == ERX_FILE_RECORDS) {
		position(ERX_FILE_RECORDS, data, size);
		(void)erx_file_server_look(c, server, ring, &nring);
	}
	memcpy(&status, area.cells[0].head, sizeof(status));
	/* Published once, with no more bytes than asked; or still in flight on an entry it keeps. */
	if (atomic_load_explicit(&area.cells[0].sequence, memory_order_acquire) == 1) {
		if (nring != 1 || c->flight[entry].live || status == ERX_FILE_STATUS_HELD || !erx_file_lane_free(end, 0) ||
		    !erx_file_lane_free(end, ERX_FILE_RECORDS))
			abort();
		memcpy(&rh, area.cells[0].head, sizeof(rh));
		if (status == 0 && rh.data > h.count)
			abort();
	} else if (!c->flight[entry].live || c->flight[entry].position == POSITION_NONE) {
		abort();
	}
	return (0);
}

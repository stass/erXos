/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * A pair of record lanes' two ends (include/erx/file_lane.h,
 * docs/design-file-requests.md, "Record lanes" to "A generation never
 * wraps").  Each end writes only its own lane, and reads the peer's only
 * through the lane reader below: one acquire load of a position's word for
 * each decision, then erx_shm_copy of the position's head and of the bytes
 * the head names into the caller's private memory, which
 * erx_file_record's decoder checks.  Every decision acts on the word it
 * loaded, never on the lane again.
 */

#include <errno.h>
#include <stdatomic.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <string.h>

#include <erx/shm.h>

#include "erx_file_lane_impl.h"
#include "erx_file_record_passes.h"

_Static_assert((ERX_PROG_DATA_SLOT_BYTES & (ERX_PROG_DATA_SLOT_BYTES - 1)) == 0, "a slot is a power of two");

/* A position's head: everything before its word.  A position is a reply cell, which every owner's-form head fits. */
#define	HEAD_BYTES	(ERX_FILE_CELL_BYTES - sizeof(uint64_t))
_Static_assert(ERX_FILE_HEAD_MAX <= HEAD_BYTES && ERX_FILE_REPLY_HEAD_MAX <= HEAD_BYTES, "a head fits a position");

static uint8_t *
slot_of(const erx_file_area_t *lane, uint32_t i)
{
	return (lane->slots + (size_t)i * ERX_PROG_DATA_SLOT_BYTES);
}

static bool
lanes_of(lanes_t *l, const erx_file_area_t *out, const erx_file_area_t *in)
{
	if (out->nslots != ERX_FILE_LANE_POSITIONS || in->nslots != ERX_FILE_LANE_POSITIONS ||
	    (uintptr_t)out->slots % 8 != 0 || (uintptr_t)in->slots % 8 != 0)
		return (false);
	l->out = *out;
	l->in = *in;
	return (true);
}

/*
 * Publishes position i of this end's lane at generation: its head, size
 * bytes, after whatever its caller wrote into slot i, then its word, last and
 * with release order, so the peer sees them all once it sees the word.
 */
static void
publish(const erx_file_area_t *out, uint32_t i, const void *head, size_t size, uint64_t word)
{
	memcpy(out->cells[i].head, head, size);
	atomic_store_explicit(&out->cells[i].sequence, word, memory_order_release);
}

/*
 * The lane reader.  word_load is the one load of the peer's word at i for a
 * decision; read_head and read_tail copy what that word published, the
 * position's head and then the len bytes of its slot the head names, each
 * once, and only after the word was loaded.
 */
static uint64_t
word_load(const erx_file_area_t *in, uint32_t i)
{
	return (atomic_load_explicit(&in->cells[i].sequence, memory_order_acquire));
}

static void
read_head(const erx_file_area_t *in, uint32_t i, uint64_t head[HEAD_BYTES / 8])
{
	erx_shm_copy((const _Atomic uint64_t *)(const void *)&in->cells[i], ERX_FILE_CELL_BYTES, 0, head, HEAD_BYTES);
}

static bool
read_tail(const erx_file_area_t *in, uint32_t i, uint32_t len, uint8_t *bytes)
{
	if (len > ERX_PROG_DATA_SLOT_BYTES)
		return (false);
	erx_shm_copy((const _Atomic uint64_t *)(const void *)slot_of(in, i), ERX_PROG_DATA_SLOT_BYTES, 0, bytes, len);
	return (true);
}

/* Copies and decodes the record at position i in the owner's form; its tail lies in bytes. */
static bool
read_record(const erx_file_area_t *in, uint32_t i, uint8_t *bytes, uint8_t *copy, erx_file_record_t *r)
{
	uint64_t head[HEAD_BYTES / 8];
	const uint8_t *b = (const uint8_t *)head;
	uint16_t number;

	/* A position holds no head length: its operation's, the decoder's own, is the head's. */
	read_head(in, i, head);
	number = (uint16_t)(b[0] | b[1] << 8);
	if (number == 0 || number > ERX_FILE_OP_MAX)
		return (false);
	/* A cancel on a lane is its record's odd word alone, never a record of its own. */
	return (erx_file_record_head_decode(ERX_FILE_OWNER, head, erx_file_ops[number].size, copy, r) && !r->op->cancels &&
	    read_tail(in, i, r->tail.len, bytes) && erx_file_record_tail_decode(r, bytes, ERX_PROG_DATA_SLOT_BYTES));
}

/* Copies and decodes the reply at position i to r; its tail lies in bytes. */
static bool
read_reply(const erx_file_area_t *in, uint32_t i, const erx_file_record_t *r, uint8_t *bytes, uint8_t *copy,
    erx_file_reply_t *out)
{
	uint64_t head[HEAD_BYTES / 8];

	read_head(in, i, head);
	return (erx_file_reply_head_decode(r, head, sizeof(head), copy, out) && read_tail(in, i, out->tail.len, bytes) &&
	    erx_file_reply_tail_decode(r, out, bytes, ERX_PROG_DATA_SLOT_BYTES));
}

size_t
erx_file_lane_client_size(void)
{
	return (sizeof(erx_file_lane_client_t));
}

size_t
erx_file_lane_server_size(void)
{
	return (sizeof(erx_file_lane_server_t));
}

erx_file_lane_client_t *
erx_file_lane_client_init(void *mem, const erx_file_area_t *out, const erx_file_area_t *in)
{
	erx_file_lane_client_t *c = mem;

	memset(c, 0, sizeof(*c));
	return (lanes_of(&c->lanes, out, in) ? c : NULL);
}

erx_file_lane_server_t *
erx_file_lane_server_init(void *mem, const erx_file_area_t *out, const erx_file_area_t *in)
{
	erx_file_lane_server_t *s = mem;

	memset(s, 0, sizeof(*s));
	return (lanes_of(&s->lanes, out, in) ? s : NULL);
}

bool
erx_file_lane_free(const erx_file_lane_client_t *c, uint32_t entry)
{
	return (entry < ERX_FILE_LANE_POSITIONS && c->entry[entry].state == ENTRY_FREE);
}

bool
erx_file_lane_send(erx_file_lane_client_t *c, uint32_t entry, const erx_file_record_t *r, const void *slot)
{
	const erx_file_area_t *out = &c->lanes.out;
	entry_t *e;

	if (!erx_file_lane_free(c, entry) || r->form != ERX_FILE_OWNER ||
	    !erx_file_tail_write(&r->tail, slot, slot_of(out, entry), ERX_PROG_DATA_SLOT_BYTES))
		return (false);
	/* A free entry's generation is below the last: the reply to the last retires it. */
	e = &c->entry[entry];
	e->generation++;
	e->state = ENTRY_SENT;
	publish(out, entry, r->head, r->op->size, 2 * e->generation);
	return (true);
}

bool
erx_file_lane_cancel(erx_file_lane_client_t *c, uint32_t entry)
{
	entry_t *e;

	if (entry < ERX_FILE_RECORDS || entry >= ERX_FILE_LANE_POSITIONS || c->entry[entry].state != ENTRY_SENT)
		return (false);
	e = &c->entry[entry];
	e->state = ENTRY_CANCELLED;
	atomic_store_explicit(&c->lanes.out.cells[entry].sequence, 2 * e->generation + 1, memory_order_release);
	return (true);
}

erx_file_lane_reply_t
erx_file_lane_reply(erx_file_lane_client_t *c, uint32_t entry, const erx_file_record_t *r, uint8_t *bytes,
    uint8_t *copy, erx_file_reply_t *out)
{
	entry_t *e;
	uint64_t w, kept;
	bool flying;

	if (entry >= ERX_FILE_LANE_POSITIONS)
		return (ERX_FILE_LANE_NO_REPLY);
	e = &c->entry[entry];
	flying = e->state == ENTRY_SENT || e->state == ENTRY_CANCELLED;
	w = word_load(&c->lanes.in, entry);
	if (flying && w == 2 * e->generation) {
		/* held answers a work entry alone: on a wait entry it would send the record round again. */
		if (read_reply(&c->lanes.in, entry, r, bytes, copy, out) &&
		    (out->status != ERX_FILE_STATUS_HELD || entry < ERX_FILE_RECORDS)) {
			e->state = e->generation == ERX_FILE_LANE_GENERATION_LAST ? ENTRY_RETIRED : ENTRY_FREE;
			return (ERX_FILE_LANE_REPLIED);
		}
		c->dropped++;
		return (ERX_FILE_LANE_NO_REPLY);
	}
	/*
	 * The server's word keeps the reply last taken until it answers the
	 * next record: generation - 1's while a record is in flight, the
	 * entry's own generation's once it is free or retired.  Any other word
	 * is dropped.
	 */
	kept = flying ? 2 * (e->generation - 1) : 2 * e->generation;
	if (w != kept)
		c->dropped++;
	return (ERX_FILE_LANE_NO_REPLY);
}

uint64_t
erx_file_lane_dropped(const erx_file_lane_client_t *c)
{
	return (c->dropped);
}

erx_file_lane_take_t
erx_file_lane_take(erx_file_lane_server_t *s, uint32_t i, uint8_t *bytes, uint8_t *copy, erx_file_record_t *r,
    erx_file_tag_t *tag)
{
	static const int32_t refused[2] = { EINVAL, 0 };
	taken_t *t;
	uint64_t w;

	if (i >= ERX_FILE_LANE_POSITIONS)
		return (ERX_FILE_LANE_NOTHING);
	t = &s->position[i];
	w = word_load(&s->lanes.in, i);
	switch (t->state) {
	case TAKEN_IDLE:
		if (w >> 1 <= t->generation)
			return (ERX_FILE_LANE_NOTHING);
		t->generation = w >> 1;
		*tag = (erx_file_tag_t){ .entry = i, .generation = t->generation };
		if (!read_record(&s->lanes.in, i, bytes, copy, r)) {
			publish(&s->lanes.out, i, refused, sizeof(refused), 2 * t->generation);
			return (ERX_FILE_LANE_REFUSED);
		}
		if (w & 1) {
			t->state = TAKEN_HELD_CANCELLED;
			return (ERX_FILE_LANE_RECORD_CANCELLED);
		}
		t->state = TAKEN_HELD;
		return (ERX_FILE_LANE_RECORD);
	case TAKEN_HELD:
		if (w != 2 * t->generation + 1)
			return (ERX_FILE_LANE_NOTHING);
		t->state = TAKEN_HELD_CANCELLED;
		*tag = (erx_file_tag_t){ .entry = i, .generation = t->generation };
		return (ERX_FILE_LANE_CANCEL);
	default:
		return (ERX_FILE_LANE_NOTHING);
	}
}

bool
erx_file_lane_answer(erx_file_lane_server_t *s, erx_file_tag_t tag, const erx_file_reply_t *reply, const void *slot)
{
	const erx_file_area_t *out = &s->lanes.out;
	taken_t *t;

	if (tag.entry >= ERX_FILE_LANE_POSITIONS || s->position[tag.entry].state == TAKEN_IDLE ||
	    s->position[tag.entry].generation != tag.generation ||
	    !erx_file_tail_write(&reply->tail, slot, slot_of(out, tag.entry), ERX_PROG_DATA_SLOT_BYTES))
		return (false);
	t = &s->position[tag.entry];
	t->state = TAKEN_IDLE;
	publish(out, tag.entry, reply->head, reply->size, 2 * t->generation);
	return (true);
}

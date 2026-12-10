/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The session's file core (include/erx/file_core.h): the image table, each
 * image's request slots, the records in flight and the publishing of a
 * reply into a reply cell.
 *
 * A program's record is stepped only under the label's live incarnation;
 * its call word is read once and its record decoded once, and the slot's
 * state then decides it (slot_decide, the table of "A request slot's
 * states").  A record that runs takes an entry among the records in flight
 * and is carried to its owner; everything else answers the gate and changes
 * nothing.  An owner's reply is held to its entry and its record, then
 * published: its tail into the data slot, its head into the cell, and last
 * the record's number into the cell's sequence word by a release store, so
 * a program that sees the number sees the reply.
 *
 * Every write into an image's area is made here, under the caller's lock,
 * and an image's end detaches its records before the area goes, so no
 * write lands in an area that is gone.  An index is given out again only
 * once its detached records are finished, which bounds the records in
 * flight at one for each slot of each index, the table's size.
 */

#include <errno.h>
#include <stdalign.h>
#include <stdatomic.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <string.h>

#include <erx/file_core.h>

#include "erx_file_core_impl.h"

#define	INDEX_BITS	16
#define	INDEX_MASK	(ERX_FILE_IMAGES_MAX - 1)

_Static_assert(ERX_FILE_IMAGES_MAX == 1u << INDEX_BITS, "an index fills the label's low bits");
_Static_assert(ERX_FILE_REPLY_HEAD_MAX <= sizeof(((erx_file_cell_t *)0)->head), "a reply head fits its cell");

/* What a record does to its request slot, by the slot's state and the record's number. */
typedef enum slot_decision {
	DECIDE_REFUSE,	/* EINVAL; nothing runs */
	DECIDE_REPLAY,	/* the kept reply; nothing runs */
	DECIDE_PENDING,	/* wait; nothing runs */
	DECIDE_RUN	/* the record runs */
} slot_decision_t;

/*
 * docs/design-file-requests.md, "A request slot's states": only the last
 * number and its successor are compared, modulo 2^32, so a counter that
 * wraps changes nothing.
 */
static slot_decision_t
slot_decide(slot_state_t state, uint32_t last, uint32_t number)
{
	bool same = number == last, next = number == (uint32_t)(last + 1);

	switch (state) {
	case SLOT_KEPT:
		return (same ? DECIDE_REPLAY : next ? DECIDE_RUN : DECIDE_REFUSE);
	case SLOT_WAITING:
		return (same ? DECIDE_PENDING : DECIDE_REFUSE);
	default:
		return (next ? DECIDE_RUN : DECIDE_REFUSE);
	}
}

/* The records in flight: each image's slots and each lane's positions; an end record is its row's. */
static size_t
flights_of(const erx_file_shape_t *sh)
{
	return ((size_t)sh->images * ERX_PROG_DATA_SLOTS_MAX + (size_t)sh->lanes * ERX_FILE_LANE_POSITIONS);
}

/* The open rows: a table of ERX_FILE_GRANT_OPENS for each grant row. */
static size_t
opens_of(const erx_file_shape_t *sh)
{
	return ((size_t)sh->grants * ERX_FILE_GRANT_OPENS);
}

/* The bytes before the open rows, which init writes; the open and node rows are written as their tables reach them. */
static size_t
head_size(const erx_file_shape_t *sh)
{
	return (sizeof(erx_file_core_t) + (size_t)sh->images * sizeof(image_t) + flights_of(sh) * sizeof(flight_t) +
	    (size_t)sh->lanes * sizeof(lane_t) + (size_t)sh->owners * sizeof(owner_t) +
	    (size_t)sh->grants * sizeof(grant_t));
}

size_t
erx_file_core_size(const erx_file_shape_t *sh)
{
	return (head_size(sh) + opens_of(sh) * sizeof(open_row_t) + (size_t)sh->nodes * sizeof(node_row_t));
}

erx_file_core_t *
erx_file_core_init(void *mem, const erx_file_shape_t *sh)
{
	erx_file_core_t *c = mem;

	_Static_assert(sizeof(erx_file_core_t) % alignof(max_align_t) == 0 && sizeof(image_t) % alignof(flight_t) == 0 &&
	    sizeof(flight_t) % alignof(lane_t) == 0 && sizeof(lane_t) % alignof(owner_t) == 0 &&
	    sizeof(owner_t) % alignof(grant_t) == 0 && sizeof(grant_t) % alignof(open_row_t) == 0 &&
	    sizeof(open_row_t) % alignof(node_row_t) == 0,
	    "the core's arrays follow it aligned");
	/*
	 * An end record's tag names a row past the flights: every caller's records
	 * in flight, every grant row, every open row and every node row fit its
	 * 32-bit entry, for every shape init takes (docs/design-file-requests.md, "What the tables cost").
	 */
	_Static_assert((uint64_t)ERX_FILE_IMAGES_MAX * (ERX_PROG_DATA_SLOTS_MAX + ERX_FILE_LANE_POSITIONS) +
	    ERX_FILE_GRANT_ROWS_MAX + (uint64_t)ERX_FILE_GRANT_ROWS_MAX * ERX_FILE_GRANT_OPENS + ERX_FILE_NODE_ROWS_MAX <
	    FLIGHT_NONE, "an end record's tag names every row");
	_Static_assert(ERX_FILE_GRANT_ROWS_MAX + (uint64_t)ERX_FILE_GRANT_ROWS_MAX * ERX_FILE_GRANT_OPENS +
	    ERX_FILE_NODE_ROWS_MAX < ROW_NONE, "a row's id on the hand-on queue is never ROW_NONE");
	_Static_assert(sizeof(node_row_t) <= 384, "a node row is at most 384 bytes");
	/* One caller table holds images and lanes. */
	if ((size_t)sh->images + sh->lanes > ERX_FILE_IMAGES_MAX || sh->images + sh->lanes == 0 ||
	    (sh->lanes > 0 && (sh->owners == 0 || sh->grants == 0)) || sh->grants > ERX_FILE_GRANT_ROWS_MAX ||
	    sh->nodes > ERX_FILE_NODE_ROWS_MAX || (sh->lanes == 0 && sh->nodes > 0) ||
	    (sh->label_end >> INDEX_BITS) < 2)
		return (NULL);
	memset(mem, 0, head_size(sh));
	c->images = sh->images;
	c->flights = (uint32_t)flights_of(sh);
	c->lanes = sh->lanes;
	c->owners = sh->owners;
	c->grants = sh->grants;
	c->nodes = sh->nodes;
	c->node_free = ROW_NONE;
	c->generation_end = sh->label_end >> INDEX_BITS;
	c->owner_next = ERX_FILE_OWNER_SESSION + 1;
	c->grant_next = 1;
	c->queue_head = c->queue_tail = ROW_NONE;
	c->image = (image_t *)(c + 1);
	c->flight = (flight_t *)(c->image + sh->images);
	c->lane = (lane_t *)(c->flight + c->flights);
	c->owner = (owner_t *)(c->lane + sh->lanes);
	c->grant = (grant_t *)(c->owner + sh->owners);
	c->open = (open_row_t *)(c->grant + sh->grants);
	c->node = (node_row_t *)(c->open + opens_of(sh));
	for (uint32_t i = 0; i < c->flights; i++)
		c->flight[i].next = i + 1 < c->flights ? i + 1 : FLIGHT_NONE;
	c->free_flight = 0;
	for (uint32_t g = 0; g < c->grants; g++)
		c->grant[g].free_head = c->grant[g].free_tail = ROW_NONE;
	return (c);
}

/* The caller table's entry index: an image's below c->images, a lane's past them. */
caller_t *
erx_file_caller_at(erx_file_core_t *c, uint32_t index)
{
	return (index < c->images ? &c->image[index].caller : &c->lane[index - c->images].caller);
}

uint64_t
erx_file_caller_label(erx_file_core_t *c, uint32_t index)
{
	return (erx_file_caller_at(c, index)->generation << INDEX_BITS | index);
}

/* The index of the live caller label names, or CALLER_NONE. */
uint32_t
erx_file_caller_live(erx_file_core_t *c, uint64_t label)
{
	uint32_t index = (uint32_t)(label & INDEX_MASK);
	caller_t *k;

	if (index >= c->images + c->lanes)
		return (CALLER_NONE);
	k = erx_file_caller_at(c, index);
	return (k->state == CALLER_LIVE && k->generation == label >> INDEX_BITS ? index : CALLER_NONE);
}

/* Gives out entry index when it is free and has a generation left, retiring it when it has none. */
bool
erx_file_caller_give(erx_file_core_t *c, uint32_t index, uint64_t *label)
{
	caller_t *k = erx_file_caller_at(c, index);

	if (k->state != CALLER_FREE)
		return (false);
	if (k->generation + 1 >= c->generation_end) {
		k->state = CALLER_RETIRED;
		return (false);
	}
	k->generation++;
	k->state = CALLER_LIVE;
	k->detached = 0;
	*label = erx_file_caller_label(c, index);
	return (true);
}

/* The live image label names, or NULL. */
static image_t *
live_image(erx_file_core_t *c, uint64_t label)
{
	uint32_t index = erx_file_caller_live(c, label);

	return (index < c->images ? &c->image[index] : NULL);
}

bool
erx_file_image_start(erx_file_core_t *c, const erx_file_area_t *area, uint64_t *label)
{
	if (area->nslots < 1 || area->nslots > ERX_PROG_DATA_SLOTS_MAX || (uintptr_t)area->slots % 8 != 0)
		return (false);
	for (uint32_t i = 0; i < c->images; i++) {
		if (!erx_file_caller_give(c, i, label))
			continue;
		c->image[i].area = *area;
		return (true);
	}
	return (false);
}

bool
erx_file_image_end(erx_file_core_t *c, uint64_t label)
{
	image_t *im = live_image(c, label);

	if (im == NULL)
		return (false);
	for (uint32_t i = 0; i < ERX_PROG_DATA_SLOTS_MAX; i++) {
		if (im->slot[i].state != SLOT_WAITING)
			continue;
		c->flight[im->slot[i].entry].attached = false;
		im->caller.detached++;
	}
	memset(im->slot, 0, sizeof(im->slot));
	im->area = (erx_file_area_t){ 0 };
	im->caller.state = im->caller.detached > 0 ? CALLER_ENDED : CALLER_FREE;
	return (true);
}

/* The gate's answer of a status alone: an i32 and four zero bytes. */
static void
answer_status(erx_file_answer_t *a, int32_t status)
{
	memset(a, 0, sizeof(*a));
	memcpy(a->head, &status, sizeof(status));
	a->size = ERX_FILE_STATUS_BYTES;
	a->then = ERX_FILE_THEN_ANSWER;
}

/* A cancel acts only on a slot waiting with its number, and is answered 0 whatever it found. */
static void
cancel(const erx_file_core_t *c, const slot_t *s, uint32_t number, erx_file_answer_t *a)
{
	const flight_t *f;

	answer_status(a, 0);
	if (s->state != SLOT_WAITING || s->number != number)
		return;
	f = &c->flight[s->entry];
	a->then = ERX_FILE_THEN_CANCEL;
	a->owner = f->owner;
	a->tag = (erx_file_tag_t){ .entry = s->entry, .generation = f->generation };
}

/* Gives the record r on slot index of image an entry, and the slot the record's number. */
static void
run(erx_file_core_t *c, uint32_t image, uint8_t index, uint32_t number, const erx_file_record_t *r,
    erx_file_answer_t *a)
{
	slot_t *s = &c->image[image].slot[index];
	uint32_t e = c->free_flight;
	flight_t *f;

	/* Never empty: a slot has one record in flight, an ended index none past its detached ones. */
	if (e == FLIGHT_NONE) {
		answer_status(a, EINVAL);
		return;
	}
	f = erx_file_flight_take(c, FLIGHT_IMAGE);
	f->owner = ERX_FILE_OWNER_SESSION;
	f->image = image;
	f->slot = index;
	f->record = *r;
	f->record.tail.copy = NULL;
	s->state = SLOT_WAITING;
	s->number = number;
	s->size = 0;
	s->entry = e;
	memset(s->head, 0, sizeof(s->head));
	answer_status(a, ERX_FILE_STATUS_WAIT);
	a->then = ERX_FILE_THEN_CARRY;
	a->owner = f->owner;
	a->tag = (erx_file_tag_t){ .entry = e, .generation = f->generation };
}

/* Decodes the record whose head follows the call word in msg, its tail in the data slot index of im. */
static bool
decode(const image_t *im, uint8_t index, const void *msg, size_t msg_len, erx_file_record_t *r, uint8_t *copy)
{
	const uint8_t *head = (const uint8_t *)msg + sizeof(erx_file_call_word_t);
	const uint8_t *slot = im->area.slots + (size_t)index * ERX_PROG_DATA_SLOT_BYTES;

	return (erx_file_record_decode(ERX_FILE_CALLER, head, msg_len - sizeof(erx_file_call_word_t), slot,
	    ERX_PROG_DATA_SLOT_BYTES, copy, r));
}

/*
 * The record's number alone decides what a slot does with it, before
 * anything of the record is read but its operation's number: a record sent
 * again finds its slot kept or waiting whatever its data slot holds now,
 * which the reply's bytes may have overwritten.  Only a record that runs,
 * and a cancel, is decoded.
 */
void
erx_file_step(erx_file_core_t *c, uint64_t label, const void *msg, size_t msg_len, erx_file_record_t *r,
    uint8_t *copy, erx_file_answer_t *a)
{
	image_t *im = live_image(c, label);
	erx_file_call_word_t w;
	uint16_t op;
	slot_t *s;

	if (im == NULL || msg_len < sizeof(w) + sizeof(op)) {
		answer_status(a, EINVAL);
		return;
	}
	memcpy(&w, msg, sizeof(w));
	memcpy(&op, (const uint8_t *)msg + sizeof(w), sizeof(op));
	if (w.slot >= im->area.nslots || (w.zero[0] | w.zero[1] | w.zero[2]) != 0) {
		answer_status(a, EINVAL);
		return;
	}
	s = &im->slot[w.slot];
	if (op == ERX_FILE_OP_CANCEL) {
		if (decode(im, w.slot, msg, msg_len, r, copy))
			cancel(c, s, w.sequence, a);
		else
			answer_status(a, EINVAL);
		return;
	}
	switch (slot_decide(s->state, s->number, w.sequence)) {
	case DECIDE_REPLAY:
		memset(a, 0, sizeof(*a));
		memcpy(a->head, s->head, s->size);
		a->size = s->size;
		a->then = ERX_FILE_THEN_ANSWER;
		return;
	case DECIDE_PENDING:
		answer_status(a, ERX_FILE_STATUS_WAIT);
		return;
	case DECIDE_RUN:
		if (decode(im, w.slot, msg, msg_len, r, copy))
			run(c, (uint32_t)(im - c->image), w.slot, w.sequence, r, a);
		else
			answer_status(a, EINVAL);
		return;
	default:
		answer_status(a, EINVAL);
		return;
	}
}

/*
 * Publishes reply out, decoded against the data slot's bytes so its tail
 * fits, to slot index of im: its tail into the data slot from
 * its copies and from slot, the owner's slot it was decoded from, its head
 * into the cell, and then the record's number into the cell's sequence word.
 */
static void
publish(image_t *im, uint8_t index, const erx_file_reply_t *out, const void *slot)
{
	slot_t *s = &im->slot[index];
	erx_file_cell_t *cell = &im->area.cells[index];

	(void)erx_file_tail_write(&out->tail, slot, im->area.slots + (size_t)index * ERX_PROG_DATA_SLOT_BYTES,
	    ERX_PROG_DATA_SLOT_BYTES);
	memcpy(cell->head, out->head, out->size);
	s->state = SLOT_KEPT;
	s->size = out->size;
	memset(s->head, 0, sizeof(s->head));
	memcpy(s->head, out->head, out->size);
	/*
	 * Pairs with the acquire load of the sequence word by the program's event
	 * executor: a program that reads the number reads the reply and its bytes.
	 */
	atomic_store_explicit(&cell->sequence, s->number, memory_order_release);
}

/* Takes the next free entry, which its caller knows is there, for a record of kind. */
flight_t *
erx_file_flight_take(erx_file_core_t *c, flight_kind_t kind)
{
	flight_t *f = &c->flight[c->free_flight];

	c->free_flight = f->next;
	f->generation++;
	f->live = true;
	f->attached = true;
	f->kind = kind;
	f->next = FLIGHT_NONE;
	f->lane = f->grant = f->open = ROW_NONE;
	return (f);
}

/*
 * The record in flight tag names, of kind, when owner may answer it with a
 * reply of operation op and it has been handed on; else NULL.
 */
flight_t *
erx_file_flight_named(erx_file_core_t *c, uint32_t owner, erx_file_tag_t tag, uint16_t op, flight_kind_t kind)
{
	flight_t *f;

	if (tag.entry >= c->flights)
		return (NULL);
	f = &c->flight[tag.entry];
	if (!f->live || f->generation != tag.generation || f->owner != owner || f->record.op->number != op ||
	    (f->kind == FLIGHT_IMAGE) != (kind == FLIGHT_IMAGE))
		return (NULL);
	return (f);
}

/*
 * Frees entry e.  The last detached record of an ended image frees its
 * index; a lane's is the serving core's to settle (lane_settle).
 */
void
erx_file_flight_finish(erx_file_core_t *c, uint32_t e)
{
	flight_t *f = &c->flight[e];

	if (f->kind == FLIGHT_IMAGE && !f->attached && --c->image[f->image].caller.detached == 0)
		c->image[f->image].caller.state = CALLER_FREE;
	f->live = false;
	f->attached = false;
	f->next = c->free_flight;
	c->free_flight = e;
}

bool
erx_file_reply(erx_file_core_t *c, uint32_t owner, erx_file_tag_t tag, uint16_t op, const void *head,
    size_t head_len, const void *slot, size_t slot_len, erx_file_reply_t *out, uint8_t *copy, uint64_t *ring)
{
	flight_t *f = erx_file_flight_named(c, owner, tag, op, FLIGHT_IMAGE);
	/* A reply's tail lands in the record's data slot, so it is held to that slot's bytes. */
	size_t bound = slot_len < ERX_PROG_DATA_SLOT_BYTES ? slot_len : ERX_PROG_DATA_SLOT_BYTES;

	*ring = 0;
	if (f == NULL || (uintptr_t)slot % 8 != 0) {
		c->dropped++;
		return (false);
	}
	/* A detached record's image ended: nothing is written, so its reply is not read. */
	if (!f->attached) {
		erx_file_flight_finish(c, tag.entry);
		return (true);
	}
	if (!erx_file_reply_decode(&f->record, head, head_len, slot, bound, copy, out)) {
		c->dropped++;
		return (false);
	}
	publish(&c->image[f->image], f->slot, out, slot);
	*ring = erx_file_caller_label(c, f->image);
	erx_file_flight_finish(c, tag.entry);
	return (true);
}

uint64_t
erx_file_dropped(const erx_file_core_t *c)
{
	return (c->dropped);
}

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
 * states").  A record that runs is decoded, the fields it checks copied into
 * its slot's room and the rest left in its data slot, takes an
 * entry among the records in flight and is queued for its owner on the
 * hand-on queue; a cancel is queued behind its record; everything else
 * answers the gate and changes nothing.  An owner's reply is held to its
 * entry and its record, then
 * published: its tail into the data slot, its head into the cell, and last
 * the record's number into the cell's sequence word by a release store, so
 * a program that sees the number sees the reply.
 *
 * Every write into an image's area is made here, under the caller's lock,
 * and an image's end detaches its records before the area goes, so no
 * write lands in an area that is gone.  The end is queued behind the
 * image's records, so the area goes only once each has been handed on.  An
 * index is given out again only once its end has been handed on and its
 * detached records are finished, which bounds the records in flight at one
 * for each slot of each index, the table's size.
 */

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
	DECIDE_REFUSE,	/* ERX_FILE_EINVAL; nothing runs */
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

/* The most records in flight and rows of any shape init takes. */
#define	FLIGHTS_MOST	((uint64_t)ERX_FILE_IMAGES_MAX * (ERX_PROG_DATA_SLOTS_MAX + ERX_FILE_LANE_POSITIONS))
#define	ROWS_MOST	(ERX_FILE_GRANT_ROWS_MAX + (uint64_t)ERX_FILE_GRANT_ROWS_MAX * ERX_FILE_GRANT_OPENS + ERX_FILE_NODE_ROWS_MAX)

/* The open rows: a table of ERX_FILE_GRANT_OPENS for each grant row. */
static size_t
opens_of(const erx_file_shape_t *sh)
{
	return ((size_t)sh->grants * ERX_FILE_GRANT_OPENS);
}

/*
 * The bytes before the open rows, which init writes, the cancel cells among
 * them, free at 0; the open and node rows and the rooms, one for each slot
 * and position as the records in flight are, are written as they are reached.
 */
static size_t
head_size(const erx_file_shape_t *sh)
{
	return (sizeof(erx_file_core_t) + (size_t)sh->images * sizeof(image_t) + flights_of(sh) * sizeof(flight_t) +
	    (size_t)sh->lanes * sizeof(lane_t) + (size_t)sh->servers * sizeof(server_t) + (size_t)sh->owners * sizeof(owner_t) +
	    (size_t)sh->grants * sizeof(grant_t) + flights_of(sh) * CELLS_A_PLACE * sizeof(cancel_cell_t));
}

size_t
erx_file_core_size(const erx_file_shape_t *sh)
{
	return (head_size(sh) + opens_of(sh) * sizeof(open_row_t) + (size_t)sh->nodes * sizeof(node_row_t) +
	    flights_of(sh) * sizeof(erx_file_room_t) + (size_t)sh->opens * (sizeof(image_open_t) + sizeof(description_t)));
}

erx_file_core_t *
erx_file_core_init(void *mem, const erx_file_shape_t *sh)
{
	erx_file_core_t *c = mem;

	_Static_assert(sizeof(image_t) % alignof(flight_t) == 0 &&
	    sizeof(flight_t) % alignof(lane_t) == 0 && sizeof(lane_t) % alignof(server_t) == 0 &&
	    sizeof(server_t) % alignof(owner_t) == 0 &&
	    sizeof(owner_t) % alignof(grant_t) == 0 && sizeof(grant_t) % alignof(cancel_cell_t) == 0 &&
	    sizeof(cancel_cell_t) % alignof(open_row_t) == 0 && sizeof(open_row_t) % alignof(node_row_t) == 0 &&
	    sizeof(node_row_t) % alignof(image_open_t) == 0 && sizeof(image_open_t) % alignof(description_t) == 0 &&
	    sizeof(description_t) % alignof(erx_file_room_t) == 0,
	    "the core's arrays follow it aligned");
	/*
	 * An end record's tag names a row past the flights: every caller's records
	 * in flight, every grant row, every open row and every node row fit its
	 * 32-bit entry, for every shape init takes (docs/design-file-requests.md, "What the tables cost").
	 */
	_Static_assert(FLIGHTS_MOST + ROWS_MOST < FLIGHT_NONE, "an end record's tag names every row");
	/*
	 * The hand-on queue's ids, each kind's most in queue_kind_t's order: the
	 * records in flight, the rows, each record's cancel cells, the callers
	 * (images and lanes, one table), the descriptions and the owners.
	 */
	_Static_assert(FLIGHTS_MOST + ROWS_MOST + FLIGHTS_MOST * CELLS_A_PLACE + ERX_FILE_IMAGES_MAX +
	    (uint64_t)ERX_FILE_IMAGE_OPENS_MAX + ERX_FILE_OWNERS_MAX < QUEUE_NONE && QUEUE_KINDS == 6,
	    "a queue id names every entry, row, cell, caller, description and owner");
	_Static_assert(ROWS_MOST < ROW_NONE, "a row's id on the hand-on queue is never ROW_NONE");
	_Static_assert(sizeof(node_row_t) <= 384, "a node row is at most 384 bytes");
	/* One caller table holds images and lanes. */
	if ((size_t)sh->images + sh->lanes > ERX_FILE_IMAGES_MAX || sh->images + sh->lanes == 0 ||
	    (sh->lanes > 0 && (sh->owners == 0 || sh->grants == 0)) || sh->owners > ERX_FILE_OWNERS_MAX ||
	    sh->grants > ERX_FILE_GRANT_ROWS_MAX || sh->servers > ERX_FILE_SERVERS_MAX ||
	    sh->nodes > ERX_FILE_NODE_ROWS_MAX || (sh->lanes == 0 && sh->nodes > 0) ||
	    sh->opens > ERX_FILE_IMAGE_OPENS_MAX || (sh->images == 0 && sh->opens > 0) ||
	    (sh->opens > 0 && (sh->image_opens == 0 || sh->erlang_reserve >= sh->opens)) ||
	    (sh->opens == 0 && sh->erlang_reserve > 0) ||
	    (sh->label_end >> INDEX_BITS) < 2)
		return (NULL);
	memset(mem, 0, head_size(sh));
	c->images = sh->images;
	c->flights = (uint32_t)flights_of(sh);
	c->lanes = sh->lanes;
	c->servers = sh->servers;
	c->owners = sh->owners;
	c->grants = sh->grants;
	c->nodes = sh->nodes;
	c->node_free = ROW_NONE;
	c->generation_end = sh->label_end >> INDEX_BITS;
	c->owner_next = ERX_FILE_OWNER_SESSION + 1;
	c->counter = 1;
	c->queue_head = c->queue_tail = QUEUE_NONE;
	erx_file_reserve_init(&c->reserve, ERX_FILE_KEEP);
	(void)erx_cells_init(&c->places, sizeof(place_cell_t));
	c->image = (image_t *)(c + 1);
	c->flight = (flight_t *)(c->image + sh->images);
	c->lane = (lane_t *)(c->flight + c->flights);
	c->server = (server_t *)(c->lane + sh->lanes);
	c->owner = (owner_t *)(c->server + sh->servers);
	c->grant = (grant_t *)(c->owner + sh->owners);
	c->cell = (cancel_cell_t *)(c->grant + sh->grants);
	c->open = (open_row_t *)(c->cell + (size_t)c->flights * CELLS_A_PLACE);
	c->node = (node_row_t *)(c->open + opens_of(sh));
	c->image_open = (image_open_t *)(c->node + sh->nodes);
	c->description = (description_t *)(c->image_open + sh->opens);
	c->room = (erx_file_room_t *)(c->description + sh->opens);
	c->opens = sh->opens;
	c->image_opens = sh->image_opens;
	c->erlang_reserve = sh->erlang_reserve;
	c->open_free_head = c->open_free_tail = c->description_free = ROW_NONE;
	for (uint32_t i = 0; i < c->flights; i++)
		c->flight[i].next = i + 1 < c->flights ? i + 1 : FLIGHT_NONE;
	c->free_flight = 0;
	for (uint32_t g = 0; g < c->grants; g++)
		c->grant[g].free_head = c->grant[g].free_tail = ROW_NONE;
	erx_file_queue_lay(c);
	return (c);
}

void
erx_file_give(erx_file_core_t *c, void *page)
{
	erx_file_reserve_give(&c->reserve, page);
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

uint32_t
erx_file_image_place(const erx_file_core_t *c, uint32_t image, uint32_t slot)
{
	(void)c;
	return (image * ERX_PROG_DATA_SLOTS_MAX + slot);
}

uint32_t
erx_file_lane_place(const erx_file_core_t *c, uint32_t lane, uint32_t position)
{
	return (c->images * ERX_PROG_DATA_SLOTS_MAX + lane * ERX_FILE_LANE_POSITIONS + position);
}

/* The live image label names, or NULL. */
image_t *
erx_file_live_image(erx_file_core_t *c, uint64_t label)
{
	uint32_t index = erx_file_caller_live(c, label);

	return (index < c->images ? &c->image[index] : NULL);
}

int
erx_file_area_of(void *base, uint64_t bytes, uint32_t nslots, erx_file_area_t *area)
{
	if (nslots < 1 || nslots > ERX_PROG_DATA_SLOTS_MAX || bytes != erx_file_area_bytes(nslots))
		return (ERX_EINVAL);
	*area = (erx_file_area_t){ .cells = base, .slots = (uint8_t *)base + ERX_PROG_DATA_CELLS_BYTES,
	    .nslots = nslots };
	return (ERX_OK);
}

/* ------------------------------------------------------------------------
 * A table and a start in the session Erlang's text (erx_file_ns_read)
 * --------------------------------------------------------------------- */

/* The least text an entry takes: three one-digit words and two empty texts. */
#define	ENTRY_TEXT_MIN	12u

typedef struct text_cursor {
	const char	*at;
	const char	*end;
	char		*out;		/* where the next text is copied */
	const char	*out_end;
	bool		 ok;
} text_cursor_t;

/* A decimal word and its space; 0 once the cursor has failed. */
static uint64_t
word(text_cursor_t *t)
{
	uint64_t v = 0;
	const char *p = t->at;

	if (!t->ok || p == t->end || *p < '0' || *p > '9') {
		t->ok = false;
		return (0);
	}
	for (; p < t->end && *p >= '0' && *p <= '9'; p++) {
		if (v > (UINT64_MAX - (uint64_t)(*p - '0')) / 10) {
			t->ok = false;
			return (0);
		}
		v = v * 10 + (uint64_t)(*p - '0');
	}
	if (p == t->end || *p != ' ') {
		t->ok = false;
		return (0);
	}
	t->at = p + 1;
	return (v);
}

/*
 * Whether len bytes at text are a place: plain names joined by single '/',
 * within the resolver's bounds, which hold a place's text with a leading '/'
 * and a NUL to ERX_PATH_MAX (place_push in erx_resolve.c).
 */
static bool
place_valid(const char *text, size_t len)
{
	size_t names = 0, at = 0;

	if (len == 0)
		return (true);
	if (len + 2 > ERX_PATH_MAX)
		return (false);
	while (at <= len) {
		const char *slash = memchr(text + at, '/', len - at);
		const size_t n = slash != NULL ? (size_t)(slash - (text + at)) : len - at;

		if (n == 0 || n > ERX_NAME_MAX || memchr(text + at, '\0', n) != NULL ||
		    (n == 1 && text[at] == '.') || (n == 2 && text[at] == '.' && text[at + 1] == '.'))
			return (false);
		names++;
		at += n + 1;
	}
	return (names <= ERX_NS_NAMES_MAX);
}

/* A place's text, copied into the cursor's room. */
static erx_ns_names_t
place(text_cursor_t *t)
{
	const uint64_t len = word(t);
	erx_ns_names_t names = { "", 0 };

	if (!t->ok || len >= (uint64_t)(t->end - t->at) ||
	    t->at[len] != ' ' || len > (uint64_t)(t->out_end - t->out) || !place_valid(t->at, (size_t)len)) {
		t->ok = false;
		return (names);
	}
	memcpy(t->out, t->at, (size_t)len);
	names = (erx_ns_names_t){ t->out, (size_t)len };
	t->out += len;
	t->at += len + 1;
	return (names);
}

size_t
erx_file_ns_room(size_t len)
{
	return (sizeof(erx_file_ns_t) + (len / ENTRY_TEXT_MIN + 1) * (sizeof(erx_file_provider_t) +
	    sizeof(erx_ns_entry_t)) + len);
}

/* The table at the cursor, laid out in mem; NULL once the cursor has failed. */
static erx_file_ns_t *
table_read(text_cursor_t *t, void *mem, size_t mem_len)
{
	erx_file_ns_t *ns = mem;
	erx_file_provider_t *providers = (erx_file_provider_t *)(ns + 1);
	erx_ns_entry_t *entries;
	const uint64_t count = word(t);

	if (!t->ok || count > ERX_NS_WHOLE_MAX || count > (uint64_t)(t->end - t->at) / ENTRY_TEXT_MIN ||
	    mem_len < erx_file_ns_room((size_t)(t->end - t->at))) {
		t->ok = false;
		return (NULL);
	}
	entries = (erx_ns_entry_t *)(providers + count);
	t->out = (char *)(entries + count);
	t->out_end = (const char *)mem + mem_len;
	for (uint64_t i = 0; i < count; i++) {
		const uint64_t kind = word(t), rights = word(t), dev = word(t);
		const bool fixed = kind == ERX_FILE_PROVIDER_TMP || kind == ERX_FILE_PROVIDER_RELEASE ||
		    kind == ERX_FILE_PROVIDER_BIN;
		/* The release's trees never change, so no entry of them takes a write: every change through one is EROFS by its rights. */
		const bool unchanging = kind == ERX_FILE_PROVIDER_RELEASE || kind == ERX_FILE_PROVIDER_BIN;

		if (kind > UINT8_MAX || erx_file_provider_kind_name((uint8_t)kind) == NULL || rights < ERX_FILE_RO ||
		    rights > ERX_FILE_RX || (fixed && dev != 0) || (unchanging && rights == ERX_FILE_RW))
			t->ok = false;
		providers[i] = (erx_file_provider_t){ .kind = (erx_file_provider_kind_t)kind,
		    .entry = { .rights = (erx_file_rights_t)rights, .dev = fixed ? ERX_FILE_TREE_DEV(kind) : dev } };
		entries[i].point = place(t);
		entries[i].root = place(t);
		entries[i].nofollow = false;
	}
	*ns = (erx_file_ns_t){ .table = { entries, (size_t)count }, .providers = providers };
	return (t->ok ? ns : NULL);
}

erx_file_ns_t *
erx_file_ns_read(const char **at, const char *end, void *mem, size_t mem_len)
{
	text_cursor_t t = { .at = *at, .end = end, .ok = true };
	erx_file_ns_t *ns = table_read(&t, mem, mem_len);

	if (ns != NULL)
		*at = t.at;
	return (ns);
}

bool
erx_file_start_read(const char **at, const char *end, void *mem, size_t mem_len, erx_file_start_t *start)
{
	text_cursor_t t = { .at = *at, .end = end, .ok = true };
	const uint64_t uid = word(&t), gid = word(&t);
	char cwd[ERX_PATH_MAX];
	erx_ns_names_t names;
	erx_file_ns_t *ns;

	/* The working directory is read into a room of its own first, and copied past the table. */
	t.out = cwd;
	t.out_end = cwd + sizeof(cwd);
	names = place(&t);
	if (!t.ok || uid > UINT32_MAX || gid > UINT32_MAX || (ns = table_read(&t, mem, mem_len)) == NULL ||
	    (size_t)(t.out_end - t.out) < names.len)
		return (false);
	memcpy(t.out, cwd, names.len);
	*start = (erx_file_start_t){ .ns = ns, .cwd = { t.out, names.len }, .uid = (uint32_t)uid,
	    .gid = (uint32_t)gid };
	*at = t.at;
	return (true);
}

/* Whether one more hold of ns fits: a table held UINT32_MAX times is refused, never wrapped. */
static bool
ns_holdable(const erx_file_ns_t *ns)
{
	return (ns != NULL && ns->holds < UINT32_MAX);
}

erx_file_ns_t *
erx_file_ns_hold(erx_file_core_t *c, uint64_t label)
{
	image_t *im = erx_file_live_image(c, label);

	if (im == NULL || !ns_holdable(im->ns))
		return (NULL);
	im->ns->holds++;
	return (im->ns);
}

erx_file_ns_t *
erx_file_ns_let(erx_file_ns_t *ns)
{
	return (--ns->holds == 0 ? ns : NULL);
}

bool
erx_file_image_start(erx_file_core_t *c, const erx_file_area_t *area, uint32_t owner, const erx_file_start_t *start,
    uint64_t *label)
{
	if (area->nslots < 1 || area->nslots > ERX_PROG_DATA_SLOTS_MAX || (uintptr_t)area->slots % 8 != 0 ||
	    !erx_file_owner_live(c, owner) ||
	    !ns_holdable(start->ns) || start->cwd.len > sizeof(c->image[0].cwd))
		return (false);
	for (uint32_t i = 0; i < c->images; i++) {
		if (!erx_file_caller_give(c, i, label))
			continue;
		c->image[i].area = *area;
		c->image[i].owner = owner;
		c->image[i].ns = start->ns;
		c->image[i].ns->holds++;
		c->image[i].uid = start->uid;
		c->image[i].gid = start->gid;
		c->image[i].opens = 0;
		erx_file_cwd_keep(&c->image[i], start->cwd);
		return (true);
	}
	return (false);
}

/*
 * The image's opens end, its table's hold goes, each record in flight from
 * it is detached and cancelled, and the image's end queued behind them, which keeps its area
 * for the records still queued and its index until both are gone.
 */
static done_t
image_end(erx_file_core_t *c, uint64_t label)
{
	image_t *im = erx_file_live_image(c, label);
	erx_file_ns_t *let_go;

	if (im == NULL)
		return ((done_t){ .ok = false });
	erx_file_image_opens_end(c, label);
	for (uint32_t i = 0; i < ERX_PROG_DATA_SLOTS_MAX; i++) {
		uint32_t e = im->slot[i].entry;

		if (im->slot[i].state != SLOT_WAITING)
			continue;
		/* A record that waits in the core for a server's entry was never sent, and goes. */
		if (c->flight[e].server != SERVER_NONE && erx_file_server_end(c, e))
			continue;
		c->flight[e].attached = false;
		im->caller.detached++;
		if (c->flight[e].server == SERVER_NONE)
			erx_file_cancel_queue(c, e);
	}
	memset(im->slot, 0, sizeof(im->slot));
	im->caller.state = CALLER_ENDED;
	erx_file_caller_end(c, (uint32_t)(im - c->image));
	let_go = erx_file_ns_let(im->ns);
	im->ns = NULL;
	return ((done_t){ .ok = true, .let_go = let_go });
}

erx_file_effects_t
erx_file_image_end(erx_file_core_t *c, uint64_t label)
{
	return (erx_file_leave(c, image_end(c, label)));
}

/* The new table's hold is taken before the old one's goes, so replacing a table with itself keeps it. */
erx_file_effects_t
erx_file_ns_replace(erx_file_core_t *c, uint64_t label, erx_file_ns_t *ns)
{
	image_t *im = erx_file_live_image(c, label);
	erx_file_ns_t *old;

	if (im == NULL || !ns_holdable(ns))
		return (erx_file_leave(c, (done_t){ .ok = false }));
	ns->holds++;
	old = im->ns;
	im->ns = ns;
	return (erx_file_leave(c, (done_t){ .ok = true, .let_go = erx_file_ns_let(old) }));
}

void
erx_file_cwd_keep(image_t *im, erx_ns_names_t place)
{
	im->cwd_len = (uint32_t)place.len;
	if (place.len > 0)
		memcpy(im->cwd, place.text, place.len);
}

erx_file_effects_t
erx_file_cwd_set(erx_file_core_t *c, uint64_t label, erx_ns_names_t place)
{
	image_t *im = erx_file_live_image(c, label);

	if (im == NULL || !place_valid(place.text, place.len))
		return (erx_file_leave(c, (done_t){ .ok = false }));
	erx_file_cwd_keep(im, place);
	return (erx_file_leave(c, (done_t){ .ok = true }));
}

/* The gate's answer of a status alone: an i32 and four zero bytes. */
static void
answer_status(erx_file_answer_t *a, int32_t status)
{
	memset(a, 0, sizeof(*a));
	memcpy(a->head, &status, sizeof(status));
	a->size = ERX_FILE_STATUS_BYTES;
}

/* A cancel acts only on a slot waiting with its number, and is answered 0 whatever it found. */
static void
cancel(erx_file_core_t *c, const slot_t *s, uint32_t number, erx_file_answer_t *a)
{
	answer_status(a, 0);
	if (s->state != SLOT_WAITING || s->number != number)
		return;
	if (c->flight[s->entry].server != SERVER_NONE)
		erx_file_server_cancel(c, s->entry);
	else
		erx_file_cancel_queue(c, s->entry);
}

static void	publish(image_t *, uint8_t index, const erx_file_reply_t *, const void *slot);

/*
 * The answer the step gave record number of slot index in the step itself,
 * published as an owner's reply is: the cell's sequence word stays the one
 * record of the slot's number, which the program's next record follows,
 * and the slot keeps the answer for the record's retry.
 */
static void
keep(image_t *im, uint8_t index, uint32_t number, const erx_file_answer_t *a)
{
	erx_file_reply_t out = { .size = a->size };

	memcpy(&out.status, a->head, sizeof(out.status));
	memcpy(out.head, a->head, a->size);
	im->slot[index].number = number;
	publish(im, index, &out, NULL);
}

/* Gives record r, its copies in the room of slot index of image, an entry, queues it, and gives the slot the record's number. */
static void
run(erx_file_core_t *c, uint32_t image, uint8_t index, uint32_t number, const erx_file_record_t *r,
    erx_file_answer_t *a)
{
	uint32_t place = erx_file_image_place(c, image, index);
	slot_t *s = &c->image[image].slot[index];
	uint32_t e = c->free_flight;
	flight_t *f;

	/* Never empty: a slot has one record in flight, an ended index none past its detached ones. */
	if (e == FLIGHT_NONE) {
		answer_status(a, ERX_FILE_EINVAL);
		return;
	}
	f = erx_file_flight_take(c, FLIGHT_IMAGE, place);
	f->owner = c->image[image].owner;
	f->image = image;
	f->slot = index;
	f->record = *r;
	f->record.tail.copy = NULL;
	s->state = SLOT_WAITING;
	s->number = number;
	s->size = 0;
	s->entry = e;
	memset(s->head, 0, sizeof(s->head));
	erx_file_handon(c, QUEUE_RECORD, e);
	answer_status(a, ERX_FILE_STATUS_WAIT);
}

/*
 * Decodes the record whose head follows the call word in msg, its tail in
 * the data slot index of im, into r, copying the fields it checks into room
 * once each; the bytes nothing checks stay in the slot, which the program may
 * rewrite meanwhile, for erx_file_next to copy once.
 */
static bool
decode(const image_t *im, uint8_t index, const void *msg, size_t msg_len, erx_file_room_t *room,
    erx_file_record_t *r)
{
	const uint8_t *head = (const uint8_t *)msg + sizeof(erx_file_call_word_t);

	return (erx_file_record_decode(ERX_FILE_CALLER, head, msg_len - sizeof(erx_file_call_word_t),
	    im->area.slots + (size_t)index * ERX_PROG_DATA_SLOT_BYTES, ERX_PROG_DATA_SLOT_BYTES, room->copy, r));
}

/*
 * Checks a cancel's form.  A cancel has no field the decoder copies
 * (abi/protocols/file.txt, record cancel), so it needs no copy room and
 * never reaches the slot's room, which may hold the record it cancels.
 */
static bool
cancel_valid(const void *msg, size_t msg_len)
{
	erx_file_record_t r;

	return (erx_file_record_decode(ERX_FILE_CALLER, (const uint8_t *)msg + sizeof(erx_file_call_word_t),
	    msg_len - sizeof(erx_file_call_word_t), NULL, 0, NULL, &r) && r.tail.copied == 0);
}

/*
 * The record's number alone decides what a slot does with it, before
 * anything of the record is read but its operation's number: a record sent
 * again finds its slot kept or waiting whatever its data slot holds now,
 * which the reply's bytes may have overwritten.  Only a record that runs,
 * and a cancel, is decoded.  It returns the pages /tmp's tree lacks for a
 * record it answers, with nothing changed and the slot as it was, else 0;
 * a record that meets a release file not yet checked likewise changes
 * nothing, the file left in c->check.
 */
static uint32_t
step(erx_file_core_t *c, uint64_t label, const void *msg, size_t msg_len, int64_t now, erx_file_answer_t *a)
{
	uint32_t lack = 0;
	image_t *im = erx_file_live_image(c, label);
	erx_file_call_word_t w;
	erx_file_record_t r;
	uint32_t image;
	uint16_t op;
	slot_t *s;

	if (im == NULL || msg_len < sizeof(w) + sizeof(op)) {
		answer_status(a, ERX_FILE_EINVAL);
		return (0);
	}
	memcpy(&w, msg, sizeof(w));
	memcpy(&op, (const uint8_t *)msg + sizeof(w), sizeof(op));
	if (w.slot >= im->area.nslots || (w.zero[0] | w.zero[1] | w.zero[2]) != 0) {
		answer_status(a, ERX_FILE_EINVAL);
		return (0);
	}
	s = &im->slot[w.slot];
	image = (uint32_t)(im - c->image);
	/* Its owner ended: nothing more is handed to it, and the step answers what would wait. */
	if (!erx_file_owner_live(c, im->owner) && op != ERX_FILE_OP_CANCEL &&
	    slot_decide(s->state, s->number, w.sequence) == DECIDE_RUN) {
		answer_status(a, ERX_FILE_EIO);
		return (0);
	}
	if (op == ERX_FILE_OP_CANCEL) {
		if (cancel_valid(msg, msg_len))
			cancel(c, s, w.sequence, a);
		else
			answer_status(a, ERX_FILE_EINVAL);
		return (0);
	}
	switch (slot_decide(s->state, s->number, w.sequence)) {
	case DECIDE_REPLAY:
		memset(a, 0, sizeof(*a));
		memcpy(a->head, s->head, s->size);
		a->size = s->size;
		return (0);
	case DECIDE_PENDING:
		answer_status(a, ERX_FILE_STATUS_WAIT);
		return (0);
	case DECIDE_RUN:
		/* The slot is kept or has no record: its room holds none, so a record that fails to decode harms nothing. */
		if (!decode(im, w.slot, msg, msg_len, &c->room[erx_file_image_place(c, image, w.slot)], &r))
			answer_status(a, ERX_FILE_EINVAL);
		else if (erx_file_desc_answer(c, image, &r, im->area.slots + (size_t)w.slot * ERX_PROG_DATA_SLOT_BYTES, now, a,
		    &lack))
			keep(im, w.slot, w.sequence, a);
		else if (lack == 0 && c->check == 0)
			run(c, image, w.slot, w.sequence, &r, a);
		return (lack);
	default:
		answer_status(a, ERX_FILE_EINVAL);
		return (0);
	}
}

erx_file_effects_t
erx_file_step(erx_file_core_t *c, uint64_t label, const void *msg, size_t msg_len, int64_t now, erx_file_answer_t *a)
{
	const uint32_t lack = step(c, label, msg, msg_len, now, a);
	const uint32_t check = c->check;

	c->check = 0;
	/* A short step changed nothing, and its runtime steps the record again once it has given the pages or checked the file. */
	return (erx_file_leave(c, (done_t){ .ok = lack == 0 && check == 0, .lack = lack, .check = check }));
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

uint64_t
erx_file_image_status(erx_file_core_t *c, uint32_t e, int32_t status)
{
	erx_file_reply_t out = { .status = status, .size = ERX_FILE_STATUS_BYTES };

	memcpy(out.head, &status, sizeof(status));
	return (erx_file_image_reply(c, e, &out, NULL));
}

uint64_t
erx_file_image_reply(erx_file_core_t *c, uint32_t e, const erx_file_reply_t *out, const void *slot)
{
	const flight_t *f = &c->flight[e];
	uint64_t ring = erx_file_caller_label(c, f->image);

	publish(&c->image[f->image], f->slot, out, slot);
	erx_file_flight_finish(c, e);
	return (ring);
}

/* Takes the next free entry, which its caller knows is there, for a record of kind. */
flight_t *
erx_file_flight_take(erx_file_core_t *c, flight_kind_t kind, uint32_t place)
{
	flight_t *f = &c->flight[c->free_flight];

	c->free_flight = f->next;
	f->generation++;
	f->live = true;
	f->attached = true;
	f->queued = false;
	f->cancelled = false;
	f->kind = kind;
	f->place = place;
	f->next = FLIGHT_NONE;
	f->lane = f->grant = f->open = ROW_NONE;
	f->server = SERVER_NONE;
	f->position = POSITION_NONE;
	return (f);
}

/*
 * The record in flight tag names, of kind, when owner may answer it with a
 * reply of operation op and it has been handed on, so it is off the queue;
 * else NULL.  A record that went to a server is answered on its lane alone.
 */
flight_t *
erx_file_flight_named(erx_file_core_t *c, uint32_t owner, erx_file_tag_t tag, uint16_t op, flight_kind_t kind)
{
	flight_t *f;

	if (tag.entry >= c->flights)
		return (NULL);
	f = &c->flight[tag.entry];
	if (!f->live || f->queued || f->server != SERVER_NONE || f->generation != tag.generation || f->owner != owner ||
	    f->record.op->number != op ||
	    (f->kind == FLIGHT_IMAGE) != (kind == FLIGHT_IMAGE))
		return (NULL);
	return (f);
}

/*
 * One detached record of the ended caller at index, or its end once taken,
 * is gone: the one place a caller's index is freed, once neither is left.
 * Only an ended caller counts detached records, so the count is above 0 here.
 */
void
erx_file_caller_let(erx_file_core_t *c, uint32_t index)
{
	caller_t *k = erx_file_caller_at(c, index);

	if (--k->detached == 0)
		k->state = CALLER_FREE;
}

/* Frees entry e, and lets its caller go by one when it is detached. */
void
erx_file_flight_finish(erx_file_core_t *c, uint32_t e)
{
	flight_t *f = &c->flight[e];

	if (!f->attached)
		erx_file_caller_let(c, f->kind == FLIGHT_IMAGE ? f->image : c->images + f->lane);
	f->live = false;
	f->attached = false;
	f->next = c->free_flight;
	c->free_flight = e;
}

/* What a reply's tail may leave of the bytes it lies in. */
typedef enum tail_fit {
	TAIL_WITHIN,	/* an owner's slot, whose bytes past the tail are no part of the reply */
	TAIL_EXACT	/* a reply in one piece, which ends where its tail ends */
} tail_fit_t;

/* erx_file_reply, with a reply's tail held to its bytes as fit says. */
static done_t
reply(erx_file_core_t *c, uint32_t owner, erx_file_tag_t tag, uint16_t op, const void *head, size_t head_len,
    const void *slot, size_t slot_len, tail_fit_t fit, erx_file_reply_t *out, uint8_t *copy)
{
	flight_t *f = erx_file_flight_named(c, owner, tag, op, FLIGHT_IMAGE);
	/* A reply's tail lands in the record's data slot, so it is held to that slot's bytes. */
	size_t bound = slot_len < ERX_PROG_DATA_SLOT_BYTES ? slot_len : ERX_PROG_DATA_SLOT_BYTES;
	uint64_t ring;

	if (f == NULL || (uintptr_t)slot % 8 != 0) {
		c->dropped++;
		return ((done_t){ .ok = false });
	}
	/* A detached record's image ended: nothing is written, so its reply is not read. */
	if (!f->attached) {
		erx_file_flight_finish(c, tag.entry);
		return ((done_t){ .ok = true });
	}
	if (!erx_file_reply_decode(&f->record, head, head_len, slot, bound, copy, out) ||
	    (fit == TAIL_EXACT && out->tail.len != slot_len)) {
		c->dropped++;
		return ((done_t){ .ok = false });
	}
	publish(&c->image[f->image], f->slot, out, slot);
	ring = erx_file_caller_label(c, f->image);
	erx_file_flight_finish(c, tag.entry);
	return ((done_t){ .ok = true, .ring = ring });
}

erx_file_effects_t
erx_file_reply(erx_file_core_t *c, uint32_t owner, erx_file_tag_t tag, uint16_t op, const void *head,
    size_t head_len, const void *slot, size_t slot_len, erx_file_reply_t *out, uint8_t *copy)
{
	return (erx_file_leave(c, reply(c, owner, tag, op, head, head_len, slot, slot_len, TAIL_WITHIN, out, copy)));
}

erx_file_effects_t
erx_file_reply_bytes(erx_file_core_t *c, uint32_t owner, erx_file_tag_t tag, uint16_t op, const void *bytes,
    size_t len, erx_file_reply_t *out, uint8_t *copy)
{
	const flight_t *const f = erx_file_flight_named(c, owner, tag, op, FLIGHT_IMAGE);
	size_t head = len;
	int32_t status;

	/* The head's size is the record's reply's for its status; reply refuses a short one. */
	if (f != NULL && len >= sizeof(status)) {
		memcpy(&status, bytes, sizeof(status));
		head = erx_file_reply_head_size(&f->record, status);
		if (head > len)
			head = len;
	}
	return (erx_file_leave(c, reply(c, owner, tag, op, bytes, head, (const uint8_t *)bytes + head, len - head,
	    TAIL_EXACT, out, copy)));
}

uint64_t
erx_file_dropped(const erx_file_core_t *c)
{
	return (c->dropped);
}

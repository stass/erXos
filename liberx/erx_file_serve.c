/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The serving core's rows (include/erx/file_core.h; docs/design-file-requests.md,
 * "The serving core", "Grants and opens are rows of the core" to "What the
 * core compares"): client domains' record lanes as callers of the core, the
 * owners' grant rows, each made on a live lane, each grant's own table of
 * owner opens, the checks a record passes before it reaches an owner, and the
 * one path by which each row's word comes back.
 *
 * A row's state alone says whether it holds its owner's word and whether it
 * is queued, and erx_file_row_next, a pure function, is the one place a made
 * row's state changes: row_step applies it and does what it says, queuing
 * the row or freeing its index.  Every row that carries a word ends in two
 * moves.  The event that ends it makes it queued, or a grant or a node row
 * ending until nothing rests on it, so it reaches the owner behind every record handed
 * on through the grant; a later such event finds it so and does nothing.  Its
 * word then comes back once: it leaves the row with its end record or its
 * client's close, and no state that has let it go holds it again.  An
 * owner's end ends every row of the owner in its step: each word still held
 * is queued free, and each row goes once its word is taken, a grant once its
 * table is empty too, so no row outlives its owner.
 *
 * The hand-on queue links, by queue id, records in flight, rows, cancel
 * cells and callers, each through its own one link; one function encodes a
 * queue id and one decodes it.  An end record is its row, and its tag names
 * its row's id past the records in flight, so queuing one never needs room;
 * a record waits in its entry, its checked copies in its slot's or
 * position's room and its other bytes in its caller's slot, a cancel in a
 * cancel cell of its record's place, behind its record, and a caller's end
 * behind every record and cancel of the caller.  One function,
 * erx_file_handon, links an entry onto that queue, and one, erx_file_leave,
 * is the exit of every public step: it answers the port's trigger from the
 * queue and the told mark, which erx_file_next clears when it finds the
 * queue empty, so a step cannot forget the trigger and the port wakes once
 * each time the queue fills from empty.  erx_file_next writes the message
 * under the lock from the record's entry, its room, its caller's slot and
 * the rows: the owner words of a client's record, and a close's open word,
 * are read from their rows at the take.  A lane's index is given out again
 * once its end is taken and no record from it is in flight; a grant row
 * names its lane by label, so it outlives the index.
 *
 * A node row is a row of the core's node table, made at a fill with its
 * row's open as its word, and ends as a grant does: its values emptied, or
 * the share's close, make it ending, and its close is queued once no core
 * open and no record on its row's open with the owner rests on it.
 * release/1 instead lets an idle row go in its own step, its word in the
 * call's answer.  The table gives out the row it freed last, and a row never
 * written only when no written row is free, so the rows it has written are at
 * most the most in use at once.
 */

#include <errno.h>
#include <stdatomic.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <string.h>

#include <erx/abi.h>
#include <erx/file_core.h>
#include <erx/file_lane.h>
#include <erx/shm.h>

#include "erx_avl.h"
#include "erx_file_core_impl.h"

#define	OPENS			ERX_FILE_GRANT_OPENS
/* A row's last generation, a grant row's or an open row's: the row retires when that grant or open ends. */
#define	GENERATION_LAST		UINT32_MAX

/* The places a record reached: its grant row, and the open row of its grant's table each open place names. */
typedef struct reached {
	uint32_t		grant;
	uint32_t		nplaces;
	erx_file_place_t	place[ERX_FILE_PLACES_MAX];
	uint32_t		open[ERX_FILE_PLACES_MAX];
} reached_t;

bool
erx_file_row_holds(row_state_t s)
{
	return (s == ROW_LIVE || s == ROW_ENDING || s == ROW_QUEUED || s == ROW_CLOSING || s == ROW_DEAD_QUEUED);
}

bool
erx_file_row_queued(row_state_t s)
{
	return (s == ROW_QUEUED || s == ROW_DEAD_QUEUED);
}

/*
 * The row state machine (docs/design-file-requests.md, "Every row ends once,
 * and its word comes back once"), for a grant row, an open row or a node row.  A row made is
 * ROW_LIVE, a grant or a node row, or ROW_MAKING, an open; ROW_GO frees its
 * index, which retires at its last generation.  A grant and a node row rest
 * on what is made through them, so they end ROW_ENDING until nothing rests on
 * them; an open rests on nothing and is queued at once.  An owner's end
 * leaves every row a state that needs only its word taken and, for a grant,
 * its table emptied: the owner's queued rows have left the queue first, so a
 * row that holds a word is queued again.
 */
row_next_t
erx_file_row_next(row_kind_t kind, row_state_t s, row_event_t ev)
{
#define	TO(state, act)	((row_next_t){ (uint8_t)(state), (uint8_t)(act) })
	const row_next_t stay = TO(s, ROW_STAY), go = TO(ROW_FREE, ROW_GO);
	const bool grant = kind == ROW_GRANT, open = kind == ROW_OPEN;

	/* A core open holds nothing at the owner: its end, its close and its owner's end free it at once. */
	if (kind == ROW_CORE_OPEN)
		return (s == ROW_LIVE && (ev == ROW_END || ev == ROW_CLOSE || ev == ROW_OWNER_END) ? go : stay);
	if (ev == ROW_OWNER_END) {
		if (erx_file_row_holds(s))
			return (TO(ROW_DEAD_QUEUED, ROW_QUEUE));
		/* A record of it in flight was answered EIO; nothing is with its owner any more. */
		if (s == ROW_MAKING || s == ROW_SENT || s == ROW_CLOSE_SENT)
			return (grant ? TO(ROW_DEAD, ROW_STAY) : go);
		return (stay);
	}
	switch (s) {
	case ROW_MAKING:
		if (!open)
			return (stay);
		return (ev == ROW_MADE ? TO(ROW_LIVE, ROW_STAY) : ev == ROW_MADE_LATE ? TO(ROW_QUEUED, ROW_QUEUE) :
		    ev == ROW_UNMADE ? go : stay);
	case ROW_LIVE:
		if (ev == ROW_END)
			return (open ? TO(ROW_QUEUED, ROW_QUEUE) : TO(ROW_ENDING, ROW_STAY));
		/* release/1: an idle node row goes in its own step, its word in the call's answer, with no closing. */
		if (ev == ROW_RELEASE)
			return (kind == ROW_NODE ? go : stay);
		return (ev == ROW_CLOSE && open ? TO(ROW_CLOSING, ROW_STAY) : stay);
	case ROW_ENDING:
		return (ev == ROW_EMPTY && !open ? TO(ROW_QUEUED, ROW_QUEUE) : stay);
	case ROW_QUEUED:
		return (ev == ROW_TAKEN ? TO(ROW_SENT, ROW_STAY) : stay);
	case ROW_SENT:
		return (ev == ROW_ANSWERED ? go : stay);
	case ROW_CLOSING:
		return (ev == ROW_TAKEN && open ? TO(ROW_CLOSE_SENT, ROW_STAY) : stay);
	case ROW_CLOSE_SENT:
		return (ev == ROW_CLOSED && open ? go : stay);
	case ROW_DEAD_QUEUED:
		if (ev != ROW_TAKEN)
			return (stay);
		return (grant ? TO(ROW_DEAD, ROW_STAY) : go);
	case ROW_DEAD:
		return (ev == ROW_EMPTY && grant ? go : stay);
	default:
		return (stay);
	}
#undef TO
}

static open_row_t *
open_at(erx_file_core_t *c, uint32_t g, uint32_t place)
{
	return (&c->open[(size_t)g * OPENS + place]);
}

/* The first node row's id: the grant rows' and the open rows' come before. */
static uint32_t
nodes_from(const erx_file_core_t *c)
{
	return (c->grants + c->grants * OPENS);
}

static row_kind_t
row_kind(const erx_file_core_t *c, uint32_t id)
{
	return (id < c->grants ? ROW_GRANT : id < nodes_from(c) ? ROW_OPEN : ROW_NODE);
}

/* The row an end record's id names: a grant row's index, past them an open row's place among the tables, then a node row's. */
static row_t *
row_at(erx_file_core_t *c, uint32_t id)
{
	switch (row_kind(c, id)) {
	case ROW_GRANT:
		return (&c->grant[id].row);
	case ROW_OPEN:
		return (&c->open[id - c->grants].row);
	default:
		return (&c->node[id - nodes_from(c)].row);
	}
}

static uint32_t
node_id(const erx_file_core_t *c, uint32_t n)
{
	return (nodes_from(c) + n);
}

/* The node row a core open's word names: its index in the low 32 bits, its generation in the high. */
static node_name_t
word_node(uint64_t word)
{
	return ((node_name_t){ .index = (uint32_t)word, .generation = (uint32_t)(word >> 32) });
}

static uint32_t
open_id(const erx_file_core_t *c, uint32_t g, uint32_t place)
{
	return (c->grants + g * OPENS + place);
}

/* The grant row of row id, itself or its table's, and its place in that table, ROW_NONE for a grant row. */
static uint32_t
row_grant(const erx_file_core_t *c, uint32_t id, uint32_t *place)
{
	*place = id < c->grants ? ROW_NONE : (id - c->grants) % OPENS;
	return (id < c->grants ? id : (id - c->grants) / OPENS);
}

/* The live lane label names, or NULL. */
static lane_t *
live_lane(erx_file_core_t *c, uint64_t label)
{
	uint32_t index = erx_file_caller_live(c, label);

	return (index != CALLER_NONE && index >= c->images ? &c->lane[index - c->images] : NULL);
}

static uint64_t
label_of_lane(erx_file_core_t *c, const lane_t *l)
{
	return (erx_file_caller_label(c, c->images + (uint32_t)(l - c->lane)));
}

/* A reply of a status alone. */
static erx_file_reply_t
status_reply(int32_t status)
{
	erx_file_reply_t rep = { .status = status, .size = ERX_FILE_STATUS_BYTES };

	memcpy(rep.head, &status, sizeof(status));
	return (rep);
}

/* Answers the record held at the lane's tag with a status alone. */
static void
lane_status(lane_t *l, erx_file_tag_t tag, int32_t status)
{
	erx_file_reply_t rep = status_reply(status);

	(void)erx_file_lane_answer(l->end, tag, &rep, NULL);
}

static owner_t *
live_owner(erx_file_core_t *c, uint32_t id)
{
	for (uint32_t i = 0; i < c->owners; i++)
		if (c->owner[i].live && c->owner[i].id == id)
			return (&c->owner[i]);
	return (NULL);
}

bool
erx_file_owner_live(const erx_file_core_t *c, uint32_t owner)
{
	return (owner == ERX_FILE_OWNER_SESSION || live_owner((erx_file_core_t *)c, owner) != NULL);
}

/* The live grant row number names, or ROW_NONE: numbers are drawn once, so at most one row has it. */
static uint32_t
live_grant(const erx_file_core_t *c, uint64_t number)
{
	for (uint32_t i = 0; i < c->grants; i++)
		if (c->grant[i].row.state == ROW_LIVE && c->grant[i].number == number)
			return (i);
	return (ROW_NONE);
}

static uint64_t
open_number(erx_file_core_t *c, uint32_t g, uint32_t place)
{
	return ((uint64_t)open_at(c, g, place)->row.generation << 32 | (g * OPENS + place));
}

/* The live open row number names by place and generation, of any grant, or NULL. */
static open_row_t *
numbered_open(const erx_file_core_t *c, uint64_t number, uint32_t *g, uint32_t *place)
{
	uint32_t index = (uint32_t)number;
	open_row_t *o;

	*g = index / OPENS;
	*place = index % OPENS;
	if (*g >= c->grants || *place >= c->grant[*g].fresh)
		return (NULL);
	o = &c->open[(size_t)*g * OPENS + *place];
	return (o->row.state == ROW_LIVE && o->row.generation == number >> 32 ? o : NULL);
}

/* The live open row of a grant made on lane label that number names, or NULL. */
static open_row_t *
named_open(erx_file_core_t *c, uint64_t label, uint64_t number, uint32_t *g, uint32_t *place)
{
	open_row_t *o = numbered_open(c, number, g, place);

	return (o != NULL && c->grant[*g].lane == label ? o : NULL);
}


static void	row_step(erx_file_core_t *, uint32_t id, row_event_t);

/* The rows' ids end here. */
static uint32_t
rows_end(const erx_file_core_t *c)
{
	return (nodes_from(c) + c->nodes);
}

/*
 * How many queue ids kind takes in c: one for each record in flight, row,
 * cancel cell, caller, description and owner.  The one place a kind's count
 * is written; erx_file_queue_lay lays the kinds out from it.
 */
static uint32_t
queue_count(const erx_file_core_t *c, queue_kind_t kind)
{
	uint32_t n = 0;

	switch (kind) {
	case QUEUE_RECORD:
		n = c->flights;
		break;
	case QUEUE_ROW:
		n = rows_end(c);
		break;
	case QUEUE_CELL:
		n = c->flights * CELLS_A_PLACE;
		break;
	case QUEUE_CALLER:
		n = c->images + c->lanes;
		break;
	case QUEUE_DESCRIPTION:
		n = c->opens;
		break;
	case QUEUE_OWNER:
		n = c->owners;
		break;
	}
	return (n);
}

/* Lays out where each kind's queue ids begin, in queue_kind_t's order, for a core init has sized. */
void
erx_file_queue_lay(erx_file_core_t *c)
{
	c->queue_from[0] = 0;
	for (uint32_t k = 1; k < QUEUE_KINDS; k++)
		c->queue_from[k] = c->queue_from[k - 1] + queue_count(c, (queue_kind_t)(k - 1));
}

uint32_t
erx_file_queue_id(const erx_file_core_t *c, queue_kind_t kind, uint32_t index)
{
	return (c->queue_from[kind] + index);
}

/*
 * The kind and index of queue id id: the last kind whose ids begin at or
 * below it.  An id past every kind's is the last kind's at an index past
 * its count, which no caller's check of a tag's id passes.
 */
queue_item_t
erx_file_queue_item(const erx_file_core_t *c, uint32_t id)
{
	uint32_t k = QUEUE_KINDS - 1;

	while (id < c->queue_from[k])
		k--;
	return ((queue_item_t){ .kind = (queue_kind_t)k, .index = id - c->queue_from[k] });
}

/*
 * The one link of the entry a queue id names: a record's entry, a row, a
 * cancel cell, a caller, a description or an owner.
 */
uint32_t *
erx_file_queue_link(erx_file_core_t *c, uint32_t id)
{
	queue_item_t it = erx_file_queue_item(c, id);
	uint32_t *link = NULL;

	switch (it.kind) {
	case QUEUE_RECORD:
		link = &c->flight[it.index].next;
		break;
	case QUEUE_ROW:
		link = &row_at(c, it.index)->next;
		break;
	case QUEUE_CELL:
		link = &c->cell[it.index].next;
		break;
	case QUEUE_CALLER:
		link = &erx_file_caller_at(c, it.index)->next;
		break;
	case QUEUE_DESCRIPTION:
		link = &c->description[it.index].next;
		break;
	case QUEUE_OWNER:
		link = &c->owner[it.index].next;
		break;
	}
	return (link);
}

void
erx_file_handon(erx_file_core_t *c, queue_kind_t kind, uint32_t index)
{
	uint32_t id = erx_file_queue_id(c, kind, index);

	*erx_file_queue_link(c, id) = QUEUE_NONE;
	if (c->queue_tail == QUEUE_NONE)
		c->queue_head = id;
	else
		*erx_file_queue_link(c, c->queue_tail) = id;
	c->queue_tail = id;
	if (kind == QUEUE_RECORD)
		c->flight[index].queued = true;
}

/*
 * A caller's end goes behind everything its end's step queued, and counts as
 * a detached record, so its index is not given out while the queue links it.
 */
void
erx_file_caller_end(erx_file_core_t *c, uint32_t index)
{
	erx_file_caller_at(c, index)->detached++;
	erx_file_handon(c, QUEUE_CALLER, index);
}

/*
 * The one exit of every public step: its effects, whose port is answered
 * from the queue, when it holds something the port has not been told of
 * since erx_file_next last found it empty.
 */
erx_file_effects_t
erx_file_leave(erx_file_core_t *c, done_t done)
{
	erx_file_effects_t fx = { .ok = done.ok, .ring = done.ring, .lack = done.lack,
	    .spare = erx_file_reserve_spare(&c->reserve), .let_go = done.let_go };

	fx.port = c->queue_head != QUEUE_NONE && !c->told;
	if (fx.port)
		c->told = true;
	return (fx);
}

/*
 * Two cells a place suffice ("A cancel goes behind its record"): a place's
 * second cancel while its first is queued is for a newer record, sent only
 * after the older one's reply, and a third needs the second record handed
 * on, which the queue does only after it has taken the first cell.  A record
 * is cancelled once, so a caller that cancels again queues nothing.
 */
void
erx_file_cancel_queue(erx_file_core_t *c, uint32_t e)
{
	flight_t *f = &c->flight[e];

	if (f->cancelled)
		return;
	for (uint32_t k = 0; k < CELLS_A_PLACE; k++) {
		uint32_t cell = f->place * CELLS_A_PLACE + k;

		if (c->cell[cell].generation != 0)
			continue;
		c->cell[cell] = (cancel_cell_t){ .entry = e, .generation = f->generation };
		f->cancelled = true;
		erx_file_handon(c, QUEUE_CELL, cell);
		return;
	}
}

/* Whether grant g's table is full: no row never written and none free. */
static bool
table_full(const grant_t *gr)
{
	return (gr->fresh == OPENS && gr->free_head == ROW_NONE);
}

/* Takes a row of grant g's table, the longest free first; admit has seen that the table is not full. */
static uint32_t
open_take(erx_file_core_t *c, uint32_t g)
{
	grant_t *gr = &c->grant[g];
	uint32_t place, generation;

	if (gr->fresh < OPENS) {
		/* A row never written, free since the core began: its first open has generation 1. */
		place = gr->fresh++;
		generation = 1;
	} else {
		place = gr->free_head;
		generation = open_at(c, g, place)->row.generation + 1;
		gr->free_head = open_at(c, g, place)->row.next;
		if (gr->free_head == ROW_NONE)
			gr->free_tail = ROW_NONE;
	}
	*open_at(c, g, place) = (open_row_t){ .row = { .generation = generation, .state = ROW_MAKING } };
	gr->used++;
	return (place);
}

/* A grant whose table has no row in use: its end record is queued, or an ended owner's grant goes. */
static void
grant_settle(erx_file_core_t *c, uint32_t g)
{
	if (c->grant[g].used == 0)
		row_step(c, g, ROW_EMPTY);
}

/*
 * Whether live node row nr is idle, the rule by which release/1 lets a row go
 * and the share closes one: no core open on it and no record on its row's
 * open with the owner, so a row in use and a read in flight on a row's open
 * are never let go.
 */
static bool
node_is_idle(const node_row_t *nr)
{
	return (nr->cores == 0 && nr->with == 0);
}

/*
 * A node row with nothing resting on it: one ending has its close queued, and
 * a live one a report emptied ends, since a row lasts only while it holds
 * values or something rests on it.  A refill that empties its row and is not
 * taken leaves the row for the row's next fill (fill_take), an idle row that
 * eviction or release/1 ends.
 */
static void
node_settle(erx_file_core_t *c, uint32_t n)
{
	const node_row_t *nr = &c->node[n];

	if (!node_is_idle(nr))
		return;
	if (nr->row.state == ROW_ENDING)
		row_step(c, node_id(c, n), ROW_EMPTY);
	else if (nr->row.state == ROW_LIVE && !nr->filled)
		row_step(c, node_id(c, n), ROW_END);
}

/* Links live node row n at the most recently used end of its owner's list. */
static void
use_link(erx_file_core_t *c, uint32_t n)
{
	node_row_t *nr = &c->node[n];
	owner_t *o = live_owner(c, nr->owner);

	nr->use_prev = o->use_tail;
	nr->use_next = ROW_NONE;
	if (o->use_tail == ROW_NONE)
		o->use_head = n;
	else
		c->node[o->use_tail].use_next = n;
	o->use_tail = n;
}

static void
use_unlink(erx_file_core_t *c, uint32_t n)
{
	node_row_t *nr = &c->node[n];
	owner_t *o = live_owner(c, nr->owner);

	if (nr->use_prev == ROW_NONE)
		o->use_head = nr->use_next;
	else
		c->node[nr->use_prev].use_next = nr->use_next;
	if (nr->use_next == ROW_NONE)
		o->use_tail = nr->use_prev;
	else
		c->node[nr->use_next].use_prev = nr->use_prev;
}

/*
 * The one place an order by use moves forward: live row n becomes the most
 * recently used of its owner's rows, and its page p, when one is named, of
 * its owner's pages.  A fill, a report that keeps a row, a core open and a
 * core read each use it; the share's eviction and release/1 read the orders
 * from their least recently used ends.
 */
static void
used(erx_file_core_t *c, uint32_t n, page_record_t *p)
{
	owner_t *o = live_owner(c, c->node[n].owner);

	use_unlink(c, n);
	use_link(c, n);
	if (p == NULL || p == o->pages_tail)
		return;
	if (p->prev == NULL)
		o->pages_head = p->next;
	else
		p->prev->next = p->next;
	p->next->prev = p->prev;
	p->prev = o->pages_tail;
	p->next = NULL;
	o->pages_tail->next = p;
	o->pages_tail = p;
}

/*
 * The one function a page leaves the core by (docs/design-file-requests.md,
 * "A reply's offer in C"): out of its row's tree and its owner's list by use,
 * onto its owner's list of dropped pages, where it still counts in the
 * share, as leaving, until erx_file_next takes its word.  The owner is queued
 * when its list goes from empty to one page, and never again while the list
 * holds one.
 */
static void
page_drop(erx_file_core_t *c, owner_t *o, node_row_t *nr, page_record_t *p)
{
	erx_avl_unlink(&nr->pages, &p->link);
	if (p->prev == NULL)
		o->pages_head = p->next;
	else
		p->prev->next = p->next;
	if (p->next == NULL)
		o->pages_tail = p->prev;
	else
		p->next->prev = p->prev;
	p->prev = p->next = NULL;
	o->leaving += ERX_FILE_FILL_CELL + ERX_FILE_FILL_PAGE;
	if (o->drop_tail == NULL) {
		o->drop_head = p;
		erx_file_handon(c, QUEUE_OWNER, (uint32_t)(o - c->owner));
	} else {
		o->drop_tail->next = p;
	}
	o->drop_tail = p;
}

/*
 * Row n's values go, attributes, names and pages together: each page to its
 * owner's dropped list, each name's cell back to the owner's set with its
 * charge.  A row holds values only while it is live, so its owner is live.
 */
static void
values_empty(erx_file_core_t *c, uint32_t n)
{
	node_row_t *nr = &c->node[n];
	owner_t *o;
	erx_avl_t *a;

	if (!nr->filled)
		return;
	o = live_owner(c, nr->owner);
	while ((a = nr->pages) != NULL)
		page_drop(c, o, nr, ERX_CONTAINER(a, page_record_t, link));
	while ((a = nr->names) != NULL) {
		erx_avl_unlink(&nr->names, a);
		erx_cells_free(&o->cells, ERX_CONTAINER(a, name_cell_t, link));
		o->charged -= ERX_FILE_FILL_CELL;
	}
	nr->filled = false;
	nr->complete = false;
}

/* Owner o's row of qid path, live or closing, or ROW_NONE. */
static uint32_t
node_by_path(erx_file_core_t *c, const owner_t *o, uint64_t path)
{
	for (erx_avl_t *a = o->rows; a != NULL;) {
		node_row_t *nr = ERX_CONTAINER(a, node_row_t, by_path);

		if (nr->path == path)
			return ((uint32_t)(nr - c->node));
		a = path < nr->path ? a->left : a->right;
	}
	return (ROW_NONE);
}

static void
rows_link(erx_file_core_t *c, owner_t *o, uint32_t n)
{
	erx_avl_t **slot = &o->rows, *parent = NULL;

	while (*slot != NULL) {
		parent = *slot;
		slot = c->node[n].path < ERX_CONTAINER(parent, node_row_t, by_path)->path ? &parent->left : &parent->right;
	}
	erx_avl_link(&o->rows, parent, slot, &c->node[n].by_path);
}

/*
 * Frees row id's index, or retires it after its last generation: an open row
 * leaves its table's rows in use, and a free node row is the next its table
 * gives out.
 */
static void
row_free(erx_file_core_t *c, uint32_t id)
{
	row_t *r = row_at(c, id);
	uint32_t place, g;
	grant_t *gr;

	r->state = r->generation == GENERATION_LAST ? ROW_RETIRED : ROW_FREE;
	if (row_kind(c, id) == ROW_NODE) {
		node_row_t *nr = &c->node[id - nodes_from(c)];
		owner_t *o = live_owner(c, nr->owner);

		/* Its charge leaves with its memory; an ended owner's tree and charges went at its end. */
		if (o != NULL) {
			erx_avl_unlink(&o->rows, &nr->by_path);
			o->charged -= ERX_FILE_FILL_CELL + o->price;
			o->leaving -= ERX_FILE_FILL_CELL + o->price;
		}
		if (r->state == ROW_FREE) {
			r->next = c->node_free;
			c->node_free = id - nodes_from(c);
		}
		return;
	}
	g = row_grant(c, id, &place);
	gr = &c->grant[g];
	if (place == ROW_NONE)
		return;
	gr->used--;
	if (r->state == ROW_RETIRED)
		return;
	r->next = ROW_NONE;
	if (gr->free_tail == ROW_NONE)
		gr->free_head = place;
	else
		open_at(c, g, gr->free_tail)->row.next = place;
	gr->free_tail = place;
}

/*
 * Steps row id by ev as erx_file_row_next says: the row keeps no word in a
 * state that holds none, a node row that stops being live leaves its owner's
 * list by use and is counted as leaving, and the row is queued or freed; a grant or a node row whose
 * step may have left nothing resting on it settles, as does the grant of an
 * open that goes.
 */
static void
row_step(erx_file_core_t *c, uint32_t id, row_event_t ev)
{
	row_kind_t kind = row_kind(c, id);
	uint32_t place, g = kind == ROW_NODE ? ROW_NONE : row_grant(c, id, &place);
	row_t *r = row_at(c, id);
	bool core = kind == ROW_OPEN && open_at(c, g, place)->core;
	uint64_t word = r->word;
	row_next_t n = erx_file_row_next(core ? ROW_CORE_OPEN : kind, (row_state_t)r->state, ev);

	if (kind == ROW_NODE && r->state == ROW_LIVE && n.state != ROW_LIVE) {
		owner_t *o = live_owner(c, c->node[id - nodes_from(c)].owner);

		/* A row no longer live is leaving: it counts until row_free, as a dropped page until it is taken. */
		o->leaving += ERX_FILE_FILL_CELL + o->price;
		use_unlink(c, id - nodes_from(c));
		values_empty(c, id - nodes_from(c));
	}
	r->state = n.state;
	if (!erx_file_row_holds((row_state_t)r->state))
		r->word = 0;
	switch (n.act) {
	case ROW_QUEUE:
		erx_file_handon(c, QUEUE_ROW, id);
		break;
	case ROW_GO:
		row_free(c, id);
		if (core)
			erx_file_node_let(c, word_node(word), NODE_CORE_OPEN);
		if (kind == ROW_OPEN)
			grant_settle(c, g);
		break;
	default:
		if (kind == ROW_GRANT && ev != ROW_EMPTY)
			grant_settle(c, g);
		else if (kind == ROW_NODE && ev != ROW_EMPTY)
			node_settle(c, id - nodes_from(c));
		break;
	}
}

/* The node table gives out the row it freed last, and a row never written only when no written row is free. */
static uint32_t
node_take(erx_file_core_t *c, uint32_t *generation)
{
	uint32_t n;

	if (c->node_free != ROW_NONE) {
		n = c->node_free;
		c->node_free = c->node[n].row.next;
		*generation = c->node[n].row.generation + 1;
		return (n);
	}
	if (c->node_fresh == c->nodes)
		return (ROW_NONE);
	/* A row never written, free since the core began: its first row has generation 1. */
	*generation = 1;
	return (c->node_fresh++);
}

node_name_t
erx_file_node_make(erx_file_core_t *c, uint32_t owner, uint64_t path, uint64_t word)
{
	owner_t *o = live_owner(c, owner);
	uint32_t n, generation;

	if (o == NULL || (n = node_take(c, &generation)) == ROW_NONE)
		return ((node_name_t){ .index = ROW_NONE });
	c->node[n] = (node_row_t){ .row = { .word = word, .generation = generation, .state = ROW_LIVE }, .owner = owner,
	    .path = path };
	use_link(c, n);
	rows_link(c, o, n);
	o->charged += ERX_FILE_FILL_CELL + o->price;
	return ((node_name_t){ .index = n, .generation = generation });
}

/*
 * The one lookup of a node row by its name: the row of that index while it
 * has that generation and has not gone, so a holder that outlived its row
 * finds nothing rather than the row given out next.  ROW_NONE when none.
 */
static uint32_t
node_named(const erx_file_core_t *c, node_name_t name)
{
	const node_row_t *nr;

	if (name.index >= c->node_fresh)
		return (ROW_NONE);
	nr = &c->node[name.index];
	if (nr->row.generation != name.generation || nr->row.state == ROW_FREE || nr->row.state == ROW_RETIRED)
		return (ROW_NONE);
	return (name.index);
}

void
erx_file_node_touch(erx_file_core_t *c, node_name_t name)
{
	uint32_t n = node_named(c, name);

	if (n == ROW_NONE || c->node[n].row.state != ROW_LIVE)
		return;
	used(c, n, NULL);
}

static uint32_t *
node_rest(erx_file_core_t *c, uint32_t n, node_rest_t rest)
{
	return (rest == NODE_CORE_OPEN ? &c->node[n].cores : &c->node[n].with);
}

void
erx_file_node_hold(erx_file_core_t *c, node_name_t name, node_rest_t rest)
{
	uint32_t n = node_named(c, name);

	if (n != ROW_NONE)
		(*node_rest(c, n, rest))++;
}

void
erx_file_node_let(erx_file_core_t *c, node_name_t name, node_rest_t rest)
{
	uint32_t n = node_named(c, name);

	if (n == ROW_NONE || *node_rest(c, n, rest) == 0)
		return;
	(*node_rest(c, n, rest))--;
	node_settle(c, n);
}

void
erx_file_node_empty(erx_file_core_t *c, node_name_t name)
{
	uint32_t n = node_named(c, name);

	if (n != ROW_NONE)
		row_step(c, node_id(c, n), ROW_END);
}

/* The least recently used idle node row of owner, or ROW_NONE when it has none. */
static uint32_t
node_idle(const erx_file_core_t *c, const owner_t *o)
{
	for (uint32_t n = o->use_head; n != ROW_NONE; n = c->node[n].use_next)
		if (node_is_idle(&c->node[n]))
			return (n);
	return (ROW_NONE);
}

bool
erx_file_node_close_idle(erx_file_core_t *c, uint32_t owner)
{
	owner_t *o = live_owner(c, owner);
	uint32_t n = o == NULL ? ROW_NONE : node_idle(c, o);

	if (n == ROW_NONE)
		return (false);
	row_step(c, node_id(c, n), ROW_END);
	return (true);
}

static done_t
release(erx_file_core_t *c, uint32_t owner, erx_file_back_t *back)
{
	owner_t *o = live_owner(c, owner);
	uint32_t n = o == NULL ? ROW_NONE : node_idle(c, o);

	*back = (erx_file_back_t){ .kind = ERX_FILE_BACK_NONE };
	if (n == ROW_NONE)
		return ((done_t){ .ok = false });
	*back = (erx_file_back_t){ .kind = ERX_FILE_BACK_CLUNK, .word = c->node[n].row.word };
	row_step(c, node_id(c, n), ROW_RELEASE);
	return ((done_t){ .ok = true });
}

erx_file_effects_t
erx_file_release(erx_file_core_t *c, uint32_t owner, erx_file_back_t *back)
{
	return (erx_file_leave(c, release(c, owner, back)));
}

/* Grant row g ends: no record finds it, each of its live owner opens ends, and its end record follows its last open. */
static void
grant_end(erx_file_core_t *c, uint32_t g)
{
	row_step(c, g, ROW_END);
	for (uint32_t i = 0; i < c->grant[g].fresh; i++)
		row_step(c, open_id(c, g, i), ROW_END);
}

bool
erx_file_lane_up(erx_file_core_t *c, erx_file_lane_server_t *end, uint64_t domain, uint64_t *label)
{
	for (uint32_t i = 0; i < c->lanes; i++)
		if (c->lane[i].caller.state == CALLER_LIVE && c->lane[i].domain == domain)
			return (false);
	for (uint32_t i = 0; i < c->lanes; i++) {
		lane_t *l = &c->lane[i];

		if (!erx_file_caller_give(c, c->images + i, label))
			continue;
		l->domain = domain;
		l->end = end;
		for (uint32_t p = 0; p < ERX_FILE_LANE_POSITIONS; p++)
			l->entry[p] = FLIGHT_NONE;
		return (true);
	}
	return (false);
}

static done_t
lane_down(erx_file_core_t *c, uint64_t label)
{
	lane_t *l = live_lane(c, label);

	if (l == NULL)
		return ((done_t){ .ok = false });
	for (uint32_t p = 0; p < ERX_FILE_LANE_POSITIONS; p++) {
		if (l->entry[p] == FLIGHT_NONE)
			continue;
		c->flight[l->entry[p]].attached = false;
		l->caller.detached++;
		erx_file_cancel_queue(c, l->entry[p]);
		l->entry[p] = FLIGHT_NONE;
	}
	l->caller.state = CALLER_ENDED;
	for (uint32_t g = 0; g < c->grants; g++)
		if (c->grant[g].row.state == ROW_LIVE && c->grant[g].lane == label)
			grant_end(c, g);
	/* Its end goes behind its records, their cancels and its grants' end records. */
	erx_file_caller_end(c, c->images + (uint32_t)(l - c->lane));
	return ((done_t){ .ok = true });
}

erx_file_effects_t
erx_file_lane_down(erx_file_core_t *c, uint64_t label)
{
	return (erx_file_leave(c, lane_down(c, label)));
}

static bool
readable(const open_row_t *o)
{
	return (o->access == ERX_FILE_ACCESS_READ || o->access == ERX_FILE_ACCESS_RDWR);
}

static bool
writable(const open_row_t *o)
{
	return (o->access == ERX_FILE_ACCESS_WRITE || o->access == ERX_FILE_ACCESS_RDWR);
}

/*
 * Checks 6 and 7 of "What the core compares", in the rung-3 owner's order
 * (admit/3 in erx_fs_owner.erl): an open's or a held mkdir's room in its
 * grant's table, then what an operation on an open needs of its access and
 * kind.  o is the record's open row when its first place is an open field.
 */
static int
admit_op(const erx_file_record_t *r, const grant_t *g, const open_row_t *o)
{
	switch (r->op->number) {
	case ERX_FILE_OP_OPEN: {
		erx_file_open_head_t h;

		memcpy(&h, r->head, sizeof(h));
		if (table_full(g))
			return (EMFILE);
		if (h.access == ERX_FILE_ACCESS_NONE && (h.flags & (ERX_FILE_OPEN_CREATE | ERX_FILE_OPEN_TRUNC)) != 0)
			return (EINVAL);
		return (0);
	}
	case ERX_FILE_OP_MKDIR: {
		erx_file_mkdir_head_t h;

		memcpy(&h, r->head, sizeof(h));
		return (h.hold && table_full(g) ? EMFILE : 0);
	}
	case ERX_FILE_OP_READ:
		return (readable(o) ? 0 : EBADF);
	case ERX_FILE_OP_READDIR:
		if (!readable(o))
			return (EBADF);
		return ((o->qid.type & ERX_P9_QTDIR) != 0 ? 0 : ENOTDIR);
	case ERX_FILE_OP_WRITE:
		return (writable(o) ? 0 : EBADF);
	case ERX_FILE_OP_FSYNC:
		return (o->access != ERX_FILE_ACCESS_NONE ? 0 : EBADF);
	case ERX_FILE_OP_LOCK: {
		erx_file_lock_head_t h;

		memcpy(&h, r->head, sizeof(h));
		if (h.type == ERX_FILE_LOCK_TYPE_RDLCK)
			return (readable(o) ? 0 : EBADF);
		return (h.type == ERX_FILE_LOCK_TYPE_WRLCK && !writable(o) ? EBADF : 0);
	}
	case ERX_FILE_OP_REMOVE:
		if (o->access != ERX_FILE_ACCESS_NONE)
			return (EBADF);
		return (o->walked ? 0 : EBUSY);
	case ERX_FILE_OP_RENAME_OPEN:
		if (o->access != ERX_FILE_ACCESS_NONE)
			return (EBADF);
		return (o->walked ? 0 : EXDEV);
	default:
		return (0);
	}
}

/*
 * Checks 2 and 3 of "What the core compares" for place p of a record from
 * the lane with label: a grant place names a live grant made on the lane
 * (EACCES), an open place a live open of a grant made on it.  Any other open
 * number, ending, closed, ended with its owner, of another lane's grant or
 * never given, is one the server ended, and answers EIO.  0 with its grant
 * row and its open's place.
 */
static int
place_check(erx_file_core_t *c, uint64_t label, const erx_file_place_t *p, uint32_t *g, uint32_t *open)
{
	*open = ROW_NONE;
	if (p->kind == ERX_FILE_PLACE_GRANT) {
		*g = live_grant(c, p->number);
		return (*g == ROW_NONE || c->grant[*g].lane != label ? EACCES : 0);
	}
	return (named_open(c, label, p->number, g, open) != NULL ? 0 : EIO);
}

/*
 * "What the core compares", checks 1 to 7, of record r from lane l, whose
 * peer is the sending domain (check 1; the decoder made check 8): every
 * place passes check 2 or 3 first; the first gives the record's one grant,
 * and every later place must be that grant or an open of its table (check
 * 4).  0 with what it reached, or the errno to answer.
 */
static int
admit(erx_file_core_t *c, const lane_t *l, const erx_file_record_t *r, reached_t *at)
{
	uint64_t label = label_of_lane(c, l);
	const open_row_t *first = NULL;
	int error;

	at->nplaces = erx_file_record_places(r, at->place);
	for (uint32_t k = 0; k < at->nplaces; k++) {
		uint32_t g;

		if ((error = place_check(c, label, &at->place[k], &g, &at->open[k])) != 0)
			return (error);
		if (k == 0)
			at->grant = g;
		else if (g != at->grant)
			return (EXDEV);
	}
	/* An open field, not a walk from an open: the operation acts on the open itself. */
	if (at->nplaces > 0 && at->place[0].kind == ERX_FILE_PLACE_OPEN &&
	    !(erx_file_nodes[r->op->fields].rules & ERX_FILE_RULE_PLACE))
		first = open_at(c, at->grant, at->open[0]);
	if (erx_file_record_writes(r) && c->grant[at->grant].rights != ERX_FILE_RW)
		return (EROFS);
	return (admit_op(r, &c->grant[at->grant], first));
}

/* Whether r makes an owner open when its owner answers it ok: an open, or a mkdir with hold. */
static bool
makes_open(const erx_file_record_t *r)
{
	erx_file_mkdir_head_t h;

	if (r->op->number == ERX_FILE_OP_OPEN)
		return (true);
	if (r->op->number != ERX_FILE_OP_MKDIR)
		return (false);
	memcpy(&h, r->head, sizeof(h));
	return (h.hold != 0);
}

/* A lane's record leaves the flights: each core open it named lets go of the node row it rested on. */
static void
lane_finish(erx_file_core_t *c, uint32_t e)
{
	flight_t *f = &c->flight[e];

	for (uint32_t k = 0; k < ERX_FILE_PLACES_MAX; k++)
		if (f->node[k] != ROW_NONE)
			erx_file_node_let(c, (node_name_t){ .index = f->node[k], .generation = f->node_generation[k] },
			    NODE_RECORD);
	erx_file_flight_finish(c, e);
}

/* Owner o's row of path when it is live and holds its values, or ROW_NONE: only such a row answers. */
static uint32_t
resident(erx_file_core_t *c, const owner_t *o, uint64_t path)
{
	uint32_t n = node_by_path(c, o, path);

	return (n != ROW_NONE && c->node[n].row.state == ROW_LIVE && c->node[n].filled ? n : ROW_NONE);
}

/* The resident row open op of owner o rests on: a core open's own, an owner open's by its qid path. */
static uint32_t
open_resident(erx_file_core_t *c, const owner_t *o, const open_row_t *op)
{
	uint32_t n;

	if (!op->core)
		return (resident(c, o, op->qid.path));
	n = node_named(c, word_node(op->row.word));
	return (n != ROW_NONE && c->node[n].row.state == ROW_LIVE && c->node[n].filled ? n : ROW_NONE);
}

static erx_file_qid_t
row_qid(const node_row_t *nr)
{
	return ((erx_file_qid_t){ .type = nr->attr.qid.e0, .version = nr->attr.qid.e1, .path = nr->attr.qid.e2 });
}

static bool
row_is(const node_row_t *nr, uint32_t type)
{
	return ((nr->attr.mode & ERX_P9_S_IFMT) == type);
}

/* The cell of complete names nr whose bytes are b's len, or NULL. */
static const name_cell_t *
name_find(const node_row_t *nr, const uint8_t *b, uint32_t len)
{
	const erx_avl_t *at = nr->names;

	while (at != NULL) {
		const name_cell_t *nc = ERX_CONTAINER(at, const name_cell_t, link);
		int d = erx_name_cmp(b, len, nc->bytes, nc->len);

		if (d == 0)
			return (nc);
		at = d < 0 ? at->left : at->right;
	}
	return (NULL);
}

/* What the core's walk of a place came to. */
typedef enum walked {
	WALK_REACHED,	/* every name found: the reached row and each name's qid */
	WALK_ABSENT,	/* the first name absent from complete names: ENOENT */
	WALK_OWNER	/* only the owner can answer it */
} walked_t;

/* A qid packed as protocols/9p.txt packs one: type, version and path, little-endian. */
static void
qid_pack(uint8_t *b, erx_file_qid_t q)
{
	b[0] = q.type;
	for (int i = 0; i < 4; i++)
		b[1 + i] = (uint8_t)(q.version >> (8 * i));
	for (int i = 0; i < 8; i++)
		b[5 + i] = (uint8_t)(q.path >> (8 * i));
}

/*
 * Walks place p of r, owner o's, from resident row n through complete names
 * ("A directory's names are absent or complete"): each name is read from
 * the record's checked copy, a 2-byte length and its bytes, and leads to the
 * resident row of the path its cell names, whose own qid is packed into
 * qids, 13 bytes a name.  A name absent past the first, a row not resident,
 * and a link the place would follow or one met before the last name are the
 * owner's to answer.
 */
static walked_t
walk(erx_file_core_t *c, const owner_t *o, const erx_file_record_t *r, const erx_file_place_t *p, uint32_t *n,
    uint8_t *qids)
{
	const uint8_t *b = r->tail.copy + p->at;
	uint32_t at = 0;

	if (p->names == 0 && row_is(&c->node[*n], ERX_P9_S_IFLNK) && p->link == ERX_FILE_LINK_FOLLOW)
		return (WALK_OWNER);
	for (uint32_t i = 0; i < p->names; i++) {
		const name_cell_t *nc;
		uint32_t len = (uint32_t)b[at] | (uint32_t)b[at + 1] << 8;

		if (!c->node[*n].complete)
			return (WALK_OWNER);
		nc = name_find(&c->node[*n], b + at + 2, len);
		at += 2 + len;
		if (nc == NULL)
			return (i == 0 ? WALK_ABSENT : WALK_OWNER);
		if ((*n = resident(c, o, nc->path)) == ROW_NONE)
			return (WALK_OWNER);
		if (row_is(&c->node[*n], ERX_P9_S_IFLNK) && (i + 1 < p->names || p->link == ERX_FILE_LINK_FOLLOW))
			return (WALK_OWNER);
		qid_pack(qids + 13 * i, row_qid(&c->node[*n]));
	}
	return (WALK_REACHED);
}

/*
 * Answers r at the lane's tag with an ok reply whose head's first head_len
 * bytes are head and whose tail is the core's answer slot's first bytes:
 * the reply is decoded as an owner's would be and published the same way.
 */
static void
lane_reply(erx_file_core_t *c, lane_t *l, erx_file_tag_t tag, const erx_file_record_t *r, const void *head,
    size_t head_len, size_t slot_len)
{
	erx_file_reply_t out;

	if (erx_file_reply_decode(r, head, head_len, c->answer, slot_len, c->answer_copy, &out))
		(void)erx_file_lane_answer(l->end, tag, &out, c->answer);
	else
		lane_status(l, tag, EIO);
}

/*
 * A read of resident row n's bytes into the answer slot: true with their
 * count when every page the range needs is resident, false when one is not
 * and the owner reads it.  A read at or past the size answers no bytes.
 * Each page it copies is used, so the row and that page become their
 * owner's most recently used.
 */
static bool
read_resident(erx_file_core_t *c, uint32_t n, uint64_t offset, uint32_t count, uint32_t *got)
{
	const node_row_t *nr = &c->node[n];
	uint64_t size = nr->attr.size, want;

	*got = 0;
	if (offset >= size || count == 0)
		return (true);
	want = size - offset < count ? size - offset : count;
	for (uint64_t at = offset; at < offset + want;) {
		uint64_t index = at / ERX_FILE_FILL_PAGE, in = at % ERX_FILE_FILL_PAGE;
		uint64_t take = ERX_FILE_FILL_PAGE - in < offset + want - at ? ERX_FILE_FILL_PAGE - in : offset + want - at;
		erx_avl_t *t = nr->pages;
		page_record_t *p = NULL;

		while (t != NULL && (p = ERX_CONTAINER(t, page_record_t, link))->index != index)
			t = index < p->index ? t->left : t->right;
		if (t == NULL)
			return (false);
		used(c, n, p);
		memcpy(c->answer + (at - offset), p->bytes + in, (size_t)take);
		at += take;
	}
	*got = (uint32_t)want;
	return (true);
}

/*
 * Opens resident row n for r at the core ("Two kinds of open"): a row of
 * the record's grant's table, live at once, whose word names the node row
 * and which rests on it.  Its number answers r with qids, k of them.
 */
static void
core_open(erx_file_core_t *c, lane_t *l, erx_file_tag_t tag, const erx_file_record_t *r, const reached_t *at,
    uint32_t n, uint32_t k)
{
	erx_file_open_head_t h;
	erx_file_open_reply_t rep = { .qids = 13 * k };
	uint32_t place = open_take(c, at->grant);
	open_row_t *o = open_at(c, at->grant, place);
	node_name_t name = { .index = n, .generation = c->node[n].row.generation };

	memcpy(&h, r->head, sizeof(h));
	*o = (open_row_t){ .row = { .generation = o->row.generation, .state = ROW_LIVE,
	    .word = (uint64_t)name.generation << 32 | name.index }, .qid = row_qid(&c->node[n]), .access = h.access,
	    .append = (h.flags & ERX_FILE_OPEN_APPEND) != 0, .walked = at->place[0].names > 0, .core = true };
	erx_file_node_hold(c, name, NODE_CORE_OPEN);
	erx_file_node_touch(c, name);
	rep.open = open_number(c, at->grant, place);
	lane_reply(c, l, tag, r, &rep, sizeof(rep), rep.qids);
}

/*
 * Whether open r through place p may be one the core makes ("Two kinds of
 * open"), before its walk: one that changes nothing, since every open that
 * writes, creates or truncates is the owner's whatever the walk meets (a
 * create makes the name complete names lack); with no access only through
 * no name, since remove and rename_open act on the entry an owner open's
 * word keeps.
 */
static bool
open_holds(const erx_file_record_t *r, const erx_file_place_t *p)
{
	erx_file_open_head_t h;

	memcpy(&h, r->head, sizeof(h));
	/* Only flags known to do nothing at an open that writes nothing: any other, a new one among them, is the owner's. */
	return (!erx_file_record_writes(r) && (h.flags & ~(uint32_t)(ERX_FILE_OPEN_DIRECTORY | ERX_FILE_OPEN_APPEND)) == 0 &&
	    (h.access != ERX_FILE_ACCESS_NONE || p->names == 0));
}

/*
 * Whether open r, which holds only (open_holds), may hold the row nr its
 * walk reached: for reading only within both the row's open's access and
 * its last fill's.  Its directory flag on a node that is not one, and every
 * other refusal of the node's type, the owner answers.
 */
static bool
core_opens(const erx_file_record_t *r, const node_row_t *nr)
{
	erx_file_open_head_t h;

	memcpy(&h, r->head, sizeof(h));
	if ((h.flags & ERX_FILE_OPEN_DIRECTORY) && !row_is(nr, ERX_P9_S_IFDIR))
		return (false);
	return (h.access == ERX_FILE_ACCESS_NONE ||
	    (nr->access == ERX_FILE_FILL_READ && nr->named == ERX_FILE_FILL_READ));
}

/*
 * What the core answers itself, from what is resident ("The serving core"):
 * a getattr and an open's walk through complete names, ENOENT for a first
 * name they lack, an open made at the core, a read of resident pages, and a
 * core open's close.  Every other record, and each of these the resident
 * values do not cover, goes to the owner: false.
 */
static bool
core_answers(erx_file_core_t *c, lane_t *l, erx_file_tag_t tag, const erx_file_record_t *r, const reached_t *at)
{
	const grant_t *gr = &c->grant[at->grant];
	const owner_t *o = live_owner(c, gr->owner);
	const erx_file_place_t *p = &at->place[0];
	const open_row_t *op = at->open[0] != ROW_NONE ? open_at(c, at->grant, at->open[0]) : NULL;
	uint32_t n, got, k;
	uint16_t number = r->op->number;

	if (o == NULL || at->nplaces == 0)
		return (false);
	if (number == ERX_FILE_OP_CLOSE) {
		if (!op->core)
			return (false);
		row_step(c, open_id(c, at->grant, at->open[0]), ROW_CLOSE);
		lane_status(l, tag, 0);
		return (true);
	}
	if ((number != ERX_FILE_OP_GETATTR && number != ERX_FILE_OP_OPEN && number != ERX_FILE_OP_READ) ||
	    (number == ERX_FILE_OP_OPEN && !open_holds(r, p)))
		return (false);
	n = op != NULL ? open_resident(c, o, op) : resident(c, o, gr->root);
	if (n == ROW_NONE)
		return (false);
	if (number == ERX_FILE_OP_READ) {
		erx_file_read_head_t h;
		erx_file_read_reply_t rep = { 0 };

		memcpy(&h, r->head, sizeof(h));
		if (!row_is(&c->node[n], ERX_P9_S_IFREG) || h.count > ERX_PROG_DATA_SLOT_BYTES ||
		    !read_resident(c, n, h.offset, h.count, &got))
			return (false);
		rep.data = got;
		lane_reply(c, l, tag, r, &rep, sizeof(rep), got);
		return (true);
	}
	switch (walk(c, o, r, p, &n, c->answer)) {
	case WALK_ABSENT:
		lane_status(l, tag, ENOENT);
		return (true);
	case WALK_OWNER:
		return (false);
	default:
		break;
	}
	if (number == ERX_FILE_OP_GETATTR) {
		erx_file_getattr_reply_t rep = { .attr = c->node[n].attr };

		lane_reply(c, l, tag, r, &rep, erx_file_reply_head_size(r, 0), 0);
		return (true);
	}
	if (!core_opens(r, &c->node[n]))
		return (false);
	/* An open with no names answers the qid of the node it starts at. */
	k = p->names;
	if (k == 0)
		qid_pack(c->answer + 13 * k++, row_qid(&c->node[n]));
	core_open(c, l, tag, r, at, n, k);
	return (true);
}

/*
 * The position's room takes the record's checked copies (erx_file_lane_take
 * writes it only at an idle position, whose record, if any, was answered and
 * so handed on), its entry the record, and its bytes stay in the position's
 * payload slot while it waits on the queue.  A client's close makes its open
 * closing, which no record finds and which keeps its word until the close
 * is handed on with it.
 */
static done_t
lane_step(erx_file_core_t *c, uint64_t label, uint32_t position)
{
	lane_t *l = live_lane(c, label);
	erx_file_lane_take_t took;
	erx_file_tag_t ltag;
	erx_file_record_t r;
	reached_t at;
	flight_t *f;
	uint32_t e, place;
	int error;

	if (l == NULL || position >= ERX_FILE_LANE_POSITIONS)
		return ((done_t){ .ok = false });
	place = erx_file_lane_place(c, (uint32_t)(l - c->lane), position);
	switch ((took = erx_file_lane_take(l->end, position, c->room[place].copy, &r, &ltag))) {
	case ERX_FILE_LANE_CANCEL:
		e = l->entry[position];
		if (e == FLIGHT_NONE)
			return ((done_t){ .ok = false });
		erx_file_cancel_queue(c, e);
		return ((done_t){ .ok = true });
	case ERX_FILE_LANE_RECORD:
	case ERX_FILE_LANE_RECORD_CANCELLED:
		break;
	case ERX_FILE_LANE_REFUSED:
		return ((done_t){ .ok = false, .ring = label });
	default:
		return ((done_t){ .ok = false });
	}
	if ((error = admit(c, l, &r, &at)) != 0) {
		/* Check 3: a close of an open the core does not have succeeds with nothing done. */
		lane_status(l, ltag, error == EIO && r.op->number == ERX_FILE_OP_CLOSE ? 0 : error);
		return ((done_t){ .ok = false, .ring = label });
	}
	if (core_answers(c, l, ltag, &r, &at))
		return ((done_t){ .ok = false, .ring = label });
	f = erx_file_flight_take(c, FLIGHT_LANE, place);
	e = (uint32_t)(f - c->flight);
	f->owner = c->grant[at.grant].owner;
	f->lane = (uint32_t)(l - c->lane);
	f->lane_tag = ltag;
	f->grant = at.grant;
	f->record = r;
	f->record.tail.copy = NULL;
	l->entry[position] = e;
	if (makes_open(&r))
		f->open = open_take(c, at.grant);
	else if (at.nplaces > 0 && at.place[0].kind == ERX_FILE_PLACE_OPEN)
		f->open = at.open[0];
	if (f->open != ROW_NONE)
		f->open_generation = open_at(c, at.grant, f->open)->row.generation;
	for (uint32_t k = 0; k < ERX_FILE_PLACES_MAX; k++) {
		const open_row_t *o = k < at.nplaces && at.open[k] != ROW_NONE ? open_at(c, at.grant, at.open[k]) : NULL;

		f->node[k] = o != NULL && o->core ? word_node(o->row.word).index : ROW_NONE;
		if (f->node[k] == ROW_NONE)
			continue;
		f->node_generation[k] = word_node(o->row.word).generation;
		erx_file_node_hold(c, word_node(o->row.word), NODE_RECORD);
	}
	if (r.op->number == ERX_FILE_OP_CLOSE)
		row_step(c, open_id(c, at.grant, f->open), ROW_CLOSE);
	erx_file_handon(c, QUEUE_RECORD, e);
	/* A record taken with its cancel: the cancel goes right behind it. */
	if (took == ERX_FILE_LANE_RECORD_CANCELLED)
		erx_file_cancel_queue(c, e);
	return ((done_t){ .ok = true });
}

erx_file_effects_t
erx_file_lane_step(erx_file_core_t *c, uint64_t label, uint32_t position)
{
	return (erx_file_leave(c, lane_step(c, label, position)));
}

bool
erx_file_owner_start(erx_file_core_t *c, const erx_file_owner_shape_t *sh, uint32_t *owner)
{
	/* An open's price within the share keeps every fill's charge from wrapping. */
	if (sh->price > sh->share || sh->share > UINT64_MAX / 2)
		return (false);
	for (uint32_t i = 0; i < c->owners; i++) {
		/* A slot is given out again only once its last dropped page's word is taken. */
		if (c->owner[i].live || c->owner[i].drop_head != NULL)
			continue;
		/* Owner numbers are never given twice: once the counter wraps no owner starts. */
		if (c->owner_next == ERX_FILE_OWNER_SESSION)
			return (false);
		c->owner[i] = (owner_t){ .live = true, .id = c->owner_next++, .use_head = ROW_NONE, .use_tail = ROW_NONE,
		    .next = QUEUE_NONE, .share = sh->share, .price = sh->price, .names = sh->names };
		(void)erx_cells_init(&c->owner[i].cells, ERX_FILE_FILL_CELL);
		*owner = c->owner[i].id;
		return (true);
	}
	return (false);
}

/* The owner whose row id is: a node row's own, or its grant's. */
static uint32_t
row_owner(const erx_file_core_t *c, uint32_t id)
{
	uint32_t place;

	if (row_kind(c, id) == ROW_NODE)
		return (c->node[id - nodes_from(c)].owner);
	return (c->grant[row_grant(c, id, &place)].owner);
}

/*
 * Whether the queued item is owner's record, row or cancel cell: a cell
 * names a record in flight to owner, and a caller's end is no owner's.  Its
 * cells leave with its records, so a place whose record ends at the owner's
 * end keeps no busy cell behind it.
 */
static bool
queued_for(erx_file_core_t *c, queue_item_t it, uint32_t owner)
{
	const cancel_cell_t *cell;

	switch (it.kind) {
	case QUEUE_RECORD:
		return (c->flight[it.index].owner == owner);
	case QUEUE_ROW:
		return (row_owner(c, it.index) == owner);
	case QUEUE_CELL:
		cell = &c->cell[it.index];
		return (c->flight[cell->entry].live && c->flight[cell->entry].generation == cell->generation &&
		    c->flight[cell->entry].owner == owner);
	case QUEUE_CALLER:
	case QUEUE_DESCRIPTION:
	case QUEUE_OWNER:
		break;
	}
	return (false);
}

/* Takes owner's records and rows off the queue; the queue keeps the others in their order. */
static void
unqueue_owner(erx_file_core_t *c, uint32_t owner)
{
	uint32_t head = QUEUE_NONE, tail = QUEUE_NONE;

	for (uint32_t id = c->queue_head, next; id != QUEUE_NONE; id = next) {
		next = *erx_file_queue_link(c, id);
		*erx_file_queue_link(c, id) = QUEUE_NONE;
		queue_item_t it = erx_file_queue_item(c, id);

		if (queued_for(c, it, owner)) {
			if (it.kind == QUEUE_RECORD)
				c->flight[it.index].queued = false;
			else if (it.kind == QUEUE_CELL)
				c->cell[it.index] = (cancel_cell_t){ 0 };
			continue;
		}
		if (tail == QUEUE_NONE)
			head = id;
		else
			*erx_file_queue_link(c, tail) = id;
		tail = id;
	}
	c->queue_head = head;
	c->queue_tail = tail;
}

/* Adds label to ring, *nring labels long, unless it is there already. */
static void
ring_once(uint64_t *ring, uint32_t *nring, uint64_t label)
{
	for (uint32_t i = 0; i < *nring; i++)
		if (ring[i] == label)
			return;
	ring[(*nring)++] = label;
}

/*
 * Its records leave the queue first, so none is finished while queued; a
 * client's close still queued leaves its word in its closing open, which
 * the owner's end queues free.
 */
static done_t
owner_end(erx_file_core_t *c, uint32_t owner, uint64_t *ring, uint32_t *nring)
{
	owner_t *o = live_owner(c, owner);

	if (o == NULL)
		return ((done_t){ .ok = false });
	*nring = 0;
	unqueue_owner(c, owner);
	/*
	 * Its node rows end first: letting a rest go below (a record's, a core
	 * open's) then finds each row dead and queues nothing, so no row is
	 * queued twice.
	 */
	for (uint32_t n = 0; n < c->node_fresh; n++)
		if (c->node[n].owner == owner)
			row_step(c, node_id(c, n), ROW_OWNER_END);
	/* Its records on live lanes are answered EIO, each lane rung once. */
	for (uint32_t i = 0; i < c->lanes; i++) {
		lane_t *l = &c->lane[i];
		bool wrote = false;

		if (l->caller.state != CALLER_LIVE)
			continue;
		for (uint32_t p = 0; p < ERX_FILE_LANE_POSITIONS; p++) {
			uint32_t e = l->entry[p];

			if (e == FLIGHT_NONE || c->flight[e].owner != owner)
				continue;
			lane_status(l, c->flight[e].lane_tag, EIO);
			l->entry[p] = FLIGHT_NONE;
			lane_finish(c, e);
			wrote = true;
		}
		if (wrote)
			ring[(*nring)++] = label_of_lane(c, l);
	}
	/*
	 * Its programs' records on live images are answered EIO, each image rung
	 * once; the rest, whose lane or image ended, are let go, each core open
	 * a lane's record named letting go of its node row, and an ended image's
	 * index comes free with its last.
	 */
	for (uint32_t e = 0; e < c->flights; e++) {
		flight_t *f = &c->flight[e];
		uint64_t label;

		if (!f->live || f->owner != owner)
			continue;
		if (f->kind == FLIGHT_LANE) {
			lane_finish(c, e);
			continue;
		}
		if (!f->attached) {
			erx_file_flight_finish(c, e);
			continue;
		}
		label = erx_file_image_status(c, e, ERX_FILE_EIO);
		ring_once(ring, nring, label);
	}
	/* Every row of it ends: each word it holds is queued free, behind the end records of other owners. */
	for (uint32_t g = 0; g < c->grants; g++) {
		if (c->grant[g].owner != owner)
			continue;
		row_step(c, g, ROW_OWNER_END);
		for (uint32_t i = 0; i < c->grant[g].fresh; i++)
			row_step(c, open_id(c, g, i), ROW_OWNER_END);
	}
	/* Its pages are on its dropped list now, whose cells stay until erx_file_next takes the last word. */
	o->rows = NULL;
	if (o->drop_head == NULL)
		erx_cells_end(&o->cells, &c->reserve);
	o->live = false;
	return ((done_t){ .ok = true });
}

erx_file_effects_t
erx_file_owner_end(erx_file_core_t *c, uint32_t owner, uint64_t *ring, uint32_t *nring)
{
	return (erx_file_leave(c, owner_end(c, owner, ring, nring)));
}

int
erx_file_grant(erx_file_core_t *c, uint32_t owner, uint64_t domain, erx_file_rights_t rights, uint64_t root,
    uint64_t word, uint64_t *number)
{
	uint32_t li;

	if (live_owner(c, owner) == NULL || rights < ERX_FILE_RO || rights > ERX_FILE_RX)
		return (EINVAL);
	for (li = 0; li < c->lanes; li++)
		if (c->lane[li].caller.state == CALLER_LIVE && c->lane[li].domain == domain)
			break;
	if (li == c->lanes)
		return (ENOTCONN);
	for (uint32_t g = 0; g < c->grants; g++) {
		grant_t *gr = &c->grant[g];

		/* A retired row's last grant had the last generation: it is never given out again. */
		if (gr->row.state != ROW_FREE)
			continue;
		/* The row's generation and its table's rows go on from the grant made on it before. */
		gr->row = (row_t){ .word = word, .generation = gr->row.generation + 1, .state = ROW_LIVE };
		gr->rights = (uint8_t)rights;
		gr->owner = owner;
		gr->number = c->counter++;
		gr->lane = label_of_lane(c, &c->lane[li]);
		gr->root = root;
		*number = gr->number;
		return (0);
	}
	return (ENFILE);
}

static done_t
revoke(erx_file_core_t *c, uint32_t owner, uint64_t number)
{
	uint32_t g = live_grant(c, number);

	if (g == ROW_NONE || c->grant[g].owner != owner)
		return ((done_t){ .ok = false });
	grant_end(c, g);
	return ((done_t){ .ok = true });
}

erx_file_effects_t
erx_file_revoke(erx_file_core_t *c, uint32_t owner, uint64_t number)
{
	return (erx_file_leave(c, revoke(c, owner, number)));
}

/*
 * The caller's slot a record's bytes nothing checks stay in: its image's data
 * slot, or its lane position's payload slot.  Its caller's end, queued behind
 * the record, keeps the slot until this take.
 */
static const uint8_t *
caller_slot(erx_file_core_t *c, const flight_t *f)
{
	if (f->kind == FLIGHT_IMAGE)
		return (c->image[f->image].area.slots + (size_t)f->slot * ERX_PROG_DATA_SLOT_BYTES);
	return (erx_file_lane_slot(c->lane[f->lane].end, (uint32_t)f->lane_tag.entry));
}

/*
 * The word of grant g's open that number names, read at the take: its end
 * record is queued behind the record, so the row still holds it at the
 * number's generation; one that does not hands no word, 0.
 */
static uint64_t
open_word(erx_file_core_t *c, uint32_t g, uint64_t number)
{
	const open_row_t *o = open_at(c, g, (uint32_t)number % OPENS);

	return (o->row.generation == number >> 32 && erx_file_row_holds((row_state_t)o->row.state) ? o->row.word : 0);
}

/*
 * The label of f's caller, an image or a lane: its index is not given out
 * again while f is in flight, so the label is still the one it came from.
 */
static uint64_t
flight_caller(erx_file_core_t *c, const flight_t *f)
{
	return (erx_file_caller_label(c, f->kind == FLIGHT_LANE ? c->images + f->lane : f->image));
}

/*
 * Writes f's record into m: its entry's head and spans, its checked copies
 * from its room, and the bytes nothing checks copied once from its caller's
 * slot (erx_shm_copy, which the caller may rewrite meanwhile).  The spans
 * tile the tail from its start, so every other byte of m->bytes up to its
 * last extent is zeroed: nothing of an earlier message stays.
 */
static void
message_write(erx_file_core_t *c, const flight_t *f, erx_file_message_t *m)
{
	const erx_file_tail_t *t = &f->record.tail;
	const uint8_t *slot = caller_slot(c, f);

	m->record = f->record;
	m->record.tail.copy = m->copy;
	memcpy(m->copy, c->room[f->place].copy, t->copied);
	for (uint16_t i = 0; i < t->nspans; i++) {
		const erx_file_span_t *s = &t->span[i];

		if (s->copy == ERX_FILE_NOT_COPIED)
			erx_shm_copy((const _Atomic uint64_t *)(const void *)slot, ERX_PROG_DATA_SLOT_BYTES, s->at,
			    m->bytes + s->at, s->len);
		else
			memset(m->bytes + s->at, 0, s->len);
	}
	/* An extent past the buffer, of a message not zero-filled, zeroes it all. */
	if (m->extent > t->len)
		memset(m->bytes + t->len, 0, (m->extent < sizeof(m->bytes) ? m->extent : sizeof(m->bytes)) - t->len);
	m->extent = t->len;
}

/*
 * A record handed on: its owner words read from its rows now, which hold
 * them until everything queued before their end records is taken, and a
 * client's close carrying its open's word, which leaves the row.
 */
static void
record_handed(erx_file_core_t *c, uint32_t e, erx_file_message_t *m)
{
	flight_t *f = &c->flight[e];
	erx_file_carry_t *out = &m->carry;
	erx_file_place_t places[ERX_FILE_PLACES_MAX];
	uint32_t nplaces;
	open_row_t *o;

	f->queued = false;
	*out = (erx_file_carry_t){ .owner = f->owner, .tag = { .entry = e, .generation = f->generation },
	    .op = f->record.op->number, .end = ERX_FILE_END_NONE, .record = &m->record, .caller = flight_caller(c, f) };
	message_write(c, f, m);
	if (f->kind != FLIGHT_LANE)
		return;
	/*
	 * The grant's row needs no generation check: no record is admitted once
	 * the grant ends, and its end record is queued behind every record
	 * admitted before, so the row holds this grant's word at every take.
	 */
	out->word[out->nwords++] = c->grant[f->grant].row.word;
	nplaces = erx_file_record_places(&m->record, places);
	for (uint32_t k = 0; k < nplaces; k++)
		if (f->node[k] != ROW_NONE)
			/* A core open's place: its row's open, from the node row the record holds, whatever became of the open. */
			out->word[out->nwords++] = c->node[f->node[k]].row.word;
		else if (places[k].kind == ERX_FILE_PLACE_OPEN)
			out->word[out->nwords++] = open_word(c, f->grant, places[k].number);
	if (out->op != ERX_FILE_OP_CLOSE)
		return;
	o = open_at(c, f->grant, f->open);
	if (o->row.state != ROW_CLOSING || o->row.generation != f->open_generation)
		return;
	out->back = (erx_file_back_t){ .kind = ERX_FILE_BACK_CLUNK, .word = o->row.word };
	row_step(c, open_id(c, f->grant, f->open), ROW_TAKEN);
}

/* A cancel cell taken, and so free: its cancel, if its record is still in flight and handed on. */
static bool
cancel_handed(erx_file_core_t *c, uint32_t cell, erx_file_message_t *m)
{
	erx_file_tag_t tag = { .entry = c->cell[cell].entry, .generation = c->cell[cell].generation };
	const flight_t *f = &c->flight[tag.entry];

	c->cell[cell] = (cancel_cell_t){ 0 };
	if (!f->live || f->queued || f->generation != tag.generation)
		return (false);
	m->carry = (erx_file_carry_t){ .owner = f->owner, .tag = tag, .op = ERX_FILE_OP_CANCEL,
	    .caller = flight_caller(c, f) };
	return (true);
}

/* An end record, or an ended owner's word, from its row. */
static void
row_handed(erx_file_core_t *c, uint32_t id, erx_file_message_t *m)
{
	row_t *r = row_at(c, id);
	row_kind_t kind = row_kind(c, id);
	erx_file_carry_t *out = &m->carry;
	uint32_t place;

	*out = (erx_file_carry_t){ .owner = row_owner(c, id), .back = { .kind = r->state == ROW_QUEUED ?
	    ERX_FILE_BACK_CLUNK : ERX_FILE_BACK_FREE, .word = r->word } };
	if (out->back.kind == ERX_FILE_BACK_CLUNK) {
		static const uint8_t ends[ROW_KINDS] = { [ROW_GRANT] = ERX_FILE_END_GRANT, [ROW_OPEN] = ERX_FILE_END_OPEN,
		    [ROW_NODE] = ERX_FILE_END_NODE };

		out->tag = (erx_file_tag_t){ .entry = erx_file_queue_id(c, QUEUE_ROW, id), .generation = r->generation };
		out->op = ERX_FILE_OP_CLOSE;
		out->end = ends[kind];
		out->nwords = 1;
		/* An open's close carries its grant's word, then its own; a grant's or a node row's its own alone. */
		out->word[0] = kind == ROW_OPEN ? c->grant[row_grant(c, id, &place)].row.word : out->back.word;
		if (kind == ROW_OPEN)
			out->word[out->nwords++] = out->back.word;
	}
	row_step(c, id, ROW_TAKEN);
}

/*
 * A caller's end, for the runtime: the core lets go of the caller's memory,
 * which nothing queued reads any more, and its index once no detached record
 * of it is in flight either.
 */
static void
caller_handed(erx_file_core_t *c, uint32_t index, erx_file_message_t *m)
{
	m->carry = (erx_file_carry_t){ .owner = ERX_FILE_OWNER_NONE, .end = ERX_FILE_END_CALLER,
	    .caller = erx_file_caller_label(c, index) };
	if (index < c->images)
		c->image[index].area = (erx_file_area_t){ 0 };
	else
		c->lane[index - c->images].end = NULL;
	erx_file_caller_let(c, index);
}

/*
 * One dropped page of the owner in slot i, for the runtime to free: its word
 * comes back free, its cell goes back to the owner's set, and its charge
 * leaves with them.  The owner's entry leaves the queue's head with its last
 * page, and an ended owner's cell pages go back to the reserve then.
 */
static void
page_handed(erx_file_core_t *c, uint32_t i, erx_file_message_t *m)
{
	owner_t *o = &c->owner[i];
	page_record_t *p = o->drop_head;

	m->carry = (erx_file_carry_t){ .owner = o->id, .back = { .kind = ERX_FILE_BACK_FREE, .word = p->word } };
	o->drop_head = p->next;
	o->charged -= ERX_FILE_FILL_CELL + ERX_FILE_FILL_PAGE;
	o->leaving -= ERX_FILE_FILL_CELL + ERX_FILE_FILL_PAGE;
	erx_cells_free(&o->cells, p);
	if (o->drop_head != NULL)
		return;
	o->drop_tail = NULL;
	c->queue_head = o->next;
	if (c->queue_head == QUEUE_NONE)
		c->queue_tail = QUEUE_NONE;
	o->next = QUEUE_NONE;
	if (!o->live)
		erx_cells_end(&o->cells, &c->reserve);
}

bool
erx_file_next(erx_file_core_t *c, erx_file_message_t *m)
{
	for (;;) {
		uint32_t id = c->queue_head, *link;
		queue_item_t it;

		if (id == QUEUE_NONE) {
			c->told = false;
			return (false);
		}
		it = erx_file_queue_item(c, id);
		/* An owner stays at the head, its link kept, until page_handed hands its last dropped page. */
		if (it.kind != QUEUE_OWNER) {
			link = erx_file_queue_link(c, id);
			c->queue_head = *link;
			if (c->queue_head == QUEUE_NONE)
				c->queue_tail = QUEUE_NONE;
			*link = QUEUE_NONE;
		}
		switch (it.kind) {
		case QUEUE_RECORD:
			record_handed(c, it.index, m);
			return (true);
		case QUEUE_ROW:
			row_handed(c, it.index, m);
			return (true);
		case QUEUE_CELL:
			if (cancel_handed(c, it.index, m))
				return (true);
			break;
		case QUEUE_CALLER:
			caller_handed(c, it.index, m);
			return (true);
		case QUEUE_DESCRIPTION:
			if (erx_file_desc_handed(c, it.index, m))
				return (true);
			break;
		case QUEUE_OWNER:
			page_handed(c, it.index, m);
			return (true);
		}
	}
}

/*
 * The owner answered the end record tag names: the row ends.  False when tag
 * names no row whose end record owner holds, with nothing changed.
 */
static bool
end_answered(erx_file_core_t *c, uint32_t owner, erx_file_tag_t tag, uint16_t op)
{
	queue_item_t it = erx_file_queue_item(c, tag.entry);
	uint32_t id = it.index, g, place;
	row_t *r;

	if (op != ERX_FILE_OP_CLOSE || it.kind != QUEUE_ROW || id >= nodes_from(c) + c->node_fresh)
		return (false);
	/* An open row past its table's fresh rows was never written, and is not read. */
	if (row_kind(c, id) == ROW_OPEN) {
		g = row_grant(c, id, &place);
		if (place >= c->grant[g].fresh)
			return (false);
	}
	r = row_at(c, id);
	if (r->state != ROW_SENT || r->generation != tag.generation || row_owner(c, id) != owner)
		return (false);
	row_step(c, id, ROW_ANSWERED);
	return (true);
}

/*
 * What the owner's answer to f does to the rows it names, before anything is
 * published: word is the open's when the answer made an owner open or moved
 * one.  0, or the errno its client is answered instead when it lives: EIO
 * for an open made after its grant or its lane ended, which ends at once.
 */
static int
rows_answered(erx_file_core_t *c, const flight_t *f, bool ok, erx_file_given_t *word, erx_file_reply_t *out)
{
	uint32_t id = f->open != ROW_NONE ? open_id(c, f->grant, f->open) : ROW_NONE;
	open_row_t *o = f->open != ROW_NONE ? open_at(c, f->grant, f->open) : NULL;
	/* The open a remove or a rename_open acts on, while it lives: it may have ended and its row gone since. */
	bool same = o != NULL && o->row.state == ROW_LIVE && o->row.generation == f->open_generation;
	erx_file_place_t places[ERX_FILE_PLACES_MAX];

	switch (f->record.op->number) {
	case ERX_FILE_OP_CLOSE:
		row_step(c, id, ROW_CLOSED);
		return (0);
	case ERX_FILE_OP_REMOVE:
		/* A remove that crossed its open's end finds it ending and sends nothing more. */
		if (ok && same)
			row_step(c, id, ROW_END);
		return (0);
	case ERX_FILE_OP_RENAME_OPEN:
		if (word == NULL)
			return (0);
		/* The two words share the open's handle: the one the row does not keep comes back free. */
		word->back = (erx_file_back_t){ .kind = ERX_FILE_BACK_FREE, .word = word->word };
		if (same) {
			word->back.word = o->row.word;
			o->row.word = word->word;
		}
		return (0);
	default:
		break;
	}
	if (!makes_open(&f->record))
		return (0);
	if (word == NULL) {
		row_step(c, id, ROW_UNMADE);
		return (0);
	}
	o->row.word = word->word;
	if (!f->attached || c->grant[f->grant].row.state != ROW_LIVE) {
		row_step(c, id, ROW_MADE_LATE);
		return (EIO);
	}
	row_step(c, id, ROW_MADE);
	(void)erx_file_record_places(&f->record, places);
	o->walked = places[0].names > 0;
	if (f->record.op->number == ERX_FILE_OP_OPEN) {
		erx_file_open_head_t h;

		memcpy(&h, f->record.head, sizeof(h));
		o->access = h.access;
		o->append = (h.flags & ERX_FILE_OPEN_APPEND) != 0;
	} else {
		o->walked = true;
	}
	(void)erx_file_reply_qid(&f->record, out, &o->qid);
	erx_file_reply_set_open(&f->record, out, open_number(c, f->grant, f->open));
	return (0);
}

/*
 * Whether fill f is well formed ("A reply's offer in C"): its attributes'
 * qid path its own; read access only for a regular file; names only for a directory, each 1 to 255 bytes and
 * in strictly increasing erx_name_cmp order; pages only for a regular
 * file, at strictly increasing indexes below the page count of its size.
 */
static bool
fill_formed(const erx_file_fill_t *f)
{
	uint32_t type = f->attr.mode & ERX_P9_S_IFMT;
	uint64_t size = f->attr.size;
	uint64_t pages = size / ERX_FILE_FILL_PAGE + (size % ERX_FILE_FILL_PAGE != 0);

	/* Attributes kept under another node's path would answer that node's getattr wrongly. */
	if (f->attr.qid.e2 != f->path)
		return (false);
	if (f->access != ERX_FILE_FILL_NONE && (f->access != ERX_FILE_FILL_READ || type != ERX_P9_S_IFREG))
		return (false);
	if (f->complete && type != ERX_P9_S_IFDIR)
		return (false);
	if (!f->complete && f->nnames != 0)
		return (false);
	for (uint32_t i = 0; i < f->nnames; i++) {
		const erx_file_fill_name_t *n = &f->names[i];

		if (n->len == 0 || n->len > ERX_FILE_FILL_NAME_MAX)
			return (false);
		if (i > 0 && erx_name_cmp(f->names[i - 1].bytes, f->names[i - 1].len, n->bytes, n->len) >= 0)
			return (false);
	}
	if (f->npages != 0 && type != ERX_P9_S_IFREG)
		return (false);
	for (uint32_t i = 0; i < f->npages; i++)
		if (f->pages[i].index >= pages || (i > 0 && f->pages[i].index <= f->pages[i - 1].index))
			return (false);
	return (true);
}

/*
 * The one pass over an offer before anything of it is taken: the cells its
 * well-formed fills could take together, a cell for each name and each
 * page, as if none met a row or a page already held.  The fills are added
 * in the reply's order, each charged its row's 384 and open price, 384 a
 * name and 384 and 4 KiB a page, and one that would carry the charges past
 * o's share is left out, so the cells counted are at most a share's worth.
 */
static uint64_t
fill_counted(const owner_t *o, const erx_file_fill_t *f, uint64_t *charged)
{
	uint64_t cost;

	/* An owner whose tree fills no names (its shape) has every name fill refused here, so no row of it is ever complete. */
	if (!fill_formed(f) || ((f->complete || f->nnames != 0) && !o->names))
		return (0);
	cost = ERX_FILE_FILL_CELL + o->price + (uint64_t)f->nnames * ERX_FILE_FILL_CELL +
	    (uint64_t)f->npages * (ERX_FILE_FILL_CELL + ERX_FILE_FILL_PAGE);
	if (cost > o->share - *charged)
		return (0);
	*charged += cost;
	return (cost);
}

static uint64_t
offer_cells(const owner_t *o, const erx_file_offer_t *offer)
{
	uint64_t charged = 0, cells = 0;

	for (uint32_t i = 0; i < offer->nfills; i++)
		if (fill_counted(o, &offer->fills[i], &charged) != 0)
			cells += (uint64_t)offer->fills[i].nnames + offer->fills[i].npages;
	return (cells);
}

/* Fill f is not taken: its row's open comes back clunk, for the owner to clunk, and each page free. */
static void
fill_not_taken(erx_file_fill_t *f)
{
	if (f->open.word != 0)
		f->open.back = (erx_file_back_t){ .kind = ERX_FILE_BACK_CLUNK, .word = f->open.word };
	for (uint32_t p = 0; p < f->npages; p++)
		f->pages[p].word.back = (erx_file_back_t){ .kind = ERX_FILE_BACK_FREE, .word = f->pages[p].word.word };
}

/* Fill f's names, each copied once into a cell of o's set, in row nr's tree by erx_name_cmp. */
static void
names_take(erx_file_core_t *c, owner_t *o, node_row_t *nr, const erx_file_fill_t *f)
{
	for (uint32_t i = 0; i < f->nnames; i++) {
		name_cell_t *nc = erx_cells_take(&o->cells, &c->reserve);
		erx_avl_t **slot = &nr->names, *parent = NULL;

		*nc = (name_cell_t){ .path = f->names[i].path, .type = f->names[i].type, .len = (uint8_t)f->names[i].len };
		memcpy(nc->bytes, f->names[i].bytes, nc->len);
		while (*slot != NULL) {
			name_cell_t *at = ERX_CONTAINER(*slot, name_cell_t, link);

			parent = *slot;
			slot = erx_name_cmp(nc->bytes, nc->len, at->bytes, at->len) < 0 ? &parent->left : &parent->right;
		}
		erx_avl_link(&nr->names, parent, slot, &nc->link);
	}
}

/* Fill f's pages, each a page record holding the block cache's bytes and word, in row n's tree by index and o's list by use. */
static void
pages_take(erx_file_core_t *c, owner_t *o, uint32_t n, erx_file_fill_t *f)
{
	node_row_t *nr = &c->node[n];

	for (uint32_t i = 0; i < f->npages; i++) {
		page_record_t *p = erx_cells_take(&o->cells, &c->reserve);
		erx_avl_t **slot = &nr->pages, *parent = NULL;

		*p = (page_record_t){ .prev = o->pages_tail, .index = f->pages[i].index, .bytes = f->pages[i].bytes,
		    .word = f->pages[i].word.word, .node = n, .generation = nr->row.generation };
		while (*slot != NULL) {
			parent = *slot;
			slot = p->index < ERX_CONTAINER(parent, page_record_t, link)->index ? &parent->left : &parent->right;
		}
		erx_avl_link(&nr->pages, parent, slot, &p->link);
		if (o->pages_tail == NULL)
			o->pages_head = p;
		else
			o->pages_tail->next = p;
		o->pages_tail = p;
	}
}

/*
 * What room_make could give back of o's share, at most what o keeps (its
 * charge less what is leaving): each page o holds, a cell and its bytes, and
 * each idle row, a cell, its open's price and a cell for each name it holds
 * (its pages are counted with the others).
 */
static uint64_t
room_could(const erx_file_core_t *c, const owner_t *o)
{
	uint64_t could = 0;

	for (const page_record_t *p = o->pages_head; p != NULL; p = p->next)
		could += ERX_FILE_FILL_CELL + ERX_FILE_FILL_PAGE;
	for (uint32_t n = o->use_head; n != ROW_NONE; n = c->node[n].use_next) {
		if (!node_is_idle(&c->node[n]))
			continue;
		could += ERX_FILE_FILL_CELL + o->price;
		for (const erx_avl_t *a = erx_avl_first(c->node[n].names); a != NULL; a = erx_avl_next(a))
			could += ERX_FILE_FILL_CELL;
	}
	return (could);
}

/*
 * A fill of cost that o's share has no room for now makes room for a later
 * one ("The owner's share"), planned whole before anything goes: when
 * dropping every page and closing every idle row would still not leave room
 * for cost, nothing is dropped.  Otherwise its least recently used pages are
 * dropped, then, when no page is left, its least recently used idle rows
 * close, by release/1's rule (node_idle), until what is neither dropped nor
 * closing leaves room for cost, which the plan says they do.  What it frees
 * still counts, as leaving, until the port takes the dropped words and the
 * owner answers the closes, so the share is never passed, and a page or row
 * a client holds or reads is never freed here: a dropped page's bytes go
 * only when its word is taken, and a row with a core open or a record with
 * the owner is not idle.
 */
static void
room_make(erx_file_core_t *c, owner_t *o, uint64_t cost)
{
	uint32_t n;

	if (o->charged - o->leaving - room_could(c, o) + cost > o->share)
		return;
	while (o->charged - o->leaving + cost > o->share) {
		if (o->pages_head != NULL)
			page_drop(c, o, &c->node[o->pages_head->node], o->pages_head);
		else if ((n = node_idle(c, o)) != ROW_NONE)
			row_step(c, node_id(c, n), ROW_END);
		else
			return;
	}
}

/*
 * Takes counted fill f into owner o's rows, cost being its cells' and row's
 * charge, and answers whether it was taken; a fill taken has its open and
 * pages the row's, answered none in their places.
 *
 * A fill with an open makes a row of a node o holds none of; one without
 * refills a live row, which first lets its old values go, as a report
 * empties a row: its names at once, its pages dropped, still counted until
 * the port takes their words, and the row becomes the most recently used.
 * Only then is the fill reckoned, so it is never refused for its own old
 * names and evicts nothing for its old pages, and the charge stays within the
 * share: a refill those pages leave no room for is not taken, and leaves the
 * row emptied for its next fill, which finds them gone once the port has
 * taken their words.  A fill that meets a closing row or makes a row the
 * table has none for is not taken, and one that would carry the charge past
 * the share makes room for a later fill (room_make) and is not taken.
 */
static bool
fill_take(erx_file_core_t *c, owner_t *o, erx_file_fill_t *f, uint64_t cost)
{
	uint32_t n = node_by_path(c, o, f->path);
	uint64_t cells = (uint64_t)f->nnames + f->npages;
	uint32_t lack;
	node_row_t *nr;

	if (n == ROW_NONE ? f->open.word == 0 : f->open.word != 0 || c->node[n].row.state != ROW_LIVE)
		return (false);
	if (!erx_file_reserve_covers(&c->reserve, erx_cells_pages(&o->cells, cells), &lack))
		return (false);
	/* A refill's row is charged already, and node_make charges a new row itself. */
	if (n != ROW_NONE) {
		cost -= ERX_FILE_FILL_CELL + o->price;
		values_empty(c, n);
		used(c, n, NULL);
	}
	if (o->charged + cost > o->share) {
		room_make(c, o, cost);
		return (false);
	}
	if (n == ROW_NONE) {
		if ((n = erx_file_node_make(c, o->id, f->path, f->open.word).index) == ROW_NONE)
			return (false);
		cost -= ERX_FILE_FILL_CELL + o->price;
	}
	nr = &c->node[n];
	nr->filled = true;
	/* The access is the row's open's, which a refill does not change. */
	if (f->open.word != 0)
		nr->access = f->access;
	nr->named = f->access;
	nr->attr = f->attr;
	nr->complete = f->complete;
	names_take(c, o, nr, f);
	pages_take(c, o, n, f);
	o->charged += cost;
	return (true);
}

/*
 * Live row n, which a change report names, loses its values: it ends when
 * nothing rests on it, and otherwise stays, emptied, at its list's end.
 */
static void
reported(erx_file_core_t *c, uint32_t n)
{
	const node_row_t *nr = &c->node[n];

	if (node_is_idle(nr)) {
		row_step(c, node_id(c, n), ROW_END);
		return;
	}
	values_empty(c, n);
	used(c, n, NULL);
}

/*
 * The offer of a reply the core takes, in the reply's order and before the
 * reply is published: each fill the count took is taken or answered not
 * taken, and every other fill is answered not taken; then the report empties
 * the rows it names, so no value it names outlives the step that changed it.
 * A report is taken even when its reply is dropped, since the owner's state
 * changed all the same.  A row the report empties that nothing rests on ends.
 */
static void
offer_settle(erx_file_core_t *c, owner_t *o, erx_file_offer_t *offer, bool take)
{
	const erx_file_report_t *rp = &offer->report;
	uint64_t counted = 0, cost;

	for (uint32_t i = 0; i < offer->nfills; i++) {
		erx_file_fill_t *f = &offer->fills[i];

		cost = o != NULL ? fill_counted(o, f, &counted) : 0;
		if (!take || cost == 0 || !fill_take(c, o, f, cost))
			fill_not_taken(f);
	}
	if (o == NULL)
		return;
	if (rp->whole) {
		uint32_t live = 0;

		/* Each live row once, from the head: one that is kept moves to the list's end. */
		for (uint32_t n = o->use_head; n != ROW_NONE; n = c->node[n].use_next)
			live++;
		while (live-- > 0)
			reported(c, o->use_head);
		return;
	}
	for (uint32_t i = 0, n; i < rp->npaths; i++)
		if ((n = node_by_path(c, o, rp->paths[i])) != ROW_NONE && c->node[n].row.state == ROW_LIVE)
			reported(c, n);
}

/* Every place of a word in the call starts answered none: the core keeps it unless the step says otherwise. */
static void
places_none(erx_file_given_t *word, erx_file_offer_t *offer)
{
	if (word != NULL)
		word->back = (erx_file_back_t){ .kind = ERX_FILE_BACK_NONE };
	for (uint32_t i = 0; i < offer->nfills; i++) {
		erx_file_fill_t *f = &offer->fills[i];

		f->open.back = (erx_file_back_t){ .kind = ERX_FILE_BACK_NONE };
		for (uint32_t p = 0; p < f->npages; p++)
			f->pages[p].word.back = (erx_file_back_t){ .kind = ERX_FILE_BACK_NONE };
	}
}

/*
 * The reply itself, once its offer's cells are covered: its record or end
 * record found and held to it, its rows answered, its offer settled, and
 * then the reply published.  A dropped reply's word comes back clunk in its
 * place: the open its answer made is the owner's to close, since no row
 * took it.
 */
static done_t
reply_answered(erx_file_core_t *c, owner_t *o, uint32_t owner, erx_file_tag_t tag, uint16_t op, const void *head,
    size_t head_len, const void *slot, size_t slot_len, erx_file_given_t *word, erx_file_offer_t *offer,
    erx_file_reply_t *out, uint8_t *copy)
{
	done_t done = { .ok = true };
	flight_t *f;
	/* A reply's tail lands in the record's lane slot, so it is held to a slot's bytes. */
	size_t bound = slot_len < ERX_PROG_DATA_SLOT_BYTES ? slot_len : ERX_PROG_DATA_SLOT_BYTES;
	bool moves, ok = false;
	int instead;
	lane_t *l;

	if (erx_file_queue_item(c, tag.entry).kind != QUEUE_RECORD) {
		if (word != NULL || !end_answered(c, owner, tag, op))
			goto drop;
		offer_settle(c, o, offer, true);
		return (done);
	}
	if ((f = erx_file_flight_named(c, owner, tag, op, FLIGHT_LANE)) == NULL)
		goto drop;
	l = &c->lane[f->lane];
	moves = makes_open(&f->record) || f->record.op->number == ERX_FILE_OP_RENAME_OPEN;
	if (f->attached) {
		if (!erx_file_reply_decode(&f->record, head, head_len, slot, bound, copy, out))
			goto drop;
		ok = out->status == 0;
		/* An answer that makes or moves an open carries the open's word, and no other does. */
		if ((moves && ok) != (word != NULL))
			goto drop;
	} else if (!moves && word != NULL) {
		goto drop;
	}
	instead = rows_answered(c, f, ok, word, out);
	offer_settle(c, o, offer, true);
	if (f->attached) {
		if (instead != 0)
			*out = status_reply(instead);
		(void)erx_file_lane_answer(l->end, f->lane_tag, out, slot);
		l->entry[f->lane_tag.entry] = FLIGHT_NONE;
		done.ring = label_of_lane(c, l);
	}
	lane_finish(c, tag.entry);
	return (done);
drop:
	c->dropped++;
	/* A rename_open's new word shares the handle its open's row keeps, so it is let go, never clunked. */
	if (word != NULL)
		word->back = (erx_file_back_t){ .word = word->word,
		    .kind = op == ERX_FILE_OP_RENAME_OPEN ? ERX_FILE_BACK_FREE : ERX_FILE_BACK_CLUNK };
	offer_settle(c, o, offer, false);
	return ((done_t){ .ok = false });
}

/*
 * reply/2's step: the offer is checked and its cells counted before the
 * reply is held to its record, and a reserve that lacks their pages answers
 * short with nothing changed; then the reply is answered, its offer settled
 * before it is published, and each fill answered taken or not in its places.
 */
static done_t
serve_reply(erx_file_core_t *c, uint32_t owner, erx_file_tag_t tag, uint16_t op, const void *head,
    size_t head_len, const void *slot, size_t slot_len, erx_file_given_t *word, erx_file_offer_t *offer,
    erx_file_reply_t *out, uint8_t *copy)
{
	owner_t *o = live_owner(c, owner);
	uint64_t pages = o != NULL ? erx_cells_pages(&o->cells, offer_cells(o, offer)) : 0;
	uint32_t lack = 0;

	places_none(word, offer);
	if (!erx_file_reserve_covers(&c->reserve, pages, &lack))
		return ((done_t){ .lack = lack });
	return (reply_answered(c, o, owner, tag, op, head, head_len, slot, slot_len, word, offer, out, copy));
}

erx_file_effects_t
erx_file_serve_reply(erx_file_core_t *c, uint32_t owner, erx_file_tag_t tag, uint16_t op, const void *head,
    size_t head_len, const void *slot, size_t slot_len, erx_file_given_t *word, erx_file_offer_t *offer,
    erx_file_reply_t *out, uint8_t *copy)
{
	return (erx_file_leave(c, serve_reply(c, owner, tag, op, head, head_len, slot, slot_len, word, offer, out,
	    copy)));
}

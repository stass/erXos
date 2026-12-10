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
 * Every row that carries a word ends in two moves.  The event that ends it
 * makes it ending, which no record finds; a later such event finds it ending
 * and does nothing.  Its word then comes back once, with its kind: an open's
 * end record is queued in that step (a client's close carries its word
 * itself), and a grant's once its table has no row in use (grant_settle), so
 * it reaches the owner behind every record handed on through the grant.  A
 * row hands its word back when the word leaves the core and keeps none after
 * (row_t's holds), so no later event can hand it back again.  At an owner's
 * end every row of it that still holds its word queues it free.
 *
 * An end record is its row: the queue links rows, and an end record's tag
 * names its row's id past the records in flight, so queuing one never needs
 * room.  A lane's index is given out again once no record from it is in
 * flight; a grant row names its lane by label, so it outlives the index.
 */

#include <errno.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <string.h>

#include <erx/abi.h>
#include <erx/file_core.h>
#include <erx/file_lane.h>

#include "erx_file_core_impl.h"

#define	OPENS			ERX_FILE_GRANT_OPENS
/* An open row's last generation: the row retires when that open ends. */
#define	OPEN_GENERATION_LAST	UINT32_MAX
/* A close of an ended owner's open, which the core answers itself. */
#define	CLOSED_HERE		(-1)

/* The places a record reached: its grant row, and the open row of its grant's table each open place names. */
typedef struct reached {
	uint32_t		grant;
	uint32_t		nplaces;
	erx_file_place_t	place[ERX_FILE_PLACES_MAX];
	uint32_t		open[ERX_FILE_PLACES_MAX];
} reached_t;

static open_row_t *
open_at(erx_file_core_t *c, uint32_t g, uint32_t place)
{
	return (&c->open[(size_t)g * OPENS + place]);
}

/* The row an end record's id names: a grant row's index, or past them an open row's place among the tables. */
static row_t *
row_at(erx_file_core_t *c, uint32_t id)
{
	return (id < c->grants ? &c->grant[id].row : &c->open[id - c->grants].row);
}

static uint32_t
open_id(const erx_file_core_t *c, uint32_t g, uint32_t place)
{
	return (c->grants + g * OPENS + place);
}

/* The live lane label names, or NULL. */
static lane_t *
live_lane(erx_file_core_t *c, uint64_t label)
{
	uint32_t index = caller_live(c, label);

	return (index != CALLER_NONE && index >= c->images ? &c->lane[index - c->images] : NULL);
}

static uint64_t
label_of_lane(erx_file_core_t *c, const lane_t *l)
{
	return (caller_label(c, c->images + (uint32_t)(l - c->lane)));
}

/* An ended lane's index is free once no record from it is in flight. */
static void
lane_settle(lane_t *l)
{
	if (l->caller.state == CALLER_ENDED && l->caller.detached == 0)
		l->caller.state = CALLER_FREE;
}

/* Answers the record held at the lane's tag with a status alone. */
static void
lane_status(lane_t *l, erx_file_tag_t tag, int32_t status)
{
	erx_file_reply_t rep = { .status = status, .size = ERX_FILE_STATUS_BYTES };

	memcpy(rep.head, &status, sizeof(status));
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

/* The open row of a grant made on lane label that number names by place and generation, or NULL. */
static open_row_t *
named_open(erx_file_core_t *c, uint64_t label, uint64_t number, uint32_t *g, uint32_t *place)
{
	uint32_t index = (uint32_t)number;
	open_row_t *o;

	*g = index / OPENS;
	*place = index % OPENS;
	if (*g >= c->grants || c->grant[*g].row.state == ROW_FREE || c->grant[*g].lane != label ||
	    *place >= c->grant[*g].fresh)
		return (NULL);
	o = open_at(c, *g, *place);
	return (o->row.generation == number >> 32 ? o : NULL);
}

/* Queues row id behind everything queued before it, its word to come back as kind. */
static void
queue(erx_file_core_t *c, uint32_t id, erx_file_back_kind_t kind)
{
	row_t *r = row_at(c, id);

	r->queued = true;
	r->kind = (uint8_t)kind;
	r->next = ROW_NONE;
	if (c->queue_tail == ROW_NONE)
		c->queue_head = id;
	else
		row_at(c, c->queue_tail)->next = id;
	c->queue_tail = id;
}

static void
grant_free(erx_file_core_t *c, uint32_t g)
{
	c->grant[g].row.state = ROW_FREE;
	c->grant[g].row.word = 0;
}

/*
 * An ending grant whose table has no row in use queues its end record, once:
 * it holds its word until the record is taken.  An ended owner's grant goes
 * once its table is empty and its word has been taken.
 */
static void
grant_settle(erx_file_core_t *c, uint32_t g)
{
	grant_t *gr = &c->grant[g];

	if (gr->used != 0 || gr->row.queued)
		return;
	if (gr->row.state == ROW_ENDING && gr->row.holds)
		queue(c, g, ERX_FILE_BACK_CLUNK);
	else if (gr->row.state == ROW_ORPHAN)
		grant_free(c, g);
}

/* Makes live open row place of grant g ending, and queues its end record. */
static void
open_end(erx_file_core_t *c, uint32_t g, uint32_t place)
{
	open_at(c, g, place)->row.state = ROW_ENDING;
	queue(c, open_id(c, g, place), ERX_FILE_BACK_CLUNK);
}

/* Takes a row of grant g's table, the longest free first; ROW_NONE when all 4,096 are taken. */
static uint32_t
open_take(erx_file_core_t *c, uint32_t g)
{
	grant_t *gr = &c->grant[g];
	uint32_t place, generation;

	if (gr->fresh < OPENS) {
		/* A row never written, free since the core began: its first open has generation 1. */
		place = gr->fresh++;
		generation = 1;
	} else if (gr->free_head != ROW_NONE) {
		place = gr->free_head;
		generation = open_at(c, g, place)->row.generation + 1;
		gr->free_head = open_at(c, g, place)->row.next;
		if (gr->free_head == ROW_NONE)
			gr->free_tail = ROW_NONE;
	} else {
		return (ROW_NONE);
	}
	*open_at(c, g, place) = (open_row_t){ .row = { .generation = generation, .state = ROW_MAKING } };
	gr->used++;
	return (place);
}

/* Frees open row place of grant g at the tail of its free rows, or retires it after its last generation. */
static void
open_free(erx_file_core_t *c, uint32_t g, uint32_t place)
{
	grant_t *gr = &c->grant[g];
	open_row_t *o = open_at(c, g, place);

	gr->used--;
	o->row.word = 0;
	o->row.holds = false;
	if (o->row.generation == OPEN_GENERATION_LAST) {
		o->row.state = ROW_RETIRED;
	} else {
		o->row.state = ROW_FREE;
		o->row.next = ROW_NONE;
		if (gr->free_tail == ROW_NONE)
			gr->free_head = place;
		else
			open_at(c, g, gr->free_tail)->row.next = place;
		gr->free_tail = place;
	}
	grant_settle(c, g);
}

/* An open nothing finds goes once its word, queued free, has been taken. */
static void
open_settle(erx_file_core_t *c, uint32_t g, uint32_t place)
{
	open_row_t *o = open_at(c, g, place);

	if (o->row.state == ROW_DEAD && !o->row.queued)
		open_free(c, g, place);
}

/* Makes grant row g ending: each of its live owner opens ends, and it sends its own end record once none is left. */
static void
grant_end(erx_file_core_t *c, uint32_t g)
{
	c->grant[g].row.state = ROW_ENDING;
	for (uint32_t i = 0; i < c->grant[g].fresh; i++)
		if (open_at(c, g, i)->row.state == ROW_LIVE)
			open_end(c, g, i);
	grant_settle(c, g);
}

bool
erx_file_lane_up(erx_file_core_t *c, erx_file_lane_server_t *end, uint64_t domain, uint64_t *label)
{
	for (uint32_t i = 0; i < c->lanes; i++)
		if (c->lane[i].caller.state == CALLER_LIVE && c->lane[i].domain == domain)
			return (false);
	for (uint32_t i = 0; i < c->lanes; i++) {
		lane_t *l = &c->lane[i];

		if (!caller_give(c, c->images + i, label))
			continue;
		l->domain = domain;
		l->end = end;
		for (uint32_t p = 0; p < ERX_FILE_LANE_POSITIONS; p++)
			l->entry[p] = FLIGHT_NONE;
		return (true);
	}
	return (false);
}

bool
erx_file_lane_down(erx_file_core_t *c, uint64_t label)
{
	lane_t *l = live_lane(c, label);

	if (l == NULL)
		return (false);
	for (uint32_t p = 0; p < ERX_FILE_LANE_POSITIONS; p++) {
		if (l->entry[p] == FLIGHT_NONE)
			continue;
		c->flight[l->entry[p]].attached = false;
		l->caller.detached++;
		l->entry[p] = FLIGHT_NONE;
	}
	l->caller.state = CALLER_ENDED;
	l->end = NULL;
	for (uint32_t g = 0; g < c->grants; g++) {
		grant_t *gr = &c->grant[g];

		if (gr->lane != label)
			continue;
		if (gr->row.state == ROW_LIVE) {
			grant_end(c, g);
			continue;
		}
		if (gr->row.state != ROW_ORPHAN)
			continue;
		/* The opens an ended owner left go with their client's lane. */
		for (uint32_t i = 0; i < gr->fresh; i++) {
			if (open_at(c, g, i)->row.state != ROW_ORPHAN)
				continue;
			open_at(c, g, i)->row.state = ROW_DEAD;
			open_settle(c, g, i);
		}
		grant_settle(c, g);
	}
	lane_settle(l);
	return (true);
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
	bool spent = g->fresh == OPENS && g->free_head == ROW_NONE;

	switch (r->op->number) {
	case ERX_FILE_OP_OPEN: {
		erx_file_open_head_t h;

		memcpy(&h, r->head, sizeof(h));
		if (spent)
			return (EMFILE);
		if (h.access == ERX_FILE_ACCESS_NONE && (h.flags & (ERX_FILE_OPEN_CREATE | ERX_FILE_OPEN_TRUNC)) != 0)
			return (EINVAL);
		return (0);
	}
	case ERX_FILE_OP_MKDIR: {
		erx_file_mkdir_head_t h;

		memcpy(&h, r->head, sizeof(h));
		return (h.hold && spent ? EMFILE : 0);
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
 * (EACCES), an open place a live open of a grant made on it (EBADF), or an
 * open an ended owner left (EIO).  0 with its grant row and its open's place.
 */
static int
place_check(erx_file_core_t *c, uint64_t label, const erx_file_place_t *p, uint32_t *g, uint32_t *open)
{
	open_row_t *o;

	*open = ROW_NONE;
	if (p->kind == ERX_FILE_PLACE_GRANT) {
		*g = live_grant(c, p->number);
		return (*g == ROW_NONE || c->grant[*g].lane != label ? EACCES : 0);
	}
	if ((o = named_open(c, label, p->number, g, open)) == NULL)
		return (EBADF);
	if (o->row.state == ROW_ORPHAN)
		return (EIO);
	return (o->row.state == ROW_LIVE ? 0 : EBADF);
}

/*
 * "What the core compares", checks 1 to 7, of record r from lane l, whose
 * peer is the sending domain (check 1; the decoder made check 8): every
 * place passes check 2 or 3 first; the first gives the record's one grant,
 * and every later place must be that grant or an open of its table (check
 * 4).  0 with what it reached, CLOSED_HERE for a close of an open an ended
 * owner left, or the errno to answer.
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

		error = place_check(c, label, &at->place[k], &g, &at->open[k]);
		if (error == EIO && k == 0 && r->op->number == ERX_FILE_OP_CLOSE) {
			at->grant = g;
			return (CLOSED_HERE);
		}
		if (error != 0)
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

erx_file_lane_then_t
erx_file_lane_step(erx_file_core_t *c, uint64_t label, uint32_t position, uint8_t *bytes, uint8_t *copy,
    erx_file_record_t *r, erx_file_carry_t *out)
{
	lane_t *l = live_lane(c, label);
	erx_file_tag_t ltag;
	open_row_t *o;
	reached_t at;
	flight_t *f;
	uint32_t e;
	int error;

	memset(out, 0, sizeof(*out));
	if (l == NULL || position >= ERX_FILE_LANE_POSITIONS)
		return (ERX_FILE_LANE_THEN_NOTHING);
	switch (erx_file_lane_take(l->end, position, bytes, copy, r, &ltag)) {
	case ERX_FILE_LANE_CANCEL:
		e = l->entry[position];
		if (e == FLIGHT_NONE)
			return (ERX_FILE_LANE_THEN_NOTHING);
		out->owner = c->flight[e].owner;
		out->tag = (erx_file_tag_t){ .entry = e, .generation = c->flight[e].generation };
		out->op = ERX_FILE_OP_CANCEL;
		return (ERX_FILE_LANE_THEN_CANCEL);
	case ERX_FILE_LANE_RECORD:
	case ERX_FILE_LANE_RECORD_CANCELLED:
		break;
	default:
		return (ERX_FILE_LANE_THEN_NOTHING);
	}
	error = admit(c, l, r, &at);
	if (error == CLOSED_HERE) {
		/* Its owner ended: no owner is left to answer the close, and the open goes. */
		open_at(c, at.grant, at.open[0])->row.state = ROW_DEAD;
		open_settle(c, at.grant, at.open[0]);
		lane_status(l, ltag, 0);
		return (ERX_FILE_LANE_THEN_NOTHING);
	}
	if (error != 0) {
		lane_status(l, ltag, error);
		return (ERX_FILE_LANE_THEN_NOTHING);
	}
	f = flight_take(c, FLIGHT_LANE);
	e = (uint32_t)(f - c->flight);
	f->owner = c->grant[at.grant].owner;
	f->lane = (uint32_t)(l - c->lane);
	f->lane_tag = ltag;
	f->grant = at.grant;
	f->record = *r;
	f->record.tail.copy = NULL;
	l->entry[position] = e;
	if (makes_open(r))
		f->open = open_take(c, at.grant);
	else if (at.nplaces > 0 && at.place[0].kind == ERX_FILE_PLACE_OPEN)
		f->open = at.open[0];
	if (f->open != ROW_NONE)
		f->open_generation = open_at(c, at.grant, f->open)->row.generation;
	*out = (erx_file_carry_t){ .owner = f->owner, .tag = { .entry = e, .generation = f->generation },
	    .op = r->op->number, .end = ERX_FILE_END_NONE, .record = r, .nwords = 1 };
	out->word[0] = c->grant[at.grant].row.word;
	for (uint32_t k = 0; k < at.nplaces; k++)
		if (at.place[k].kind == ERX_FILE_PLACE_OPEN)
			out->word[out->nwords++] = open_at(c, at.grant, at.open[k])->row.word;
	/* A client's close is its open's end record: the word leaves the row with it. */
	if (r->op->number == ERX_FILE_OP_CLOSE) {
		o = open_at(c, at.grant, f->open);
		out->back = (erx_file_back_t){ .kind = ERX_FILE_BACK_CLUNK, .word = o->row.word };
		o->row.state = ROW_CLOSING;
		o->row.holds = false;
		o->row.word = 0;
	}
	return (ERX_FILE_LANE_THEN_CARRY);
}

bool
erx_file_owner_start(erx_file_core_t *c, uint32_t *owner)
{
	for (uint32_t i = 0; i < c->owners; i++) {
		if (c->owner[i].live)
			continue;
		/* Owner numbers are never given twice: once the counter wraps no owner starts. */
		if (c->owner_next == ERX_FILE_OWNER_SESSION)
			return (false);
		c->owner[i] = (owner_t){ .live = true, .id = c->owner_next++ };
		*owner = c->owner[i].id;
		return (true);
	}
	return (false);
}

/* The owner whose row id is: its grant's. */
static uint32_t
row_owner(const erx_file_core_t *c, uint32_t id)
{
	return (c->grant[id < c->grants ? id : (id - c->grants) / OPENS].owner);
}

/* An ended owner's open row: one a client holds stays as an ended open, and its word, if it holds one, is queued free. */
static void
open_orphan(erx_file_core_t *c, uint32_t g, uint32_t place)
{
	row_t *r = &open_at(c, g, place)->row;

	switch (r->state) {
	case ROW_LIVE:
		r->state = ROW_ORPHAN;
		break;
	case ROW_ENDING:
		r->state = ROW_DEAD;
		break;
	case ROW_MAKING:
	case ROW_CLOSING:
		/* Its record in flight was answered EIO; it holds no word. */
		r->state = ROW_DEAD;
		break;
	default:
		return;
	}
	if (r->holds)
		queue(c, open_id(c, g, place), ERX_FILE_BACK_FREE);
	open_settle(c, g, place);
}

bool
erx_file_owner_end(erx_file_core_t *c, uint32_t owner)
{
	owner_t *o = live_owner(c, owner);
	uint32_t head = ROW_NONE, tail = ROW_NONE;

	if (o == NULL)
		return (false);
	/* Its end records leave the queue; the queue keeps the others in their order. */
	for (uint32_t id = c->queue_head, next; id != ROW_NONE; id = next) {
		row_t *r = row_at(c, id);

		next = r->next;
		if (row_owner(c, id) == owner) {
			r->queued = false;
			continue;
		}
		r->next = ROW_NONE;
		if (tail == ROW_NONE)
			head = id;
		else
			row_at(c, tail)->next = id;
		tail = id;
	}
	c->queue_head = head;
	c->queue_tail = tail;
	for (uint32_t e = 0; e < c->flights; e++) {
		flight_t *f = &c->flight[e];

		if (!f->live || f->kind != FLIGHT_LANE || f->owner != owner)
			continue;
		if (f->attached) {
			lane_t *l = &c->lane[f->lane];

			lane_status(l, f->lane_tag, EIO);
			l->entry[f->lane_tag.entry] = FLIGHT_NONE;
		} else {
			c->lane[f->lane].caller.detached--;
			lane_settle(&c->lane[f->lane]);
		}
		flight_finish(c, e);
	}
	/* Its grants first, so that ending their opens queues no end record; then each row's word, free. */
	for (uint32_t g = 0; g < c->grants; g++) {
		grant_t *gr = &c->grant[g];

		if (gr->row.state == ROW_FREE || gr->owner != owner)
			continue;
		gr->row.state = ROW_ORPHAN;
		if (gr->row.holds)
			queue(c, g, ERX_FILE_BACK_FREE);
		for (uint32_t i = 0; i < gr->fresh; i++)
			open_orphan(c, g, i);
		grant_settle(c, g);
	}
	o->live = false;
	return (true);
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

		if (gr->row.state != ROW_FREE)
			continue;
		/* The row's generation and its table's rows go on from the grant made on it before. */
		gr->row = (row_t){ .word = word, .generation = gr->row.generation + 1, .state = ROW_LIVE, .holds = true };
		gr->rights = (uint8_t)rights;
		gr->owner = owner;
		gr->number = c->grant_next++;
		gr->lane = label_of_lane(c, &c->lane[li]);
		gr->root = root;
		*number = gr->number;
		return (0);
	}
	return (ENFILE);
}

int
erx_file_revoke(erx_file_core_t *c, uint32_t owner, uint64_t number)
{
	uint32_t g = live_grant(c, number);

	if (g == ROW_NONE || c->grant[g].owner != owner)
		return (EACCES);
	grant_end(c, g);
	return (0);
}

bool
erx_file_next(erx_file_core_t *c, erx_file_carry_t *out)
{
	uint32_t id = c->queue_head, g;
	row_t *r;

	if (id == ROW_NONE)
		return (false);
	r = row_at(c, id);
	c->queue_head = r->next;
	if (c->queue_head == ROW_NONE)
		c->queue_tail = ROW_NONE;
	r->queued = false;
	r->next = ROW_NONE;
	g = id < c->grants ? id : (id - c->grants) / OPENS;
	*out = (erx_file_carry_t){ .owner = c->grant[g].owner, .back = { .kind = r->kind, .word = r->word } };
	r->holds = false;
	r->word = 0;
	if (out->back.kind == ERX_FILE_BACK_FREE) {
		if (id < c->grants)
			grant_settle(c, g);
		else
			open_settle(c, g, (id - c->grants) % OPENS);
		return (true);
	}
	out->tag = (erx_file_tag_t){ .entry = c->flights + id, .generation = r->generation };
	out->op = ERX_FILE_OP_CLOSE;
	out->end = id < c->grants ? ERX_FILE_END_GRANT : ERX_FILE_END_OPEN;
	out->nwords = 1;
	out->word[0] = id < c->grants ? out->back.word : c->grant[g].row.word;
	if (id >= c->grants)
		out->word[out->nwords++] = out->back.word;
	return (true);
}

/*
 * The owner answered the end record tag names: the row ends.  False when tag
 * names no row whose end record owner holds, with nothing changed.
 */
static bool
end_answered(erx_file_core_t *c, uint32_t owner, erx_file_tag_t tag, uint16_t op)
{
	uint32_t id = tag.entry - c->flights, g, place;
	row_t *r;

	if (op != ERX_FILE_OP_CLOSE || id >= c->grants + c->grants * OPENS)
		return (false);
	g = id < c->grants ? id : (id - c->grants) / OPENS;
	place = id < c->grants ? ROW_NONE : (id - c->grants) % OPENS;
	/* An open row past its table's fresh rows was never written. */
	if (place != ROW_NONE && place >= c->grant[g].fresh)
		return (false);
	r = row_at(c, id);
	if (r->state != ROW_ENDING || r->queued || r->holds || r->generation != tag.generation ||
	    c->grant[g].owner != owner)
		return (false);
	if (place == ROW_NONE)
		grant_free(c, g);
	else
		open_free(c, g, place);
	return (true);
}

/*
 * What the owner's answer to f does to the rows it names, before anything is
 * published: word is the open's when the answer made an owner open or moved
 * one.  Answers whether a client that lives is answered EIO instead: an open
 * made after its grant or its lane ended, which is made ending at once.
 */
static bool
rows_answered(erx_file_core_t *c, const flight_t *f, bool ok, const uint64_t *word, erx_file_reply_t *out,
    erx_file_served_t *done)
{
	open_row_t *o = f->open != ROW_NONE ? open_at(c, f->grant, f->open) : NULL;
	/* The open a remove or a rename_open acts on, while it lives: it may have ended and its row gone since. */
	bool same = o != NULL && o->row.state == ROW_LIVE && o->row.generation == f->open_generation;
	erx_file_place_t places[ERX_FILE_PLACES_MAX];

	switch (f->record.op->number) {
	case ERX_FILE_OP_CLOSE:
		open_free(c, f->grant, f->open);
		return (false);
	case ERX_FILE_OP_REMOVE:
		/* A remove that crossed its open's end finds it ending and sends nothing more. */
		if (ok && same)
			open_end(c, f->grant, f->open);
		return (false);
	case ERX_FILE_OP_RENAME_OPEN:
		if (word == NULL)
			return (false);
		/* The two words share the open's handle: the one the row does not keep comes back free. */
		done->back = (erx_file_back_t){ .kind = ERX_FILE_BACK_FREE, .word = *word };
		if (same) {
			done->back.word = o->row.word;
			o->row.word = *word;
		}
		return (false);
	default:
		break;
	}
	if (!makes_open(&f->record))
		return (false);
	if (word == NULL) {
		open_free(c, f->grant, f->open);
		return (false);
	}
	o->row.word = *word;
	o->row.holds = true;
	if (!f->attached || c->grant[f->grant].row.state != ROW_LIVE) {
		open_end(c, f->grant, f->open);
		return (true);
	}
	(void)erx_file_record_places(&f->record, places);
	o->row.state = ROW_LIVE;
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
	return (false);
}

bool
erx_file_serve_reply(erx_file_core_t *c, uint32_t owner, erx_file_tag_t tag, uint16_t op, const void *head,
    size_t head_len, const void *slot, size_t slot_len, const uint64_t *word, erx_file_reply_t *out, uint8_t *copy,
    erx_file_served_t *done)
{
	flight_t *f;
	/* A reply's tail lands in the record's lane slot, so it is held to a slot's bytes. */
	size_t bound = slot_len < ERX_PROG_DATA_SLOT_BYTES ? slot_len : ERX_PROG_DATA_SLOT_BYTES;
	bool moves, ok = false;
	lane_t *l;

	*done = (erx_file_served_t){ 0 };
	if (tag.entry >= c->flights) {
		if (word != NULL || !end_answered(c, owner, tag, op))
			goto drop;
		return (true);
	}
	if ((f = flight_named(c, owner, tag, op, FLIGHT_LANE)) == NULL)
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
	if (rows_answered(c, f, ok, word, out, done) && f->attached)
		*out = (erx_file_reply_t){ .status = EIO, .size = ERX_FILE_STATUS_BYTES, .head = { (uint32_t)EIO } };
	if (f->attached) {
		(void)erx_file_lane_answer(l->end, f->lane_tag, out, slot);
		l->entry[f->lane_tag.entry] = FLIGHT_NONE;
		done->ring = label_of_lane(c, l);
	} else {
		l->caller.detached--;
	}
	flight_finish(c, tag.entry);
	lane_settle(l);
	return (true);
drop:
	c->dropped++;
	return (false);
}

/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The serving core's rows (include/erx/file_core.h; docs/design-file-requests.md,
 * "The serving core", "Grants and opens are rows of the core" to "What the
 * core compares"): client domains' record lanes as callers of the core, the
 * owners' grant rows, each lane's table of owner opens, the checks a record
 * passes before it reaches an owner, and the end records by which each row's
 * word comes back.
 *
 * Every row that carries a word ends in two moves.  The event that ends it
 * makes it ending, which no record finds; a later such event finds it ending
 * and does nothing.  Its word then comes back by one path: an open's end
 * record is queued in that step (a client's close is its own), and a grant's
 * once its count of open rows reaches zero (grant_settle), so it reaches the
 * owner behind every record handed on through the grant.  The owner's answer
 * to the end record frees the row.  An open answered after its grant or its
 * domain ended makes no row, and its word comes back in the reply's answer.
 *
 * The records in flight hold one entry for each lane position and one for
 * each row's end record, so taking an entry never fails: a lane's index is
 * given out again only once no record from it is in flight and no row of its
 * open table is in use, and a grant row once its end record is answered.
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

#define	INDEX_BITS	16
#define	INDEX_MASK	(ERX_FILE_IMAGES_MAX - 1)
/* An open row's last generation: the row retires when that open ends. */
#define	OPEN_GENERATION_LAST	UINT32_MAX

/* The places a record reached: its grant row, and the open row of each place that names an open. */
typedef struct reached {
	uint32_t		grant;
	uint32_t		nplaces;
	erx_file_place_t	place[ERX_FILE_PLACES_MAX];
	uint32_t		open[ERX_FILE_PLACES_MAX];
} reached_t;

static uint64_t
lane_label(const erx_file_core_t *c, uint32_t index)
{
	return (c->lane[index].generation << INDEX_BITS | index);
}

/* The live lane label names, or NULL. */
static lane_t *
live_lane(erx_file_core_t *c, uint64_t label)
{
	uint64_t index = label & INDEX_MASK;
	lane_t *l;

	if (index >= c->lanes)
		return (NULL);
	l = &c->lane[index];
	return (l->state == LANE_LIVE && l->generation == label >> INDEX_BITS ? l : NULL);
}

/* An ended lane's index is free once nothing rests on it: no record in flight and no open row in use. */
static void
lane_settle(lane_t *l)
{
	if (l->state == LANE_ENDED && l->detached == 0 && l->used == 0)
		l->state = LANE_FREE;
}

/* Answers the record held at the lane's tag with errno alone. */
static void
lane_refuse(lane_t *l, erx_file_tag_t tag, int32_t error)
{
	erx_file_reply_t rep = { .status = error, .size = ERX_FILE_STATUS_BYTES };

	memcpy(rep.head, &error, sizeof(error));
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
		if (c->grant[i].state == ROW_LIVE && c->grant[i].number == number)
			return (i);
	return (ROW_NONE);
}

static uint64_t
open_number(const lane_t *l, uint32_t index)
{
	return ((uint64_t)l->row[index].generation << 32 | index);
}

/* The index of the live open row of l that number names by index and generation, or ROW_NONE. */
static uint32_t
live_open(const erx_file_core_t *c, const lane_t *l, uint64_t number)
{
	uint32_t index = (uint32_t)number;

	if (index >= c->opens || l->row[index].state != ROW_LIVE || l->row[index].generation != number >> 32)
		return (ROW_NONE);
	return (index);
}

/* Queues entry f, an end record, behind every record handed on before it. */
static void
queue(erx_file_core_t *c, flight_t *f)
{
	uint32_t e = (uint32_t)(f - c->flight);

	f->queued = true;
	f->next = FLIGHT_NONE;
	if (c->queue_tail == FLIGHT_NONE)
		c->queue_head = e;
	else
		c->flight[c->queue_tail].next = e;
	c->queue_tail = e;
}

/* Queues the end record of grant row g, or, with lane and open, of that open row. */
static void
end_record(erx_file_core_t *c, uint32_t g, uint32_t lane, uint32_t open)
{
	flight_t *f = flight_take(c, FLIGHT_END);

	f->owner = c->grant[g].owner;
	f->grant = g;
	f->lane = lane;
	f->open = open;
	f->record = (erx_file_record_t){ .form = ERX_FILE_OWNER, .op = &erx_file_ops[ERX_FILE_OP_CLOSE] };
	queue(c, f);
}

/* An ending grant with no open left sends its end record, once. */
static void
grant_settle(erx_file_core_t *c, uint32_t g)
{
	grant_t *gr = &c->grant[g];

	if (gr->state != ROW_ENDING || gr->count != 0 || gr->sent)
		return;
	gr->sent = true;
	end_record(c, g, ROW_NONE, ROW_NONE);
}

/* Makes live open row index of lane ending, and queues its end record. */
static void
open_end(erx_file_core_t *c, uint32_t lane, uint32_t index)
{
	c->lane[lane].row[index].state = ROW_ENDING;
	end_record(c, c->lane[lane].row[index].grant, lane, index);
}

/* Takes an open row of l for grant g, counted against it; ROW_NONE when the table is full. */
static uint32_t
open_take(erx_file_core_t *c, lane_t *l, uint32_t g)
{
	uint32_t index;
	open_row_t *o;

	if (l->free != ROW_NONE) {
		index = l->free;
		l->free = l->row[index].next;
	} else if (l->fresh < c->opens) {
		index = l->fresh++;
	} else {
		return (ROW_NONE);
	}
	o = &l->row[index];
	o->generation++;
	o->state = ROW_MAKING;
	o->grant = g;
	o->word = 0;
	o->qid = (erx_file_qid_t){ 0 };
	o->access = ERX_FILE_ACCESS_NONE;
	o->append = false;
	o->walked = false;
	c->grant[g].count++;
	l->used++;
	return (index);
}

/* Frees open row index of l, or retires it after its last generation, and settles its grant and lane. */
static void
open_free(erx_file_core_t *c, lane_t *l, uint32_t index)
{
	open_row_t *o = &l->row[index];
	uint32_t g = o->grant;

	c->grant[g].count--;
	l->used--;
	o->word = 0;
	if (o->generation == OPEN_GENERATION_LAST) {
		o->state = ROW_RETIRED;
	} else {
		o->state = ROW_FREE;
		o->next = l->free;
		l->free = index;
	}
	grant_settle(c, g);
	lane_settle(l);
}

/* Makes grant row g ending: each of its live owner opens ends, and it sends its own end record once none is left. */
static void
grant_end(erx_file_core_t *c, uint32_t g)
{
	c->grant[g].state = ROW_ENDING;
	for (uint32_t li = 0; li < c->lanes; li++) {
		lane_t *l = &c->lane[li];

		if ((l->state != LANE_LIVE && l->state != LANE_ENDED) || l->domain != c->grant[g].domain)
			continue;
		for (uint32_t i = 0; i < l->fresh; i++)
			if (l->row[i].state == ROW_LIVE && l->row[i].grant == g)
				open_end(c, li, i);
	}
	grant_settle(c, g);
}

bool
erx_file_lane_up(erx_file_core_t *c, erx_file_lane_server_t *end, uint64_t domain, uint64_t *label)
{
	for (uint32_t i = 0; i < c->lanes; i++) {
		lane_t *l = &c->lane[i];

		if (l->state != LANE_FREE)
			continue;
		if (l->generation + 1 >= c->generation_end) {
			l->state = LANE_RETIRED;
			continue;
		}
		l->generation++;
		l->state = LANE_LIVE;
		l->domain = domain;
		l->end = end;
		l->detached = 0;
		for (uint32_t p = 0; p < ERX_FILE_LANE_POSITIONS; p++)
			l->entry[p] = FLIGHT_NONE;
		/* A new connection numbers its opens afresh: no number of the last one reaches it. */
		memset(l->row, 0, (size_t)c->opens * sizeof(open_row_t));
		l->used = 0;
		l->free = ROW_NONE;
		l->fresh = 0;
		*label = lane_label(c, i);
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
		l->detached++;
		l->entry[p] = FLIGHT_NONE;
	}
	l->state = LANE_ENDED;
	l->end = NULL;
	for (uint32_t g = 0; g < c->grants; g++)
		if (c->grant[g].state == ROW_LIVE && c->grant[g].domain == l->domain)
			grant_end(c, g);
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
 * (admit/3 in erx_fs_owner.erl): an open's or a held mkdir's count, then
 * what an operation on an open needs of its access and kind.  o is the
 * record's open row when its first place is an open field.
 */
static int
admit_op(const erx_file_core_t *c, const lane_t *l, const erx_file_record_t *r, const grant_t *g,
    const open_row_t *o)
{
	/* A grant's count, and the room in its domain's table, bound the opens a record may make. */
	bool spent = g->count >= ERX_FILE_GRANT_OPENS;

	spent = spent || (l->free == ROW_NONE && l->fresh == c->opens);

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
 * "What the core compares", checks 1 to 7, of record r from lane l, whose
 * peer is the sending domain (check 1; the decoder made check 8): its first
 * place gives its one grant, a live grant row of l's domain or the grant of
 * a live open of l's table; every later place is looked up among that
 * grant's rows alone.  0 with what it reached, or the errno to answer.
 */
static int
admit(const erx_file_core_t *c, const lane_t *l, const erx_file_record_t *r, reached_t *at)
{
	const open_row_t *first = NULL;
	const grant_t *g;

	at->nplaces = erx_file_record_places(r, at->place);
	for (uint32_t k = 0; k < at->nplaces; k++) {
		const erx_file_place_t *p = &at->place[k];

		at->open[k] = ROW_NONE;
		if (p->kind == ERX_FILE_PLACE_GRANT) {
			if (k == 0) {
				at->grant = live_grant(c, p->number);
				if (at->grant == ROW_NONE || c->grant[at->grant].domain != l->domain)
					return (EACCES);
			} else if (p->number != c->grant[at->grant].number) {
				return (EXDEV);
			}
			continue;
		}
		at->open[k] = live_open(c, l, p->number);
		if (k == 0) {
			if (at->open[k] == ROW_NONE)
				return (EBADF);
			at->grant = l->row[at->open[k]].grant;
			/* An open field, not a walk from an open: the operation acts on the open itself. */
			if (!(erx_file_nodes[r->op->fields].rules & ERX_FILE_RULE_PLACE))
				first = &l->row[at->open[k]];
		} else if (at->open[k] == ROW_NONE || l->row[at->open[k]].grant != at->grant) {
			return (EXDEV);
		}
	}
	g = &c->grant[at->grant];
	if (erx_file_record_writes(r) && g->rights != ERX_FILE_RW)
		return (EROFS);
	return (admit_op(c, l, r, g, first));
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
	if ((error = admit(c, l, r, &at)) != 0) {
		lane_refuse(l, ltag, error);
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
		f->open = open_take(c, l, at.grant);
	else if (at.nplaces > 0 && at.place[0].kind == ERX_FILE_PLACE_OPEN)
		f->open = at.open[0];
	if (f->open != ROW_NONE)
		f->open_generation = l->row[f->open].generation;
	/* A client's close is its open's end record. */
	if (r->op->number == ERX_FILE_OP_CLOSE)
		l->row[f->open].state = ROW_ENDING;
	*out = (erx_file_carry_t){ .owner = f->owner, .tag = { .entry = e, .generation = f->generation },
	    .op = r->op->number, .end = ERX_FILE_END_NONE, .record = r, .nwords = 1 };
	out->word[0] = c->grant[at.grant].word;
	for (uint32_t k = 0; k < at.nplaces; k++)
		if (at.place[k].kind == ERX_FILE_PLACE_OPEN)
			out->word[out->nwords++] = l->row[at.open[k]].word;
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

bool
erx_file_owner_end(erx_file_core_t *c, uint32_t owner)
{
	owner_t *o = live_owner(c, owner);
	uint32_t head = FLIGHT_NONE, tail = FLIGHT_NONE;

	if (o == NULL)
		return (false);
	/* Its end records leave the queue; the queue keeps the others in their order. */
	for (uint32_t e = c->queue_head, next; e != FLIGHT_NONE; e = next) {
		next = c->flight[e].next;
		if (c->flight[e].owner == owner) {
			c->flight[e].queued = false;
			continue;
		}
		c->flight[e].next = FLIGHT_NONE;
		if (tail == FLIGHT_NONE)
			head = e;
		else
			c->flight[tail].next = e;
		tail = e;
	}
	c->queue_head = head;
	c->queue_tail = tail;
	for (uint32_t e = 0; e < c->flights; e++) {
		flight_t *f = &c->flight[e];

		if (!f->live || f->kind == FLIGHT_IMAGE || f->owner != owner)
			continue;
		if (f->kind == FLIGHT_LANE && f->attached) {
			lane_t *l = &c->lane[f->lane];

			lane_refuse(l, f->lane_tag, EIO);
			l->entry[f->lane_tag.entry] = FLIGHT_NONE;
		} else if (f->kind == FLIGHT_LANE) {
			c->lane[f->lane].detached--;
		}
		flight_finish(c, e);
	}
	/* Its grants go first, so freeing their opens sends no end record. */
	for (uint32_t g = 0; g < c->grants; g++)
		if (c->grant[g].state != ROW_FREE && c->grant[g].owner == owner)
			c->grant[g] = (grant_t){ .state = ROW_FREE };
	for (uint32_t li = 0; li < c->lanes; li++) {
		lane_t *l = &c->lane[li];

		for (uint32_t i = 0; i < l->fresh; i++) {
			open_row_t *row = &l->row[i];

			if ((row->state == ROW_MAKING || row->state == ROW_LIVE || row->state == ROW_ENDING) &&
			    c->grant[row->grant].state == ROW_FREE)
				open_free(c, l, i);
		}
		lane_settle(l);
	}
	o->live = false;
	return (true);
}

bool
erx_file_grant(erx_file_core_t *c, uint32_t owner, uint64_t domain, erx_file_rights_t rights, uint64_t root,
    uint64_t word, uint64_t *number)
{
	if (live_owner(c, owner) == NULL || rights < ERX_FILE_RO || rights > ERX_FILE_RX)
		return (false);
	for (uint32_t g = 0; g < c->grants; g++) {
		if (c->grant[g].state != ROW_FREE)
			continue;
		c->grant[g] = (grant_t){ .state = ROW_LIVE, .rights = (uint8_t)rights, .owner = owner,
		    .number = c->grant_next++, .domain = domain, .root = root, .word = word };
		*number = c->grant[g].number;
		return (true);
	}
	return (false);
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
	uint32_t e = c->queue_head;
	flight_t *f;

	if (e == FLIGHT_NONE)
		return (false);
	f = &c->flight[e];
	c->queue_head = f->next;
	if (c->queue_head == FLIGHT_NONE)
		c->queue_tail = FLIGHT_NONE;
	f->queued = false;
	f->next = FLIGHT_NONE;
	*out = (erx_file_carry_t){ .owner = f->owner, .tag = { .entry = e, .generation = f->generation },
	    .op = ERX_FILE_OP_CLOSE, .end = f->open == ROW_NONE ? ERX_FILE_END_GRANT : ERX_FILE_END_OPEN, .nwords = 1 };
	out->word[0] = c->grant[f->grant].word;
	if (f->open != ROW_NONE)
		out->word[out->nwords++] = c->lane[f->lane].row[f->open].word;
	return (true);
}

/* The owner answered end record f: its row ends. */
static void
end_answered(erx_file_core_t *c, const flight_t *f)
{
	if (f->open != ROW_NONE)
		open_free(c, &c->lane[f->lane], f->open);
	else
		c->grant[f->grant] = (grant_t){ .state = ROW_FREE };
}

/*
 * What the owner's answer to f does to the rows it names, before anything is
 * published: made says the answer made an owner open or moved one, with
 * word.  Answers whether a client that lives is answered EIO instead: an
 * open made after its grant or its domain ended, whose word comes back.
 */
static bool
rows_answered(erx_file_core_t *c, const flight_t *f, bool ok, const uint64_t *word, erx_file_reply_t *out,
    erx_file_served_t *done)
{
	lane_t *l = &c->lane[f->lane];
	open_row_t *o = f->open != ROW_NONE ? &l->row[f->open] : NULL;
	/* The open a remove or a rename_open acts on, while it lives: it may have ended and its row gone since. */
	bool same = o != NULL && o->state == ROW_LIVE && o->generation == f->open_generation;
	erx_file_place_t places[ERX_FILE_PLACES_MAX];

	switch (f->record.op->number) {
	case ERX_FILE_OP_CLOSE:
		open_free(c, l, f->open);
		return (false);
	case ERX_FILE_OP_REMOVE:
		/* A remove that crossed its open's end finds it ending and sends nothing more. */
		if (ok && same)
			open_end(c, f->lane, f->open);
		return (false);
	case ERX_FILE_OP_RENAME_OPEN:
		if (word == NULL)
			return (false);
		done->back = true;
		if (!same) {
			done->word = *word;
		} else {
			done->word = o->word;
			o->word = *word;
		}
		return (false);
	default:
		break;
	}
	if (!makes_open(&f->record))
		return (false);
	if (word == NULL) {
		open_free(c, l, f->open);
		return (false);
	}
	if (!f->attached || c->grant[f->grant].state != ROW_LIVE) {
		done->back = true;
		done->word = *word;
		open_free(c, l, f->open);
		return (true);
	}
	(void)erx_file_record_places(&f->record, places);
	o->state = ROW_LIVE;
	o->word = *word;
	o->walked = places[0].names > 0;
	o->access = ERX_FILE_ACCESS_NONE;
	o->append = false;
	if (f->record.op->number == ERX_FILE_OP_OPEN) {
		erx_file_open_head_t h;

		memcpy(&h, f->record.head, sizeof(h));
		o->access = h.access;
		o->append = (h.flags & ERX_FILE_OPEN_APPEND) != 0;
	} else {
		o->walked = true;
	}
	(void)erx_file_reply_qid(&f->record, out, &o->qid);
	erx_file_reply_set_open(&f->record, out, open_number(l, f->open));
	return (false);
}

bool
erx_file_serve_reply(erx_file_core_t *c, uint32_t owner, erx_file_tag_t tag, uint16_t op, const void *head,
    size_t head_len, const void *slot, size_t slot_len, const uint64_t *word, erx_file_reply_t *out, uint8_t *copy,
    erx_file_served_t *done)
{
	flight_t *f = flight_named(c, owner, tag, op, FLIGHT_LANE);
	/* A reply's tail lands in the record's lane slot, so it is held to a slot's bytes. */
	size_t bound = slot_len < ERX_PROG_DATA_SLOT_BYTES ? slot_len : ERX_PROG_DATA_SLOT_BYTES;
	bool moves, ok = false;
	lane_t *l;

	*done = (erx_file_served_t){ 0 };
	if (f == NULL || (f->kind == FLIGHT_END && word != NULL))
		goto drop;
	if (f->kind == FLIGHT_END) {
		end_answered(c, f);
		flight_finish(c, tag.entry);
		return (true);
	}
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
		done->ring = lane_label(c, f->lane);
	} else {
		l->detached--;
	}
	flight_finish(c, tag.entry);
	lane_settle(l);
	return (true);
drop:
	c->dropped++;
	return (false);
}

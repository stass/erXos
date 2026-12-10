/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The serving core's host driver (file_serve_driver.h), its modes of the
 * share's model: every sequence of fills, reports, holds, reads, drops and
 * releases checked against a pure model of one owner's cached state.
 */

#include <errno.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

#include "file_serve_driver.h"

/*
 * "Fills and change reports, exhaustively", the share's part: a pure model of
 * one owner's cached state (its rows, pages, holds, charge and orders by use)
 * checked against the core after every step of every sequence of
 * MODEL_LENGTH steps over the eleven below.  Files A and B take holds (core
 * opens through a grant rooted at each) and reads of their first page; C's
 * fill of three pages is the eviction pressure.  The share holds A and B
 * whole, two rows and three pages, so a fill past what is free makes room:
 * pages least recently used first, then idle rows, planned whole first, so
 * a fill of C while A and B are both held drops nothing (fill B, hold B,
 * fill A, hold A, fill C).  The shortest sequence
 * whose eviction depends on a read's place by use is five steps long (fill
 * A, fill B, hold A, read A, fill C); six steps add a step after each such
 * eviction (a drop, a release, a report, a fill that then fits), and each of
 * the seeded faults is reached in fewer.  11^6 sequences, each from a new
 * core, run in about 40 s on the host under the sanitizers; 11^7 would take
 * about 7 minutes.
 */
#define	MODEL_FILES	3
#define	MODEL_LENGTH	6
#define	MODEL_PRICE	100u
#define	MODEL_ROW	((uint64_t)ERX_FILE_FILL_CELL + MODEL_PRICE)
#define	MODEL_PAGE	((uint64_t)ERX_FILE_FILL_CELL + ERX_FILE_FILL_PAGE)
#define	MODEL_SHARE	(2 * MODEL_ROW + 3 * MODEL_PAGE)

/* The share of the sequences being checked: MODEL_SHARE, or A's alone for model_lone. */
static uint64_t mshare = MODEL_SHARE;

enum model_op { OP_FILL_A, OP_FILL_B, OP_FILL_C, OP_REPORT_A, OP_REPORT_B, OP_HOLD_A, OP_HOLD_B, OP_READ_A,
    OP_READ_B, OP_DROP, OP_RELEASE, MODEL_OPS };

static const uint64_t model_path[MODEL_FILES] = { 11, 12, 13 };
static const uint32_t model_pages[MODEL_FILES] = { 2, 1, 3 };

typedef enum { M_NONE, M_LIVE, M_CLOSING } mrow_t;

typedef struct model {
	mrow_t		row[MODEL_FILES];
	bool		filled[MODEL_FILES];
	uint8_t		pages[MODEL_FILES];	/* its resident pages, a bit an index */
	uint32_t	holds[MODEL_FILES];
	uint8_t		use[MODEL_FILES];	/* live rows, least recently used first */
	uint32_t	nuse;
	uint8_t		page_use[8];		/* resident pages' marks, least recently used first */
	uint32_t	npage_use;
	uint32_t	dropped;		/* dropped pages whose words the port has not taken */
} model_t;

/* A resident page's mark in the model's order by use: its file and its index. */
static uint8_t
mark(uint32_t file, uint32_t index)
{
	return ((uint8_t)(file << 4 | index));
}

static uint32_t
mark_file(uint8_t m)
{
	return (m >> 4);
}

static uint32_t
mark_index(uint8_t m)
{
	return (m & 15u);
}

/* The sequence of steps being checked, a letter a step, for the diagnostics. */
static char mseq[MODEL_LENGTH + 1];

static void
list_out(uint8_t *l, uint32_t *n, uint8_t x)
{
	uint32_t j = 0;

	for (uint32_t i = 0; i < *n; i++)
		if (l[i] != x)
			l[j++] = l[i];
	*n = j;
}

/* x becomes the most recently used of list l. */
static void
list_last(uint8_t *l, uint32_t *n, uint8_t x)
{
	list_out(l, n, x);
	l[(*n)++] = x;
}

/* What the model's share counts: every row not free, every page resident or dropped; or only what is leaving. */
static uint64_t
model_charge(const model_t *m, bool leaving)
{
	uint64_t sum = (uint64_t)m->dropped * MODEL_PAGE;

	for (uint32_t i = 0; i < MODEL_FILES; i++) {
		if (m->row[i] == M_CLOSING || (!leaving && m->row[i] == M_LIVE))
			sum += MODEL_ROW;
		if (!leaving)
			sum += (uint64_t)__builtin_popcount(m->pages[i]) * MODEL_PAGE;
	}
	return (sum);
}

/* File i's values go: each page onto the dropped list, still counted. */
static void
model_empty(model_t *m, uint32_t i)
{
	for (uint32_t p = 0; p < 8; p++) {
		if ((m->pages[i] & 1u << p) == 0)
			continue;
		list_out(m->page_use, &m->npage_use, mark(i, p));
		m->dropped++;
	}
	m->pages[i] = 0;
	m->filled[i] = false;
}

/* File i's live row ends through closing: counted until the owner answers its close. */
static void
model_close(model_t *m, uint32_t i)
{
	model_empty(m, i);
	list_out(m->use, &m->nuse, (uint8_t)i);
	m->row[i] = M_CLOSING;
}

/* The least recently used live row with no hold, or -1. */
static int
model_idle(const model_t *m)
{
	for (uint32_t k = 0; k < m->nuse; k++)
		if (m->holds[m->use[k]] == 0)
			return (m->use[k]);
	return (-1);
}

/*
 * Room for a fill of cost, planned whole first: when dropping every page and
 * closing every idle row would not leave room for it, nothing goes; else
 * pages go, least recently used first, then idle rows, until what is neither
 * dropped nor closing leaves room for it.
 */
static void
model_room(model_t *m, uint64_t cost)
{
	uint64_t could = (uint64_t)m->npage_use * MODEL_PAGE;
	int idle;

	for (uint32_t k = 0; k < m->nuse; k++)
		if (m->holds[m->use[k]] == 0)
			could += MODEL_ROW;
	if (model_charge(m, false) - model_charge(m, true) - could + cost > mshare)
		return;
	while (model_charge(m, false) - model_charge(m, true) + cost > mshare) {
		if (m->npage_use > 0) {
			uint8_t p = m->page_use[0];

			list_out(m->page_use, &m->npage_use, p);
			m->pages[mark_file(p)] &= (uint8_t)~(1u << mark_index(p));
			m->dropped++;
		} else {
			idle = model_idle(m);
			CHECK(idle >= 0, "%s: the model's plan made no room", mseq);
			model_close(m, (uint32_t)idle);
		}
	}
}

/*
 * A fill of file i: one that meets a closing row is not taken; a refill of a
 * live row first lets its old values go, its pages dropped and still counted,
 * and makes it the most recently used; then one the share has room for is
 * taken, and any other makes room (model_room) and is not taken.
 */
static void
model_fill(model_t *m, uint32_t i)
{
	uint64_t cost = (m->row[i] == M_LIVE ? 0 : MODEL_ROW) + model_pages[i] * MODEL_PAGE;

	if (m->row[i] == M_CLOSING)
		return;
	if (m->row[i] == M_LIVE) {
		model_empty(m, i);
		list_last(m->use, &m->nuse, (uint8_t)i);
	}
	if (model_charge(m, false) + cost > mshare) {
		model_room(m, cost);
		return;
	}
	m->row[i] = M_LIVE;
	m->filled[i] = true;
	list_last(m->use, &m->nuse, (uint8_t)i);
	for (uint32_t p = 0; p < model_pages[i]; p++) {
		m->pages[i] |= (uint8_t)(1u << p);
		m->page_use[m->npage_use++] = mark(i, p);
	}
}

/* A report of file i: a live row loses its values, and ends unless a hold keeps it, emptied, as most recently used. */
static void
model_report(model_t *m, uint32_t i)
{
	if (m->row[i] != M_LIVE)
		return;
	if (m->holds[i] == 0) {
		model_close(m, i);
		return;
	}
	model_empty(m, i);
	list_last(m->use, &m->nuse, (uint8_t)i);
}

static model_t mstate;
static edge_lane_t mdom;
static uint32_t mowner;
static uint64_t mgrant[2], mopen[2];

/* The core's row of file i's path, not free, or NULL. */
static const node_row_t *
model_row_of(uint32_t i)
{
	for (uint32_t n = 0; n < core->node_fresh; n++) {
		const node_row_t *nr = &core->node[n];

		if (nr->owner == mowner && nr->path == model_path[i] && nr->row.state != ROW_FREE &&
		    nr->row.state != ROW_RETIRED)
			return (nr);
	}
	return (NULL);
}

/*
 * The core's state of the owner is the model's: rows, values, holds, both
 * orders by use, the dropped list, the charge.
 */
static void
model_check(void)
{
	const owner_t *o = owner_of(mowner);
	const page_record_t *p;
	uint32_t k = 0;

	for (uint32_t i = 0; i < MODEL_FILES; i++) {
		const node_row_t *nr = model_row_of(i);
		mrow_t r = nr == NULL ? M_NONE : nr->row.state == ROW_LIVE ? M_LIVE : M_CLOSING;
		uint8_t bits = 0;

		CHECK(r == mstate.row[i], "%s: file %u's row is %u, the model's %u", mseq, i, r, mstate.row[i]);
		if (nr == NULL)
			continue;
		for (const erx_avl_t *at = erx_avl_first(nr->pages); at != NULL; at = erx_avl_next(at))
			bits |= (uint8_t)(1u << ERX_CONTAINER(at, const page_record_t, link)->index);
		CHECK(nr->filled == mstate.filled[i] && bits == mstate.pages[i] && nr->cores == mstate.holds[i],
		    "%s: file %u holds filled %d pages %#x holds %u, the model filled %d pages %#x holds %u", mseq, i,
		    nr->filled, bits, nr->cores, mstate.filled[i], mstate.pages[i], mstate.holds[i]);
	}
	for (uint32_t n = o->use_head; n != ROW_NONE; n = core->node[n].use_next, k++)
		CHECK(k < mstate.nuse && core->node[n].path == model_path[mstate.use[k]], "%s: row %u by use is not the model's",
		    mseq, k);
	CHECK(k == mstate.nuse, "%s: %u rows by use, the model %u", mseq, k, mstate.nuse);
	k = 0;
	for (p = o->pages_head; p != NULL; p = p->next, k++)
		CHECK(k < mstate.npage_use && core->node[p->node].path == model_path[mark_file(mstate.page_use[k])] &&
		    p->index == mark_index(mstate.page_use[k]), "%s: page %u by use is not the model's", mseq, k);
	CHECK(k == mstate.npage_use, "%s: %u pages by use, the model %u", mseq, k, mstate.npage_use);
	k = 0;
	for (p = o->drop_head; p != NULL; p = p->next)
		k++;
	CHECK(k == mstate.dropped, "%s: %u pages dropped, the model %u", mseq, k, mstate.dropped);
	CHECK(o->charged == model_charge(&mstate, false) && owner_charge_holds(core, o),
	    "%s: the charge is %llu, the model's %llu", mseq, (unsigned long long)o->charged,
	    (unsigned long long)model_charge(&mstate, false));
}

/* The owner's reply to a record it holds, filling file i as it read it, and with a report of i when report. */
static void
model_offer(uint32_t i, bool report)
{
	erx_file_fill_t f[1];
	erx_file_offer_t of = { .nfills = 1, .fills = f };
	erx_file_carry_t c;
	erx_file_reply_t out;
	uint32_t e;

	/* A name below a file is the owner's to walk; the take after the step hands on everything queued. */
	CHECK(reaches(&mdom, M(getattr_msg(GRANT(mgrant[0], "x"))), &c, &e, &out), "%s: a walk below a file", mseq);
	mstate.dropped = 0;
	fill_opens = mstate.row[i] != M_LIVE;
	f[0] = file_fill(model_path[i], (uint64_t)model_pages[i] * ERX_FILE_FILL_PAGE, 0, model_pages[i]);
	fill_opens = true;
	if (report) {
		of.report = (erx_file_report_t){ .npaths = 1, .paths = &model_path[i] };
		watched = model_path[i];
	}
	CHECK(offer_given(&c, &of).ok, "%s: the owner's reply was not answered", mseq);
	watched = UINT64_MAX;
	place_answered(&f[0].open);
	for (uint32_t p = 0; p < f[0].npages; p++)
		place_answered(&f[0].pages[p].word);
	(void)client_status(&mdom, e, &out);
	fills_free(&of);
	model_fill(&mstate, i);
	if (report)
		model_report(&mstate, i);
}

/* A hold of file i: its core open closed when it holds one, or made when the row is resident. */
static void
model_hold(uint32_t i)
{
	erx_file_reply_t out;

	if (mopen[i] != 0) {
		CHECK(at_core(&mdom, M(on_open(ERX_FILE_OP_CLOSE, mopen[i])), &out) == 0, "%s: a core open's close", mseq);
		mopen[i] = 0;
		mstate.holds[i]--;
		if (mstate.row[i] == M_LIVE && !mstate.filled[i])
			model_close(&mstate, i);
	} else if (mstate.row[i] == M_LIVE && mstate.filled[i]) {
		CHECK(at_core(&mdom, M(open_msg(GRANT(mgrant[i], NULL), ERX_FILE_ACCESS_READ, 0)), &out) == 0,
		    "%s: a core open of a resident file", mseq);
		mopen[i] = open_of(&out);
		mstate.holds[i]++;
		list_last(mstate.use, &mstate.nuse, (uint8_t)i);
	} else {
		return;
	}
	mstate.dropped = 0;
}

/*
 * A read of file i's first bytes through its core open: at the core when its
 * first page is resident, else the owner's.
 */
static void
model_read(uint32_t i)
{
	erx_file_reply_t out;

	if (mopen[i] == 0)
		return;
	if (mstate.filled[i] && (mstate.pages[i] & 1) != 0) {
		CHECK(at_core(&mdom, M(read_msg(mopen[i], 0, 16)), &out) == 0 && out.tail.span[0].len == 16,
		    "%s: a resident read", mseq);
		list_last(mstate.use, &mstate.nuse, (uint8_t)i);
		list_last(mstate.page_use, &mstate.npage_use, mark(i, 0));
	} else {
		(void)at_owner(&mdom, M(read_msg(mopen[i], 0, 16)));
	}
	mstate.dropped = 0;
}

/* release/1: the least recently used idle row goes in this step, its open back clunk, its pages dropped. */
static void
model_release(void)
{
	served_t done;
	bool ok = release_row(mowner, &done);
	int i = model_idle(&mstate);

	CHECK(ok == (i >= 0), "%s: release/1 answered %d, the model %d", mseq, ok, i);
	if (!ok)
		return;
	CHECK(done.back.kind == ERX_FILE_BACK_CLUNK, "%s: a released row's open did not come back clunk", mseq);
	back(done.back.word);
	model_empty(&mstate, (uint32_t)i);
	list_out(mstate.use, &mstate.nuse, (uint8_t)i);
	mstate.row[i] = M_NONE;
}

static void
model_step(enum model_op op)
{
	switch (op) {
	case OP_FILL_A: case OP_FILL_B: case OP_FILL_C:
		model_offer(op - OP_FILL_A, false);
		break;
	case OP_REPORT_A: case OP_REPORT_B:
		model_offer(op - OP_REPORT_A, true);
		break;
	case OP_HOLD_A: case OP_HOLD_B:
		model_hold(op - OP_HOLD_A);
		break;
	case OP_READ_A: case OP_READ_B:
		model_read(op - OP_READ_A);
		break;
	case OP_DROP:
		/* The port takes every dropped word, and the owner answers every close. */
		(void)drain();
		mstate.dropped = 0;
		for (uint32_t i = 0; i < MODEL_FILES; i++)
			if (mstate.row[i] == M_CLOSING)
				mstate.row[i] = M_NONE;
		break;
	default:
		model_release();
		break;
	}
	model_check();
}

static const erx_file_shape_t msh = { .lanes = 1, .owners = 1, .grants = 2, .nodes = 4,
    .label_end = UINT64_C(1) << 40 };
static void *mmem;

/* A new core and owner of share mshare, its grants at A and B, for the sequence in mseq. */
static void
model_begin(void)
{
	words_start();
	memset(mmem, 0, erx_file_core_size(&msh));
	CHECK((core = erx_file_core_init(mmem, &msh)) != NULL, "the core refused its shape");
	lane_up(&mdom, 1);
	mowner = owner_shaped(SHAPE(mshare, MODEL_PRICE));
	mgrant[0] = grant_new(mowner, 1, ERX_FILE_RW, model_path[0], give());
	mgrant[1] = grant_new(mowner, 1, ERX_FILE_RW, model_path[1], give());
	edge_reserve_give(core, 2);
	memset(&mstate, 0, sizeof(mstate));
	mopen[0] = mopen[1] = 0;
}

/* The owner answers the closes it took, and its end hands every other word back once. */
static void
model_end(void)
{
	uint64_t ring[1];
	uint32_t nring;

	(void)drain();
	CHECK(owner_end(mowner, ring, &nring, &port), "%s: the owner's end refused", mseq);
	(void)drain();
	all_back();
	edge_spare_back(erx_file_reserve_end(&core->reserve));
}

/*
 * A lone refill of A in a share A fills: its old pages go and still count,
 * so the refill is not taken and the charge stays the share; the row's next
 * fill, after the port has taken their words, fits.
 */
static void
model_lone(void)
{
	const node_row_t *nr;

	mshare = MODEL_ROW + 2 * MODEL_PAGE;
	memcpy(mseq, "aaa", 4);
	model_begin();
	model_step(OP_FILL_A);
	CHECK(owner_of(mowner)->charged == mshare, "A's fill does not fill the share");
	model_step(OP_FILL_A);
	nr = model_row_of(0);
	CHECK(nr != NULL && !nr->filled && owner_of(mowner)->charged == mshare && owner_of(mowner)->leaving == 2 * MODEL_PAGE,
	    "A's refill under a share A fills was taken, or its old pages left the charge before their words");
	model_step(OP_FILL_A);
	CHECK(model_row_of(0)->filled && owner_of(mowner)->charged == mshare && owner_of(mowner)->leaving == 0,
	    "A's refill after its old words were taken did not fit");
	model_end();
	mshare = MODEL_SHARE;
}

void
model(void)
{
	uint64_t total = 1;

	CHECK(posix_memalign(&mmem, 64, erx_file_core_size(&msh)) == 0, "no memory");
	model_lone();
	for (uint32_t k = 0; k < MODEL_LENGTH; k++)
		total *= MODEL_OPS;
	for (uint64_t s = 0; s < total; s++) {
		for (uint32_t k = 0, x = (uint32_t)s; k < MODEL_LENGTH; k++, x /= MODEL_OPS)
			mseq[k] = (char)('a' + x % MODEL_OPS);
		model_begin();
		for (uint32_t k = 0; k < MODEL_LENGTH; k++)
			model_step((enum model_op)(mseq[k] - 'a'));
		model_end();
	}
	printf("ok model\n");
}

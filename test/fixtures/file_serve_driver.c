/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * Host driver for the serving core's rows (liberx/erx_file_serve.c),
 * run by test/host/erx_file_serve_test.rb, one mode per case of
 * docs/design-file-requests.md's tests: client domains send records on real
 * record lanes, and stand-in owners take what the core carries, answer it,
 * and keep a ledger of the words they gave and got back.
 */

#include <errno.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include <erx/file_core.h>
#include <erx/file_lane.h>

#include "erx_file_core_impl.h"
#include "file_serve_charge.h"
#include "file_serve_msgs.h"

#define	POS		ERX_FILE_LANE_POSITIONS
#define	SLOT		ERX_PROG_DATA_SLOT_BYTES
#define	OPENS		ERX_FILE_GRANT_OPENS
#define	WORDS		120000u
/* An owner share no test here reaches. */
#define	SHARE		(UINT64_C(1) << 40)
/* An owner's shape of share s and price p, its tree filling names. */
#define	SHAPE(s, p)	(&(erx_file_owner_shape_t){ .share = (s), .price = (p), .names = true })
#define	ROOT_TOP	100u
#define	ROOT_SUB	200u

/* The table an image starts with: no entry, which reaches nothing. */
static erx_file_ns_t no_ns;
#define	START	(&(const erx_file_start_t){ .ns = &no_ns })

#define	CHECK(cond, ...) do {						\
	if (!(cond)) {							\
		fprintf(stderr, "FAIL %s:%d: ", __FILE__, __LINE__);	\
		fprintf(stderr, __VA_ARGS__);				\
		fputc('\n', stderr);					\
		exit(1);						\
	}								\
} while (0)

/* A client domain: its two lanes, both ends, and what each entry holds in flight. */
typedef struct dom {
	uint64_t		domain;
	uint64_t		label;
	erx_file_cell_t		*ccells, *scells;
	uint8_t			*cslots, *sslots;
	erx_file_area_t		cl, sl;
	_Alignas(16) uint8_t	cmem[4096], smem[4096];
	erx_file_lane_client_t	*client;
	erx_file_lane_server_t	*server;
	erx_file_record_t	rec[POS], srec[POS];
	uint8_t			*rcopy, *scopy;
} dom_t;

static erx_file_core_t *core;
/* The last step's answer to trigger the core's port. */
static bool port;
/* The ledger of words: 0 never given, 1 held by a row, 2 clunked by the owner, 3 freed by the edge unseen. */
static uint8_t ledger[WORDS];
static uint64_t words_next = 1;

/* What the driver's tests read of a step's effects, and back, the answer in the place of the word handed in. */
typedef struct served {
	uint64_t	ring;
	erx_file_back_t	back;
	bool		port;
} served_t;

static bool
serve_reply(erx_file_core_t *c, uint32_t owner, erx_file_tag_t tag, uint16_t op, const void *head, size_t head_len,
    const void *slot, size_t slot_len, const uint64_t *word, erx_file_reply_t *out, uint8_t *copy, served_t *done)
{
	erx_file_given_t given = { .word = word != NULL ? *word : 0 };
	erx_file_offer_t none = { 0 };
	erx_file_effects_t fx = erx_file_serve_reply(c, owner, tag, op, head, head_len, slot, slot_len,
	    word != NULL ? &given : NULL, &none, out, copy);

	*done = (served_t){ .ring = fx.ring, .back = given.back, .port = fx.port };
	return (fx.ok);
}

static int
revoke(erx_file_core_t *c, uint32_t owner, uint64_t number, bool *p)
{
	erx_file_effects_t fx = erx_file_revoke(c, owner, number);

	*p = fx.port;
	return (fx.ok ? 0 : EACCES);
}

static bool
lane_down(erx_file_core_t *c, uint64_t label, bool *p)
{
	erx_file_effects_t fx = erx_file_lane_down(c, label);

	*p = fx.port;
	return (fx.ok);
}

static bool
owner_end(erx_file_core_t *c, uint32_t owner, uint64_t *ring, uint32_t *nring, bool *p)
{
	erx_file_effects_t fx = erx_file_owner_end(c, owner, ring, nring);

	*p = fx.port;
	return (fx.ok);
}

static bool
release_row(erx_file_core_t *c, uint32_t owner, served_t *done)
{
	erx_file_back_t back;
	erx_file_effects_t fx = erx_file_release(c, owner, &back);

	*done = (served_t){ .ring = fx.ring, .back = back, .port = fx.port };
	return (fx.ok);
}

/*
 * The input task's takes not yet handed to the stand-in owner, in the queue's
 * order: what a lane step's take found queued around its record.  A record
 * among them points into its own message.
 */
#define	BACKLOG	64
static erx_file_message_t backlog[BACKLOG];
static uint32_t backlog_head, backlog_tail;

/*
 * The lanes' ends the stand-in runtime has taken: a caller's end goes to the
 * runtime, which lets the lane go, and never to an owner.
 */
static uint32_t caller_ends;

/* The input task's next take for an owner, the backlog's first, its carry into out. */
static bool
take_next(erx_file_core_t *c, erx_file_carry_t *out)
{
	static erx_file_message_t m;

	for (;;) {
		if (backlog_head < backlog_tail) {
			*out = backlog[backlog_head++ % BACKLOG].carry;
		} else {
			if (!erx_file_next(c, &m))
				return (false);
			*out = m.carry;
		}
		if (out->end != ERX_FILE_END_CALLER)
			return (true);
		caller_ends++;
	}
}

/* A node row's name as it stands, for the tests that name a live row by its index. */
#define	NAME(n)	((node_name_t){ .index = (n), .generation = core->node[(n)].row.generation })

/* A row as a fill makes one: holding values, so it lasts until a report or the share ends it. */
static uint32_t
node_make(erx_file_core_t *c, uint32_t owner, uint64_t path, uint64_t word)
{
	uint32_t n = erx_file_node_make(c, owner, path, word).index;

	if (n != ROW_NONE)
		c->node[n].filled = true;
	return (n);
}

/*
 * A lane step at position, and the input task's takes until the queue is
 * empty: the step's record, or cancel, the first record or cancel taken,
 * into carry, whose record lives until the next lane step; everything else
 * taken waits in the backlog in its order.
 */
enum lane_then { LANE_NOTHING, LANE_CARRY, LANE_CANCEL };

static enum lane_then
lane_stepped(uint64_t label, uint32_t position, erx_file_carry_t *carry)
{
	static erx_file_message_t own, m;
	erx_file_effects_t fx = erx_file_lane_step(core, label, position);
	bool found = false;

	memset(carry, 0, sizeof(*carry));
	while (erx_file_next(core, &m)) {
		/* A dropped page's word, handed back free, is no record of the step's. */
		if (fx.ok && !found && m.carry.end == ERX_FILE_END_NONE && m.carry.back.kind != ERX_FILE_BACK_FREE) {
			own = m;
			own.carry.record = m.carry.record == NULL ? NULL : &own.record;
			own.record.tail.copy = own.copy;
			found = true;
			continue;
		}
		CHECK(backlog_tail - backlog_head < BACKLOG, "more queued than the backlog holds");
		backlog[backlog_tail++ % BACKLOG] = m;
	}
	if (!fx.ok)
		return (LANE_NOTHING);
	CHECK(found, "the step queued nothing of its own");
	*carry = own.carry;
	return (carry->op == ERX_FILE_OP_CANCEL ? LANE_CANCEL : LANE_CARRY);
}

static uint64_t
give(void)
{
	CHECK(words_next < WORDS, "out of words");
	ledger[words_next] = 1;
	return (words_next++);
}

static void
back(uint64_t w)
{
	CHECK(w > 0 && w < WORDS && ledger[w] == 1, "word %llu came back while %u", (unsigned long long)w,
	    w < WORDS ? ledger[w] : 9);
	ledger[w] = 2;
}

/* The edge frees a word handed back free: the owner never clunks it. */
static void
freed(uint64_t w)
{
	CHECK(w > 0 && w < WORDS && ledger[w] == 1, "word %llu freed while %u", (unsigned long long)w,
	    w < WORDS ? ledger[w] : 9);
	ledger[w] = 3;
}

static void
core_shaped(const erx_file_shape_t *sh)
{
	void *mem;

	CHECK(posix_memalign(&mem, 64, erx_file_core_size(sh)) == 0, "no memory");
	memset(mem, 0, erx_file_core_size(sh));
	core = erx_file_core_init(mem, sh);
	CHECK(core != NULL, "the core refused its shape");
}

static void
core_new(void)
{
	core_shaped(&(erx_file_shape_t){ .lanes = 4, .owners = 4, .grants = 16, .nodes = 2048,
	    .label_end = UINT64_C(1) << 40 });
}

static void	dom_lanes(dom_t *);

static void
dom_up(dom_t *d, uint64_t domain)
{
	memset(d, 0, sizeof(*d));
	d->domain = domain;
	d->ccells = aligned_alloc(4096, POS * sizeof(erx_file_cell_t));
	d->scells = aligned_alloc(4096, POS * sizeof(erx_file_cell_t));
	d->cslots = aligned_alloc(4096, (size_t)POS * SLOT);
	d->sslots = aligned_alloc(4096, (size_t)POS * SLOT);
	d->rcopy = malloc((size_t)POS * ERX_FILE_COPY_MAX);
	d->scopy = malloc((size_t)POS * ERX_FILE_COPY_MAX);
	CHECK(d->ccells && d->scells && d->cslots && d->sslots && d->rcopy && d->scopy, "no memory");
	dom_lanes(d);
}

/* Domain d's lanes made again on its own buffers, both ends, and taken up by the core as a live lane. */
static void
dom_lanes(dom_t *d)
{
	memset(d->ccells, 0, POS * sizeof(erx_file_cell_t));
	memset(d->scells, 0, POS * sizeof(erx_file_cell_t));
	d->cl = (erx_file_area_t){ .cells = d->ccells, .slots = d->cslots, .nslots = POS };
	d->sl = (erx_file_area_t){ .cells = d->scells, .slots = d->sslots, .nslots = POS };
	d->client = erx_file_lane_client_init(d->cmem, &d->cl, &d->sl);
	d->server = erx_file_lane_server_init(d->smem, &d->sl, &d->cl);
	CHECK(d->client != NULL && d->server != NULL, "the lane ends refused their lanes");
	CHECK(erx_file_lane_up(core, d->server, d->domain, &d->label), "no lane index");
}

/*
 * Sends m from d on a free entry and steps it at the core.  0 with *carry
 * filled when the core hands it on; CLOSED_AT_CORE for a close the core
 * answered ok itself; otherwise the errno the core answered, read back by
 * the client.  *entry is the entry it took.
 */
#define	CLOSED_AT_CORE	(-1)
static int32_t	client_status(dom_t *, uint32_t, erx_file_reply_t *);

static int32_t
send(dom_t *d, const msg_t *m, erx_file_carry_t *carry, uint32_t *entry)
{
	static _Alignas(8) uint8_t slot[SLOT];
	uint16_t op;
	uint32_t e = 0;
	erx_file_reply_t out;

	memcpy(&op, m->head, 2);
	while (e < POS && !erx_file_lane_free(d->client, e))
		e++;
	CHECK(e < POS, "no free entry");
	memset(slot, 0, m->len + 1);
	memcpy(slot, m->tail, m->len);
	CHECK(erx_file_record_decode(ERX_FILE_OWNER, m->head, erx_file_ops[op].size, slot, m->len,
	    d->rcopy + (size_t)e * ERX_FILE_COPY_MAX, &d->rec[e]), "the driver's record %u does not decode", op);
	CHECK(erx_file_lane_send(d->client, e, &d->rec[e], slot), "the lane refused the send");
	*entry = e;
	switch (lane_stepped(d->label, e, carry)) {
	case LANE_CARRY:
		CHECK(carry->record != NULL && carry->record->op->number == op, "the carry is not the record taken");
		return (0);
	case LANE_NOTHING:
		break;
	default:
		CHECK(false, "a record answered with a cancel");
	}
	(void)client_status(d, e, &out);
	if (out.status == 0) {
		CHECK(op == ERX_FILE_OP_CLOSE, "the core answered a record ok of its own");
		return (CLOSED_AT_CORE);
	}
	return (out.status);
}

/* The client reads its reply on entry e: its status. */
static int32_t
client_status(dom_t *d, uint32_t e, erx_file_reply_t *out)
{
	static uint8_t copy[ERX_FILE_COPY_MAX];
	const void *slot;

	CHECK(erx_file_lane_reply(d->client, e, &d->rec[e], &slot, copy, out) == ERX_FILE_LANE_REPLIED,
	    "no reply on entry %u", e);
	return (out->status);
}

/*
 * What the stand-in edge and owner do with a carry's handed-back word: a
 * clunk word is the word of the open or grant the close ends, and the owner
 * clunks it; a free word reaches no owner.
 */
static void
owner_takes(const erx_file_carry_t *c)
{
	switch (c->back.kind) {
	case ERX_FILE_BACK_CLUNK:
		CHECK(c->op == ERX_FILE_OP_CLOSE && c->back.word == c->word[c->end == ERX_FILE_END_GRANT ||
		    c->end == ERX_FILE_END_NODE ? 0 : 1],
		    "a clunk word that is not its close's row's");
		back(c->back.word);
		break;
	case ERX_FILE_BACK_FREE:
		CHECK(c->nwords == 0, "a free word shown to the owner");
		freed(c->back.word);
		break;
	default:
		CHECK(c->op != ERX_FILE_OP_CLOSE, "a close that hands no word back");
	}
}

/* The stand-in owner answers carry c with a status alone. */
static bool
answer_status(const erx_file_carry_t *c, int32_t status, served_t *done)
{
	static _Alignas(8) uint8_t h[8], slot[8];
	static uint8_t copy[ERX_FILE_COPY_MAX];
	erx_file_reply_t out;

	memset(h, 0, sizeof(h));
	memcpy(h, &status, 4);
	return (serve_reply(core, c->owner, c->tag, c->op, h, sizeof(h), slot, 0, NULL, &out, copy, done));
}

/* The stand-in owner answers an open or a held mkdir ok with a new word, its qids those of places names, or start's. */
static bool
answer_made(const erx_file_carry_t *c, uint32_t names, bool dir, uint64_t word, served_t *done)
{
	static _Alignas(8) uint8_t h[64], slot[256];
	static uint8_t copy[ERX_FILE_COPY_MAX];
	uint32_t n = names == 0 ? 1 : names, bytes = 13 * n;
	erx_file_reply_t out;

	memset(h, 0, sizeof(h));
	memset(slot, 0, sizeof(slot));
	for (uint32_t i = 0; i < n; i++) {
		uint64_t path = 1000 + i;

		slot[13 * i] = dir || i + 1 < n ? ERX_P9_QTDIR : 0;
		memcpy(slot + 13 * i + 5, &path, 8);
	}
	if (c->op == ERX_FILE_OP_MKDIR) {
		erx_file_mkdir_reply_t r = { .qid = { .e0 = ERX_P9_QTDIR, .e2 = 77 } };

		memcpy(h, &r, sizeof(r));
		return (serve_reply(core, c->owner, c->tag, c->op, h, sizeof(r), slot, 0, &word, &out, copy, done));
	}
	memcpy(h + offsetof(erx_file_open_reply_t, qids), &bytes, 4);
	return (serve_reply(core, c->owner, c->tag, c->op, h, sizeof(erx_file_open_reply_t), slot, bytes, &word,
	    &out, copy, done));
}

/* Opens through place p from d at its owner, answered at once: the open's number, or 0 with *status. */
static uint64_t
open_now(dom_t *d, place_t p, uint8_t access, int32_t *status)
{
	erx_file_carry_t c;
	erx_file_reply_t out;
	served_t done;
	msg_t m = open_msg(p, access, 0);
	uint32_t e, names = p.names[0] == NULL ? 0 : p.names[1] == NULL ? 1 : 2;
	uint64_t open;

	*status = send(d, &m, &c, &e);
	if (*status != 0)
		return (0);
	CHECK(answer_made(&c, names, false, give(), &done), "the open's answer was dropped");
	*status = client_status(d, e, &out);
	if (*status != 0)
		return (0);
	memcpy(&open, (const uint8_t *)out.head + offsetof(erx_file_open_reply_t, open), 8);
	return (open);
}

/* Hands on everything queued: the owner takes each end record's word and answers it; the edge frees each free word. */
static uint32_t
drain(void)
{
	erx_file_carry_t c;
	served_t done;
	uint32_t n = 0;

	while (take_next(core, &c)) {
		owner_takes(&c);
		if (c.back.kind == ERX_FILE_BACK_CLUNK)
			CHECK(answer_status(&c, 0, &done), "an end record's answer was dropped");
		n++;
	}
	return (n);
}

/* Closes open from d, answered at once. */
static int32_t
close_now(dom_t *d, uint64_t open)
{
	erx_file_carry_t c;
	erx_file_reply_t out;
	served_t done;
	msg_t m = on_open(ERX_FILE_OP_CLOSE, open);
	uint32_t e;
	int32_t s = send(d, &m, &c, &e);

	if (s == CLOSED_AT_CORE)
		return (0);
	if (s != 0)
		return (s);
	owner_takes(&c);
	CHECK(answer_status(&c, 0, &done), "a close's answer was dropped");
	return (client_status(d, e, &out));
}

/* A record sent and answered with status by the owner; its status at the client, or the core's errno. */
static int32_t
call(dom_t *d, const msg_t *m, int32_t status, uint64_t *grant_word)
{
	erx_file_carry_t c;
	erx_file_reply_t out;
	served_t done;
	uint32_t e;
	int32_t s = send(d, m, &c, &e);

	if (s != 0)
		return (s);
	if (grant_word != NULL)
		*grant_word = c.word[0];
	CHECK(answer_status(&c, status, &done), "an answer was dropped");
	return (client_status(d, e, &out));
}

static uint32_t
owner_new(void)
{
	uint32_t o;

	CHECK(erx_file_owner_start(core, SHAPE(SHARE, 0), &o), "no owner row");
	return (o);
}

static uint64_t
grant_new(uint32_t owner, uint64_t domain, erx_file_rights_t rights, uint64_t root, uint64_t word)
{
	uint64_t n;

	CHECK(erx_file_grant(core, owner, domain, rights, root, word, &n) == 0, "no grant");
	return (n);
}

/* The core holds no grant and no open row. */
static void
holds_nothing(void)
{
	for (uint32_t g = 0; g < core->grants; g++)
		CHECK(core->grant[g].row.state == ROW_FREE && core->grant[g].used == 0, "grant row %u is still held", g);
	for (uint32_t n = 0; n < core->node_fresh; n++)
		CHECK(core->node[n].row.state == ROW_FREE || core->node[n].row.state == ROW_RETIRED, "node row %u is still held", n);
	CHECK(core->queue_head == ROW_NONE, "an end record is still queued");
}

/* Every word given came back once, or was let go at its owner's end. */
static void
all_back(void)
{
	for (uint64_t w = 1; w < words_next; w++)
		CHECK(ledger[w] >= 2, "word %llu never came back", (unsigned long long)w);
}

/* The grant row number names. */
static uint32_t
grant_row(uint64_t number)
{
	for (uint32_t g = 0; g < core->grants; g++)
		if (core->grant[g].row.state != ROW_FREE && core->grant[g].number == number)
			return (g);
	CHECK(false, "no grant row has number %llu", (unsigned long long)number);
	return (ROW_NONE);
}

/* Sends m from d and answers its open ok with a new word, its qid a directory when dir: the open's number. */
static uint64_t
open_answered(dom_t *d, const msg_t *m, uint32_t names, bool dir)
{
	erx_file_carry_t c;
	erx_file_reply_t out;
	served_t done;
	uint64_t open;
	uint32_t e;

	CHECK(send(d, m, &c, &e) == 0, "an open did not reach the owner");
	CHECK(answer_made(&c, names, dir, give(), &done), "the open's answer was dropped");
	CHECK(client_status(d, e, &out) == 0, "the open failed");
	memcpy(&open, (const uint8_t *)out.head + (c.op == ERX_FILE_OP_MKDIR ? offsetof(erx_file_mkdir_reply_t, open) :
	    offsetof(erx_file_open_reply_t, open)), 8);
	return (open);
}

/*
 * Grants are their domain's: three domains at one owner, A with two grants
 * on the tree, its top read-write and a subdirectory read-only.
 */
static void
grants(void)
{
	static dom_t a, b, c3;
	uint32_t o = owner_new();
	uint64_t wtop = give(), wsub = give(), seen, top, sub, grant_b, keep, gone, sub2;
	int32_t s;
	msg_t m;

	dom_up(&a, 1);
	dom_up(&b, 2);
	dom_up(&c3, 3);
	top = grant_new(o, 1, ERX_FILE_RW, ROOT_TOP, wtop);
	sub = grant_new(o, 1, ERX_FILE_RO, ROOT_SUB, wsub);
	grant_b = grant_new(o, 2, ERX_FILE_RW, ROOT_TOP, give());
	CHECK(top != sub && sub != grant_b, "two grants share a number");
	m = getattr_msg(GRANT(sub, "f"));
	CHECK(call(&a, &m, ENOENT, &seen) == ENOENT && seen == wsub, "a record through the narrower grant reaches "
	    "the owner with another grant's word");
	m = mkdir_msg(GRANT(sub, NULL), "d", false);
	CHECK(call(&a, &m, 0, NULL) == EROFS, "a read-only grant changed something");
	m = open_msg(GRANT(sub, "f"), ERX_FILE_ACCESS_WRITE, 0);
	CHECK(send(&a, &m, &(erx_file_carry_t){ 0 }, &(uint32_t){ 0 }) == EROFS, "a read-only grant opened for writing");
	keep = open_now(&a, GRANT(top, "k"), ERX_FILE_ACCESS_READ, &s);
	CHECK(s == 0, "an open through the wider grant: %d", s);
	gone = open_now(&a, GRANT(sub, "g"), ERX_FILE_ACCESS_READ, &s);
	CHECK(s == 0, "an open through the narrower grant: %d", s);
	CHECK(revoke(core, o, sub, &port) == 0, "the narrower grant not taken back");
	CHECK(drain() == 2, "taking a grant back did not end its open and then the grant");
	m = on_open(ERX_FILE_OP_READ, gone);
	CHECK(call(&a, &m, 0, NULL) == EIO, "an open of a taken-back grant still reads");
	m = on_open(ERX_FILE_OP_READ, keep);
	CHECK(call(&a, &m, EIO, NULL) == EIO, "the other grant's open ended with it");
	sub2 = grant_new(o, 1, ERX_FILE_RO, ROOT_SUB, give());
	CHECK(sub2 != sub, "a grant made again has its old number");
	m = getattr_msg(GRANT(sub, "f"));
	CHECK(call(&a, &m, 0, NULL) == EACCES, "a taken-back number still reaches its owner");
	m = getattr_msg(GRANT(sub2, "f"));
	CHECK(call(&a, &m, ENOENT, &seen) == ENOENT, "the new grant does not reach its owner");
	m = getattr_msg(GRANT(top, NULL));
	CHECK(call(&b, &m, 0, NULL) == EACCES, "another domain's number reached the owner from domain 2");
	m = getattr_msg(GRANT(sub2, NULL));
	CHECK(call(&c3, &m, 0, NULL) == EACCES, "another domain's number reached the owner from domain 3");
	m = on_open(ERX_FILE_OP_READ, keep);
	CHECK(call(&b, &m, 0, NULL) == EIO, "another domain's open reached its owner");
	CHECK(close_now(&a, keep) == 0, "the kept open did not close");
	printf("ok grants\n");
}

/*
 * Two owners in one runtime, the first restarting: its words come back free,
 * its grants' numbers answer EACCES, its open's number EIO, and its close ok
 * at the core, before and after.
 */
static void
owners(void)
{
	static dom_t a, b;
	uint32_t o1 = owner_new(), o2 = owner_new(), o3;
	uint64_t w1 = give(), w2 = give(), g1, g2, g3, kept, ring[4];
	erx_file_carry_t c;
	uint32_t e, n;
	int32_t s;
	msg_t m;

	dom_up(&a, 1);
	dom_up(&b, 2);
	g1 = grant_new(o1, 1, ERX_FILE_RW, ROOT_TOP, w1);
	g2 = grant_new(o2, 2, ERX_FILE_RO, ROOT_SUB, w2);
	CHECK(g1 != g2, "two owners drew the same number");
	m = getattr_msg(GRANT(g1, NULL));
	CHECK(send(&a, &m, &c, &e) == 0 && c.owner == o1 && c.word[0] == w1, "the first grant reached another owner");
	CHECK(answer_status(&c, ENOENT, &(served_t){ 0 }), "dropped");
	m = getattr_msg(GRANT(g2, NULL));
	CHECK(send(&b, &m, &c, &e) == 0 && c.owner == o2 && c.word[0] == w2, "the second grant reached another owner");
	CHECK(!serve_reply(core, o1, c.tag, c.op, &(int64_t){ ENOENT }, 8, NULL, 0, NULL, &(erx_file_reply_t){ 0 },
	    (uint8_t[16]){ 0 }, &(served_t){ 0 }), "an owner answered another owner's record");
	CHECK(answer_status(&c, ENOENT, &(served_t){ 0 }), "dropped");
	kept = open_now(&a, GRANT(g1, "k"), ERX_FILE_ACCESS_READ, &s);
	CHECK(s == 0, "an open through the first owner: %d", s);
	CHECK(owner_end(core, o1, ring, &n, &port) && n == 0, "the first owner did not end");
	CHECK(drain() == 2, "the ended owner's grant and open words did not come back free");
	o3 = owner_new();
	CHECK(o3 != o1, "a restarted owner took its old number");
	g3 = grant_new(o3, 1, ERX_FILE_RW, ROOT_TOP, give());
	CHECK(g3 != g1 && g3 != g2, "a new grant took an old number");
	m = getattr_msg(GRANT(g1, NULL));
	CHECK(call(&a, &m, 0, NULL) == EACCES, "an ended owner's number still reaches a row");
	m = on_open(ERX_FILE_OP_READ, kept);
	CHECK(call(&a, &m, 0, NULL) == EIO, "an ended owner's open does not answer EIO");
	m = on_open(ERX_FILE_OP_CLOSE, kept);
	CHECK(send(&a, &m, &c, &e) == CLOSED_AT_CORE, "an ended owner's open does not close at the core");
	m = on_open(ERX_FILE_OP_READ, kept);
	CHECK(call(&a, &m, 0, NULL) == EIO, "a closed open of an ended owner does not answer EIO");
	m = on_open(ERX_FILE_OP_CLOSE, kept);
	CHECK(send(&a, &m, &c, &e) == CLOSED_AT_CORE, "a second close of an ended owner's open");
	m = getattr_msg(GRANT(g2, NULL));
	CHECK(send(&b, &m, &c, &e) == 0 && c.owner == o2 && c.word[0] == w2, "the second owner's grant changed");
	(void)answer_status(&c, 0, &(served_t){ 0 });
	printf("ok owners\n");
}

/* A grant's opens are its own table: 4,096 for each grant, not for the domain. */
static void
bounded(void)
{
	static dom_t a;
	static uint64_t open[OPENS];
	uint32_t o = owner_new();
	uint64_t g1, g2;
	int32_t s;

	dom_up(&a, 1);
	g1 = grant_new(o, 1, ERX_FILE_RW, ROOT_TOP, give());
	g2 = grant_new(o, 1, ERX_FILE_RW, ROOT_TOP, give());
	for (uint32_t i = 0; i < OPENS; i++) {
		open[i] = open_now(&a, GRANT(g1, "f"), ERX_FILE_ACCESS_READ, &s);
		CHECK(s == 0, "open %u through one grant: %d", i, s);
	}
	(void)open_now(&a, GRANT(g1, "f"), ERX_FILE_ACCESS_READ, &s);
	CHECK(s == EMFILE, "the 4,097th open through one grant: %d", s);
	for (uint32_t i = 0; i < OPENS; i++) {
		(void)open_now(&a, GRANT(g2, "f"), ERX_FILE_ACCESS_READ, &s);
		CHECK(s == 0, "open %u through the domain's other grant: %d", i, s);
	}
	CHECK(close_now(&a, open[7]) == 0, "a close");
	(void)open_now(&a, GRANT(g1, "f"), ERX_FILE_ACCESS_READ, &s);
	CHECK(s == 0, "the grant does not open once more after a close: %d", s);
	printf("ok bounded\n");
}

/*
 * An owner word comes back once, with its kind, over every row of "Every row
 * ends once": each clunk word is clunked once, no free word is, and the core
 * then holds no row.
 */
static void
words(void)
{
	static dom_t a, b;
	uint32_t o = owner_new();
	uint64_t g, gb, g2, o1, o2, o3, o5, o6, o7, w, wold, ring[4];
	uint32_t ends;
	erx_file_carry_t c, cr, cl, crn, cl5, taken;
	served_t done;
	erx_file_reply_t out;
	uint32_t e, er, ecl, ern, ecl5, n;
	int32_t s;
	msg_t m;

	dom_up(&a, 1);
	dom_up(&b, 2);
	g = grant_new(o, 1, ERX_FILE_RW, ROOT_TOP, give());
	gb = grant_new(o, 2, ERX_FILE_RW, ROOT_TOP, give());
	/* A successful remove ends its open by an end record of its own. */
	o1 = open_now(&a, GRANT(g, "dir", "x"), ERX_FILE_ACCESS_NONE, &s);
	m = on_open(ERX_FILE_OP_REMOVE, o1);
	CHECK(call(&a, &m, 0, NULL) == 0 && drain() == 1, "a remove's end record");
	/* A rename_open's old word comes back free, its new one stays with the row. */
	o2 = open_now(&a, GRANT(g, "dir", "y"), ERX_FILE_ACCESS_NONE, &s);
	m = rename_open_msg(o2, GRANT(g, "dir"), "z");
	CHECK(send(&a, &m, &c, &e) == 0, "a rename_open did not reach the owner");
	wold = c.word[1];
	w = give();
	CHECK(serve_reply(core, c.owner, c.tag, c.op, &(int64_t){ 0 }, 8, NULL, 0, &w, &out,
	    (uint8_t[16]){ 0 }, &done) && done.back.kind == ERX_FILE_BACK_FREE && done.back.word == wold,
	    "a rename_open's old word did not come back free");
	freed(done.back.word);
	(void)client_status(&a, e, &out);
	/* A rename_open answered after its open's end record left changes no row: its new word comes back free. */
	o5 = open_now(&a, GRANT(g, "dir", "v"), ERX_FILE_ACCESS_NONE, &s);
	m = rename_open_msg(o5, GRANT(g, "dir"), "u");
	CHECK(send(&a, &m, &crn, &ern) == 0, "a rename_open did not reach the owner");
	m = on_open(ERX_FILE_OP_CLOSE, o5);
	CHECK(send(&a, &m, &cl5, &ecl5) == 0, "a close did not reach the owner");
	owner_takes(&cl5);
	CHECK(answer_status(&cl5, 0, &done), "dropped");
	(void)client_status(&a, ecl5, &out);
	w = give();
	CHECK(serve_reply(core, crn.owner, crn.tag, crn.op, &(int64_t){ 0 }, 8, NULL, 0, &w, &out,
	    (uint8_t[16]){ 0 }, &done) && done.back.kind == ERX_FILE_BACK_FREE && done.back.word == w,
	    "a rename_open answered after its open's end did not hand its new word back free");
	freed(done.back.word);
	(void)client_status(&a, ern, &out);
	/* A client's close in flight when its grant is taken back: the close alone ends it. */
	o3 = open_now(&a, GRANT(g, "f"), ERX_FILE_ACCESS_READ, &s);
	m = on_open(ERX_FILE_OP_CLOSE, o3);
	CHECK(send(&a, &m, &cl, &ecl) == 0, "a close did not reach the owner");
	owner_takes(&cl);
	/* A remove in flight when its grant is taken back. */
	m = on_open(ERX_FILE_OP_REMOVE, o2);
	CHECK(send(&a, &m, &cr, &er) == 0, "a remove did not reach the owner");
	/* An open already ending, its end record queued, when its grant is taken back. */
	o6 = open_now(&a, GRANT(g, "dir", "w"), ERX_FILE_ACCESS_NONE, &s);
	m = on_open(ERX_FILE_OP_REMOVE, o6);
	CHECK(call(&a, &m, 0, NULL) == 0, "a remove");
	/* An open in flight when its grant is taken back. */
	m = open_msg(GRANT(g, "f"), ERX_FILE_ACCESS_READ, 0);
	CHECK(send(&a, &m, &c, &e) == 0, "an open did not reach the owner");
	CHECK(revoke(core, o, g, &port) == 0, "the grant was not taken back");
	/* The owner answers what it was handed first: the remove, before the end records. */
	CHECK(answer_status(&cr, 0, &done) && drain() == 2, "an ending open or a remove that crossed its grant's end "
	    "sent another end record");
	(void)client_status(&a, er, &out);
	CHECK(answer_made(&c, 1, false, w = give(), &done) && done.back.kind == ERX_FILE_BACK_NONE,
	    "an open answered after its grant's end handed its word back in the reply");
	CHECK(client_status(&a, e, &out) == EIO, "an open answered after its grant's end was not EIO");
	CHECK(drain() == 1 && ledger[w] == 2, "an open answered after its grant's end sent no end record");
	CHECK(answer_status(&cl, 0, &done) && drain() == 1, "the grant's end record did not follow its last open");
	(void)client_status(&a, ecl, &out);
	/* A client's lane ending with a grant, an open and a record in flight. */
	(void)open_now(&b, GRANT(gb, "f"), ERX_FILE_ACCESS_READ, &s);
	m = open_msg(GRANT(gb, "h"), ERX_FILE_ACCESS_READ, 0);
	CHECK(send(&b, &m, &c, &e) == 0, "an open did not reach the owner");
	ends = caller_ends;
	CHECK(lane_down(core, b.label, &port), "the lane did not end");
	/* The open in flight is cancelled behind it, and the lane's end goes to the runtime behind them both. */
	CHECK(drain() == 2 && caller_ends == ends + 1, "the lane's end did not end its domain's open");
	CHECK(answer_made(&c, 1, false, w = give(), &done) && done.back.kind == ERX_FILE_BACK_NONE && done.ring == 0,
	    "an open answered after its domain's end handed its word back in the reply or rang");
	CHECK(drain() == 2 && ledger[w] == 2, "the open and then the grant did not end by end records");
	/* The owner's end, with one end record taken and two queued: each word left comes back free, once. */
	g = grant_new(o, 1, ERX_FILE_RW, ROOT_TOP, give());
	g2 = grant_new(o, 1, ERX_FILE_RW, ROOT_TOP, give());
	(void)open_now(&a, GRANT(g, "p"), ERX_FILE_ACCESS_READ, &s);
	(void)open_now(&a, GRANT(g, "q"), ERX_FILE_ACCESS_READ, &s);
	(void)open_now(&a, GRANT(g, "r"), ERX_FILE_ACCESS_READ, &s);
	o7 = open_now(&a, GRANT(g2, "s"), ERX_FILE_ACCESS_READ, &s);
	CHECK(revoke(core, o, g, &port) == 0, "the grant was not taken back");
	CHECK(take_next(core, &taken) && taken.end == ERX_FILE_END_OPEN, "no end record");
	owner_takes(&taken);
	CHECK(owner_end(core, o, ring, &n, &port) && n == 0, "the owner did not end");
	CHECK(!answer_status(&taken, 0, &done), "an ended owner's end record was answered");
	/* Free: g's word, its two queued opens', g2's and o7's; the taken end record's word came back already. */
	CHECK(drain() == 5, "the owner's end did not hand back each word left");
	m = on_open(ERX_FILE_OP_READ, o7);
	CHECK(call(&a, &m, 0, NULL) == EIO, "an ended owner's open did not answer EIO");
	CHECK(close_now(&a, o7) == 0, "an ended owner's open did not close");
	holds_nothing();
	all_back();
	printf("ok words\n");
}

/* A grant's state outlives its users: its end record waits for its held open's close. */
static void
outlives(void)
{
	static dom_t a;
	uint32_t o = owner_new();
	uint64_t wg = give(), g, open;
	erx_file_carry_t held, ga, c;
	served_t done;
	erx_file_reply_t out;
	uint32_t eh, eg;
	int32_t s;
	msg_t m;

	dom_up(&a, 1);
	g = grant_new(o, 1, ERX_FILE_RW, ROOT_TOP, wg);
	for (int lane_end = 0; lane_end < 2; lane_end++) {
		open = open_now(&a, GRANT(g, "f"), ERX_FILE_ACCESS_READ, &s);
		m = on_open(ERX_FILE_OP_READ, open);
		CHECK(send(&a, &m, &held, &eh) == 0, "a read did not reach the owner");
		m = getattr_msg(GRANT(g, "f"));
		CHECK(send(&a, &m, &ga, &eg) == 0 && ga.word[0] == wg, "a getattr did not reach the owner");
		if (lane_end)
			CHECK(lane_down(core, a.label, &port), "no lane end");
		else
			CHECK(revoke(core, o, g, &port) == 0, "no revoke");
		/* The owner runs what it was handed first: the getattr walks from a root it still holds. */
		CHECK(ledger[wg] == 1, "the root was let go before the getattr ran");
		CHECK(answer_status(&ga, ENOENT, &done) && answer_status(&held, EIO, &done), "dropped");
		CHECK(take_next(core, &c) && c.end == ERX_FILE_END_OPEN, "the open's end record did not come first");
		CHECK(!take_next(core, &(erx_file_carry_t){ 0 }), "the grant's end record came before its open's close");
		CHECK(ledger[wg] == 1, "the root was let go while an open lives");
		owner_takes(&c);
		CHECK(answer_status(&c, 0, &done), "dropped");
		CHECK(take_next(core, &c) && c.end == ERX_FILE_END_GRANT, "no grant end record after its last open");
		owner_takes(&c);
		CHECK(answer_status(&c, 0, &done), "dropped");
		if (!lane_end) {
			(void)client_status(&a, eh, &out);
			(void)client_status(&a, eg, &out);
			g = grant_new(o, 1, ERX_FILE_RW, ROOT_TOP, wg = give());
		}
	}
	printf("ok outlives\n");
}

/* A record names one grant: a later place of another grant answers EXDEV. */
static void
exdev(void)
{
	static dom_t a;
	uint32_t o = owner_new();
	uint64_t w1 = give(), g1, g2, at2, at1, open;
	erx_file_carry_t c;
	uint32_t e;
	int32_t s;
	msg_t m;

	dom_up(&a, 1);
	g1 = grant_new(o, 1, ERX_FILE_RW, ROOT_TOP, w1);
	g2 = grant_new(o, 1, ERX_FILE_RW, ROOT_SUB, give());
	at2 = open_now(&a, GRANT(g2, "d"), ERX_FILE_ACCESS_NONE, &s);
	at1 = open_now(&a, GRANT(g1, "d"), ERX_FILE_ACCESS_NONE, &s);
	open = open_now(&a, GRANT(g1, "d", "f"), ERX_FILE_ACCESS_NONE, &s);
	m = rename_msg(GRANT(g1, NULL), "a", GRANT(g2, NULL), "b");
	CHECK(call(&a, &m, 0, NULL) == EXDEV, "a rename to another grant's root");
	m = rename_msg(GRANT(g1, NULL), "a", AT(at2, NULL), "b");
	CHECK(call(&a, &m, 0, NULL) == EXDEV, "a rename to an open of another grant");
	m = link_msg(GRANT(g1, "a"), GRANT(g2, NULL), "b");
	CHECK(call(&a, &m, 0, NULL) == EXDEV, "a link to another grant's root");
	m = rename_open_msg(open, AT(at2, NULL), "b");
	CHECK(call(&a, &m, 0, NULL) == EXDEV, "a rename_open to an open of another grant");
	m = rename_msg(GRANT(g1, NULL), "a", AT(at1, NULL), "b");
	CHECK(send(&a, &m, &c, &e) == 0 && c.nwords == 2 && c.word[0] == w1, "a rename in one grant");
	(void)answer_status(&c, 0, &(served_t){ 0 });
	m = link_msg(GRANT(g1, "a"), GRANT(g1, NULL), "b");
	CHECK(call(&a, &m, 0, NULL) == 0, "a link in one grant");
	printf("ok exdev\n");
}

/* A later place passes its own check first: a closed open is EIO, a revoked grant EACCES, another grant's EXDEV. */
static void
later(void)
{
	static dom_t a;
	uint32_t o = owner_new();
	uint64_t g1, g2, gone, closed, at2;
	int32_t s;
	msg_t m;

	dom_up(&a, 1);
	g1 = grant_new(o, 1, ERX_FILE_RW, ROOT_TOP, give());
	g2 = grant_new(o, 1, ERX_FILE_RW, ROOT_SUB, give());
	gone = grant_new(o, 1, ERX_FILE_RW, ROOT_TOP, give());
	closed = open_now(&a, GRANT(g1, "d"), ERX_FILE_ACCESS_NONE, &s);
	CHECK(close_now(&a, closed) == 0, "a close");
	at2 = open_now(&a, GRANT(g2, "d"), ERX_FILE_ACCESS_NONE, &s);
	CHECK(revoke(core, o, gone, &port) == 0 && drain() == 1, "a revoke");
	m = rename_msg(GRANT(g1, NULL), "a", AT(closed, NULL), "b");
	CHECK(call(&a, &m, 0, NULL) == EIO, "a rename to a closed open of its own grant is not EIO");
	m = rename_msg(GRANT(g1, NULL), "a", GRANT(gone, NULL), "b");
	CHECK(call(&a, &m, 0, NULL) == EACCES, "a rename to a revoked grant is not EACCES");
	m = rename_msg(GRANT(g1, NULL), "a", AT(at2, NULL), "b");
	CHECK(call(&a, &m, 0, NULL) == EXDEV, "a rename to a live open of another grant is not EXDEV");
	printf("ok later\n");
}

/* An open's walked entry moves with rename_open: the word the stand-in reads names the entry. */
static void
moves(void)
{
	static dom_t a;
	uint32_t o = owner_new();
	uint64_t g, open, before, after;
	erx_file_carry_t c, rm;
	served_t done;
	erx_file_reply_t out;
	uint32_t e, erm;
	int32_t s;
	msg_t m;

	dom_up(&a, 1);
	g = grant_new(o, 1, ERX_FILE_RW, ROOT_TOP, give());
	open = open_now(&a, GRANT(g, "old"), ERX_FILE_ACCESS_NONE, &s);
	before = words_next - 1;
	m = rename_open_msg(open, GRANT(g, NULL), "new");
	CHECK(send(&a, &m, &c, &e) == 0, "no rename_open");
	m = on_open(ERX_FILE_OP_REMOVE, open);
	CHECK(send(&a, &m, &rm, &erm) == 0 && rm.word[1] == before, "a remove sent before the reply");
	after = give();
	CHECK(serve_reply(core, c.owner, c.tag, c.op, &(int64_t){ 0 }, 8, NULL, 0, &after, &out,
	    (uint8_t[16]){ 0 }, &done) && done.back.word == before, "the old word did not come back");
	freed(before);
	/* The stand-in's tree: the old name no longer names the open's node. */
	CHECK(answer_status(&rm, ENOENT, &done), "dropped");
	CHECK(client_status(&a, erm, &out) == ENOENT, "a remove before the reply removed something");
	m = on_open(ERX_FILE_OP_REMOVE, open);
	CHECK(send(&a, &m, &rm, &erm) == 0 && rm.word[1] == after, "a remove after the reply carries the old entry");
	CHECK(answer_status(&rm, 0, &done) && drain() == 1, "the remove did not end its open");
	printf("ok moves\n");
}

/*
 * An open's number names no later open: a grant made again on its row goes
 * on from the row's generations, and a table's rows, taken in turn, retire
 * at their last generation.
 */
static void
generations(void)
{
	static dom_t a;
	uint32_t o = owner_new(), gi;
	uint64_t g, old, renewed, closed[3], open;
	grant_t *gr;
	int32_t s;
	msg_t m;

	dom_up(&a, 1);
	g = grant_new(o, 1, ERX_FILE_RW, ROOT_TOP, give());
	old = open_now(&a, GRANT(g, "f"), ERX_FILE_ACCESS_READ, &s);
	CHECK(revoke(core, o, g, &port) == 0 && drain() == 2, "a revoke");
	g = grant_new(o, 1, ERX_FILE_RW, ROOT_TOP, give());
	renewed = open_now(&a, GRANT(g, "f"), ERX_FILE_ACCESS_READ, &s);
	CHECK(s == 0 && renewed != old, "a grant made again on its row gave an old number");
	m = on_open(ERX_FILE_OP_READ, old);
	CHECK(call(&a, &m, 0, NULL) == EIO, "a revoked grant's number names an open of the grant made after it");
	/* A number at a place its table never wrote names nothing. */
	m = on_open(ERX_FILE_OP_READ, (uint64_t)1 << 32 | (grant_row(g) * OPENS + 4000));
	CHECK(call(&a, &m, 0, NULL) == EIO, "a number past its table's written rows named an open");
	/* Every row of a second grant's table free, listed in place order: row 0 at 2^32 - 3, the rest one behind. */
	g = grant_new(o, 1, ERX_FILE_RW, ROOT_TOP, give());
	gi = grant_row(g);
	gr = &core->grant[gi];
	for (uint32_t i = 0; i < OPENS; i++)
		core->open[(size_t)gi * OPENS + i] = (open_row_t){ .row = { .generation = UINT32_MAX - (i == 0 ? 3 : 4),
		    .next = i + 1 < OPENS ? i + 1 : ROW_NONE } };
	gr->fresh = OPENS;
	gr->free_head = 0;
	gr->free_tail = OPENS - 1;
	for (uint32_t i = 0; i < 3 * OPENS; i++) {
		open = open_now(&a, GRANT(g, "f"), ERX_FILE_ACCESS_READ, &s);
		CHECK(s == 0 && (uint32_t)open == gi * OPENS + i % OPENS &&
		    open >> 32 == UINT32_MAX - (i % OPENS == 0 ? 2 : 3) + i / OPENS,
		    "open %u is not the next row's next generation", i);
		if (i % OPENS == 0)
			closed[i / OPENS] = open;
		CHECK(close_now(&a, open) == 0, "a close");
	}
	CHECK(core->open[(size_t)gi * OPENS].row.state == ROW_RETIRED, "row 0 did not retire at its last generation");
	open = open_now(&a, GRANT(g, "f"), ERX_FILE_ACCESS_READ, &s);
	CHECK(s == 0 && (uint32_t)open != gi * OPENS, "the next open took the retired row");
	for (int i = 0; i < 3; i++) {
		m = on_open(ERX_FILE_OP_READ, closed[i]);
		CHECK(call(&a, &m, 0, NULL) == EIO, "closed number %d still names an open", i);
	}
	/* A grant row retires once its grant of the last generation ends, and the next grant takes another. */
	g = grant_new(o, 1, ERX_FILE_RW, ROOT_TOP, give());
	gi = grant_row(g);
	core->grant[gi].row.generation = UINT32_MAX - 2;
	for (int i = 0; i < 3; i++) {
		CHECK(revoke(core, o, g, &port) == 0 && drain() == 1, "a revoke");
		g = grant_new(o, 1, ERX_FILE_RW, ROOT_TOP, give());
		CHECK((grant_row(g) == gi) == (i < 2), "grant %d took the wrong row", i);
	}
	CHECK(core->grant[gi].row.state == ROW_RETIRED, "the grant row did not retire at its last generation");
	printf("ok generations\n");
}

/* A grant needs a live lane, a domain has one live lane, and the grant rows bound the grants. */
static void
lanes(void)
{
	static dom_t a, again;
	uint32_t o = owner_new();
	uint64_t n, label;

	CHECK(erx_file_grant(core, o, 1, ERX_FILE_RW, ROOT_TOP, 1, &n) == ENOTCONN,
	    "a grant made for a domain never connected");
	dom_up(&a, 1);
	CHECK(!erx_file_lane_up(core, a.server, 1, &label), "a second live lane for one domain");
	(void)grant_new(o, 1, ERX_FILE_RW, ROOT_TOP, give());
	CHECK(lane_down(core, a.label, &port), "the lane did not end");
	CHECK(drain() == 1, "the lane's end did not bring its grant's end record");
	CHECK(erx_file_grant(core, o, 1, ERX_FILE_RW, ROOT_TOP, 1, &n) == ENOTCONN,
	    "a grant made for a domain whose lane ended");
	dom_up(&again, 1);
	for (uint32_t g = 0; g < core->grants; g++)
		(void)grant_new(o, 1, ERX_FILE_RO, ROOT_TOP, give());
	CHECK(erx_file_grant(core, o, 1, ERX_FILE_RO, ROOT_TOP, 1, &n) == ENFILE, "a grant with every row taken");
	CHECK(lane_down(core, again.label, &port), "the lane did not end");
	CHECK(drain() == core->grants, "the lane's end did not end its grants");
	holds_nothing();
	all_back();
	printf("ok lanes\n");
}

/* One label space: images and lanes are entries of one caller table. */
static void
labels(void)
{
	static dom_t a;
	static _Alignas(4096) erx_file_cell_t cells[POS];
	static _Alignas(4096) uint8_t slots[POS * SLOT];
	erx_file_shape_t sh = { .images = 2, .lanes = 2, .owners = 1, .grants = 1, .label_end = UINT64_C(1) << 40 };
	erx_file_area_t area = { .cells = cells, .slots = slots, .nslots = 1 };
	uint64_t image, g;
	uint64_t call_word[4] = { 0 };
	erx_file_answer_t ans;
	erx_file_carry_t c;
	served_t done;
	uint32_t e, o;
	int32_t status;
	msg_t m;

	core_shaped(&sh);
	CHECK(erx_file_image_start(core, &area, ERX_FILE_OWNER_SESSION, START, &image), "no image");
	dom_up(&a, 1);
	CHECK(image != a.label, "the first image and the first lane share a label");
	CHECK(lane_stepped(image, 0, &c) == LANE_NOTHING, "a lane's step took an image's label");
	CHECK(!erx_file_step(core, a.label, call_word, sizeof(call_word), 0, &ans).port, "an image's step took a lane's label");
	memcpy(&status, ans.head, sizeof(status));
	CHECK(status == EINVAL, "an image's step took a lane's label");
	o = owner_new();
	g = grant_new(o, 1, ERX_FILE_RW, ROOT_TOP, give());
	m = getattr_msg(GRANT(g, NULL));
	CHECK(send(&a, &m, &c, &e) == 0, "a getattr did not reach the owner");
	CHECK(answer_status(&c, ENOENT, &done) && done.ring == a.label, "a lane's reply rang another caller");
	printf("ok labels\n");
}

/* An open keeps the qid of what it opened: an open's last, a held mkdir's made node's. */
static void
qids(void)
{
	static dom_t a;
	static _Alignas(8) uint8_t h[64];
	uint32_t o = owner_new(), e;
	uint64_t g, file, dir, held, w;
	uint64_t dropped;
	erx_file_carry_t c;
	served_t done;
	erx_file_reply_t out;
	const open_row_t *row;
	msg_t m;

	dom_up(&a, 1);
	g = grant_new(o, 1, ERX_FILE_RW, ROOT_TOP, give());
	m = open_msg(GRANT(g, "d", "f"), ERX_FILE_ACCESS_READ, 0);
	file = open_answered(&a, &m, 2, false);
	m = on_open(ERX_FILE_OP_READDIR, file);
	CHECK(call(&a, &m, 0, NULL) == ENOTDIR, "a readdir through a file's open reached the owner");
	m = open_msg(GRANT(g, NULL), ERX_FILE_ACCESS_READ, 0);
	dir = open_answered(&a, &m, 0, true);
	m = on_open(ERX_FILE_OP_READDIR, dir);
	CHECK(call(&a, &m, ENOENT, NULL) == ENOENT, "a readdir through a directory's open did not reach the owner");
	m = mkdir_msg(GRANT(g, NULL), "m", true);
	held = open_answered(&a, &m, 0, true);
	row = &core->open[(uint32_t)held];
	CHECK(row->qid.path == 77 && (row->qid.type & ERX_P9_QTDIR) != 0, "a held mkdir did not keep its made node's qid");
	/* An ok answer to an open with no qid breaks its record's form: dropped and counted. */
	m = open_msg(GRANT(g, "f"), ERX_FILE_ACCESS_READ, 0);
	CHECK(send(&a, &m, &c, &e) == 0, "an open did not reach the owner");
	dropped = erx_file_dropped(core);
	memset(h, 0, sizeof(h));
	w = give();
	CHECK(!serve_reply(core, c.owner, c.tag, c.op, h, sizeof(erx_file_open_reply_t), h, 0, &w, &out,
	    (uint8_t[ERX_FILE_COPY_MAX]){ 0 }, &done) && erx_file_dropped(core) == dropped + 1,
	    "an ok open with no qid was taken");
	ledger[w] = 3;
	CHECK(answer_status(&c, ENOENT, &done) && client_status(&a, e, &out) == ENOENT, "the open's errno");
	printf("ok qids\n");
}

/*
 * The row state machine, over every kind of row, every state a made row
 * reaches and every event: the owner's word arrives only when an open is made
 * and leaves only off the queue, with its client's close or with release/1's
 * answer; a row is queued exactly when it enters a queued state; it goes
 * holding no word and off the queue but at release/1, which lets only a live
 * node row go, in its own step; a grant or a node row that ends waits until
 * nothing rests on it; every state it reaches can go, and after its owner's
 * end it goes by its word's taking and its table's emptying alone.
 */
static void
rows(void)
{
	static const char *const names[ROW_KINDS] = { "grant", "open", "node row" };

	/* A core open carries no owner word: its end, its close and its owner's end free it, and nothing else moves it. */
	for (int s = 0; s < ROW_STATES; s++)
		for (int ev = 0; ev < ROW_EVENTS; ev++) {
			row_next_t n = erx_file_row_next(ROW_CORE_OPEN, (row_state_t)s, (row_event_t)ev);
			bool go = s == ROW_LIVE && (ev == ROW_END || ev == ROW_CLOSE || ev == ROW_OWNER_END);

			CHECK(go ? n.state == ROW_FREE && n.act == ROW_GO : n.state == s && n.act == ROW_STAY,
			    "a core open in state %d moved wrongly at event %d", s, ev);
		}
	for (int k = 0; k < ROW_CORE_OPEN; k++) {
		row_kind_t kind = (row_kind_t)k;
		const char *name = names[k];
		bool reached[ROW_STATES] = { 0 }, can_go[ROW_STATES] = { 0 };

		reached[kind == ROW_OPEN ? ROW_MAKING : ROW_LIVE] = true;
		for (int round = 0; round < ROW_STATES; round++)
			for (int s = 0; s < ROW_STATES; s++)
				for (int ev = 0; ev < ROW_EVENTS && reached[s]; ev++) {
					row_next_t n = erx_file_row_next(kind, (row_state_t)s, (row_event_t)ev);
					bool h = erx_file_row_holds((row_state_t)s), q = erx_file_row_queued((row_state_t)s);
					bool hn = erx_file_row_holds((row_state_t)n.state), qn = erx_file_row_queued((row_state_t)n.state);
					bool made = kind == ROW_OPEN && s == ROW_MAKING && (ev == ROW_MADE || ev == ROW_MADE_LATE);
					bool released = kind == ROW_NODE && s == ROW_LIVE && ev == ROW_RELEASE;

					CHECK(h || !hn || made, "a %s in state %d took a word from nowhere at event %d", name, s, ev);
					CHECK(!h || hn || n.act == ROW_GO || (q && ev == ROW_TAKEN) ||
					    (kind == ROW_OPEN && s == ROW_CLOSING && ev == ROW_TAKEN),
					    "a %s in state %d lost its word at event %d", name, s, ev);
					CHECK((n.act == ROW_QUEUE) == (qn && (!q || ev == ROW_OWNER_END)),
					    "a %s in state %d queued wrongly at event %d", name, s, ev);
					/* A row whose word is with its owner waits for its owner's answer, or its end. */
					CHECK((s != ROW_SENT && s != ROW_CLOSE_SENT) || (n.state == s && n.act == ROW_STAY) ||
					    ev == ROW_ANSWERED || ev == ROW_CLOSED || ev == ROW_OWNER_END,
					    "a %s in state %d left before its owner answered, at event %d", name, s, ev);
					CHECK(!q || qn || ev == ROW_TAKEN, "a %s in state %d left the queue at event %d", name, s, ev);
					CHECK(n.act != ROW_GO || (((!h && !q) || ev == ROW_TAKEN || released) && n.state == ROW_FREE),
					    "a %s in state %d went holding its word at event %d", name, s, ev);
					CHECK(ev != ROW_RELEASE || (released ? n.act == ROW_GO : n.state == s && n.act == ROW_STAY),
					    "release/1 moved a %s in state %d", name, s);
					/* A grant or a node row that ends waits for what rests on it before its end record. */
					CHECK(kind == ROW_OPEN || s != ROW_LIVE || ev != ROW_END ||
					    (n.state == ROW_ENDING && n.act == ROW_STAY), "a %s queued its end at once", name);
					CHECK(n.act == ROW_GO || (kind == ROW_GRANT ? n.state != ROW_MAKING && n.state != ROW_CLOSING &&
					    n.state != ROW_CLOSE_SENT : kind == ROW_OPEN ? n.state != ROW_ENDING && n.state != ROW_DEAD :
					    n.state != ROW_MAKING && n.state != ROW_CLOSING && n.state != ROW_CLOSE_SENT &&
					    n.state != ROW_DEAD),
					    "a %s reached state %d", name, n.state);
					if (n.act == ROW_GO || can_go[n.state])
						can_go[s] = true;
					if (n.act != ROW_GO)
						reached[n.state] = true;
				}
		for (int s = 0; s < ROW_STATES; s++) {
			row_next_t n = erx_file_row_next(kind, (row_state_t)s, ROW_OWNER_END);

			if (!reached[s])
				continue;
			CHECK(can_go[s], "a %s in state %d never goes", name, s);
			/* After its owner's end: its word taken, then its table emptied. */
			if (n.act != ROW_GO && erx_file_row_queued((row_state_t)n.state))
				n = erx_file_row_next(kind, (row_state_t)n.state, ROW_TAKEN);
			if (n.act != ROW_GO)
				n = erx_file_row_next(kind, (row_state_t)n.state, ROW_EMPTY);
			CHECK(n.act == ROW_GO, "a %s in state %d outlives its owner", name, s);
		}
	}
	printf("ok rows\n");
}

/*
 * No row outlives its owner: two grant rows, one lane, and an owner started
 * again 1,000 times, each start granting the client one grant through which
 * it opens a file it never closes but on every other start.
 */
static void
orphans(void)
{
	static dom_t a;
	erx_file_carry_t c;
	uint32_t e, n;
	uint64_t ring[1];
	int32_t s;
	msg_t m;

	core_shaped(&(erx_file_shape_t){ .lanes = 1, .owners = 1, .grants = 2, .label_end = UINT64_C(1) << 40 });
	dom_up(&a, 1);
	for (int i = 0; i < 1000; i++) {
		uint32_t o = owner_new();
		uint64_t wg = give(), g = grant_new(o, 1, ERX_FILE_RW, ROOT_TOP, wg), open;

		open = open_now(&a, GRANT(g, "f"), ERX_FILE_ACCESS_READ, &s);
		CHECK(s == 0, "start %d's open: %d", i, s);
		CHECK(owner_end(core, o, ring, &n, &port) && n == 0, "the owner did not end");
		m = on_open(ERX_FILE_OP_READ, open);
		CHECK(call(&a, &m, 0, NULL) == EIO, "start %d's ended open does not answer EIO at the core", i);
		if (i % 2 == 1) {
			m = on_open(ERX_FILE_OP_CLOSE, open);
			CHECK(send(&a, &m, &c, &e) == CLOSED_AT_CORE, "start %d's ended open does not close at the core", i);
		}
		CHECK(drain() == 2 && ledger[wg] == 3 && ledger[words_next - 1] == 3,
		    "start %d's words did not come back free", i);
	}
	holds_nothing();
	all_back();
	CHECK(core->lane[0].caller.state == CALLER_LIVE, "the client's lane ended");
	printf("ok orphans\n");
}

/* An owner's end rings what it wrote: two of three lanes hold its records, one of them two. */
static void
rings(void)
{
	static dom_t a, b, d3;
	uint32_t o = owner_new(), ea1, ea2, eb, n;
	uint64_t ga, gb, ring[4];
	erx_file_carry_t c;
	erx_file_reply_t out;
	msg_t m;

	dom_up(&a, 1);
	dom_up(&b, 2);
	dom_up(&d3, 3);
	ga = grant_new(o, 1, ERX_FILE_RW, ROOT_TOP, give());
	gb = grant_new(o, 2, ERX_FILE_RW, ROOT_TOP, give());
	(void)grant_new(o, 3, ERX_FILE_RW, ROOT_TOP, give());
	m = getattr_msg(GRANT(ga, NULL));
	CHECK(send(&a, &m, &c, &ea1) == 0, "a getattr did not reach the owner");
	m = getattr_msg(GRANT(ga, "x"));
	CHECK(send(&a, &m, &c, &ea2) == 0, "a getattr did not reach the owner");
	m = getattr_msg(GRANT(gb, NULL));
	CHECK(send(&b, &m, &c, &eb) == 0, "a getattr did not reach the owner");
	CHECK(owner_end(core, o, ring, &n, &port), "the owner did not end");
	CHECK(n == 2 && ((ring[0] == a.label && ring[1] == b.label) || (ring[0] == b.label && ring[1] == a.label)),
	    "the owner's end rang %u lanes, not the two it wrote, once each", n);
	CHECK(client_status(&a, ea1, &out) == EIO && client_status(&a, ea2, &out) == EIO &&
	    client_status(&b, eb, &out) == EIO, "a record in flight at its owner's end was not answered EIO");
	CHECK(drain() == 3, "the owner's grants' words did not come back");
	all_back();
	printf("ok rings\n");
}

/*
 * An owner's end with records in flight that hold an open row, an open being
 * made and an attached close; and each guard on an end record's answer.
 */
static void
ending(void)
{
	static dom_t a;
	uint32_t o = owner_new(), o2 = owner_new(), eo, ec, n;
	uint64_t g, g2, open, w, ring[4];
	erx_file_carry_t cm, cc, end, bad, queued;
	served_t done;
	erx_file_reply_t out;
	int32_t s;
	msg_t m;

	dom_up(&a, 1);
	g = grant_new(o, 1, ERX_FILE_RW, ROOT_TOP, give());
	g2 = grant_new(o2, 1, ERX_FILE_RW, ROOT_TOP, give());
	(void)open_now(&a, GRANT(g2, "e"), ERX_FILE_ACCESS_READ, &s);
	open = open_now(&a, GRANT(g2, "q"), ERX_FILE_ACCESS_READ, &s);
	CHECK(revoke(core, o2, g2, &port) == 0 && take_next(core, &end) && end.end == ERX_FILE_END_OPEN,
	    "no end record");
	owner_takes(&end);
	/* Each guard: the operation, the owner, the generation, a tag past every row, a row whose end record is queued. */
	bad = end;
	bad.op = ERX_FILE_OP_READ;
	CHECK(!answer_status(&bad, 0, &done), "an end record answered as another operation");
	bad = end;
	bad.owner = o;
	CHECK(!answer_status(&bad, 0, &done), "another owner answered an end record");
	bad = end;
	bad.tag.generation++;
	CHECK(!answer_status(&bad, 0, &done), "an end record answered with another generation");
	bad = end;
	bad.tag.entry = UINT32_MAX;
	CHECK(!answer_status(&bad, 0, &done), "an end record past every row answered");
	queued = end;
	queued.tag = (erx_file_tag_t){ .entry = erx_file_queue_id(core, QUEUE_ROW, core->grants + (uint32_t)open),
	    .generation = (uint32_t)(open >> 32) };
	CHECK(!answer_status(&queued, 0, &done), "an end record still queued answered");
	CHECK(answer_status(&end, 0, &done), "the end record's answer was dropped");
	CHECK(drain() == 2, "the second open's and then the grant's end records");
	/* At the owner's end: a close and an open with it. */
	open = open_now(&a, GRANT(g, "c"), ERX_FILE_ACCESS_READ, &s);
	m = on_open(ERX_FILE_OP_CLOSE, open);
	CHECK(send(&a, &m, &cc, &ec) == 0, "a close did not reach the owner");
	owner_takes(&cc);
	m = open_msg(GRANT(g, "m"), ERX_FILE_ACCESS_READ, 0);
	CHECK(send(&a, &m, &cm, &eo) == 0, "an open did not reach the owner");
	CHECK(owner_end(core, o, ring, &n, &port) && n == 1 && ring[0] == a.label, "the owner's end rang wrongly");
	CHECK(client_status(&a, ec, &out) == EIO && client_status(&a, eo, &out) == EIO,
	    "a close or an open at its owner's end was not answered EIO");
	CHECK(!answer_status(&cc, 0, &done) && !answer_made(&cm, 1, false, w = give(), &done),
	    "an ended owner's answer was taken");
	ledger[w] = 3;
	CHECK(drain() == 1, "the ended owner's rows held more than the grant's word");
	holds_nothing();
	all_back();
	printf("ok ending\n");
}

/*
 * A stand-in edge whose port's input task runs only at a trigger: it takes
 * the hand-on queue until it is empty, the owner takes each word, and each
 * end record is answered by reply/2, whose own trigger runs the task again.
 * Nothing queued may be left behind: what a step queues it triggers.  The
 * entries handed on.
 */
static uint32_t
edge(bool trigger)
{
	static erx_file_carry_t taken[4096];
	served_t done;
	uint32_t n = 0, k;

	while (trigger) {
		trigger = false;
		for (k = 0; k < 4096 && take_next(core, &taken[k]); k++)
			owner_takes(&taken[k]);
		CHECK(core->queue_head == ROW_NONE, "more queued than the stand-in edge holds");
		for (uint32_t i = 0; i < k; i++) {
			bool was = core->queue_head != ROW_NONE;

			if (taken[i].back.kind != ERX_FILE_BACK_CLUNK)
				continue;
			CHECK(answer_status(&taken[i], 0, &done), "an end record's answer was dropped");
			CHECK(was || core->queue_head == ROW_NONE || done.port, "reply/2 queued without triggering the port");
			trigger = trigger || done.port;
		}
		n += k;
	}
	CHECK(core->queue_head == ROW_NONE, "something was queued with no trigger of the port");
	return (n);
}

/* The port's trigger the exit of the owner's step that called the node table answers. */
static bool
step_mark(void)
{
	return (erx_file_leave(core, (done_t){ .ok = true }).port);
}

/*
 * The node table follows the shares: 100,000 rows made and closed one after
 * another, at most four at once, with a core open held on two throughout: the
 * rows the table has ever written stay at the most in use at once, six.
 */
static void
table(void)
{
	uint32_t o = owner_new(), held[2], live[4];

	for (uint32_t i = 0; i < 2; i++) {
		held[i] = node_make(core, o, i, give());
		erx_file_node_hold(core, NAME(held[i]), NODE_CORE_OPEN);
	}
	for (uint32_t i = 0; i < 100000; i++) {
		if (i >= 4) {
			erx_file_node_empty(core, NAME(live[i % 4]));
			CHECK(edge(step_mark()) == 1, "row %u's close was not handed on", i);
		}
		live[i % 4] = node_make(core, o, 10 + i, give());
		CHECK(live[i % 4] != ROW_NONE, "no node row for the %u-th fill", i);
	}
	CHECK(core->node_fresh <= 6, "the node table wrote %u rows, past the six in use at once", core->node_fresh);
	for (uint32_t i = 0; i < 2; i++)
		erx_file_node_let(core, NAME(held[i]), NODE_CORE_OPEN);
	for (uint32_t i = 0; i < 4; i++)
		erx_file_node_empty(core, NAME(live[i]));
	for (uint32_t i = 0; i < 2; i++)
		erx_file_node_empty(core, NAME(held[i]));
	CHECK(edge(step_mark()) == 6, "the last rows' closes were not handed on");
	holds_nothing();
	all_back();
	printf("ok table\n");
}

/*
 * Whatever queues triggers the port: an end record queued by revoke/2,
 * reply/2, a client's connection_down and the owner's end each reaches the
 * stand-in edge, which runs only at a trigger; release/1 queues nothing; and
 * a node row whose values are emptied while a record on its row's open is
 * with the owner keeps its close until that record is answered.
 */
static void
triggers(void)
{
	static dom_t a, b;
	uint32_t o = owner_new(), e, n;
	uint64_t g, ring[4];
	erx_file_carry_t c;
	served_t done;
	int32_t s;
	msg_t m;

	dom_up(&a, 1);
	dom_up(&b, 2);
	/* revoke/2: the open's close, then by reply/2 the grant's end record. */
	g = grant_new(o, 1, ERX_FILE_RW, ROOT_TOP, give());
	(void)open_now(&a, GRANT(g, "f"), ERX_FILE_ACCESS_READ, &s);
	CHECK(s == 0 && revoke(core, o, g, &port) == 0 && edge(port) == 2, "revoke/2's end records");
	/* reply/2: an open answered after its grant was taken back is made ending, its close queued. */
	g = grant_new(o, 1, ERX_FILE_RW, ROOT_TOP, give());
	m = open_msg(GRANT(g, "f"), ERX_FILE_ACCESS_READ, 0);
	CHECK(send(&a, &m, &c, &e) == 0, "the open did not reach the owner");
	CHECK(revoke(core, o, g, &port) == 0 && edge(port) == 0, "revoke/2 queued with an open being made");
	CHECK(answer_made(&c, 1, false, give(), &done) && edge(done.port) == 2, "reply/2's end records");
	/* connection_down: a grant with no open ends at once. */
	(void)grant_new(o, 2, ERX_FILE_RW, ROOT_TOP, give());
	CHECK(lane_down(core, b.label, &port) && edge(port) == 1, "connection_down's end record");
	/* A node row's close waits for the record on its row's open with the owner. */
	n = node_make(core, o, 7, give());
	erx_file_node_hold(core, NAME(n), NODE_RECORD);
	erx_file_node_empty(core, NAME(n));
	CHECK(!step_mark() && core->queue_head == ROW_NONE, "a node row's close queued while a record on its open is out");
	erx_file_node_let(core, NAME(n), NODE_RECORD);
	CHECK(edge(step_mark()) == 1, "the node row's close after the record's answer");
	/* release/1 hands its row's open back in its answer and queues nothing. */
	n = node_make(core, o, 8, give());
	CHECK(release_row(core, o, &done) && !done.port && edge(done.port) == 0, "release/1 queued");
	back(done.back.word);
	/* The owner's end: a grant and a node row, each word queued free. */
	(void)grant_new(o, 1, ERX_FILE_RW, ROOT_TOP, give());
	(void)node_make(core, o, 9, give());
	CHECK(owner_end(core, o, ring, &e, &port) && edge(port) == 2, "the owner's end's words");
	holds_nothing();
	all_back();
	printf("ok triggers\n");
}

/*
 * Idle rows give way, the node rows' part: release/1 lets the least recently
 * used row go that has no core open and no record on its row's open with the
 * owner, in its own step, with its row's open handed back clunk once and no
 * close; the row is free in that step, so the node's next fill makes a new
 * row on it; with no idle row it answers none.
 */
static void
release(void)
{
	uint32_t o = owner_new(), n[6], order[4], again;
	served_t done;
	uint64_t w;

	for (uint32_t i = 0; i < 6; i++)
		n[i] = node_make(core, o, 500 + i, give());
	erx_file_node_hold(core, NAME(n[1]), NODE_CORE_OPEN);
	erx_file_node_hold(core, NAME(n[2]), NODE_RECORD);
	erx_file_node_touch(core, NAME(n[0]));
	order[0] = n[3], order[1] = n[4], order[2] = n[5], order[3] = n[0];
	for (uint32_t i = 0; i < 4; i++) {
		w = core->node[order[i]].row.word;
		CHECK(release_row(core, o, &done) && done.back.kind == ERX_FILE_BACK_CLUNK && done.back.word == w,
		    "release %u did not let the least recently used idle row go", i);
		back(w);
		CHECK(!done.port && core->queue_head == ROW_NONE, "a released row was sent a close");
		CHECK(core->node[order[i]].row.state == ROW_FREE, "a released row is not free in its own step");
	}
	CHECK(!release_row(core, o, &done) && done.back.kind == ERX_FILE_BACK_NONE,
	    "release/1 let go a row with a core open or a record with the owner");
	again = node_make(core, o, 500, give());
	CHECK(again == order[3] && core->node[again].row.state == ROW_LIVE, "a released node's fill made no row");
	erx_file_node_let(core, NAME(n[2]), NODE_RECORD);
	w = core->node[n[2]].row.word;
	CHECK(release_row(core, o, &done) && done.back.word == w, "the row whose record was answered was not let go");
	back(w);
	erx_file_node_let(core, NAME(n[1]), NODE_CORE_OPEN);
	erx_file_node_empty(core, NAME(n[1]));
	erx_file_node_empty(core, NAME(again));
	CHECK(edge(step_mark()) == 2, "the last rows' closes");
	holds_nothing();
	all_back();
	printf("ok release\n");
}

/*
 * Every row ends once, the node rows' part: rows ended by a report of the
 * whole tree, and at the owner's end a closing row, a queued close, a live
 * row and an ending row with a core open: every word comes back exactly once,
 * each close's clunked once and an ended owner's free.
 */
static void
nodewords(void)
{
	uint32_t o = owner_new(), n[5], k, nring;
	uint64_t ring[4];
	erx_file_carry_t sent;
	served_t done;
	bool told;

	for (uint32_t i = 0; i < 5; i++)
		n[i] = node_make(core, o, 300 + i, give());
	for (uint32_t i = 0; i < 5; i++)
		erx_file_node_empty(core, NAME(n[i]));
	CHECK(edge(step_mark()) == 5, "a report of the whole tree did not close every row");
	for (uint32_t i = 0; i < 4; i++)
		n[i] = node_make(core, o, 400 + i, give());
	erx_file_node_hold(core, NAME(n[3]), NODE_CORE_OPEN);
	erx_file_node_empty(core, NAME(n[0]));
	CHECK(step_mark() && take_next(core, &sent) && sent.end == ERX_FILE_END_NODE, "no node row's close");
	CHECK(!take_next(core, &(erx_file_carry_t){ 0 }), "more than the close was queued");
	owner_takes(&sent);
	erx_file_node_empty(core, NAME(n[1]));
	erx_file_node_empty(core, NAME(n[3]));
	/* The close queued here was told of; the owner's end adds to a queue the port already knows of. */
	told = step_mark();
	CHECK(owner_end(core, o, ring, &nring, &port) && (k = edge(port || told)) == 3,
	    "the owner's end handed back %u words, not three", k);
	CHECK(!answer_status(&sent, 0, &done), "a close answered after its owner's end was taken");
	holds_nothing();
	all_back();
	printf("ok nodewords\n");
}

/*
 * Node rows are named by index and generation: a holder of a row that
 * release/1 let go, whose index the next fill took for another node, calls
 * the node table with its old name and finds nothing: the new row keeps its
 * values and nothing rests on it.
 */
static void
names(void)
{
	uint32_t o = owner_new();
	node_name_t old, now;
	served_t done;
	uint64_t w = give();

	old = erx_file_node_make(core, o, 1, w);
	CHECK(release_row(core, o, &done) && done.back.word == w, "release/1 did not let the row go");
	back(w);
	now = erx_file_node_make(core, o, 2, give());
	CHECK(now.index == old.index && now.generation != old.generation, "the next fill did not take the index");
	erx_file_node_hold(core, old, NODE_CORE_OPEN);
	erx_file_node_touch(core, old);
	erx_file_node_let(core, old, NODE_RECORD);
	erx_file_node_empty(core, old);
	CHECK(core->node[now.index].row.state == ROW_LIVE && core->node[now.index].cores == 0 &&
	    core->node[now.index].with == 0 && core->queue_head == QUEUE_NONE, "a stale name reached the new row");
	erx_file_node_empty(core, now);
	CHECK(edge(step_mark()) == 1, "the new row's close");
	holds_nothing();
	all_back();
	printf("ok names\n");
}

/* Sends m from d on entry e, a wait entry, without stepping it at the core. */
static void
lane_put(dom_t *d, const msg_t *m, uint32_t e)
{
	static _Alignas(8) uint8_t slot[SLOT];
	uint16_t op;

	memcpy(&op, m->head, 2);
	memset(slot, 0, m->len + 1);
	memcpy(slot, m->tail, m->len);
	CHECK(erx_file_lane_free(d->client, e) && erx_file_record_decode(ERX_FILE_OWNER, m->head, erx_file_ops[op].size,
	    slot, m->len, d->rcopy + (size_t)e * ERX_FILE_COPY_MAX, &d->rec[e]) &&
	    erx_file_lane_send(d->client, e, &d->rec[e], slot), "the lane refused the send");
}

/*
 * A cancel never overtakes its record, the serving core's part: a record on
 * a wait entry cancelled while it is still queued, and one the core takes
 * with its cancel, each reach the owner first and their cancel right after,
 * naming them.
 */
static void
lanecancel(void)
{
	static dom_t a;
	uint32_t o = owner_new(), e = ERX_FILE_RECORDS;
	erx_file_carry_t rec, can;
	erx_file_reply_t out;
	served_t done;
	uint64_t g;
	msg_t m;

	dom_up(&a, 1);
	g = grant_new(o, 1, ERX_FILE_RW, ROOT_TOP, give());
	m = getattr_msg(GRANT(g, NULL));
	for (int with_record = 0; with_record < 2; with_record++) {
		lane_put(&a, &m, e);
		if (with_record)
			CHECK(erx_file_lane_cancel(a.client, e), "no cancel");
		CHECK(erx_file_lane_step(core, a.label, e).ok, "the record not queued");
		if (!with_record)
			CHECK(erx_file_lane_cancel(a.client, e) && erx_file_lane_step(core, a.label, e).ok,
			    "the cancel of a queued record not queued");
		CHECK(take_next(core, &rec) && rec.end == ERX_FILE_END_NONE && rec.op == ERX_FILE_OP_GETATTR,
		    "the record did not come first");
		CHECK(take_next(core, &can) && can.op == ERX_FILE_OP_CANCEL && can.tag.entry == rec.tag.entry &&
		    can.tag.generation == rec.tag.generation, "the cancel did not follow its record");
		CHECK(!take_next(core, &can), "more queued than a record and its cancel");
		CHECK(answer_status(&rec, EINTR, &done) && client_status(&a, e, &out) == EINTR, "the record not answered");
	}
	CHECK(revoke(core, o, g, &port) == 0 && edge(port) == 1, "the grant's end record");
	holds_nothing();
	all_back();
	printf("ok lanecancel\n");
}

/* Whether bytes[from, to) of a message are all b. */
static bool
bytes_are(const erx_file_message_t *m, size_t from, size_t to, uint8_t b)
{
	for (size_t i = from; i < to; i++)
		if (m->bytes[i] != b)
			return (false);
	return (true);
}

/*
 * What erx_file_next reads at the take: an open's word only at its number's
 * generation; a grant's word as its record found it, since the grant's end
 * record is queued behind every record on it, so its row cannot be given to
 * another grant before the record is taken; and a message's bytes past a
 * shorter record's zeroed.
 */
static void
takes(void)
{
	static dom_t a;
	static erx_file_message_t m;
	uint32_t o = owner_new();
	uint64_t gw = give(), g, open, ow;
	served_t done;
	int32_t s;
	msg_t w;

	dom_up(&a, 1);
	g = grant_new(o, 1, ERX_FILE_RW, ROOT_TOP, gw);
	open = open_now(&a, GRANT(g, "f"), ERX_FILE_ACCESS_WRITE, &s);
	CHECK(open != 0, "no open: %d", s);
	ow = core->open[(uint32_t)open].row.word;
	/* A row given out again between the queuing and the take hands no word. */
	w = write_msg(open, 0xab, 1000);
	lane_put(&a, &w, 0);
	CHECK(erx_file_lane_step(core, a.label, 0).ok, "the write not queued");
	core->open[(uint32_t)open].row.generation++;
	CHECK(erx_file_next(core, &m) && m.carry.op == ERX_FILE_OP_WRITE && m.carry.nwords == 2 &&
	    m.carry.word[1] == 0, "a word handed for an open its number no longer names");
	core->open[(uint32_t)open].row.generation--;
	CHECK(m.extent == 1000 && bytes_are(&m, 0, 1000, 0xab), "the write's bytes not copied");
	CHECK(answer_status(&m.carry, EIO, &done), "the write's answer was dropped");
	(void)erx_file_lane_reply(a.client, 0, &a.rec[0], &(const void *){ NULL }, a.scopy, &(erx_file_reply_t){ 0 });
	/* A shorter record into the same message leaves nothing of the longer one. */
	w = getattr_msg(GRANT(g, "f"));
	lane_put(&a, &w, 1);
	CHECK(erx_file_lane_step(core, a.label, 1).ok && erx_file_next(core, &m) &&
	    m.carry.op == ERX_FILE_OP_GETATTR, "the getattr not taken");
	CHECK(m.extent == 3 && bytes_are(&m, 0, sizeof(m.bytes), 0), "a longer message's bytes stayed");
	CHECK(answer_status(&m.carry, EIO, &done), "the getattr's answer was dropped");
	(void)erx_file_lane_reply(a.client, 1, &a.rec[1], &(const void *){ NULL }, a.scopy, &(erx_file_reply_t){ 0 });
	/* A record queued before its grant is taken back is taken first, with the grant's word and the open's. */
	w = write_msg(open, 0x11, 8);
	lane_put(&a, &w, 2);
	CHECK(erx_file_lane_step(core, a.label, 2).ok, "the write not queued");
	CHECK(revoke(core, o, g, &port) == 0, "the revoke refused");
	CHECK(erx_file_next(core, &m) && m.carry.end == ERX_FILE_END_NONE && m.carry.word[0] == gw &&
	    m.carry.word[1] == ow, "the record not taken first with its rows' words");
	CHECK(answer_status(&m.carry, EIO, &done), "the write's answer was dropped");
	drain();
	CHECK(ledger[gw] == 2 && ledger[ow] == 2, "the grant's and the open's words not back");
	holds_nothing();
	all_back();
	printf("ok takes\n");
}

/*
 * A record still queued at its lane's end (connection_down): taken with its
 * bytes from the lane's slot, its cancel behind it, and the lane's end behind
 * both; the lane's index is free only once its end is taken and the record
 * answered, whichever comes last.
 */
static void
lanedown(void)
{
	static dom_t a;
	static erx_file_message_t m;
	uint32_t o = owner_new();
	erx_file_message_t rec;
	served_t done;
	uint64_t g, open;
	int32_t s;
	msg_t w;

	dom_up(&a, 1);
	g = grant_new(o, 1, ERX_FILE_RW, ROOT_TOP, give());
	open = open_now(&a, GRANT(g, "f"), ERX_FILE_ACCESS_WRITE, &s);
	CHECK(open != 0, "no open: %d", s);
	w = write_msg(open, 0x5a, 512);
	lane_put(&a, &w, 0);
	CHECK(erx_file_lane_step(core, a.label, 0).ok, "the write not queued");
	CHECK(lane_down(core, a.label, &port), "connection_down refused");
	CHECK(erx_file_next(core, &rec) && rec.carry.op == ERX_FILE_OP_WRITE && rec.extent == 512 &&
	    bytes_are(&rec, 0, 512, 0x5a), "the queued write not taken first with its slot's bytes");
	CHECK(erx_file_next(core, &m) && m.carry.op == ERX_FILE_OP_CANCEL && m.carry.tag.entry == rec.carry.tag.entry &&
	    m.carry.tag.generation == rec.carry.tag.generation, "no cancel behind the queued record");
	caller_ends = 0;
	drain();
	CHECK(caller_ends == 1, "the lane's end not handed to the runtime once");
	CHECK(core->lane[0].caller.state == CALLER_ENDED, "the lane's index free while its record is in flight");
	CHECK(answer_status(&rec.carry, EIO, &done) && done.ring == 0, "the detached record's answer");
	CHECK(core->lane[0].caller.state == CALLER_FREE, "the lane's index not free once its record is answered");
	holds_nothing();
	all_back();
	printf("ok lanedown\n");
}

/*
 * A lane down while its record is with the owner, then the owner's end:
 * the owner's end finishes the detached record, and the lane's index is
 * free once that and the lane's end are both gone.
 */
static void
ownerlane(void)
{
	static dom_t a;
	uint64_t ring[4];
	uint32_t o = owner_new(), e, nring;
	erx_file_carry_t c;
	msg_t m;

	dom_up(&a, 1);
	m = getattr_msg(GRANT(grant_new(o, 1, ERX_FILE_RW, ROOT_TOP, give()), "f"));
	CHECK(send(&a, &m, &c, &e) == 0, "the getattr not handed to its owner");
	CHECK(lane_down(core, a.label, &port), "connection_down refused");
	caller_ends = 0;
	drain();
	CHECK(caller_ends == 1 && core->lane[0].caller.state == CALLER_ENDED,
	    "the lane's index free while its record is with the owner");
	CHECK(owner_end(core, o, ring, &nring, &port) && nring == 0, "the owner's end refused, or rang an ended lane");
	drain();
	CHECK(core->lane[0].caller.state == CALLER_FREE, "the lane's index not free after its owner's end");
	for (uint64_t w = 1; w < words_next; w++)
		if (ledger[w] == 1)
			ledger[w] = 3;
	holds_nothing();
	printf("ok ownerlane\n");
}

/*
 * A reply's offer (docs/design-file-requests.md, "A reply's offer in C"),
 * through a stand-in edge that counts the words it copies into a call and
 * the words it frees or hands the owner from the call's answers.
 */
static uint64_t edge_copied, edge_let_go;
static uint8_t fill_page[ERX_FILE_FILL_PAGE];
/* Names "n00000" to "n02099", in erx_name_cmp order as their numbers are. */
static char name_text[2100][8];
static erx_file_fill_name_t fill_names[2100];

/* A word the edge copies into the call. */
static uint64_t
edge_give(void)
{
	edge_copied++;
	return (give());
}

/* The edge acts on one answered place by its kind alone. */
static void
edge_answer(const erx_file_given_t *g)
{
	switch (g->back.kind) {
	case ERX_FILE_BACK_CLUNK:
		back(g->back.word);
		edge_let_go++;
		break;
	case ERX_FILE_BACK_FREE:
		freed(g->back.word);
		edge_let_go++;
		break;
	default:
		break;
	}
}

/* Every place of offer and word answered none: a short step. */
static void
places_unanswered(const erx_file_offer_t *of, const erx_file_given_t *word)
{
	CHECK(word == NULL || word->back.kind == ERX_FILE_BACK_NONE, "a short step answered the reply's word");
	for (uint32_t i = 0; i < of->nfills; i++) {
		CHECK(of->fills[i].open.back.kind == ERX_FILE_BACK_NONE, "a short step answered fill %u's open", i);
		for (uint32_t p = 0; p < of->fills[i].npages; p++)
			CHECK(of->fills[i].pages[p].word.back.kind == ERX_FILE_BACK_NONE, "a short step answered a page");
	}
}

/* Fill f taken: the core keeps its open and its pages, and answers each place none. */
static void
fill_taken(const erx_file_fill_t *f)
{
	CHECK(f->open.back.kind == ERX_FILE_BACK_NONE, "a taken fill's open came back");
	for (uint32_t p = 0; p < f->npages; p++)
		CHECK(f->pages[p].word.back.kind == ERX_FILE_BACK_NONE, "a taken fill's page %u came back", p);
}

/* Every fill of offer from first answered not taken, once, and acted on by the edge. */
static void
fills_not_taken_from(const erx_file_offer_t *of, uint32_t first)
{
	for (uint32_t i = first; i < of->nfills; i++) {
		const erx_file_fill_t *f = &of->fills[i];

		CHECK(f->open.word == 0 ? f->open.back.kind == ERX_FILE_BACK_NONE :
		    f->open.back.kind == ERX_FILE_BACK_CLUNK && f->open.back.word == f->open.word,
		    "fill %u's open not taken did not come back clunk", i);
		edge_answer(&f->open);
		for (uint32_t p = 0; p < f->npages; p++) {
			CHECK(f->pages[p].word.back.kind == ERX_FILE_BACK_FREE &&
			    f->pages[p].word.back.word == f->pages[p].word.word, "fill %u's page %u did not come back free", i, p);
			edge_answer(&f->pages[p].word);
		}
	}
}

static void
fills_not_taken(const erx_file_offer_t *of)
{
	fills_not_taken_from(of, 0);
}

/* Whether a fill the helpers below make carries a row's open, a new word, or none, for a node the owner holds. */
static bool fill_opens = true;

/* A directory fill of nnames names from first, its open a new word. */
static erx_file_fill_t
dir_fill(uint64_t path, uint32_t first, uint32_t nnames)
{
	erx_file_fill_t f = { .path = path, .open = { .word = fill_opens ? edge_give() : 0 }, .complete = true,
	    .nnames = nnames, .names = &fill_names[first] };

	f.attr.mode = ERX_P9_S_IFDIR | 0755;
	f.attr.qid.e2 = path;
	return (f);
}

/* A regular file's fill of size bytes with npages pages at indexes from first, each a new word. */
static erx_file_fill_t
file_fill(uint64_t path, uint64_t size, uint64_t first, uint32_t npages)
{
	erx_file_fill_t f = { .path = path, .open = { .word = fill_opens ? edge_give() : 0 }, .access = ERX_FILE_FILL_READ,
	    .npages = npages, .pages = calloc(npages + 1, sizeof(erx_file_fill_page_t)) };

	CHECK(f.pages != NULL, "no memory");
	f.attr.mode = ERX_P9_S_IFREG | 0644;
	f.attr.size = size;
	f.attr.qid.e2 = path;
	for (uint32_t p = 0; p < npages; p++)
		f.pages[p] = (erx_file_fill_page_t){ .index = first + p, .bytes = fill_page, .word = { .word = edge_give() } };
	return (f);
}

static void
fills_free(erx_file_offer_t *of)
{
	for (uint32_t i = 0; i < of->nfills; i++)
		free(of->fills[i].pages);
}

/* The owner answers carry c with status alone, handing word and offer. */
static erx_file_effects_t
offer_reply(const erx_file_carry_t *c, int32_t status, erx_file_given_t *word, erx_file_offer_t *of)
{
	static _Alignas(8) uint8_t h[8];
	static uint8_t copy[ERX_FILE_COPY_MAX];
	erx_file_reply_t out;

	memset(h, 0, sizeof(h));
	memcpy(h, &status, 4);
	return (erx_file_serve_reply(core, c->owner, c->tag, c->op, h, sizeof(h), NULL, 0, word, of, &out, copy));
}

/* n pages from the domain into the core's reserve, as the edge gives them after a short answer. */
static void
reserve_give(uint32_t n)
{
	for (uint32_t i = 0; i < n; i++) {
		void *page = aligned_alloc(ERX_FILE_RESERVE_PAGE, ERX_FILE_RESERVE_PAGE);

		CHECK(page != NULL, "no memory");
		erx_file_give(core, page);
	}
}

/* Every page of a spare list back to the domain, each wholly zero: how many. */
static uint32_t
spare_back(erx_file_spare_t spare)
{
	static const uint8_t zero[ERX_FILE_RESERVE_PAGE];
	uint32_t n = 0;
	void *page;

	for (; (page = erx_file_reserve_next(&spare)) != NULL; n++) {
		CHECK(memcmp(page, zero, sizeof(zero)) == 0, "a spare page is not zero");
		free(page);
	}
	return (n);
}

static void
names_made(void)
{
	for (uint32_t i = 0; i < 2100; i++) {
		snprintf(name_text[i], sizeof(name_text[i]), "n%05u", i);
		fill_names[i] = (erx_file_fill_name_t){ .bytes = (const uint8_t *)name_text[i], .len = 6, .type = 0,
		    .path = 5000 + i };
	}
}

/*
 * "A fill is checked whole before it is taken" and "An owner word comes back
 * once" for the places a reply hands in: a rename_open's new word and four
 * fills, one well formed within the share, one past the share, one whose
 * names repeat a name, one with a page at the index its size ends at.  With
 * the reserve empty the step answers short for the first fill's cells alone,
 * every place none; given that page, every place is answered once and the
 * edge's copies less its frees are the one word the core keeps.
 */
static void
fills(void)
{
	static dom_t a;
	uint32_t o, e;
	uint64_t g, gw, op, wold, dropped;
	int32_t s;
	erx_file_carry_t c;
	erx_file_reply_t out;
	erx_file_effects_t fx;
	erx_file_given_t word;
	erx_file_fill_t f[4];
	erx_file_offer_t of = { .nfills = 4, .fills = f };
	msg_t m;

	names_made();
	CHECK(erx_file_owner_start(core, SHAPE(64 * 1024, 0), &o), "no owner row");
	dom_up(&a, 1);
	g = grant_new(o, 1, ERX_FILE_RW, ROOT_TOP, gw = give());
	op = open_now(&a, GRANT(g, "dir", "y"), ERX_FILE_ACCESS_NONE, &s);
	m = rename_open_msg(op, GRANT(g, "dir"), "z");
	CHECK(send(&a, &m, &c, &e) == 0, "a rename_open did not reach the owner");
	wold = c.word[1];
	word = (erx_file_given_t){ .word = edge_give() };
	f[0] = dir_fill(10, 0, 3);
	f[1] = file_fill(11, 40 * 4096, 0, 40);
	f[2] = dir_fill(12, 100, 12);
	f[2].names = (erx_file_fill_name_t[12]){ 0 };
	memcpy((void *)f[2].names, &fill_names[100], 12 * sizeof(erx_file_fill_name_t));
	((erx_file_fill_name_t *)f[2].names)[6] = fill_names[105];
	f[3] = file_fill(13, 10 * 4096, 0, 11);
	dropped = erx_file_dropped(core);
	fx = offer_reply(&c, 0, &word, &of);
	CHECK(!fx.ok && fx.lack == 1 && fx.spare.first == NULL && erx_file_dropped(core) == dropped,
	    "a reserve short of the first fill's cell page answered ok %d lack %u", fx.ok, fx.lack);
	places_unanswered(&of, &word);
	reserve_give(fx.lack);
	fx = offer_reply(&c, 0, &word, &of);
	CHECK(fx.ok && fx.lack == 0 && fx.ring != 0, "the reply given its page was not answered");
	CHECK(word.back.kind == ERX_FILE_BACK_FREE && word.back.word == wold,
	    "the rename_open's place did not answer the word it displaced, free");
	edge_answer(&word);
	fill_taken(&f[0]);
	fills_not_taken_from(&of, 1);
	/*
	 * The call handed in 56 words and let 55 go, one of them the open's old
	 * word: the rows keep the grant's, the new one and the first fill's open.
	 */
	CHECK(edge_copied == 56 && edge_let_go == 55, "the edge copied %llu words and let %llu go",
	    (unsigned long long)edge_copied, (unsigned long long)edge_let_go);
	for (uint64_t w = 1; w < words_next; w++)
		CHECK((ledger[w] == 1) == (w == gw || w == word.word || w == f[0].open.word), "word %llu held %u",
		    (unsigned long long)w, ledger[w]);
	(void)client_status(&a, e, &out);
	fills_free(&of);
	printf("ok fills\n");
}

/*
 * The short half of "A reply's fills meet the reserve": with the reserve
 * empty, a reply that fills a directory of 2,000 names and a file of 40 pages
 * answers short with the pages their cells need and changes nothing, the
 * record still in flight; given them it is answered, and the pages past the
 * keep go back, zeroed, at the step's end.  A fill larger than the share asks
 * for no pages; ten fills of half the share each ask for two fills' cells.
 */
static void
meets(void)
{
	static dom_t a;
	const uint64_t share = 1024 * 1024;
	uint32_t o, e;
	uint64_t g, dropped;
	erx_file_carry_t c;
	erx_file_reply_t out;
	erx_file_effects_t fx;
	erx_file_fill_t f[10];
	erx_file_offer_t of = { .nfills = 2, .fills = f };
	msg_t m;

	names_made();
	fill_opens = false;
	CHECK(erx_file_owner_start(core, SHAPE(share, 0), &o), "no owner row");
	dom_up(&a, 1);
	g = grant_new(o, 1, ERX_FILE_RW, ROOT_TOP, give());
	m = getattr_msg(GRANT(g, "f"));
	CHECK(send(&a, &m, &c, &e) == 0, "a getattr did not reach the owner");
	f[0] = dir_fill(20, 0, 2000);
	f[1] = file_fill(21, 40 * 4096, 0, 40);
	dropped = erx_file_dropped(core);
	fx = offer_reply(&c, ENOENT, NULL, &of);
	CHECK(!fx.ok && fx.lack == 204 && erx_file_dropped(core) == dropped,
	    "2,040 cells asked for %u pages, not 204", fx.lack);
	places_unanswered(&of, NULL);
	reserve_give(fx.lack);
	fx = offer_reply(&c, ENOENT, NULL, &of);
	CHECK(fx.ok && fx.lack == 0, "the reply given its pages was not answered");
	CHECK(spare_back(fx.spare) == 204 - ERX_FILE_KEEP && core->reserve.count == ERX_FILE_KEEP,
	    "the pages past the keep did not go back at the step's end");
	fills_not_taken(&of);
	fills_free(&of);
	(void)client_status(&a, e, &out);

	/* A fill larger than the share asks for no pages. */
	CHECK(send(&a, &m, &c, &e) == 0, "a getattr did not reach the owner");
	of.nfills = 1;
	f[0] = file_fill(22, 300 * 4096, 0, 300);
	fx = offer_reply(&c, ENOENT, NULL, &of);
	CHECK(fx.ok && fx.lack == 0, "a fill past the share asked for %u pages", fx.lack);
	fills_not_taken(&of);
	fills_free(&of);
	(void)client_status(&a, e, &out);

	/* Ten fills of half the share each: two fit, 232 cells, 24 pages, six past the keep's 18. */
	CHECK(send(&a, &m, &c, &e) == 0, "a getattr did not reach the owner");
	of.nfills = 10;
	for (uint32_t i = 0; i < 10; i++)
		f[i] = file_fill(30 + i, 116 * 4096, 0, 116);
	fx = offer_reply(&c, ENOENT, NULL, &of);
	CHECK(!fx.ok && fx.lack == 24 - ERX_FILE_KEEP, "ten half-share fills lacked %u pages, not two fills' 6", fx.lack);
	places_unanswered(&of, NULL);
	reserve_give(fx.lack);
	fx = offer_reply(&c, ENOENT, NULL, &of);
	CHECK(fx.ok && fx.lack == 0 && spare_back(fx.spare) == 6, "the reply given its pages was not answered");
	fills_not_taken(&of);
	fills_free(&of);
	(void)client_status(&a, e, &out);
	CHECK(edge_copied == edge_let_go, "an offer's word did not come back");
	spare_back(erx_file_reserve_end(&core->reserve));
	printf("ok meets\n");
}

/* The live owner whose number is id. */
static owner_t *
owner_of(uint32_t id)
{
	for (uint32_t i = 0; i < core->owners; i++)
		if (core->owner[i].live && core->owner[i].id == id)
			return (&core->owner[i]);
	CHECK(false, "no owner %u", id);
	return (NULL);
}

/* Owner o's live row of path, by its list by use. */
static node_row_t *
row_of(const owner_t *o, uint64_t path)
{
	for (uint32_t n = o->use_head; n != ROW_NONE; n = core->node[n].use_next)
		if (core->node[n].path == path)
			return (&core->node[n]);
	return (NULL);
}

/* A getattr record handed to the owner of grant g, its carry in c. */
static void
handed(dom_t *a, uint64_t g, erx_file_carry_t *c, uint32_t *e)
{
	msg_t m = getattr_msg(GRANT(g, "f"));

	CHECK(send(a, &m, c, e) == 0, "a getattr did not reach the owner");
}

/*
 * "A fill is checked whole" (its taken case), "A reply's fills meet the
 * reserve" whole, "Dropped pages leave by their owner's list" and "An owner
 * word comes back once" for pages: fills are taken into rows, names and
 * pages, each charged to the share; a fill whose attributes name another
 * path, or a fill of a row the owner holds that carries a new open, is not
 * taken; a report empties the rows it names before the reply is published,
 * a row with a core open on it emptied and kept; each dropped page counts in
 * the share until erx_file_next hands its word back free, once; and at the
 * owner's end every page left goes the same way before its slot is reused.
 */
static void
installs(void)
{
	static dom_t a;
	const uint64_t price = 100, row = ERX_FILE_FILL_CELL + price, page = ERX_FILE_FILL_CELL + ERX_FILE_FILL_PAGE;
	uint32_t ow, e, nring;
	uint64_t g, charged, ring[1];
	erx_file_carry_t c;
	erx_file_reply_t out;
	erx_file_effects_t fx;
	erx_file_fill_t f[6];
	erx_file_offer_t of = { .nfills = 6, .fills = f };
	uint64_t reported_paths[1];
	owner_t *o;
	node_row_t *nr;

	names_made();
	CHECK(erx_file_owner_start(core, SHAPE(64 * 1024, price), &ow), "no owner row");
	o = owner_of(ow);
	dom_up(&a, 1);
	g = grant_new(ow, 1, ERX_FILE_RW, ROOT_TOP, give());
	reserve_give(4);

	handed(&a, g, &c, &e);
	f[0] = dir_fill(10, 0, 3);
	f[1] = file_fill(11, 2 * 4096, 0, 2);
	f[2] = file_fill(12, 4096, 0, 1);
	f[2].attr.qid.e2 = 13;
	f[3] = dir_fill(14, 0, 1);
	f[3].access = ERX_FILE_FILL_READ;
	/* A name of 256 bytes, and a directory with a page. */
	f[4] = dir_fill(15, 0, 1);
	f[4].names = &(erx_file_fill_name_t){ .bytes = (const uint8_t *)name_text, .len = ERX_FILE_FILL_NAME_MAX + 1 };
	f[5] = file_fill(16, 4096, 0, 1);
	f[5].attr.mode = ERX_P9_S_IFDIR | 0755;
	f[5].access = ERX_FILE_FILL_NONE;
	fx = offer_reply(&c, ENOENT, NULL, &of);
	CHECK(fx.ok, "the reply with its fills was not answered");
	fill_taken(&f[0]);
	fill_taken(&f[1]);
	fills_not_taken_from(&of, 2);
	CHECK(o->charged == 2 * row + 3 * ERX_FILE_FILL_CELL + 2 * page, "the fills charged %llu",
	    (unsigned long long)o->charged);
	CHECK((nr = row_of(o, 10)) != NULL && nr->filled && nr->complete && nr->names != NULL && nr->pages == NULL,
	    "the directory's row does not hold its names");
	CHECK((nr = row_of(o, 11)) != NULL && nr->filled && nr->pages != NULL && o->pages_head != NULL,
	    "the file's row does not hold its pages");
	CHECK(row_of(o, 12) == NULL && row_of(o, 13) == NULL && row_of(o, 14) == NULL && row_of(o, 15) == NULL &&
	    row_of(o, 16) == NULL, "a fill not well formed made a row");
	(void)client_status(&a, e, &out);
	fills_free(&of);

	/* A fill of a node the owner holds with a new open is not taken, the row's values kept. */
	handed(&a, g, &c, &e);
	of.nfills = 1;
	f[0] = file_fill(11, 4096, 0, 1);
	fx = offer_reply(&c, ENOENT, NULL, &of);
	fills_not_taken(&of);
	CHECK(row_of(o, 11)->pages != NULL && row_of(o, 11)->attr.size == 2 * 4096, "a refused fill changed its row");
	(void)client_status(&a, e, &out);
	fills_free(&of);

	/*
	 * The report names both rows; the directory's has a core open on it and is
	 * emptied and kept, the file's ends and its two pages are dropped, the
	 * share still counting them.
	 */
	erx_file_node_hold(core, NAME((uint32_t)(row_of(o, 10) - core->node)), NODE_CORE_OPEN);
	handed(&a, g, &c, &e);
	of.nfills = 0;
	of.report = (erx_file_report_t){ .npaths = 2, .paths = (const uint64_t[]){ 10, 11 } };
	charged = o->charged;
	fx = offer_reply(&c, ENOENT, NULL, &of);
	CHECK(fx.ok && fx.port, "the reply with its report was not answered");
	CHECK((nr = row_of(o, 10)) != NULL && !nr->filled && nr->names == NULL, "a reported row kept its names");
	CHECK(row_of(o, 11) == NULL && o->pages_head == NULL && o->drop_head != NULL, "a reported file kept its pages");
	CHECK(o->charged == charged - 3 * ERX_FILE_FILL_CELL, "the report let charges go early: %llu of %llu",
	    (unsigned long long)o->charged, (unsigned long long)charged);
	(void)client_status(&a, e, &out);
	for (uint32_t i = 0; i < 2; i++) {
		charged = o->charged;
		CHECK(take_next(core, &c) && c.back.kind == ERX_FILE_BACK_FREE && c.owner == ow,
		    "a dropped page's word was not handed back free");
		CHECK(o->charged == charged - page, "a dropped page's charge did not leave with its word");
		owner_takes(&c);
	}
	CHECK(o->drop_head == NULL, "the dropped list is not empty");
	drain();
	CHECK(o->charged == row, "the ended row's charge stayed: %llu", (unsigned long long)o->charged);
	erx_file_node_let(core, NAME((uint32_t)(row_of(o, 10) - core->node)), NODE_CORE_OPEN);

	/* A whole report, then the owner's end with pages filled: every page word comes back once. */
	fill_opens = true;
	handed(&a, g, &c, &e);
	of.nfills = 1;
	of.report = (erx_file_report_t){ .whole = true };
	f[0] = file_fill(20, 3 * 4096, 0, 3);
	fx = offer_reply(&c, ENOENT, NULL, &of);
	CHECK(fx.ok && row_of(o, 20) == NULL && row_of(o, 10) == NULL, "a whole report left a row live");
	fill_taken(&f[0]);
	(void)client_status(&a, e, &out);
	fills_free(&of);
	drain();
	handed(&a, g, &c, &e);
	of.report = (erx_file_report_t){ .npaths = 1, .paths = reported_paths };
	reported_paths[0] = 99;
	f[0] = file_fill(21, 2 * 4096, 0, 2);
	fx = offer_reply(&c, ENOENT, NULL, &of);
	fill_taken(&f[0]);
	fills_free(&of);
	CHECK(owner_end(core, ow, ring, &nring, &port), "the owner's end refused");
	CHECK(o->drop_head != NULL && !o->live, "the ended owner's pages were not dropped");
	drain();
	CHECK(o->drop_head == NULL && o->cells.pages == NULL, "the ended owner's cells were kept");
	for (uint64_t w = 1; w < words_next; w++)
		if (ledger[w] == 1)
			ledger[w] = 3;
	holds_nothing();
	spare_back(erx_file_reserve_end(&core->reserve));
	printf("ok installs\n");
}

/* A record as a pointer to its own copy, for the calls below. */
#define	M(x)	((msg_t[1]){ x })

/*
 * Sends m from d and reads what the core did with it: true with its carry and
 * entry when it reached the owner, false with the core's own reply in *out,
 * the reply's tail in reply_bytes.
 */
static uint8_t reply_bytes[SLOT];

static bool
reaches(dom_t *d, const msg_t *m, erx_file_carry_t *carry, uint32_t *entry, erx_file_reply_t *out)
{
	static _Alignas(8) uint8_t slot[SLOT];
	static uint8_t copy[ERX_FILE_COPY_MAX];
	uint16_t op;
	uint32_t e = 0;

	memcpy(&op, m->head, 2);
	while (e < POS && !erx_file_lane_free(d->client, e))
		e++;
	CHECK(e < POS, "no free entry");
	memset(slot, 0, m->len + 1);
	memcpy(slot, m->tail, m->len);
	CHECK(erx_file_record_decode(ERX_FILE_OWNER, m->head, erx_file_ops[op].size, slot, m->len,
	    d->rcopy + (size_t)e * ERX_FILE_COPY_MAX, &d->rec[e]), "the driver's record %u does not decode", op);
	CHECK(erx_file_lane_send(d->client, e, &d->rec[e], slot), "the lane refused the send");
	*entry = e;
	if (lane_stepped(d->label, e, carry) == LANE_CARRY)
		return (true);
	CHECK(erx_file_lane_reply(d->client, e, &d->rec[e], reply_bytes, copy, out) == ERX_FILE_LANE_REPLIED,
	    "the core neither handed on nor answered op %u", op);
	return (false);
}

/* Sends m from d, which the core must answer itself: its status, its reply in *out. */
static int32_t
at_core(dom_t *d, const msg_t *m, erx_file_reply_t *out)
{
	erx_file_carry_t c;
	uint32_t e;

	CHECK(!reaches(d, m, &c, &e, out), "op %u reached the owner", c.op);
	return (out->status);
}

/* Sends m from d, which must reach the owner: its carry, the owner answering it ENOENT. */
static erx_file_carry_t
at_owner(dom_t *d, const msg_t *m)
{
	erx_file_carry_t c;
	erx_file_reply_t out;
	served_t done;
	uint32_t e;
	uint16_t op;

	memcpy(&op, m->head, 2);
	CHECK(reaches(d, m, &c, &e, &out), "op %u answered at the core, status %d", op, out.status);
	CHECK(answer_status(&c, ENOENT, &done), "the owner's answer was dropped");
	(void)client_status(d, e, &out);
	return (c);
}

static msg_t
read_msg(uint64_t open, uint64_t offset, uint32_t count)
{
	msg_t m = on_open(ERX_FILE_OP_READ, open);

	memcpy(m.head + OFF(read, offset), &offset, 8);
	memcpy(m.head + OFF(read, count), &count, 4);
	return (m);
}

/* The names of the tree the modes below fill: the root's "d", "f" and "g", and nothing in "d". */
static const erx_file_fill_name_t root_names[] = {
	{ .bytes = (const uint8_t *)"d", .len = 1, .type = ERX_P9_QTDIR, .path = 12 },
	{ .bytes = (const uint8_t *)"f", .len = 1, .path = 11 },
	{ .bytes = (const uint8_t *)"g", .len = 1, .path = 13 }
};

/*
 * The owner answers a getattr that reaches it, filling the root, complete,
 * "f" of 5,000 bytes with its first page, readable, "g", whose fill names no
 * access, and "d", complete and empty.
 */
static void
tree_filled(dom_t *a, uint64_t g)
{
	erx_file_fill_t f[4];
	erx_file_offer_t of = { .nfills = 4, .fills = f };
	erx_file_carry_t c;
	erx_file_reply_t out;
	uint32_t e;

	CHECK(reaches(a, M(getattr_msg(GRANT(g, "f"))), &c, &e, &out), "a getattr answered before any fill");
	f[0] = dir_fill(ROOT_TOP, 0, 3);
	f[0].names = root_names;
	f[1] = file_fill(11, 5000, 0, 1);
	f[2] = file_fill(13, 100, 0, 0);
	f[2].access = ERX_FILE_FILL_NONE;
	f[3] = dir_fill(12, 0, 0);
	CHECK(offer_reply(&c, ENOENT, NULL, &of).ok, "the reply with its fills was not answered");
	for (uint32_t i = 0; i < 4; i++)
		fill_taken(&f[i]);
	(void)client_status(a, e, &out);
	fills_free(&of);
}

static uint64_t
open_of(const erx_file_reply_t *out)
{
	uint64_t open;

	memcpy(&open, (const uint8_t *)out->head + offsetof(erx_file_open_reply_t, open), 8);
	return (open);
}

/*
 * The serving core answers from resident node rows ("The serving core holds
 * only its owner's states", the core's part, and "A core open rests on its
 * row's open", over a stand-in owner): getattr through complete names, a
 * first name they lack ENOENT, a read of resident pages and one past them at
 * the owner on the row's open, a core open for reading and one with no
 * access through no name, every open that writes, or names an access its
 * row's fill does not, at the owner; a report empties the row, so its next
 * getattr and read go to the owner while its core open keeps it, and the
 * core open's close ends at the core, its row's open closed after.  The
 * owner's charge is its recount, through a refill.
 */
static void
answers(void)
{
	static dom_t a;
	uint32_t ow, e;
	uint64_t g, open, none, rowword;
	erx_file_reply_t out;
	erx_file_carry_t c;
	erx_file_fill_t f[1];
	erx_file_offer_t of = { .nfills = 1, .fills = f };
	erx_file_getattr_reply_t attr;
	owner_t *o;

	memset(fill_page, 0x5a, sizeof(fill_page));
	CHECK(erx_file_owner_start(core, SHAPE(64 * 1024, 100), &ow), "no owner row");
	o = owner_of(ow);
	dom_up(&a, 1);
	g = grant_new(ow, 1, ERX_FILE_RW, ROOT_TOP, give());
	reserve_give(4);
	tree_filled(&a, g);
	CHECK(owner_charge_holds(core, o), "the fills' charge is not its recount");

	/* getattr and its lookups from resident rows. */
	CHECK(at_core(&a, M(getattr_msg(GRANT(g, "f"))), &out) == 0, "a resident getattr failed");
	memcpy(&attr, out.head, sizeof(attr) - sizeof(attr.dev));
	CHECK(attr.attr.size == 5000 && attr.attr.qid.e2 == 11, "the getattr answered another node's attributes");
	CHECK(at_core(&a, M(getattr_msg(GRANT(g, NULL))), &out) == 0, "the root's getattr failed");
	CHECK(at_core(&a, M(getattr_msg(GRANT(g, "x"))), &out) == ENOENT, "a name complete names lack");
	(void)at_owner(&a, M(getattr_msg(GRANT(g, "d", "x"))));

	/* A core open for reading, and its reads. */
	CHECK(at_core(&a, M(open_msg(GRANT(g, "f"), ERX_FILE_ACCESS_READ, 0)), &out) == 0, "a core open");
	open = open_of(&out);
	rowword = row_of(o, 11)->row.word;
	CHECK(at_core(&a, M(read_msg(open, 10, 16)), &out) == 0 && out.tail.span[0].len == 16 &&
	    bytes_are(&(erx_file_message_t){ 0 }, 0, 0, 0) && reply_bytes[out.tail.span[0].at] == 0x5a,
	    "a resident read");
	CHECK(at_core(&a, M(read_msg(open, 6000, 16)), &out) == 0 && out.tail.span[0].len == 0,
	    "a read past the size");
	c = at_owner(&a, M(read_msg(open, 4000, 200)));
	CHECK(c.nwords == 2 && c.word[1] == rowword, "a read past the resident pages went without its row's open");

	/* Every other open is the owner's. */
	(void)at_owner(&a, M(open_msg(GRANT(g, "f"), ERX_FILE_ACCESS_WRITE, 0)));
	(void)at_owner(&a, M(open_msg(GRANT(g, "f"), ERX_FILE_ACCESS_RDWR, 0)));
	(void)at_owner(&a, M(open_msg(GRANT(g, "f"), ERX_FILE_ACCESS_READ, ERX_FILE_OPEN_TRUNC)));
	(void)at_owner(&a, M(open_msg(GRANT(g, "x"), ERX_FILE_ACCESS_WRITE, ERX_FILE_OPEN_CREATE)));
	(void)at_owner(&a, M(open_msg(GRANT(g, "g"), ERX_FILE_ACCESS_READ, 0)));
	(void)at_owner(&a, M(open_msg(GRANT(g, "f"), ERX_FILE_ACCESS_NONE, 0)));
	(void)at_owner(&a, M(open_msg(GRANT(g, "f"), ERX_FILE_ACCESS_READ, ERX_FILE_OPEN_DIRECTORY)));
	CHECK(at_core(&a, M(open_msg(GRANT(g, NULL), ERX_FILE_ACCESS_NONE, 0)), &out) == 0, "a held root");
	none = open_of(&out);
	CHECK(at_core(&a, M(getattr_msg(AT(none, "f"))), &out) == 0, "a getattr from a core open");

	/* A refill of the file without an open: its new values replace the old, charged as recounted. */
	CHECK(reaches(&a, M(getattr_msg(GRANT(g, "d", "y"))), &c, &e, &out), "a walk past an empty name");
	fill_opens = false;
	f[0] = file_fill(11, 9000, 1, 2);
	CHECK(offer_reply(&c, ENOENT, NULL, &of).ok, "the refill's reply was not answered");
	fill_taken(&f[0]);
	(void)client_status(&a, e, &out);
	fills_free(&of);
	fill_opens = true;
	CHECK(row_of(o, 11)->attr.size == 9000 && owner_charge_holds(core, o), "the refill's charge is not its recount");
	drain();
	CHECK(owner_charge_holds(core, o), "the refill's dropped pages left the charge apart from its recount");

	/* A refill naming no access narrows what the core opens, though the row's open still reads. */
	CHECK(reaches(&a, M(getattr_msg(GRANT(g, "d", "w"))), &c, &e, &out), "a walk past an empty name");
	fill_opens = false;
	f[0] = file_fill(11, 9000, 1, 0);
	f[0].access = ERX_FILE_FILL_NONE;
	CHECK(offer_reply(&c, ENOENT, NULL, &of).ok, "the narrowing refill's reply was not answered");
	fill_taken(&f[0]);
	(void)client_status(&a, e, &out);
	fills_free(&of);
	fill_opens = true;
	drain();
	(void)at_owner(&a, M(open_msg(GRANT(g, "f"), ERX_FILE_ACCESS_READ, 0)));

	/* A report empties the row; its core open keeps it, and its records go to the owner. */
	CHECK(reaches(&a, M(getattr_msg(GRANT(g, "d", "z"))), &c, &e, &out), "a walk past an empty name");
	of.nfills = 0;
	of.report = (erx_file_report_t){ .npaths = 1, .paths = (const uint64_t[]){ 11 } };
	CHECK(offer_reply(&c, ENOENT, NULL, &of).ok, "the report's reply was not answered");
	(void)client_status(&a, e, &out);
	CHECK(row_of(o, 11) != NULL && !row_of(o, 11)->filled, "the reported row was not emptied and kept");
	/* Its dropped page goes back first. */
	drain();
	(void)at_owner(&a, M(getattr_msg(GRANT(g, "f"))));
	c = at_owner(&a, M(read_msg(open, 10, 16)));
	CHECK(c.word[1] == rowword, "a read on the emptied row went without its row's open");
	drain();
	CHECK(at_core(&a, M(on_open(ERX_FILE_OP_CLOSE, open)), &out) == 0, "a core open's close");
	CHECK(row_of(o, 11) == NULL, "the emptied row outlived its last core open");
	drain();
	CHECK(at_core(&a, M(on_open(ERX_FILE_OP_CLOSE, none)), &out) == 0, "the held root's close");
	CHECK(owner_charge_holds(core, o), "the charge is not its recount");
	printf("ok answers\n");
}

/*
 * FAT fills no names: an owner whose shape says its tree fills none has a
 * complete directory's fill refused and its attributes alone taken, so every
 * lookup reaches it, while a getattr and an open with no access of the root
 * itself are answered at the core.
 */
static void
nonames(void)
{
	static dom_t a;
	uint32_t ow, e;
	uint64_t g;
	erx_file_reply_t out;
	erx_file_carry_t c;
	erx_file_fill_t f[2];
	erx_file_offer_t of = { .nfills = 2, .fills = f };

	CHECK(erx_file_owner_start(core, &(erx_file_owner_shape_t){ .share = 64 * 1024, .names = false }, &ow),
	    "no owner row");
	dom_up(&a, 1);
	g = grant_new(ow, 1, ERX_FILE_RW, ROOT_TOP, give());
	reserve_give(2);
	CHECK(reaches(&a, M(getattr_msg(GRANT(g, NULL))), &c, &e, &out), "a getattr answered before a fill");
	f[0] = dir_fill(12, 0, 0);
	f[0].complete = false;
	f[1] = dir_fill(ROOT_TOP, 0, 3);
	f[1].names = root_names;
	CHECK(offer_reply(&c, ENOENT, NULL, &of).ok, "the reply was not answered");
	fill_taken(&f[0]);
	fills_not_taken_from(&of, 1);
	(void)client_status(&a, e, &out);
	CHECK(reaches(&a, M(getattr_msg(GRANT(g, NULL))), &c, &e, &out), "the root's fill was taken");
	f[0] = dir_fill(ROOT_TOP, 0, 0);
	f[0].complete = false;
	of.nfills = 1;
	CHECK(offer_reply(&c, ENOENT, NULL, &of).ok, "the reply was not answered");
	fill_taken(&f[0]);
	(void)client_status(&a, e, &out);
	CHECK(at_core(&a, M(getattr_msg(GRANT(g, NULL))), &out) == 0, "the root's attributes");
	(void)at_owner(&a, M(getattr_msg(GRANT(g, "x"))));
	CHECK(at_core(&a, M(open_msg(GRANT(g, NULL), ERX_FILE_ACCESS_NONE, 0)), &out) == 0, "a held root");
	printf("ok nonames\n");
}

/*
 * The lane's publish, which the "reportfirst" build calls from
 * erx_file_lane_answer before it publishes: a reply published while the
 * watched path's row still holds values its report empties fails.
 */
static uint64_t watched = UINT64_MAX;

void	driver_published(void);

void
driver_published(void)
{
	node_row_t *nr;

	if (watched == UINT64_MAX)
		return;
	nr = row_of(owner_of(core->owner[0].id), watched);
	CHECK(nr == NULL || !nr->filled, "a reply was published before its report was applied");
}

/* "The serving core holds only its owner's states": the change report is applied before the reply leaves. */
static void
reportfirst(void)
{
	static dom_t a;
	uint32_t ow, e;
	uint64_t g;
	erx_file_reply_t out;
	erx_file_carry_t c;
	erx_file_offer_t of = { .report = { .npaths = 1, .paths = (const uint64_t[]){ 11 } } };

	CHECK(erx_file_owner_start(core, SHAPE(64 * 1024, 0), &ow), "no owner row");
	dom_up(&a, 1);
	g = grant_new(ow, 1, ERX_FILE_RW, ROOT_TOP, give());
	reserve_give(4);
	tree_filled(&a, g);
	CHECK(reaches(&a, M(getattr_msg(GRANT(g, "d", "x"))), &c, &e, &out), "a walk past an empty name");
	watched = 11;
	CHECK(offer_reply(&c, ENOENT, NULL, &of).ok, "the report's reply was not answered");
	watched = UINT64_MAX;
	(void)client_status(&a, e, &out);
	drain();
	(void)at_owner(&a, M(getattr_msg(GRANT(g, "f"))));
	printf("ok reportfirst\n");
}

/*
 * An owner's end with a core open on a row a report emptied: the core open
 * goes, its row's open and every other row's word come back once, and every
 * row is free after.
 */
static void
ownerend(void)
{
	static dom_t a;
	uint32_t ow, e, nring;
	uint64_t g, ring[1];
	erx_file_reply_t out;
	erx_file_carry_t c;
	erx_file_offer_t of = { .report = { .npaths = 1, .paths = (const uint64_t[]){ 11 } } };

	CHECK(erx_file_owner_start(core, SHAPE(64 * 1024, 0), &ow), "no owner row");
	dom_up(&a, 1);
	g = grant_new(ow, 1, ERX_FILE_RW, ROOT_TOP, give());
	reserve_give(4);
	tree_filled(&a, g);
	CHECK(at_core(&a, M(open_msg(GRANT(g, "f"), ERX_FILE_ACCESS_READ, 0)), &out) == 0, "a core open");
	CHECK(reaches(&a, M(getattr_msg(GRANT(g, "d", "x"))), &c, &e, &out), "a walk past an empty name");
	CHECK(offer_reply(&c, ENOENT, NULL, &of).ok, "the report's reply was not answered");
	(void)client_status(&a, e, &out);
	drain();
	CHECK(owner_end(core, ow, ring, &nring, &port), "the owner's end refused");
	drain();
	for (uint32_t n = 0; n < core->node_fresh; n++)
		CHECK(core->node[n].row.state == ROW_FREE, "node row %u in state %u after its owner's end", n,
		    core->node[n].row.state);
	CHECK(core->queue_head == QUEUE_NONE, "the queue is not empty");
	printf("ok ownerend\n");
}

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
	uint8_t		page_use[8];		/* resident pages, file << 4 | index, least recently used first */
	uint32_t	npage_use;
	uint32_t	dropped;		/* dropped pages whose words the port has not taken */
} model_t;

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
		list_out(m->page_use, &m->npage_use, (uint8_t)(i << 4 | p));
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
			m->pages[p >> 4] &= (uint8_t)~(1u << (p & 15));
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
		m->page_use[m->npage_use++] = (uint8_t)(i << 4 | p);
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
static dom_t mdom;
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

/* The core's state of the owner is the model's: rows, values, holds, both orders by use, the dropped list, the charge. */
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
		CHECK(k < mstate.npage_use && core->node[p->node].path == model_path[mstate.page_use[k] >> 4] &&
		    p->index == (mstate.page_use[k] & 15u), "%s: page %u by use is not the model's", mseq, k);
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
	erx_file_effects_t fx;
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
	while (!(fx = offer_reply(&c, ENOENT, NULL, &of)).ok && fx.lack != 0)
		reserve_give(fx.lack);
	CHECK(fx.ok, "%s: the owner's reply was not answered", mseq);
	watched = UINT64_MAX;
	edge_answer(&f[0].open);
	for (uint32_t p = 0; p < f[0].npages; p++)
		edge_answer(&f[0].pages[p].word);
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

/* A read of file i's first bytes through its core open: at the core when its first page is resident, else the owner's. */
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
		list_last(mstate.page_use, &mstate.npage_use, (uint8_t)(i << 4));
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
	bool ok = release_row(core, mowner, &done);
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

/*
 * A refill lets its row's old values go before it is reckoned: a held
 * directory whose names fill its owner's share takes a refill of as many
 * others at once, since names leave with no word to wait for, and the charge
 * is the share again, never past it.
 */
static void
refill(void)
{
	static dom_t a;
	const uint64_t share = ERX_FILE_FILL_CELL + 4 * ERX_FILE_FILL_CELL;
	uint32_t o, e;
	uint64_t g, other, held;
	erx_file_carry_t c;
	erx_file_reply_t out;
	erx_file_effects_t fx;
	erx_file_fill_t f[1];
	erx_file_offer_t of = { .nfills = 1, .fills = f };

	names_made();
	CHECK(erx_file_owner_start(core, SHAPE(share, 0), &o), "no owner row");
	dom_up(&a, 1);
	g = grant_new(o, 1, ERX_FILE_RW, 20, give());
	other = grant_new(o, 1, ERX_FILE_RW, ROOT_TOP, give());
	CHECK(reaches(&a, M(getattr_msg(GRANT(g, "x"))), &c, &e, &out), "a walk in an empty root");
	f[0] = dir_fill(20, 0, 4);
	while (!(fx = offer_reply(&c, ENOENT, NULL, &of)).ok && fx.lack != 0)
		reserve_give(fx.lack);
	CHECK(fx.ok, "the fill's reply was not answered");
	fill_taken(&f[0]);
	(void)client_status(&a, e, &out);
	CHECK(row_of(owner_of(o), 20)->complete && owner_of(o)->charged == share, "the directory does not fill the share");
	CHECK(at_core(&a, M(open_msg(GRANT(g, NULL), ERX_FILE_ACCESS_NONE, 0)), &out) == 0, "a held directory");
	held = open_of(&out);

	/* The refill, on a record of the owner's other grant, which says nothing of the directory. */
	CHECK(reaches(&a, M(getattr_msg(GRANT(other, "f"))), &c, &e, &out), "a getattr in the other grant");
	fill_opens = false;
	f[0] = dir_fill(20, 4, 4);
	fill_opens = true;
	while (!(fx = offer_reply(&c, ENOENT, NULL, &of)).ok && fx.lack != 0)
		reserve_give(fx.lack);
	CHECK(fx.ok, "the refill's reply was not answered");
	fill_taken(&f[0]);
	(void)client_status(&a, e, &out);
	CHECK(row_of(owner_of(o), 20)->complete && owner_of(o)->charged == share && owner_charge_holds(core, owner_of(o)),
	    "a held directory's refill was refused for the names it replaces");
	CHECK(at_core(&a, M(getattr_msg(GRANT(g, "n00000"))), &out) == ENOENT, "a name the refill replaced is still known");

	CHECK(at_core(&a, M(on_open(ERX_FILE_OP_CLOSE, held)), &out) == 0, "the held directory's close");
	printf("ok refill\n");
}

static const erx_file_shape_t msh = { .lanes = 1, .owners = 1, .grants = 2, .nodes = 4,
    .label_end = UINT64_C(1) << 40 };
static void *mmem;

/* A new core and owner of share mshare, its grants at A and B, for the sequence in mseq. */
static void
model_begin(void)
{
	for (uint64_t w = 1; w < words_next; w++)
		ledger[w] = 0;
	words_next = 1;
	memset(mmem, 0, erx_file_core_size(&msh));
	CHECK((core = erx_file_core_init(mmem, &msh)) != NULL, "the core refused its shape");
	dom_lanes(&mdom);
	CHECK(erx_file_owner_start(core, SHAPE(mshare, MODEL_PRICE), &mowner), "no owner row");
	mgrant[0] = grant_new(mowner, 1, ERX_FILE_RW, model_path[0], give());
	mgrant[1] = grant_new(mowner, 1, ERX_FILE_RW, model_path[1], give());
	reserve_give(2);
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
	CHECK(owner_end(core, mowner, ring, &nring, &port), "%s: the owner's end refused", mseq);
	(void)drain();
	all_back();
	spare_back(erx_file_reserve_end(&core->reserve));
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

static void
model(void)
{
	uint64_t total = 1;

	CHECK(posix_memalign(&mmem, 64, erx_file_core_size(&msh)) == 0, "no memory");
	dom_up(&mdom, 1);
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

int
main(int argc, char **argv)
{
	static const struct {
		const char	*name;
		void		(*run)(void);
	} modes[] = { { "grants", grants }, { "owners", owners }, { "bounded", bounded }, { "words", words },
	    { "outlives", outlives }, { "exdev", exdev }, { "later", later }, { "moves", moves },
	    { "generations", generations }, { "lanes", lanes }, { "labels", labels }, { "qids", qids },
	    { "rows", rows }, { "orphans", orphans }, { "rings", rings }, { "ending", ending }, { "table", table },
	    { "triggers", triggers }, { "release", release }, { "nodewords", nodewords },
	    { "names", names }, { "lanecancel", lanecancel },
	    { "takes", takes }, { "lanedown", lanedown },
	    { "ownerlane", ownerlane }, { "fills", fills }, { "meets", meets }, { "installs", installs },
	    { "answers", answers }, { "nonames", nonames }, { "reportfirst", reportfirst },
	    { "ownerend", ownerend }, { "refill", refill }, { "model", model } };

	CHECK(argc == 2, "usage: %s MODE", argv[0]);
	for (size_t i = 0; i < sizeof(modes) / sizeof(modes[0]); i++) {
		if (strcmp(argv[1], modes[i].name) != 0)
			continue;
		core_new();
		modes[i].run();
		return (0);
	}
	CHECK(false, "no mode %s", argv[1]);
}

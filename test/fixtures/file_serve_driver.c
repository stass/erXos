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
#include "file_serve_msgs.h"

#define	POS		ERX_FILE_LANE_POSITIONS
#define	SLOT		ERX_PROG_DATA_SLOT_BYTES
#define	OPENS		ERX_FILE_GRANT_OPENS
#define	WORDS		40000u
#define	ROOT_TOP	100u
#define	ROOT_SUB	200u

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
	uint8_t			*rcopy, *sbytes, *scopy;
} dom_t;

static erx_file_core_t *core;
/* The ledger of words: 0 never given, 1 held by a row, 2 clunked by the owner, 3 freed by the edge unseen. */
static uint8_t ledger[WORDS];
static uint64_t words_next = 1;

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
core_new(void)
{
	erx_file_shape_t sh = { .lanes = 4, .owners = 4, .grants = 16, .label_end = UINT64_C(1) << 40 };
	void *mem;

	CHECK(posix_memalign(&mem, 64, erx_file_core_size(&sh)) == 0, "no memory");
	memset(mem, 0, erx_file_core_size(&sh));
	core = erx_file_core_init(mem, &sh);
	CHECK(core != NULL, "the core refused its shape");
}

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
	d->sbytes = malloc((size_t)POS * SLOT);
	d->scopy = malloc((size_t)POS * ERX_FILE_COPY_MAX);
	CHECK(d->ccells && d->scells && d->cslots && d->sslots && d->rcopy && d->sbytes && d->scopy, "no memory");
	memset(d->ccells, 0, POS * sizeof(erx_file_cell_t));
	memset(d->scells, 0, POS * sizeof(erx_file_cell_t));
	d->cl = (erx_file_area_t){ .cells = d->ccells, .slots = d->cslots, .nslots = POS };
	d->sl = (erx_file_area_t){ .cells = d->scells, .slots = d->sslots, .nslots = POS };
	d->client = erx_file_lane_client_init(d->cmem, &d->cl, &d->sl);
	d->server = erx_file_lane_server_init(d->smem, &d->sl, &d->cl);
	CHECK(d->client != NULL && d->server != NULL, "the lane ends refused their lanes");
	CHECK(erx_file_lane_up(core, d->server, domain, &d->label), "no lane index");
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
	switch (erx_file_lane_step(core, d->label, e, d->sbytes + (size_t)e * SLOT, d->scopy + (size_t)e *
	    ERX_FILE_COPY_MAX, &d->srec[e], carry)) {
	case ERX_FILE_LANE_THEN_CARRY:
		CHECK(carry->record == &d->srec[e], "the carry is not the record taken");
		return (0);
	case ERX_FILE_LANE_THEN_NOTHING:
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
	static uint8_t bytes[SLOT], copy[ERX_FILE_COPY_MAX];

	CHECK(erx_file_lane_reply(d->client, e, &d->rec[e], bytes, copy, out) == ERX_FILE_LANE_REPLIED,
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
		CHECK(c->op == ERX_FILE_OP_CLOSE && c->back.word == c->word[c->end == ERX_FILE_END_GRANT ? 0 : 1],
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
answer_status(const erx_file_carry_t *c, int32_t status, erx_file_served_t *done)
{
	static _Alignas(8) uint8_t h[8], slot[8];
	static uint8_t copy[ERX_FILE_COPY_MAX];
	erx_file_reply_t out;

	memset(h, 0, sizeof(h));
	memcpy(h, &status, 4);
	return (erx_file_serve_reply(core, c->owner, c->tag, c->op, h, sizeof(h), slot, 0, NULL, &out, copy, done));
}

/* The stand-in owner answers an open or a held mkdir ok with a new word, its qids those of places names, or start's. */
static bool
answer_made(const erx_file_carry_t *c, uint32_t names, bool dir, uint64_t word, erx_file_served_t *done)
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
		return (erx_file_serve_reply(core, c->owner, c->tag, c->op, h, sizeof(r), slot, 0, &word, &out, copy, done));
	}
	memcpy(h + offsetof(erx_file_open_reply_t, qids), &bytes, 4);
	return (erx_file_serve_reply(core, c->owner, c->tag, c->op, h, sizeof(erx_file_open_reply_t), slot, bytes, &word,
	    &out, copy, done));
}

/* Opens through place p from d at its owner, answered at once: the open's number, or 0 with *status. */
static uint64_t
open_now(dom_t *d, place_t p, uint8_t access, int32_t *status)
{
	erx_file_carry_t c;
	erx_file_reply_t out;
	erx_file_served_t done;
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
	erx_file_served_t done;
	uint32_t n = 0;

	while (erx_file_next(core, &c)) {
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
	erx_file_served_t done;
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
	erx_file_served_t done;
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

	CHECK(erx_file_owner_start(core, &o), "no owner row");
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
	erx_file_served_t done;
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
	CHECK(erx_file_revoke(core, o, sub) == 0, "the narrower grant not taken back");
	CHECK(drain() == 2, "taking a grant back did not end its open and then the grant");
	m = on_open(ERX_FILE_OP_READ, gone);
	CHECK(call(&a, &m, 0, NULL) == EBADF, "an open of a taken-back grant still reads");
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
	CHECK(call(&b, &m, 0, NULL) == EBADF, "another domain's open reached its owner");
	CHECK(close_now(&a, keep) == 0, "the kept open did not close");
	printf("ok grants\n");
}

/*
 * Two owners in one runtime, the first restarting: its words come back free,
 * its grants' numbers answer EACCES, and its open answers EIO until closed.
 */
static void
owners(void)
{
	static dom_t a, b;
	uint32_t o1 = owner_new(), o2 = owner_new(), o3;
	uint64_t w1 = give(), w2 = give(), g1, g2, g3, kept;
	erx_file_carry_t c;
	uint32_t e;
	int32_t s;
	msg_t m;

	dom_up(&a, 1);
	dom_up(&b, 2);
	g1 = grant_new(o1, 1, ERX_FILE_RW, ROOT_TOP, w1);
	g2 = grant_new(o2, 2, ERX_FILE_RO, ROOT_SUB, w2);
	CHECK(g1 != g2, "two owners drew the same number");
	m = getattr_msg(GRANT(g1, NULL));
	CHECK(send(&a, &m, &c, &e) == 0 && c.owner == o1 && c.word[0] == w1, "the first grant reached another owner");
	CHECK(answer_status(&c, ENOENT, &(erx_file_served_t){ 0 }), "dropped");
	m = getattr_msg(GRANT(g2, NULL));
	CHECK(send(&b, &m, &c, &e) == 0 && c.owner == o2 && c.word[0] == w2, "the second grant reached another owner");
	CHECK(!erx_file_serve_reply(core, o1, c.tag, c.op, &(int64_t){ ENOENT }, 8, NULL, 0, NULL, &(erx_file_reply_t){ 0 },
	    (uint8_t[16]){ 0 }, &(erx_file_served_t){ 0 }), "an owner answered another owner's record");
	CHECK(answer_status(&c, ENOENT, &(erx_file_served_t){ 0 }), "dropped");
	kept = open_now(&a, GRANT(g1, "k"), ERX_FILE_ACCESS_READ, &s);
	CHECK(s == 0, "an open through the first owner: %d", s);
	CHECK(erx_file_owner_end(core, o1), "the first owner did not end");
	CHECK(drain() == 2, "the ended owner's grant and open words did not come back free");
	o3 = owner_new();
	CHECK(o3 != o1, "a restarted owner took its old number");
	g3 = grant_new(o3, 1, ERX_FILE_RW, ROOT_TOP, give());
	CHECK(g3 != g1 && g3 != g2, "a new grant took an old number");
	m = getattr_msg(GRANT(g1, NULL));
	CHECK(call(&a, &m, 0, NULL) == EACCES, "an ended owner's number still reaches a row");
	m = on_open(ERX_FILE_OP_READ, kept);
	CHECK(call(&a, &m, 0, NULL) == EIO, "an ended owner's open does not answer EIO");
	CHECK(close_now(&a, kept) == 0, "an ended owner's open does not close");
	m = on_open(ERX_FILE_OP_READ, kept);
	CHECK(call(&a, &m, 0, NULL) == EBADF, "a closed open of an ended owner still answers");
	m = getattr_msg(GRANT(g2, NULL));
	CHECK(send(&b, &m, &c, &e) == 0 && c.owner == o2 && c.word[0] == w2, "the second owner's grant changed");
	(void)answer_status(&c, 0, &(erx_file_served_t){ 0 });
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
	uint64_t g, gb, g2, o1, o2, o3, o5, o6, o7, w, wold;
	erx_file_carry_t c, cr, cl, crn, cl5, taken;
	erx_file_served_t done;
	erx_file_reply_t out;
	uint32_t e, er, ecl, ern, ecl5;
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
	CHECK(erx_file_serve_reply(core, c.owner, c.tag, c.op, &(int64_t){ 0 }, 8, NULL, 0, &w, &out,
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
	CHECK(erx_file_serve_reply(core, crn.owner, crn.tag, crn.op, &(int64_t){ 0 }, 8, NULL, 0, &w, &out,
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
	CHECK(erx_file_revoke(core, o, g) == 0, "the grant was not taken back");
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
	CHECK(erx_file_lane_down(core, b.label), "the lane did not end");
	CHECK(drain() == 1, "the lane's end did not end its domain's open");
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
	CHECK(erx_file_revoke(core, o, g) == 0, "the grant was not taken back");
	CHECK(erx_file_next(core, &taken) && taken.end == ERX_FILE_END_OPEN, "no end record");
	owner_takes(&taken);
	CHECK(erx_file_owner_end(core, o), "the owner did not end");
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
	erx_file_served_t done;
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
			CHECK(erx_file_lane_down(core, a.label), "no lane end");
		else
			CHECK(erx_file_revoke(core, o, g) == 0, "no revoke");
		/* The owner runs what it was handed first: the getattr walks from a root it still holds. */
		CHECK(ledger[wg] == 1, "the root was let go before the getattr ran");
		CHECK(answer_status(&ga, ENOENT, &done) && answer_status(&held, EIO, &done), "dropped");
		CHECK(erx_file_next(core, &c) && c.end == ERX_FILE_END_OPEN, "the open's end record did not come first");
		CHECK(!erx_file_next(core, &(erx_file_carry_t){ 0 }), "the grant's end record came before its open's close");
		CHECK(ledger[wg] == 1, "the root was let go while an open lives");
		owner_takes(&c);
		CHECK(answer_status(&c, 0, &done), "dropped");
		CHECK(erx_file_next(core, &c) && c.end == ERX_FILE_END_GRANT, "no grant end record after its last open");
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
	(void)answer_status(&c, 0, &(erx_file_served_t){ 0 });
	m = link_msg(GRANT(g1, "a"), GRANT(g1, NULL), "b");
	CHECK(call(&a, &m, 0, NULL) == 0, "a link in one grant");
	printf("ok exdev\n");
}

/* A later place passes its own check first: a closed open is EBADF, a revoked grant EACCES, another grant's EXDEV. */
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
	CHECK(erx_file_revoke(core, o, gone) == 0 && drain() == 1, "a revoke");
	m = rename_msg(GRANT(g1, NULL), "a", AT(closed, NULL), "b");
	CHECK(call(&a, &m, 0, NULL) == EBADF, "a rename to a closed open of its own grant is not EBADF");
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
	erx_file_served_t done;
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
	CHECK(erx_file_serve_reply(core, c.owner, c.tag, c.op, &(int64_t){ 0 }, 8, NULL, 0, &after, &out,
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
	CHECK(erx_file_revoke(core, o, g) == 0 && drain() == 2, "a revoke");
	g = grant_new(o, 1, ERX_FILE_RW, ROOT_TOP, give());
	renewed = open_now(&a, GRANT(g, "f"), ERX_FILE_ACCESS_READ, &s);
	CHECK(s == 0 && renewed != old, "a grant made again on its row gave an old number");
	m = on_open(ERX_FILE_OP_READ, old);
	CHECK(call(&a, &m, 0, NULL) == EBADF, "a revoked grant's number names an open of the grant made after it");
	/* A number at a place its table never wrote names nothing. */
	m = on_open(ERX_FILE_OP_READ, (uint64_t)1 << 32 | (grant_row(g) * OPENS + 4000));
	CHECK(call(&a, &m, 0, NULL) == EBADF, "a number past its table's written rows named an open");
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
		CHECK(call(&a, &m, 0, NULL) == EBADF, "closed number %d still names an open", i);
	}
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
	CHECK(erx_file_lane_down(core, a.label), "the lane did not end");
	CHECK(drain() == 1, "the lane's end did not bring its grant's end record");
	CHECK(erx_file_grant(core, o, 1, ERX_FILE_RW, ROOT_TOP, 1, &n) == ENOTCONN,
	    "a grant made for a domain whose lane ended");
	dom_up(&again, 1);
	for (uint32_t g = 0; g < core->grants; g++)
		(void)grant_new(o, 1, ERX_FILE_RO, ROOT_TOP, give());
	CHECK(erx_file_grant(core, o, 1, ERX_FILE_RO, ROOT_TOP, 1, &n) == ENFILE, "a grant with every row taken");
	CHECK(erx_file_lane_down(core, again.label), "the lane did not end");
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
	erx_file_record_t r;
	erx_file_carry_t c;
	erx_file_served_t done;
	uint32_t e, o;
	int32_t status;
	void *mem;
	msg_t m;

	CHECK(posix_memalign(&mem, 64, erx_file_core_size(&sh)) == 0, "no memory");
	memset(mem, 0, erx_file_core_size(&sh));
	core = erx_file_core_init(mem, &sh);
	CHECK(core != NULL, "the core refused its shape");
	CHECK(erx_file_image_start(core, &area, &image), "no image");
	dom_up(&a, 1);
	CHECK(image != a.label, "the first image and the first lane share a label");
	CHECK(erx_file_lane_step(core, image, 0, a.sbytes, a.scopy, &a.srec[0], &c) == ERX_FILE_LANE_THEN_NOTHING,
	    "a lane's step took an image's label");
	erx_file_step(core, a.label, call_word, sizeof(call_word), &r, a.scopy, &ans);
	memcpy(&status, ans.head, sizeof(status));
	CHECK(ans.then == ERX_FILE_THEN_ANSWER && status == EINVAL, "an image's step took a lane's label");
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
	erx_file_served_t done;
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
	CHECK(!erx_file_serve_reply(core, c.owner, c.tag, c.op, h, sizeof(erx_file_open_reply_t), h, 0, &w, &out,
	    (uint8_t[ERX_FILE_COPY_MAX]){ 0 }, &done) && erx_file_dropped(core) == dropped + 1,
	    "an ok open with no qid was taken");
	ledger[w] = 3;
	CHECK(answer_status(&c, ENOENT, &done) && client_status(&a, e, &out) == ENOENT, "the open's errno");
	printf("ok qids\n");
}

int
main(int argc, char **argv)
{
	static const struct {
		const char	*name;
		void		(*run)(void);
	} modes[] = { { "grants", grants }, { "owners", owners }, { "bounded", bounded }, { "words", words },
	    { "outlives", outlives }, { "exdev", exdev }, { "later", later }, { "moves", moves },
	    { "generations", generations }, { "lanes", lanes }, { "labels", labels }, { "qids", qids } };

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

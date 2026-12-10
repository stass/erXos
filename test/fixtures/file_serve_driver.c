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
#define	OPENS		8200u
#define	WORDS		20000u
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
/* The ledger of words: 0 never given, 1 held by a row, 2 back, 3 let go at its owner's end. */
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

static void
core_new(void)
{
	erx_file_shape_t sh = { .lanes = 4, .owners = 4, .grants = 16, .opens = OPENS, .label_end = UINT64_C(1) << 40 };
	void *mem;

	CHECK(posix_memalign(&mem, 64, erx_file_core_size(&sh)) == 0, "no memory");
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
 * filled when the core hands it on; otherwise the errno the core answered,
 * read back by the client.  *entry is the entry it took.
 */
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
	CHECK(out.status != 0, "the core answered a record ok of its own");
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

/* What the stand-in owner learns from a carry: a close lets go of its open's word, an end record of a grant its word. */
static void
owner_takes(const erx_file_carry_t *c)
{
	if (c->op == ERX_FILE_OP_CLOSE && c->end != ERX_FILE_END_GRANT)
		back(c->word[1]);
	else if (c->end == ERX_FILE_END_GRANT)
		back(c->word[0]);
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

/* Hands on every queued end record: the owner takes its word and answers it. */
static uint32_t
drain(void)
{
	erx_file_carry_t c;
	erx_file_served_t done;
	uint32_t n = 0;

	while (erx_file_next(core, &c)) {
		owner_takes(&c);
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

	CHECK(erx_file_grant(core, owner, domain, rights, root, word, &n), "no grant row");
	return (n);
}

/* The core holds no grant and no open row. */
static void
holds_nothing(void)
{
	for (uint32_t g = 0; g < core->grants; g++)
		CHECK(core->grant[g].state == ROW_FREE, "grant row %u is still held", g);
	for (uint32_t l = 0; l < core->lanes; l++)
		CHECK(core->lane[l].used == 0, "lane %u still holds %u open rows", l, core->lane[l].used);
	CHECK(core->queue_head == FLIGHT_NONE, "an end record is still queued");
}

/* Every word given came back once, or was let go at its owner's end. */
static void
all_back(void)
{
	for (uint64_t w = 1; w < words_next; w++)
		CHECK(ledger[w] >= 2, "word %llu never came back", (unsigned long long)w);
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
	uint64_t wtop = give(), wsub = give(), seen;
	uint64_t top = grant_new(o, 1, ERX_FILE_RW, ROOT_TOP, wtop), sub = grant_new(o, 1, ERX_FILE_RO, ROOT_SUB, wsub);
	uint64_t grant_b = grant_new(o, 2, ERX_FILE_RW, ROOT_TOP, give()), keep, gone, sub2;
	int32_t s;
	msg_t m;

	dom_up(&a, 1);
	dom_up(&b, 2);
	dom_up(&c3, 3);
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

/* Two owners in one runtime, the first restarting. */
static void
owners(void)
{
	static dom_t a, b;
	uint32_t o1 = owner_new(), o2 = owner_new(), o3;
	uint64_t w1 = give(), w2 = give();
	uint64_t g1 = grant_new(o1, 1, ERX_FILE_RW, ROOT_TOP, w1), g2 = grant_new(o2, 2, ERX_FILE_RO, ROOT_SUB, w2), g3;
	erx_file_carry_t c;
	uint32_t e;
	msg_t m;

	dom_up(&a, 1);
	dom_up(&b, 2);
	CHECK(g1 != g2, "two owners drew the same number");
	m = getattr_msg(GRANT(g1, NULL));
	CHECK(send(&a, &m, &c, &e) == 0 && c.owner == o1 && c.word[0] == w1, "the first grant reached another owner");
	CHECK(answer_status(&c, ENOENT, &(erx_file_served_t){ 0 }), "dropped");
	m = getattr_msg(GRANT(g2, NULL));
	CHECK(send(&b, &m, &c, &e) == 0 && c.owner == o2 && c.word[0] == w2, "the second grant reached another owner");
	CHECK(!erx_file_serve_reply(core, o1, c.tag, c.op, &(int64_t){ ENOENT }, 8, NULL, 0, NULL, &(erx_file_reply_t){ 0 },
	    (uint8_t[16]){ 0 }, &(erx_file_served_t){ 0 }), "an owner answered another owner's record");
	CHECK(answer_status(&c, ENOENT, &(erx_file_served_t){ 0 }), "dropped");
	CHECK(erx_file_owner_end(core, o1), "the first owner did not end");
	ledger[w1] = 3;
	o3 = owner_new();
	CHECK(o3 != o1, "a restarted owner took its old number");
	g3 = grant_new(o3, 1, ERX_FILE_RW, ROOT_TOP, give());
	CHECK(g3 != g1 && g3 != g2, "a new grant took an old number");
	m = getattr_msg(GRANT(g1, NULL));
	CHECK(call(&a, &m, 0, NULL) == EACCES, "an ended owner's number still reaches a row");
	m = getattr_msg(GRANT(g2, NULL));
	CHECK(send(&b, &m, &c, &e) == 0 && c.owner == o2 && c.word[0] == w2, "the second owner's grant changed");
	(void)answer_status(&c, 0, &(erx_file_served_t){ 0 });
	printf("ok owners\n");
}

/* A grant's opens are bounded: 4,096 for each grant, not for the domain. */
static void
bounded(void)
{
	static dom_t a;
	static uint64_t open[ERX_FILE_GRANT_OPENS];
	uint32_t o = owner_new();
	uint64_t g1 = grant_new(o, 1, ERX_FILE_RW, ROOT_TOP, give()), g2 = grant_new(o, 1, ERX_FILE_RW, ROOT_TOP, give());
	int32_t s;

	dom_up(&a, 1);
	for (uint32_t i = 0; i < ERX_FILE_GRANT_OPENS; i++) {
		open[i] = open_now(&a, GRANT(g1, "f"), ERX_FILE_ACCESS_READ, &s);
		CHECK(s == 0, "open %u through one grant: %d", i, s);
	}
	(void)open_now(&a, GRANT(g1, "f"), ERX_FILE_ACCESS_READ, &s);
	CHECK(s == EMFILE, "the 4,097th open through one grant: %d", s);
	(void)open_now(&a, GRANT(g2, "f"), ERX_FILE_ACCESS_READ, &s);
	CHECK(s == 0, "another grant of the domain does not open: %d", s);
	CHECK(close_now(&a, open[7]) == 0, "a close");
	(void)open_now(&a, GRANT(g1, "f"), ERX_FILE_ACCESS_READ, &s);
	CHECK(s == 0, "the grant does not open once more after a close: %d", s);
	printf("ok bounded\n");
}

/* An owner word comes back once, over every row of "Every row ends once" the core holds so far. */
static void
words(void)
{
	static dom_t a, b;
	uint32_t o = owner_new();
	uint64_t g = grant_new(o, 1, ERX_FILE_RW, ROOT_TOP, give()), gb = grant_new(o, 2, ERX_FILE_RW, ROOT_TOP, give());
	uint64_t o1, o2, o3, o4, w;
	erx_file_carry_t c, c2, cr, cl;
	erx_file_served_t done;
	erx_file_reply_t out;
	uint32_t e, er, ecl;
	int32_t s;
	msg_t m;

	dom_up(&a, 1);
	dom_up(&b, 2);
	/* A successful remove ends its open by an end record of its own. */
	o1 = open_now(&a, GRANT(g, "dir", "x"), ERX_FILE_ACCESS_NONE, &s);
	m = on_open(ERX_FILE_OP_REMOVE, o1);
	CHECK(call(&a, &m, 0, NULL) == 0 && drain() == 1, "a remove's end record");
	/* A rename_open's old word comes back, its new one stays with the row. */
	o2 = open_now(&a, GRANT(g, "dir", "y"), ERX_FILE_ACCESS_NONE, &s);
	m = rename_open_msg(o2, GRANT(g, "dir"), "z");
	CHECK(send(&a, &m, &c, &e) == 0, "a rename_open did not reach the owner");
	w = give();
	CHECK(erx_file_serve_reply(core, c.owner, c.tag, c.op, &(int64_t){ 0 }, 8, NULL, 0, &w, &out,
	    (uint8_t[16]){ 0 }, &done) && done.back, "a rename_open's old word did not come back");
	back(done.word);
	(void)client_status(&a, e, &out);
	/* A client's close in flight when its grant is taken back: the close alone ends it. */
	o3 = open_now(&a, GRANT(g, "f"), ERX_FILE_ACCESS_READ, &s);
	m = on_open(ERX_FILE_OP_CLOSE, o3);
	CHECK(send(&a, &m, &cl, &ecl) == 0, "a close did not reach the owner");
	owner_takes(&cl);
	/* A remove in flight when its grant is taken back. */
	m = on_open(ERX_FILE_OP_REMOVE, o2);
	CHECK(send(&a, &m, &cr, &er) == 0, "a remove did not reach the owner");
	/* An open in flight when its grant is taken back. */
	m = open_msg(GRANT(g, "f"), ERX_FILE_ACCESS_READ, 0);
	CHECK(send(&a, &m, &c, &e) == 0, "an open did not reach the owner");
	CHECK(erx_file_revoke(core, o, g) == 0, "the grant was not taken back");
	/* The owner answers what it was handed first: the remove, before the end record. */
	CHECK(answer_status(&cr, 0, &done) && erx_file_next(core, &c2) && c2.end == ERX_FILE_END_OPEN &&
	    !erx_file_next(core, &(erx_file_carry_t){ 0 }), "a remove that crossed its grant's end sent an end record");
	(void)client_status(&a, er, &out);
	owner_takes(&c2);
	CHECK(answer_status(&c2, 0, &done), "dropped");
	CHECK(answer_made(&c, 1, false, w = give(), &done) && done.back && done.word == w,
	    "an open answered after its grant's end kept its word");
	back(done.word);
	CHECK(client_status(&a, e, &out) == EIO, "an open answered after its grant's end was not EIO");
	CHECK(answer_status(&cl, 0, &done) && drain() == 1, "the grant's end record did not follow its last open");
	(void)client_status(&a, ecl, &out);
	/* A client's lane ending with a grant, an open and a record in flight. */
	o4 = open_now(&b, GRANT(gb, "f"), ERX_FILE_ACCESS_READ, &s);
	(void)o4;
	m = open_msg(GRANT(gb, "h"), ERX_FILE_ACCESS_READ, 0);
	CHECK(send(&b, &m, &c, &e) == 0, "an open did not reach the owner");
	CHECK(erx_file_lane_down(core, b.label), "the lane did not end");
	CHECK(drain() == 1, "the lane's end did not end its domain's open");
	CHECK(answer_made(&c, 1, false, w = give(), &done) && done.back && done.word == w && done.ring == 0,
	    "an open answered after its domain's end kept its word or rang");
	back(done.word);
	CHECK(drain() == 1, "the lane's end did not end its domain's grant");
	/* The owner's end lets go of what is left. */
	(void)grant_new(o, 1, ERX_FILE_RW, ROOT_TOP, w = give());
	ledger[w] = 3;
	CHECK(erx_file_owner_end(core, o), "the owner did not end");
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
	uint64_t wg = give(), g = grant_new(o, 1, ERX_FILE_RW, ROOT_TOP, wg), open;
	erx_file_carry_t held, ga, c;
	erx_file_served_t done;
	erx_file_reply_t out;
	uint32_t eh, eg;
	int32_t s;
	msg_t m;

	dom_up(&a, 1);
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
	uint64_t w1 = give(), g1 = grant_new(o, 1, ERX_FILE_RW, ROOT_TOP, w1);
	uint64_t g2 = grant_new(o, 1, ERX_FILE_RW, ROOT_SUB, give()), at2, at1, open;
	erx_file_carry_t c;
	uint32_t e;
	int32_t s;
	msg_t m;

	dom_up(&a, 1);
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

/* An open's walked entry moves with rename_open: the word the stand-in reads names the entry. */
static void
moves(void)
{
	static dom_t a;
	uint32_t o = owner_new();
	uint64_t g = grant_new(o, 1, ERX_FILE_RW, ROOT_TOP, give()), open, before, after;
	erx_file_carry_t c, rm;
	erx_file_served_t done;
	erx_file_reply_t out;
	uint32_t e, erm;
	int32_t s;
	msg_t m;

	dom_up(&a, 1);
	open = open_now(&a, GRANT(g, "old"), ERX_FILE_ACCESS_NONE, &s);
	before = words_next - 1;
	m = rename_open_msg(open, GRANT(g, NULL), "new");
	CHECK(send(&a, &m, &c, &e) == 0, "no rename_open");
	m = on_open(ERX_FILE_OP_REMOVE, open);
	CHECK(send(&a, &m, &rm, &erm) == 0 && rm.word[1] == before, "a remove sent before the reply");
	after = give();
	CHECK(erx_file_serve_reply(core, c.owner, c.tag, c.op, &(int64_t){ 0 }, 8, NULL, 0, &after, &out,
	    (uint8_t[16]){ 0 }, &done) && done.back && done.word == before, "the old word did not come back");
	back(before);
	/* The stand-in's tree: the old name no longer names the open's node. */
	CHECK(answer_status(&rm, ENOENT, &done), "dropped");
	CHECK(client_status(&a, erm, &out) == ENOENT, "a remove before the reply removed something");
	m = on_open(ERX_FILE_OP_REMOVE, open);
	CHECK(send(&a, &m, &rm, &erm) == 0 && rm.word[1] == after, "a remove after the reply carries the old entry");
	CHECK(answer_status(&rm, 0, &done) && drain() == 1, "the remove did not end its open");
	printf("ok moves\n");
}

/* An open's number names no later open: a row's generations run out and it retires. */
static void
generations(void)
{
	static dom_t a;
	uint32_t o = owner_new();
	uint64_t g = grant_new(o, 1, ERX_FILE_RW, ROOT_TOP, give()), closed[4], open;
	lane_t *l;
	int32_t s;
	msg_t m;

	dom_up(&a, 1);
	l = &core->lane[a.label & (ERX_FILE_IMAGES_MAX - 1)];
	for (uint32_t i = 0; i < core->opens; i++)
		l->row[i].generation = UINT32_MAX - 3;
	for (int i = 0; i < 3; i++) {
		closed[i] = open_now(&a, GRANT(g, "f"), ERX_FILE_ACCESS_READ, &s);
		CHECK(s == 0 && (uint32_t)closed[i] == 0 && closed[i] >> 32 == UINT32_MAX - 2 + (uint64_t)i,
		    "open %d is not row 0's next generation", i);
		CHECK(close_now(&a, closed[i]) == 0, "a close");
	}
	CHECK(l->row[0].state == ROW_RETIRED, "row 0 did not retire at its last generation");
	open = open_now(&a, GRANT(g, "f"), ERX_FILE_ACCESS_READ, &s);
	CHECK(s == 0 && (uint32_t)open != 0, "the next open took the retired row");
	for (int i = 0; i < 3; i++) {
		m = on_open(ERX_FILE_OP_READ, closed[i]);
		CHECK(call(&a, &m, 0, NULL) == EBADF, "closed number %d still names an open", i);
	}
	printf("ok generations\n");
}

int
main(int argc, char **argv)
{
	static const struct {
		const char	*name;
		void		(*run)(void);
	} modes[] = { { "grants", grants }, { "owners", owners }, { "bounded", bounded }, { "words", words },
	    { "outlives", outlives }, { "exdev", exdev }, { "moves", moves }, { "generations", generations } };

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

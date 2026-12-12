/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The serving core's host driver (file_serve_driver.h): the world every mode
 * runs in, the core, the ledger of words, the client domains' lanes, the
 * stand-in owner and edge, and the table of modes.
 */

#include <errno.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

#include "file_serve_driver.h"

erx_file_core_t *core;
bool port;
word_state_t ledger[WORDS];
uint64_t words_next = 1;
uint32_t caller_ends;
const uint8_t *reply_slot;

/*
 * The input task's takes not yet handed to the stand-in owner, in the queue's
 * order: what a lane step's take found queued around its record.  A record
 * among them points into its own message.
 */
#define	BACKLOG	64
static erx_file_message_t backlog[BACKLOG];
static uint32_t backlog_head, backlog_tail;

bool
serve_reply(uint32_t owner, erx_file_tag_t tag, uint16_t op, const void *head, size_t head_len, const void *slot,
    size_t slot_len, const uint64_t *word, erx_file_reply_t *out, uint8_t *copy, served_t *done)
{
	erx_file_given_t given = { .word = word != NULL ? *word : 0 };
	erx_file_offer_t none = { 0 };
	erx_file_effects_t fx = erx_file_serve_reply(core, owner, tag, op, head, head_len, slot, slot_len,
	    word != NULL ? &given : NULL, &none, out, copy);

	*done = (served_t){ .ring = fx.ring, .back = given.back, .port = fx.port };
	return (fx.ok);
}

int
revoke(uint32_t owner, uint64_t number, bool *p)
{
	erx_file_effects_t fx = erx_file_revoke(core, owner, number);

	*p = fx.port;
	return (fx.ok ? 0 : EACCES);
}

bool
lane_down(uint64_t label, bool *p)
{
	erx_file_effects_t fx = erx_file_lane_down(core, label);

	*p = fx.port;
	return (fx.ok);
}

bool
owner_end(uint32_t owner, uint64_t *ring, uint32_t *nring, bool *p)
{
	erx_file_effects_t fx = erx_file_owner_end(core, owner, ring, nring);

	*p = fx.port;
	return (fx.ok);
}

bool
release_row(uint32_t owner, served_t *done)
{
	erx_file_back_t back;
	erx_file_effects_t fx = erx_file_release(core, owner, &back);

	*done = (served_t){ .ring = fx.ring, .back = back, .port = fx.port };
	return (fx.ok);
}

/* The input task's next take for an owner, the backlog's first, its carry into out. */
bool
take_next(erx_file_carry_t *out)
{
	static erx_file_message_t m;

	for (;;) {
		if (backlog_head < backlog_tail) {
			*out = backlog[backlog_head++ % BACKLOG].carry;
		} else {
			if (!erx_file_next(core, &m))
				return (false);
			*out = m.carry;
		}
		if (out->end != ERX_FILE_END_CALLER)
			return (true);
		caller_ends++;
	}
}

/* A row as a fill makes one: holding values, so it lasts until a report or the share ends it. */
uint32_t
node_make(uint32_t owner, uint64_t path, uint64_t word)
{
	uint32_t n = erx_file_node_make(core, owner, path, word).index;

	if (n != ROW_NONE)
		core->node[n].filled = true;
	return (n);
}

/*
 * A lane step at position, and the input task's takes until the queue is
 * empty: the step's record, or cancel, the first record or cancel taken,
 * into carry, whose record lives until the next lane step; everything else
 * taken waits in the backlog in its order.
 */
enum lane_then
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

/* The port's trigger the exit of the owner's step that called the node table answers. */
bool
step_mark(void)
{
	return (erx_file_leave(core, (done_t){ .ok = true }).port);
}

uint64_t
give(void)
{
	CHECK(words_next < WORDS, "out of words");
	ledger[words_next] = WORD_HELD;
	return (words_next++);
}

void
back(uint64_t w)
{
	CHECK(w > 0 && w < WORDS && ledger[w] == WORD_HELD, "word %llu came back while %u", (unsigned long long)w,
	    w < WORDS ? ledger[w] : 9);
	ledger[w] = WORD_CLUNKED;
}

/* The edge frees a word handed back free: the owner never clunks it. */
void
freed(uint64_t w)
{
	CHECK(w > 0 && w < WORDS && ledger[w] == WORD_HELD, "word %llu freed while %u", (unsigned long long)w,
	    w < WORDS ? ledger[w] : 9);
	ledger[w] = WORD_FREED;
}

/* A new ledger: no word given. */
void
words_start(void)
{
	memset(ledger, 0, words_next * sizeof(ledger[0]));
	words_next = 1;
}

/* Every word still held let go at its owner's end: the edge frees it unseen. */
void
words_let_go(void)
{
	for (uint64_t w = 1; w < words_next; w++)
		if (ledger[w] == WORD_HELD)
			ledger[w] = WORD_FREED;
}

/* Every word given came back once, or was let go at its owner's end. */
void
all_back(void)
{
	for (uint64_t w = 1; w < words_next; w++)
		CHECK(ledger[w] == WORD_CLUNKED || ledger[w] == WORD_FREED, "word %llu never came back",
		    (unsigned long long)w);
}

void
core_shaped(const erx_file_shape_t *sh)
{
	void *mem;

	CHECK(posix_memalign(&mem, 64, erx_file_core_size(sh)) == 0, "no memory");
	memset(mem, 0, erx_file_core_size(sh));
	core = erx_file_core_init(mem, sh);
	CHECK(core != NULL, "the core refused its shape");
}

uint32_t
owner_shaped(const erx_file_owner_shape_t *shape)
{
	uint32_t o;

	CHECK(erx_file_owner_start(core, shape, &o), "no owner row");
	return (o);
}

uint32_t
owner_new(void)
{
	return (owner_shaped(SHAPE(SHARE, 0)));
}

uint64_t
grant_new(uint32_t owner, uint64_t domain, erx_file_rights_t rights, uint64_t root, uint64_t word)
{
	uint64_t n;

	CHECK(erx_file_grant(core, owner, domain, rights, root, word, &n) == 0, "no grant");
	return (n);
}

/* The grant row number names. */
uint32_t
grant_row(uint64_t number)
{
	for (uint32_t g = 0; g < core->grants; g++)
		if (core->grant[g].row.state != ROW_FREE && core->grant[g].number == number)
			return (g);
	CHECK(false, "no grant row has number %llu", (unsigned long long)number);
	return (ROW_NONE);
}

void
holds_nothing(void)
{
	CHECK(edge_holds_nothing(core), "the core still holds a grant or node row, or queues an end record");
}

/* Domain d's lane made again on its own buffers, both ends, and taken up by the core as a live lane. */
void
lane_up(edge_lane_t *d, uint64_t domain)
{
	CHECK(edge_lane_up(core, d, domain), "no lane index");
}

/* Puts m from d on entry e, a free one, without stepping it at the core. */
void
lane_put(edge_lane_t *d, const msg_t *m, uint32_t e)
{
	static _Alignas(8) uint8_t slot[EDGE_SLOT];
	uint16_t op = msg_op(m);

	CHECK(erx_file_lane_free(d->client, e), "entry %u is not free", e);
	memset(slot, 0, m->len + 1);
	memcpy(slot, m->tail, m->len);
	CHECK(erx_file_record_decode(ERX_FILE_OWNER, m->head, erx_file_ops[op].size, slot, m->len, d->rcopy[e],
	    &d->rec[e]), "the driver's record %u does not decode", op);
	CHECK(erx_file_lane_send(d->client, e, &d->rec[e], slot), "the lane refused the send");
}

/* d's first free entry. */
uint32_t
entry_free(const edge_lane_t *d)
{
	uint32_t e = 0;

	while (e < EDGE_POS && !erx_file_lane_free(d->client, e))
		e++;
	CHECK(e < EDGE_POS, "no free entry");
	return (e);
}

/*
 * Sends m from d on a free entry and steps it at the core.  0 with *carry
 * filled when the core hands it on; CLOSED_AT_CORE for a close the core
 * answered ok itself; otherwise the errno the core answered, read back by
 * the client.  *entry is the entry it took.
 */
int32_t
send_record(edge_lane_t *d, const msg_t *m, erx_file_carry_t *carry, uint32_t *entry)
{
	erx_file_reply_t out;

	if (reaches(d, m, carry, entry, &out))
		return (0);
	if (out.status == 0) {
		CHECK(msg_op(m) == ERX_FILE_OP_CLOSE, "the core answered a record ok of its own");
		return (CLOSED_AT_CORE);
	}
	return (out.status);
}

/* The client reads its reply on entry e, its tail left in the slot reply_slot points to: its status. */
int32_t
client_status(edge_lane_t *d, uint32_t e, erx_file_reply_t *out)
{
	static uint8_t copy[ERX_FILE_COPY_MAX];
	const void *slot;

	CHECK(erx_file_lane_reply(d->client, e, &d->rec[e], &slot, copy, out) == ERX_FILE_LANE_REPLIED,
	    "no reply on entry %u", e);
	reply_slot = slot;
	return (out->status);
}

/*
 * Sends m from d and reads what the core did with it: true with its carry and
 * entry when it reached the owner, false with the core's own reply in *out,
 * the reply's tail in the slot reply_slot points to.
 */
bool
reaches(edge_lane_t *d, const msg_t *m, erx_file_carry_t *carry, uint32_t *entry, erx_file_reply_t *out)
{
	*entry = entry_free(d);
	lane_put(d, m, *entry);
	switch (lane_stepped(d->label, *entry, carry)) {
	case LANE_CARRY:
		CHECK(carry->record != NULL && carry->record->op->number == msg_op(m),
		    "the carry is not the record taken");
		return (true);
	case LANE_NOTHING:
		break;
	default:
		CHECK(false, "a record answered with a cancel");
	}
	(void)client_status(d, *entry, out);
	return (false);
}

/* Sends m from d, which the core must answer itself: its status, its reply in *out. */
int32_t
at_core(edge_lane_t *d, const msg_t *m, erx_file_reply_t *out)
{
	erx_file_carry_t c;
	uint32_t e;

	CHECK(!reaches(d, m, &c, &e, out), "op %u reached the owner", c.op);
	return (out->status);
}

/* Sends m from d, which must reach the owner: its carry, the owner answering it ENOENT. */
erx_file_carry_t
at_owner(edge_lane_t *d, const msg_t *m)
{
	erx_file_carry_t c;
	erx_file_reply_t out;
	served_t done;
	uint32_t e;

	CHECK(reaches(d, m, &c, &e, &out), "op %u answered at the core, status %d", msg_op(m), out.status);
	CHECK(answer_status(&c, ENOENT, &done), "the owner's answer was dropped");
	(void)client_status(d, e, &out);
	return (c);
}

/* The open number an open's reply carries. */
uint64_t
open_of(const erx_file_reply_t *out)
{
	uint64_t open;

	memcpy(&open, (const uint8_t *)out->head + offsetof(erx_file_open_reply_t, open), 8);
	return (open);
}

/*
 * What the stand-in edge and owner do with a carry's handed-back word: a
 * clunk word is the word of the open or grant the close ends, and the owner
 * clunks it; a free word reaches no owner.
 */
void
owner_takes(const erx_file_carry_t *c)
{
	/* An end record's close carries the row's own word first; an open's close carries its grant's, then its own. */
	uint32_t back_at = c->end == ERX_FILE_END_GRANT || c->end == ERX_FILE_END_NODE ? 0 : 1;

	switch (c->back.kind) {
	case ERX_FILE_BACK_CLUNK:
		CHECK(c->op == ERX_FILE_OP_CLOSE && c->back.word == c->word[back_at],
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
bool
answer_status(const erx_file_carry_t *c, int32_t status, served_t *done)
{
	static _Alignas(8) uint8_t h[8], slot[8];
	static uint8_t copy[ERX_FILE_COPY_MAX];
	erx_file_reply_t out;

	memset(h, 0, sizeof(h));
	memcpy(h, &status, 4);
	return (serve_reply(c->owner, c->tag, c->op, h, sizeof(h), slot, 0, NULL, &out, copy, done));
}

/* A qid on the wire: its type, version and path, packed. */
#define	QID_BYTES	13

/*
 * The stand-in owner answers an open or a held mkdir ok with a new word, its
 * qids those of places names, or start's: each a directory but the last,
 * which is one when dir.
 */
bool
answer_made(const erx_file_carry_t *c, uint32_t names, bool dir, uint64_t word, served_t *done)
{
	static _Alignas(8) uint8_t h[64], slot[256];
	static uint8_t copy[ERX_FILE_COPY_MAX];
	uint32_t n = names == 0 ? 1 : names, bytes = QID_BYTES * n;
	uint8_t *qid = slot;
	erx_file_reply_t out;

	memset(h, 0, sizeof(h));
	memset(slot, 0, sizeof(slot));
	for (uint32_t i = 0; i < n; i++, qid += QID_BYTES) {
		uint64_t path = 1000 + i;

		qid[0] = dir || i + 1 < n ? ERX_P9_QTDIR : 0;
		memcpy(qid + 5, &path, 8);
	}
	if (c->op == ERX_FILE_OP_MKDIR) {
		erx_file_mkdir_reply_t r = { .qid = { .e0 = ERX_P9_QTDIR, .e2 = 77 } };

		memcpy(h, &r, sizeof(r));
		return (serve_reply(c->owner, c->tag, c->op, h, sizeof(r), slot, 0, &word, &out, copy, done));
	}
	memcpy(h + offsetof(erx_file_open_reply_t, qids), &bytes, 4);
	return (serve_reply(c->owner, c->tag, c->op, h, sizeof(erx_file_open_reply_t), slot, bytes, &word, &out, copy,
	    done));
}

/* Opens through place p from d at its owner, answered at once: the open's number, or 0 with *status. */
uint64_t
open_now(edge_lane_t *d, place_t p, uint8_t access, int32_t *status)
{
	erx_file_carry_t c;
	erx_file_reply_t out;
	served_t done;
	msg_t m = open_msg(p, access, 0);
	uint32_t e, names = p.names[0] == NULL ? 0 : p.names[1] == NULL ? 1 : 2;

	*status = send_record(d, &m, &c, &e);
	if (*status != 0)
		return (0);
	CHECK(answer_made(&c, names, false, give(), &done), "the open's answer was dropped");
	*status = client_status(d, e, &out);
	return (*status == 0 ? open_of(&out) : 0);
}

/* Sends m from d and answers its open ok with a new word, its qid a directory when dir: the open's number. */
uint64_t
open_answered(edge_lane_t *d, const msg_t *m, uint32_t names, bool dir)
{
	erx_file_carry_t c;
	erx_file_reply_t out;
	served_t done;
	uint64_t open;
	uint32_t e;

	CHECK(send_record(d, m, &c, &e) == 0, "an open did not reach the owner");
	CHECK(answer_made(&c, names, dir, give(), &done), "the open's answer was dropped");
	CHECK(client_status(d, e, &out) == 0, "the open failed");
	if (c.op != ERX_FILE_OP_MKDIR)
		return (open_of(&out));
	memcpy(&open, (const uint8_t *)out.head + offsetof(erx_file_mkdir_reply_t, open), 8);
	return (open);
}

/* Hands on everything queued: the owner takes each end record's word and answers it; the edge frees each free word. */
uint32_t
drain(void)
{
	erx_file_carry_t c;
	served_t done;
	uint32_t n = 0;

	while (take_next(&c)) {
		owner_takes(&c);
		if (c.back.kind == ERX_FILE_BACK_CLUNK)
			CHECK(answer_status(&c, 0, &done), "an end record's answer was dropped");
		n++;
	}
	return (n);
}

/*
 * A stand-in edge whose port's input task runs only at a trigger: it takes
 * the hand-on queue until it is empty, the owner takes each word, and each
 * end record is answered by reply/2, whose own trigger runs the task again.
 * Nothing queued may be left behind: what a step queues it triggers.  The
 * entries handed on.
 */
uint32_t
edge(bool trigger)
{
	static erx_file_carry_t taken[4096];
	served_t done;
	uint32_t n = 0, k;

	while (trigger) {
		trigger = false;
		for (k = 0; k < 4096 && take_next(&taken[k]); k++)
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

/* Closes open from d, answered at once. */
int32_t
close_now(edge_lane_t *d, uint64_t open)
{
	erx_file_carry_t c;
	erx_file_reply_t out;
	served_t done;
	msg_t m = on_open(ERX_FILE_OP_CLOSE, open);
	uint32_t e;
	int32_t s = send_record(d, &m, &c, &e);

	if (s == CLOSED_AT_CORE)
		return (0);
	if (s != 0)
		return (s);
	owner_takes(&c);
	CHECK(answer_status(&c, 0, &done), "a close's answer was dropped");
	return (client_status(d, e, &out));
}

/* A record sent and answered with status by the owner; its status at the client, or the core's errno. */
int32_t
call(edge_lane_t *d, const msg_t *m, int32_t status, uint64_t *grant_word)
{
	erx_file_carry_t c;
	erx_file_reply_t out;
	served_t done;
	uint32_t e;
	int32_t s = send_record(d, m, &c, &e);

	if (s != 0)
		return (s);
	if (grant_word != NULL)
		*grant_word = c.word[0];
	CHECK(answer_status(&c, status, &done), "an answer was dropped");
	return (client_status(d, e, &out));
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
		core_shaped(&(erx_file_shape_t){ .lanes = 4, .owners = 4, .grants = 16, .nodes = 2048,
		    .label_end = UINT64_C(1) << 40 });
		modes[i].run();
		return (0);
	}
	CHECK(false, "no mode %s", argv[1]);
}

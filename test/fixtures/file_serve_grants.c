/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The serving core's host driver (file_serve_driver.h), its modes of grants
 * and their opens: whose a grant is, its open table, the words its rows
 * hold, and the numbers of its places and opens.
 */

#include <errno.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

#include "file_serve_driver.h"

/* The stand-in owner answers carry c ok with a new word w, as a rename_open is answered. */
static bool
answer_ok_word(const erx_file_carry_t *c, uint64_t w, served_t *done)
{
	static uint8_t copy[ERX_FILE_COPY_MAX];
	erx_file_reply_t out;

	return (serve_reply(c->owner, c->tag, c->op, &(int64_t){ 0 }, 8, NULL, 0, &w, &out, copy, done));
}

/*
 * Grants are their domain's: three domains at one owner, A with two grants
 * on the tree, its top read-write and a subdirectory read-only.
 */
void
grants(void)
{
	static edge_lane_t a, b, c3;
	uint32_t o = owner_new();
	uint64_t wtop = give(), wsub = give(), seen, top, sub, grant_b, keep, gone, sub2;
	int32_t s;
	msg_t m;

	lane_up(&a, 1);
	lane_up(&b, 2);
	lane_up(&c3, 3);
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
	CHECK(send_record(&a, &m, &(erx_file_carry_t){ 0 }, &(uint32_t){ 0 }) == EROFS,
	    "a read-only grant opened for writing");
	keep = open_now(&a, GRANT(top, "k"), ERX_FILE_ACCESS_READ, &s);
	CHECK(s == 0, "an open through the wider grant: %d", s);
	gone = open_now(&a, GRANT(sub, "g"), ERX_FILE_ACCESS_READ, &s);
	CHECK(s == 0, "an open through the narrower grant: %d", s);
	CHECK(revoke(o, sub, &port) == 0, "the narrower grant not taken back");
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

/* A grant's opens are its own table: 4,096 for each grant, not for the domain. */
void
bounded(void)
{
	static edge_lane_t a;
	static uint64_t open[OPENS];
	uint32_t o = owner_new();
	uint64_t g1, g2;
	int32_t s;

	lane_up(&a, 1);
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
void
words(void)
{
	static edge_lane_t a, b;
	uint32_t o = owner_new();
	uint64_t g, gb, g2, o1, o2, o3, o5, o6, o7, w, wold, ring[4];
	uint32_t ends;
	erx_file_carry_t c, cr, cl, crn, cl5, taken;
	served_t done;
	erx_file_reply_t out;
	uint32_t e, er, ecl, ern, ecl5, n;
	int32_t s;
	msg_t m;

	lane_up(&a, 1);
	lane_up(&b, 2);
	g = grant_new(o, 1, ERX_FILE_RW, ROOT_TOP, give());
	gb = grant_new(o, 2, ERX_FILE_RW, ROOT_TOP, give());
	/* A successful remove ends its open by an end record of its own. */
	o1 = open_now(&a, GRANT(g, "dir", "x"), ERX_FILE_ACCESS_NONE, &s);
	m = on_open(ERX_FILE_OP_REMOVE, o1);
	CHECK(call(&a, &m, 0, NULL) == 0 && drain() == 1, "a remove's end record");
	/* A rename_open's old word comes back free, its new one stays with the row. */
	o2 = open_now(&a, GRANT(g, "dir", "y"), ERX_FILE_ACCESS_NONE, &s);
	m = rename_open_msg(o2, GRANT(g, "dir"), "z");
	CHECK(send_record(&a, &m, &c, &e) == 0, "a rename_open did not reach the owner");
	wold = c.word[1];
	w = give();
	CHECK(answer_ok_word(&c, w, &done) && done.back.kind == ERX_FILE_BACK_FREE && done.back.word == wold,
	    "a rename_open's old word did not come back free");
	freed(done.back.word);
	(void)client_status(&a, e, &out);
	/* A rename_open answered after its open's end record left changes no row: its new word comes back free. */
	o5 = open_now(&a, GRANT(g, "dir", "v"), ERX_FILE_ACCESS_NONE, &s);
	m = rename_open_msg(o5, GRANT(g, "dir"), "u");
	CHECK(send_record(&a, &m, &crn, &ern) == 0, "a rename_open did not reach the owner");
	m = on_open(ERX_FILE_OP_CLOSE, o5);
	CHECK(send_record(&a, &m, &cl5, &ecl5) == 0, "a close did not reach the owner");
	owner_takes(&cl5);
	CHECK(answer_status(&cl5, 0, &done), "dropped");
	(void)client_status(&a, ecl5, &out);
	w = give();
	CHECK(answer_ok_word(&crn, w, &done) && done.back.kind == ERX_FILE_BACK_FREE && done.back.word == w,
	    "a rename_open answered after its open's end did not hand its new word back free");
	freed(done.back.word);
	(void)client_status(&a, ern, &out);
	/* A client's close in flight when its grant is taken back: the close alone ends it. */
	o3 = open_now(&a, GRANT(g, "f"), ERX_FILE_ACCESS_READ, &s);
	m = on_open(ERX_FILE_OP_CLOSE, o3);
	CHECK(send_record(&a, &m, &cl, &ecl) == 0, "a close did not reach the owner");
	owner_takes(&cl);
	/* A remove in flight when its grant is taken back. */
	m = on_open(ERX_FILE_OP_REMOVE, o2);
	CHECK(send_record(&a, &m, &cr, &er) == 0, "a remove did not reach the owner");
	/* An open already ending, its end record queued, when its grant is taken back. */
	o6 = open_now(&a, GRANT(g, "dir", "w"), ERX_FILE_ACCESS_NONE, &s);
	m = on_open(ERX_FILE_OP_REMOVE, o6);
	CHECK(call(&a, &m, 0, NULL) == 0, "a remove");
	/* An open in flight when its grant is taken back. */
	m = open_msg(GRANT(g, "f"), ERX_FILE_ACCESS_READ, 0);
	CHECK(send_record(&a, &m, &c, &e) == 0, "an open did not reach the owner");
	CHECK(revoke(o, g, &port) == 0, "the grant was not taken back");
	/* The owner answers what it was handed first: the remove, before the end records. */
	CHECK(answer_status(&cr, 0, &done) && drain() == 2, "an ending open or a remove that crossed its grant's end "
	    "sent another end record");
	(void)client_status(&a, er, &out);
	CHECK(answer_made(&c, 1, false, w = give(), &done) && done.back.kind == ERX_FILE_BACK_NONE,
	    "an open answered after its grant's end handed its word back in the reply");
	CHECK(client_status(&a, e, &out) == EIO, "an open answered after its grant's end was not EIO");
	CHECK(drain() == 1 && ledger[w] == WORD_CLUNKED, "an open answered after its grant's end sent no end record");
	CHECK(answer_status(&cl, 0, &done) && drain() == 1, "the grant's end record did not follow its last open");
	(void)client_status(&a, ecl, &out);
	/* A client's lane ending with a grant, an open and a record in flight. */
	(void)open_now(&b, GRANT(gb, "f"), ERX_FILE_ACCESS_READ, &s);
	m = open_msg(GRANT(gb, "h"), ERX_FILE_ACCESS_READ, 0);
	CHECK(send_record(&b, &m, &c, &e) == 0, "an open did not reach the owner");
	ends = caller_ends;
	CHECK(lane_down(b.label, &port), "the lane did not end");
	/* The open in flight is cancelled behind it, and the lane's end goes to the runtime behind them both. */
	CHECK(drain() == 2 && caller_ends == ends + 1, "the lane's end did not end its domain's open");
	CHECK(answer_made(&c, 1, false, w = give(), &done) && done.back.kind == ERX_FILE_BACK_NONE && done.ring == 0,
	    "an open answered after its domain's end handed its word back in the reply or rang");
	CHECK(drain() == 2 && ledger[w] == WORD_CLUNKED, "the open and then the grant did not end by end records");
	/* The owner's end, with one end record taken and two queued: each word left comes back free, once. */
	g = grant_new(o, 1, ERX_FILE_RW, ROOT_TOP, give());
	g2 = grant_new(o, 1, ERX_FILE_RW, ROOT_TOP, give());
	(void)open_now(&a, GRANT(g, "p"), ERX_FILE_ACCESS_READ, &s);
	(void)open_now(&a, GRANT(g, "q"), ERX_FILE_ACCESS_READ, &s);
	(void)open_now(&a, GRANT(g, "r"), ERX_FILE_ACCESS_READ, &s);
	o7 = open_now(&a, GRANT(g2, "s"), ERX_FILE_ACCESS_READ, &s);
	CHECK(revoke(o, g, &port) == 0, "the grant was not taken back");
	CHECK(take_next(&taken) && taken.end == ERX_FILE_END_OPEN, "no end record");
	owner_takes(&taken);
	CHECK(owner_end(o, ring, &n, &port) && n == 0, "the owner did not end");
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
void
outlives(void)
{
	static edge_lane_t a;
	uint32_t o = owner_new();
	uint64_t wg = give(), g, open;
	erx_file_carry_t held, ga, c;
	served_t done;
	erx_file_reply_t out;
	uint32_t eh, eg;
	int32_t s;
	msg_t m;

	lane_up(&a, 1);
	g = grant_new(o, 1, ERX_FILE_RW, ROOT_TOP, wg);
	for (int lane_end = 0; lane_end < 2; lane_end++) {
		open = open_now(&a, GRANT(g, "f"), ERX_FILE_ACCESS_READ, &s);
		m = on_open(ERX_FILE_OP_READ, open);
		CHECK(send_record(&a, &m, &held, &eh) == 0, "a read did not reach the owner");
		m = getattr_msg(GRANT(g, "f"));
		CHECK(send_record(&a, &m, &ga, &eg) == 0 && ga.word[0] == wg, "a getattr did not reach the owner");
		if (lane_end)
			CHECK(lane_down(a.label, &port), "no lane end");
		else
			CHECK(revoke(o, g, &port) == 0, "no revoke");
		/* The owner runs what it was handed first: the getattr walks from a root it still holds. */
		CHECK(ledger[wg] == WORD_HELD, "the root was let go before the getattr ran");
		CHECK(answer_status(&ga, ENOENT, &done) && answer_status(&held, EIO, &done), "dropped");
		CHECK(take_next(&c) && c.end == ERX_FILE_END_OPEN, "the open's end record did not come first");
		CHECK(!take_next(&(erx_file_carry_t){ 0 }), "the grant's end record came before its open's close");
		CHECK(ledger[wg] == WORD_HELD, "the root was let go while an open lives");
		owner_takes(&c);
		CHECK(answer_status(&c, 0, &done), "dropped");
		CHECK(take_next(&c) && c.end == ERX_FILE_END_GRANT, "no grant end record after its last open");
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
void
exdev(void)
{
	static edge_lane_t a;
	uint32_t o = owner_new();
	uint64_t w1 = give(), g1, g2, at2, at1, open;
	erx_file_carry_t c;
	uint32_t e;
	int32_t s;
	msg_t m;

	lane_up(&a, 1);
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
	CHECK(send_record(&a, &m, &c, &e) == 0 && c.nwords == 2 && c.word[0] == w1, "a rename in one grant");
	(void)answer_status(&c, 0, &(served_t){ 0 });
	m = link_msg(GRANT(g1, "a"), GRANT(g1, NULL), "b");
	CHECK(call(&a, &m, 0, NULL) == 0, "a link in one grant");
	printf("ok exdev\n");
}

/* A later place passes its own check first: a closed open is EIO, a revoked grant EACCES, another grant's EXDEV. */
void
later(void)
{
	static edge_lane_t a;
	uint32_t o = owner_new();
	uint64_t g1, g2, gone, closed, at2;
	int32_t s;
	msg_t m;

	lane_up(&a, 1);
	g1 = grant_new(o, 1, ERX_FILE_RW, ROOT_TOP, give());
	g2 = grant_new(o, 1, ERX_FILE_RW, ROOT_SUB, give());
	gone = grant_new(o, 1, ERX_FILE_RW, ROOT_TOP, give());
	closed = open_now(&a, GRANT(g1, "d"), ERX_FILE_ACCESS_NONE, &s);
	CHECK(close_now(&a, closed) == 0, "a close");
	at2 = open_now(&a, GRANT(g2, "d"), ERX_FILE_ACCESS_NONE, &s);
	CHECK(revoke(o, gone, &port) == 0 && drain() == 1, "a revoke");
	m = rename_msg(GRANT(g1, NULL), "a", AT(closed, NULL), "b");
	CHECK(call(&a, &m, 0, NULL) == EIO, "a rename to a closed open of its own grant is not EIO");
	m = rename_msg(GRANT(g1, NULL), "a", GRANT(gone, NULL), "b");
	CHECK(call(&a, &m, 0, NULL) == EACCES, "a rename to a revoked grant is not EACCES");
	m = rename_msg(GRANT(g1, NULL), "a", AT(at2, NULL), "b");
	CHECK(call(&a, &m, 0, NULL) == EXDEV, "a rename to a live open of another grant is not EXDEV");
	printf("ok later\n");
}

/* An open's walked entry moves with rename_open: the word the stand-in reads names the entry. */
void
moves(void)
{
	static edge_lane_t a;
	uint32_t o = owner_new();
	uint64_t g, open, before, after;
	erx_file_carry_t c, rm;
	served_t done;
	erx_file_reply_t out;
	uint32_t e, erm;
	int32_t s;
	msg_t m;

	lane_up(&a, 1);
	g = grant_new(o, 1, ERX_FILE_RW, ROOT_TOP, give());
	open = open_now(&a, GRANT(g, "old"), ERX_FILE_ACCESS_NONE, &s);
	before = words_next - 1;
	m = rename_open_msg(open, GRANT(g, NULL), "new");
	CHECK(send_record(&a, &m, &c, &e) == 0, "no rename_open");
	m = on_open(ERX_FILE_OP_REMOVE, open);
	CHECK(send_record(&a, &m, &rm, &erm) == 0 && rm.word[1] == before, "a remove sent before the reply");
	after = give();
	CHECK(answer_ok_word(&c, after, &done) && done.back.word == before, "the old word did not come back");
	freed(before);
	/* The stand-in's tree: the old name no longer names the open's node. */
	CHECK(answer_status(&rm, ENOENT, &done), "dropped");
	CHECK(client_status(&a, erm, &out) == ENOENT, "a remove before the reply removed something");
	m = on_open(ERX_FILE_OP_REMOVE, open);
	CHECK(send_record(&a, &m, &rm, &erm) == 0 && rm.word[1] == after, "a remove after the reply carries the old entry");
	CHECK(answer_status(&rm, 0, &done) && drain() == 1, "the remove did not end its open");
	printf("ok moves\n");
}

/*
 * An open's number names no later open: a grant made again on its row goes
 * on from the row's generations, and a table's rows, taken in turn, retire
 * at their last generation.
 */
void
generations(void)
{
	static edge_lane_t a;
	uint32_t o = owner_new(), gi;
	uint64_t g, old, renewed, closed[3], open;
	grant_t *gr;
	int32_t s;
	msg_t m;

	lane_up(&a, 1);
	g = grant_new(o, 1, ERX_FILE_RW, ROOT_TOP, give());
	old = open_now(&a, GRANT(g, "f"), ERX_FILE_ACCESS_READ, &s);
	CHECK(revoke(o, g, &port) == 0 && drain() == 2, "a revoke");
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
		CHECK(revoke(o, g, &port) == 0 && drain() == 1, "a revoke");
		g = grant_new(o, 1, ERX_FILE_RW, ROOT_TOP, give());
		CHECK((grant_row(g) == gi) == (i < 2), "grant %d took the wrong row", i);
	}
	CHECK(core->grant[gi].row.state == ROW_RETIRED, "the grant row did not retire at its last generation");
	printf("ok generations\n");
}

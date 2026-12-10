/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The serving core's host driver (file_serve_driver.h), its modes of an
 * owner's end: its words, its opens, the lanes it rings, the records in
 * flight and the rows left.
 */

#include <errno.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

#include "file_serve_driver.h"

/*
 * Two owners in one runtime, the first restarting: its words come back free,
 * its grants' numbers answer EACCES, its open's number EIO, and its close ok
 * at the core, before and after.
 */
void
owners(void)
{
	static edge_lane_t a, b;
	uint32_t o1 = owner_new(), o2 = owner_new(), o3;
	uint64_t w1 = give(), w2 = give(), g1, g2, g3, kept, ring[4];
	erx_file_carry_t c;
	uint32_t e, n;
	int32_t s;
	msg_t m;

	lane_up(&a, 1);
	lane_up(&b, 2);
	g1 = grant_new(o1, 1, ERX_FILE_RW, ROOT_TOP, w1);
	g2 = grant_new(o2, 2, ERX_FILE_RO, ROOT_SUB, w2);
	CHECK(g1 != g2, "two owners drew the same number");
	m = getattr_msg(GRANT(g1, NULL));
	CHECK(send_record(&a, &m, &c, &e) == 0 && c.owner == o1 && c.word[0] == w1, "the first grant reached another owner");
	CHECK(answer_status(&c, ENOENT, &(served_t){ 0 }), "dropped");
	m = getattr_msg(GRANT(g2, NULL));
	CHECK(send_record(&b, &m, &c, &e) == 0 && c.owner == o2 && c.word[0] == w2, "the second grant reached another owner");
	CHECK(!serve_reply(o1, c.tag, c.op, &(int64_t){ ENOENT }, 8, NULL, 0, NULL, &(erx_file_reply_t){ 0 },
	    (uint8_t[16]){ 0 }, &(served_t){ 0 }), "an owner answered another owner's record");
	CHECK(answer_status(&c, ENOENT, &(served_t){ 0 }), "dropped");
	kept = open_now(&a, GRANT(g1, "k"), ERX_FILE_ACCESS_READ, &s);
	CHECK(s == 0, "an open through the first owner: %d", s);
	CHECK(owner_end(o1, ring, &n, &port) && n == 0, "the first owner did not end");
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
	CHECK(send_record(&a, &m, &c, &e) == CLOSED_AT_CORE, "an ended owner's open does not close at the core");
	m = on_open(ERX_FILE_OP_READ, kept);
	CHECK(call(&a, &m, 0, NULL) == EIO, "a closed open of an ended owner does not answer EIO");
	m = on_open(ERX_FILE_OP_CLOSE, kept);
	CHECK(send_record(&a, &m, &c, &e) == CLOSED_AT_CORE, "a second close of an ended owner's open");
	m = getattr_msg(GRANT(g2, NULL));
	CHECK(send_record(&b, &m, &c, &e) == 0 && c.owner == o2 && c.word[0] == w2, "the second owner's grant changed");
	(void)answer_status(&c, 0, &(served_t){ 0 });
	printf("ok owners\n");
}

/*
 * No row outlives its owner: two grant rows, one lane, and an owner started
 * again 1,000 times, each start granting the client one grant through which
 * it opens a file it never closes but on every other start.
 */
void
orphans(void)
{
	static edge_lane_t a;
	erx_file_carry_t c;
	uint32_t e, n;
	uint64_t ring[1];
	int32_t s;
	msg_t m;

	core_shaped(&(erx_file_shape_t){ .lanes = 1, .owners = 1, .grants = 2, .label_end = UINT64_C(1) << 40 });
	lane_up(&a, 1);
	for (int i = 0; i < 1000; i++) {
		uint32_t o = owner_new();
		uint64_t wg = give(), g = grant_new(o, 1, ERX_FILE_RW, ROOT_TOP, wg), open;

		open = open_now(&a, GRANT(g, "f"), ERX_FILE_ACCESS_READ, &s);
		CHECK(s == 0, "start %d's open: %d", i, s);
		CHECK(owner_end(o, ring, &n, &port) && n == 0, "the owner did not end");
		m = on_open(ERX_FILE_OP_READ, open);
		CHECK(call(&a, &m, 0, NULL) == EIO, "start %d's ended open does not answer EIO at the core", i);
		if (i % 2 == 1) {
			m = on_open(ERX_FILE_OP_CLOSE, open);
			CHECK(send_record(&a, &m, &c, &e) == CLOSED_AT_CORE, "start %d's ended open does not close at the core", i);
		}
		CHECK(drain() == 2 && ledger[wg] == WORD_FREED && ledger[words_next - 1] == WORD_FREED,
		    "start %d's words did not come back free", i);
	}
	holds_nothing();
	all_back();
	CHECK(core->lane[0].caller.state == CALLER_LIVE, "the client's lane ended");
	printf("ok orphans\n");
}

/* An owner's end rings what it wrote: two of three lanes hold its records, one of them two. */
void
rings(void)
{
	static edge_lane_t a, b, d3;
	uint32_t o = owner_new(), ea1, ea2, eb, n;
	uint64_t ga, gb, ring[4];
	erx_file_carry_t c;
	erx_file_reply_t out;
	msg_t m;

	lane_up(&a, 1);
	lane_up(&b, 2);
	lane_up(&d3, 3);
	ga = grant_new(o, 1, ERX_FILE_RW, ROOT_TOP, give());
	gb = grant_new(o, 2, ERX_FILE_RW, ROOT_TOP, give());
	(void)grant_new(o, 3, ERX_FILE_RW, ROOT_TOP, give());
	m = getattr_msg(GRANT(ga, NULL));
	CHECK(send_record(&a, &m, &c, &ea1) == 0, "a getattr did not reach the owner");
	m = getattr_msg(GRANT(ga, "x"));
	CHECK(send_record(&a, &m, &c, &ea2) == 0, "a getattr did not reach the owner");
	m = getattr_msg(GRANT(gb, NULL));
	CHECK(send_record(&b, &m, &c, &eb) == 0, "a getattr did not reach the owner");
	CHECK(owner_end(o, ring, &n, &port), "the owner did not end");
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
void
ending(void)
{
	static edge_lane_t a;
	uint32_t o = owner_new(), o2 = owner_new(), eo, ec, n;
	uint64_t g, g2, open, w, ring[4];
	erx_file_carry_t cm, cc, end, bad, queued;
	served_t done;
	erx_file_reply_t out;
	int32_t s;
	msg_t m;

	lane_up(&a, 1);
	g = grant_new(o, 1, ERX_FILE_RW, ROOT_TOP, give());
	g2 = grant_new(o2, 1, ERX_FILE_RW, ROOT_TOP, give());
	(void)open_now(&a, GRANT(g2, "e"), ERX_FILE_ACCESS_READ, &s);
	open = open_now(&a, GRANT(g2, "q"), ERX_FILE_ACCESS_READ, &s);
	CHECK(revoke(o2, g2, &port) == 0 && take_next(&end) && end.end == ERX_FILE_END_OPEN,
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
	CHECK(send_record(&a, &m, &cc, &ec) == 0, "a close did not reach the owner");
	owner_takes(&cc);
	m = open_msg(GRANT(g, "m"), ERX_FILE_ACCESS_READ, 0);
	CHECK(send_record(&a, &m, &cm, &eo) == 0, "an open did not reach the owner");
	CHECK(owner_end(o, ring, &n, &port) && n == 1 && ring[0] == a.label, "the owner's end rang wrongly");
	CHECK(client_status(&a, ec, &out) == EIO && client_status(&a, eo, &out) == EIO,
	    "a close or an open at its owner's end was not answered EIO");
	CHECK(!answer_status(&cc, 0, &done) && !answer_made(&cm, 1, false, w = give(), &done),
	    "an ended owner's answer was taken");
	freed(w);
	CHECK(drain() == 1, "the ended owner's rows held more than the grant's word");
	holds_nothing();
	all_back();
	printf("ok ending\n");
}

/*
 * A lane down while its record is with the owner, then the owner's end:
 * the owner's end finishes the detached record, and the lane's index is
 * free once that and the lane's end are both gone.
 */
void
ownerlane(void)
{
	static edge_lane_t a;
	uint64_t ring[4];
	uint32_t o = owner_new(), e, nring;
	erx_file_carry_t c;
	msg_t m;

	lane_up(&a, 1);
	m = getattr_msg(GRANT(grant_new(o, 1, ERX_FILE_RW, ROOT_TOP, give()), "f"));
	CHECK(send_record(&a, &m, &c, &e) == 0, "the getattr not handed to its owner");
	CHECK(lane_down(a.label, &port), "connection_down refused");
	caller_ends = 0;
	drain();
	CHECK(caller_ends == 1 && core->lane[0].caller.state == CALLER_ENDED,
	    "the lane's index free while its record is with the owner");
	CHECK(owner_end(o, ring, &nring, &port) && nring == 0, "the owner's end refused, or rang an ended lane");
	drain();
	CHECK(core->lane[0].caller.state == CALLER_FREE, "the lane's index not free after its owner's end");
	words_let_go();
	holds_nothing();
	printf("ok ownerlane\n");
}

/*
 * An owner's end with a core open on a row a report emptied: the core open
 * goes, its row's open and every other row's word come back once, and every
 * row is free after.
 */
void
ownerend(void)
{
	static edge_lane_t a;
	uint32_t ow, e, nring;
	uint64_t g, ring[1];
	erx_file_reply_t out;
	erx_file_carry_t c;
	erx_file_offer_t of = { .report = { .npaths = 1, .paths = (const uint64_t[]){ 11 } } };

	ow = owner_shaped(SHAPE(64 * 1024, 0));
	lane_up(&a, 1);
	g = grant_new(ow, 1, ERX_FILE_RW, ROOT_TOP, give());
	edge_reserve_give(core, 4);
	tree_filled(&a, g);
	CHECK(at_core(&a, M(open_msg(GRANT(g, "f"), ERX_FILE_ACCESS_READ, 0)), &out) == 0, "a core open");
	CHECK(reaches(&a, M(getattr_msg(GRANT(g, "d", "x"))), &c, &e, &out), "a walk past an empty name");
	CHECK(offer_reply(&c, ENOENT, NULL, &of).ok, "the report's reply was not answered");
	(void)client_status(&a, e, &out);
	drain();
	CHECK(owner_end(ow, ring, &nring, &port), "the owner's end refused");
	drain();
	for (uint32_t n = 0; n < core->node_fresh; n++)
		CHECK(core->node[n].row.state == ROW_FREE, "node row %u in state %u after its owner's end", n,
		    core->node[n].row.state);
	CHECK(core->queue_head == QUEUE_NONE, "the queue is not empty");
	printf("ok ownerend\n");
}

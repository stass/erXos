/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The serving core's host driver (file_serve_driver.h), its modes of the row
 * state machine and the node rows: the table, the port's triggers,
 * release/1, the node rows' words and their names.
 */

#include <errno.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

#include "file_serve_driver.h"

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
void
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
 * The node table follows the shares: 100,000 rows made and closed one after
 * another, at most four at once, with a core open held on two throughout: the
 * rows the table has ever written stay at the most in use at once, six.
 */
void
table(void)
{
	uint32_t o = owner_new(), held[2], live[4];

	for (uint32_t i = 0; i < 2; i++) {
		held[i] = node_make(o, i, give());
		erx_file_node_hold(core, NAME(held[i]), NODE_CORE_OPEN);
	}
	for (uint32_t i = 0; i < 100000; i++) {
		if (i >= 4) {
			erx_file_node_empty(core, NAME(live[i % 4]));
			CHECK(edge(step_mark()) == 1, "row %u's close was not handed on", i);
		}
		live[i % 4] = node_make(o, 10 + i, give());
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
void
triggers(void)
{
	static edge_lane_t a, b;
	uint32_t o = owner_new(), e, n;
	uint64_t g, ring[4];
	erx_file_carry_t c;
	served_t done;
	int32_t s;
	msg_t m;

	lane_up(&a, 1);
	lane_up(&b, 2);
	/* revoke/2: the open's close, then by reply/2 the grant's end record. */
	g = grant_new(o, 1, ERX_FILE_RW, ROOT_TOP, give());
	(void)open_now(&a, GRANT(g, "f"), ERX_FILE_ACCESS_READ, &s);
	CHECK(s == 0 && revoke(o, g, &port) == 0 && edge(port) == 2, "revoke/2's end records");
	/* reply/2: an open answered after its grant was taken back is made ending, its close queued. */
	g = grant_new(o, 1, ERX_FILE_RW, ROOT_TOP, give());
	m = open_msg(GRANT(g, "f"), ERX_FILE_ACCESS_READ, 0);
	CHECK(send_record(&a, &m, &c, &e) == 0, "the open did not reach the owner");
	CHECK(revoke(o, g, &port) == 0 && edge(port) == 0, "revoke/2 queued with an open being made");
	CHECK(answer_made(&c, 1, false, give(), &done) && edge(done.port) == 2, "reply/2's end records");
	/* connection_down: a grant with no open ends at once. */
	(void)grant_new(o, 2, ERX_FILE_RW, ROOT_TOP, give());
	CHECK(lane_down(b.label, &port) && edge(port) == 1, "connection_down's end record");
	/* A node row's close waits for the record on its row's open with the owner. */
	n = node_make(o, 7, give());
	erx_file_node_hold(core, NAME(n), NODE_RECORD);
	erx_file_node_empty(core, NAME(n));
	CHECK(!step_mark() && core->queue_head == ROW_NONE, "a node row's close queued while a record on its open is out");
	erx_file_node_let(core, NAME(n), NODE_RECORD);
	CHECK(edge(step_mark()) == 1, "the node row's close after the record's answer");
	/* release/1 hands its row's open back in its answer and queues nothing. */
	n = node_make(o, 8, give());
	CHECK(release_row(o, &done) && !done.port && edge(done.port) == 0, "release/1 queued");
	back(done.back.word);
	/* The owner's end: a grant and a node row, each word queued free. */
	(void)grant_new(o, 1, ERX_FILE_RW, ROOT_TOP, give());
	(void)node_make(o, 9, give());
	CHECK(owner_end(o, ring, &e, &port) && edge(port) == 2, "the owner's end's words");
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
void
release(void)
{
	uint32_t o = owner_new(), n[6], again;
	served_t done;
	uint64_t w;

	for (uint32_t i = 0; i < 6; i++)
		n[i] = node_make(o, 500 + i, give());
	erx_file_node_hold(core, NAME(n[1]), NODE_CORE_OPEN);
	erx_file_node_hold(core, NAME(n[2]), NODE_RECORD);
	erx_file_node_touch(core, NAME(n[0]));
	const uint32_t order[4] = { n[3], n[4], n[5], n[0] };

	for (uint32_t i = 0; i < 4; i++) {
		w = core->node[order[i]].row.word;
		CHECK(release_row(o, &done) && done.back.kind == ERX_FILE_BACK_CLUNK && done.back.word == w,
		    "release %u did not let the least recently used idle row go", i);
		back(w);
		CHECK(!done.port && core->queue_head == ROW_NONE, "a released row was sent a close");
		CHECK(core->node[order[i]].row.state == ROW_FREE, "a released row is not free in its own step");
	}
	CHECK(!release_row(o, &done) && done.back.kind == ERX_FILE_BACK_NONE,
	    "release/1 let go a row with a core open or a record with the owner");
	again = node_make(o, 500, give());
	CHECK(again == order[3] && core->node[again].row.state == ROW_LIVE, "a released node's fill made no row");
	erx_file_node_let(core, NAME(n[2]), NODE_RECORD);
	w = core->node[n[2]].row.word;
	CHECK(release_row(o, &done) && done.back.word == w, "the row whose record was answered was not let go");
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
void
nodewords(void)
{
	uint32_t o = owner_new(), n[5], k, nring;
	uint64_t ring[4];
	erx_file_carry_t sent;
	served_t done;
	bool told;

	for (uint32_t i = 0; i < 5; i++)
		n[i] = node_make(o, 300 + i, give());
	for (uint32_t i = 0; i < 5; i++)
		erx_file_node_empty(core, NAME(n[i]));
	CHECK(edge(step_mark()) == 5, "a report of the whole tree did not close every row");
	for (uint32_t i = 0; i < 4; i++)
		n[i] = node_make(o, 400 + i, give());
	erx_file_node_hold(core, NAME(n[3]), NODE_CORE_OPEN);
	erx_file_node_empty(core, NAME(n[0]));
	CHECK(step_mark() && take_next(&sent) && sent.end == ERX_FILE_END_NODE, "no node row's close");
	CHECK(!take_next(&(erx_file_carry_t){ 0 }), "more than the close was queued");
	owner_takes(&sent);
	erx_file_node_empty(core, NAME(n[1]));
	erx_file_node_empty(core, NAME(n[3]));
	/* The close queued here was told of; the owner's end adds to a queue the port already knows of. */
	told = step_mark();
	CHECK(owner_end(o, ring, &nring, &port) && (k = edge(port || told)) == 3,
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
void
names(void)
{
	uint32_t o = owner_new();
	node_name_t old, now;
	served_t done;
	uint64_t w = give();

	old = erx_file_node_make(core, o, 1, w);
	CHECK(release_row(o, &done) && done.back.word == w, "release/1 did not let the row go");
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

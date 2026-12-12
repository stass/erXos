/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The serving core's host driver (file_serve_driver.h), its modes of lanes
 * and their records: a lane's grants and labels, an open's qid, a cancel,
 * the take of a record and a record in flight at its lane's end.
 */

#include <errno.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

#include "file_serve_driver.h"

/* The table an image starts with: no entry, which reaches nothing. */
static erx_file_ns_t no_ns;
#define	START	(&(const erx_file_start_t){ .ns = &no_ns })

/* A grant needs a live lane, a domain has one live lane, and the grant rows bound the grants. */
void
lanes(void)
{
	static edge_lane_t a, twin, again;
	uint32_t o = owner_new();
	uint64_t n;

	CHECK(erx_file_grant(core, o, 1, ERX_FILE_RW, ROOT_TOP, 1, &n) == ENOTCONN,
	    "a grant made for a domain never connected");
	lane_up(&a, 1);
	CHECK(!edge_lane_up(core, &twin, 1), "a second live lane for one domain");
	(void)grant_new(o, 1, ERX_FILE_RW, ROOT_TOP, give());
	CHECK(lane_down(a.label, &port), "the lane did not end");
	CHECK(drain() == 1, "the lane's end did not bring its grant's end record");
	CHECK(erx_file_grant(core, o, 1, ERX_FILE_RW, ROOT_TOP, 1, &n) == ENOTCONN,
	    "a grant made for a domain whose lane ended");
	lane_up(&again, 1);
	for (uint32_t g = 0; g < core->grants; g++)
		(void)grant_new(o, 1, ERX_FILE_RO, ROOT_TOP, give());
	CHECK(erx_file_grant(core, o, 1, ERX_FILE_RO, ROOT_TOP, 1, &n) == ENFILE, "a grant with every row taken");
	CHECK(lane_down(again.label, &port), "the lane did not end");
	CHECK(drain() == core->grants, "the lane's end did not end its grants");
	holds_nothing();
	all_back();
	printf("ok lanes\n");
}

/* One label space: images and lanes are entries of one caller table. */
void
labels(void)
{
	static edge_lane_t a;
	static _Alignas(4096) erx_file_cell_t cells[EDGE_POS];
	static _Alignas(4096) uint8_t slots[EDGE_POS * EDGE_SLOT];
	erx_file_shape_t sh = { .images = 2, .lanes = 2, .owners = 1, .grants = 1, .label_end = UINT64_C(1) << 40 };
	erx_file_area_t area = { .cells = cells, .slots = slots, .nslots = 1 };
	uint64_t image, g;
	uint64_t call_args[4] = { 0 };
	erx_file_answer_t ans;
	erx_file_carry_t c;
	served_t done;
	uint32_t e, o;
	int32_t status;
	msg_t m;

	core_shaped(&sh);
	CHECK(erx_file_image_start(core, &area, ERX_FILE_OWNER_SESSION, START, &image), "no image");
	lane_up(&a, 1);
	CHECK(image != a.label, "the first image and the first lane share a label");
	CHECK(lane_stepped(image, 0, &c) == LANE_NOTHING, "a lane's step took an image's label");
	CHECK(!erx_file_step(core, a.label, call_args, sizeof(call_args), 0, &ans).port, "an image's step took a lane's label");
	memcpy(&status, ans.head, sizeof(status));
	CHECK(status == EINVAL, "an image's step took a lane's label");
	o = owner_new();
	g = grant_new(o, 1, ERX_FILE_RW, ROOT_TOP, give());
	m = getattr_msg(GRANT(g, NULL));
	CHECK(send_record(&a, &m, &c, &e) == 0, "a getattr did not reach the owner");
	CHECK(answer_status(&c, ENOENT, &done) && done.ring == a.label, "a lane's reply rang another caller");
	printf("ok labels\n");
}

/* An open keeps the qid of what it opened: an open's last, a held mkdir's made node's. */
void
qids(void)
{
	static edge_lane_t a;
	static _Alignas(8) uint8_t h[64];
	uint32_t o = owner_new(), e;
	uint64_t g, file, dir, held, w;
	uint64_t dropped;
	erx_file_carry_t c;
	served_t done;
	erx_file_reply_t out;
	const open_row_t *row;
	msg_t m;

	lane_up(&a, 1);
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
	CHECK(send_record(&a, &m, &c, &e) == 0, "an open did not reach the owner");
	dropped = erx_file_dropped(core);
	memset(h, 0, sizeof(h));
	w = give();
	CHECK(!serve_reply(c.owner, c.tag, c.op, h, sizeof(erx_file_open_reply_t), h, 0, &w, &out,
	    (uint8_t[ERX_FILE_COPY_MAX]){ 0 }, &done) && erx_file_dropped(core) == dropped + 1,
	    "an ok open with no qid was taken");
	freed(w);
	CHECK(answer_status(&c, ENOENT, &done) && client_status(&a, e, &out) == ENOENT, "the open's errno");
	printf("ok qids\n");
}

/*
 * A cancel never overtakes its record, the serving core's part: a record on
 * a wait entry cancelled while it is still queued, and one the core takes
 * with its cancel, each reach the owner first and their cancel right after,
 * naming them.
 */
void
lanecancel(void)
{
	static edge_lane_t a;
	uint32_t o = owner_new(), e = ERX_FILE_RECORDS;
	erx_file_carry_t rec, can;
	erx_file_reply_t out;
	served_t done;
	uint64_t g;
	msg_t m;

	lane_up(&a, 1);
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
		CHECK(take_next(&rec) && rec.end == ERX_FILE_END_NONE && rec.op == ERX_FILE_OP_GETATTR,
		    "the record did not come first");
		CHECK(take_next(&can) && can.op == ERX_FILE_OP_CANCEL && can.tag.entry == rec.tag.entry &&
		    can.tag.generation == rec.tag.generation, "the cancel did not follow its record");
		CHECK(!take_next(&can), "more queued than a record and its cancel");
		CHECK(answer_status(&rec, EINTR, &done) && client_status(&a, e, &out) == EINTR, "the record not answered");
	}
	CHECK(revoke(o, g, &port) == 0 && edge(port) == 1, "the grant's end record");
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
void
takes(void)
{
	static edge_lane_t a;
	static erx_file_message_t m;
	uint32_t o = owner_new();
	uint64_t gw = give(), g, open, ow;
	erx_file_reply_t out;
	served_t done;
	int32_t s;
	msg_t w;

	lane_up(&a, 1);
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
	(void)client_status(&a, 0, &out);
	/* A shorter record into the same message leaves nothing of the longer one. */
	w = getattr_msg(GRANT(g, "f"));
	lane_put(&a, &w, 1);
	CHECK(erx_file_lane_step(core, a.label, 1).ok && erx_file_next(core, &m) &&
	    m.carry.op == ERX_FILE_OP_GETATTR, "the getattr not taken");
	CHECK(m.extent == 3 && bytes_are(&m, 0, sizeof(m.bytes), 0), "a longer message's bytes stayed");
	CHECK(answer_status(&m.carry, EIO, &done), "the getattr's answer was dropped");
	(void)client_status(&a, 1, &out);
	/* A record queued before its grant is taken back is taken first, with the grant's word and the open's. */
	w = write_msg(open, 0x11, 8);
	lane_put(&a, &w, 2);
	CHECK(erx_file_lane_step(core, a.label, 2).ok, "the write not queued");
	CHECK(revoke(o, g, &port) == 0, "the revoke refused");
	CHECK(erx_file_next(core, &m) && m.carry.end == ERX_FILE_END_NONE && m.carry.word[0] == gw &&
	    m.carry.word[1] == ow, "the record not taken first with its rows' words");
	CHECK(answer_status(&m.carry, EIO, &done), "the write's answer was dropped");
	drain();
	CHECK(ledger[gw] == WORD_CLUNKED && ledger[ow] == WORD_CLUNKED, "the grant's and the open's words not back");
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
void
lanedown(void)
{
	static edge_lane_t a;
	static erx_file_message_t m;
	uint32_t o = owner_new();
	erx_file_message_t rec;
	served_t done;
	uint64_t g, open;
	int32_t s;
	msg_t w;

	lane_up(&a, 1);
	g = grant_new(o, 1, ERX_FILE_RW, ROOT_TOP, give());
	open = open_now(&a, GRANT(g, "f"), ERX_FILE_ACCESS_WRITE, &s);
	CHECK(open != 0, "no open: %d", s);
	w = write_msg(open, 0x5a, 512);
	lane_put(&a, &w, 0);
	CHECK(erx_file_lane_step(core, a.label, 0).ok, "the write not queued");
	CHECK(lane_down(a.label, &port), "connection_down refused");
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

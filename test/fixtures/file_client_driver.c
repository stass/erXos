/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The client core over record lanes (liberx/erx_file_client.c,
 * docs/design-file-requests.md, "Record lanes", "Admission" and "Tests"):
 * a session's core whose programs' records go to another domain's serving
 * core, a stand-in of which takes them at its lane end and answers them as
 * each mode tells it.  Modes, one per run:
 *
 *   count	"One count of work entries": three images each send 16 reads; the
 *		server never holds more than ERX_FILE_RECORDS, the rest wait in
 *		the client, an ended image's reads are cancelled and their entries
 *		freed only at their answers, and every other read is answered once,
 *		none EAGAIN.
 *   held	"A held read holds up nothing": 16 reads of a stream answered held
 *		go again on wait entries; reads of a stored file are answered
 *		meanwhile; a seventeenth stream read waits in the client on no
 *		work entry and is sent when a held one is answered.
 *   stopped	"A stopped reader stops no owner", its client's half: the first client domain takes
 *		no reply while the server answers its 16 reads and the second's 100,
 *		which it answers out of order; then the first's arrive once each.
 *   replies	"A reply is held to its request": a reply with more bytes than
 *		asked, of another generation, at an entry with no record, from a
 *		local owner, or again once taken, completes nothing.
 *   ends	An owner's end at the server and the server domain's end: every
 *		record in flight or waiting answers EIO, each image's doorbell once.
 */

#include <errno.h>
#include <stdatomic.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include <erx/file_core.h>
#include <erx/file_lane.h>
#include <erx/file_record.h>

#include "erx_file_core_impl.h"

#define	CHECK(cond, ...) do {						\
	if (!(cond)) {							\
		fprintf(stderr, "%s:%d: ", __FILE__, __LINE__);		\
		fprintf(stderr, __VA_ARGS__);				\
		fputc('\n', stderr);					\
		exit(1);						\
	}								\
} while (0)

#define	POS	ERX_FILE_LANE_POSITIONS
#define	SLOT	ERX_PROG_DATA_SLOT_BYTES
#define	WORK	ERX_FILE_RECORDS
#define	IMAGES	3
#define	STREAM	7	/* the open of the stand-in's stream file, whose reads it holds */
#define	STORED	3	/* the open of a stored file, whose reads it answers */

/* A program image's data area as its session maps it. */
typedef struct area {
	_Alignas(4096) erx_file_cell_t	cells[ERX_PROG_DATA_SLOTS_MAX];
	uint8_t		slots[ERX_PROG_DATA_SLOTS_MAX * SLOT];
} area_t;

/* A pair of lanes: index 0 the client's, written by its core, 1 the server's; and both ends. */
typedef struct lanes {
	_Alignas(4096) erx_file_cell_t	cells[2][POS];
	_Alignas(4096) uint8_t	slots[2][POS * SLOT];
	_Alignas(16) uint8_t	cmem[4096];
	_Alignas(16) uint8_t	smem[4096];
	erx_file_lane_client_t	*client;
	erx_file_lane_server_t	*server;
} lanes_t;

/* The stand-in serving core at one lane: what it holds at each position. */
typedef struct stand_in {
	lanes_t			*lanes;
	bool			held[POS];
	bool			cancelled[POS];
	erx_file_tag_t		tag[POS];
	erx_file_record_t	rec[POS];
	uint8_t			copy[POS][ERX_FILE_RECORD_COPY_MAX];
	uint32_t		most;		/* the most records it held at once */
} stand_in_t;

/* A client domain: its core, its images and its one server. */
typedef struct client {
	erx_file_core_t	*core;
	area_t		*area[IMAGES];
	uint64_t	label[IMAGES];
	uint32_t	server;
	stand_in_t	srv;
} client_t;

static erx_file_ns_t no_ns;
#define	START	(&(const erx_file_start_t){ .ns = &no_ns })

static void *
zalloc(size_t align, size_t size)
{
	void *p;

	CHECK(posix_memalign(&p, align, size) == 0, "no memory");
	memset(p, 0, size);
	return (p);
}

static void
client_new(client_t *k)
{
	const erx_file_shape_t shape = { .images = IMAGES, .servers = 1, .label_end = UINT64_C(4) << 16 };
	lanes_t *l = zalloc(4096, sizeof(*l));
	erx_file_area_t out = { .cells = l->cells[0], .slots = l->slots[0], .nslots = POS };
	erx_file_area_t in = { .cells = l->cells[1], .slots = l->slots[1], .nslots = POS };

	memset(k, 0, sizeof(*k));
	k->core = erx_file_core_init(zalloc(64, erx_file_core_size(&shape)), &shape);
	CHECK(k->core != NULL, "init refused");
	for (int i = 0; i < IMAGES; i++) {
		erx_file_area_t a;

		k->area[i] = zalloc(4096, sizeof(area_t));
		CHECK(erx_file_area_of(k->area[i], sizeof(area_t), ERX_PROG_DATA_SLOTS_MAX, &a) == ERX_OK, "no area");
		CHECK(erx_file_image_start(k->core, &a, ERX_FILE_OWNER_SESSION, START, &k->label[i]), "image %d", i);
	}
	l->client = erx_file_lane_client_init(l->cmem, &out, &in);
	l->server = erx_file_lane_server_init(l->smem, &in, &out);
	CHECK(l->client != NULL && l->server != NULL, "the ends refused their lanes");
	CHECK(erx_file_server_up(k->core, l->client, 7, &k->server), "no server");
	CHECK(!erx_file_server_up(k->core, l->client, 7, &(uint32_t){ 0 }), "a second server for one domain");
	k->srv.lanes = l;
}

/* Image i sends a read of open, of count bytes, on its slot as record number. */
static void
read_send(client_t *k, int i, uint8_t slot, uint32_t number, uint64_t open, uint32_t count)
{
	erx_file_read_head_t h = { .op = ERX_FILE_OP_READ, .version = ERX_FILE_RECORD_VERSION, .open = open,
	    .count = count };
	uint32_t place = erx_file_image_place(k->core, i, slot);
	erx_file_record_t r;
	erx_file_effects_t fx;

	CHECK(erx_file_record_decode(ERX_FILE_OWNER, &h, sizeof(h), k->area[i]->slots + (size_t)slot * SLOT, SLOT,
	    k->core->room[place].copy, &r), "the test's read does not decode");
	fx = erx_file_server_run(k->core, k->label[i], slot, number, k->server, &r);
	CHECK(fx.ok, "image %d's read on slot %u refused", i, slot);
}

/* The stand-in takes what its lane holds: each record, held at once or, on a work entry of its stream, answered held. */
static uint32_t
take(stand_in_t *s)
{
	uint32_t n = 0, now = 0;

	for (uint32_t p = 0; p < POS; p++) {
		erx_file_tag_t tag;

		switch (erx_file_lane_take(s->lanes->server, p, s->copy[p], &s->rec[p], &tag)) {
		case ERX_FILE_LANE_RECORD:
		case ERX_FILE_LANE_RECORD_CANCELLED:
			CHECK(!s->held[p], "a record admitted over one held at %u", p);
			s->held[p] = true;
			s->cancelled[p] = false;
			s->tag[p] = tag;
			n++;
			break;
		case ERX_FILE_LANE_CANCEL:
			s->cancelled[p] = true;
			break;
		case ERX_FILE_LANE_REFUSED:
			CHECK(false, "a record refused at %u", p);
			break;
		default:
			break;
		}
		now += s->held[p];
	}
	if (now > s->most)
		s->most = now;
	return (n);
}

/* The stand-in answers the record held at p with status, or with count bytes of data at status 0. */
static void
answer(stand_in_t *s, uint32_t p, int32_t status)
{
	static _Alignas(8) uint8_t rslot[SLOT];
	uint8_t rcopy[ERX_FILE_COPY_MAX];
	erx_file_reply_t out;

	CHECK(s->held[p], "no record held at %u", p);
	if (status == 0) {
		erx_file_read_head_t h;
		erx_file_read_reply_t rh = { .data = 4 };

		memcpy(&h, s->rec[p].head, sizeof(h));
		CHECK(h.count >= 4, "a read of fewer than 4 bytes");
		memcpy(rslot, "data", 4);
		CHECK(erx_file_reply_decode(&s->rec[p], &rh, sizeof(rh), rslot, SLOT, rcopy, &out), "the reply does not decode");
	} else {
		out = (erx_file_reply_t){ .status = status, .size = ERX_FILE_STATUS_BYTES };
		memcpy(out.head, &status, sizeof(status));
	}
	CHECK(erx_file_lane_answer(s->lanes->server, s->tag[p], &out, rslot), "the answer at %u not written", p);
	s->held[p] = false;
}

static uint64_t
open_of(const stand_in_t *s, uint32_t p)
{
	erx_file_read_head_t h;

	memcpy(&h, s->rec[p].head, sizeof(h));
	return (h.open);
}

static uint32_t
holding(const stand_in_t *s, uint32_t from, uint32_t to)
{
	uint32_t n = 0;

	for (uint32_t p = from; p < to; p++)
		n += s->held[p];
	return (n);
}

/* The client's look at its server's bell: the images whose doorbells it rings. */
static uint32_t
look(client_t *k)
{
	uint64_t ring[POS];
	uint32_t n;
	erx_file_effects_t fx = erx_file_server_look(k->core, k->server, ring, &n);

	CHECK(fx.ok, "the look refused");
	for (uint32_t i = 0; i < n; i++)
		for (uint32_t j = 0; j < i; j++)
			CHECK(ring[i] != ring[j], "a doorbell rung twice by one look");
	return (n);
}

/* The status image i's slot was answered with for number, or 1 when it holds no answer to number. */
static int32_t
answered(const client_t *k, int i, uint8_t slot, uint32_t number)
{
	const erx_file_cell_t *cell = &k->area[i]->cells[slot];
	int32_t status;

	if (atomic_load_explicit(&cell->sequence, memory_order_acquire) != number)
		return (1);
	memcpy(&status, cell->head, sizeof(status));
	return (status);
}

/* The client's entries with a record on them, from its lane end. */
static uint32_t
busy(const client_t *k, uint32_t from, uint32_t to)
{
	uint32_t n = 0;

	for (uint32_t p = from; p < to; p++)
		n += !erx_file_lane_free(k->srv.lanes->client, p);
	return (n);
}

/* The client's entries with a record on them, from its core's own map. */
static uint32_t
mapped(const client_t *k)
{
	uint32_t n = 0;

	for (uint32_t p = 0; p < POS; p++)
		n += k->core->server[k->server].flight[p] != FLIGHT_NONE;
	return (n);
}

/* Image i's program cancels its record number on slot, through its gate: answered 0. */
static void
program_cancel(client_t *k, int i, uint8_t slot, uint32_t number)
{
	struct { erx_file_call_word_t w; uint16_t op, version; uint32_t zero; } msg = { .w = { .sequence = number,
	    .slot = slot }, .op = ERX_FILE_OP_CANCEL, .version = ERX_FILE_RECORD_VERSION };
	erx_file_answer_t a;
	int32_t status;

	CHECK(erx_file_step(k->core, k->label[i], &msg, sizeof(msg), 0, &a).ok, "the cancel's step refused");
	memcpy(&status, a.head, sizeof(status));
	CHECK(status == 0, "the cancel answered %d", status);
}

static void
drain(client_t *k)
{
	static erx_file_message_t m;

	while (erx_file_next(k->core, &m))
		;
}

static void
count(void)
{
	static client_t k;
	stand_in_t *s = &k.srv;
	uint32_t answers = 0;

	client_new(&k);
	for (int i = 0; i < IMAGES; i++)
		for (uint8_t slot = 0; slot < 16; slot++)
			read_send(&k, i, slot, 1, STORED, 8);
	CHECK(take(s) == WORK && busy(&k, 0, POS) == WORK, "not one count of work entries for the domain");
	/* Image 0 ends while its reads are on entries: each is cancelled and keeps its entry. */
	CHECK(erx_file_image_end(k.core, k.label[0]).bells == 1, "the end's cancels rang no bell");
	(void)take(s);
	for (uint32_t p = 0; p < WORK; p++)
		CHECK(s->cancelled[p], "the ended image's read at %u not cancelled", p);
	CHECK(mapped(&k) == WORK && busy(&k, 0, POS) == WORK, "an entry freed at its cancel");
	/* Image 2 ends while its reads wait in the core: they go, never sent. */
	CHECK(erx_file_image_end(k.core, k.label[2]).bells == 0, "never-sent reads cancelled on the lane");
	while (holding(s, 0, POS) > 0) {
		uint32_t p = 0;

		while (!s->held[p])
			p++;
		answer(s, p, 0);
		answers++;
		(void)look(&k);
		(void)take(s);
		CHECK(holding(s, WORK, POS) == 0, "a read on a wait entry");
	}
	CHECK(s->most == WORK, "the server held %u of the domain's records", s->most);
	CHECK(answers == 2 * 16, "%u answers, not the live image's 16 and the cancelled 16", answers);
	for (uint8_t slot = 0; slot < 16; slot++)
		CHECK(answered(&k, 1, slot, 1) == 0 && answered(&k, 2, slot, 1) == 1, "read %u answered %d, %d", slot,
		    answered(&k, 1, slot, 1), answered(&k, 2, slot, 1));
	CHECK(busy(&k, 0, POS) == 0 && mapped(&k) == 0, "entries kept past their answers");
	/* The ended image's index comes back once its last reply is taken and its end handed on. */
	drain(&k);
	CHECK(erx_file_image_start(k.core, &(erx_file_area_t){ .cells = k.area[0]->cells, .slots = k.area[0]->slots,
	    .nslots = ERX_PROG_DATA_SLOTS_MAX }, ERX_FILE_OWNER_SESSION, START, &k.label[0]), "the ended image's index kept");
	printf("ok count\n");
}

/* The stand-in answers held each read of its stream on a work entry, and keeps those on wait entries. */
static void
stream_held(stand_in_t *s)
{
	for (uint32_t p = 0; p < WORK; p++)
		if (s->held[p] && open_of(s, p) == STREAM)
			answer(s, p, ERX_FILE_STATUS_HELD);
}

static void
held(void)
{
	static client_t k;
	stand_in_t *s = &k.srv;

	client_new(&k);
	for (uint8_t slot = 0; slot < 16; slot++)
		read_send(&k, 0, slot, 1, STREAM, 8);
	(void)take(s);
	stream_held(s);
	(void)look(&k);
	CHECK(busy(&k, 0, WORK) == 0 && busy(&k, WORK, POS) == 16, "the held reads not sent again on wait entries");
	(void)take(s);
	CHECK(holding(s, WORK, POS) == 16 && holding(s, 0, WORK) == 0, "the held reads not held on wait entries");
	/* A program's cancel of a record on a wait entry reaches the server once. */
	program_cancel(&k, 0, 0, 1);
	(void)take(s);
	CHECK(s->cancelled[WORK] && holding(s, WORK, POS) == 16, "the held read's cancel not handed on");
	/* Reads of a stored file go on meanwhile. */
	for (uint8_t slot = 0; slot < 3; slot++) {
		read_send(&k, 1, slot, 1, STORED, 8);
		/* ... and of one on a work entry, nothing. */
		program_cancel(&k, 1, slot, 1);
		CHECK(take(s) == 1, "the stored file's read %u not sent", slot);
		for (uint32_t p = 0; p < WORK; p++)
			if (s->held[p]) {
				CHECK(!s->cancelled[p], "a work entry's record cancelled by its program");
				answer(s, p, 0);
			}
		CHECK(look(&k) == 1 && answered(&k, 1, slot, 1) == 0, "the stored file's read %u not answered", slot);
	}
	/* A seventeenth stream read, held, waits in the client on no work entry. */
	read_send(&k, 2, 0, 1, STREAM, 8);
	(void)take(s);
	stream_held(s);
	CHECK(look(&k) == 0 && answered(&k, 2, 0, 1) == 1, "the seventeenth read answered");
	CHECK(busy(&k, 0, WORK) == 0 && busy(&k, WORK, POS) == 16, "the seventeenth read holds an entry");
	answer(s, WORK + 3, 0);
	CHECK(look(&k) == 1 && answered(&k, 0, 3, 1) == 0, "the held read answered not published");
	CHECK(take(s) == 1 && s->held[WORK + 3] && open_of(s, WORK + 3) == STREAM,
	    "the seventeenth read not sent on the freed wait entry");
	printf("ok held\n");
}

static void
stopped(void)
{
	static client_t first, second;
	stand_in_t *a = &first.srv, *b = &second.srv;

	client_new(&first);
	client_new(&second);
	for (uint8_t slot = 0; slot < 16; slot++)
		read_send(&first, 0, slot, 1, STORED, 8);
	CHECK(take(a) == 16, "the first domain's reads not sent");
	for (uint32_t p = 0; p < WORK; p++)
		answer(a, p, 0);
	/* The first domain takes nothing; the second's reads, two a round, answered out of order. */
	for (uint32_t round = 1; round <= 50; round++) {
		read_send(&second, 0, 0, round, STORED, 8);
		read_send(&second, 0, 1, round, STORED, 8);
		CHECK(take(b) == 2, "round %u not sent", round);
		answer(b, 1, 0);
		CHECK(look(&second) == 1 && answered(&second, 0, 1, round) == 0, "round %u's second read", round);
		answer(b, 0, 0);
		CHECK(look(&second) == 1 && answered(&second, 0, 0, round) == 0, "round %u's first read", round);
	}
	CHECK(holding(a, 0, POS) == 0 && holding(b, 0, POS) == 0, "the server holds a record");
	CHECK(look(&first) == 1, "the first domain's replies not taken");
	for (uint8_t slot = 0; slot < 16; slot++)
		CHECK(answered(&first, 0, slot, 1) == 0, "the first domain's read %u", slot);
	CHECK(look(&first) == 0 && busy(&first, 0, POS) == 0, "a reply taken twice");
	printf("ok stopped\n");
}

/* The peer writes word at position p of its lane, a reply head of status and data. */
static void
forge(client_t *k, uint32_t p, uint64_t word, int32_t status, uint32_t data)
{
	erx_file_cell_t *cell = &k->srv.lanes->cells[1][p];
	erx_file_read_reply_t rh = { .status = status, .data = data };

	memcpy(cell->head, &rh, sizeof(rh));
	atomic_store_explicit(&cell->sequence, word, memory_order_release);
}

static void
replies(void)
{
	static client_t k;
	stand_in_t *s = &k.srv;
	const erx_file_lane_client_t *end;
	uint64_t dropped;
	uint32_t e;
	erx_file_reply_t out;
	uint8_t copy[ERX_FILE_COPY_MAX];
	static _Alignas(8) uint8_t empty[8];

	client_new(&k);
	end = s->lanes->client;
	read_send(&k, 0, 0, 1, STORED, 8);
	CHECK(take(s) == 1, "the read not sent");
	dropped = erx_file_lane_dropped(end);
	/* More bytes than asked: the read asked 8. */
	forge(&k, 0, 2, 0, 16);
	CHECK(look(&k) == 0 && erx_file_lane_dropped(end) == ++dropped, "a reply past its count taken");
	/* Another generation. */
	forge(&k, 0, 4, 0, 4);
	CHECK(look(&k) == 0 && erx_file_lane_dropped(end) == ++dropped, "a reply of another generation taken");
	/* An entry with no record. */
	forge(&k, 5, 2, 0, 4);
	CHECK(look(&k) == 0 && answered(&k, 0, 0, 1) == 1, "a reply at an entry with no record taken");
	/* Another party: a local owner's reply to the record's tag. */
	e = k.core->image[0].slot[0].entry;
	CHECK(!erx_file_reply(k.core, ERX_FILE_OWNER_NONE, (erx_file_tag_t){ .entry = e,
	    .generation = k.core->flight[e].generation }, ERX_FILE_OP_READ, &(erx_file_read_reply_t){ 0 },
	    sizeof(erx_file_read_reply_t), empty, 0, &out, copy).ok && answered(&k, 0, 0, 1) == 1, "a local owner's reply completed a lane's record");
	CHECK(k.core->flight[e].live, "the lane's record let go");
	answer(s, 0, 0);
	CHECK(look(&k) == 1 && answered(&k, 0, 0, 1) == 0, "the record's own reply not taken");
	/* The same reply again, and once the entry carries the next record. */
	forge(&k, 0, 2, 0, 4);
	CHECK(look(&k) == 0, "a duplicate taken");
	dropped = erx_file_lane_dropped(end);
	read_send(&k, 0, 0, 2, STORED, 8);
	CHECK(take(s) == 1, "the second read not sent");
	forge(&k, 0, 2, 0, 4);
	CHECK(look(&k) == 0 && answered(&k, 0, 0, 2) == 1 && erx_file_lane_dropped(end) == dropped,
	    "the first read's reply taken for the second");
	printf("ok replies\n");
}

static void
ends(void)
{
	static client_t k;
	stand_in_t *s = &k.srv;
	uint64_t ring[IMAGES * ERX_PROG_DATA_SLOTS_MAX];
	uint32_t n;
	erx_file_read_head_t h = { .op = ERX_FILE_OP_READ, .version = ERX_FILE_RECORD_VERSION, .open = STORED, .count = 8 };
	erx_file_record_t r;

	client_new(&k);
	for (uint8_t slot = 0; slot < 16; slot++)
		read_send(&k, 0, slot, 1, STORED, 8);
	read_send(&k, 1, 0, 1, STORED, 8);
	read_send(&k, 1, 1, 1, STORED, 8);
	(void)take(s);
	/* The owner's end: what it held answers EIO, and the reads waiting go on. */
	for (uint32_t p = 0; p < WORK; p++)
		answer(s, p, ERX_FILE_EIO);
	CHECK(look(&k) == 1, "the owner's end rang not image 0's doorbell once");
	for (uint8_t slot = 0; slot < 16; slot++)
		CHECK(answered(&k, 0, slot, 1) == ERX_FILE_EIO, "read %u not answered EIO", slot);
	CHECK(take(s) == 2, "the waiting reads not sent at the owner's end");
	for (uint8_t slot = 0; slot < 16; slot++)
		read_send(&k, 0, slot, 2, STORED, 8);
	CHECK(busy(&k, 0, POS) == WORK, "not every work entry taken");
	/* The domain's end: every read on an entry or waiting answers EIO. */
	CHECK(erx_file_server_down(k.core, k.server, ring, &n).ok && n == 2, "the end rang %u doorbells", n);
	for (uint8_t slot = 0; slot < 16; slot++)
		CHECK(answered(&k, 0, slot, 2) == ERX_FILE_EIO, "read %u not answered EIO at the end", slot);
	CHECK(answered(&k, 1, 0, 1) == ERX_FILE_EIO && answered(&k, 1, 1, 1) == ERX_FILE_EIO,
	    "image 1's reads not answered EIO at the end");
	CHECK(erx_file_record_decode(ERX_FILE_OWNER, &h, sizeof(h), k.area[1]->slots, SLOT,
	    k.core->room[erx_file_image_place(k.core, 1, 2)].copy, &r), "the read does not decode");
	CHECK(!erx_file_server_run(k.core, k.label[1], 2, 1, k.server, &r).ok, "a record sent to an ended server");
	CHECK(!erx_file_server_look(k.core, k.server, ring, &n).ok, "an ended server looked at");
	printf("ok ends\n");
}

int
main(int argc, char **argv)
{
	static const struct { const char *name; void (*run)(void); } modes[] = {
		{ "count", count }, { "held", held }, { "stopped", stopped }, { "replies", replies }, { "ends", ends }
	};

	for (size_t i = 0; argc == 2 && i < sizeof(modes) / sizeof(modes[0]); i++)
		if (strcmp(argv[1], modes[i].name) == 0) {
			modes[i].run();
			return (0);
		}
	fprintf(stderr, "usage: file_client_driver count|held|stopped|replies|ends\n");
	return (2);
}

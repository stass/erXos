/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The record lane's host driver (liberx/erx_file_lane.c,
 * docs/design-file-requests.md, "Record lanes" to "A generation never
 * wraps"), run by test/host/erx_file_lane_test.rb, one mode for each test:
 *
 * position: "A position, exhaustively".  Both ends of one wait entry, from
 *   generation 2^63 - 3 to the last, under every interleaving of the
 *   client's send, cancel and look, the serving core's look and answer, and
 *   a peer that writes any of the window's words, stale and future ones
 *   among them, to either lane's word at any time.  Each step is checked
 *   against what the ends handed on, and an honest pair must always end
 *   with the entry retired.
 *
 * reads: a write's round trip, a setxattr, a cancelled read, held on a wait entry, a
 *   cancel record, a record past its slot and a reply past its slot, each
 *   call made with every load of the lanes counted: no word of either lane
 *   is loaded twice in one call, none of a position's head or slot before
 *   its word, and a record or reply whose sizes pass its slot is refused
 *   before a byte past the slot is read.  The decoder reads a taken
 *   record's tail in the client's slot: a field it interprets once, a
 *   write's bytes and an attribute's value never.
 *
 * Every source of the test is built with file_lane_loads.h forced in, so
 * file_lane_load below sees each atomic load.
 */

#include <errno.h>
#include <stdatomic.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "erx_file_lane_impl.h"

#define	POSITIONS	ERX_FILE_LANE_POSITIONS
#define	SLOT		ERX_PROG_DATA_SLOT_BYTES
#define	LAST		ERX_FILE_LANE_GENERATION_LAST
/* The wait entry the exploration runs on, and where its generations start. */
#define	ENTRY		ERX_FILE_RECORDS
#define	START		(LAST - 3)

#define	CHECK(cond, ...) do {						\
	if (!(cond)) {							\
		fprintf(stderr, "FAIL %s:%d: ", __FILE__, __LINE__);	\
		fprintf(stderr, __VA_ARGS__);				\
		fputc('\n', stderr);					\
		exit(1);						\
	}								\
} while (0)

static _Alignas(4096) erx_file_cell_t client_cells[POSITIONS], server_cells[POSITIONS];
static _Alignas(4096) uint8_t client_slots[POSITIONS * SLOT], server_slots[POSITIONS * SLOT];
static const erx_file_area_t client_lane = { .cells = client_cells, .slots = client_slots, .nslots = POSITIONS };
static const erx_file_area_t server_lane = { .cells = server_cells, .slots = server_slots, .nslots = POSITIONS };

static erx_file_lane_client_t *client;
static erx_file_lane_server_t *server;
static uint8_t *copy;
/* The peer's slot a taken reply's tail lies in. */
static const void *taken;

/* Each word of both lanes' memory, counted while a call runs. */
#define	LANE_WORDS	((sizeof(client_cells) + sizeof(client_slots)) / 8)
static uint8_t loads[2][LANE_WORDS];
static bool counting;

/* The position a word of a lane's memory belongs to, and whether it is that position's sequence word. */
static uint32_t
position_of(size_t word, bool *sequence)
{
	size_t cells = sizeof(client_cells) / 8, per = sizeof(erx_file_cell_t) / 8;

	*sequence = word < cells && word % per == per - 1;
	return ((uint32_t)(word < cells ? word / per : (word - cells) / (SLOT / 8)));
}

static uint8_t *
count_of(const void *p)
{
	const uint8_t *b = p;

	if (b >= (const uint8_t *)client_cells && b < (const uint8_t *)client_cells + sizeof(client_cells))
		return (&loads[0][(size_t)(b - (const uint8_t *)client_cells) / 8]);
	if (b >= client_slots && b < client_slots + sizeof(client_slots))
		return (&loads[0][(sizeof(client_cells) + (size_t)(b - client_slots)) / 8]);
	if (b >= (const uint8_t *)server_cells && b < (const uint8_t *)server_cells + sizeof(server_cells))
		return (&loads[1][(size_t)(b - (const uint8_t *)server_cells) / 8]);
	if (b >= server_slots && b < server_slots + sizeof(server_slots))
		return (&loads[1][(sizeof(server_cells) + (size_t)(b - server_slots)) / 8]);
	return (NULL);
}

uint64_t
file_lane_load(const _Atomic uint64_t *object, memory_order order)
{
	uint8_t *n;

	if (counting && (n = count_of(object)) != NULL) {
		size_t lane = n >= loads[1], word = (size_t)(n - loads[lane]);
		bool sequence;
		uint32_t at = position_of(word, &sequence);

		CHECK(*n == 0, "a word of a lane loaded twice in one call");
		CHECK(sequence || loads[lane][(at + 1) * (sizeof(erx_file_cell_t) / 8) - 1],
		    "a position's bytes copied before its word was loaded");
		*n = 1;
	}
	return (__c11_atomic_load(object, order));
}

/*
 * The loads, in the last counted call, of the words of slot i of lane (0
 * the client's, 1 the server's) that lie wholly in its bytes from to to.
 */
static unsigned
slot_loads(size_t lane, uint32_t i, size_t from, size_t to)
{
	size_t base = sizeof(client_cells) / 8 + (size_t)i * (SLOT / 8);
	unsigned n = 0;

	for (size_t w = (from + 7) / 8; w < to / 8; w++)
		n += loads[lane][base + w];
	return (n);
}

static void
count_start(void)
{
	memset(loads, 0, sizeof(loads));
	counting = true;
}

static void
count_end(void)
{
	counting = false;
}

static uint64_t
word(const erx_file_area_t *lane, uint32_t i)
{
	return (atomic_load_explicit(&lane->cells[i].sequence, memory_order_relaxed));
}

static void
word_set(const erx_file_area_t *lane, uint32_t i, uint64_t value)
{
	atomic_store_explicit(&lane->cells[i].sequence, value, memory_order_relaxed);
}

static void
ends_init(void)
{
	static _Alignas(16) uint8_t cmem[4096], smem[4096];

	CHECK(erx_file_lane_client_size() <= sizeof(cmem) && erx_file_lane_server_size() <= sizeof(smem), "ends too big");
	memset(client_cells, 0, sizeof(client_cells));
	memset(server_cells, 0, sizeof(server_cells));
	client = erx_file_lane_client_init(cmem, &client_lane, &server_lane);
	server = erx_file_lane_server_init(smem, &server_lane, &client_lane);
	CHECK(client != NULL && server != NULL, "ends refused their lanes");
}

/* A record of the owner's form from head and its tail's bytes, decoded as a core would. */
static void
record_of(const void *head, uint16_t op, const void *tail, size_t tail_len, uint8_t *rcopy, erx_file_record_t *r)
{
	static _Alignas(8) uint8_t slot[SLOT];

	memset(slot, 0, sizeof(slot));
	memcpy(slot, tail, tail_len);
	CHECK(erx_file_record_decode(ERX_FILE_OWNER, head, erx_file_ops[op].size, slot, tail_len, rcopy, r),
	    "the test's record %u does not decode", op);
}

static erx_file_read_head_t
read_head(uint32_t count)
{
	erx_file_read_head_t h;

	memset(&h, 0, sizeof(h));
	h.op = ERX_FILE_OP_READ;
	h.version = ERX_FILE_RECORD_VERSION;
	h.open = 3;
	h.count = count;
	return (h);
}

/* The reply to a read of r: its bytes, decoded against r as the serving core's owner hands it. */
static void
read_reply(const erx_file_record_t *r, const char *data, uint8_t *rslot, uint8_t *rcopy, erx_file_reply_t *out)
{
	erx_file_read_reply_t h;

	memset(&h, 0, sizeof(h));
	h.data = (uint32_t)strlen(data);
	memcpy(rslot, data, strlen(data));
	CHECK(erx_file_reply_decode(r, &h, sizeof(h), rslot, SLOT, rcopy, out), "the test's reply does not decode");
}

/*
 * The exploration's world: both ends' state at ENTRY, both words, and what
 * the ends handed on so far.
 */
typedef struct world {
	entry_t		c;
	taken_t		s;
	uint64_t	wc;		/* the client's lane's word */
	uint64_t	ws;		/* the server's lane's word */
	uint64_t	answered;	/* the generation of the honest server's last answer */
	uint64_t	held;		/* the generation the owner holds, when holding */
	uint64_t	top;		/* the highest generation the server handed on */
	uint8_t		holding;
	uint8_t		cancelled;	/* the held record's cancel was handed on */
	uint8_t		ws_honest;	/* the server's word is the honest server's */
	uint8_t		liar;		/* a peer wrote: 1 the client's word, 2 the server's */
} world_t;

static erx_file_record_t record, server_record;
static erx_file_tag_t server_tag;
static erx_file_reply_t reply, client_reply;
static _Alignas(8) uint8_t reply_slot[SLOT], record_copy[ERX_FILE_COPY_MAX], reply_copy[ERX_FILE_COPY_MAX];
static uint64_t worlds, edges;

/* The values a peer may write: 0, and each word of the window's generations and the one below. */
static uint64_t peer_words[9];

static void
world_put(const world_t *w)
{
	client->entry[ENTRY] = w->c;
	server->position[ENTRY] = w->s;
	word_set(&client_lane, ENTRY, w->wc);
	word_set(&server_lane, ENTRY, w->ws);
}

static void
world_get(world_t *w)
{
	w->c = client->entry[ENTRY];
	w->s = server->position[ENTRY];
	w->wc = word(&client_lane, ENTRY);
	w->ws = word(&server_lane, ENTRY);
}

/* A visited set of worlds' 64-bit fingerprints, open addressed. */
#define	SEEN_BITS	22
static uint64_t *seen;

/* A world's fields, without the padding its structs carry, which is what worlds are compared and hashed by. */
#define	KEY_WORDS	8
static void
key_of(const world_t *w, uint64_t key[KEY_WORDS])
{
	key[0] = w->c.generation;
	key[1] = w->s.generation;
	key[2] = w->wc;
	key[3] = w->ws;
	key[4] = w->answered;
	key[5] = w->held;
	key[6] = w->top;
	key[7] = (uint64_t)w->c.state | (uint64_t)w->s.state << 8 | (uint64_t)w->holding << 16 |
	    (uint64_t)w->cancelled << 24 | (uint64_t)w->ws_honest << 32 | (uint64_t)w->liar << 40;
}

static bool
same(const world_t *a, const world_t *b)
{
	uint64_t ka[KEY_WORDS], kb[KEY_WORDS];

	key_of(a, ka);
	key_of(b, kb);
	return (memcmp(ka, kb, sizeof(ka)) == 0);
}

static uint64_t
fingerprint(const world_t *w)
{
	uint64_t key[KEY_WORDS], h = UINT64_C(0xcbf29ce484222325);
	const uint8_t *b = (const uint8_t *)key;

	key_of(w, key);
	for (size_t i = 0; i < sizeof(key); i++)
		h = (h ^ b[i]) * UINT64_C(0x100000001b3);
	return (h | 1);
}

static bool
seen_add(const world_t *w)
{
	uint64_t h = fingerprint(w), mask = (UINT64_C(1) << SEEN_BITS) - 1;

	for (uint64_t i = h & mask;; i = (i + 1) & mask) {
		if (seen[i] == h)
			return (false);
		if (seen[i] == 0) {
			seen[i] = h;
			CHECK(++worlds < (UINT64_C(1) << (SEEN_BITS - 1)), "the exploration outgrew its table");
			return (true);
		}
	}
}

enum { C_SEND, C_CANCEL, C_REPLY, S_TAKE, S_ANSWER, HONEST, PEER_CLIENT = HONEST, PEER_SERVER, ACTIONS };

/* Runs action, with value for a peer's write, from world w into next, checking what the ends hand on. */
static void
act(const world_t *w, int action, uint64_t value, world_t *next)
{
	*next = *w;
	world_put(w);
	switch (action) {
	case C_SEND:
		if (erx_file_lane_send(client, ENTRY, &record, NULL)) {
			CHECK(w->c.generation < LAST, "a record sent past the last generation");
			CHECK(word(&client_lane, ENTRY) == 2 * (w->c.generation + 1), "a send's word is not its generation's");
		}
		break;
	case C_CANCEL:
		if (erx_file_lane_cancel(client, ENTRY))
			CHECK(word(&client_lane, ENTRY) == 2 * w->c.generation + 1, "a cancel's word is not its record's");
		break;
	case C_REPLY:
		if (erx_file_lane_reply(client, ENTRY, &record, &taken, copy, &client_reply) == ERX_FILE_LANE_REPLIED) {
			CHECK((w->c.state == ENTRY_SENT || w->c.state == ENTRY_CANCELLED) && w->ws == 2 * w->c.generation,
			    "a reply completed an entry it was not written for");
			CHECK(!w->ws_honest || w->answered == w->c.generation, "an old reply completed a later record");
			CHECK(client_reply.status == 0 && client_reply.tail.len == 4, "the reply is not the one written");
			CHECK(erx_file_lane_free(client, ENTRY) == (w->c.generation != LAST),
			    "the last generation's entry is not retired");
		}
		break;
	case S_TAKE:
		switch (erx_file_lane_take(server, ENTRY, copy, &server_record, &server_tag)) {
		case ERX_FILE_LANE_RECORD:
		case ERX_FILE_LANE_RECORD_CANCELLED:
			CHECK(!w->holding, "a record taken over one not answered: its slot was freed early");
			CHECK((w->wc >> 1) > w->top, "a record taken twice");
			CHECK(server_tag.entry == ENTRY && server_tag.generation == w->wc >> 1, "a record's tag is not its word's");
			next->holding = 1;
			next->held = next->top = w->wc >> 1;
			next->cancelled = w->wc & 1;
			CHECK(server_record.op->number == ERX_FILE_OP_READ, "the record taken is not the one sent");
			break;
		case ERX_FILE_LANE_CANCEL:
			CHECK(w->holding && !w->cancelled, "a cancel handed on twice");
			CHECK(w->wc == 2 * w->held + 1, "a cancel handed on for a record not held");
			next->cancelled = 1;
			break;
		case ERX_FILE_LANE_NOTHING:
			CHECK(!w->holding || w->cancelled || w->wc != 2 * w->held + 1, "a held record misses its cancel");
			CHECK(w->holding || (w->wc >> 1) <= w->top, "a newer record not taken");
			break;
		case ERX_FILE_LANE_REFUSED:
			CHECK(false, "a sent record refused");
		}
		break;
	case S_ANSWER:
		CHECK(!erx_file_lane_answer(server, (erx_file_tag_t){ .entry = ENTRY, .generation = w->held - 1 }, &reply,
		    reply_slot), "an answer to an earlier generation answered the record held");
		CHECK(erx_file_lane_answer(server, (erx_file_tag_t){ .entry = ENTRY, .generation = w->held }, &reply,
		    reply_slot) == (w->holding != 0), "an answer not held to the record held");
		if (w->holding) {
			CHECK(word(&server_lane, ENTRY) == 2 * w->held, "an answer's word is not its record's");
			next->holding = 0;
			next->cancelled = 0;
			next->answered = w->held;
			next->ws_honest = 1;
		}
		break;
	case PEER_CLIENT:
		word_set(&client_lane, ENTRY, value);
		next->liar |= 1;
		break;
	case PEER_SERVER:
		word_set(&server_lane, ENTRY, value);
		next->liar |= 2;
		next->ws_honest = 0;
		break;
	}
	world_get(next);
}

static void
explore(const world_t *w)
{
	bool moved = false;
	world_t next;

	for (int action = 0; action < ACTIONS; action++) {
		size_t values = action < HONEST ? 1 : sizeof(peer_words) / sizeof(peer_words[0]);

		for (size_t v = 0; v < values; v++) {
			act(w, action, peer_words[v], &next);
			edges++;
			if (action < HONEST && !same(&next, w))
				moved = true;
			if (seen_add(&next))
				explore(&next);
		}
	}
	/* An honest pair always ends with the entry retired and nothing held. */
	CHECK(moved || w->liar != 0 || (w->c.state == ENTRY_RETIRED && w->s.state == TAKEN_IDLE),
	    "an honest pair stops with the entry neither free nor retired");
}

static void
position(void)
{
	erx_file_read_head_t h = read_head(64);
	world_t w;

	ends_init();
	seen = calloc(UINT64_C(1) << SEEN_BITS, sizeof(*seen));
	CHECK(seen != NULL, "no memory");
	record_of(&h, ERX_FILE_OP_READ, NULL, 0, record_copy, &record);
	read_reply(&record, "abcd", reply_slot, reply_copy, &reply);
	for (size_t i = 0; i < 4; i++) {
		peer_words[1 + 2 * i] = 2 * (START + i);
		peer_words[2 + 2 * i] = 2 * (START + i) + 1;
	}

	/* Both positions hold what an honest pair writes, so only the words and the ends vary. */
	client->entry[ENTRY] = (entry_t){ .generation = START - 1, .state = ENTRY_FREE };
	CHECK(erx_file_lane_send(client, ENTRY, &record, NULL), "the first send");
	CHECK(erx_file_lane_take(server, ENTRY, copy, &server_record, &server_tag) == ERX_FILE_LANE_RECORD,
	    "the first take");
	CHECK(erx_file_lane_answer(server, server_tag, &reply, reply_slot), "the first answer");
	CHECK(erx_file_lane_reply(client, ENTRY, &record, &taken, copy, &client_reply) == ERX_FILE_LANE_REPLIED,
	    "the first reply");

	memset(&w, 0, sizeof(w));
	world_get(&w);
	CHECK(w.c.generation == START && w.c.state == ENTRY_FREE && w.s.generation == START, "the start");
	w.answered = w.top = START;
	w.ws_honest = 1;
	CHECK(seen_add(&w), "the start seen");
	explore(&w);
	printf("worlds %llu edges %llu\n", (unsigned long long)worlds, (unsigned long long)edges);
}

static void
reads(void)
{
	static _Alignas(8) uint8_t data[100], src[SLOT], out[SLOT];
	erx_file_write_head_t wh;
	erx_file_write_reply_t wr;
	erx_file_read_head_t rh = read_head(64);
	erx_file_setxattr_head_t xh;
	erx_file_record_t r;
	erx_file_tag_t tag;
	uint64_t g;

	ends_init();
	for (size_t i = 0; i < sizeof(data); i++)
		data[i] = (uint8_t)(i * 7);

	/* A write's round trip on a work entry, its bytes carried once each way. */
	memset(&wh, 0, sizeof(wh));
	wh.op = ERX_FILE_OP_WRITE;
	wh.version = ERX_FILE_RECORD_VERSION;
	wh.open = 3;
	wh.data = sizeof(data);
	record_of(&wh, ERX_FILE_OP_WRITE, data, sizeof(data), record_copy, &record);
	memcpy(src, data, sizeof(data));
	CHECK(erx_file_lane_send(client, 2, &record, src), "the write sent");
	count_start();
	CHECK(erx_file_lane_take(server, 2, copy, &r, &tag) == ERX_FILE_LANE_RECORD, "the write taken");
	count_end();
	CHECK(slot_loads(0, 2, 0, sizeof(data)) == 0, "a write's bytes read by the decoder");
	CHECK(r.op->number == ERX_FILE_OP_WRITE && r.tail.len == sizeof(data) &&
	    erx_file_tail_write(&r.tail, erx_file_lane_slot(server, 2), out, SLOT) && memcmp(out, data, sizeof(data)) == 0,
	    "the write's bytes");
	memset(&wr, 0, sizeof(wr));
	wr.count = sizeof(data);
	wr.at = sizeof(data);
	CHECK(erx_file_reply_decode(&r, &wr, sizeof(wr), src, SLOT, reply_copy, &reply), "the write's reply");
	CHECK(erx_file_lane_answer(server, tag, &reply, src), "the write answered");
	count_start();
	CHECK(erx_file_lane_reply(client, 2, &record, &taken, copy, &client_reply) == ERX_FILE_LANE_REPLIED,
	    "the write's reply taken");
	count_end();
	CHECK(client_reply.status == 0 && erx_file_lane_free(client, 2), "the write's entry is free again");

	/* A setxattr's name, which the decoder interprets, read once; its value, which it does not, never. */
	memset(&xh, 0, sizeof(xh));
	xh.op = ERX_FILE_OP_SETXATTR;
	xh.version = ERX_FILE_RECORD_VERSION;
	xh.place.number = 2;
	xh.place.u.open.f0 = 3;
	xh.place.u.open.f2 = ERX_FILE_LINK_FOLLOW;
	xh.name = 4;
	xh.value = sizeof(data);
	xh.mode = 1;
	memcpy(src, "name", 4);
	memcpy(src + 4, data, sizeof(data));
	record_of(&xh, ERX_FILE_OP_SETXATTR, src, 4 + sizeof(data), record_copy, &record);
	CHECK(erx_file_lane_send(client, 4, &record, src), "the setxattr sent");
	count_start();
	CHECK(erx_file_lane_take(server, 4, copy, &r, &tag) == ERX_FILE_LANE_RECORD, "the setxattr taken");
	count_end();
	CHECK(slot_loads(0, 4, 0, 8) == 1 && slot_loads(0, 4, 8, 4 + sizeof(data)) == 0,
	    "a setxattr's name not read once, or its value read by the decoder");

	/* A read on a wait entry, held and cancelled: the cancel is handed on once. */
	record_of(&rh, ERX_FILE_OP_READ, NULL, 0, record_copy, &record);
	CHECK(erx_file_lane_send(client, ENTRY, &record, NULL), "the read sent");
	CHECK(!erx_file_lane_cancel(client, 2), "a work entry cancelled");
	count_start();
	CHECK(erx_file_lane_take(server, ENTRY, copy, &r, &tag) == ERX_FILE_LANE_RECORD, "the read taken");
	count_end();
	CHECK(erx_file_lane_cancel(client, ENTRY), "the read cancelled");
	count_start();
	CHECK(erx_file_lane_take(server, ENTRY, copy, &r, &tag) == ERX_FILE_LANE_CANCEL, "the cancel handed on");
	count_end();
	count_start();
	CHECK(erx_file_lane_take(server, ENTRY, copy, &r, &tag) == ERX_FILE_LANE_NOTHING, "the cancel handed on twice");
	count_end();
	read_reply(&record, "", reply_slot, reply_copy, &reply);
	CHECK(erx_file_lane_answer(server, tag, &reply, reply_slot), "the cancelled read answered");
	CHECK(erx_file_lane_reply(client, ENTRY, &record, &taken, copy, &client_reply) == ERX_FILE_LANE_REPLIED,
	    "the cancelled read's reply");

	/* held answers a work entry alone: on a wait entry the client drops it and keeps the record in flight. */
	{
		const int32_t held[2] = { ERX_FILE_STATUS_HELD, 0 };

		CHECK(erx_file_lane_send(client, ENTRY, &record, NULL), "the read sent again");
		CHECK(erx_file_lane_take(server, ENTRY, copy, &r, &tag) == ERX_FILE_LANE_RECORD, "the read taken again");
		CHECK(erx_file_reply_decode(&r, held, sizeof(held), reply_slot, 0, reply_copy, &reply), "held decodes");
		CHECK(erx_file_lane_answer(server, tag, &reply, reply_slot), "the read answered held");
		CHECK(erx_file_lane_reply(client, ENTRY, &record, &taken, copy, &client_reply) == ERX_FILE_LANE_NO_REPLY &&
		    !erx_file_lane_free(client, ENTRY), "held taken on a wait entry");
	}

	/* A cancel record: on a lane a cancel is a word, so the record is refused. */
	{
		const uint16_t cancel[4] = { ERX_FILE_OP_CANCEL, ERX_FILE_RECORD_VERSION, 0, 0 };

		memcpy(client_cells[3].head, cancel, sizeof(cancel));
		word_set(&client_lane, 3, 2);
		CHECK(erx_file_lane_take(server, 3, copy, &r, &tag) == ERX_FILE_LANE_REFUSED, "a cancel record taken");
	}

	/*
	 * A record whose sizes pass its slot, written by a peer at the last
	 * position, whose slot ends the lane: refused, answered EINVAL, and
	 * nothing copied past the slot or the reader's copy of it.
	 */
	memset(&xh, 0, sizeof(xh));
	xh.op = ERX_FILE_OP_SETXATTR;
	xh.version = ERX_FILE_RECORD_VERSION;
	xh.place.number = 2;
	xh.place.u.open.f0 = 3;
	xh.place.u.open.f2 = ERX_FILE_LINK_FOLLOW;
	xh.name = 4;
	xh.value = 5;
	xh.mode = 1;
	record_of(&xh, ERX_FILE_OP_SETXATTR, "namevalue", 9, record_copy, &r);
	xh.value = SLOT;
	memcpy(client_cells[POSITIONS - 1].head, &xh, sizeof(xh));
	memcpy(client_slots + (size_t)(POSITIONS - 1) * SLOT, "name", 4);
	g = 7;
	word_set(&client_lane, POSITIONS - 1, 2 * g);
	count_start();
	CHECK(erx_file_lane_take(server, POSITIONS - 1, copy, &r, &tag) == ERX_FILE_LANE_REFUSED,
	    "a record past its slot taken");
	count_end();
	CHECK(word(&server_lane, POSITIONS - 1) == 2 * g, "the refusal's word");
	{
		int32_t status;

		memcpy(&status, server_cells[POSITIONS - 1].head, sizeof(status));
		CHECK(status == EINVAL, "the refusal is not EINVAL");
	}
	count_start();
	CHECK(erx_file_lane_take(server, POSITIONS - 1, copy, &r, &tag) == ERX_FILE_LANE_NOTHING,
	    "a refused record taken again");
	count_end();

	/*
	 * A reply whose sizes pass its slot, written by a peer to a readdir on
	 * a work entry: its entries' length is within the field's bound but
	 * past the slot, so the client drops it before its decoder reads a
	 * byte past the server's slot.
	 */
	{
		erx_file_readdir_head_t dh;
		erx_file_readdir_reply_t rr;

		memset(&dh, 0, sizeof(dh));
		dh.op = ERX_FILE_OP_READDIR;
		dh.version = ERX_FILE_RECORD_VERSION;
		dh.open = 3;
		dh.count = SLOT;
		record_of(&dh, ERX_FILE_OP_READDIR, "", 0, record_copy, &record);
		CHECK(erx_file_lane_send(client, 1, &record, src), "the readdir sent");
		memset(&rr, 0, sizeof(rr));
		rr.entries = SLOT + 8;
		memcpy(server_cells[1].head, &rr, sizeof(rr));
		word_set(&server_lane, 1, 2);
		count_start();
		CHECK(erx_file_lane_reply(client, 1, &record, &taken, copy, &client_reply) == ERX_FILE_LANE_NO_REPLY,
		    "a reply past its slot taken");
		count_end();
	}
}

int
main(int argc, char **argv)
{
	copy = malloc(ERX_FILE_COPY_MAX);
	CHECK(argc == 2 && copy != NULL, "usage: file_lane_driver position|reads");
	if (strcmp(argv[1], "position") == 0)
		position();
	else if (strcmp(argv[1], "reads") == 0)
		reads();
	else
		CHECK(false, "no mode %s", argv[1]);
	printf("ok %s\n", argv[1]);
	return (0);
}

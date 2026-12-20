/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The file core's host tests (docs/design-file-requests.md, "Tests"), run by
 * test/host/erx_file_core_test.rb, one mode for each case:
 *
 *   states	"A call runs once": every request slot state against every
 *		record number, kind and owner reply, exhaustively.
 *   quiet	"A step that does not answer changes nothing else": random
 *		messages against a core snapshot.
 *   held	"A record held between the receive and the step".
 *   replies	"A reply is held to its request", with two stand-in owners.
 *   area	The data area's layout, erx_file_area_of, refusing a wrong shape.
 *   whole	A reply in one piece, its head and tail together as the
 *		session's Erlang encodes it, split by the record in flight.
 *   publish	"A reply is published once": a requester and two completing
 *		threads, the first delayed, under ThreadSanitizer.
 *
 * It prints "ok MODE" and exits 0, or names the first failure and exits 1.
 */

#include <errno.h>
#include <stddef.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>

#include <erx/file_core.h>
#include <erx/release_fs.h>
#include <erx/resolve.h>
#include <erx/tmp_tree.h>

#include "erx_file_core_impl.h"

#define	IMAGES		2
#define	OPENS		8
/* A program's share of OPENS; the world's images are the session Erlang's, which has none. */
#define	IMAGE_OPENS	(OPENS - 2)
/* The pool's world: two programs of POOL_IMAGE_OPENS each and the Erlang, which keeps POOL_RESERVE of POOL_OPENS. */
#define	POOL_IMAGES	3
#define	POOL_OPENS	9
#define	POOL_IMAGE_OPENS 3
#define	POOL_RESERVE	4
#define	TMP_CAP		(UINT64_C(1) << 22)
#define	LABEL_END	(UINT64_C(1) << 61)
#define	READ_COUNT	64
#define	TMP_DEV		ERX_FILE_TREE_DEV(ERX_FILE_PROVIDER_TMP)
#define	UID		1001u
#define	GID		1002u

/* The table every image starts with: no entry, which reaches nothing; the tests step no path. */
static erx_file_ns_t no_ns;
#define	START	(&(const erx_file_start_t){ .ns = &no_ns, .cwd = { "home", 4 }, .uid = UID, .gid = GID })

#define	CHECK(cond, ...) do {						\
	if (!(cond)) {							\
		fprintf(stderr, "%s:%d: ", __FILE__, __LINE__);		\
		fprintf(stderr, __VA_ARGS__);				\
		fputc('\n', stderr);					\
		exit(1);						\
	}								\
} while (0)

/* A program image's data area as its session maps it, laid out as erx_file_area_of reads it. */
typedef struct area {
	_Alignas(4096) erx_file_cell_t	cells[ERX_PROG_DATA_SLOTS_MAX];
	uint8_t		slots[ERX_PROG_DATA_SLOTS_MAX * ERX_PROG_DATA_SLOT_BYTES];
} area_t;

/* size is the bytes a step may write but the rooms, which only a record's decode writes. */
typedef struct world {
	erx_file_core_t	*core;
	size_t		 size;
	int		 images;
	area_t		*area[POOL_IMAGES];
	uint64_t	 label[POOL_IMAGES];
} world_t;

/* Scratch the core decodes a reply into, and the stand-in input task's message. */
static erx_file_reply_t reply;
static uint8_t reply_copy[ERX_FILE_COPY_MAX];
static erx_file_message_t taken;

/* What a step's caller saw: the gate's answer and what the input task then took, a record or a cancel. */
typedef enum then { THEN_ANSWER, THEN_CARRY, THEN_CANCEL } then_t;

typedef struct seen {
	uint64_t	head[ERX_FILE_REPLY_HEAD_MAX / 8];
	uint16_t	size;
	then_t		then;
	uint32_t	owner;
	erx_file_tag_t	tag;
} seen_t;

/*
 * Steps msg, and runs the input task until the queue is empty: a step queues
 * at most one record or cancel, and its effects trigger the port exactly when
 * it queued, since the queue was empty before it.
 */
static void
seen_step(erx_file_core_t *c, uint64_t label, const void *msg, size_t len, seen_t *a)
{
	erx_file_answer_t ga;
	erx_file_effects_t fx = erx_file_step(c, label, msg, len, 0, &ga);

	memset(a, 0, sizeof(*a));
	memcpy(a->head, ga.head, sizeof(a->head));
	a->size = ga.size;
	a->then = THEN_ANSWER;
	if (erx_file_next(c, &taken)) {
		a->then = taken.carry.op == ERX_FILE_OP_CANCEL ? THEN_CANCEL : THEN_CARRY;
		a->owner = taken.carry.owner;
		a->tag = taken.carry.tag;
		CHECK(!erx_file_next(c, &taken), "a step queued twice");
	}
	CHECK(fx.port == (a->then != THEN_ANSWER), "a step's trigger disagrees with its queue");
}

/* erx_file_reply's ok, its ring into *ring. */
static bool
reply_ring(erx_file_core_t *c, uint32_t owner, erx_file_tag_t tag, uint16_t op, const void *head, size_t head_len,
    const void *slot, size_t slot_len, erx_file_reply_t *out, uint8_t *copy, uint64_t *ring)
{
	erx_file_effects_t fx = erx_file_reply(c, owner, tag, op, head, head_len, slot, slot_len, out, copy);

	*ring = fx.ring;
	return (fx.ok);
}

/*
 * Ends the image with label, and the stand-in input task takes what the end
 * queued, the cancels of its records and last the image's end, at which the
 * port driver would unmap its area.
 */
static bool
image_ended(erx_file_core_t *c, uint64_t label)
{
	static erx_file_message_t m;

	if (!erx_file_image_end(c, label).ok)
		return (false);
	while (erx_file_next(c, &m))
		if (m.carry.end == ERX_FILE_END_CALLER)
			return (m.carry.caller == label && !erx_file_next(c, &m));
	return (false);
}

enum kind { KIND_READ, KIND_CLOSE, KIND_CANCEL, KIND_REFUSED, KINDS };

/* A message: the call word and the head of a record of kind, msg's length. */
static size_t
message(uint8_t *msg, enum kind kind, uint32_t number, uint8_t slot)
{
	erx_file_call_word_t w = { .sequence = number, .slot = slot };
	size_t len;

	memcpy(msg, &w, sizeof(w));
	switch (kind) {
	case KIND_READ:
	case KIND_REFUSED: {
		erx_file_read_head_t h = { .op = ERX_FILE_OP_READ, .version = ERX_FILE_RECORD_VERSION, .open = 3,
		    .count = READ_COUNT };

		if (kind == KIND_REFUSED)
			h.version++;
		memcpy(msg + sizeof(w), &h, sizeof(h));
		len = sizeof(h);
		break;
	}
	case KIND_CLOSE: {
		erx_file_close_head_t h = { .op = ERX_FILE_OP_CLOSE, .version = ERX_FILE_RECORD_VERSION, .open = 3 };

		memcpy(msg + sizeof(w), &h, sizeof(h));
		len = sizeof(h);
		break;
	}
	default: {
		erx_file_cancel_head_t h = { .op = ERX_FILE_OP_CANCEL, .version = ERX_FILE_RECORD_VERSION };

		memcpy(msg + sizeof(w), &h, sizeof(h));
		len = sizeof(h);
		break;
	}
	}
	return (sizeof(w) + len);
}

/* A core of shape whose first programs images are programs', each of an owner of its own, and the rest the session Erlang's. */
static void
world_shaped(world_t *wd, const erx_file_shape_t *shape, int programs)
{
	void *mem;

	CHECK(shape->images <= POOL_IMAGES, "a world of %u images", shape->images);
	wd->size = erx_file_core_size(shape);
	CHECK(posix_memalign(&mem, 64, wd->size) == 0, "no memory");
	wd->core = erx_file_core_init(mem, shape);
	CHECK(wd->core != NULL, "init refused");
	wd->size = (size_t)((uint8_t *)wd->core->room - (uint8_t *)wd->core);
	wd->images = (int)shape->images;
	for (int i = 0; i < wd->images; i++) {
		erx_file_area_t a;
		uint32_t owner = ERX_FILE_OWNER_SESSION;

		CHECK(posix_memalign((void **)&wd->area[i], 4096, sizeof(area_t)) == 0, "no memory");
		memset(wd->area[i], 0, sizeof(area_t));
		CHECK(erx_file_area_of(wd->area[i], sizeof(area_t), ERX_PROG_DATA_SLOTS_MAX, &a) == ERX_OK &&
		    a.cells == wd->area[i]->cells && a.slots == wd->area[i]->slots, "the area not laid out as its session maps it");
		CHECK(i >= programs || erx_file_owner_start(wd->core, &(const erx_file_owner_shape_t){ 0 }, &owner), "no owner for program %d", i);
		CHECK(erx_file_image_start(wd->core, &a, owner, START, &wd->label[i]), "image %d not started", i);
	}
}

static void
world_new(world_t *wd)
{
	world_shaped(wd, &(erx_file_shape_t){ .images = IMAGES, .owners = 2, .opens = OPENS,
	    .image_opens = IMAGE_OPENS, .label_end = LABEL_END }, 0);
}

/*
 * The world with each image a program's, each with an owner of its own: a
 * share's receiver is always a program's image, never the session's Erlang.
 */
static void
program_world(world_t *wd)
{
	world_shaped(wd, &(erx_file_shape_t){ .images = IMAGES, .owners = IMAGES + 2, .opens = OPENS,
	    .image_opens = IMAGE_OPENS, .label_end = LABEL_END }, IMAGES);
}

/* The world of programs with /tmp's tree started in the core. */
static void tmp_started(world_t *wd);

static void
program_tmp_world(world_t *wd)
{
	program_world(wd);
	tmp_started(wd);
}

/* Frees each page of a list a step or the reserve's end handed out: their count. */
static uint32_t
pages_free(erx_file_spare_t spare)
{
	uint32_t n = 0;
	void *page;

	while ((page = erx_file_reserve_next(&spare)) != NULL) {
		free(page);
		n++;
	}
	return (n);
}

static void
world_free(world_t *wd)
{
	if (wd->core->tmp != NULL)
		erx_tmp_tree_end(wd->core->tmp, &wd->core->reserve);
	(void)pages_free(erx_file_reserve_end(&wd->core->reserve));
	for (int i = 0; i < wd->images; i++)
		free(wd->area[i]);
	free(wd->core);
}

static void
step(world_t *wd, int image, enum kind kind, uint32_t number, uint8_t slot, seen_t *a)
{
	uint8_t msg[sizeof(erx_file_call_word_t) + ERX_FILE_HEAD_MAX];
	size_t len = message(msg, kind, number, slot);

	seen_step(wd->core, wd->label[image], msg, len, a);
}

static int32_t
status_of(const seen_t *a)
{
	int32_t status;

	memcpy(&status, a->head, sizeof(status));
	return (status);
}

/* A read's reply of count bytes of value fill, as owner answers it; slot holds its bytes. */
static bool
answer_read(world_t *wd, uint32_t owner, erx_file_tag_t tag, uint16_t op, uint32_t count, uint8_t fill,
    uint64_t *ring)
{
	static _Alignas(8) uint8_t slot[2 * ERX_PROG_DATA_SLOT_BYTES];
	erx_file_read_reply_t h = { .status = 0, .data = count };

	memset(slot, fill, count);
	return (reply_ring(wd->core, owner, tag, op, &h, sizeof(h), slot, sizeof(slot), &reply, reply_copy, ring));
}

/* A byte snapshot of everything a step may write: the core and each image's area. */
typedef struct snapshot {
	uint8_t	*core;
	area_t	*area[IMAGES];
} snapshot_t;

static void
snap(const world_t *wd, snapshot_t *s)
{
	s->core = malloc(wd->size);
	CHECK(s->core != NULL, "no memory");
	memcpy(s->core, wd->core, wd->size);
	for (int i = 0; i < IMAGES; i++) {
		CHECK(posix_memalign((void **)&s->area[i], 4096, sizeof(area_t)) == 0,
		    "no memory");
		memcpy(s->area[i], wd->area[i], sizeof(area_t));
	}
}

static void
unsnap(snapshot_t *s)
{
	free(s->core);
	for (int i = 0; i < IMAGES; i++)
		free(s->area[i]);
}

/* Copies the bytes of field, a member of wd's core, from the snapshot over a copy of the core. */
#define	RESTORE(copy, s, wd, field) memcpy((copy) + ((const uint8_t *)&(field) - (const uint8_t *)(wd)->core), \
	(s)->core + ((const uint8_t *)&(field) - (const uint8_t *)(wd)->core), sizeof(field))

/*
 * Whether the core and areas equal the snapshot, but for image's request
 * slot and the record entry it took, with the free list's head, when image
 * is not -1, its image's cells and data slots too when kept, as a step's answer
 * kept for a retry writes them, and the marks of records whose cancel was queued.
 */
static bool
same_but(const world_t *wd, const snapshot_t *s, int image, int slot, bool kept)
{
	uint8_t *copy = malloc(wd->size);
	bool same;

	CHECK(copy != NULL, "no memory");
	memcpy(copy, wd->core, wd->size);
	if (image >= 0) {
		const slot_t *sl = &wd->core->image[image].slot[slot];

		RESTORE(copy, s, wd, wd->core->image[image].slot[slot]);
		RESTORE(copy, s, wd, wd->core->flight[sl->entry]);
		RESTORE(copy, s, wd, wd->core->free_flight);
	}
	for (uint32_t e = 0; e < wd->core->flights; e++)
		RESTORE(copy, s, wd, wd->core->flight[e].cancelled);
	same = memcmp(copy, s->core, wd->size) == 0;
	for (int i = 0; i < IMAGES; i++)
		same = same && ((kept && i == image) || memcmp(wd->area[i], s->area[i], sizeof(area_t)) == 0);
	free(copy);
	return (same);
}

/* Sets slot 0 of image 0 to state with last number last: a kept one with its reply, or waiting. */
static erx_file_tag_t
slot_to(world_t *wd, slot_state_t state, uint32_t last)
{
	slot_t *sl = &wd->core->image[0].slot[0];
	seen_t a;
	uint64_t ring;

	if (state == SLOT_NONE)
		return ((erx_file_tag_t){ .entry = UINT32_MAX });
	/* The kept reply to last - 1, then last sent: waiting, or answered and kept. */
	sl->state = SLOT_KEPT;
	sl->number = last - 1;
	step(wd, 0, KIND_READ, last, 0, &a);
	CHECK(a.then == THEN_CARRY && sl->state == SLOT_WAITING && sl->number == last, "slot not waiting");
	if (state == SLOT_KEPT) {
		CHECK(answer_read(wd, ERX_FILE_OWNER_SESSION, a.tag, ERX_FILE_OP_READ, 5, 0xab, &ring), "not taken");
		CHECK(sl->state == SLOT_KEPT, "slot not kept");
	}
	return (a.tag);
}

/*
 * "A call runs once": the slot's states of docs/design-file-requests.md, "A
 * request slot's states", for each record a program can send and an owner's
 * reply, at a counter in the middle of its range and at its wrap.
 */
static void
test_states(void)
{
	static const uint32_t lasts[] = { 0, 1, 7, UINT32_MAX - 1, UINT32_MAX };
	static const int32_t deltas[] = { -1, 0, 1, 2 };

	for (int state = SLOT_NONE; state <= SLOT_KEPT; state++)
	for (size_t li = 0; li < sizeof(lasts) / sizeof(lasts[0]); li++)
	for (size_t di = 0; di < sizeof(deltas) / sizeof(deltas[0]); di++)
	for (int kind = 0; kind < KINDS; kind++) {
		uint32_t last = state == SLOT_NONE ? 0 : lasts[li], number = last + (uint32_t)deltas[di];
		world_t wd;
		snapshot_t s;
		seen_t a;
		erx_file_tag_t tag;
		bool runs, replays, pending;

		if (state == SLOT_NONE && li > 0)
			continue;
		world_new(&wd);
		tag = slot_to(&wd, (slot_state_t)state, last);
		snap(&wd, &s);
		step(&wd, 0, (enum kind)kind, number, 0, &a);
		runs = kind != KIND_CANCEL && kind != KIND_REFUSED && deltas[di] == 1 && state != SLOT_WAITING;
		replays = kind != KIND_CANCEL && deltas[di] == 0 && state == SLOT_KEPT;
		pending = kind != KIND_CANCEL && deltas[di] == 0 && state == SLOT_WAITING;
		if (runs) {
			CHECK(a.then == THEN_CARRY && status_of(&a) == ERX_FILE_STATUS_WAIT &&
			    wd.core->image[0].slot[0].state == SLOT_WAITING && wd.core->image[0].slot[0].number == number,
			    "state %d last %u number %u kind %d: does not run", state, last, number, kind);
			CHECK(same_but(&wd, &s, 0, 0, false), "a run changed more than its slot and entry");
		} else {
			CHECK(same_but(&wd, &s, -1, 0, false), "state %d last %u number %u kind %d: changed the core",
			    state, last, number, kind);
			if (replays)
				CHECK(a.then == THEN_ANSWER && status_of(&a) == 0 && a.size == 16 &&
				    memcmp(a.head, s.core + ((uint8_t *)wd.core->image[0].slot[0].head -
				    (uint8_t *)wd.core), a.size) == 0, "the kept reply not answered");
			else if (pending)
				CHECK(a.then == THEN_ANSWER && status_of(&a) == ERX_FILE_STATUS_WAIT,
				    "a waiting record not answered wait");
			else if (kind == KIND_CANCEL)
				CHECK(status_of(&a) == 0 && a.size == ERX_FILE_STATUS_BYTES &&
				    (a.then == THEN_CANCEL) == (state == SLOT_WAITING && deltas[di] == 0) &&
				    (a.then != THEN_CANCEL || (a.tag.entry == tag.entry &&
				    a.tag.generation == tag.generation)), "a cancel answered wrongly");
			else
				CHECK(a.then == THEN_ANSWER && status_of(&a) == EINVAL,
				    "state %d last %u number %u kind %d: not refused", state, last, number, kind);
		}
		unsnap(&s);
		/* The owner's reply: published only for a waiting slot, whose record it completes. */
		if (state == SLOT_WAITING && !runs) {
			erx_file_cell_t *cell = &wd.area[0]->cells[0];
			uint64_t ring;

			CHECK(answer_read(&wd, ERX_FILE_OWNER_SESSION, tag, ERX_FILE_OP_READ, 9, 0x5a, &ring) &&
			    ring == wd.label[0], "a waiting record's reply not taken");
			CHECK(wd.core->image[0].slot[0].state == SLOT_KEPT &&
			    atomic_load_explicit(&cell->sequence, memory_order_acquire) == last &&
			    wd.area[0]->slots[8] == 0x5a && wd.area[0]->slots[9] == 0, "the reply not published");
			CHECK(!answer_read(&wd, ERX_FILE_OWNER_SESSION, tag, ERX_FILE_OP_READ, 9, 0x5a, &ring),
			    "a kept slot took a reply");
		}
		world_free(&wd);
	}

	/* A paused call made again before, while and after its record waits: one record carried. */
	{
		world_t wd;
		seen_t a;
		erx_file_tag_t tag;
		uint64_t ring;
		int carried = 0;

		world_new(&wd);
		for (int again = 0; again < 3; again++) {
			step(&wd, 0, KIND_READ, 1, 2, &a);
			carried += a.then == THEN_CARRY;
			if (a.then == THEN_CARRY)
				tag = a.tag;
		}
		CHECK(answer_read(&wd, ERX_FILE_OWNER_SESSION, tag, ERX_FILE_OP_READ, 4, 1, &ring), "not taken");
		step(&wd, 0, KIND_READ, 1, 2, &a);
		CHECK(carried == 1 && a.then == THEN_ANSWER && status_of(&a) == 0, "a call ran twice");
		world_free(&wd);
	}
	printf("ok states\n");
}

/* A small seeded generator, so a failure repeats. */
static uint64_t rng = 0x9e3779b97f4a7c15u;

static uint32_t
rnd(uint32_t n)
{
	rng ^= rng << 13;
	rng ^= rng >> 7;
	rng ^= rng << 17;
	return ((uint32_t)(rng % n));
}

/* At most READ_COUNT bytes a read whose head a flipped bit may have changed asks for. */
static uint32_t
read_count(const erx_file_record_t *r)
{
	erx_file_read_head_t h;

	memcpy(&h, r->head, sizeof(h));
	return (h.count < READ_COUNT ? h.count : READ_COUNT);
}

/*
 * "A step that does not answer changes nothing else": a step that answers
 * wait changes only its slot and the record's entry; every other answer
 * changes nothing, whatever the message: a stale or foreign label, a slot
 * past the area, a number off by any amount, a byte of the head flipped or
 * the call word's zero bytes set.
 */
static void
test_quiet(void)
{
	erx_file_tag_t tags[IMAGES][ERX_PROG_DATA_SLOTS_MAX] = { 0 };
	world_t wd;

	world_new(&wd);
	for (int n = 0; n < 20000; n++) {
		int image = (int)rnd(IMAGES), slot = (int)rnd(ERX_PROG_DATA_SLOTS_MAX + 2);
		const slot_t *sl = slot < (int)ERX_PROG_DATA_SLOTS_MAX ? &wd.core->image[image].slot[slot] : NULL;
		uint32_t number = (sl != NULL ? sl->number : 0) + rnd(4) - 1;
		uint8_t msg[sizeof(erx_file_call_word_t) + ERX_FILE_HEAD_MAX];
		size_t len = message(msg, (enum kind)rnd(KINDS), number, (uint8_t)slot);
		uint64_t label = wd.label[image], ring;
		snapshot_t s;
		seen_t a;

		switch (rnd(8)) {
		case 0:
			msg[rnd((uint32_t)len)] ^= (uint8_t)(1u << rnd(8));
			break;
		case 1:
			label += UINT64_C(1) << 16;
			break;
		case 2:
			len -= rnd((uint32_t)len + 1);
			break;
		}
		snap(&wd, &s);
		seen_step(wd.core, label, msg, len, &a);
		if (a.then == THEN_CARRY) {
			/* A flipped bit may have moved the record to another slot: the call word says which. */
			slot = msg[offsetof(erx_file_call_word_t, slot)];
			sl = &wd.core->image[image].slot[slot];
			CHECK(status_of(&a) == ERX_FILE_STATUS_WAIT, "a carry did not answer wait");
			CHECK(same_but(&wd, &s, image, slot, false), "a waiting step changed more than its slot and entry");
			tags[image][slot] = a.tag;
		} else {
			/* A number of a core open the image does not hold is answered EBADF, kept in its slot for a retry. */
			const int kept = msg[offsetof(erx_file_call_word_t, slot)];

			CHECK(same_but(&wd, &s, -1, 0, false) || (status_of(&a) == EBADF && same_but(&wd, &s, image, kept, true)),
			    "a step that answered %d changed the core", status_of(&a));
		}
		unsnap(&s);
		/* Owners answer now and then, so slots move on. */
		if (rnd(3) == 0 && sl != NULL && sl->state == SLOT_WAITING)
			CHECK(answer_read(&wd, ERX_FILE_OWNER_SESSION, tags[image][slot], ERX_FILE_OP_READ,
			    rnd(read_count(&wd.core->flight[sl->entry].record) + 1), 0x11, &ring) || wd.core->flight[sl->entry].record.op->number != ERX_FILE_OP_READ,
			    "a read's reply not taken");
		if (rnd(3) == 0 && sl != NULL && sl->state == SLOT_WAITING &&
		    wd.core->flight[sl->entry].record.op->number == ERX_FILE_OP_CLOSE) {
			erx_file_close_reply_t h = { 0 };

			CHECK(reply_ring(wd.core, ERX_FILE_OWNER_SESSION, tags[image][slot], ERX_FILE_OP_CLOSE, &h,
			    sizeof(h), NULL, 0, &reply, reply_copy, &ring), "a close's reply not taken");
		}
	}
	world_free(&wd);
	printf("ok quiet\n");
}

/*
 * "A record held between the receive and the step": the file thread has
 * received image 0's record and is held; the image ends and a new image
 * takes its index; the step then runs nothing in either.
 */
static void
test_held(void)
{
	uint8_t msg[sizeof(erx_file_call_word_t) + ERX_FILE_HEAD_MAX];
	size_t len = message(msg, KIND_READ, 1, 0);
	uint64_t old, fresh;
	erx_file_area_t a;
	seen_t ans;
	snapshot_t s;
	world_t wd;

	world_new(&wd);
	old = wd.label[0];
	CHECK(image_ended(wd.core, old), "image not ended");
	a = (erx_file_area_t){ .cells = wd.area[0]->cells, .slots = wd.area[0]->slots, .nslots = 4 };
	CHECK(erx_file_image_start(wd.core, &a, ERX_FILE_OWNER_SESSION, START, &fresh), "no image");
	CHECK((fresh & 0xffff) == (old & 0xffff) && fresh != old, "the new image did not take the index");
	snap(&wd, &s);
	seen_step(wd.core, old, msg, len, &ans);
	CHECK(ans.then == THEN_ANSWER && status_of(&ans) == EINVAL, "a held record not refused");
	CHECK(same_but(&wd, &s, -1, 0, false), "a held record changed an image");
	unsnap(&s);
	/* The new image's own record runs. */
	seen_step(wd.core, fresh, msg, len, &ans);
	CHECK(ans.then == THEN_CARRY, "the new image's record does not run");
	CHECK(!image_ended(wd.core, old), "an ended label ended twice");
	world_free(&wd);

	/* An index whose generation reaches the label's end is retired. */
	{
		void *mem;
		erx_file_core_t *c;
		uint64_t label;
		int started = 0;

		CHECK(posix_memalign(&mem, 64, erx_file_core_size(&(erx_file_shape_t){ .images = 1 })) == 0, "no memory");
		c = erx_file_core_init(mem, &(erx_file_shape_t){ .images = 1, .label_end = UINT64_C(4) << 16 });
		for (int i = 0; i < 6 && erx_file_image_start(c, &a, ERX_FILE_OWNER_SESSION, START, &label); i++, started++)
			CHECK(label >> 16 == (uint64_t)i + 1 && image_ended(c, label), "a generation repeated");
		CHECK(started == 3, "an index gave %d generations below the end", started);
		free(mem);
	}
	printf("ok held\n");
}

/*
 * "A reply is held to its request": a reply with more bytes than asked, for
 * no record in flight, with another owner's tag, for another operation, a
 * duplicate or one of a retired generation completes nothing.
 */
static void
test_replies(void)
{
	world_t wd;
	seen_t a;
	erx_file_tag_t tag, stale;
	snapshot_t s;
	uint64_t ring;

	world_new(&wd);
	step(&wd, 1, KIND_READ, 1, 3, &a);
	tag = a.tag;
	snap(&wd, &s);
	CHECK(!answer_read(&wd, ERX_FILE_OWNER_SESSION, tag, ERX_FILE_OP_READ, READ_COUNT + 1, 7, &ring),
	    "more bytes than asked");
	CHECK(!answer_read(&wd, ERX_FILE_OWNER_SESSION, (erx_file_tag_t){ tag.entry + 1, tag.generation },
	    ERX_FILE_OP_READ, 1, 7, &ring), "a reply for no record in flight");
	CHECK(!answer_read(&wd, ERX_FILE_OWNER_SESSION, (erx_file_tag_t){ UINT32_MAX, tag.generation },
	    ERX_FILE_OP_READ, 1, 7, &ring), "a tag past the table");
	CHECK(!answer_read(&wd, ERX_FILE_OWNER_SESSION + 1, tag, ERX_FILE_OP_READ, 1, 7, &ring),
	    "another owner's reply");
	CHECK(!answer_read(&wd, ERX_FILE_OWNER_SESSION, tag, ERX_FILE_OP_CLOSE, 1, 7, &ring), "another operation");
	CHECK(!answer_read(&wd, ERX_FILE_OWNER_SESSION, (erx_file_tag_t){ tag.entry, tag.generation + 1 },
	    ERX_FILE_OP_READ, 1, 7, &ring), "a generation to come");
	CHECK(erx_file_dropped(wd.core) == 6, "drops not counted");
	memcpy(s.core + ((uint8_t *)&wd.core->dropped - (uint8_t *)wd.core), &wd.core->dropped, sizeof(uint64_t));
	CHECK(same_but(&wd, &s, -1, 0, false), "a dropped reply changed the core");
	unsnap(&s);
	CHECK(answer_read(&wd, ERX_FILE_OWNER_SESSION, tag, ERX_FILE_OP_READ, READ_COUNT, 7, &ring) &&
	    ring == wd.label[1], "the reply not taken");
	CHECK(!answer_read(&wd, ERX_FILE_OWNER_SESSION, tag, ERX_FILE_OP_READ, READ_COUNT, 7, &ring), "a duplicate");
	/* The entry reused by the next record: the old tag is of a retired generation. */
	stale = tag;
	step(&wd, 1, KIND_READ, 2, 3, &a);
	CHECK(a.tag.entry == stale.entry && a.tag.generation != stale.generation, "the entry not reused");
	CHECK(!answer_read(&wd, ERX_FILE_OWNER_SESSION, stale, ERX_FILE_OP_READ, 1, 7, &ring), "a retired generation");
	CHECK(wd.core->image[1].slot[3].state == SLOT_WAITING, "a stale reply completed the record");

	/* A detached record's reply is finished with nothing written, and frees the index. */
	snap(&wd, &s);
	CHECK(image_ended(wd.core, wd.label[1]) && wd.core->image[1].caller.state == CALLER_ENDED, "not detached");
	CHECK(answer_read(&wd, ERX_FILE_OWNER_SESSION, a.tag, ERX_FILE_OP_READ, 2, 9, &ring) && ring == 0,
	    "a detached reply not finished");
	CHECK(memcmp(wd.area[1], s.area[1], sizeof(area_t)) == 0, "a detached reply wrote into the area");
	CHECK(wd.core->image[1].caller.state == CALLER_FREE, "the index not freed");
	unsnap(&s);
	world_free(&wd);
	printf("ok replies\n");
}

/*
 * The area's layout (erx_file_area_of): a slot count outside 1 to
 * ERX_PROG_DATA_SLOTS_MAX, or a mapping of any size but its area's, is refused.
 */
static void
test_area(void)
{
	erx_file_area_t a;
	world_t wd;

	world_new(&wd);
	CHECK(erx_file_area_of(wd.area[0], erx_file_area_bytes(1), 0, &a) == ERX_EINVAL &&
	    erx_file_area_of(wd.area[0], sizeof(area_t), ERX_PROG_DATA_SLOTS_MAX + 1, &a) == ERX_EINVAL &&
	    erx_file_area_of(wd.area[0], sizeof(area_t) - 1, ERX_PROG_DATA_SLOTS_MAX, &a) == ERX_EINVAL &&
	    erx_file_area_of(wd.area[0], sizeof(area_t), 4, &a) == ERX_EINVAL, "an area of the wrong shape laid out");
	world_free(&wd);
	printf("ok area\n");
}

/* A read's reply in one piece, len bytes of it: its head, then count bytes of value fill. */
static bool
answer_whole(world_t *wd, erx_file_tag_t tag, int32_t status, uint32_t count, uint8_t fill, size_t len,
    uint64_t *ring)
{
	static uint8_t bytes[sizeof(erx_file_read_reply_t) + ERX_PROG_DATA_SLOT_BYTES];
	const erx_file_read_reply_t h = { .status = status, .data = count };

	memcpy(bytes, &h, sizeof(h));
	memset(bytes + sizeof(h), fill, count);
	erx_file_effects_t fx = erx_file_reply_bytes(wd->core, ERX_FILE_OWNER_SESSION, tag, ERX_FILE_OP_READ, bytes, len,
	    &reply, reply_copy);

	*ring = fx.ring;
	return (fx.ok);
}

static void
test_whole(void)
{
	const size_t head = sizeof(erx_file_read_reply_t);
	world_t wd;
	seen_t a;
	uint64_t ring;

	world_new(&wd);
	step(&wd, 0, KIND_READ, 1, 2, &a);
	CHECK(!answer_whole(&wd, a.tag, 0, READ_COUNT, 5, 3, &ring), "a reply shorter than its status word");
	CHECK(!answer_whole(&wd, a.tag, 0, READ_COUNT, 5, head - 1, &ring), "a reply cut inside its head");
	CHECK(!answer_whole(&wd, a.tag, 0, READ_COUNT, 5, head + READ_COUNT - 1, &ring), "a reply cut inside its tail");
	CHECK(!answer_whole(&wd, a.tag, 0, READ_COUNT, 5, head + READ_COUNT + 1, &ring), "a reply with a byte past its tail");
	CHECK(answer_whole(&wd, a.tag, 0, READ_COUNT, 5, head + READ_COUNT, &ring) && ring == wd.label[0],
	    "the whole reply not taken");
	CHECK(reply.tail.len == READ_COUNT && wd.area[0]->slots[2 * ERX_PROG_DATA_SLOT_BYTES] == 5 &&
	    wd.area[0]->slots[2 * ERX_PROG_DATA_SLOT_BYTES + READ_COUNT - 1] == 5,
	    "the tail not published into the record's slot");
	/* An error's head is its status word alone, whatever the operation's ok head is. */
	step(&wd, 0, KIND_READ, 2, 2, &a);
	CHECK(answer_whole(&wd, a.tag, EIO, 0, 0, ERX_FILE_STATUS_BYTES, &ring) && reply.status == EIO,
	    "an error reply of its status word alone not taken");
	world_free(&wd);
	printf("ok whole\n");
}

/* "A reply is published once": the completing threads and their one-record mailboxes. */
typedef struct mailbox {
	pthread_mutex_t	lock;
	pthread_cond_t	cond;
	bool		full;
	erx_file_tag_t	tag;
	uint32_t	number;
} mailbox_t;

static pthread_mutex_t core_lock = PTHREAD_MUTEX_INITIALIZER;
static mailbox_t boxes[2] = {
	{ PTHREAD_MUTEX_INITIALIZER, PTHREAD_COND_INITIALIZER, false, { 0, 0 }, 0 },
	{ PTHREAD_MUTEX_INITIALIZER, PTHREAD_COND_INITIALIZER, false, { 0, 0 }, 0 },
};
static world_t pub;

#define	PUBLISHES	10000

static void *
completer(void *arg)
{
	mailbox_t *box = arg;
	static _Alignas(8) uint8_t slots[2][READ_COUNT];
	static erx_file_reply_t replies[2];
	static uint8_t copies[2][ERX_FILE_COPY_MAX];
	int me = box == &boxes[0] ? 0 : 1;

	for (;;) {
		erx_file_read_reply_t h = { .status = 0 };
		erx_file_tag_t tag;
		uint32_t number;
		uint64_t ring;

		pthread_mutex_lock(&box->lock);
		while (!box->full)
			pthread_cond_wait(&box->cond, &box->lock);
		tag = box->tag;
		number = box->number;
		box->full = false;
		pthread_mutex_unlock(&box->lock);
		if (number == 0)
			return (NULL);
		if (me == 0)
			usleep(200);
		h.data = 1 + number % READ_COUNT;
		memset(slots[me], (uint8_t)number, h.data);
		pthread_mutex_lock(&core_lock);
		CHECK(reply_ring(pub.core, ERX_FILE_OWNER_SESSION, tag, ERX_FILE_OP_READ, &h, sizeof(h), slots[me],
		    READ_COUNT, &replies[me], copies[me], &ring), "record %u's reply not taken", number);
		pthread_mutex_unlock(&core_lock);
	}
}

static void
post(mailbox_t *box, erx_file_tag_t tag, uint32_t number)
{
	pthread_mutex_lock(&box->lock);
	box->tag = tag;
	box->number = number;
	box->full = true;
	pthread_cond_signal(&box->cond);
	pthread_mutex_unlock(&box->lock);
}

static void
test_publish(void)
{
	erx_file_cell_t *cell;
	pthread_t threads[2];

	world_new(&pub);
	cell = &pub.area[0]->cells[5];
	for (int i = 0; i < 2; i++)
		CHECK(pthread_create(&threads[i], NULL, completer, &boxes[i]) == 0, "no thread");
	for (uint32_t n = 1; n <= PUBLISHES; n++) {
		erx_file_read_reply_t got;
		seen_t a;

		pthread_mutex_lock(&core_lock);
		step(&pub, 0, KIND_READ, n, 5, &a);
		pthread_mutex_unlock(&core_lock);
		CHECK(a.then == THEN_CARRY, "record %u not carried", n);
		post(&boxes[n % 2], a.tag, n);
		/* Pairs with the core's release store of the sequence word. */
		while (atomic_load_explicit(&cell->sequence, memory_order_acquire) != n)
			continue;
		memcpy(&got, cell->head, sizeof(got));
		CHECK(got.status == 0 && got.data == 1 + n % READ_COUNT, "record %u took another reply", n);
		for (uint32_t i = 0; i < got.data; i++)
			CHECK(pub.area[0]->slots[5 * ERX_PROG_DATA_SLOT_BYTES + i] == (uint8_t)n,
			    "record %u took another record's bytes", n);
	}
	for (int i = 0; i < 2; i++) {
		post(&boxes[i], (erx_file_tag_t){ 0, 0 }, 0);
		pthread_join(threads[i], NULL);
	}
	world_free(&pub);
	printf("ok publish\n");
}

/*
 * A small world of one image for the queue's modes: a core in zero-filled
 * memory, as fresh anonymous memory is, and an area the test may unmap.
 */
typedef struct small {
	erx_file_core_t	*core;
	area_t		*area;
	uint64_t	 label;
} small_t;

static void
small_new(small_t *w)
{
	const erx_file_shape_t sh = { .images = 1, .label_end = LABEL_END };
	erx_file_area_t a;

	w->core = erx_file_core_init(calloc(1, erx_file_core_size(&sh)), &sh);
	w->area = mmap(NULL, sizeof(area_t), PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0);
	CHECK(w->core != NULL && w->area != MAP_FAILED, "no memory");
	a = (erx_file_area_t){ .cells = w->area->cells, .slots = w->area->slots, .nslots = ERX_PROG_DATA_SLOTS_MAX };
	CHECK(erx_file_image_start(w->core, &a, ERX_FILE_OWNER_SESSION, START, &w->label), "no image");
}

static void
small_free(small_t *w)
{
	if (w->area != NULL)
		munmap(w->area, sizeof(area_t));
	free(w->core);
}

/* Sends a record of kind with number on slot of w's image: the step's effects. */
static erx_file_effects_t
small_send(small_t *w, enum kind kind, uint32_t number, uint8_t slot)
{
	uint8_t msg[sizeof(erx_file_call_word_t) + ERX_FILE_HEAD_MAX];
	size_t len = message(msg, kind, number, slot);
	erx_file_answer_t a;

	return (erx_file_step(w->core, w->label, msg, len, 0, &a));
}

/* The owner answers a read with status alone. */
static bool
small_answer(small_t *w, erx_file_tag_t tag, int32_t status)
{
	erx_file_read_reply_t h = { .status = status };

	return (erx_file_reply(w->core, ERX_FILE_OWNER_SESSION, tag, ERX_FILE_OP_READ, &h, status == 0 ? sizeof(h) : 8,
	    NULL, 0, &reply, reply_copy).ok);
}

/*
 * "Whatever queues triggers the port": the port is triggered once each time
 * the queue fills from empty.  A thousand records are queued while the
 * input task takes only the one before each, so the queue never empties:
 * one trigger.  Once it finds the queue empty, the next record triggers
 * again.
 */
static void
test_trigger(void)
{
	erx_file_tag_t held = { 0 };
	uint32_t triggers = 0, number[2] = { 0 };
	small_t w;

	small_new(&w);
	for (uint32_t n = 0; n < 1000; n++) {
		uint8_t slot = (uint8_t)(n % 2);

		triggers += small_send(&w, KIND_READ, ++number[slot], slot).port;
		if (n > 0)
			CHECK(small_answer(&w, held, 0), "record %u not answered", n - 1);
		CHECK(erx_file_next(w.core, &taken) && taken.carry.record != NULL, "record %u not queued", n);
		held = taken.carry.tag;
	}
	CHECK(triggers == 1, "a thousand steps behind a told port answered %u triggers", triggers);
	CHECK(small_answer(&w, held, 0) && !erx_file_next(w.core, &taken), "the queue did not empty");
	CHECK(small_send(&w, KIND_READ, ++number[0], 0).port, "a fill from empty did not trigger");
	small_free(&w);
	printf("ok trigger\n");
}

/*
 * "A cancel never overtakes its record", over every sequence of up to
 * CANCEL_EVENTS events on one slot: the program sends its next record or
 * cancels the one waiting, the input task takes one entry and hands it to a
 * stand-in owner, or the owner answers the record it holds.  The stand-in
 * holds each record it gets waiting, answers a held record EINTR at its
 * cancel and ignores a cancel of a tag it got and answered; a cancel of a
 * tag it never got overtook its record.  The queue is walked after each
 * event: no entry is on it twice.  At the end the queue is drained, and no
 * record the program cancelled while it waited is still held.
 */
#define	CANCEL_EVENTS	8

enum event { EV_SEND, EV_CANCEL, EV_TAKE, EV_GRANT, EVENTS };

typedef struct owner_stand {
	bool		holds;
	erx_file_tag_t	held;
	uint32_t	held_number;
	uint64_t	got[CANCEL_EVENTS + 1];	/* generations of the tags it got, by record */
	uint32_t	ngot;
} owner_stand_t;

/* The queue's entries, walked through their links: each at most once, and the walk ends. */
static void
queue_walk(erx_file_core_t *c)
{
	uint32_t n = 0, seen[4 * ERX_PROG_DATA_SLOTS_MAX];

	for (uint32_t id = c->queue_head; id != QUEUE_NONE; id = *erx_file_queue_link(c, id)) {
		for (uint32_t k = 0; k < n; k++)
			CHECK(seen[k] != id, "queue entry %u linked twice", id);
		CHECK(n < sizeof(seen) / sizeof(seen[0]), "the queue does not end");
		seen[n++] = id;
	}
}

static bool
owner_got(const owner_stand_t *o, erx_file_tag_t tag)
{
	for (uint32_t k = 0; k < o->ngot; k++)
		if (o->got[k] == tag.generation)
			return (true);
	return (false);
}

/* The input task takes one entry and the stand-in owner acts on it: false when the queue is empty. */
static bool
owner_take(small_t *w, owner_stand_t *o, uint32_t number)
{
	if (!erx_file_next(w->core, &taken))
		return (false);
	if (taken.carry.op != ERX_FILE_OP_CANCEL) {
		CHECK(!o->holds, "a slot carried two records at once");
		o->holds = true;
		o->held = taken.carry.tag;
		o->held_number = number;
		o->got[o->ngot++] = taken.carry.tag.generation;
		return (true);
	}
	CHECK(owner_got(o, taken.carry.tag), "a cancel overtook its record");
	if (o->holds && o->held.generation == taken.carry.tag.generation) {
		CHECK(small_answer(w, o->held, EINTR), "the cancelled record's EINTR not taken");
		o->holds = false;
	}
	return (true);
}

static void
test_cancels(void)
{
	uint32_t sequences = 1;

	for (int i = 0; i < CANCEL_EVENTS; i++)
		sequences *= EVENTS;
	for (uint32_t q = 0; q < sequences; q++) {
		owner_stand_t o = { 0 };
		bool cancelled[CANCEL_EVENTS + 1] = { false };
		uint32_t number = 0, code = q;
		small_t w;

		small_new(&w);
		for (int i = 0; i < CANCEL_EVENTS; i++, code /= EVENTS) {
			const slot_t *sl = &w.core->image[0].slot[0];

			switch ((enum event)(code % EVENTS)) {
			case EV_SEND:
				if (sl->state != SLOT_WAITING)
					(void)small_send(&w, KIND_READ, ++number, 0);
				break;
			case EV_CANCEL:
				if (sl->state == SLOT_WAITING)
					cancelled[number] = true;
				(void)small_send(&w, KIND_CANCEL, number, 0);
				break;
			case EV_TAKE:
				(void)owner_take(&w, &o, number);
				break;
			default:
				if (o.holds && small_answer(&w, o.held, 0))
					o.holds = false;
				break;
			}
			queue_walk(w.core);
		}
		while (owner_take(&w, &o, number))
			queue_walk(w.core);
		CHECK(!o.holds || !cancelled[o.held_number], "sequence %u: a cancelled record waits for ever", q);
		small_free(&w);
	}
	printf("ok cancels\n");
}

/*
 * A queued write survives its image's end, and is copied once: the step
 * copies none of its bytes, which stay in the data slot, so bytes the
 * program rewrites after the step reach the owner, copied at the take into
 * a message whose other bytes are zero.  The image's end queues the write's
 * cancel behind it and its own end behind both, and the stand-in port
 * driver unmaps the area only when it takes the end.  The write's reply is
 * finished with nothing written, and the index is free once both are gone.
 */
#define	WRITE_BYTES	3000u

static void
test_ended(void)
{
	uint8_t msg[sizeof(erx_file_call_word_t) + ERX_FILE_HEAD_MAX], out[ERX_PROG_DATA_SLOT_BYTES];
	erx_file_call_word_t cw = { .sequence = 1, .slot = 2 };
	erx_file_write_head_t h = { .op = ERX_FILE_OP_WRITE, .version = ERX_FILE_RECORD_VERSION, .open = 3,
	    .data = WRITE_BYTES };
	erx_file_write_reply_t r = { .status = 0, .count = WRITE_BYTES };
	uint8_t *slot;
	erx_file_tag_t tag;
	erx_file_answer_t a;
	small_t w;

	small_new(&w);
	slot = w.area->slots + 2 * ERX_PROG_DATA_SLOT_BYTES;
	for (uint32_t i = 0; i < WRITE_BYTES; i++)
		slot[i] = (uint8_t)(i * 7 + 1);
	memcpy(msg, &cw, sizeof(cw));
	memcpy(msg + sizeof(cw), &h, sizeof(h));
	CHECK(erx_file_step(w.core, w.label, msg, sizeof(cw) + sizeof(h), 0, &a).port, "the write not queued");
	CHECK(w.core->flight[w.core->image[0].slot[2].entry].record.tail.copied == 0, "the step copied the write's bytes");
	for (uint32_t i = 0; i < WRITE_BYTES; i++)
		slot[i] = (uint8_t)(i * 5 + 3);
	CHECK(erx_file_image_end(w.core, w.label).ok, "the image not ended");
	/* The message held a longer one before: none of its bytes stay. */
	memset(taken.bytes, 0xa5, sizeof(taken.bytes));
	taken.extent = sizeof(taken.bytes);
	CHECK(erx_file_next(w.core, &taken) && taken.carry.record != NULL && taken.carry.op == ERX_FILE_OP_WRITE,
	    "the ended image's write not handed on");
	/* The core's port hands a record and its cancel to the owner of the image its caller label names. */
	CHECK(taken.carry.caller == w.label, "the write does not name its image");
	tag = taken.carry.tag;
	CHECK(erx_file_record_write(taken.carry.record, taken.bytes, msg, out, sizeof(out)), "the write not whole");
	for (uint32_t i = 0; i < WRITE_BYTES; i++)
		CHECK(out[i] == (uint8_t)(i * 5 + 3), "byte %u of the write is not the slot's at the take", i);
	for (uint32_t i = WRITE_BYTES; i < sizeof(taken.bytes); i++)
		CHECK(taken.bytes[i] == 0, "byte %u of an earlier message stayed", i);
	CHECK(erx_file_next(w.core, &taken) && taken.carry.op == ERX_FILE_OP_CANCEL && taken.carry.tag.generation ==
	    tag.generation, "the write's cancel not behind it");
	CHECK(taken.carry.caller == w.label, "the write's cancel does not name its image");
	CHECK(erx_file_next(w.core, &taken) && taken.carry.end == ERX_FILE_END_CALLER && taken.carry.caller == w.label,
	    "the image's end not behind its records");
	munmap(w.area, sizeof(area_t));
	w.area = NULL;
	CHECK(!erx_file_next(w.core, &taken), "something queued behind the image's end");
	CHECK(w.core->image[0].caller.state == CALLER_ENDED, "the index free while a record is in flight");
	CHECK(erx_file_reply(w.core, ERX_FILE_OWNER_SESSION, tag, ERX_FILE_OP_WRITE, &r, sizeof(r), NULL, 0,
	    &reply, reply_copy).ring == 0 && w.core->image[0].caller.state == CALLER_FREE,
	    "the detached write's reply not finished");
	small_free(&w);
	printf("ok ended\n");
}

/*
 * "A cancel never overtakes its record" at an image's end: 16 records in
 * flight, 4 handed to the stand-in owner, which holds them waiting, and 12
 * still queued.  The end queues a cancel behind each, 16, and then the
 * image's end, which the stand-in port driver takes last.  The owner works
 * on each record it takes, acts on a cancel only for a record it holds
 * waiting, answering it EINTR, and answers the rest once the queue is empty.
 */
#define	END_WAITING	4u

static void
test_endcancels(void)
{
	erx_file_tag_t got[ERX_PROG_DATA_SLOTS_MAX];
	uint32_t ngot = 0, cancels = 0, acted = 0;
	bool waiting[ERX_PROG_DATA_SLOTS_MAX] = { false }, ended = false;
	small_t w;

	small_new(&w);
	for (uint8_t s = 0; s < ERX_PROG_DATA_SLOTS_MAX; s++)
		(void)small_send(&w, KIND_READ, 1, s);
	for (; ngot < END_WAITING; ngot++) {
		CHECK(erx_file_next(w.core, &taken) && taken.carry.record != NULL, "record %u not queued", ngot);
		got[ngot] = taken.carry.tag;
		waiting[ngot] = true;
	}
	CHECK(erx_file_image_end(w.core, w.label).ok, "the image not ended");
	while (erx_file_next(w.core, &taken)) {
		uint32_t k;

		CHECK(!ended, "something handed on after the image's end");
		if (taken.carry.end == ERX_FILE_END_CALLER) {
			CHECK(taken.carry.caller == w.label, "another caller's end");
			munmap(w.area, sizeof(area_t));
			w.area = NULL;
			ended = true;
			continue;
		}
		if (taken.carry.op != ERX_FILE_OP_CANCEL) {
			CHECK(ngot < ERX_PROG_DATA_SLOTS_MAX, "more records than slots");
			got[ngot++] = taken.carry.tag;
			continue;
		}
		cancels++;
		for (k = 0; k < ngot && (got[k].entry != taken.carry.tag.entry ||
		    got[k].generation != taken.carry.tag.generation); k++)
			;
		CHECK(k < ngot, "a cancel overtook its record");
		if (waiting[k]) {
			CHECK(small_answer(&w, got[k], EINTR), "the waiting record's EINTR not taken");
			waiting[k] = false;
			acted++;
		}
	}
	CHECK(ended && ngot == ERX_PROG_DATA_SLOTS_MAX, "the end or a record never handed on");
	CHECK(cancels == ERX_PROG_DATA_SLOTS_MAX && acted == END_WAITING, "%u cancels sent and %u acted on", cancels,
	    acted);
	for (uint32_t k = END_WAITING; k < ngot; k++) {
		CHECK(w.core->image[0].caller.state == CALLER_ENDED, "the index free while a record is in flight");
		CHECK(small_answer(&w, got[k], 0), "record %u not finished", k);
	}
	CHECK(w.core->image[0].caller.state == CALLER_FREE, "the index not free once its records are finished");
	small_free(&w);
	printf("ok endcancels\n");
}

/*
 * An image that ends with a record held keeps its index until the record's
 * reply comes, after the end (docs/design-file-requests.md, "Waiting", "A
 * waiting record ends once"): a session's 256 images each end with a read
 * held by its owner, and a 257th start is refused while every reply is still
 * owed.  The late replies come, one for each ended image, are finished with
 * nothing written, and each frees its image's index; then 256 more images
 * each end with a read held and are answered after their end, and no start
 * is ever refused.
 */
#define	DETACHED_IMAGES	256u

/* Starts an image, sends it one read, ends it and takes what it queued: the read's tag. */
static bool
detached_one(small_t *w, const erx_file_area_t *a, erx_file_tag_t *tag)
{
	bool ended = false;

	if (!erx_file_image_start(w->core, a, ERX_FILE_OWNER_SESSION, START, &w->label))
		return (false);
	CHECK(small_send(w, KIND_READ, 1, 0).port, "the read not queued");
	CHECK(erx_file_image_end(w->core, w->label).ok, "the image not ended");
	CHECK(erx_file_next(w->core, &taken) && taken.carry.op == ERX_FILE_OP_READ, "the read not handed on");
	*tag = taken.carry.tag;
	while (erx_file_next(w->core, &taken))
		ended = taken.carry.end == ERX_FILE_END_CALLER;
	CHECK(ended, "the image's end not taken");
	return (true);
}

static void
test_detached(void)
{
	const erx_file_shape_t sh = { .images = DETACHED_IMAGES, .label_end = LABEL_END };
	erx_file_tag_t held[DETACHED_IMAGES], tag;
	erx_file_area_t a;
	small_t w;

	w.core = erx_file_core_init(calloc(1, erx_file_core_size(&sh)), &sh);
	w.area = mmap(NULL, sizeof(area_t), PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0);
	CHECK(w.core != NULL && w.area != MAP_FAILED, "no memory");
	a = (erx_file_area_t){ .cells = w.area->cells, .slots = w.area->slots, .nslots = ERX_PROG_DATA_SLOTS_MAX };
	for (uint32_t i = 0; i < DETACHED_IMAGES; i++)
		CHECK(detached_one(&w, &a, &held[i]), "start %u refused with fewer than %u images ended", i,
		    DETACHED_IMAGES);
	CHECK(!erx_file_image_start(w.core, &a, ERX_FILE_OWNER_SESSION, START, &w.label), "a start given an index whose record is still held");
	for (uint32_t i = 0; i < DETACHED_IMAGES; i++) {
		uint32_t index = w.core->flight[held[i].entry].image;

		CHECK(w.core->image[index].caller.state == CALLER_ENDED, "image %u's index free before its reply", i);
		CHECK(small_answer(&w, held[i], EINTR), "the late reply to image %u's read not taken", i);
		CHECK(w.core->image[index].caller.state == CALLER_FREE, "image %u's index not freed by its late reply", i);
		CHECK(!small_answer(&w, held[i], EINTR), "a second reply to image %u's read taken", i);
	}
	for (uint32_t i = 0; i < DETACHED_IMAGES; i++) {
		CHECK(detached_one(&w, &a, &tag), "start %u refused after %u ends answered late", i, DETACHED_IMAGES + i);
		CHECK(small_answer(&w, tag, EINTR), "the late reply to end %u not taken", DETACHED_IMAGES + i);
	}
	small_free(&w);
	printf("ok detached\n");
}

/*
 * A session runtime's core (erx_file_session_shape) holds its Erlang's image and
 * ERX_SESSION_FILE_IMAGES programs' images, twice the programs quota, at once:
 * the next start finds no index, which the file thread answers ENOMEM
 * (docs/design-file-requests.md, "An image's incarnation").  The core's bytes
 * are printed, the figure "What the rooms cost" states.
 */
static void
test_session(void)
{
	const erx_file_shape_t sh = erx_file_session_shape(true);
	void *mem = calloc(1, erx_file_core_size(&sh));
	erx_file_area_t a;
	small_t w;

	CHECK(mem != NULL, "no memory");
	w.core = erx_file_core_init(mem, &sh);
	w.area = mmap(NULL, sizeof(area_t), PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0);
	CHECK(w.core != NULL && w.area != MAP_FAILED, "no memory");
	a = (erx_file_area_t){ .cells = w.area->cells, .slots = w.area->slots, .nslots = ERX_PROG_DATA_SLOTS_MAX };
	CHECK(erx_file_image_start(w.core, &a, ERX_FILE_OWNER_SESSION, START, &w.label), "the Erlang's image refused");
	for (uint32_t i = 0; i < ERX_SESSION_FILE_IMAGES; i++)
		CHECK(erx_file_image_start(w.core, &a, ERX_FILE_OWNER_SESSION, START, &w.label),
		    "program image %u refused below %u", i + 1, ERX_SESSION_FILE_IMAGES);
	CHECK(!erx_file_image_start(w.core, &a, ERX_FILE_OWNER_SESSION, START, &w.label), "program image %u started",
	    ERX_SESSION_FILE_IMAGES + 1);
	printf("a session core of %u program images: %zu bytes\n", ERX_SESSION_FILE_IMAGES, erx_file_core_size(&sh));
	printf("ok session\n");
	small_free(&w);
}

/*
 * A session's receiver is the owner of the records its port hands it
 * (docs/design-file-requests.md, "Waiting", "A waiting record ends once"):
 * at its end every record of it is answered once.  Image A's owner holds two
 * reads handed on and a third still queued when it ends: each is answered EIO
 * in its cell, A's bell is rung once, nothing is handed on after, a record
 * that would run is answered EIO at once, a late reply is dropped, and A's
 * index is free once its end is taken.  Image B ends first with a read held;
 * its index stays taken until its owner ends, which frees it.
 */
static int32_t
cell_status(const area_t *area, uint8_t slot)
{
	int32_t status;

	memcpy(&status, area->cells[slot].head, sizeof(status));
	return (status);
}

static void
test_receiver(void)
{
	const erx_file_shape_t sh = { .images = 2, .owners = 2, .label_end = LABEL_END };
	uint64_t ring[2];
	uint32_t a_owner, b_owner, nring = 0, a_index, b_index;
	erx_file_tag_t handed[2], b_tag;
	erx_file_answer_t answer;
	uint8_t msg[sizeof(erx_file_call_word_t) + ERX_FILE_HEAD_MAX];
	erx_file_area_t area;
	small_t a, b;
	int32_t status;
	bool ended = false;

	a.core = b.core = erx_file_core_init(calloc(1, erx_file_core_size(&sh)), &sh);
	a.area = mmap(NULL, sizeof(area_t), PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0);
	b.area = mmap(NULL, sizeof(area_t), PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0);
	CHECK(a.core != NULL && a.area != MAP_FAILED && b.area != MAP_FAILED, "no memory");
	CHECK(erx_file_owner_start(a.core, &(const erx_file_owner_shape_t){ 0 }, &a_owner) && erx_file_owner_start(a.core, &(const erx_file_owner_shape_t){ 0 }, &b_owner), "no owner");
	area = (erx_file_area_t){ .cells = a.area->cells, .slots = a.area->slots, .nslots = ERX_PROG_DATA_SLOTS_MAX };
	CHECK(erx_file_image_start(a.core, &area, a_owner, START, &a.label), "image A not started");
	area = (erx_file_area_t){ .cells = b.area->cells, .slots = b.area->slots, .nslots = ERX_PROG_DATA_SLOTS_MAX };
	CHECK(erx_file_image_start(b.core, &area, b_owner, START, &b.label), "image B not started");
	a_index = (uint32_t)(a.label & 0xffff);
	b_index = (uint32_t)(b.label & 0xffff);

	/* B ends with a read handed on and held. */
	CHECK(small_send(&b, KIND_READ, 1, 0).port, "B's read not queued");
	CHECK(erx_file_next(b.core, &taken) && taken.carry.owner == b_owner, "B's read not handed to its owner");
	b_tag = taken.carry.tag;
	CHECK(erx_file_image_end(b.core, b.label).ok, "B not ended");

	/* A's three reads: two handed on, the third queued behind B's cancel and end. */
	for (uint8_t s = 0; s < 3; s++)
		(void)small_send(&a, KIND_READ, 1, s);
	while (erx_file_next(a.core, &taken))
		if (taken.carry.end == ERX_FILE_END_CALLER) {
			ended = true;
			break;
		}
	CHECK(ended, "B's end not taken");
	CHECK(a.core->image[b_index].caller.state == CALLER_ENDED, "B's index free while its read is held");
	for (int i = 0; i < 2; i++) {
		CHECK(erx_file_next(a.core, &taken) && taken.carry.owner == a_owner && taken.carry.op == ERX_FILE_OP_READ,
		    "A's read %d not handed to its owner", i);
		handed[i] = taken.carry.tag;
	}

	CHECK(erx_file_owner_end(a.core, a_owner, ring, &nring).ok, "A's owner not ended");
	CHECK(nring == 1 && ring[0] == a.label, "A's bell rung %u times", nring);
	for (uint8_t s = 0; s < 3; s++) {
		CHECK(atomic_load_explicit(&a.area->cells[s].sequence, memory_order_acquire) == 1 &&
		    cell_status(a.area, s) == ERX_FILE_EIO, "A's read on slot %u not answered EIO", s);
	}
	CHECK(!erx_file_next(a.core, &taken), "a record of an ended owner handed on");
	CHECK(!small_answer(&a, handed[0], 0) && !small_answer(&a, handed[1], 0), "a reply of an ended owner taken");
	(void)erx_file_step(a.core, a.label, msg, message(msg, KIND_READ, 1, 3), 0, &answer);
	memcpy(&status, answer.head, sizeof(status));
	CHECK(status == ERX_FILE_EIO, "a read to an ended owner answered %d", status);
	CHECK(!erx_file_next(a.core, &taken), "a read to an ended owner queued");
	CHECK(!erx_file_owner_end(a.core, a_owner, ring, &nring).ok, "an owner ended twice");

	CHECK(erx_file_image_end(a.core, a.label).ok, "A not ended");
	CHECK(erx_file_next(a.core, &taken) && taken.carry.end == ERX_FILE_END_CALLER, "A's end not taken");
	CHECK(a.core->image[a_index].caller.state == CALLER_FREE, "A's index not freed at its end's take");
	CHECK(!erx_file_image_start(a.core, &area, a_owner, START, &a.label), "an image started for an ended owner");

	CHECK(erx_file_owner_end(a.core, b_owner, ring, &nring).ok && nring == 0, "B's owner not ended");
	CHECK(a.core->image[b_index].caller.state == CALLER_FREE, "B's index not freed at its owner's end");
	CHECK(!small_answer(&b, b_tag, 0), "a reply to B's read taken after its owner's end");
	munmap(b.area, sizeof(area_t));
	small_free(&a);
	printf("ok receiver\n");
}

/*
 * Descriptions and /tmp's tree in the core (docs/design-file-requests.md,
 * "Descriptions" and "Trees"), driven as the step drives them once the
 * resolver has placed a record: names in /tmp's tree, opens of the image
 * open table.  A step short of pages is given them and run again, and each
 * step's spare pages go back to the domain.
 */
#define	NOW	INT64_C(1700000000000000000)

static erx_ns_names_t
names(const char *text)
{
	return ((erx_ns_names_t){ .text = text, .len = strlen(text) });
}

/* Hands the core n pages for its reserve. */
static void
give(world_t *wd, uint32_t n)
{
	for (uint32_t i = 0; i < n; i++) {
		void *page;

		CHECK(posix_memalign(&page, ERX_TMP_PAGE, ERX_TMP_PAGE) == 0, "no memory");
		memset(page, 0, ERX_TMP_PAGE);
		erx_file_give(wd->core, page);
	}
}

/* A step's effects acted on: its spare pages freed, their count; a short step's lack given, *lack its count. */
static uint32_t
acted(world_t *wd, erx_file_effects_t fx, uint32_t *lack)
{
	*lack = fx.lack;
	give(wd, fx.lack);
	return (pages_free(fx.spare));
}

/* /tmp's tree started in the world's core. */
static void
tmp_started(world_t *wd)
{
	uint32_t lack;

	(void)acted(wd, erx_file_tmp_start(wd->core, TMP_CAP, NOW), &lack);
	CHECK(lack == 1, "a tree started in an empty reserve");
	(void)acted(wd, erx_file_tmp_start(wd->core, TMP_CAP, NOW), &lack);
	CHECK(lack == 0 && wd->core->tmp != NULL, "the tree not started");
}

/* The world with /tmp's tree started in the core. */
static void
tmp_world(world_t *wd)
{
	world_new(wd);
	tmp_started(wd);
}

/* An open of path in /tmp by image, run again with the pages a short step lacks: its answer. */
static erx_file_tmp_answer_t
tmp_open(world_t *wd, int image, const char *path, enum erx_tmp_access access, unsigned int options,
    erx_file_rights_t rights)
{
	erx_file_tmp_answer_t a;
	uint32_t lack;

	do {
		(void)acted(wd, erx_file_tmp_open(wd->core, wd->label[image], names(path), access, options, 0644,
		    (erx_file_entry_t){ .rights = rights, .dev = TMP_DEV }, NOW, &a), &lack);
		CHECK(lack == 0 || a.error == 0, "a short step answered an error");
	} while (lack > 0);
	return (a);
}

static uint64_t
opened(world_t *wd, int image, const char *path, enum erx_tmp_access access, unsigned int options,
    erx_file_rights_t rights)
{
	erx_file_tmp_answer_t a = tmp_open(wd, image, path, access, options, rights);

	CHECK(a.error == 0 && !a.carry, "open of %s answered %d", path, a.error);
	return (a.open);
}

static erx_file_tmp_answer_t
fstat_of(world_t *wd, int image, uint64_t open)
{
	erx_file_tmp_answer_t a;
	uint32_t lack;

	(void)acted(wd, erx_file_open_getattr(wd->core, wd->label[image], open, NOW, &a), &lack);
	CHECK(lack == 0, "an fstat was short");
	return (a);
}

static int
fchmod_of(world_t *wd, int image, uint64_t open, uint32_t mode)
{
	erx_tmp_changes_t ch = { .set = ERX_TMP_SET_MODE, .mode = mode };
	erx_file_tmp_answer_t a;
	uint32_t lack;

	(void)acted(wd, erx_file_open_setattr(wd->core, wd->label[image], open, &ch, NOW, &a), &lack);
	CHECK(!a.carry && lack == 0, "a /tmp setattr carried or was short");
	return (a.error);
}

static int
close_of(world_t *wd, int image, uint64_t open)
{
	erx_file_tmp_answer_t a;
	uint32_t lack;

	(void)acted(wd, erx_file_open_close(wd->core, wd->label[image], open, NOW, &a), &lack);
	return (a.error);
}

static uint64_t
shared(world_t *wd, int image, uint64_t open, int to)
{
	erx_file_tmp_answer_t a;
	uint32_t lack;

	(void)acted(wd, erx_file_open_share(wd->core, wd->label[image], open, wd->label[to], &a), &lack);
	CHECK(a.error == 0, "share of %llx answered %d", (unsigned long long)open, a.error);
	return (a.open);
}

static int
unlink_of(world_t *wd, int image, const char *path, erx_file_rights_t rights)
{
	erx_file_tmp_answer_t a;
	uint32_t lack;

	(void)acted(wd, erx_file_tmp_unlink(wd->core, wd->label[image], names(path), ERX_TMP_UNLINK_FILE, rights, NOW,
	    &a), &lack);
	return (a.error);
}

static erx_file_tmp_answer_t
stat_of(world_t *wd, int image, const char *path)
{
	erx_file_tmp_answer_t a;
	uint32_t lack;

	(void)acted(wd, erx_file_tmp_getattr(wd->core, wd->label[image], names(path), NOW, &a), &lack);
	return (a);
}

/* The free file nodes /tmp's tree counts, read by its statfs. */
static uint64_t
ffree(world_t *wd)
{
	erx_tmp_request_t q = { .op = ERX_TMP_STATFS };
	erx_tmp_reply_t r;
	uint32_t lack;

	CHECK(erx_tmp_step(wd->core->tmp, &wd->core->reserve, &q, UINT64_MAX, NOW, &r, &lack) == ERX_TMP_REPLY &&
	    r.error == 0, "statfs refused");
	return (r.statfs.ffree);
}

/* Makes path a file of /tmp, closed again. */
static void
made(world_t *wd, const char *path)
{
	CHECK(close_of(wd, 0, opened(wd, 0, path, ERX_TMP_READ_WRITE, ERX_FILE_O_CREAT, ERX_FILE_RW)) == 0, "close refused");
}

static void
tree_whole(world_t *wd)
{
	const char *broken = erx_tmp_tree_check(wd->core->tmp);

	CHECK(broken == NULL, "the tree broken: %s", broken);
}

/* "A description keeps its authority": fchmod checks the entry's rights, not the access mode. */
static void
test_authority(void)
{
	world_t wd;
	uint64_t rw, ro, child_rw, child_ro, wo, child_read;
	erx_file_tmp_answer_t a;
	uint32_t lack;

	program_tmp_world(&wd);
	made(&wd, "f");
	rw = opened(&wd, 0, "f", ERX_TMP_READ, 0, ERX_FILE_RW);
	ro = opened(&wd, 0, "f", ERX_TMP_READ, 0, ERX_FILE_RO);
	CHECK(fchmod_of(&wd, 0, rw, 0600) == 0, "fchmod through a read-only open of an rw entry refused");
	CHECK((fstat_of(&wd, 0, ro).attr.mode & 07777) == 0600, "the mode not changed");
	CHECK(fchmod_of(&wd, 0, ro, 0644) == EROFS, "fchmod through an ro entry not EROFS");
	CHECK((fstat_of(&wd, 0, rw).attr.mode & 07777) == 0600, "a refused fchmod changed the mode");
	/* The authority travels with the description to a child. */
	child_rw = shared(&wd, 0, rw, 1);
	child_ro = shared(&wd, 0, ro, 1);
	CHECK(fchmod_of(&wd, 1, child_rw, 0640) == 0, "an inherited rw entry's fchmod refused");
	CHECK(fchmod_of(&wd, 1, child_ro, 0644) == EROFS, "an inherited ro entry's fchmod not EROFS");
	CHECK((fstat_of(&wd, 1, child_ro).attr.mode & 07777) == 0640, "the inherited fchmod not seen");
	/* A share answers the description's access, which the child's open has and never more. */
	(void)acted(&wd, erx_file_open_share(wd.core, wd.label[0], ro, wd.label[1], &a), &lack);
	CHECK(a.error == 0 && a.access == ERX_TMP_READ, "a read open shared as %d", (int)a.access);
	/*
	 * The share is the receiver's own open: its number names the file for it
	 * and nothing for the starter, and the starter's number, as a forged
	 * startup descriptor would name it, nothing for the receiver.  It writes
	 * no more than the read open it shares.
	 */
	child_read = a.open;
	CHECK(fstat_of(&wd, 1, child_read).error == 0, "the receiver's share names nothing for it");
	CHECK(fstat_of(&wd, 0, child_read).error == EBADF, "the receiver's share names a row of the starter's");
	CHECK(fstat_of(&wd, 1, ro).error == EBADF, "the starter's number names its open for the receiver");
	(void)acted(&wd, erx_file_open_write(wd.core, wd.label[1], child_read, 0, "x", 1, NOW, &a), &lack);
	CHECK(a.error == EBADF, "a write through a read open's share answered %d", a.error);
	wo = opened(&wd, 0, "f", ERX_TMP_WRITE, 0, ERX_FILE_RW);
	(void)acted(&wd, erx_file_open_share(wd.core, wd.label[0], wo, wd.label[1], &a), &lack);
	CHECK(a.error == 0 && a.access == ERX_TMP_WRITE, "a write open shared as %d", (int)a.access);
	/* Writing, truncating and making need rw too; rx is no rw. */
	CHECK(tmp_open(&wd, 0, "f", ERX_TMP_WRITE, 0, ERX_FILE_RO).error == EROFS, "a write open through ro");
	CHECK(tmp_open(&wd, 0, "f", ERX_TMP_READ_WRITE, 0, ERX_FILE_RX).error == EROFS, "a write open through rx");
	CHECK(tmp_open(&wd, 0, "f", ERX_TMP_READ, ERX_TMP_O_TRUNC, ERX_FILE_RO).error == EROFS, "a truncating open through ro");
	CHECK(tmp_open(&wd, 0, "g", ERX_TMP_READ, ERX_FILE_O_CREAT, ERX_FILE_RO).error == EROFS, "a create through ro");
	CHECK(stat_of(&wd, 0, "g").error == ENOENT, "a refused create made its file");
	CHECK(unlink_of(&wd, 0, "f", ERX_FILE_RO) == EROFS, "an unlink through ro");
	tree_whole(&wd);
	world_free(&wd);
	printf("ok authority\n");
}

/* "A shared open": a child's inherited open names the parent's description. */
static void
test_shared(void)
{
	world_t wd;
	uint64_t parent, child;
	erx_file_tmp_answer_t a;
	const description_t *dp, *dc;

	program_tmp_world(&wd);
	parent = opened(&wd, 0, "f", ERX_TMP_READ_WRITE, ERX_FILE_O_CREAT, ERX_FILE_RW);
	child = shared(&wd, 0, parent, 1);
	CHECK(child != parent, "the child's open took the parent's number");
	dp = &wd.core->description[wd.core->image_open[(uint32_t)parent].description];
	dc = &wd.core->description[wd.core->image_open[(uint32_t)child].description];
	CHECK(dp == dc && dp->shares == 2, "the share is a copy");
	wd.core->description[wd.core->image_open[(uint32_t)parent].description].offset = 1234;
	CHECK(dc->offset == 1234, "the offset is not one");
	/* The parent's close leaves the child's open whole, even once the name is gone. */
	CHECK(unlink_of(&wd, 0, "f", ERX_FILE_RW) == 0, "unlink refused");
	CHECK(close_of(&wd, 0, parent) == 0, "the parent's close refused");
	a = fstat_of(&wd, 1, child);
	CHECK(a.error == 0 && a.attr.nlink == 0, "the child's open lost its file at the parent's close: %d", a.error);
	CHECK(fstat_of(&wd, 0, parent).error == EBADF, "a closed open still answers");
	CHECK(close_of(&wd, 1, child) == 0, "the child's close refused");
	tree_whole(&wd);
	world_free(&wd);
	printf("ok shared\n");
}

/* "Unlink while open", on /tmp: the open goes on, and the node is freed at the last close. */
static void
test_unlinked(void)
{
	world_t wd;
	uint64_t before, held, a, b;
	erx_file_tmp_answer_t out;

	tmp_world(&wd);
	before = ffree(&wd);
	a = opened(&wd, 0, "f", ERX_TMP_READ_WRITE, ERX_FILE_O_CREAT, ERX_FILE_RW);
	b = opened(&wd, 0, "f", ERX_TMP_READ, 0, ERX_FILE_RW);
	held = ffree(&wd);
	CHECK(stat_of(&wd, 0, "f").error == 0 && held < before, "the file not made");
	CHECK(unlink_of(&wd, 0, "f", ERX_FILE_RW) == 0, "unlink refused");
	CHECK(stat_of(&wd, 0, "f").error == ENOENT, "the name outlived its unlink");
	CHECK(tmp_open(&wd, 0, "f", ERX_TMP_READ, 0, ERX_FILE_RW).error == ENOENT, "an unlinked name opened");
	out = fstat_of(&wd, 0, a);
	CHECK(out.error == 0 && out.attr.nlink == 0 && out.attr.kind == ERX_TMP_FILE, "fstat after the unlink: %d",
	    out.error);
	CHECK(close_of(&wd, 0, a) == 0 && ffree(&wd) < before, "the node freed before its last close");
	CHECK(fstat_of(&wd, 0, b).error == 0, "the second open lost its file");
	CHECK(close_of(&wd, 0, b) == 0 && ffree(&wd) == before, "the node not freed at its last close");
	CHECK(close_of(&wd, 0, b) == EBADF, "a second close found its open");
	tree_whole(&wd);
	world_free(&wd);
	printf("ok unlinked\n");
}

/*
 * A program holds at most POOL_IMAGE_OPENS opens, by an open or a share,
 * and past them EMFILE; the programs together hold at most the table less
 * the Erlang's reserve, and past it ENFILE; the Erlang holds the rest, and a
 * program's close gives the programs a row again.
 */
static void
pool(void)
{
	world_t wd;
	uint64_t a_open[POOL_IMAGE_OPENS], b_open[3], erlang[POOL_RESERVE];
	erx_file_tmp_answer_t a;
	uint32_t lack;
	enum { A, B, ERLANG };

	world_shaped(&wd, &(erx_file_shape_t){ .images = POOL_IMAGES, .owners = 2, .opens = POOL_OPENS,
	    .image_opens = POOL_IMAGE_OPENS, .erlang_reserve = POOL_RESERVE, .label_end = LABEL_END }, 2);
	tmp_started(&wd);
	for (int i = 0; i < POOL_IMAGE_OPENS; i++)
		a_open[i] = opened(&wd, A, "p", ERX_TMP_READ, i == 0 ? ERX_FILE_O_CREAT : 0, ERX_FILE_RW);
	CHECK(tmp_open(&wd, A, "p", ERX_TMP_READ, 0, ERX_FILE_RW).error == EMFILE, "a program passed its descriptors");
	b_open[0] = opened(&wd, B, "p", ERX_TMP_READ, 0, ERX_FILE_RW);
	(void)acted(&wd, erx_file_open_share(wd.core, wd.label[B], b_open[0], wd.label[A], &a), &lack);
	CHECK(a.error == EMFILE, "a share passed a program's descriptors");
	b_open[1] = opened(&wd, B, "p", ERX_TMP_READ, 0, ERX_FILE_RW);
	CHECK(tmp_open(&wd, B, "p", ERX_TMP_READ, 0, ERX_FILE_RW).error == ENFILE, "the programs took the Erlang's reserve");
	(void)acted(&wd, erx_file_open_share(wd.core, wd.label[A], a_open[1], wd.label[B], &a), &lack);
	CHECK(a.error == ENFILE, "a share took the Erlang's reserve");
	for (int i = 0; i < POOL_RESERVE; i++)
		erlang[i] = opened(&wd, ERLANG, "p", ERX_TMP_READ, 0, ERX_FILE_RW);
	CHECK(tmp_open(&wd, ERLANG, "p", ERX_TMP_READ, 0, ERX_FILE_RW).error == ENFILE, "the Erlang passed a full table");
	CHECK(close_of(&wd, A, a_open[0]) == 0, "close refused");
	b_open[2] = opened(&wd, B, "p", ERX_TMP_READ, 0, ERX_FILE_RW);
	CHECK(tmp_open(&wd, B, "p", ERX_TMP_READ, 0, ERX_FILE_RW).error == ENFILE, "the programs passed their pool again");
	for (int i = 1; i < POOL_IMAGE_OPENS; i++)
		CHECK(close_of(&wd, A, a_open[i]) == 0, "close refused");
	for (int i = 0; i < 3; i++)
		CHECK(close_of(&wd, B, b_open[i]) == 0, "close refused");
	for (int i = 0; i < POOL_RESERVE; i++)
		CHECK(close_of(&wd, ERLANG, erlang[i]) == 0, "close refused");
	/*
	 * The Erlang shares only out: a share into it would take a row outside
	 * the programs' pool, so it is refused EINVAL and takes nothing.  At a
	 * full pool the Erlang's own open still succeeds, from its reserve, and
	 * its share into a program, as a start redirected through it makes,
	 * answers ENFILE and takes nothing either; once three of the programs'
	 * rows are free, the start's three shares succeed.
	 */
	a_open[0] = opened(&wd, A, "p", ERX_TMP_READ, 0, ERX_FILE_RW);
	(void)acted(&wd, erx_file_open_share(wd.core, wd.label[A], a_open[0], wd.label[ERLANG], &a), &lack);
	CHECK(a.error == EINVAL && wd.core->program_opens == 1, "a share into the Erlang answered %d", a.error);
	for (int i = 1; i < POOL_IMAGE_OPENS; i++)
		a_open[i] = opened(&wd, A, "p", ERX_TMP_READ, 0, ERX_FILE_RW);
	for (int i = 0; i < 2; i++)
		b_open[i] = opened(&wd, B, "p", ERX_TMP_READ, 0, ERX_FILE_RW);
	erlang[0] = opened(&wd, ERLANG, "p", ERX_TMP_READ, 0, ERX_FILE_RW);
	(void)acted(&wd, erx_file_open_share(wd.core, wd.label[ERLANG], erlang[0], wd.label[B], &a), &lack);
	CHECK(a.error == ENFILE, "a share from the Erlang past the programs' pool answered %d", a.error);
	CHECK(wd.core->program_opens == POOL_OPENS - POOL_RESERVE, "a refused share took a programs' row");
	for (int i = 1; i < POOL_RESERVE; i++)
		erlang[i] = opened(&wd, ERLANG, "p", ERX_TMP_READ, 0, ERX_FILE_RW);
	for (int i = 1; i < POOL_RESERVE; i++)
		CHECK(close_of(&wd, ERLANG, erlang[i]) == 0, "close refused");
	for (int i = 0; i < POOL_IMAGE_OPENS; i++) {
		CHECK(close_of(&wd, A, a_open[i]) == 0, "close refused");
		a_open[i] = shared(&wd, ERLANG, erlang[0], A);
	}
	for (int i = 0; i < POOL_IMAGE_OPENS; i++)
		CHECK(close_of(&wd, A, a_open[i]) == 0, "close refused");
	for (int i = 0; i < 2; i++)
		CHECK(close_of(&wd, B, b_open[i]) == 0, "close refused");
	CHECK(close_of(&wd, ERLANG, erlang[0]) == 0, "close refused");
	CHECK(wd.core->program_opens == 0 && wd.core->program_descriptions == 0, "the programs' counts kept a row");
	tree_whole(&wd);
	world_free(&wd);
}

/* An image reaches only the opens of its own table, a closed number names no later open, and an image's end closes its opens. */
static void
test_tables(void)
{
	world_t wd;
	uint64_t before, mine, again, all[OPENS];
	erx_file_tmp_answer_t a;
	erx_file_area_t area;
	uint32_t lack;

	program_tmp_world(&wd);
	before = ffree(&wd);
	mine = opened(&wd, 0, "f", ERX_TMP_READ_WRITE, ERX_FILE_O_CREAT, ERX_FILE_RW);
	/* Another image's open number names nothing for it. */
	CHECK(fstat_of(&wd, 1, mine).error == EBADF, "an image read another's description");
	CHECK(fchmod_of(&wd, 1, mine, 0600) == EBADF, "an image changed another's file");
	(void)acted(&wd, erx_file_open_share(wd.core, wd.label[1], mine, wd.label[1], &a), &lack);
	CHECK(a.error == EBADF, "an image shared another's open");
	CHECK(close_of(&wd, 1, mine) == EBADF, "an image closed another's open");
	CHECK(fstat_of(&wd, 0, mine).error == 0, "the image's open lost");
	CHECK(fstat_of(&wd, 0, OPENS).error == EBADF && fstat_of(&wd, 0, UINT64_MAX).error == EBADF,
	    "a number past the table");
	CHECK(fstat_of(&wd, 0, (uint32_t)mine | UINT64_C(7) << 32).error == EBADF, "a number of another generation");
	/* A closed number names no later open on its row. */
	CHECK(close_of(&wd, 0, mine) == 0, "close refused");
	for (uint32_t i = 0; i < OPENS; i++)
		all[i] = opened(&wd, i % 2, "f", ERX_TMP_READ, 0, ERX_FILE_RW);
	CHECK(fstat_of(&wd, 0, mine).error == EBADF, "a closed number named a later open");
	/* The session's Erlang has no limit of its own, but a full table refuses it, and the refused open leaves nothing in the tree. */
	CHECK(tmp_open(&wd, 1, "f", ERX_TMP_READ, 0, ERX_FILE_RW).error == ENFILE, "a full table took an open");
	CHECK(tmp_open(&wd, 1, "h", ERX_TMP_READ, ERX_FILE_O_CREAT, ERX_FILE_RW).error == ENFILE, "a full table took a create");
	CHECK(stat_of(&wd, 1, "h").error == ENOENT, "a refused create made its file");
	(void)acted(&wd, erx_file_open_share(wd.core, wd.label[0], all[0], wd.label[1], &a), &lack);
	CHECK(a.error == ENFILE, "a full table took a share");
	for (uint32_t i = 1; i < OPENS; i++)
		CHECK(close_of(&wd, i % 2, all[i]) == 0, "close refused");
	/* Names are checked by the tree: no dot-dot past a name, no file walked as a directory. */
	CHECK(tmp_open(&wd, 0, "f/..", ERX_TMP_READ, 0, ERX_FILE_RW).error != 0, "a dot-dot name walked");
	CHECK(stat_of(&wd, 0, "f/g").error == ENOTDIR, "a file walked as a directory");
	/* An image's end closes its opens, and a new image at its index reaches none of them. */
	again = shared(&wd, 0, all[0], 1);
	CHECK(unlink_of(&wd, 0, "f", ERX_FILE_RW) == 0, "unlink refused");
	CHECK(image_ended(wd.core, wd.label[0]), "end refused");
	CHECK(ffree(&wd) < before, "an image's end closed another image's share");
	CHECK(fstat_of(&wd, 1, again).error == 0, "the other image's share lost its file");
	CHECK(erx_file_area_of(wd.area[0], sizeof(area_t), ERX_PROG_DATA_SLOTS_MAX, &area) == ERX_OK &&
	    erx_file_image_start(wd.core, &area, ERX_FILE_OWNER_SESSION, START, &wd.label[0]), "restart refused");
	CHECK(fstat_of(&wd, 0, all[0]).error == EBADF, "a new image reached its index's old open");
	CHECK(image_ended(wd.core, wd.label[1]), "end refused");
	CHECK(ffree(&wd) == before, "an ended image's open kept its node");
	tree_whole(&wd);
	world_free(&wd);
	pool();
	printf("ok tables\n");
}

/* A step short of pages changes nothing; the pages past the keep come back in the effects. */
static void
test_short(void)
{
	world_t wd;
	erx_file_tmp_answer_t a;
	erx_file_effects_t fx;
	uint32_t fresh, lack;

	tmp_world(&wd);
	fresh = wd.core->open_fresh;
	fx = erx_file_tmp_open(wd.core, wd.label[0], names("f"), ERX_TMP_READ_WRITE, ERX_FILE_O_CREAT, 0644,
	    (erx_file_entry_t){ .rights = ERX_FILE_RW, .dev = TMP_DEV }, NOW, &a);
	CHECK(fx.lack > 0 && a.error == 0 && !fx.ok, "a create in an empty reserve not short");
	CHECK(wd.core->open_fresh == fresh && stat_of(&wd, 0, "f").error == ENOENT, "a short step changed something");
	(void)acted(&wd, fx, &lack);
	CHECK(tmp_open(&wd, 0, "f", ERX_TMP_READ_WRITE, ERX_FILE_O_CREAT, ERX_FILE_RW).error == 0, "the step run again refused");
	give(&wd, ERX_FILE_KEEP + 5);
	fx = erx_file_tmp_getattr(wd.core, wd.label[0], names(""), NOW, &a);
	CHECK(a.error == 0 && a.attr.kind == ERX_TMP_DIRECTORY, "the root's stat");
	CHECK(acted(&wd, fx, &lack) >= 5, "the pages past the keep not handed back");
	CHECK(acted(&wd, erx_file_tmp_getattr(wd.core, wd.label[0], names(""), NOW, &a), &lack) == 0,
	    "the reserve kept pages past its keep after a step");
	world_free(&wd);
	printf("ok short\n");
}

/* The closes the queue hands on, each to owner: their count, and the last's number in *number. */
static uint32_t
closes_to(world_t *wd, uint32_t owner, uint64_t *number)
{
	uint32_t n = 0;

	while (erx_file_next(wd->core, &taken)) {
		if (taken.carry.end != ERX_FILE_END_DESCRIPTION)
			continue;
		CHECK(taken.carry.owner == owner && taken.carry.op == ERX_FILE_OP_CLOSE && taken.carry.nwords == 1,
		    "a description's close handed to %u", taken.carry.owner);
		*number = taken.carry.word[0];
		n++;
	}
	return (n);
}

static erx_file_tmp_answer_t
described(world_t *wd, int image, uint32_t owner, uint64_t number, enum erx_tmp_access access,
    erx_file_rights_t rights)
{
	erx_file_tmp_answer_t a;
	erx_file_effects_t fx = erx_file_desc_owner(wd->core, wd->label[image], owner, number, access,
	    (erx_file_entry_t){ .rights = rights, .dev = TMP_DEV }, &a);

	CHECK(fx.ok == (a.error == 0) && fx.lack == 0, "a description's effects disagree with its answer");
	return (a);
}

/*
 * An owner open's description (docs/design-file-requests.md, "Descriptions")
 * in a session's core, which has no grant: it names the owner and the
 * owner's own number; its authority is the entry's; a record on it goes to
 * that owner, past the end of the image that opened it; its last share
 * queues the open's close to the owner, once; a refused description closes
 * the open it was given; and once the owner has ended, a record answers EIO
 * and no close is handed to it.
 */
static void
test_owners(void)
{
	const uint64_t number = UINT64_C(0x500000009);
	erx_tmp_changes_t ch = { .set = ERX_TMP_SET_MODE, .mode = 0600 };
	world_t wd;
	uint32_t o, nring, lack;
	uint64_t n, mine, theirs, ring[1];
	erx_file_tmp_answer_t a;

	program_world(&wd);
	CHECK(erx_file_owner_start(wd.core, &(const erx_file_owner_shape_t){ 0 }, &o), "no owner");
	a = described(&wd, 0, o, number, ERX_TMP_READ, ERX_FILE_RO);
	CHECK(a.error == 0, "a session's core refused an owner open's description: %d", a.error);
	mine = a.open;
	a = fstat_of(&wd, 0, mine);
	CHECK(a.error == 0 && a.carry && a.owner == o && a.owner_open == number,
	    "an owner's fstat not carried to it with its number");
	CHECK(fstat_of(&wd, 1, mine).error == EBADF, "another image reached the description");
	/* The authority is the entry's: ro refuses a change of attributes and a write open. */
	(void)acted(&wd, erx_file_open_setattr(wd.core, wd.label[0], mine, &ch, NOW, &a), &lack);
	CHECK(a.error == EROFS && !a.carry, "an ro entry's setattr carried: %d", a.error);
	CHECK(described(&wd, 0, o, 77, ERX_TMP_WRITE, ERX_FILE_RO).error == EROFS, "a write open through ro");
	CHECK(closes_to(&wd, o, &n) == 1 && n == 77, "a refused description left its owner's open open");
	/* A share outlives the image that opened it, and the open closes once, at the last share. */
	theirs = shared(&wd, 0, mine, 1);
	CHECK(erx_file_image_end(wd.core, wd.label[0]).ok, "image 0 not ended");
	CHECK(closes_to(&wd, o, &n) == 0, "an image's end closed a shared owner open");
	a = fstat_of(&wd, 1, theirs);
	CHECK(a.error == 0 && a.carry && a.owner == o && a.owner_open == number,
	    "the child's share lost its owner open at the parent's end");
	CHECK(close_of(&wd, 1, theirs) == 0 && closes_to(&wd, o, &n) == 1 && n == number,
	    "the last share's close did not close the owner's open once");
	CHECK(close_of(&wd, 1, theirs) == EBADF, "a closed open still answers");
	/* The owner's end: a record answers EIO, and no close goes to it, queued before or made after. */
	mine = described(&wd, 1, o, 41, ERX_TMP_READ, ERX_FILE_RW).open;
	theirs = described(&wd, 1, o, 42, ERX_TMP_READ, ERX_FILE_RW).open;
	CHECK(close_of(&wd, 1, theirs) == 0, "the close refused");
	CHECK(erx_file_owner_end(wd.core, o, ring, &nring).ok, "the owner not ended");
	a = fstat_of(&wd, 1, mine);
	CHECK(a.error == EIO && !a.carry, "a record on an ended owner's open: %d", a.error);
	CHECK(close_of(&wd, 1, mine) == 0, "the close of an ended owner's open refused");
	CHECK(closes_to(&wd, o, &n) == 0, "a close handed to an ended owner");
	CHECK(described(&wd, 1, o, 43, ERX_TMP_READ, ERX_FILE_RO).error == EIO, "a description of an ended owner's open");
	for (uint32_t i = 0; i < wd.core->description_fresh; i++)
		CHECK(wd.core->description[i].kind == DESCRIPTION_FREE, "description %u not free", i);
	world_free(&wd);
	printf("ok owners\n");
}

/*
 * An image's namespace table (docs/design-file-requests.md, "One
 * resolver"): set at its start, which refuses an image without one,
 * replaced whole, held by a resolution past a replace and the image's end,
 * and handed back once, when its last hold goes.
 */
/* Whether text, whole, reads as a table: the reader must leave nothing after it. */
static erx_file_ns_t *
table_of(const char *text, void *mem)
{
	const char *at = text;
	erx_file_ns_t *ns = erx_file_ns_read(&at, text + strlen(text), mem, erx_file_ns_room(strlen(text)));

	return (ns != NULL && *at == '\0' ? ns : NULL);
}

/* A table and a start in the session Erlang's text (erx_file_ns_read, erx_file_start_read). */
static void
test_starts(void)
{
	static _Alignas(8) char mem[1 << 16];
	static char text[3 * ERX_PATH_MAX];
	static const char *const refused[] = {
		"1 1 2 0 3 tmp 0  0 ",		/* the second's: a count past the entries */
		"1 0 2 0 3 tmp 0  ",		/* a provider kind below the kinds */
		"1 8 2 0 3 tmp 0  ",		/* a provider kind past the kinds */
		"1 257 2 0 3 tmp 0  ",		/* a provider kind past a byte, /tmp's in its low byte */
		"1 1 2 7 3 tmp 0  ",		/* a dev for /tmp, whose dev follows from its kind */
		"1 3 1 7 3 bin 0  ",		/* a dev for /bin */
		"1 1 4 0 3 tmp 0  ",		/* rights out of range */
		"1 1 2 0 9 tmp 0  ",		/* a text past the bytes */
		"1 1 2 0 5 a/../ 0  ",		/* a trailing slash */
		"1 1 2 0 4 a/.. 0  ",		/* .. */
		"1 1 2 0 3 a/. 0  ",		/* . */
		"1 1 2 0 3 a// 0  ",		/* an empty name */
		"1 1 2 0 3 /ab 0  ",		/* a leading slash */
		"1 1 2 0 3tmp 0  ",		/* no space after a length */
		"1 1 2 x 3 tmp 0  ",		/* a word that is no number */
		"18446744073709551616 ",	/* a word past 64 bits */
	};
	erx_file_start_t start;
	erx_file_ns_t *ns;
	const char *at;
	size_t n;

	ns = table_of("2 1 2 0 3 tmp 0  4 1 7 4 data 5 a b/c ", mem);
	CHECK(ns != NULL && ns->table.count == 2 && ns->holds == 0, "a table of two entries refused");
	CHECK(ns->providers[0].kind == ERX_FILE_PROVIDER_TMP && ns->providers[0].entry.rights == ERX_FILE_RW &&
	    ns->providers[0].entry.dev == TMP_DEV, "the first entry's provider misread");
	CHECK(ns->providers[1].kind == ERX_FILE_PROVIDER_GRANT && ns->providers[1].entry.rights == ERX_FILE_RO &&
	    ns->providers[1].entry.dev == 7, "the second entry's provider misread");
	CHECK(ns->table.entries[0].point.len == 3 && memcmp(ns->table.entries[0].point.text, "tmp", 3) == 0 &&
	    ns->table.entries[0].root.len == 0, "the first entry's places misread");
	CHECK(ns->table.entries[1].root.len == 5 && memcmp(ns->table.entries[1].root.text, "a b/c", 5) == 0,
	    "a root with a space misread");
	/* Each fixed tree's files have a dev of their own, which no owner's takes. */
	ns = table_of("3 1 2 0 3 tmp 0  2 1 0 0  0  3 1 0 3 bin 0  ", mem);
	CHECK(ns != NULL && ns->providers[0].entry.dev != ns->providers[1].entry.dev &&
	    ns->providers[1].entry.dev != ns->providers[2].entry.dev &&
	    ns->providers[0].entry.dev != ns->providers[2].entry.dev && ns->providers[2].entry.dev > UINT32_MAX,
	    "the fixed trees' devs not one for each tree");
	/* A program's whole table holds ERX_NS_WHOLE_MAX entries, and one more is refused whole. */
	for (uint32_t count = ERX_NS_WHOLE_MAX; count <= ERX_NS_WHOLE_MAX + 1; count++) {
		n = (size_t)snprintf(text, sizeof(text), "%u ", count);
		for (uint32_t i = 0; i < count; i++)
			n += (size_t)snprintf(text + n, sizeof(text) - n, "5 1 0 1 a 0  ");
		CHECK((table_of(text, mem) != NULL) == (count == ERX_NS_WHOLE_MAX), "the whole table's bound misread");
	}
	CHECK(table_of("0 ", mem) != NULL, "the empty table refused");
	for (size_t i = 0; i < sizeof(refused) / sizeof(refused[0]); i++)
		CHECK(table_of(refused[i], mem) == NULL, "a table of another form accepted");
	/* A name of ERX_NAME_MAX bytes is a place, and one byte more is not. */
	n = (size_t)snprintf(text, sizeof(text), "1 1 2 0 %u ", ERX_NAME_MAX);
	memset(text + n, 'n', ERX_NAME_MAX);
	memcpy(text + n + ERX_NAME_MAX, " 0  ", 5);
	CHECK(table_of(text, mem) != NULL, "a name of ERX_NAME_MAX bytes refused");
	n = (size_t)snprintf(text, sizeof(text), "1 1 2 0 %u ", ERX_NAME_MAX + 1);
	memset(text + n, 'n', ERX_NAME_MAX + 1);
	memcpy(text + n + ERX_NAME_MAX + 1, " 0  ", 5);
	CHECK(table_of(text, mem) == NULL, "a name past ERX_NAME_MAX accepted");
	/* ERX_NS_NAMES_MAX names of one byte fit; one more does not. */
	for (uint32_t names = ERX_NS_NAMES_MAX; names <= ERX_NS_NAMES_MAX + 1; names++) {
		n = (size_t)snprintf(text, sizeof(text), "1 1 2 0 %u ", 2 * names - 1);
		for (uint32_t i = 0; i < names; i++)
			memcpy(text + n + 2 * i, i + 1 < names ? "a/" : "a", 2);
		memcpy(text + n + 2 * names - 1, " 0  ", 5);
		CHECK((table_of(text, mem) != NULL) == (names == ERX_NS_NAMES_MAX), "the names' bound misread");
	}
	at = "1000 2000 7 usr/bin 1 1 2 0 3 tmp 0  bin/ls";
	CHECK(erx_file_start_read(&at, at + strlen(at), mem, erx_file_ns_room(strlen(at)), &start),
	    "a start refused");
	CHECK(start.uid == 1000 && start.gid == 2000 && start.cwd.len == 7 &&
	    memcmp(start.cwd.text, "usr/bin", 7) == 0 && start.ns->table.count == 1 && strcmp(at, "bin/ls") == 0,
	    "a start misread");
	at = "4294967296 0 0  0 ";
	CHECK(!erx_file_start_read(&at, at + strlen(at), mem, sizeof(mem), &start), "a user past 32 bits accepted");
	at = "0 0 2 .. 0 ";
	CHECK(!erx_file_start_read(&at, at + strlen(at), mem, sizeof(mem), &start), "a working directory of .. accepted");
	at = "1 1 2 0 3 tmp 0  ";
	CHECK(erx_file_ns_read(&at, at + strlen(at), mem, sizeof(erx_file_ns_t)) == NULL,
	    "a table read into less than its room");
	printf("ok starts\n");
}

static void
test_namespaces(void)
{
	static char long_cwd[ERX_PATH_MAX + 1];
	erx_file_ns_t a = { 0 }, b = { 0 };
	erx_file_area_t area;
	erx_file_effects_t fx;
	erx_file_ns_t *held;
	const image_t *im;
	world_t wd;
	uint64_t label;

	world_new(&wd);
	CHECK(erx_file_image_end(wd.core, wd.label[0]).let_go == NULL, "a start table handed back while another image holds it");
	CHECK(erx_file_image_end(wd.core, wd.label[1]).let_go == &no_ns, "a start table kept past its last image");
	while (erx_file_next(wd.core, &taken))
		;
	CHECK(erx_file_area_of(wd.area[0], sizeof(area_t), ERX_PROG_DATA_SLOTS_MAX, &area) == ERX_OK, "no area");
	CHECK(!erx_file_image_start(wd.core, &area, ERX_FILE_OWNER_SESSION, &(const erx_file_start_t){ .ns = NULL },
	    &label), "an image started without a table");
	memset(long_cwd, 'a', sizeof(long_cwd));
	CHECK(!erx_file_image_start(wd.core, &area, ERX_FILE_OWNER_SESSION,
	    &(const erx_file_start_t){ .ns = &a, .cwd = { long_cwd, sizeof(long_cwd) } }, &label) && a.holds == 0,
	    "an image started with a working directory past ERX_PATH_MAX");
	CHECK(erx_file_image_start(wd.core, &area, ERX_FILE_OWNER_SESSION,
	    &(const erx_file_start_t){ .ns = &a, .cwd = { "home/u", 6 }, .uid = 7, .gid = 8 }, &wd.label[0]), "no image");
	CHECK(erx_file_image_start(wd.core, &area, ERX_FILE_OWNER_SESSION, &(const erx_file_start_t){ .ns = &a },
	    &wd.label[1]) && a.holds == 2, "a table shared by two images not held twice");
	im = &wd.core->image[erx_file_caller_live(wd.core, wd.label[0])];
	CHECK(im->cwd_len == 6 && memcmp(im->cwd, "home/u", 6) == 0 && im->uid == 7 && im->gid == 8,
	    "the start's working directory, user and group not kept");
	/* A resolution in flight holds the old table past the replace and the image's end. */
	held = erx_file_ns_hold(wd.core, wd.label[0]);
	CHECK(held == &a && a.holds == 3, "a resolution's hold not taken");
	fx = erx_file_ns_replace(wd.core, wd.label[0], &b);
	CHECK(fx.ok && fx.let_go == NULL && a.holds == 2 && b.holds == 1 && im->ns == &b, "the replace not whole");
	CHECK(erx_file_image_end(wd.core, wd.label[1]).let_go == NULL && a.holds == 1, "a held table handed back");
	CHECK(erx_file_ns_let(held) == &a && a.holds == 0, "the last hold's let did not hand the table back");
	/* A table replaced with itself is kept; the image's end hands back its last hold. */
	fx = erx_file_ns_replace(wd.core, wd.label[0], &b);
	CHECK(fx.ok && fx.let_go == NULL && b.holds == 1, "a table replaced with itself handed back");
	CHECK(!erx_file_ns_replace(wd.core, wd.label[1], &a).ok && a.holds == 0, "an ended image's table replaced");
	CHECK(!erx_file_ns_replace(wd.core, wd.label[0], NULL).ok, "a table replaced with none");
	CHECK(erx_file_image_end(wd.core, wd.label[0]).let_go == &b && b.holds == 0, "the image's end kept its table");
	CHECK(erx_file_ns_hold(wd.core, wd.label[0]) == NULL, "an ended image's table held");
	while (erx_file_next(wd.core, &taken))
		;
	world_free(&wd);
	printf("ok namespaces\n");
}

/* A program's fstat or close of open through the gate on slot 0, record number: the gate's answer. */
static erx_file_answer_t
gate_send(world_t *wd, int image, uint16_t op, uint64_t open, uint32_t number)
{
	uint8_t msg[sizeof(erx_file_call_word_t) + ERX_FILE_HEAD_MAX] = { 0 };
	const erx_file_call_word_t w = { .sequence = number, .slot = 0 };
	erx_file_answer_t answer;
	size_t len;

	memcpy(msg, &w, sizeof(w));
	if (op == ERX_FILE_OP_GETATTR) {
		erx_file_getattr_head_t h;

		memset(&h, 0, sizeof(h));
		h.op = op;
		h.version = ERX_FILE_RECORD_VERSION;
		h.place.number = ERX_FILE_PLACE_AT;
		h.place.u.at.f0 = open;
		h.place.u.at.f2 = ERX_FILE_LINK_FOLLOW;
		memcpy(msg + sizeof(w), &h, sizeof(h));
		len = sizeof(h);
	} else {
		erx_file_close_head_t h;

		memset(&h, 0, sizeof(h));
		h.op = op;
		h.version = ERX_FILE_RECORD_VERSION;
		h.open = open;
		memcpy(msg + sizeof(w), &h, sizeof(h));
		len = sizeof(h);
	}
	(void)erx_file_step(wd->core, wd->label[image], msg, sizeof(w) + len, NOW, &answer);
	return (answer);
}

static int32_t
gate_status(const erx_file_answer_t *a)
{
	int32_t status;

	memcpy(&status, a->head, sizeof(status));
	return (status);
}

/*
 * The gate on a description of /tmp's tree (docs/design-file-requests.md,
 * "The file gate and the file thread"): an fstat is answered in the step,
 * its reply head encoded from the tree, and a retry replays it; a close
 * ends the open in the step; a number that names no open of the image
 * answers EBADF, since the gate carries only the core's numbers.
 */
static void
test_gate(void)
{
	erx_file_getattr_reply_t r;
	erx_file_answer_t ans;
	world_t wd;
	uint64_t open;

	tmp_world(&wd);
	open = opened(&wd, 0, "f", ERX_TMP_READ_WRITE, ERX_FILE_O_CREAT, ERX_FILE_RW);
	CHECK(fchmod_of(&wd, 0, open, 0640) == 0, "fchmod refused");
	ans = gate_send(&wd, 0, ERX_FILE_OP_GETATTR, open, 1);
	CHECK(gate_status(&ans) == 0 && ans.size == sizeof(r), "the fstat not answered in the step: %d, %u bytes",
	    gate_status(&ans), ans.size);
	memcpy(&r, ans.head, sizeof(r));
	CHECK(r.attr.mode == (S_IFREG | 0640) && r.attr.nlink == 1 && r.attr.size == 0 &&
	    r.attr.uid == ERX_TMP_OWNER && r.attr.gid == ERX_TMP_OWNER && r.dev == TMP_DEV && r.attr.qid.e0 == 0 &&
	    r.attr.qid.e2 == fstat_of(&wd, 0, open).attr.ino && r.attr.mtime.e0 == (uint64_t)(NOW / 1000000000),
	    "the fstat's reply head not the tree's attributes");
	CHECK((r.attr.valid & (ERX_P9_GETATTR_MASK_MODE | ERX_P9_GETATTR_MASK_SIZE | ERX_P9_GETATTR_MASK_INO)) ==
	    (ERX_P9_GETATTR_MASK_MODE | ERX_P9_GETATTR_MASK_SIZE | ERX_P9_GETATTR_MASK_INO), "the reply's valid mask");
	CHECK(!erx_file_next(wd.core, &taken), "a /tmp fstat handed to an owner");
	CHECK(atomic_load_explicit(&wd.area[0]->cells[0].sequence, memory_order_acquire) == 1,
	    "the step's answer left the cell's number behind, so the program's next record would replay it");
	ans = gate_send(&wd, 1, ERX_FILE_OP_GETATTR, open, 1);
	CHECK(gate_status(&ans) == EBADF && !erx_file_next(wd.core, &taken),
	    "another image's number not answered EBADF in the step");
	/* The close ends the open in the step; its retry replays the kept answer. */
	ans = gate_send(&wd, 0, ERX_FILE_OP_CLOSE, open, 2);
	CHECK(gate_status(&ans) == 0 && fstat_of(&wd, 0, open).error == EBADF, "the close not answered in the step");
	ans = gate_send(&wd, 0, ERX_FILE_OP_CLOSE, open, 2);
	CHECK(gate_status(&ans) == 0, "the close's retry not replayed: %d", gate_status(&ans));
	CHECK(!erx_file_next(wd.core, &taken), "a /tmp close handed to an owner");
	tree_whole(&wd);
	world_free(&wd);
	printf("ok gate\n");
}

/* A step run again, with the pages its short answer lacked, until it is not short. */
#define	STEPPED(wd, call)	do {							\
	uint32_t lack_;									\
	do									\
		(void)acted((wd), (call), &lack_);				\
	while (lack_ > 0);							\
} while (0)

/* A program's stat of path through the gate on slot 0, record number, following its last link when follow: the gate's answer. */
static erx_file_answer_t
gate_stat(world_t *wd, const char *path, bool follow, uint32_t number)
{
	uint8_t msg[sizeof(erx_file_call_word_t) + ERX_FILE_HEAD_MAX] = { 0 };
	const erx_file_call_word_t w = { .sequence = number, .slot = 0 };
	erx_file_getattr_head_t h;
	erx_file_answer_t answer;

	memset(&h, 0, sizeof(h));
	h.op = ERX_FILE_OP_GETATTR;
	h.version = ERX_FILE_RECORD_VERSION;
	h.place.number = ERX_FILE_PLACE_CWD;
	h.place.u.cwd.f0 = (uint32_t)strlen(path);
	h.place.u.cwd.f1 = follow ? ERX_FILE_LINK_FOLLOW : ERX_FILE_LINK_NOFOLLOW;
	memcpy(msg, &w, sizeof(w));
	memcpy(msg + sizeof(w), &h, sizeof(h));
	memcpy(wd->area[0]->slots, path, strlen(path));
	(void)erx_file_step(wd->core, wd->label[0], msg, sizeof(w) + sizeof(h), NOW, &answer);
	return (answer);
}

/*
 * The release of test_release: a table built from these entries as a
 * runtime's start builds it (erx_release_fs_build), the bytes it maps, and
 * the checks gate_head played the runtime for.
 */
static const struct { const char *path; uint8_t kind; uint64_t size, offset; } release_entries[] = {
	{ "bench/tree/f", ERX_ENTRY_FILE, 10, 0 },
	{ "bench/tree/p", ERX_ENTRY_PROGRAM, 3, 10 },
	{ "e", ERX_ENTRY_DIRECTORY, 0, 0 },
	{ "etc/motd", ERX_ENTRY_FILE, 2, 13 },
};
static const uint8_t release_bytes[] = "0123456789abcHI";
/* The position a listing's mount entries follow, 2^62 (docs/design-programs.md, "Listing a directory"). */
#define	MOUNT_BASE	(UINT64_C(1) << 62)
static erx_release_fs_t release;
static unsigned int releases_checked;

static int
release_entry(uint64_t index, erx_release_entry_t *e)
{
	if (index >= sizeof(release_entries) / sizeof(release_entries[0]))
		return (ERX_ERANGE);
	*e = (erx_release_entry_t){ .size = release_entries[index].size, .offset = release_entries[index].offset,
	    .kind = release_entries[index].kind, .path_length = strlen(release_entries[index].path) };
	memcpy(e->path, release_entries[index].path, e->path_length);
	return (0);
}

/* The mode a stat through the gate answered, or its status when it answered none. */
static int64_t
stat_mode(world_t *wd, const char *path, bool follow, uint32_t number)
{
	const erx_file_answer_t ans = gate_stat(wd, path, follow, number);
	erx_file_getattr_reply_t r;

	CHECK(!erx_file_next(wd->core, &taken), "the stat of %s handed to an owner", path);
	if (gate_status(&ans) != 0)
		return (gate_status(&ans));
	memcpy(&r, ans.head, sizeof(r));
	CHECK(r.dev == TMP_DEV, "the stat of %s not on the entry's dev", path);
	return (r.attr.mode & S_IFMT);
}

/*
 * A stat by path, gate first (docs/design-file-requests.md, "One
 * resolver"): the core answers a path that lands wholly on its tree, a
 * name no entry of the whole table places ENOENT and an ended entry's EIO,
 * and every other one resend; links within /tmp are followed in the step,
 * and a link out of it goes elsewhere.  Each answer takes one step and
 * hands nothing to an owner.
 */
static void
test_paths(void)
{
	static _Alignas(8) char mem[1 << 12];
	char text[128];
	erx_file_tmp_answer_t a;
	erx_file_answer_t ans;
	erx_file_ns_t *ns;
	uint32_t n = 0;
	world_t wd;

	tmp_world(&wd);
	/* /w is an entry of /tmp's tree narrowed to its name x, which is made a file. */
	(void)snprintf(text, sizeof(text), "6 1 2 0 3 tmp 0  1 2 0 1 w 1 x 4 2 0 4 data 0  4 2 0 3 dev 0  6 1 0 4 gone 0  2 1 0 3 rel 0  ");
	CHECK((ns = table_of(text, mem)) != NULL, "the table refused");
	CHECK(erx_file_ns_replace(wd.core, wd.label[0], ns).ok, "the table not set");
	(void)opened(&wd, 0, "f", ERX_TMP_READ_WRITE, ERX_FILE_O_CREAT, ERX_FILE_RW);
	(void)opened(&wd, 0, "x", ERX_TMP_READ_WRITE, ERX_FILE_O_CREAT, ERX_FILE_RW);
	STEPPED(&wd, erx_file_tmp_mkdir(wd.core, wd.label[0], names("d"), 0755, ERX_FILE_RW, NOW, &a));
	STEPPED(&wd, erx_file_tmp_symlink(wd.core, wd.label[0], names("m"), (erx_tmp_bytes_t){ (const uint8_t *)"f", 1 },
	    ERX_FILE_RW, NOW, &a));
	STEPPED(&wd, erx_file_tmp_symlink(wd.core, wd.label[0], names("k"),
	    (erx_tmp_bytes_t){ (const uint8_t *)"/tmp/d", 6 }, ERX_FILE_RW, NOW, &a));
	STEPPED(&wd, erx_file_tmp_symlink(wd.core, wd.label[0], names("l"),
	    (erx_tmp_bytes_t){ (const uint8_t *)"/data/f/", 8 }, ERX_FILE_RW, NOW, &a));
	CHECK(stat_mode(&wd, "/tmp/f", true, ++n) == S_IFREG, "a file on /tmp not answered in the step");
	CHECK(stat_mode(&wd, "/tmp/m", true, ++n) == S_IFREG, "a link within /tmp not followed");
	CHECK(stat_mode(&wd, "/tmp/m", false, ++n) == S_IFLNK, "an lstat followed the link");
	CHECK(stat_mode(&wd, "/tmp/k/", true, ++n) == S_IFDIR, "an absolute link back into /tmp not followed");
	CHECK(stat_mode(&wd, "/tmp", true, ++n) == S_IFDIR, "the top of /tmp's entry not answered");
	CHECK(stat_mode(&wd, "/tmp/nope", true, ++n) == ENOENT, "a name missing on /tmp not ENOENT");
	CHECK(stat_mode(&wd, "/tmp/f/", true, ++n) == ENOTDIR, "a trailing slash after a file not ENOTDIR");
	/* An entry whose root is no directory has no place in the namespace: ENOENT, at its top and below it. */
	CHECK(stat_mode(&wd, "/w", true, ++n) == ENOENT, "the top of an entry whose root is a file not ENOENT");
	CHECK(stat_mode(&wd, "/w/y", true, ++n) == ENOENT, "a name below an entry whose root is a file not ENOENT");
	/* What leaves /tmp's entry: a link out of it, an owner's entry, a name no entry places, the empty root. */
	CHECK(stat_mode(&wd, "/tmp/l", true, ++n) == ERX_FILE_STATUS_RESEND, "a link out of /tmp answered");
	CHECK(stat_mode(&wd, "/tmp/l", false, ++n) == S_IFLNK, "an lstat of a link out of /tmp not answered");
	CHECK(stat_mode(&wd, "/dev/null", true, ++n) == ERX_FILE_STATUS_RESEND, "an owner's entry answered");
	/* The release slice's entry, rooted where /tmp's tree holds f, is no entry of /tmp's tree. */
	CHECK(stat_mode(&wd, "/rel/f", true, ++n) == ERX_FILE_STATUS_RESEND, "a release entry walked on /tmp's tree");
	CHECK(stat_mode(&wd, "/", true, ++n) == ERX_FILE_STATUS_RESEND, "the empty root answered");
	/* A retry replays the kept answer. */
	ans = gate_stat(&wd, "/tmp/f", true, n);
	CHECK(gate_status(&ans) == ERX_FILE_STATUS_RESEND &&
	    !erx_file_next(wd.core, &taken), "a retry of an elsewhere answer not replayed");
	/* The table is the program's whole table: a name none of its entries places is placed by none. */
	CHECK(stat_mode(&wd, "/bin/ls", true, ++n) == ENOENT, "a name no entry places not ENOENT");
	CHECK(stat_mode(&wd, "/tmp/../bin", true, ++n) == ENOENT, "a walk up out of /tmp to a name no entry places");
	CHECK(stat_mode(&wd, "/bin/../tmp/f", true, ++n) == ENOENT, "a path through a name no entry places not ENOENT");
	CHECK(stat_mode(&wd, "/nope/x", true, ++n) == ENOENT, "a name below a name no entry places not ENOENT");
	CHECK(stat_mode(&wd, "/gone", true, ++n) == EIO && stat_mode(&wd, "/gone/x", true, ++n) == EIO,
	    "an entry whose provider has ended not EIO");
	/* A program narrowed to /tmp: /x is no name of its namespace. */
	CHECK((ns = table_of("1 1 2 0 3 tmp 0  ", mem + sizeof(mem) / 2)) != NULL &&
	    erx_file_ns_replace(wd.core, wd.label[0], ns).ok, "the table narrowed to /tmp not set");
	CHECK(stat_mode(&wd, "/x", true, ++n) == ENOENT && stat_mode(&wd, "/tmp/f", true, ++n) == S_IFREG,
	    "a program narrowed to /tmp answered more than its /tmp");
	tree_whole(&wd);
	world_free(&wd);
	printf("ok paths\n");
}

/* Sends head, len bytes, on slot 0 of image as record number, its tail already in the slot: the gate's answer. */
static erx_file_answer_t
gate_head(world_t *wd, int image, const void *head, size_t len, uint32_t number)
{
	uint8_t msg[sizeof(erx_file_call_word_t) + ERX_FILE_HEAD_MAX] = { 0 };
	const erx_file_call_word_t w = { .sequence = number, .slot = 0 };
	erx_file_answer_t answer;
	erx_file_effects_t fx;
	uint32_t lack;

	memcpy(msg, &w, sizeof(w));
	memcpy(msg + sizeof(w), head, len);
	/* A short step changed nothing; it runs again once given the pages it lacked or the file checked. */
	do {
		fx = erx_file_step(wd->core, wd->label[image], msg, sizeof(w) + len, NOW, &answer);
		(void)acted(wd, fx, &lack);
		if (fx.check != 0) {
			releases_checked++;
			erx_release_fs_check_passed(&release, fx.check - 1);
		}
	} while (lack > 0 || fx.check != 0);
	CHECK(!erx_file_next(wd->core, &taken), "a record of image %d handed to an owner", image);
	return (answer);
}

/* A program's open of path through the gate with the record's access and flags: the open, or minus the status. */
static int64_t
gate_open(world_t *wd, int image, const char *path, uint8_t access, uint32_t flags, bool follow, uint32_t number)
{
	erx_file_open_head_t h;
	erx_file_open_reply_t r;
	erx_file_answer_t ans;

	memset(&h, 0, sizeof(h));
	h.op = ERX_FILE_OP_OPEN;
	h.version = ERX_FILE_RECORD_VERSION;
	h.place.number = ERX_FILE_PLACE_CWD;
	h.place.u.cwd.f0 = (uint32_t)strlen(path);
	h.place.u.cwd.f1 = follow ? ERX_FILE_LINK_FOLLOW : ERX_FILE_LINK_NOFOLLOW;
	h.access = access;
	h.flags = flags;
	h.mode = 0644;
	memcpy(wd->area[image]->slots, path, strlen(path));
	ans = gate_head(wd, image, &h, sizeof(h), number);
	if (gate_status(&ans) != 0)
		return (-(int64_t)gate_status(&ans));
	memcpy(&r, ans.head, sizeof(r));
	CHECK(r.open != 0, "an open of %s answered no number", path);
	return ((int64_t)r.open);
}

/* A read of count bytes, or a write of text, of open at offset through the gate: the count, or minus the status. */
static int64_t
gate_io(world_t *wd, int image, uint64_t open, uint64_t offset, const char *text, uint32_t count, uint32_t number)
{
	erx_file_answer_t ans;

	if (text == NULL) {
		erx_file_read_head_t h;
		erx_file_read_reply_t r;

		memset(&h, 0, sizeof(h));
		h = (erx_file_read_head_t){ .op = ERX_FILE_OP_READ, .version = ERX_FILE_RECORD_VERSION, .open = open,
		    .offset = offset, .count = count };
		ans = gate_head(wd, image, &h, sizeof(h), number);
		memcpy(&r, ans.head, sizeof(r));
		return (gate_status(&ans) != 0 ? -(int64_t)gate_status(&ans) : (int64_t)r.data);
	} else {
		erx_file_write_head_t h;
		erx_file_write_reply_t r;

		memset(&h, 0, sizeof(h));
		h = (erx_file_write_head_t){ .op = ERX_FILE_OP_WRITE, .version = ERX_FILE_RECORD_VERSION, .open = open,
		    .offset = offset, .data = (uint32_t)strlen(text) };
		memcpy(wd->area[image]->slots, text, strlen(text));
		ans = gate_head(wd, image, &h, sizeof(h), number);
		memcpy(&r, ans.head, sizeof(r));
		return (gate_status(&ans) != 0 ? -(int64_t)gate_status(&ans) : (int64_t)r.count);
	}
}

/* An lseek of open through the gate: the offset reached, or minus the status. */
static int64_t
gate_seek(world_t *wd, int image, uint64_t open, int64_t offset, uint8_t whence, uint32_t number)
{
	erx_file_seek_head_t h;
	erx_file_seek_reply_t r;
	erx_file_answer_t ans;

	memset(&h, 0, sizeof(h));
	h = (erx_file_seek_head_t){ .op = ERX_FILE_OP_SEEK, .version = ERX_FILE_RECORD_VERSION, .open = open,
	    .offset = offset, .whence = whence };
	ans = gate_head(wd, image, &h, sizeof(h), number);
	memcpy(&r, ans.head, sizeof(r));
	return (gate_status(&ans) != 0 ? -(int64_t)gate_status(&ans) : (int64_t)r.offset);
}

/*
 * A setattr of open through the gate, the place the open with no path,
 * changing the fields present names to mode, size and both times {sec, nsec}:
 * minus the status.
 */
static int64_t
gate_setattr(world_t *wd, int image, uint64_t open, uint32_t present, uint32_t mode, uint64_t size, uint64_t sec,
    uint32_t nsec, uint32_t number)
{
	erx_file_setattr_head_t h;
	erx_file_answer_t ans;

	memset(&h, 0, sizeof(h));
	h.op = ERX_FILE_OP_SETATTR;
	h.version = ERX_FILE_RECORD_VERSION;
	h.place.number = ERX_FILE_PLACE_AT;
	h.place.u.at.f0 = open;
	h.place.u.at.f2 = ERX_FILE_LINK_FOLLOW;
	h.set.present = present;
	/* An absent field is zero, as a sender leaves it. */
	h.set.mode = (present & ERX_FILE_SETATTR_SET_MODE) != 0 ? mode : 0;
	h.set.size = (present & ERX_FILE_SETATTR_SET_SIZE) != 0 ? size : 0;
	if ((present & ERX_FILE_SETATTR_SET_ATIME) != 0)
		h.set.atime = (__typeof__(h.set.atime)){ sec, nsec };
	if ((present & ERX_FILE_SETATTR_SET_MTIME) != 0)
		h.set.mtime = (__typeof__(h.set.mtime)){ sec, nsec };
	ans = gate_head(wd, image, &h, sizeof(h), number);
	return (-(int64_t)gate_status(&ans));
}

/* An fsync of open through the gate: minus the status. */
static int64_t
gate_fsync(world_t *wd, int image, uint64_t open, uint32_t number)
{
	erx_file_fsync_head_t h;
	erx_file_answer_t ans;

	memset(&h, 0, sizeof(h));
	h.op = ERX_FILE_OP_FSYNC;
	h.version = ERX_FILE_RECORD_VERSION;
	h.open = open;
	ans = gate_head(wd, image, &h, sizeof(h), number);
	return (-(int64_t)gate_status(&ans));
}

/*
 * A program's opens on /tmp through the gate, and the calls on them
 * (docs/design-file-requests.md, "The handler's places"): an open by an
 * absolute path is a core open, its rights the entry's in the core's copy of
 * the image's table; read, write, lseek, fstat, fsync, setattr and close are
 * answered in the step, the bytes in the record's slot, at the description's offset or the
 * record's; a number closed, stale or another image's answers EBADF; and
 * what leaves /tmp's tree, a directory, a relative path and a create in the
 * empty root go elsewhere.
 */
static void
test_gateopen(void)
{
	static _Alignas(8) char mem[2][1 << 12];
	const uint8_t rw = ERX_FILE_ACCESS_RDWR, ro = ERX_FILE_ACCESS_READ, wo = ERX_FILE_ACCESS_WRITE;
	const uint32_t creat = ERX_FILE_OPEN_CREATE;
	char text[128];
	erx_file_tmp_answer_t a;
	erx_file_ns_t *ns;
	erx_file_answer_t ans;
	uint32_t n = 0;
	int64_t f, g, h;
	world_t wd;

	tmp_world(&wd);
	(void)snprintf(text, sizeof(text), "2 1 2 0 3 tmp 0  4 2 0 3 dev 0  ");
	CHECK((ns = table_of(text, mem[0])) != NULL && erx_file_ns_replace(wd.core, wd.label[0], ns).ok, "rw table");
	(void)snprintf(text, sizeof(text), "2 1 1 0 3 tmp 0  4 2 0 3 dev 0  ");
	CHECK((ns = table_of(text, mem[1])) != NULL && erx_file_ns_replace(wd.core, wd.label[1], ns).ok, "ro table");
	STEPPED(&wd, erx_file_tmp_mkdir(wd.core, wd.label[0], names("d"), 0755, ERX_FILE_RW, NOW, &a));
	STEPPED(&wd, erx_file_tmp_symlink(wd.core, wd.label[0], names("n"), (erx_tmp_bytes_t){ (const uint8_t *)"f2", 2 },
	    ERX_FILE_RW, NOW, &a));
	STEPPED(&wd, erx_file_tmp_symlink(wd.core, wd.label[0], names("l"),
	    (erx_tmp_bytes_t){ (const uint8_t *)"/dev/x", 6 }, ERX_FILE_RW, NOW, &a));

	CHECK(gate_open(&wd, 0, "/tmp/f", rw, 0, true, ++n) == -ENOENT, "a missing name opened without create");
	CHECK((f = gate_open(&wd, 0, "/tmp/f", rw, creat, true, ++n)) > 0, "the create answered %lld", (long long)-f);
	CHECK(gate_open(&wd, 0, "/tmp/f", rw, creat | ERX_FILE_OPEN_EXCL, true, ++n) == -EEXIST, "O_EXCL made it twice");
	/* Offsets: the description's, moved by what it moves; a placed record's own. */
	CHECK(gate_io(&wd, 0, (uint64_t)f, ERX_FILE_IO_OFFSET_HERE, "hello", 0, ++n) == 5, "the write");
	CHECK(gate_io(&wd, 0, (uint64_t)f, ERX_FILE_IO_OFFSET_HERE, "!", 0, ++n) == 1, "the second write");
	CHECK(gate_seek(&wd, 0, (uint64_t)f, 1, ERX_FILE_WHENCE_BOF, ++n) == 1, "lseek from the start");
	memset(wd.area[0]->slots, 0, 16);
	CHECK(gate_io(&wd, 0, (uint64_t)f, ERX_FILE_IO_OFFSET_HERE, NULL, 16, ++n) == 5 &&
	    memcmp(wd.area[0]->slots, "ello!", 5) == 0, "the read at the description's offset");
	CHECK(gate_io(&wd, 0, (uint64_t)f, 0, NULL, 2, ++n) == 2 && memcmp(wd.area[0]->slots, "he", 2) == 0,
	    "the read at its own offset");
	CHECK(gate_io(&wd, 0, (uint64_t)f, ERX_FILE_IO_OFFSET_HERE, NULL, 16, ++n) == 0, "a placed read moved the offset");
	CHECK(gate_seek(&wd, 0, (uint64_t)f, -1, ERX_FILE_WHENCE_EOF, ++n) == 5, "lseek from the end");
	CHECK(gate_seek(&wd, 0, (uint64_t)f, -10, ERX_FILE_WHENCE_CUR, ++n) == -EINVAL, "lseek below 0");
	CHECK(gate_seek(&wd, 0, (uint64_t)f, INT64_MAX, ERX_FILE_WHENCE_CUR, ++n) == -EOVERFLOW, "lseek past OFF_MAX");
	CHECK(gate_send(&wd, 0, ERX_FILE_OP_GETATTR, (uint64_t)f, ++n).size == sizeof(erx_file_getattr_reply_t) &&
	    fstat_of(&wd, 0, (uint64_t)f).attr.size == 6, "the fstat");
	/* fsync, ftruncate, fchmod and futimens of a core open are answered in the step. */
	CHECK(gate_fsync(&wd, 0, (uint64_t)f, ++n) == 0, "the fsync");
	CHECK(gate_setattr(&wd, 0, (uint64_t)f, ERX_FILE_SETATTR_SET_SIZE, 0, 3, 0, 5, ++n) == 0 &&
	    fstat_of(&wd, 0, (uint64_t)f).attr.size == 3, "the ftruncate");
	CHECK(gate_setattr(&wd, 0, (uint64_t)f, ERX_FILE_SETATTR_SET_MODE, 0600, 0, 0, 5, ++n) == 0 &&
	    (fstat_of(&wd, 0, (uint64_t)f).attr.mode & 07777) == 0600, "the fchmod");
	CHECK(gate_setattr(&wd, 0, (uint64_t)f, ERX_FILE_SETATTR_SET_ATIME | ERX_FILE_SETATTR_SET_MTIME, 0, 0, 7, 5,
	    ++n) == 0 &&
	    fstat_of(&wd, 0, (uint64_t)f).attr.mtime == 7000000005 && fstat_of(&wd, 0, (uint64_t)f).attr.atime == 7000000005,
	    "the futimens");
	CHECK(gate_setattr(&wd, 0, (uint64_t)f, ERX_FILE_SETATTR_SET_MTIME, 0, 0, UINT64_MAX / 2, 5, ++n) == -EINVAL,
	    "a time past the tree's nanoseconds");
	/*
	 * The seconds guard: liberx sends no time before the epoch, and seconds
	 * past INT64_MAX, which a cast would make one, are refused as the
	 * nanoseconds' overflow is.
	 */
	CHECK(gate_setattr(&wd, 0, (uint64_t)f, ERX_FILE_SETATTR_SET_MTIME, 0, 0, UINT64_MAX, 5, ++n) == -EINVAL,
	    "seconds past INT64_MAX");
	CHECK(gate_setattr(&wd, 0, (uint64_t)f, ERX_FILE_SETATTR_SET_MTIME, 0, 0, INT64_MAX / 1000000000, 999999999,
	    ++n) == -EINVAL, "a time past the nanoseconds by its nanoseconds alone");
	CHECK(gate_setattr(&wd, 0, (uint64_t)f, ERX_FILE_SETATTR_SET_MTIME, 0, 0, 7, 1000000000, n + 1) == -EINVAL,
	    "nanoseconds past 999999999, refused with its number untaken");
	/* now, with seconds 0 as liberx sends it, sets the step's time. */
	CHECK(gate_setattr(&wd, 0, (uint64_t)f, ERX_FILE_SETATTR_SET_ATIME, 0, 0, 0, ERX_FILE_SET_NSEC_NOW, ++n) ==
	    0 && fstat_of(&wd, 0, (uint64_t)f).attr.atime == NOW && fstat_of(&wd, 0, (uint64_t)f).attr.mtime == 7000000005,
	    "a futimens of now");
	CHECK(gate_setattr(&wd, 0, (uint64_t)f, ERX_FILE_SETATTR_SET_SIZE, 0, (uint64_t)INT64_MAX + 1, 0, 5, n + 1) ==
	    -EINVAL,
	    "a size past OFF_MAX, refused with its number untaken");
	/* The owner, the domain's one user, is the only owner a record may set (the tree answers EPERM for another). */
	CHECK(gate_setattr(&wd, 0, (uint64_t)f, ERX_FILE_SETATTR_SET_UID, 0, 0, 0, 5, ++n) == 0 &&
	    gate_setattr(&wd, 0, (uint64_t)f, ERX_FILE_SETATTR_SET_GID, 0, 0, 0, 5, ++n) == 0, "a chown to the owner");
	CHECK(gate_io(&wd, 0, (uint64_t)f, 0, "hello!", 0, ++n) == 6, "the write back");
	/* Another image's number, a forged generation, and a closed number name nothing. */
	CHECK(gate_io(&wd, 1, (uint64_t)f, 0, NULL, 1, 1) == -EBADF, "another image's number read");
	CHECK(gate_io(&wd, 0, (uint64_t)f + (1ull << 32), 0, NULL, 1, ++n) == -EBADF, "a forged generation read");
	ans = gate_head(&wd, 0, &(erx_file_close_head_t){ .op = ERX_FILE_OP_CLOSE, .version = ERX_FILE_RECORD_VERSION,
	    .open = (uint64_t)f }, sizeof(erx_file_close_head_t), ++n);
	CHECK(gate_status(&ans) == 0, "the close");
	CHECK(gate_io(&wd, 0, (uint64_t)f, 0, NULL, 1, ++n) == -EBADF, "a read after the close");
	CHECK((g = gate_open(&wd, 0, "/tmp/f", ro, 0, true, ++n)) > 0, "the read-only open");
	CHECK(gate_io(&wd, 0, (uint64_t)f, 0, NULL, 1, ++n) == -EBADF, "a stale number reached the row's new open");
	CHECK(gate_io(&wd, 0, (uint64_t)g, 0, "x", 0, ++n) == -EBADF, "a read-only open wrote");
	/* Rights are the entry's in the core's copy of the table, never wider. */
	CHECK(gate_open(&wd, 1, "/tmp/f", rw, 0, true, 2) == -EROFS, "a read-write open through a read-only entry");
	CHECK(gate_open(&wd, 1, "/tmp/f", wo, 0, true, 3) == -EROFS, "a write open through a read-only entry");
	CHECK(gate_open(&wd, 1, "/tmp/h", wo, creat, true, 4) == -EROFS, "a create through a read-only entry");
	CHECK(gate_open(&wd, 1, "/tmp/f", ro, ERX_FILE_OPEN_TRUNC, true, 5) == -EROFS, "a truncate through a read-only entry");
	CHECK((h = gate_open(&wd, 1, "/tmp/f", ro, 0, true, 6)) > 0, "a read open through a read-only entry");
	CHECK(gate_setattr(&wd, 1, (uint64_t)h, ERX_FILE_SETATTR_SET_MODE, 0777, 0, 0, 5, 7) == -EROFS,
	    "an fchmod through a read-only entry");
	/* A time the record cannot carry is EINVAL ahead of the entry's EROFS, as getutimens runs before getvnode. */
	CHECK(gate_setattr(&wd, 1, (uint64_t)h, ERX_FILE_SETATTR_SET_MTIME, 0, 0, UINT64_MAX, 5, 8) == -EINVAL,
	    "a bad time through a read-only entry answered EROFS first");
	CHECK(gate_fsync(&wd, 1, (uint64_t)h, 9) == 0, "an fsync through a read-only entry");
	CHECK(gate_setattr(&wd, 1, (uint64_t)g, ERX_FILE_SETATTR_SET_MODE, 0777, 0, 0, 5, 10) == -EBADF,
	    "another image's fchmod");
	CHECK(gate_fsync(&wd, 1, (uint64_t)g, 11) == -EBADF, "another image's fsync");
	CHECK(gate_setattr(&wd, 0, (uint64_t)g, ERX_FILE_SETATTR_SET_SIZE, 0, 0, 0, 5, ++n) == -EINVAL,
	    "an ftruncate through a read-only open");
	/* A create follows a link to a missing name within /tmp, but not with O_EXCL. */
	CHECK(gate_open(&wd, 0, "/tmp/n", wo, creat | ERX_FILE_OPEN_EXCL, true, ++n) == -EEXIST, "O_EXCL followed a link");
	CHECK(gate_open(&wd, 0, "/tmp/n", wo, creat, true, ++n) > 0 && stat_mode(&wd, "/tmp/f2", true, ++n) == S_IFREG,
	    "a create through a link did not make its target");
	/* What leaves /tmp's files goes elsewhere. */
	CHECK(gate_open(&wd, 0, "/dev/null", rw, 0, true, ++n) == -ERX_FILE_STATUS_RESEND, "an owner's entry opened");
	CHECK(gate_open(&wd, 0, "/tmp/l", rw, creat, true, ++n) == -ERX_FILE_STATUS_RESEND, "a link out of /tmp");
	CHECK(gate_open(&wd, 0, "/newname", wo, creat, true, ++n) == -ERX_FILE_STATUS_RESEND,
	    "a create in the empty root answered EROFS");
	CHECK(gate_open(&wd, 0, "f", ro, 0, true, ++n) == -ENOENT,
	    "a relative path from home, which no entry places, not ENOENT");
	CHECK(gate_open(&wd, 0, "/tmp/g/", wo, creat, true, ++n) == -ERX_FILE_STATUS_RESEND, "a create of a directory");
	/* A handler's number, of generation 0, goes on to the handler. */
	ans = gate_send(&wd, 1, ERX_FILE_OP_GETATTR, 5, 12);
	CHECK(gate_status(&ans) == ERX_FILE_STATUS_WAIT && erx_file_next(wd.core, &taken),
	    "a handler's fstat not handed on");
	tree_whole(&wd);
	world_free(&wd);
	printf("ok gateopen\n");
}

/* A program's chdir of path through the gate on slot 0, record number: the gate's answer, its text in the slot. */
static erx_file_answer_t
gate_chdir(world_t *wd, const char *path, uint32_t number)
{
	erx_file_chdir_head_t h;

	memset(&h, 0, sizeof(h));
	h.op = ERX_FILE_OP_CHDIR;
	h.version = ERX_FILE_RECORD_VERSION;
	h.place.number = ERX_FILE_PLACE_CWD;
	h.place.u.cwd.f0 = (uint32_t)strlen(path);
	h.place.u.cwd.f1 = ERX_FILE_LINK_FOLLOW;
	memcpy(wd->area[0]->slots, path, strlen(path));
	return (gate_head(wd, 0, &h, sizeof(h), number));
}

/* A chdir's status through the gate, 0 only when it answered want as its text. */
static int32_t
chdir_status(world_t *wd, const char *path, const char *want, uint32_t number)
{
	const erx_file_answer_t ans = gate_chdir(wd, path, number);
	erx_file_chdir_reply_t r;

	if (gate_status(&ans) != 0)
		return (gate_status(&ans));
	memcpy(&r, ans.head, sizeof(r));
	CHECK(want != NULL && r.path == strlen(want) && memcmp(wd->area[0]->slots, want, r.path) == 0,
	    "the chdir of %s answered %.*s", path, (int)r.path, (const char *)wd->area[0]->slots);
	return (0);
}

/* A record of image's whose place is path from open at, the link followed: what the gate answered. */
#define	PLACE_AT(h, at, path)	do {						\
	(h).place.number = ERX_FILE_PLACE_AT;					\
	(h).place.u.at.f0 = (at);						\
	(h).place.u.at.f1 = (uint32_t)strlen(path);				\
	(h).place.u.at.f2 = ERX_FILE_LINK_FOLLOW;				\
} while (0)

/* An open of path from the directory open at, read-only: the open, or minus the status. */
static int64_t
open_at(world_t *wd, int image, uint64_t at, const char *path, uint32_t number)
{
	erx_file_open_head_t h;
	erx_file_open_reply_t r;
	erx_file_answer_t ans;

	memset(&h, 0, sizeof(h));
	h.op = ERX_FILE_OP_OPEN;
	h.version = ERX_FILE_RECORD_VERSION;
	PLACE_AT(h, at, path);
	h.access = ERX_FILE_ACCESS_READ;
	memcpy(wd->area[image]->slots, path, strlen(path));
	ans = gate_head(wd, image, &h, sizeof(h), number);
	if (gate_status(&ans) != 0)
		return (-(int64_t)gate_status(&ans));
	memcpy(&r, ans.head, sizeof(r));
	return ((int64_t)r.open);
}

/* A stat of path from the directory open at, or for at 0 from "/" or the working directory: its inode, or minus the status. */
static int64_t
stat_at(world_t *wd, int image, uint64_t at, const char *path, uint32_t number)
{
	erx_file_getattr_head_t h;
	erx_file_getattr_reply_t r;
	erx_file_answer_t ans;

	memset(&h, 0, sizeof(h));
	h.op = ERX_FILE_OP_GETATTR;
	h.version = ERX_FILE_RECORD_VERSION;
	if (at != 0) {
		PLACE_AT(h, at, path);
	} else {
		h.place.number = ERX_FILE_PLACE_CWD;
		h.place.u.cwd.f0 = (uint32_t)strlen(path);
		h.place.u.cwd.f1 = ERX_FILE_LINK_FOLLOW;
	}
	memcpy(wd->area[image]->slots, path, strlen(path));
	ans = gate_head(wd, image, &h, sizeof(h), number);
	if (gate_status(&ans) != 0)
		return (-(int64_t)gate_status(&ans));
	memcpy(&r, ans.head, sizeof(r));
	return ((int64_t)r.attr.qid.e2);
}

/* fchdir of image 0 to the directory open at, a chdir of "." from it: 0 with its text want, or the status. */
static int32_t
fchdir_to(world_t *wd, uint64_t at, const char *want, uint32_t number)
{
	erx_file_chdir_head_t h;
	erx_file_chdir_reply_t r;
	erx_file_answer_t ans;

	memset(&h, 0, sizeof(h));
	h.op = ERX_FILE_OP_CHDIR;
	h.version = ERX_FILE_RECORD_VERSION;
	PLACE_AT(h, at, ".");
	memcpy(wd->area[0]->slots, ".", 1);
	ans = gate_head(wd, 0, &h, sizeof(h), number);
	if (gate_status(&ans) != 0)
		return (gate_status(&ans));
	memcpy(&r, ans.head, sizeof(r));
	CHECK(r.path == strlen(want) && memcmp(wd->area[0]->slots, want, r.path) == 0, "fchdir answered %.*s",
	    (int)r.path, (const char *)wd->area[0]->slots);
	return (0);
}

/*
 * A readdir of open from offset, ERX_FILE_IO_OFFSET_HERE for the
 * description's own, at most count bytes: the names it listed, joined by
 * ' ' in names, their count, and the last one's inode in *ino; or minus
 * the status.
 */
static int64_t
readdir_from(world_t *wd, int image, uint64_t open, uint64_t offset, uint32_t count, char *names, size_t size,
    uint64_t *ino, uint32_t number)
{
	erx_file_readdir_head_t h;
	erx_file_readdir_reply_t r;
	erx_file_answer_t ans;
	const uint8_t *e = wd->area[image]->slots;
	size_t at = 0, out = 0;
	int64_t listed = 0;

	memset(&h, 0, sizeof(h));
	h.op = ERX_FILE_OP_READDIR;
	h.version = ERX_FILE_RECORD_VERSION;
	h.open = open;
	h.offset = offset;
	h.count = count;
	ans = gate_head(wd, image, &h, sizeof(h), number);
	if (gate_status(&ans) != 0)
		return (-(int64_t)gate_status(&ans));
	memcpy(&r, ans.head, sizeof(r));
	CHECK(r.entries <= count, "a readdir answered %u bytes for %u", r.entries, count);
	names[0] = '\0';
	while (at < r.entries) {
		const size_t len = (size_t)e[at + 22] | (size_t)e[at + 23] << 8;

		CHECK(at + ERX_P9_DIRENT_FIXED + len <= r.entries && out + len + 2 <= size, "an entry past the listing");
		out += (size_t)snprintf(names + out, size - out, "%s%.*s", out > 0 ? " " : "", (int)len,
		    (const char *)e + at + ERX_P9_DIRENT_FIXED);
		*ino = 0;
		for (size_t i = 0; i < 8; i++)
			*ino |= (uint64_t)e[at + 5 + i] << (8 * i);
		at += ERX_P9_DIRENT_FIXED + len;
		listed++;
	}
	return (listed);
}

/* A readdir of open from the description's own offset, as readdir_from lists. */
static int64_t
readdir_of(world_t *wd, int image, uint64_t open, uint32_t count, char *names, size_t size, uint32_t number)
{
	uint64_t ino;

	return (readdir_from(wd, image, open, ERX_FILE_IO_OFFSET_HERE, count, names, size, &ino, number));
}

static bool	cwd_is(world_t *, const char *);

/*
 * Directory descriptions on /tmp (docs/design-file-requests.md,
 * "Descriptions"): a directory a program opens through the gate holds the
 * place its path reached; a path from it, openat's, fstatat's and fchdir's,
 * resolves from that place over the table of the image that names it, never
 * the opener's, and ".." never leaves that image's entries; a readdir lists
 * it through the gate from the description's own offset; a directory with a
 * mount point below it, a file's open, another image's open number and a
 * place left above /tmp are not the core's to answer from.
 */
static void
test_dirs(void)
{
	static _Alignas(8) char mem[3][1 << 12];
	char text[160], listed[256];
	erx_file_tmp_answer_t a;
	erx_file_ns_t *ns;
	uint32_t n = 0, m = 0;	/* image 0's record numbers, and image 1's */
	int64_t d, d1, sub, f, ino, got;
	uint64_t mount_ino;
	world_t wd;

	program_tmp_world(&wd);
	/* Image 0 holds the tree at /tmp; image 1 holds the tree's d/sub there, a narrower table. */
	(void)snprintf(text, sizeof(text), "2 1 2 0 3 tmp 0  4 2 0 3 dev 0  ");
	CHECK((ns = table_of(text, mem[0])) != NULL && erx_file_ns_replace(wd.core, wd.label[0], ns).ok, "image 0's table");
	(void)snprintf(text, sizeof(text), "1 1 2 0 3 tmp 5 d/sub ");
	CHECK((ns = table_of(text, mem[1])) != NULL && erx_file_ns_replace(wd.core, wd.label[1], ns).ok, "image 1's table");
	STEPPED(&wd, erx_file_tmp_mkdir(wd.core, wd.label[0], names("d"), 0755, ERX_FILE_RW, NOW, &a));
	STEPPED(&wd, erx_file_tmp_mkdir(wd.core, wd.label[0], names("d/sub"), 0755, ERX_FILE_RW, NOW, &a));
	STEPPED(&wd, erx_file_tmp_mkdir(wd.core, wd.label[0], names("d/sub/d"), 0755, ERX_FILE_RW, NOW, &a));
	made(&wd, "d/a");
	made(&wd, "d/b");
	made(&wd, "d/sub/d/only");

	CHECK((d = gate_open(&wd, 0, "/tmp/d", ERX_FILE_ACCESS_READ, ERX_FILE_OPEN_DIRECTORY, true, ++n)) > 0,
	    "a directory's open answered %lld", (long long)-d);
	CHECK(gate_open(&wd, 0, "/tmp/d", ERX_FILE_ACCESS_READ, ERX_FILE_OPEN_CREATE, true, ++n) == -EISDIR,
	    "an O_CREAT open of a directory");
	CHECK((ino = stat_at(&wd, 0, (uint64_t)d, "a", ++n)) > 0 && ino == stat_at(&wd, 0, 0, "/tmp/d/a", ++n),
	    "a stat from the directory missed its name");
	CHECK(stat_at(&wd, 0, (uint64_t)d, "sub/../b", ++n) > 0, "a stat through .. below the directory");
	CHECK(stat_at(&wd, 0, (uint64_t)d, "../d/a", ++n) == ino, "a stat through .. to the directory's parent");
	CHECK(stat_at(&wd, 0, (uint64_t)d, "nope", ++n) == -ENOENT, "a missing name from the directory");
	CHECK(stat_at(&wd, 0, (uint64_t)d, "/tmp/d/a", ++n) == ino, "an absolute path from the directory");
	/* ".." past /tmp reaches the empty root, which only the handler serves. */
	CHECK(stat_at(&wd, 0, (uint64_t)d, "../../..", ++n) == -ERX_FILE_STATUS_RESEND, ".. left the table's entries");
	CHECK((sub = open_at(&wd, 0, (uint64_t)d, "sub", ++n)) > 0, "an openat of a directory answered %lld",
	    (long long)-sub);
	CHECK(stat_at(&wd, 0, (uint64_t)sub, "d/only", ++n) > 0, "a path from a directory openat made");

	/* A readdir lists from the description's offset, which each call advances, and lseek rewinds. */
	CHECK(readdir_of(&wd, 0, (uint64_t)d, 1 << 12, listed, sizeof(listed), ++n) == 3 &&
	    strcmp(listed, "sub a b") == 0, "the listing was %s", listed);
	CHECK(readdir_of(&wd, 0, (uint64_t)d, 1 << 12, listed, sizeof(listed), ++n) == 0, "a listing past the end");
	CHECK(gate_seek(&wd, 0, (uint64_t)d, 0, ERX_FILE_WHENCE_BOF, ++n) == 0, "the rewind");
	CHECK(readdir_of(&wd, 0, (uint64_t)d, ERX_P9_DIRENT_FIXED + 3, listed, sizeof(listed), ++n) == 1 &&
	    strcmp(listed, "sub") == 0, "a listing of one entry was %s", listed);
	CHECK(readdir_of(&wd, 0, (uint64_t)d, ERX_P9_DIRENT_FIXED + 3, listed, sizeof(listed), ++n) == 1 &&
	    strcmp(listed, "a") == 0, "the next listing of one entry was %s", listed);
	CHECK(readdir_of(&wd, 0, (uint64_t)d, ERX_P9_DIRENT_FIXED, listed, sizeof(listed), ++n) == -EINVAL,
	    "a count that holds no entry");

	/* fchdir is a chdir of "." from the directory, its text absolute. */
	CHECK(fchdir_to(&wd, (uint64_t)sub, "/tmp/d/sub", ++n) == 0 && cwd_is(&wd, "tmp/d/sub"), "fchdir");
	CHECK(stat_at(&wd, 0, 0, "d/only", ++n) > 0, "a relative path after fchdir");

	/*
	 * The directory's place is a path: once d is renamed, a path from the
	 * open resolves the old path, as a working directory does.
	 */
	STEPPED(&wd, erx_file_tmp_rename(wd.core, wd.label[0], names("d"), names("e"), ERX_FILE_RW, NOW, &a));
	CHECK(stat_at(&wd, 0, (uint64_t)d, "a", ++n) == -ENOENT, "a path from a renamed directory followed it");
	STEPPED(&wd, erx_file_tmp_rename(wd.core, wd.label[0], names("e"), names("d"), ERX_FILE_RW, NOW, &a));

	/*
	 * A share of d resolves over image 1's own table, the tree's d/sub at
	 * /tmp, never image 0's: its "a" is not there, its "only" is; and ".."
	 * stops at image 1's entries.
	 */
	d1 = (int64_t)shared(&wd, 0, (uint64_t)d, 1);
	CHECK((got = stat_at(&wd, 1, (uint64_t)d1, "a", ++m)) == -ENOENT, "a share resolved over the opener's table: %lld",
	    (long long)got);
	CHECK(stat_at(&wd, 1, (uint64_t)d1, "only", ++m) > 0, "a share missed the receiver's table");
	CHECK(stat_at(&wd, 1, (uint64_t)d1, "../../sub", ++m) == -ENOENT,
	    ".. out of the receiver's entries to a name none places not ENOENT");
	CHECK(d != d1 && stat_at(&wd, 1, (uint64_t)d, "only", ++m) == -EBADF, "image 1 used image 0's open");

	/*
	 * A link met from the share resolves over image 1's table too: an
	 * absolute one names image 1's /tmp, and one that climbs stops at its
	 * entries.
	 */
	STEPPED(&wd, erx_file_tmp_symlink(wd.core, wd.label[0], names("d/sub/d/abs"),
	    (erx_tmp_bytes_t){ (const uint8_t *)"/tmp/d/only", 11 }, ERX_FILE_RW, NOW, &a));
	STEPPED(&wd, erx_file_tmp_symlink(wd.core, wd.label[0], names("d/sub/d/up"),
	    (erx_tmp_bytes_t){ (const uint8_t *)"../../..", 8 }, ERX_FILE_RW, NOW, &a));
	CHECK((got = stat_at(&wd, 1, (uint64_t)d1, "only", ++m)) > 0 && stat_at(&wd, 1, (uint64_t)d1, "abs", ++m) == got,
	    "an absolute link from a share left the receiver's table");
	CHECK(stat_at(&wd, 1, (uint64_t)d1, "up", ++m) == -ERX_FILE_STATUS_RESEND, "a link left the receiver's entries");

	/* A closed directory's number names nothing, though a new open takes its row. */
	CHECK(close_of(&wd, 1, (uint64_t)d1) == 0, "the share's close");
	CHECK((got = gate_open(&wd, 1, "/tmp/d", ERX_FILE_ACCESS_READ, ERX_FILE_OPEN_DIRECTORY, true, ++m)) > 0 &&
	    got != d1 && stat_at(&wd, 1, (uint64_t)d1, "only", ++m) == -EBADF, "a stale number named a directory");

	/* A place longer than a cell holds is held whole, and the place control reads it whole. */
	{
		char name[101], path[400], place[ERX_PATH_MAX];
		size_t len;
		int error;
		int64_t deep;

		memset(name, 'x', 100);
		name[100] = '\0';
		(void)snprintf(path, sizeof(path), "d/%s", name);
		STEPPED(&wd, erx_file_tmp_mkdir(wd.core, wd.label[0], names(path), 0755, ERX_FILE_RW, NOW, &a));
		(void)snprintf(path, sizeof(path), "d/%s/%s", name, name);
		STEPPED(&wd, erx_file_tmp_mkdir(wd.core, wd.label[0], names(path), 0755, ERX_FILE_RW, NOW, &a));
		(void)snprintf(path, sizeof(path), "d/%s/%s/%s", name, name, name);
		STEPPED(&wd, erx_file_tmp_mkdir(wd.core, wd.label[0], names(path), 0755, ERX_FILE_RW, NOW, &a));
		(void)snprintf(path, sizeof(path), "d/%s/%s/%s/last", name, name, name);
		made(&wd, path);
		(void)snprintf(path, sizeof(path), "/tmp/d/%s/%s/%s", name, name, name);
		CHECK((deep = gate_open(&wd, 0, path, ERX_FILE_ACCESS_READ, ERX_FILE_OPEN_DIRECTORY, true, ++n)) > 0,
		    "a deep directory's open");
		CHECK(stat_at(&wd, 0, (uint64_t)deep, "last", ++n) > 0, "a path from a place of three cells");
		(void)erx_file_place_get(wd.core, wd.label[0], (uint64_t)deep, place, &len, &error);
		CHECK(error == 0 && len == strlen(path) - 1 && memcmp(place, path + 1, len) == 0, "the place control read %.*s",
		    (int)len, place);
		CHECK(close_of(&wd, 0, (uint64_t)deep) == 0, "the deep directory's close");
	}

	/* Neither a file's open nor a number the image does not hold is a place. */
	CHECK((f = gate_open(&wd, 0, "/tmp/d/a", ERX_FILE_ACCESS_READ, 0, true, ++n)) > 0, "a file's open");
	CHECK(stat_at(&wd, 0, (uint64_t)f, "x", ++n) == -ENOTDIR, "a path from a file's open");
	CHECK(stat_at(&wd, 0, (uint64_t)f + 1, "x", ++n) == -EBADF, "a path from an open never made");

	/*
	 * A directory with a mount point below it is the core's too: its listing
	 * shows the tree's names, less the one the mount point hides, then the
	 * mount point, a directory whose inode is its tree's root, once.
	 */
	(void)snprintf(text, sizeof(text), "3 1 2 0 3 tmp 0  1 1 0 7 tmp/d/m 1 d 4 2 0 3 dev 0  ");
	made(&wd, "d/m");
	CHECK((ns = table_of(text, mem[2])) != NULL && erx_file_ns_replace(wd.core, wd.label[0], ns).ok, "a mount below");
	CHECK((f = gate_open(&wd, 0, "/tmp/d", ERX_FILE_ACCESS_READ, 0, true, ++n)) > 0,
	    "a directory with a mount point below it opened");
	CHECK(readdir_of(&wd, 0, (uint64_t)f, 4096, listed, sizeof(listed), ++n) > 0, "the merged listing");
	CHECK(strstr(listed, " m ") == NULL && strcmp(listed + strlen(listed) - 2, " m") == 0,
	    "the mount point listed last and once: %s", listed);
	CHECK(readdir_of(&wd, 0, (uint64_t)f, 4096, listed, sizeof(listed), ++n) == 0, "a listing past its mount points");
	CHECK(readdir_from(&wd, 0, (uint64_t)f, MOUNT_BASE, 4096, listed, sizeof(listed), &mount_ino, ++n) == 1 &&
	    strcmp(listed, "m") == 0, "the mount entry alone: %s", listed);
	CHECK(gate_open(&wd, 0, "/tmp/d/sub", ERX_FILE_ACCESS_READ, 0, true, ++n) > 0, "a directory beside a mount point");
	world_free(&wd);
	printf("ok dirs\n");
}

/* Whether the image's working directory, as the place control reads it, is want. */
static bool
cwd_is(world_t *wd, const char *want)
{
	char out[ERX_PATH_MAX];
	size_t len = 0;
	int error = -1;

	return (erx_file_place_get(wd->core, wd->label[0], 0, out, &len, &error).ok && error == 0 && len == strlen(want) &&
	    memcmp(out, want, len) == 0);
}

/*
 * The core keeps the working directory (docs/design-file-requests.md, "The
 * working directory has one keeper, the core"): a chdir that lands on a
 * directory of /tmp's tree is answered in the step with its absolute text,
 * links and ".." resolved, and every later relative stat and open resolves
 * from there; a file is ENOTDIR, a directory without its search bit EACCES
 * and a missing name ENOENT, and a chdir that leaves the core's entries goes
 * elsewhere, each with the working directory where it was.  The handler's
 * cwd control takes only a place, and the place control reads it back; a
 * directory removed under it leaves a relative path ENOENT, the core's
 * answer.
 */
static void
test_cwd(void)
{
	static _Alignas(8) char mem[1 << 12];
	char text[128];
	erx_file_tmp_answer_t a;
	erx_file_ns_t *ns;
	uint32_t n = 0;
	world_t wd;

	tmp_world(&wd);
	(void)snprintf(text, sizeof(text), "2 1 2 0 3 tmp 0  4 2 0 3 dev 0  ");
	CHECK((ns = table_of(text, mem)) != NULL && erx_file_ns_replace(wd.core, wd.label[0], ns).ok, "the table");
	STEPPED(&wd, erx_file_tmp_mkdir(wd.core, wd.label[0], names("d"), 0755, ERX_FILE_RW, NOW, &a));
	STEPPED(&wd, erx_file_tmp_mkdir(wd.core, wd.label[0], names("d/e"), 0755, ERX_FILE_RW, NOW, &a));
	STEPPED(&wd, erx_file_tmp_mkdir(wd.core, wd.label[0], names("shut"), 0600, ERX_FILE_RW, NOW, &a));
	STEPPED(&wd, erx_file_tmp_symlink(wd.core, wd.label[0], names("k"), (erx_tmp_bytes_t){ (const uint8_t *)"d/e", 3 },
	    ERX_FILE_RW, NOW, &a));
	(void)opened(&wd, 0, "d/f", ERX_TMP_READ_WRITE, ERX_FILE_O_CREAT, ERX_FILE_RW);

	CHECK(cwd_is(&wd, "home") && stat_mode(&wd, "f", true, ++n) == ENOENT,
	    "a path from the start's home, which no entry places, not ENOENT");
	CHECK(chdir_status(&wd, "/tmp/d", "/tmp/d", ++n) == 0 && cwd_is(&wd, "tmp/d"), "a chdir on /tmp not kept");
	CHECK(stat_mode(&wd, "f", true, ++n) == S_IFREG, "a relative stat not from the working directory");
	CHECK(gate_open(&wd, 0, "g", ERX_FILE_ACCESS_WRITE, ERX_FILE_OPEN_CREATE, true, ++n) > 0 &&
	    stat_mode(&wd, "/tmp/d/g", true, ++n) == S_IFREG, "a relative create not made in the working directory");
	CHECK(chdir_status(&wd, "e/..", "/tmp/d", ++n) == 0, "a relative chdir with .. not resolved");
	CHECK(chdir_status(&wd, "../k", "/tmp/d/e", ++n) == 0 && cwd_is(&wd, "tmp/d/e"), "a link not followed to its place");
	CHECK(chdir_status(&wd, "../f", NULL, ++n) == ENOTDIR, "a chdir to a file not ENOTDIR");
	CHECK(chdir_status(&wd, "/tmp/shut", NULL, ++n) == EACCES, "a chdir without the search bit not EACCES");
	CHECK(chdir_status(&wd, "nope", NULL, ++n) == ENOENT, "a chdir to a missing name not ENOENT");
	CHECK(chdir_status(&wd, "/dev", NULL, ++n) == ERX_FILE_STATUS_RESEND, "a chdir off the core's entries answered");
	CHECK(cwd_is(&wd, "tmp/d/e") && stat_mode(&wd, "../f", true, ++n) == S_IFREG,
	    "a refused chdir moved the working directory");
	/* The handler's cwd control, for a chdir it resolved. */
	CHECK(erx_file_cwd_set(wd.core, wd.label[0], names("tmp/d")).ok && cwd_is(&wd, "tmp/d") &&
	    stat_mode(&wd, "f", true, ++n) == S_IFREG, "the cwd control's place not kept");
	CHECK(!erx_file_cwd_set(wd.core, wd.label[0], names("tmp/../d")).ok &&
	    !erx_file_cwd_set(wd.core, wd.label[0], names("tmp//d")).ok &&
	    !erx_file_cwd_set(wd.core, wd.label[0], names("/tmp")).ok && cwd_is(&wd, "tmp/d"),
	    "the cwd control took names that are no place");
	CHECK(erx_file_cwd_set(wd.core, wd.label[0], names("")).ok && cwd_is(&wd, ""), "the root not a place");
	/* A directory removed under the working directory. */
	CHECK(chdir_status(&wd, "/tmp/d/e", "/tmp/d/e", ++n) == 0, "a chdir to the directory to remove");
	STEPPED(&wd, erx_file_tmp_unlink(wd.core, wd.label[0], names("d/e"), ERX_TMP_UNLINK_DIRECTORY, ERX_FILE_RW, NOW, &a));
	CHECK(stat_mode(&wd, "x", true, ++n) == ENOENT && stat_mode(&wd, "..", true, ++n) == S_IFDIR,
	    "a path from a removed directory not the core's ENOENT");
	tree_whole(&wd);
	world_free(&wd);
	printf("ok cwd\n");
}

/*
 * A program's call by name through the gate on image's slot 0, record
 * number: head, len bytes, and its texts a and b, b NULL for a call of one,
 * one after the other in the slot.  The gate's status.
 */
static int32_t
by_name(world_t *wd, int image, const void *head, size_t len, const char *a, const char *b, uint32_t number)
{
	erx_file_answer_t ans;

	memcpy(wd->area[image]->slots, a, strlen(a));
	if (b != NULL)
		memcpy(wd->area[image]->slots + strlen(a), b, strlen(b));
	ans = gate_head(wd, image, head, len, number);
	return (gate_status(&ans));
}

/* Starts head, every byte zero, for op, with its place a path from the working directory of len bytes. */
#define	NAMED(head, which, len, follow)	do {				\
	memset(&(head), 0, sizeof(head));					\
	(head).op = (which);							\
	(head).version = ERX_FILE_RECORD_VERSION;				\
	(head).place.number = ERX_FILE_PLACE_CWD;				\
	(head).place.u.cwd.f0 = (uint32_t)(len);				\
	(head).place.u.cwd.f1 = (follow) ? ERX_FILE_LINK_FOLLOW : ERX_FILE_LINK_NOFOLLOW;	\
} while (0)

static int32_t
name_mkdir(world_t *wd, int image, const char *path, uint32_t number)
{
	erx_file_mkdir_head_t h;

	NAMED(h, ERX_FILE_OP_MKDIR, strlen(path), false);
	h.mode = 0755;
	return (by_name(wd, image, &h, sizeof(h), path, NULL, number));
}

static int32_t
name_unlink(world_t *wd, int image, const char *path, bool directory, uint32_t number)
{
	erx_file_unlink_head_t h;

	NAMED(h, ERX_FILE_OP_UNLINK, strlen(path), false);
	h.directory = directory;
	return (by_name(wd, image, &h, sizeof(h), path, NULL, number));
}

static int32_t
name_symlink(world_t *wd, const char *path, const char *target, uint32_t number)
{
	erx_file_symlink_head_t h;

	NAMED(h, ERX_FILE_OP_SYMLINK, strlen(path), false);
	h.target = (uint32_t)strlen(target);
	return (by_name(wd, 0, &h, sizeof(h), path, target, number));
}

/* rename (ERX_FILE_OP_RENAME) or link (ERX_FILE_OP_LINK, from's link followed when follow) of from to to. */
static int32_t
name_two(world_t *wd, int image, uint16_t op, const char *from, const char *to, bool follow, uint32_t number)
{
	erx_file_rename_head_t r;
	erx_file_link_head_t l;

	if (op == ERX_FILE_OP_RENAME) {
		NAMED(r, op, strlen(from), false);
		r.to.number = ERX_FILE_PLACE_CWD;
		r.to.u.cwd.f0 = (uint32_t)strlen(to);
		r.to.u.cwd.f1 = ERX_FILE_LINK_NOFOLLOW;
		return (by_name(wd, image, &r, sizeof(r), from, to, number));
	}
	NAMED(l, op, strlen(from), follow);
	l.to.number = ERX_FILE_PLACE_CWD;
	l.to.u.cwd.f0 = (uint32_t)strlen(to);
	l.to.u.cwd.f1 = ERX_FILE_LINK_NOFOLLOW;
	return (by_name(wd, image, &l, sizeof(l), from, to, number));
}

static int32_t
name_access(world_t *wd, int image, const char *path, uint32_t mode, uint32_t number)
{
	erx_file_access_head_t h;

	NAMED(h, ERX_FILE_OP_ACCESS, strlen(path), true);
	h.mode = mode;
	return (by_name(wd, image, &h, sizeof(h), path, NULL, number));
}

static int32_t
name_chmod(world_t *wd, int image, const char *path, uint32_t mode, uint32_t number)
{
	erx_file_setattr_head_t h;

	NAMED(h, ERX_FILE_OP_SETATTR, strlen(path), true);
	h.set.present = ERX_FILE_SETATTR_SET_MODE;
	h.set.mode = mode;
	return (by_name(wd, image, &h, sizeof(h), path, NULL, number));
}

/* A readlink's status; 0 only when its text, in the slot, is want. */
static int32_t
name_readlink(world_t *wd, const char *path, const char *want, uint32_t number)
{
	erx_file_readlink_head_t h;
	erx_file_readlink_reply_t r;
	erx_file_answer_t ans;

	NAMED(h, ERX_FILE_OP_READLINK, strlen(path), false);
	memcpy(wd->area[0]->slots, path, strlen(path));
	ans = gate_head(wd, 0, &h, sizeof(h), number);
	if (gate_status(&ans) != 0)
		return (gate_status(&ans));
	memcpy(&r, ans.head, sizeof(r));
	CHECK(r.target == strlen(want) && memcmp(wd->area[0]->slots, want, r.target) == 0, "the readlink of %s", path);
	return (0);
}

/*
 * A program's calls by name (docs/design-file-requests.md, "The handler's
 * places"), over a table that narrows /tmp's tree three times: /w, rw, /r,
 * read-only, and /e, rx, each rooted at its directory sub.  Each call that
 * lands wholly on the tree is answered in the step with FreeBSD's answer,
 * each path's own look-up first, as kern_renameat and kern_linkat take
 * them: a name a rename or a link removes or makes through an entry that
 * takes no write is EROFS, then a link between entries of other rights is
 * EXDEV, and a link of a directory is EPERM before its new name is looked
 * up; access's X_OK of a file needs rx and the owner's x and r bits (the
 * rights function); link names a symbolic link itself unless asked to follow it, and a
 * new name that is a dangling link is EEXIST, never made through; ".."
 * past /w's root leaves the entry for the empty root, so it reaches the
 * handler, never the tree's parent of sub; and a call that leaves the
 * core's entries goes elsewhere.
 */
static void
test_names(void)
{
	static _Alignas(8) char mem[1 << 12];
	const uint32_t rd = ERX_FILE_ACCESS_MODE_READ, wr = ERX_FILE_ACCESS_MODE_WRITE, ex = ERX_FILE_ACCESS_MODE_EXEC;
	const uint16_t ren = ERX_FILE_OP_RENAME, lnk = ERX_FILE_OP_LINK;
	char text[160];
	erx_file_ns_t *ns;
	uint32_t n = 0;
	world_t wd;

	tmp_world(&wd);
	(void)snprintf(text, sizeof(text), "5 1 2 0 3 tmp 0  1 2 0 1 w 3 sub 1 1 0 1 r 3 sub 1 3 0 1 e 3 sub 4 2 0 3 dev 0  ");
	CHECK((ns = table_of(text, mem)) != NULL && erx_file_ns_replace(wd.core, wd.label[0], ns).ok, "the table");
	CHECK(name_mkdir(&wd, 0, "/tmp/sub", ++n) == 0 && stat_mode(&wd, "/w", true, ++n) == S_IFDIR, "the mkdir");
	CHECK(name_mkdir(&wd, 0, "/w/d/", ++n) == 0 && name_mkdir(&wd, 0, "/w/d", ++n) == EEXIST, "a mkdir of a name made");
	CHECK(name_mkdir(&wd, 0, "/r/e", ++n) == EROFS, "a mkdir through a read-only entry");
	CHECK(gate_open(&wd, 0, "/w/f", ERX_FILE_ACCESS_WRITE, ERX_FILE_OPEN_CREATE, true, ++n) > 0, "the file");
	/* symlink and readlink; link names the link itself. */
	CHECK(name_symlink(&wd, "/w/l", "../x", ++n) == 0 && name_readlink(&wd, "/r/l", "../x", ++n) == 0,
	    "the symlink read back");
	CHECK(name_two(&wd, 0, lnk, "/w/l", "/tmp/h", false, ++n) == 0 && stat_mode(&wd, "/tmp/h", false, ++n) == S_IFLNK,
	    "a link of a symlink followed it");
	/* Followed, as AT_SYMLINK_FOLLOW asks, l's ../x leaves /w past its root, to /x, which no entry places. */
	CHECK(name_two(&wd, 0, lnk, "/w/l", "/tmp/h2", true, ++n) == ENOENT,
	    "AT_SYMLINK_FOLLOW not followed");
	CHECK(name_two(&wd, 0, lnk, "/w/f", "/w/l", false, ++n) == EEXIST && name_symlink(&wd, "/w/l", "y", ++n) == EEXIST &&
	    stat_mode(&wd, "/tmp/x", false, ++n) == ENOENT, "a new name made through a dangling link");
	/* Two entries of one tree: a name removed or made through one that takes no write is EROFS. */
	CHECK(name_two(&wd, 0, ren, "/w/f", "/r/g", false, ++n) == EROFS && name_two(&wd, 0, ren, "/r/f", "/w/g", false,
	    ++n) == EROFS, "a rename through a read-only entry");
	CHECK(name_two(&wd, 0, lnk, "/w/f", "/r/k", false, ++n) == EROFS && name_two(&wd, 0, lnk, "/e/f", "/r/k", false,
	    ++n) == EROFS && name_two(&wd, 0, lnk, "/w/f", "/e/k", false, ++n) == EROFS, "a link into an entry that takes no write");
	/* Then other rights are EXDEV, after the new name's own EEXIST, as kern_linkat_vp answers them. */
	CHECK(name_two(&wd, 0, lnk, "/r/f", "/w/k", false, ++n) == EXDEV && name_two(&wd, 0, lnk, "/e/f", "/w/k", false,
	    ++n) == EXDEV && stat_mode(&wd, "/w/k", false, ++n) == ENOENT, "a link between entries of other rights");
	CHECK(name_two(&wd, 0, lnk, "/r/f", "/w/f", false, ++n) == EEXIST, "a link's EEXIST answered after its EXDEV");
	/* A directory is EPERM before the new name is looked up, whatever that name is. */
	CHECK(name_two(&wd, 0, lnk, "/w/d", "/w/f", false, ++n) == EPERM && name_two(&wd, 0, lnk, "/w/d", "/w/no/k",
	    false, ++n) == EPERM && name_two(&wd, 0, lnk, "/w/d", "/r/k", false, ++n) == EPERM, "a link of a directory");
	/* X_OK of a file: rx, and the owner's x and r bits (docs/design-authority-ux.md, "The rights function"). */
	CHECK(gate_open(&wd, 0, "/w/p", ERX_FILE_ACCESS_WRITE, ERX_FILE_OPEN_CREATE, true, ++n) > 0 &&
	    name_chmod(&wd, 0, "/w/p", 0500, ++n) == 0 && name_access(&wd, 0, "/e/p", ex, ++n) == 0, "X_OK of 0500");
	CHECK(name_access(&wd, 0, "/w/p", ex, ++n) == EACCES && name_access(&wd, 0, "/r/p", ex, ++n) == EACCES,
	    "X_OK through an entry that allows no execution");
	CHECK(name_chmod(&wd, 0, "/w/p", 0011, ++n) == 0 && name_access(&wd, 0, "/e/p", ex, ++n) == EACCES, "X_OK of 0011");
	CHECK(name_chmod(&wd, 0, "/w/p", 0100, ++n) == 0 && name_access(&wd, 0, "/e/p", ex, ++n) == EACCES, "X_OK of 0100");
	CHECK(name_chmod(&wd, 0, "/w/p", 0400, ++n) == 0 && name_access(&wd, 0, "/e/p", ex, ++n) == EACCES, "X_OK of 0400");
	CHECK(name_symlink(&wd, "/w/pl", "p", ++n) == 0 && name_chmod(&wd, 0, "/w/p", 0500, ++n) == 0 &&
	    name_access(&wd, 0, "/e/pl", ex, ++n) == 0 && name_unlink(&wd, 0, "/w/pl", false, ++n) == 0 &&
	    name_unlink(&wd, 0, "/w/p", false, ++n) == 0, "X_OK of a link to 0500");
	CHECK(name_two(&wd, 0, ren, "/tmp/sub/f", "/w/g", false, ++n) == 0 && stat_mode(&wd, "/r/g", true, ++n) == S_IFREG &&
	    stat_mode(&wd, "/w/f", true, ++n) == ENOENT, "a rename between two rw entries of one tree");
	CHECK(name_two(&wd, 0, ren, "/w/d", "/w/g/", false, ++n) == ENOTDIR, "a directory renamed onto a file");
	/* access and chmod by the entry's rights. */
	CHECK(name_access(&wd, 0, "/r/g", rd, ++n) == 0 && name_access(&wd, 0, "/r/g", wr, ++n) == EROFS &&
	    name_access(&wd, 0, "/w/g", rd | wr, ++n) == 0 && name_access(&wd, 0, "/w/g", ex, ++n) == EACCES &&
	    name_access(&wd, 0, "/w/d", ex, ++n) == 0 && name_access(&wd, 0, "/w/nope", 0, ++n) == ENOENT, "access");
	CHECK(name_chmod(&wd, 0, "/r/g", 0600, ++n) == EROFS && name_chmod(&wd, 0, "/w/g", 0600, ++n) == 0 &&
	    name_access(&wd, 0, "/w/d", ex, ++n) == 0, "chmod");
	/* ".." past /w's root leaves the entry: the handler's, never sub's parent on the tree. */
	CHECK(gate_open(&wd, 0, "/tmp/f", ERX_FILE_ACCESS_WRITE, ERX_FILE_OPEN_CREATE, true, ++n) > 0 &&
	    name_unlink(&wd, 0, "/w/../f", false, ++n) == ERX_FILE_STATUS_RESEND &&
	    name_mkdir(&wd, 0, "/w/../m", ++n) == ERX_FILE_STATUS_RESEND && stat_mode(&wd, "/tmp/f", true, ++n) == S_IFREG,
	    "a name past an entry's root reached the tree");
	CHECK(name_mkdir(&wd, 0, "/dev/m", ++n) == ERX_FILE_STATUS_RESEND && name_mkdir(&wd, 0, "/m", ++n) ==
	    ERX_FILE_STATUS_RESEND && name_two(&wd, 0, ren, "/w/g", "/dev/g", false, ++n) == ERX_FILE_STATUS_RESEND,
	    "a call off the core's entries answered");
	/* unlink and rmdir. */
	CHECK(name_unlink(&wd, 0, "/r/g", false, ++n) == EROFS && name_unlink(&wd, 0, "/w/d", false, ++n) == EPERM &&
	    name_unlink(&wd, 0, "/w/g", true, ++n) == ENOTDIR, "an unlink refused");
	CHECK(name_unlink(&wd, 0, "/", false, ++n) == EISDIR && name_unlink(&wd, 0, "/", true, ++n) == EISDIR,
	    "an unlink or rmdir of / not EISDIR, as kern_funlinkat answers it");
	CHECK(name_unlink(&wd, 0, "/w/g", false, ++n) == 0 && name_unlink(&wd, 0, "/w/d", true, ++n) == 0 &&
	    name_unlink(&wd, 0, "/w/l", false, ++n) == 0 && name_unlink(&wd, 0, "/tmp/h", false, ++n) == 0 &&
	    stat_mode(&wd, "/w/d", true, ++n) == ENOENT, "the unlinks");
	tree_whole(&wd);
	world_free(&wd);
	printf("ok names\n");
}

/*
 * The runtime's own Erlang's steps on /tmp by names and on its opens
 * (erx_file_thread_erlang): mkdir, rename and readlink by names, and read,
 * write and readdir of an open, each through the one open table, each
 * refusing a write through an entry that is not rw.
 */
static void
test_erlang(void)
{
	world_t wd;
	erx_file_tmp_answer_t a;
	erx_file_dirent_t rows[4];
	uint8_t bytes[16];
	char text[ERX_PATH_MAX];
	uint64_t file, dir, append;

	tmp_world(&wd);
	STEPPED(&wd, erx_file_tmp_mkdir(wd.core, wd.label[0], names("d"), 0755, ERX_FILE_RO, NOW, &a));
	CHECK(a.error == EROFS, "a mkdir through an ro entry answered %d", a.error);
	STEPPED(&wd, erx_file_tmp_mkdir(wd.core, wd.label[0], names("d"), 0755, ERX_FILE_RW, NOW, &a));
	CHECK(a.error == 0 && stat_of(&wd, 0, "d").attr.kind == ERX_TMP_DIRECTORY, "mkdir answered %d", a.error);
	STEPPED(&wd, erx_file_tmp_mkdir(wd.core, wd.label[0], names("d"), 0755, ERX_FILE_RW, NOW, &a));
	CHECK(a.error == EEXIST, "a second mkdir answered %d", a.error);

	file = opened(&wd, 0, "d/f", ERX_TMP_READ_WRITE, ERX_FILE_O_CREAT, ERX_FILE_RW);
	STEPPED(&wd, erx_file_open_write(wd.core, wd.label[0], file, 0, "hello", 5, NOW, &a));
	CHECK(a.error == 0 && a.count == 5, "a write answered %d, %llu", a.error, (unsigned long long)a.count);
	STEPPED(&wd, erx_file_open_write(wd.core, wd.label[0], file, 0, bytes, ERX_TMP_WRITE_MAX + 1u, NOW, &a));
	CHECK(a.error == EINVAL, "a write past the tree's most answered %d", a.error);
	memset(bytes, 0, sizeof(bytes));
	STEPPED(&wd, erx_file_open_read(wd.core, wd.label[0], file, 1, bytes, sizeof(bytes), NOW, &a));
	CHECK(a.error == 0 && a.count == 4 && memcmp(bytes, "ello", 4) == 0, "a read answered %d, %llu", a.error,
	    (unsigned long long)a.count);
	STEPPED(&wd, erx_file_open_read(wd.core, wd.label[1], file, 0, bytes, sizeof(bytes), NOW, &a));
	CHECK(a.error == EBADF, "another image's number read: %d", a.error);
	/* A write answers its place: its offset, or the size for an append open, so an append is one step. */
	STEPPED(&wd, erx_file_open_write(wd.core, wd.label[0], file, 1, "E", 1, NOW, &a));
	CHECK(a.error == 0 && a.at == 1, "a write at 1 answered %d, at %llu", a.error, (unsigned long long)a.at);
	append = opened(&wd, 0, "d/f", ERX_TMP_WRITE, ERX_TMP_O_APPEND, ERX_FILE_RW);
	STEPPED(&wd, erx_file_open_write(wd.core, wd.label[0], append, 0, "!", 1, NOW, &a));
	CHECK(a.error == 0 && a.count == 1 && a.at == 5, "an append answered %d, at %llu", a.error,
	    (unsigned long long)a.at);
	CHECK(fstat_of(&wd, 0, file).attr.size == 6, "the append did not land at the end");
	CHECK(close_of(&wd, 0, append) == 0, "the append's close refused");

	dir = opened(&wd, 0, "d", ERX_TMP_READ, 0, ERX_FILE_RW);
	STEPPED(&wd, erx_file_open_readdir(wd.core, wd.label[0], dir, 0, rows, 4, NOW, &a));
	CHECK(a.error == 0, "readdir answered %d", a.error);
	bool seen = false;
	for (uint64_t i = 0; i < a.count; i++)
		seen |= rows[i].len == 1 && rows[i].name[0] == 'f' && rows[i].kind == ERX_TMP_FILE &&
		    rows[i].ino == fstat_of(&wd, 0, file).attr.ino;
	CHECK(seen, "readdir did not list d/f among %llu rows", (unsigned long long)a.count);

	STEPPED(&wd, erx_file_tmp_readlink(wd.core, wd.label[0], names("d/f"), text, NOW, &a));
	CHECK(a.error == EINVAL, "a readlink of a file answered %d", a.error);
	STEPPED(&wd, erx_file_tmp_rename(wd.core, wd.label[0], names("d/f"), names("g"), ERX_FILE_RO, NOW, &a));
	CHECK(a.error == EROFS, "a rename through an ro entry answered %d", a.error);
	STEPPED(&wd, erx_file_tmp_rename(wd.core, wd.label[0], names("d/f"), names("g"), ERX_FILE_RW, NOW, &a));
	CHECK(a.error == 0 && stat_of(&wd, 0, "d/f").error == ENOENT && stat_of(&wd, 0, "g").error == 0,
	    "rename answered %d", a.error);
	CHECK(fstat_of(&wd, 0, file).error == 0, "the open lost its file at the rename");
	CHECK(close_of(&wd, 0, file) == 0 && close_of(&wd, 0, dir) == 0, "a close refused");
	STEPPED(&wd, erx_file_open_read(wd.core, wd.label[0], file, 0, bytes, sizeof(bytes), NOW, &a));
	CHECK(a.error == EBADF, "a closed number read: %d", a.error);
	tree_whole(&wd);
	world_free(&wd);
	printf("ok erlang\n");
}

/*
 * The Erlang's links and statfs by names: a symbolic link made with its text,
 * read back by readlink; a hard link naming the file another name names, one
 * more link on it; a hard link to a directory refused; each refusing a write
 * through an entry that is not rw; statfs answering the tree's cap and what
 * it holds.
 */
static void
test_links(void)
{
	static const char target[] = "d/f";
	world_t wd;
	erx_file_tmp_answer_t a;
	erx_tmp_statfs_t fs, held;
	char text[ERX_PATH_MAX];
	const erx_tmp_bytes_t link_text = { (const uint8_t *)target, sizeof(target) - 1 };

	tmp_world(&wd);
	STEPPED(&wd, erx_file_tmp_statfs(wd.core, wd.label[0], &fs, NOW, &a));
	CHECK(a.error == 0 && fs.bsize == 4096 && fs.blocks > 0 && fs.bfree == fs.blocks - 0 && fs.namelen == ERX_NAME_MAX,
	    "statfs answered %d, bsize %llu, blocks %llu, free %llu", a.error, (unsigned long long)fs.bsize,
	    (unsigned long long)fs.blocks, (unsigned long long)fs.bfree);
	STEPPED(&wd, erx_file_tmp_mkdir(wd.core, wd.label[0], names("d"), 0755, ERX_FILE_RW, NOW, &a));
	CHECK(close_of(&wd, 0, opened(&wd, 0, "d/f", ERX_TMP_READ_WRITE, ERX_FILE_O_CREAT, ERX_FILE_RW)) == 0,
	    "d/f not made");

	STEPPED(&wd, erx_file_tmp_symlink(wd.core, wd.label[0], names("s"), link_text, ERX_FILE_RO, NOW, &a));
	CHECK(a.error == EROFS, "a symlink through an ro entry answered %d", a.error);
	STEPPED(&wd, erx_file_tmp_symlink(wd.core, wd.label[0], names("s"), link_text, ERX_FILE_RW, NOW, &a));
	CHECK(a.error == 0 && stat_of(&wd, 0, "s").attr.kind == ERX_TMP_SYMLINK &&
	    stat_of(&wd, 0, "s").attr.size == (int64_t)link_text.len, "symlink answered %d", a.error);
	STEPPED(&wd, erx_file_tmp_readlink(wd.core, wd.label[0], names("s"), text, NOW, &a));
	CHECK(a.error == 0 && a.count == link_text.len && memcmp(text, target, link_text.len) == 0,
	    "readlink of the symlink answered %d, %llu", a.error, (unsigned long long)a.count);
	STEPPED(&wd, erx_file_tmp_symlink(wd.core, wd.label[0], names("s"), link_text, ERX_FILE_RW, NOW, &a));
	CHECK(a.error == EEXIST, "a second symlink answered %d", a.error);
	STEPPED(&wd, erx_file_tmp_symlink(wd.core, wd.label[0], names("none/s"), link_text, ERX_FILE_RW, NOW, &a));
	CHECK(a.error == ENOENT, "a symlink in no directory answered %d", a.error);
	STEPPED(&wd, erx_file_tmp_symlink(wd.core, wd.label[0], names(""), link_text, ERX_FILE_RW, NOW, &a));
	CHECK(a.error == EEXIST, "a symlink at the root answered %d", a.error);

	STEPPED(&wd, erx_file_tmp_link(wd.core, wd.label[0], names("d/f"), names("h"), ERX_FILE_RO, NOW, &a));
	CHECK(a.error == EROFS, "a link through an ro entry answered %d", a.error);
	STEPPED(&wd, erx_file_tmp_link(wd.core, wd.label[0], names("d/f"), names("h"), ERX_FILE_RW, NOW, &a));
	CHECK(a.error == 0 && stat_of(&wd, 0, "h").attr.ino == stat_of(&wd, 0, "d/f").attr.ino &&
	    stat_of(&wd, 0, "h").attr.nlink == 2, "link answered %d, nlink %llu", a.error,
	    (unsigned long long)stat_of(&wd, 0, "h").attr.nlink);
	STEPPED(&wd, erx_file_tmp_link(wd.core, wd.label[0], names("d/f"), names("h"), ERX_FILE_RW, NOW, &a));
	CHECK(a.error == EEXIST, "a second link answered %d", a.error);
	STEPPED(&wd, erx_file_tmp_link(wd.core, wd.label[0], names("d"), names("e"), ERX_FILE_RW, NOW, &a));
	CHECK(a.error == EPERM, "a link to a directory answered %d", a.error);
	STEPPED(&wd, erx_file_tmp_link(wd.core, wd.label[0], names(""), names("e"), ERX_FILE_RW, NOW, &a));
	CHECK(a.error == EPERM, "a link to the root answered %d", a.error);
	STEPPED(&wd, erx_file_tmp_link(wd.core, wd.label[0], names("gone"), names("e"), ERX_FILE_RW, NOW, &a));
	CHECK(a.error == ENOENT, "a link to no file answered %d", a.error);
	STEPPED(&wd, erx_file_tmp_link(wd.core, wd.label[0], names("d/f"), names(""), ERX_FILE_RW, NOW, &a));
	CHECK(a.error == EEXIST, "a link at the root answered %d", a.error);
	STEPPED(&wd, erx_file_tmp_unlink(wd.core, wd.label[0], names("d/f"), ERX_TMP_UNLINK_FILE, ERX_FILE_RW, NOW, &a));
	CHECK(a.error == 0 && stat_of(&wd, 0, "h").attr.nlink == 1, "the link did not keep the file");

	STEPPED(&wd, erx_file_tmp_statfs(wd.core, wd.label[0], &held, NOW, &a));
	CHECK(a.error == 0 && held.blocks == fs.blocks && held.ffree < fs.ffree,
	    "statfs after the makes answered %d, ffree %llu of %llu", a.error, (unsigned long long)held.ffree,
	    (unsigned long long)fs.ffree);
	STEPPED(&wd, erx_file_tmp_statfs(wd.core, wd.label[0] ^ (UINT64_C(1) << 63), &held, NOW, &a));
	CHECK(a.error == EBADF, "a statfs of no image answered %d", a.error);
	tree_whole(&wd);
	world_free(&wd);
	printf("ok links\n");
}

/* A setattr of path by names through an entry of rights: its errno. */
static int
setattr_of(world_t *wd, const char *path, erx_tmp_changes_t ch, erx_file_rights_t rights)
{
	erx_file_tmp_answer_t a;

	STEPPED(wd, erx_file_tmp_setattr(wd->core, wd->label[0], names(path), &ch, rights, NOW, &a));
	return (a.error);
}

/*
 * The Erlang's setattr by names, with no open: the owner gives a mode-0 file
 * its bits back, a size needs the owner's write bit, a link's own attributes
 * change, an ro entry refuses; and an open of a link answers EMLINK, as
 * FreeBSD's open(2) does under O_NOFOLLOW.
 */
static void
test_setattr(void)
{
	static const char target[] = "f";
	const erx_tmp_bytes_t link_text = { (const uint8_t *)target, sizeof(target) - 1 };
	const erx_tmp_changes_t none = { .set = ERX_TMP_SET_MODE, .mode = 0 };
	const erx_tmp_changes_t back = { .set = ERX_TMP_SET_MODE, .mode = 0644 };
	const erx_tmp_changes_t size = { .set = ERX_TMP_SET_SIZE, .size = 3 };
	const erx_tmp_changes_t times = { .set = ERX_TMP_SET_MTIME, .mtime = 7 };
	world_t wd;
	erx_file_tmp_answer_t a;

	tmp_world(&wd);
	CHECK(close_of(&wd, 0, opened(&wd, 0, "f", ERX_TMP_READ_WRITE, ERX_FILE_O_CREAT, ERX_FILE_RW)) == 0, "f not made");
	CHECK(setattr_of(&wd, "f", none, ERX_FILE_RW) == 0 && (stat_of(&wd, 0, "f").attr.mode & 07777) == 0,
	    "a chmod to 0 by names failed");
	CHECK(setattr_of(&wd, "f", size, ERX_FILE_RW) == EACCES, "a size without the owner's write bit was set");
	CHECK(setattr_of(&wd, "f", back, ERX_FILE_RW) == 0 && (stat_of(&wd, 0, "f").attr.mode & 07777) == 0644,
	    "the owner could not give a mode-0 file its bits back");
	CHECK(setattr_of(&wd, "f", size, ERX_FILE_RW) == 0 && stat_of(&wd, 0, "f").attr.size == 3, "a size by names failed");
	CHECK(setattr_of(&wd, "f", back, ERX_FILE_RO) == EROFS, "a chmod through an ro entry answered otherwise");
	CHECK(setattr_of(&wd, "gone", back, ERX_FILE_RW) == ENOENT, "a chmod of no file answered otherwise");

	STEPPED(&wd, erx_file_tmp_symlink(wd.core, wd.label[0], names("s"), link_text, ERX_FILE_RW, NOW, &a));
	CHECK(a.error == 0, "symlink answered %d", a.error);
	CHECK(setattr_of(&wd, "s", times, ERX_FILE_RW) == 0 && stat_of(&wd, 0, "s").attr.mtime == 7 &&
	    stat_of(&wd, 0, "f").attr.mtime != 7, "a link's own times were not set");
	a = tmp_open(&wd, 0, "s", ERX_TMP_READ, 0, ERX_FILE_RW);
	CHECK(a.error == EMLINK, "an open of a link answered %d", a.error);
	a = tmp_open(&wd, 0, "s", ERX_TMP_READ_WRITE, ERX_FILE_O_CREAT, ERX_FILE_RW);
	CHECK(a.error == EMLINK, "a creating open at a link answered %d", a.error);
	tree_whole(&wd);
	world_free(&wd);
	printf("ok setattr\n");
}

/* A stat of path through the gate on the release: its whole mode, or its status, and *size the size it answered. */
static int64_t
release_stat(world_t *wd, const char *path, uint64_t *size, uint32_t number)
{
	const erx_file_answer_t ans = gate_stat(wd, path, true, number);
	erx_file_getattr_reply_t r;

	if (gate_status(&ans) != 0)
		return (gate_status(&ans));
	memcpy(&r, ans.head, sizeof(r));
	CHECK(r.dev == ERX_FILE_TREE_DEV(ERX_FILE_PROVIDER_RELEASE), "the stat of %s not on the release's dev", path);
	*size = r.attr.size;
	return (r.attr.mode);
}

/*
 * The release slice in the core (docs/design-file-requests.md, "Fixed
 * trees"): a stat, an open, a read, an lseek, an fstat and a close of a
 * release file, and a directory's open with the *at calls from it, the
 * chain toybox's xabspath makes from "/", each answered in one step that
 * hands nothing to an owner, the modes the table's own
 * (erx_release_fs_attr).  A file's first open in the runtime answers short
 * for its check with nothing changed, and only after it does a byte reach
 * the program; a refused check leaves the flag clear.  Every change
 * through the release answers EROFS, and the entries the core does not
 * serve resend; a directory lists its names, then the mount points of the
 * caller's table below it, from any offset within bounds.
 */
static void
test_release(void)
{
	static const erx_release_fs_source_t source = { .entry = release_entry, .resize = realloc, .dispose = free };
	static _Alignas(8) char mem[1 << 12];
	uint8_t msg[sizeof(erx_file_call_word_t) + ERX_FILE_HEAD_MAX] = { 0 };
	erx_file_answer_t ans;
	erx_file_effects_t fx;
	erx_file_open_head_t h;
	erx_file_ns_t *ns;
	uint32_t n = 0, held;
	uint64_t size = 0;
	static _Alignas(8) char mem2[1 << 12];
	int64_t f, root, tmp, bench, got;
	uint64_t ino;
	char names[64];
	world_t wd;

	CHECK(erx_release_fs_build(&release, &source) == 0, "the release table not built");
	tmp_world(&wd);
	erx_file_core_release(wd.core, &release, release_bytes);
	/* The release at "/", read-only, /tmp's tree at /tmp and a row at /app, which the core does not serve. */
	CHECK((ns = table_of("3 2 1 0 0  0  1 2 0 3 tmp 0  5 1 7 3 app 0  ", mem)) != NULL, "the table refused");
	CHECK(erx_file_ns_replace(wd.core, wd.label[0], ns).ok, "the table not set");

	/* Stats: the table's attributes, for files, programs, directories and the top. */
	CHECK(release_stat(&wd, "/bench/tree/f", &size, ++n) == (int64_t)erx_release_fs_attr(&release.files[0], 0).mode &&
	    size == 10, "a release file's stat");
	CHECK(release_stat(&wd, "/bench/tree/p", &size, ++n) == (S_IFREG | 0555), "a program entry's mode not 0555");
	CHECK(release_stat(&wd, "/etc/motd", &size, ++n) == (S_IFREG | 0444) && size == 2, "a file's mode not 0444");
	CHECK(release_stat(&wd, "/bench", &size, ++n) == (S_IFDIR | 0555), "a release directory's stat");
	CHECK(release_stat(&wd, "/e", &size, ++n) == (S_IFDIR | 0555), "an empty directory's stat");
	CHECK(release_stat(&wd, "/", &size, ++n) == (S_IFDIR | 0555), "the release's top not answered");
	CHECK(release_stat(&wd, "/bench/nope", &size, ++n) == ENOENT, "a name the release lacks not ENOENT");
	CHECK(release_stat(&wd, "/bench/tree/f/x", &size, ++n) == ENOTDIR, "a name below a file not ENOTDIR");
	CHECK(release_stat(&wd, "/app/x", &size, ++n) == ERX_FILE_STATUS_RESEND, "a row's entry answered");
	CHECK(releases_checked == 0, "a stat checked a file");

	/* The first open: short for the file's check, nothing made or handed on, and the same record then opens it. */
	memset(&h, 0, sizeof(h));
	h = (erx_file_open_head_t){ .op = ERX_FILE_OP_OPEN, .version = ERX_FILE_RECORD_VERSION, .access = ERX_FILE_ACCESS_READ };
	h.place.number = ERX_FILE_PLACE_CWD;
	h.place.u.cwd.f0 = (uint32_t)strlen("/bench/tree/f");
	h.place.u.cwd.f1 = ERX_FILE_LINK_FOLLOW;
	memcpy(msg, &(erx_file_call_word_t){ .sequence = ++n, .slot = 0 }, sizeof(erx_file_call_word_t));
	memcpy(msg + sizeof(erx_file_call_word_t), &h, sizeof(h));
	memcpy(wd.area[0]->slots, "/bench/tree/f", strlen("/bench/tree/f"));
	held = wd.core->program_descriptions;
	fx = erx_file_step(wd.core, wd.label[0], msg, sizeof(erx_file_call_word_t) + sizeof(h), NOW, &ans);
	CHECK(!fx.ok && fx.check == 1 && fx.lack == 0, "an unchecked file's open not short for its check");
	CHECK(wd.core->program_descriptions == held && !erx_file_next(wd.core, &taken), "a short open changed the core");
	/* A refused check sets no flag: the record answers short again. */
	fx = erx_file_step(wd.core, wd.label[0], msg, sizeof(erx_file_call_word_t) + sizeof(h), NOW, &ans);
	CHECK(fx.check == 1 && wd.core->program_descriptions == held, "a refused file opened");
	CHECK((f = gate_open(&wd, 0, "/bench/tree/f", ERX_FILE_ACCESS_READ, 0, true, n)) > 0 && releases_checked == 1,
	    "the checked file not opened");
	CHECK(gate_io(&wd, 0, (uint64_t)f, ERX_FILE_IO_OFFSET_HERE, NULL, 4, ++n) == 4 &&
	    memcmp(wd.area[0]->slots, "0123", 4) == 0, "a release read");
	CHECK(gate_io(&wd, 0, (uint64_t)f, ERX_FILE_IO_OFFSET_HERE, NULL, 100, ++n) == 6 &&
	    memcmp(wd.area[0]->slots, "456789", 6) == 0, "a read past the file's end not cut at it");
	CHECK(gate_io(&wd, 0, (uint64_t)f, ERX_FILE_IO_OFFSET_HERE, NULL, 4, ++n) == 0, "a read at the end");
	CHECK(gate_io(&wd, 0, (uint64_t)f, 1000, NULL, 4, ++n) == 0, "a read far past the end");
	CHECK(gate_seek(&wd, 0, (uint64_t)f, -3, ERX_FILE_WHENCE_EOF, ++n) == 7, "an lseek from the end");
	CHECK(gate_io(&wd, 0, (uint64_t)f, ERX_FILE_IO_OFFSET_HERE, NULL, 4, ++n) == 3 &&
	    memcmp(wd.area[0]->slots, "789", 3) == 0, "a read after an lseek");
	CHECK(gate_io(&wd, 0, (uint64_t)f, 0, "x", 0, ++n) == -EBADF, "a write of a read-only open");
	ans = gate_send(&wd, 0, ERX_FILE_OP_GETATTR, (uint64_t)f, ++n);
	CHECK(gate_status(&ans) == 0, "an fstat of a release open");
	CHECK(gate_open(&wd, 0, "/bench/tree/f", ERX_FILE_ACCESS_READ, 0, true, ++n) > 0 && releases_checked == 1,
	    "a checked file checked again");
	ans = gate_send(&wd, 0, ERX_FILE_OP_CLOSE, (uint64_t)f, ++n);
	CHECK(gate_status(&ans) == 0, "a close of a release open");
	CHECK(gate_io(&wd, 0, (uint64_t)f, 0, NULL, 4, ++n) == -EBADF, "a closed release open read");

	/* Opens that would change the release, in open(2)'s order. */
	CHECK(gate_open(&wd, 0, "/etc/motd", ERX_FILE_ACCESS_RDWR, 0, true, ++n) == -EROFS, "a write open");
	CHECK(gate_open(&wd, 0, "/etc/motd", ERX_FILE_ACCESS_READ, ERX_FILE_OPEN_TRUNC, true, ++n) == -EROFS, "a truncation");
	CHECK(gate_open(&wd, 0, "/etc/new", ERX_FILE_ACCESS_WRITE, ERX_FILE_OPEN_CREATE, true, ++n) == -EROFS, "a create");
	CHECK(gate_open(&wd, 0, "/etc/motd", ERX_FILE_ACCESS_WRITE, ERX_FILE_OPEN_CREATE | ERX_FILE_OPEN_EXCL, true, ++n) ==
	    -EEXIST, "an exclusive create of a name that exists");
	CHECK(gate_open(&wd, 0, "/etc", ERX_FILE_ACCESS_WRITE, 0, true, ++n) == -EISDIR, "a directory opened to write");
	CHECK(gate_open(&wd, 0, "/etc/motd", ERX_FILE_ACCESS_READ, ERX_FILE_OPEN_DIRECTORY, true, ++n) == -ENOTDIR,
	    "a file opened as a directory");
	CHECK(name_mkdir(&wd, 0, "/etc/d", ++n) == EROFS && name_unlink(&wd, 0, "/etc/motd", false, ++n) == EROFS &&
	    name_chmod(&wd, 0, "/etc/motd", 0600, ++n) == EROFS, "a change through the release not EROFS");
	CHECK(name_two(&wd, 0, ERX_FILE_OP_RENAME, "/etc/motd", "/tmp/m", false, ++n) == EROFS &&
	    name_two(&wd, 0, ERX_FILE_OP_LINK, "/etc/motd", "/tmp/m", false, ++n) == EXDEV,
	    "a rename or a link from the release");
	CHECK(gate_open(&wd, 0, "/tmp/m", ERX_FILE_ACCESS_WRITE, ERX_FILE_OPEN_CREATE, true, ++n) > 0 &&
	    name_two(&wd, 0, ERX_FILE_OP_RENAME, "/tmp/m", "/etc/m", false, ++n) == EROFS &&
	    name_two(&wd, 0, ERX_FILE_OP_LINK, "/tmp/m", "/etc/m", false, ++n) == EROFS, "a rename or a link into the release");
	CHECK(name_access(&wd, 0, "/etc/motd", ERX_FILE_ACCESS_MODE_READ, ++n) == 0 &&
	    name_access(&wd, 0, "/etc/motd", ERX_FILE_ACCESS_MODE_WRITE, ++n) == EROFS, "access(2) on the release");
	CHECK(name_readlink(&wd, "/etc/motd", "", ++n) == EINVAL && name_readlink(&wd, "/etc/x", "", ++n) == ENOENT,
	    "a readlink on the release");

	/* xabspath's chain from "/": the top and each directory below it opened, a readlink and an openat from each. */
	CHECK((root = gate_open(&wd, 0, "/", ERX_FILE_ACCESS_READ, 0, true, ++n)) > 0, "the release's top not opened");
	CHECK((tmp = open_at(&wd, 0, (uint64_t)root, "tmp", ++n)) > 0, "an openat into /tmp from the release's top");
	CHECK((bench = open_at(&wd, 0, (uint64_t)root, "bench", ++n)) > 0, "an openat of a release directory");
	CHECK(open_at(&wd, 0, (uint64_t)bench, "tree/f", ++n) > 0 && stat_at(&wd, 0, (uint64_t)bench, "tree/p", ++n) > 0,
	    "an *at call from a release directory");
	CHECK(open_at(&wd, 0, (uint64_t)bench, "../etc/motd", ++n) > 0, "an openat up from a release directory");
	CHECK(readdir_of(&wd, 0, (uint64_t)bench, 512, names, sizeof(names), ++n) == 1 && strcmp(names, "tree") == 0,
	    "a release directory's listing: %s", names);
	CHECK(readdir_of(&wd, 0, (uint64_t)bench, 512, names, sizeof(names), ++n) == 0, "a release listing past its end");

	/*
	 * The top's listing: the release's names less "e", which a mount point
	 * hides, then the mount points below it in the table's order, /tmp's at
	 * its tree's root inode and the row's at 0; a page as small as one entry
	 * moves one entry on, and an offset the listing never gave lists from
	 * where it falls, within the caller's table, or nothing.
	 */
	CHECK((ns = table_of("4 2 1 0 0  0  1 2 0 3 tmp 0  5 1 7 3 app 0  5 1 8 1 e 0  ", mem2)) != NULL &&
	    erx_file_ns_replace(wd.core, wd.label[0], ns).ok, "a table with a mount over a release name");
	CHECK(readdir_of(&wd, 0, (uint64_t)root, 512, names, sizeof(names), ++n) == 5 &&
	    strcmp(names, "bench etc tmp app e") == 0, "the top's listing: %s", names);
	CHECK(readdir_from(&wd, 0, (uint64_t)root, 0, ERX_P9_DIRENT_FIXED + 5, names, sizeof(names), &ino, ++n) == 1 &&
	    strcmp(names, "bench") == 0, "a page of one entry: %s", names);
	CHECK(readdir_from(&wd, 0, (uint64_t)root, MOUNT_BASE, 512, names, sizeof(names), &ino, ++n) == 3 &&
	    strcmp(names, "tmp app e") == 0 && ino == 0, "the mount entries from their first: %s", names);
	CHECK(readdir_from(&wd, 0, (uint64_t)root, MOUNT_BASE, ERX_P9_DIRENT_FIXED + 3, names, sizeof(names), &ino,
	    ++n) == 1 && ino != 0, "/tmp's mount entry not at its root's inode");
	CHECK(readdir_from(&wd, 0, (uint64_t)root, MOUNT_BASE + 1, 512, names, sizeof(names), &ino, ++n) == 2 &&
	    strcmp(names, "app e") == 0, "the mount entries after the first: %s", names);
	CHECK(readdir_from(&wd, 0, (uint64_t)root, 4000, 512, names, sizeof(names), &ino, ++n) == 3 &&
	    strcmp(names, "tmp app e") == 0, "an offset past the release's table: %s", names);
	CHECK((got = readdir_from(&wd, 0, (uint64_t)root, MOUNT_BASE + 3, 512, names, sizeof(names), &ino, ++n)) == 0,
	    "an offset past the mount entries answered %lld", (long long)got);
	CHECK((got = gate_io(&wd, 0, (uint64_t)bench, 0, NULL, 4, ++n)) == -EISDIR, "a release directory read: %lld",
	    (long long)got);
	CHECK(releases_checked == 2, "each release file opened not checked once: %u", releases_checked);
	/* The record's decoder refuses an offset past OFF_MAX, so the listing never sees one. */
	got = readdir_from(&wd, 0, (uint64_t)root, UINT64_MAX - 1, 512, names, sizeof(names), &ino, ++n);
	CHECK(got == -EINVAL, "an offset past OFF_MAX not refused: %lld", (long long)got);
	printf("ok release\n");
}

int
main(int argc, char **argv)
{
	static const struct {
		const char	*name;
		void		(*run)(void);
	} modes[] = {
		{ "states", test_states },
		{ "quiet", test_quiet },
		{ "held", test_held },
		{ "replies", test_replies },
		{ "area", test_area },
		{ "whole", test_whole },
		{ "publish", test_publish },
		{ "authority", test_authority },
		{ "shared", test_shared },
		{ "unlinked", test_unlinked },
		{ "tables", test_tables },
		{ "short", test_short },
		{ "owners", test_owners },
		{ "namespaces", test_namespaces },
		{ "starts", test_starts },
		{ "gate", test_gate },
		{ "paths", test_paths },
		{ "cwd", test_cwd },
		{ "names", test_names },
		{ "gateopen", test_gateopen },
		{ "dirs", test_dirs },
		{ "release", test_release },
		{ "erlang", test_erlang },
		{ "links", test_links },
		{ "setattr", test_setattr },
		{ "trigger", test_trigger },
		{ "cancels", test_cancels },
		{ "ended", test_ended },
		{ "endcancels", test_endcancels },
		{ "detached", test_detached },
		{ "session", test_session },
		{ "receiver", test_receiver },
	};

	for (size_t i = 0; argc == 2 && i < sizeof(modes) / sizeof(modes[0]); i++) {
		if (strcmp(argv[1], modes[i].name) == 0) {
			modes[i].run();
			return (0);
		}
	}
	fprintf(stderr, "usage: file_core_driver states|quiet|held|replies|area|whole|publish|trigger|cancels|ended|endcancels|detached|session|receiver|authority|shared|unlinked|tables|short|owners|namespaces|gate|erlang|links|setattr\n");
	return (2);
}

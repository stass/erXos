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
#include <unistd.h>

#include <erx/file_core.h>

#include "erx_file_core_impl.h"

#define	IMAGES		2
#define	LABEL_END	(UINT64_C(1) << 61)
#define	READ_COUNT	64

#define	CHECK(cond, ...) do {						\
	if (!(cond)) {							\
		fprintf(stderr, "%s:%d: ", __FILE__, __LINE__);		\
		fprintf(stderr, __VA_ARGS__);				\
		fputc('\n', stderr);					\
		exit(1);						\
	}								\
} while (0)

/* A program image's data area as its session maps it. */
typedef struct area {
	_Alignas(4096) erx_file_cell_t	cells[ERX_PROG_DATA_SLOTS_MAX];
	uint8_t		slots[ERX_PROG_DATA_SLOTS_MAX * ERX_PROG_DATA_SLOT_BYTES];
} area_t;

typedef struct world {
	erx_file_core_t	*core;
	size_t		 size;
	area_t		*area[IMAGES];
	uint64_t	 label[IMAGES];
} world_t;

/* Scratch the core decodes into: a record of up to 64 KiB of copies, and a reply. */
static erx_file_record_t record;
static erx_file_reply_t reply;
static uint8_t record_copy[ERX_FILE_COPY_MAX], reply_copy[ERX_FILE_COPY_MAX];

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

static void
world_new(world_t *wd)
{
	void *mem;

	wd->size = erx_file_core_size(&(erx_file_shape_t){ .images = IMAGES, .label_end = LABEL_END });
	CHECK(posix_memalign(&mem, 64, wd->size) == 0, "no memory");
	wd->core = erx_file_core_init(mem, &(erx_file_shape_t){ .images = IMAGES, .label_end = LABEL_END });
	CHECK(wd->core != NULL, "init refused");
	for (int i = 0; i < IMAGES; i++) {
		erx_file_area_t a;

		CHECK(posix_memalign((void **)&wd->area[i], 4096, sizeof(area_t)) == 0, "no memory");
		memset(wd->area[i], 0, sizeof(area_t));
		a = (erx_file_area_t){ .cells = wd->area[i]->cells, .slots = wd->area[i]->slots,
		    .nslots = ERX_PROG_DATA_SLOTS_MAX };
		CHECK(erx_file_image_start(wd->core, &a, &wd->label[i]), "image %d not started", i);
	}
}

static void
world_free(world_t *wd)
{
	for (int i = 0; i < IMAGES; i++)
		free(wd->area[i]);
	free(wd->core);
}

static void
step(world_t *wd, int image, enum kind kind, uint32_t number, uint8_t slot, erx_file_answer_t *a)
{
	uint8_t msg[sizeof(erx_file_call_word_t) + ERX_FILE_HEAD_MAX];
	size_t len = message(msg, kind, number, slot);

	erx_file_step(wd->core, wd->label[image], msg, len, &record, record_copy, a);
}

static int32_t
status_of(const erx_file_answer_t *a)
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
	return (erx_file_reply(wd->core, owner, tag, op, &h, sizeof(h), slot, sizeof(slot), &reply, reply_copy, ring));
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
 * is not -1.
 */
static bool
same_but(const world_t *wd, const snapshot_t *s, int image, int slot)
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
	same = memcmp(copy, s->core, wd->size) == 0;
	for (int i = 0; i < IMAGES; i++)
		same = same && memcmp(wd->area[i], s->area[i], sizeof(area_t)) == 0;
	free(copy);
	return (same);
}

/* Sets slot 0 of image 0 to state with last number last: a kept one with its reply, or waiting. */
static erx_file_tag_t
slot_to(world_t *wd, slot_state_t state, uint32_t last)
{
	slot_t *sl = &wd->core->image[0].slot[0];
	erx_file_answer_t a;
	uint64_t ring;

	if (state == SLOT_NONE)
		return ((erx_file_tag_t){ .entry = UINT32_MAX });
	/* The kept reply to last - 1, then last sent: waiting, or answered and kept. */
	sl->state = SLOT_KEPT;
	sl->number = last - 1;
	step(wd, 0, KIND_READ, last, 0, &a);
	CHECK(a.then == ERX_FILE_THEN_CARRY && sl->state == SLOT_WAITING && sl->number == last, "slot not waiting");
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
		erx_file_answer_t a;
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
			CHECK(a.then == ERX_FILE_THEN_CARRY && status_of(&a) == ERX_FILE_STATUS_WAIT &&
			    wd.core->image[0].slot[0].state == SLOT_WAITING && wd.core->image[0].slot[0].number == number,
			    "state %d last %u number %u kind %d: does not run", state, last, number, kind);
			CHECK(same_but(&wd, &s, 0, 0), "a run changed more than its slot and entry");
		} else {
			CHECK(same_but(&wd, &s, -1, 0), "state %d last %u number %u kind %d: changed the core",
			    state, last, number, kind);
			if (replays)
				CHECK(a.then == ERX_FILE_THEN_ANSWER && status_of(&a) == 0 && a.size == 16 &&
				    memcmp(a.head, s.core + ((uint8_t *)wd.core->image[0].slot[0].head -
				    (uint8_t *)wd.core), a.size) == 0, "the kept reply not answered");
			else if (pending)
				CHECK(a.then == ERX_FILE_THEN_ANSWER && status_of(&a) == ERX_FILE_STATUS_WAIT,
				    "a waiting record not answered wait");
			else if (kind == KIND_CANCEL)
				CHECK(status_of(&a) == 0 && a.size == ERX_FILE_STATUS_BYTES &&
				    (a.then == ERX_FILE_THEN_CANCEL) == (state == SLOT_WAITING && deltas[di] == 0) &&
				    (a.then != ERX_FILE_THEN_CANCEL || (a.tag.entry == tag.entry &&
				    a.tag.generation == tag.generation)), "a cancel answered wrongly");
			else
				CHECK(a.then == ERX_FILE_THEN_ANSWER && status_of(&a) == EINVAL,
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
		erx_file_answer_t a;
		erx_file_tag_t tag;
		uint64_t ring;
		int carried = 0;

		world_new(&wd);
		for (int again = 0; again < 3; again++) {
			step(&wd, 0, KIND_READ, 1, 2, &a);
			carried += a.then == ERX_FILE_THEN_CARRY;
			if (a.then == ERX_FILE_THEN_CARRY)
				tag = a.tag;
		}
		CHECK(answer_read(&wd, ERX_FILE_OWNER_SESSION, tag, ERX_FILE_OP_READ, 4, 1, &ring), "not taken");
		step(&wd, 0, KIND_READ, 1, 2, &a);
		CHECK(carried == 1 && a.then == ERX_FILE_THEN_ANSWER && status_of(&a) == 0, "a call ran twice");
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
		erx_file_answer_t a;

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
		erx_file_step(wd.core, label, msg, len, &record, record_copy, &a);
		if (a.then == ERX_FILE_THEN_CARRY) {
			/* A flipped bit may have moved the record to another slot: the call word says which. */
			slot = msg[offsetof(erx_file_call_word_t, slot)];
			sl = &wd.core->image[image].slot[slot];
			CHECK(status_of(&a) == ERX_FILE_STATUS_WAIT, "a carry did not answer wait");
			CHECK(same_but(&wd, &s, image, slot), "a waiting step changed more than its slot and entry");
			tags[image][slot] = a.tag;
		} else {
			CHECK(same_but(&wd, &s, -1, 0), "a step that answered %d changed the core", status_of(&a));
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

			CHECK(erx_file_reply(wd.core, ERX_FILE_OWNER_SESSION, tags[image][slot], ERX_FILE_OP_CLOSE, &h,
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
	erx_file_answer_t ans;
	snapshot_t s;
	world_t wd;

	world_new(&wd);
	old = wd.label[0];
	CHECK(erx_file_image_end(wd.core, old), "image not ended");
	a = (erx_file_area_t){ .cells = wd.area[0]->cells, .slots = wd.area[0]->slots, .nslots = 4 };
	CHECK(erx_file_image_start(wd.core, &a, &fresh), "no image");
	CHECK((fresh & 0xffff) == (old & 0xffff) && fresh != old, "the new image did not take the index");
	snap(&wd, &s);
	erx_file_step(wd.core, old, msg, len, &record, record_copy, &ans);
	CHECK(ans.then == ERX_FILE_THEN_ANSWER && status_of(&ans) == EINVAL, "a held record not refused");
	CHECK(same_but(&wd, &s, -1, 0), "a held record changed an image");
	unsnap(&s);
	/* The new image's own record runs. */
	erx_file_step(wd.core, fresh, msg, len, &record, record_copy, &ans);
	CHECK(ans.then == ERX_FILE_THEN_CARRY, "the new image's record does not run");
	CHECK(!erx_file_image_end(wd.core, old), "an ended label ended twice");
	world_free(&wd);

	/* An index whose generation reaches the label's end is retired. */
	{
		void *mem;
		erx_file_core_t *c;
		uint64_t label;
		int started = 0;

		CHECK(posix_memalign(&mem, 64, erx_file_core_size(&(erx_file_shape_t){ .images = 1 })) == 0, "no memory");
		c = erx_file_core_init(mem, &(erx_file_shape_t){ .images = 1, .label_end = UINT64_C(4) << 16 });
		for (int i = 0; i < 6 && erx_file_image_start(c, &a, &label); i++, started++)
			CHECK(label >> 16 == (uint64_t)i + 1 && erx_file_image_end(c, label), "a generation repeated");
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
	erx_file_answer_t a;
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
	CHECK(same_but(&wd, &s, -1, 0), "a dropped reply changed the core");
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
	CHECK(erx_file_image_end(wd.core, wd.label[1]) && wd.core->image[1].caller.state == CALLER_ENDED, "not detached");
	CHECK(answer_read(&wd, ERX_FILE_OWNER_SESSION, a.tag, ERX_FILE_OP_READ, 2, 9, &ring) && ring == 0,
	    "a detached reply not finished");
	CHECK(memcmp(wd.area[1], s.area[1], sizeof(area_t)) == 0, "a detached reply wrote into the area");
	CHECK(wd.core->image[1].caller.state == CALLER_FREE, "the index not freed");
	unsnap(&s);
	world_free(&wd);
	printf("ok replies\n");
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
		CHECK(erx_file_reply(pub.core, ERX_FILE_OWNER_SESSION, tag, ERX_FILE_OP_READ, &h, sizeof(h), slots[me],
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
		erx_file_answer_t a;

		pthread_mutex_lock(&core_lock);
		step(&pub, 0, KIND_READ, n, 5, &a);
		pthread_mutex_unlock(&core_lock);
		CHECK(a.then == ERX_FILE_THEN_CARRY, "record %u not carried", n);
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
		{ "publish", test_publish },
	};

	for (size_t i = 0; argc == 2 && i < sizeof(modes) / sizeof(modes[0]); i++) {
		if (strcmp(argv[1], modes[i].name) == 0) {
			modes[i].run();
			return (0);
		}
	}
	fprintf(stderr, "usage: file_core_driver states|quiet|held|replies|publish\n");
	return (2);
}

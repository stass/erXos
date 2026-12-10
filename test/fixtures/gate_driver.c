/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * Host checks of the fault gates' core, liberx/backend/core/gate.c, and of the
 * notice rule it keeps (docs/design-fiasco.md, "Fault gates").
 *
 *   exhaustive  Every sequence of posts (each trigger made on this CPU or on another),
 *               arrivals of a trigger from another CPU, binds, rebinds and unbinds,
 *               receives, takes, withdrawals, gate destroys and thread deletions over
 *               two gates, two threads and three entries. The core runs against a
 *               model of plain arrays, and the kernel is modelled as one pending
 *               delivery per notice that coalesces further triggers, stays while its
 *               gate is unbound, moves at a rebind, is lost with a deleted thread and,
 *               from another CPU, is in flight until that CPU queues it. A wait that
 *               times out changes none of this, so it is no step of its own. After
 *               every step: each taken record, the whole queue state, and the rule:
 *               no thread would sleep in its receive while a gate bound to it holds a
 *               record and no notice is queued or in flight at it.
 *   protocol    The wait loop over fake effects, counting takes and triggers: one take
 *               for a record that finds the thread asleep, none for a timeout or a
 *               doorbell's delivery, one for a wait whose deadline passes behind an
 *               empty notice, an end to a wait behind endless empty notices, no
 *               notice returned to the caller, the oldest record of two gates taken
 *               first, and n takes and at most n - 1
 *               triggers beyond the posts' for n records posted together.
 *   race        Real threads under a real lock: a poster against a waiter whose short
 *               deadlines race the posts, over a notice that coalesces. Lost means no
 *               record taken for RACE_PATIENCE_NS, judged from the last take.
 *   delivery    A thread's receive read against its label page: a bind's word gives its
 *               label, a notice is a notice, and a word received for a bind that has
 *               since gone, its entry bound again to another thread or into a group,
 *               gives nothing, never the newer bind's label, when the reader stops
 *               between its receive and its read across either rebind.
 *
 * Prints what it covered and exits 0, or names the first disagreement and exits 1.
 */

#include <pthread.h>
#include <sched.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#include "erx/abi.h"
#include "liberx/backend/core/gate.h"

#define GATES		2
#define THREADS		2
#define ENTRIES		3
#define DEPTH		5
#define RACE_ROUNDS	20000u
#define RACE_ENTRIES	4
#define RACE_PATIENCE_NS (UINT64_C(20) * 1000000000)
#define PAGE_BYTES	4096u
#define NONE		(-1)

static _Noreturn void
fail(const char *what)
{
	printf("disagreement: %s\n", what);
	exit(1);
}

/* The grow table's pages, from the host's allocator. */
static uintptr_t
page_take(void)
{
	void *page = NULL;

	return (posix_memalign(&page, PAGE_BYTES, PAGE_BYTES) == 0 ? (uintptr_t)page : 0);
}

static void
page_give(uintptr_t page)
{
	free((void *)page);
}

static const erx_backend_grow_pages_t pages = { .take = page_take, .give = page_give };

/* The model's thread n is the core's id n + 1, so id 0 is none. */
static uint64_t
thread_id(int thread)
{
	return (thread == NONE ? ERX_BACKEND_GATE_NO_THREAD : (uint64_t)thread + 1);
}

/* exhaustive */

enum { OP_POST, OP_POST_REMOTE, OP_ARRIVE, OP_BIND, OP_RECEIVE, OP_TAKE, OP_WITHDRAW, OP_CLOSE, OP_GONE };

typedef struct op {
	int	kind;
	int	gate;
	int	thread;		/* NONE for an unbind */
	int	entry;
} op_t;

/*
 * The kernel's side of one notice: where its one pending delivery is. queued_at names
 * the thread it is queued at; pending is one kept while the gate is unbound; flight,
 * one triggered on another CPU, which lands at the thread bound when that CPU queues it.
 */
typedef struct notice {
	int	queued_at;	/* NONE, or a thread */
	bool	pending;
	bool	flight;
} notice_t;

typedef struct model {
	int		bound[GATES];		/* NONE for none */
	int		queue[GATES][ENTRIES];	/* entry numbers, oldest first */
	int		length[GATES];
	int		gate_of[ENTRIES];	/* NONE when unqueued */
	uint64_t	order[ENTRIES];
	uint64_t	posted;
	notice_t	notice[GATES];
	bool		holding[THREADS];	/* received a notice, its take still to come */
} model_t;

typedef struct world {
	erx_backend_gates_t	 gates;
	erx_backend_gate_entry_t entries[ENTRIES];
} world_t;

static op_t ops[64];
static int op_count;
static uint64_t sequences;

static void
ops_build(void)
{
	for (int gate = 0; gate < GATES; gate++) {
		for (int entry = 0; entry < ENTRIES; entry++) {
			ops[op_count++] = (op_t){ .kind = OP_POST, .gate = gate, .entry = entry };
			ops[op_count++] = (op_t){ .kind = OP_POST_REMOTE, .gate = gate, .entry = entry };
		}
		ops[op_count++] = (op_t){ .kind = OP_ARRIVE, .gate = gate };
		for (int thread = NONE; thread < THREADS; thread++)
			ops[op_count++] = (op_t){ .kind = OP_BIND, .gate = gate, .thread = thread };
		ops[op_count++] = (op_t){ .kind = OP_CLOSE, .gate = gate };
	}
	for (int thread = 0; thread < THREADS; thread++) {
		for (int gate = 0; gate < GATES; gate++)
			ops[op_count++] = (op_t){ .kind = OP_RECEIVE, .gate = gate, .thread = thread };
		ops[op_count++] = (op_t){ .kind = OP_TAKE, .thread = thread };
		ops[op_count++] = (op_t){ .kind = OP_GONE, .thread = thread };
	}
	for (int entry = 0; entry < ENTRIES; entry++)
		ops[op_count++] = (op_t){ .kind = OP_WITHDRAW, .entry = entry };
}

/* Whether the op can happen in this state: an arrival needs a flight, a receive its delivery queued, a take a receipt. */
static bool
op_possible(const model_t *model, const op_t *op)
{
	switch (op->kind) {
	case OP_ARRIVE:
		return (model->notice[op->gate].flight);
	case OP_RECEIVE:
		return (!model->holding[op->thread] && model->notice[op->gate].queued_at == op->thread);
	case OP_TAKE:
		return (model->holding[op->thread]);
	default:
		return (true);
	}
}

/* A delivery lands: queued at the bound thread, or kept while the gate is unbound. */
static void
notice_land(model_t *model, int gate)
{
	notice_t *const notice = &model->notice[gate];

	if (model->bound[gate] == NONE)
		notice->pending = true;
	else
		notice->queued_at = model->bound[gate];
}

/* l4_irq_trigger: coalesced into a delivery the notice already has. */
static void
notice_trigger(model_t *model, int gate, bool remote)
{
	notice_t *const notice = &model->notice[gate];

	if (notice->queued_at != NONE || notice->pending || notice->flight)
		return;
	if (remote && model->bound[gate] != NONE)
		notice->flight = true;
	else
		notice_land(model, gate);
}

/* A bind or unbind moves a queued delivery with the gate, and a bind delivers a kept one. */
static void
notice_bind(model_t *model, int gate, int thread)
{
	notice_t *const notice = &model->notice[gate];
	const bool had = notice->queued_at != NONE || notice->pending;

	notice->queued_at = NONE;
	notice->pending = false;
	model->bound[gate] = thread;
	if (had)
		notice_land(model, gate);
}

static void
model_unqueue(model_t *model, int entry)
{
	const int gate = model->gate_of[entry];
	int at = 0;

	while (model->queue[gate][at] != entry)
		at++;
	memmove(&model->queue[gate][at], &model->queue[gate][at + 1],
	    (size_t)(model->length[gate] - at - 1) * sizeof(int));
	model->length[gate]--;
	model->gate_of[entry] = NONE;
}

static int
gate_number(const erx_backend_gate_t *gate)
{
	return (gate == NULL ? NONE : (int)gate->index);
}

/*
 * The rule: every thread that a gate holding a record is bound to has received a
 * notice it has not yet taken for, or has one queued, or one in flight to it.
 */
static void
rule_check(const model_t *model)
{
	for (int gate = 0; gate < GATES; gate++) {
		const int thread = model->bound[gate];
		bool covered = false;

		if (thread == NONE || model->length[gate] == 0 || model->holding[thread])
			continue;
		for (int other = 0; other < GATES; other++)
			covered = covered || model->notice[other].queued_at == thread ||
			    (model->notice[other].flight && model->bound[other] == thread);
		if (!covered)
			fail("lost wake: a thread sleeps while a gate bound to it holds a record");
	}
}

static void
state_check(const world_t *world, const model_t *model)
{
	for (int gate = 0; gate < GATES; gate++) {
		const erx_backend_gate_t *const real = erx_backend_gate_at(&world->gates, (uint32_t)gate);
		const erx_backend_gate_entry_t *entry = real->head;

		if (real->thread != thread_id(model->bound[gate]))
			fail("binding");
		for (int at = 0; at < model->length[gate]; at++, entry = entry->next)
			if (entry != &world->entries[model->queue[gate][at]])
				fail("queued: a gate's queue");
		if (entry != NULL)
			fail("queued: a gate's queue is longer");
	}
	for (int entry = 0; entry < ENTRIES; entry++)
		if (gate_number(world->entries[entry].gate) != model->gate_of[entry])
			fail("queued: an entry's gate");
	rule_check(model);
}

static void
step_take(world_t *world, model_t *model, int thread)
{
	erx_backend_gate_t *again;
	erx_fault_t record;
	uint64_t label;
	int oldest = NONE;
	bool taken;

	for (int gate = 0; gate < GATES; gate++)
		if (model->bound[gate] == thread && model->length[gate] > 0 &&
		    (oldest == NONE || model->order[model->queue[gate][0]] < model->order[oldest]))
			oldest = model->queue[gate][0];
	taken = erx_backend_gate_take(&world->gates, thread_id(thread), &record, &label, &again);
	if (taken != (oldest != NONE))
		fail("a take: found or not");
	if (taken) {
		if (record.addr != (uint64_t)oldest || record.pc != model->order[oldest] || label != 100 + (uint64_t)oldest)
			fail("a take: not the oldest record of the thread's gates");
		model_unqueue(model, oldest);
	}
	model->holding[thread] = false;
	if (again != NULL)
		notice_trigger(model, gate_number(again), false);
}

static void
step(world_t *world, model_t *model, const op_t *op)
{
	switch (op->kind) {
	case OP_POST:
	case OP_POST_REMOTE: {
		const erx_fault_t posted = { .kind = ERX_FAULT_MEMORY, .addr = (uint64_t)op->entry, .pc = model->posted };

		const erx_backend_gate_t *const again = erx_backend_gate_post(&world->gates,
		    erx_backend_gate_at(&world->gates, (uint32_t)op->gate), &world->entries[op->entry], &posted,
		    100 + (uint64_t)op->entry);

		if (model->gate_of[op->entry] != NONE)
			model_unqueue(model, op->entry);
		model->queue[op->gate][model->length[op->gate]++] = op->entry;
		model->gate_of[op->entry] = op->gate;
		model->order[op->entry] = model->posted++;
		if (again != NULL)
			notice_trigger(model, gate_number(again), op->kind == OP_POST_REMOTE);
		break;
	}
	case OP_ARRIVE:
		model->notice[op->gate].flight = false;
		notice_land(model, op->gate);
		break;
	case OP_BIND: {
		erx_backend_gate_t *const again = erx_backend_gate_bind(erx_backend_gate_at(&world->gates,
		    (uint32_t)op->gate), thread_id(op->thread));

		notice_bind(model, op->gate, op->thread);
		if (again != NULL)
			notice_trigger(model, gate_number(again), false);
		break;
	}
	case OP_RECEIVE:
		model->notice[op->gate].queued_at = NONE;
		model->holding[op->thread] = true;
		break;
	case OP_TAKE:
		step_take(world, model, op->thread);
		break;
	case OP_WITHDRAW:
		erx_backend_gate_withdraw(&world->entries[op->entry]);
		if (model->gate_of[op->entry] != NONE)
			model_unqueue(model, op->entry);
		break;
	case OP_CLOSE:
		erx_backend_gate_close(&world->gates, (uint32_t)op->gate);
		if (erx_backend_gate_at(&world->gates, (uint32_t)op->gate) != NULL)
			fail("a closed gate is still live");
		if (erx_backend_gate_open(&world->gates, (uint32_t)op->gate) != ERX_OK)
			fail("a gate's reopening");
		while (model->length[op->gate] > 0)
			model_unqueue(model, model->queue[op->gate][0]);
		model->bound[op->gate] = NONE;
		model->notice[op->gate] = (notice_t){ .queued_at = NONE };
		break;
	case OP_GONE:
		/* Its gates' notices are detached, and what was queued at it goes with it. */
		erx_backend_gate_thread_gone(&world->gates, thread_id(op->thread));
		for (int gate = 0; gate < GATES; gate++) {
			if (model->notice[gate].queued_at == op->thread)
				model->notice[gate].queued_at = NONE;
			if (model->bound[gate] == op->thread) {
				model->bound[gate] = NONE;
				model->notice[gate].flight = false;
			}
		}
		model->holding[op->thread] = false;
		break;
	}
	state_check(world, model);
}

static void
world_open(world_t *world, model_t *model)
{
	*world = (world_t){ 0 };
	*model = (model_t){ 0 };
	erx_backend_gates_init(&world->gates, &pages);
	for (int gate = 0; gate < GATES; gate++) {
		if (erx_backend_gate_open(&world->gates, (uint32_t)gate) != ERX_OK)
			fail("a gate's opening");
		model->bound[gate] = NONE;
		model->notice[gate] = (notice_t){ .queued_at = NONE };
	}
	for (int entry = 0; entry < ENTRIES; entry++)
		model->gate_of[entry] = NONE;
}

/* Replays the prefix into a fresh world, which holds pointers and so is never copied, then extends it by every op its state allows. */
static void
walk(int *sequence, int count)
{
	world_t world;
	model_t model;

	world_open(&world, &model);
	for (int at = 0; at < count; at++)
		step(&world, &model, &ops[sequence[at]]);
	erx_backend_gates_clear(&world.gates);
	sequences++;
	if (count == DEPTH)
		return;
	for (int op = 0; op < op_count; op++) {
		if (!op_possible(&model, &ops[op]))
			continue;
		sequence[count] = op;
		walk(sequence, count + 1);
	}
}

static void
run_exhaustive(void)
{
	int sequence[DEPTH];

	ops_build();
	walk(sequence, 0);
	printf("exhaustive: %llu sequences\n", (unsigned long long)sequences);
}

/* protocol */

/*
 * One thread over the real core and a scripted kernel: script lists what each receive
 * returns, past its end a notice. A notice comes from the one notice the fake keeps,
 * coalesced as the model above keeps it, and a receive with none queued times out.
 */
typedef struct fake {
	erx_backend_gates_t		 gates;
	erx_backend_gate_entry_t	 entries[ENTRIES];
	const erx_backend_gate_got_t	*script;
	int				 script_length;
	int				 received;
	bool				 queued;
	bool				 endless;	/* every take that finds nothing triggers again */
	uint64_t			 clock;		/* each read advances it by one */
	unsigned			 takes;
	unsigned			 triggers;
} fake_t;

static void
fake_trigger(fake_t *fake)
{
	fake->triggers++;
	fake->queued = true;
}

static erx_backend_gate_got_t
fake_receive(void *context, uint64_t deadline)
{
	fake_t *const fake = context;
	erx_backend_gate_got_t got = ERX_BACKEND_GATE_GOT_NOTICE;

	(void)deadline;
	if (fake->received < fake->script_length)
		got = fake->script[fake->received];
	if (++fake->received > 1000)
		fail("never ends: the wait keeps receiving past its deadline");
	if (got != ERX_BACKEND_GATE_GOT_NOTICE)
		return (got);
	if (!fake->queued)
		return (ERX_BACKEND_GATE_GOT_TIMEOUT);
	fake->queued = false;
	return (ERX_BACKEND_GATE_GOT_NOTICE);
}

static bool
fake_take(void *context, int *status)
{
	fake_t *const fake = context;
	erx_backend_gate_t *again;
	erx_fault_t record;
	uint64_t label;
	bool taken;

	fake->takes++;
	*status = ERX_OK;
	taken = erx_backend_gate_take(&fake->gates, 1, &record, &label, &again);
	if (again != NULL || (!taken && fake->endless))
		fake_trigger(fake);
	return (taken);
}

static uint64_t
fake_clock(void *context)
{
	fake_t *const fake = context;

	return (++fake->clock);
}

static const erx_backend_gate_wait_effects_t fake_effects = { .receive = fake_receive, .take = fake_take,
    .clock_ns = fake_clock };

static void
fake_open(fake_t *fake, const erx_backend_gate_got_t *script, int length)
{
	*fake = (fake_t){ .script = script, .script_length = length };
	erx_backend_gates_init(&fake->gates, &pages);
	if (erx_backend_gate_open(&fake->gates, 0) != ERX_OK)
		fail("a gate's opening");
	(void)erx_backend_gate_bind(erx_backend_gate_at(&fake->gates, 0), 1);
}

static void
fake_post(fake_t *fake, int entry)
{
	const erx_fault_t record = { .kind = ERX_FAULT_MEMORY, .addr = (uint64_t)entry };

	if (erx_backend_gate_post(&fake->gates, erx_backend_gate_at(&fake->gates, 0), &fake->entries[entry], &record, 1) != NULL)
		fake_trigger(fake);
}

static void
expect_wait(fake_t *fake, uint64_t deadline, int status, erx_backend_gate_got_t got, const char *what)
{
	erx_backend_gate_got_t returned = ERX_BACKEND_GATE_GOT_NOTHING;

	if (erx_backend_gate_wait(&fake_effects, fake, deadline, &returned) != status ||
	    (status == ERX_OK && returned != got))
		fail(what);
}

static void
run_protocol(void)
{
	static const erx_backend_gate_got_t timeout[] = { ERX_BACKEND_GATE_GOT_TIMEOUT };
	static const erx_backend_gate_got_t delivery[] = { ERX_BACKEND_GATE_GOT_DELIVERY };
	fake_t fake;
	unsigned cases = 0;

	/* A record that finds the thread asleep: one take, and the record, not the notice, returned. */
	fake_open(&fake, NULL, 0);
	fake_post(&fake, 0);
	expect_wait(&fake, UINT64_MAX, ERX_OK, ERX_BACKEND_GATE_GOT_NOTICE, "a record: no record returned");
	if (fake.takes != 1)
		fail("counting: a record takes other than one take");
	erx_backend_gates_clear(&fake.gates);
	cases++;

	/* A timeout and a doorbell's delivery: no take. */
	fake_open(&fake, timeout, 1);
	expect_wait(&fake, 10, ERX_ETIMEDOUT, ERX_BACKEND_GATE_GOT_NOTHING, "a timeout: no timeout");
	if (fake.takes != 0)
		fail("counting: a take for a timeout");
	erx_backend_gates_clear(&fake.gates);
	fake_open(&fake, delivery, 1);
	expect_wait(&fake, 10, ERX_OK, ERX_BACKEND_GATE_GOT_DELIVERY, "a delivery: not returned");
	if (fake.takes != 0)
		fail("counting: a take for a delivery");
	erx_backend_gates_clear(&fake.gates);
	cases += 2;

	/* A notice whose record was withdrawn, received as the deadline passes: one take, then the timeout. */
	fake_open(&fake, NULL, 0);
	fake_post(&fake, 0);
	erx_backend_gate_withdraw(&fake.entries[0]);
	fake.clock = 10;
	expect_wait(&fake, 10, ERX_ETIMEDOUT, ERX_BACKEND_GATE_GOT_NOTHING, "an empty notice: no timeout");
	if (fake.takes != 1)
		fail("counting: an empty notice takes other than one take");
	erx_backend_gates_clear(&fake.gates);
	cases++;

	/* Endless empty notices: the clock read after each empty take ends the wait, not before its deadline. */
	fake_open(&fake, NULL, 0);
	fake.endless = true;
	fake_trigger(&fake);
	expect_wait(&fake, 50, ERX_ETIMEDOUT, ERX_BACKEND_GATE_GOT_NOTHING, "empty notices: a notice returned");
	if (fake.clock < 50)
		fail("empty notices: the wait ended before its deadline");
	erx_backend_gates_clear(&fake.gates);
	cases++;

	/* n records posted together: n takes, and at most n - 1 triggers beyond the posts'. */
	fake_open(&fake, NULL, 0);
	for (int entry = 0; entry < ENTRIES; entry++)
		fake_post(&fake, entry);
	for (int entry = 0; entry < ENTRIES; entry++)
		expect_wait(&fake, UINT64_MAX, ERX_OK, ERX_BACKEND_GATE_GOT_NOTICE, "coalesced posts: a record lost");
	if (fake.takes != ENTRIES || fake.triggers > 2u * ENTRIES - 1u)
		fail("counting: coalesced posts take more takes or triggers than their count");
	erx_backend_gates_clear(&fake.gates);
	cases++;

/* Two gates bound to the thread: a take gets the oldest record of both, whatever the gate. */
fake_open(&fake, NULL, 0);
if (erx_backend_gate_open(&fake.gates, 1) != ERX_OK)
	fail("a gate's opening");
(void)erx_backend_gate_bind(erx_backend_gate_at(&fake.gates, 1), 1);
{
	const erx_fault_t first = { .kind = ERX_FAULT_MEMORY, .addr = 1 }, second = { .kind = ERX_FAULT_MEMORY };
	erx_backend_gate_t *again;
	erx_fault_t record;
	uint64_t label;

	(void)erx_backend_gate_post(&fake.gates, erx_backend_gate_at(&fake.gates, 1), &fake.entries[1], &first, 1);
	(void)erx_backend_gate_post(&fake.gates, erx_backend_gate_at(&fake.gates, 0), &fake.entries[0], &second, 0);
	if (!erx_backend_gate_take(&fake.gates, 1, &record, &label, &again) || record.addr != 1 || again == NULL)
		fail("a take: not the oldest record of the thread's gates");
}
erx_backend_gates_clear(&fake.gates);
cases++;

printf("protocol: %u cases\n", cases);
}

/* race */

static erx_backend_gates_t real_gates;
static erx_backend_gate_entry_t real_entries[RACE_ENTRIES];
static pthread_mutex_t real_service = PTHREAD_MUTEX_INITIALIZER;
static pthread_mutex_t real_kernel = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t real_delivered = PTHREAD_COND_INITIALIZER;
static bool real_queued;
static _Atomic uint64_t real_last_take_ns;
static _Atomic int real_done;
static uint64_t real_timeouts;

static uint64_t
now_ns(void)
{
	struct timespec now;

	clock_gettime(CLOCK_MONOTONIC, &now);
	return ((uint64_t)now.tv_sec * 1000000000u + (uint64_t)now.tv_nsec);
}

/* The notice: one delivery, coalesced, which the waiter's receive takes. */
static void
real_trigger(void)
{
	pthread_mutex_lock(&real_kernel);
	real_queued = true;
	pthread_cond_signal(&real_delivered);
	pthread_mutex_unlock(&real_kernel);
}

static erx_backend_gate_got_t
real_receive(void *context, uint64_t deadline)
{
	erx_backend_gate_got_t got = ERX_BACKEND_GATE_GOT_TIMEOUT;
	uint64_t now;

	(void)context;
	pthread_mutex_lock(&real_kernel);
	while (!real_queued && (now = now_ns()) < deadline) {
		struct timespec until;
		const uint64_t left = deadline - now;

		clock_gettime(CLOCK_REALTIME, &until);
		until.tv_sec += (time_t)(left / 1000000000u);
		until.tv_nsec += (long)(left % 1000000000u);
		if (until.tv_nsec >= 1000000000L) {
			until.tv_sec++;
			until.tv_nsec -= 1000000000L;
		}
		(void)pthread_cond_timedwait(&real_delivered, &real_kernel, &until);
	}
	if (real_queued) {
		real_queued = false;
		got = ERX_BACKEND_GATE_GOT_NOTICE;
	}
	pthread_mutex_unlock(&real_kernel);
	return (got);
}

static bool
real_take(void *context, int *status)
{
	erx_backend_gate_t *again;
	erx_fault_t record;
	uint64_t label;
	bool taken;

	*status = ERX_OK;
	pthread_mutex_lock(&real_service);
	taken = erx_backend_gate_take(&real_gates, 1, &record, &label, &again);
	pthread_mutex_unlock(&real_service);
	if (again != NULL)
		real_trigger();
	if (taken)
		*(uint64_t *)context = record.pc;
	return (taken);
}

static uint64_t
real_clock(void *context)
{
	(void)context;
	return (now_ns());
}

static const erx_backend_gate_wait_effects_t real_effects = { .receive = real_receive, .take = real_take,
    .clock_ns = real_clock };

static void *
real_waiter(void *unused)
{
	uint64_t expected = 0, round = 0;

	(void)unused;
	while (expected < RACE_ROUNDS) {
		erx_backend_gate_got_t got = ERX_BACKEND_GATE_GOT_NOTHING;
		uint64_t taken = 0;
		const int status = erx_backend_gate_wait(&real_effects, &taken, now_ns() + round++ % 8 * 1000, &got);

		if (status == ERX_ETIMEDOUT) {
			real_timeouts++;
			continue;
		}
		if (status != ERX_OK || got != ERX_BACKEND_GATE_GOT_NOTICE || taken != expected)
			fail("race: a record out of order");
		expected++;
		real_last_take_ns = now_ns();
	}
	real_done = 1;
	return (NULL);
}

/* Posts each round on an entry whose last record was taken, so no post withdraws one. */
static void *
real_poster(void *unused)
{
	(void)unused;
	for (uint64_t round = 0; round < RACE_ROUNDS; round++) {
		erx_backend_gate_entry_t *const entry = &real_entries[round % RACE_ENTRIES];
		const erx_fault_t record = { .kind = ERX_FAULT_MEMORY, .pc = round };
		bool posted;

		for (;;) {
			pthread_mutex_lock(&real_service);
			if (entry->gate == NULL)
				break;
			pthread_mutex_unlock(&real_service);
			sched_yield();
		}
		posted = erx_backend_gate_post(&real_gates, erx_backend_gate_at(&real_gates, 0), entry, &record, 0) != NULL;
		pthread_mutex_unlock(&real_service);
		if (posted)
			real_trigger();
	}
	return (NULL);
}

static void
run_race(void)
{
	const struct timespec tick = { .tv_nsec = 10000000 };
	pthread_t waiter, poster;

	erx_backend_gates_init(&real_gates, &pages);
	if (erx_backend_gate_open(&real_gates, 0) != ERX_OK)
		fail("a gate's opening");
	(void)erx_backend_gate_bind(erx_backend_gate_at(&real_gates, 0), 1);
	real_last_take_ns = now_ns();
	pthread_create(&waiter, NULL, real_waiter, NULL);
	pthread_create(&poster, NULL, real_poster, NULL);
	while (!real_done) {
		/* The last take first: read after the clock, it may be later than the reading. */
		const uint64_t last = real_last_take_ns;

		if (now_ns() - last > RACE_PATIENCE_NS)
			fail("race: lost wake, no record taken");
		(void)nanosleep(&tick, NULL);
	}
	pthread_join(poster, NULL);
	pthread_join(waiter, NULL);
	erx_backend_gates_clear(&real_gates);
	printf("race: %u records, %llu timeouts\n", RACE_ROUNDS, (unsigned long long)real_timeouts);
}

#define DELIVERY_FIRST	UINT64_C(0x1abe1)
#define DELIVERY_SECOND	UINT64_C(0x2abe1)
#define DELIVERY_GROUP	UINT64_C(0x3abe1)

/* One receive's reading of word against the page: what it took and the label it gave. */
static void
delivery_expect(const _Atomic uint64_t *page, uint64_t word, erx_backend_gate_got_t want, uint64_t want_label,
    const char *what)
{
	uint64_t label = 0;

	if (erx_backend_gate_delivery(page, word, &label) != want ||
	    ((want == ERX_BACKEND_GATE_GOT_DELIVERY || want == ERX_BACKEND_GATE_GOT_MESSAGE) && label != want_label))
		fail(what);
}

/*
 * An object bound to one thread at entry 3 fires; that thread receives the word and
 * stops before it reads the page. Meanwhile the object is unbound and another object
 * bound to a second thread at the same entry. The first thread's read gives nothing:
 * the second bind's label is the second thread's alone.
 */
static void
run_delivery(void)
{
	_Atomic uint64_t page[ERX_BACKEND_GATE_PAGE_WORDS] = { 0 };
	const uint64_t first = erx_backend_gate_label_store(page, 3, 1, DELIVERY_FIRST);
	uint64_t second;

	delivery_expect(page, first, ERX_BACKEND_GATE_GOT_DELIVERY, DELIVERY_FIRST, "delivery: a bind's own word");
	delivery_expect(page, ERX_FIASCO_NOTICE_LABEL, ERX_BACKEND_GATE_GOT_NOTICE, 0, "delivery: the notice");
	delivery_expect(page, ERX_BACKEND_PARK_OBJECTS_MAX + 1, ERX_BACKEND_GATE_GOT_NOTHING, 0, "delivery: a stray word");
	delivery_expect(page, 3, ERX_BACKEND_GATE_GOT_NOTHING, 0, "delivery: a group entry's word at a thread");
	(void)erx_backend_gate_label_store(page, 3, 0, 0);
	delivery_expect(page, first, ERX_BACKEND_GATE_GOT_NOTHING, 0, "delivery: a gone bind's word, after its unbind");
	second = erx_backend_gate_label_store(page, 3, 2, DELIVERY_SECOND);
	delivery_expect(page, first, ERX_BACKEND_GATE_GOT_NOTHING, 0,
	    "delivery: misattributed, a gone bind's word read the next bind's label");
	delivery_expect(page, second, ERX_BACKEND_GATE_GOT_DELIVERY, DELIVERY_SECOND, "delivery: the next bind's word");
	(void)erx_backend_gate_label_store(page, 3, 0, 0);
	(void)erx_backend_gate_label_store(page, 3, 0, DELIVERY_GROUP);
	delivery_expect(page, second, ERX_BACKEND_GATE_GOT_NOTHING, 0,
	    "delivery: misattributed, a gone thread bind's word read a group bind's label");
	/* A message gate's word, the sender's rights bits set or not, is its binder's label whatever the page holds. */
	delivery_expect(page, ERX_BACKEND_GATE_MESSAGE_WORD(0), ERX_BACKEND_GATE_GOT_MESSAGE, 0, "delivery: a message gate, label 0");
	delivery_expect(page, ERX_BACKEND_GATE_MESSAGE_WORD(DELIVERY_FIRST) | 3, ERX_BACKEND_GATE_GOT_MESSAGE, DELIVERY_FIRST,
	    "delivery: a message gate, with the rights bits");
	delivery_expect(page, ERX_BACKEND_GATE_MESSAGE_WORD(ERX_FIASCO_GATE_LABEL_END - 1) | 2, ERX_BACKEND_GATE_GOT_MESSAGE,
	    ERX_FIASCO_GATE_LABEL_END - 1, "delivery: a message gate, the widest label");
	delivery_expect(page, (ERX_BACKEND_GATE_GENERATION_END - 1) * ERX_BACKEND_GATE_WORD_STRIDE, ERX_BACKEND_GATE_GOT_NOTHING, 0,
	    "delivery: the last generation's word is no message gate's");
	printf("delivery: %u reads\n", 12u);
}

int
main(int argc, char **argv)
{
	const char *const mode = argc > 1 ? argv[1] : "";

	if (strcmp(mode, "exhaustive") == 0)
		run_exhaustive();
	else if (strcmp(mode, "protocol") == 0)
		run_protocol();
	else if (strcmp(mode, "race") == 0)
		run_race();
	else if (strcmp(mode, "delivery") == 0)
		run_delivery();
	else
		fail("no such mode");
	return (0);
}

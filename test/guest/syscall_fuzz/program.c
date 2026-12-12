/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The system-call fuzz campaign's program (docs/design-fiasco.md, "The system-call fuzz
 * campaign"), loaded from the boot image by test/guest/syscall_fuzz/guest.c in two
 * roles. A fuzz task, started with the address of the run's page, makes its doorbell
 * and the page's number of threads, then every thread at once invokes the calls gen.c
 * draws from the page's seed, its own thread number and its first index, one after
 * another until the root stops the task or a call ends it: this file only maps each
 * drawn call onto Fiasco's invocation and judges from the answer whether it reached its
 * operation. A neighbour task, started with 0, fills its canary, makes service calls of
 * its own through the round and ends with 0 if every one was answered as it should be,
 * or the number of the step that was not, with SYSFUZZ_NEIGHBOUR_CHANGED added if its
 * canary changed.
 */

#include <stdatomic.h>
#include <stdbool.h>
#include <stdint.h>

#include <l4/sys/consts.h>
#include <l4/sys/ipc.h>
#include <l4/sys/types.h>
#include <l4/sys/utcb.h>

#include "erx/abi.h"
#include "liberx/backend/api.h"
#include "liberx/backend/core/handles.h"
#include "liberx/backend/fiasco/log.h"
#include "liberx/backend/fiasco/receive.h"
#include "liberx/backend/fiasco/root_layout.h"
#include "liberx/backend/fiasco/task_start.h"
#include "liberx/backend/fiasco/thread.h"
#include "test/guest/syscall_fuzz/gen.h"
#include "test/guest/syscall_fuzz/ops.h"
#include "test/guest/syscall_fuzz/share.h"

/* Slots past the object space's last, which every lookup refuses, that ANY and EMPTY draw too. */
#define PAST_SLOTS	4096u
/* erXos's call numbers, the labels the root service knows, lie below this (abi/erx_abi.txt). */
#define SERVICE_LABELS	64u
_Static_assert(ERX_FIASCO_CALL_DOMAIN_SPACE_CREATE < SERVICE_LABELS, "the service's calls lie below SERVICE_LABELS");
/* The tag's flags field, which l4_msgtag takes in place (Fiasco's L4_msg_tag, bits 12 to 15). */
#define TAG_FLAGS_SHIFT	12u
/* The message registers a call fills: gen.c's, or the UTCB's fewer. */
#define MRS	(ERX_SYSFUZZ_MRS < L4_UTCB_GENERIC_DATA_SIZE ? ERX_SYSFUZZ_MRS : L4_UTCB_GENERIC_DATA_SIZE)
/* An opcode sits in the first register's low 16 bits (Fiasco's Opcode_mask, thread.cpp:52). */
#define OPCODE_MASK	UINT64_C(0xffff)
/* The neighbour's pause between its service calls, and a fuzz thread's between looks at the start. */
#define NEIGHBOUR_PAUSE_US	1000u
#define START_PAUSE_US		100u
/* A fuzz thread's sleep once its list is done, until the root stops the task. */
#define LIST_DONE_PAUSE_US	100000u
/* A fuzz thread's stack. */
#define STACK_BYTES		(4u * ERX_PAGE_SIZE)

/* Set once every fuzz thread is made: none calls before, so none disturbs the others' making. */
static _Atomic bool started;
/* Each fuzz thread's thread record index plus 1, which the thread writes at its start; 0 until then. */
static _Atomic uint32_t record_of[SYSFUZZ_THREADS_MAX];

/* A fuzz task's exit statuses when it cannot start fuzzing. */
enum {
	FUZZ_NO_DOORBELL = 1,
	FUZZ_LIMITS,
	FUZZ_THREADS,
	FUZZ_SPAWN,
	FUZZ_SEMAPHORES,
};

/* The bounded timeouts a call draws from: none waits longer than a millisecond each way. */
static l4_timeout_t timeouts[4];

static void
timeouts_init(void)
{
	const l4_timeout_s ms = l4_timeout_from_us(1000);

	timeouts[0] = L4_IPC_BOTH_TIMEOUT_0;
	timeouts[1] = l4_timeout(L4_IPC_TIMEOUT_0, ms);
	timeouts[2] = l4_timeout(ms, L4_IPC_TIMEOUT_0);
	timeouts[3] = l4_timeout(ms, ms);
}

/*
 * The slots of each surface in this task's object space: every slot index and some past
 * the last; the doorbell's IRQ slot; the fuzz threads' semaphores; the request gate;
 * the thread slots and those past the last, which nothing places in a task (docs/
 * design-fiasco.md, "Who holds what"); and, for the forms that keep a reply
 * capability, any slot of the space. Every surface leaves out the task's own locks'
 * semaphores (lock.h), the limits' reserved run: a stray up, down or reply capability
 * there would break only this task's thread, umtx or park lock.
 */
static erx_sysfuzz_range_t range_any[] = { { 0, ERX_FIASCO_OBJ_SPACE_SLOTS + PAST_SLOTS } };
static erx_sysfuzz_range_t range_irq[1];
/* Thread 0's semaphore, then the other fuzz threads', placed once their records' indices are known. */
static erx_sysfuzz_range_t range_semaphore[2];
static const erx_sysfuzz_range_t range_gate[] = { { L4_BASE_PAGER_CAP >> L4_CAP_SHIFT, 1 } };
static const erx_sysfuzz_range_t range_empty[] = {
	{ ERX_FIASCO_SLOT_FIRST + ERX_FIASCO_TASK_THREADS, ERX_FIASCO_TASK_THREADS },
	{ ERX_FIASCO_OBJ_SPACE_SLOTS, PAST_SLOTS },
};
static const erx_sysfuzz_range_t range_wait[] = { { 0, ERX_FIASCO_OBJ_SPACE_SLOTS } };

#define RANGES(array)	.ranges = (array), .range_count = COUNT(array)

static erx_sysfuzz_limits_t limits = {
	.surface = {
		[ERX_SYSFUZZ_ANY] = { RANGES(range_any), .ops = COUNT(ops_any) },
		[ERX_SYSFUZZ_IRQ] = { RANGES(range_irq), .ops = COUNT(ops_irq) },
		[ERX_SYSFUZZ_SEMAPHORE] = { RANGES(range_semaphore), .ops = COUNT(ops_semaphore) },
		[ERX_SYSFUZZ_GATE] = { RANGES(range_gate), .ops = COUNT(ops_gate) },
		[ERX_SYSFUZZ_EMPTY] = { RANGES(range_empty), .ops = COUNT(ops_empty) },
		[ERX_SYSFUZZ_WAIT] = { RANGES(range_wait), .ops = COUNT(ops_wait) },
		[ERX_SYSFUZZ_SELF] = { .ops = COUNT(ops_self) },
	},
	.reserved = { ERX_FIASCO_TASK_LOCK_SLOT_BASE, ERX_FIASCO_TASK_LOCKS },
	.words_max = 63,	/* the tag's 6-bit counts */
	.items_max = 63,
	.timeouts = COUNT(timeouts),
	.labels = SERVICE_LABELS,
};

/*
 * The send-phase errors that leave the partner untouched, Fiasco's L4_error codes
 * (l4_error.cpp:9-24, whose low bit is the phase, 0 for the send): a send timeout, no
 * object in the slot, and a send cancelled or aborted. Any other send-phase error, an
 * overflow or a failed map, met the partner during the transfer.
 */
#define SEND_TIMEOUT	2u
#define NOT_EXISTENT	4u
#define SEND_CANCELED	6u
#define SEND_ABORTED	14u

/*
 * Whether the answer shows the call reached its operation. An empty slot is reached
 * when Fiasco refuses it as one. The open wait and the reply forms are reached by any
 * answer: the kernel has handled the form, a reply with no caller to take it included.
 * Any other surface is reached unless the send never met its partner, and ANY also by
 * an empty slot's refusal; an operation of a fixed opcode also needs a word to carry it,
 * since Fiasco refuses a tag without one before it reads the opcode (irq.cpp:312-317).
 */
static bool
reached(const erx_sysfuzz_call_t *call, const operation_t *op, l4_msgtag_t answer, l4_utcb_t *utcb)
{
	l4_umword_t error;

	if (op->opcode != DRAWN && call->words == 0)
		return (false);
	if (!l4_msgtag_has_error(answer))
		return (call->surface != ERX_SYSFUZZ_EMPTY);
	error = l4_ipc_error(answer, utcb);
	switch (call->surface) {
	case ERX_SYSFUZZ_EMPTY:
		return (error == NOT_EXISTENT);
	case ERX_SYSFUZZ_WAIT:
		return (true);
	case ERX_SYSFUZZ_ANY:
		return (error != SEND_TIMEOUT && error != SEND_CANCELED && error != SEND_ABORTED);
	default:
		return (error != SEND_TIMEOUT && error != NOT_EXISTENT && error != SEND_CANCELED && error != SEND_ABORTED);
	}
}

/*
 * Makes the call through utcb and judges its answer. utcb is the one the calling thread
 * had at its start: a call on itself may move the register l4_utcb reads
 * (Set_tpidruro_arm), so every call goes through the one taken then.
 */
static bool
invoke(const erx_sysfuzz_call_t *call, l4_utcb_t *utcb)
{
	l4_msg_regs_t *const mr = l4_utcb_mr_u(utcb);
	const operation_t *const op = &surface_ops[call->surface].ops[call->op];
	const l4_cap_idx_t slot = call->surface == ERX_SYSFUZZ_SELF ? L4_INVALID_CAP : (l4_cap_idx_t)call->slot << L4_CAP_SHIFT;
	const long label = op->label != DRAWN ? op->label : (long)call->label;
	const l4_msgtag_t tag = l4_msgtag(label, call->words, call->items, call->flags << TAG_FLAGS_SHIFT);
	const l4_timeout_t timeout = timeouts[call->timeout];
	l4_umword_t received;
	l4_msgtag_t answer;

	for (uint32_t i = 0; i < MRS; i++)
		mr->mr[i] = call->mr[i];
	if (op->opcode != DRAWN)
		mr->mr[0] = (call->mr[0] & ~OPCODE_MASK) | (uint64_t)op->opcode;
	/* No receive buffers: nothing an answer carries is mapped into this task. */
	erx_fiasco_window_close(utcb);
	switch (op->form) {
	case FORM_SEND:
		answer = l4_ipc_send(slot, utcb, tag, timeout);
		break;
	case FORM_CALL:
		answer = l4_ipc_call(slot, utcb, tag, timeout);
		break;
	case FORM_WAIT:
		answer = l4_ipc_wait(utcb, &received, timeout);
		break;
	case FORM_REPLY_WAIT:
		answer = l4_ipc_reply_and_wait(utcb, tag, &received, timeout);
		break;
	case FORM_WAIT_EXT:
		answer = l4_ipc_wait_ext(slot, utcb, &received, timeout);
		break;
	default:
		answer = l4_ipc_reply_and_wait_ext(slot, utcb, tag, &received, timeout);
		break;
	}
	return (reached(call, op, answer, utcb));
}

/* The run's page, as the root mapped it. */
static volatile sysfuzz_page_t *page;

/*
 * Fuzz thread thread: once every thread is made, makes its list's calls from its lane's
 * first on, until the root stops the task or a call ends it; past the list's last call
 * it sleeps until the root stops the task. Every thread adds to the one reach table, so
 * each count is an atomic add. The runs are the root's, read once here, and bounded by
 * the page's table.
 */
static _Noreturn void
lane(uint64_t thread)
{
	volatile sysfuzz_lane_t *const mine = &page->lane[thread];
	const uint64_t seed = page->seed;
	const uint32_t runs_first = mine->runs_first, runs = mine->runs;
	uint64_t number = 0, skip = mine->first;
	l4_utcb_t *const utcb = l4_utcb();
	erx_sysfuzz_call_t call;

	if (thread != 0)
		atomic_store_explicit(&record_of[thread], erx_fiasco_thread_self()->index + 1, memory_order_release);
	while (!atomic_load_explicit(&started, memory_order_acquire))
		erx_fiasco_test_ipc_sleep_us(START_PAUSE_US);
	for (uint32_t run = runs_first; run < SYSFUZZ_RUNS_MAX && run - runs_first < runs; run++) {
		const uint64_t first = page->runs[run].first, count = page->runs[run].count;
		const uint64_t from = skip < count ? skip : count;

		skip -= from;
		number += from;
		for (uint64_t offset = from; offset < count; offset++, number++) {
			erx_sysfuzz_draw(&limits, seed, (uint32_t)thread, first + offset, &call);
			mine->pending.number = number;
			mine->pending.surface = call.surface;
			mine->pending.op = call.op;
			if (invoke(&call, utcb))
				__atomic_fetch_add((uint64_t *)(uintptr_t)&page->reach.count[call.surface][call.op], 1,
				    __ATOMIC_RELAXED);
		}
	}
	for (;;)
		erx_fiasco_test_ipc_sleep_us(LIST_DONE_PAUSE_US);
}

/*
 * Fuzz thread thread, on a committed stack of its own, on CPU thread if that CPU exists,
 * so that on many CPUs the threads run at the same time; a CPU that does not exist leaves
 * the thread where the kernel puts it.
 */
static bool
thread_spawn(uint64_t thread)
{
	erx_fiasco_start_t start = { 0 };
	const uint64_t *const words = (const uint64_t *)(const void *)&start;
	erx_utcb_t *const self = erx_utcb_self();
	uint64_t stack, handle;

	if (erx_vm_reserve(ERX_CAP_SELF, 0, STACK_BYTES, 0, &stack) != ERX_OK || erx_vm_commit(ERX_CAP_SELF, stack, STACK_BYTES) != ERX_OK)
		return (false);
	start.regs.gpr[0] = thread;
	start.regs.sp = stack + STACK_BYTES;
	start.regs.pc = (uint64_t)(uintptr_t)lane;
	for (size_t word = 0; word < sizeof(start) / sizeof(uint64_t); word++)
		atomic_store_explicit(&self->mr[word], words[word], memory_order_relaxed);
	if (erx_thread_create(ERX_CAP_SELF, ERX_CAP_SELF, 0, ERX_THREAD_CLASS_WORKER, &handle) != ERX_OK)
		return (false);
	(void)erx_thread_set_affinity(handle, UINT64_C(1) << (thread % 64));
	return (erx_thread_start(handle) == ERX_OK);
}

/*
 * The semaphore surface: the fuzz threads' own semaphores, whose slots follow their
 * thread records' indices. liberx's own threads (the reaper and the dispatcher) take
 * indices too, so thread 0's is one range and the spawned threads', which take
 * consecutive indices, another. Waits for every spawned thread to write its index.
 */
static bool
semaphores_place(uint64_t threads)
{
	uint32_t record[SYSFUZZ_THREADS_MAX];

	for (uint64_t thread = 0; thread < threads; thread++) {
		while ((record[thread] = atomic_load_explicit(&record_of[thread], memory_order_acquire)) == 0)
			erx_fiasco_test_ipc_sleep_us(START_PAUSE_US);
		if (thread > 1 && record[thread] != record[thread - 1] + 1)
			return (false);
	}
	range_semaphore[0] = (erx_sysfuzz_range_t){ ERX_FIASCO_SLOT_FIRST + record[0] - 1, 1 };
	range_semaphore[1] = (erx_sysfuzz_range_t){ ERX_FIASCO_SLOT_FIRST + record[threads > 1 ? 1 : 0] - 1, (uint32_t)threads - 1 };
	limits.surface[ERX_SYSFUZZ_SEMAPHORE].range_count = threads > 1 ? 2 : 1;
	return (true);
}

/*
 * A fuzz task: its doorbell and its threads, the first of them this one, then the limits
 * its threads draw within; then every thread calls at once.
 */
static int64_t
fuzz(volatile sysfuzz_page_t *run_page)
{
	uint64_t doorbell, threads;

	page = run_page;
	threads = page->threads;
	if (threads < 1 || threads > SYSFUZZ_THREADS_MAX)
		return (FUZZ_THREADS);
	if (erx_irq_create(ERX_CAP_SELF, 0, ERX_IRQ_SOFT, 0, &doorbell, NULL) != ERX_OK)
		return (FUZZ_NO_DOORBELL);
	range_irq[0] = (erx_sysfuzz_range_t){ ERX_FIASCO_IRQ_SLOT_BASE + ERX_BACKEND_HANDLE_NUMBER(doorbell) - 1, 1 };
	atomic_store_explicit(&record_of[0], erx_fiasco_thread_self()->index + 1, memory_order_release);
	for (uint64_t thread = 1; thread < threads; thread++)
		if (!thread_spawn(thread))
			return (FUZZ_SPAWN);
	if (!semaphores_place(threads))
		return (FUZZ_SEMAPHORES);
	timeouts_init();
	if (!erx_sysfuzz_limits_valid(&limits))
		return (FUZZ_LIMITS);
	atomic_store_explicit(&started, true, memory_order_release);
	lane(0);
}

/* Through the round, a doorbell made, rung and destroyed, each answered by the root's service: 0, or the step that went wrong. */
static int64_t
neighbour_calls(void)
{
	/* Past the round's last fuzz task, which the root stops at most SYSFUZZ_TASK_MS after the round's end. */
	const uint64_t end = erx_fiasco_clock_ns() + (uint64_t)(SYSFUZZ_ROUND_MS + SYSFUZZ_TASK_MS) * 1000000u;
	uint64_t doorbell;

	do {
		if (erx_irq_create(ERX_CAP_SELF, 0, ERX_IRQ_SOFT, 0, &doorbell, NULL) != ERX_OK)
			return (SYSFUZZ_NEIGHBOUR_CREATE);
		if (erx_irq_trigger(doorbell) != ERX_OK)
			return (SYSFUZZ_NEIGHBOUR_TRIGGER);
		if (erx_object_destroy(doorbell) != ERX_OK)
			return (SYSFUZZ_NEIGHBOUR_DESTROY);
		erx_fiasco_test_ipc_sleep_us(NEIGHBOUR_PAUSE_US);
	} while (erx_fiasco_clock_ns() < end);
	return (0);
}

/*
 * The neighbour: its canary, committed memory of its own, filled before its calls and
 * checked after them. Its status is its calls' with SYSFUZZ_NEIGHBOUR_CHANGED added if
 * the canary changed; a canary it cannot commit is SYSFUZZ_NEIGHBOUR_NO_CANARY.
 */
static int64_t
neighbour(void)
{
	const uint64_t size = SYSFUZZ_CANARY_PAGES * ERX_PAGE_SIZE;
	volatile uint64_t *canary;
	uint64_t addr;
	int64_t status;

	if (erx_vm_reserve(ERX_CAP_SELF, 0, size, 0, &addr) != ERX_OK || erx_vm_commit(ERX_CAP_SELF, addr, size) != ERX_OK)
		return (SYSFUZZ_NEIGHBOUR_NO_CANARY);
	canary = (volatile uint64_t *)(uintptr_t)addr;
	sysfuzz_canary_fill(canary, SYSFUZZ_NEIGHBOUR_KEY);
	status = neighbour_calls();
	return (sysfuzz_canary_kept(canary, SYSFUZZ_NEIGHBOUR_KEY) ? status : status + SYSFUZZ_NEIGHBOUR_CHANGED);
}

int64_t
erx_task_main(const uint64_t args[ERX_FIASCO_START_ARGS])
{
	if (args[0] == SYSFUZZ_NEIGHBOUR)
		return (neighbour());
	return (fuzz((volatile sysfuzz_page_t *)(uintptr_t)args[0]));
}

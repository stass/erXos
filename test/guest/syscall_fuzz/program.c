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
#include "test/guest/syscall_fuzz/call.h"
#include "test/guest/syscall_fuzz/gen.h"
#include "test/guest/syscall_fuzz/limits.h"
#include "test/guest/syscall_fuzz/ops.h"
#include "test/guest/syscall_fuzz/share.h"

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
 * The fuzz threads' thread records' indices plus 1 into record, which limits_place takes:
 * waits for every spawned thread to write its own, and refuses spawned threads whose
 * indices are not consecutive.
 */
static bool
records_wait(uint64_t threads, uint32_t record[])
{
	for (uint64_t thread = 0; thread < threads; thread++) {
		while ((record[thread] = atomic_load_explicit(&record_of[thread], memory_order_acquire)) == 0)
			erx_fiasco_test_ipc_sleep_us(START_PAUSE_US);
		if (thread > 1 && record[thread] != record[thread - 1] + 1)
			return (false);
	}
	return (true);
}

/*
 * A fuzz task: its doorbell and its threads, the first of them this one, then the limits
 * its threads draw within; then every thread calls at once.
 */
static int64_t
fuzz(volatile sysfuzz_page_t *run_page)
{
	uint32_t record[SYSFUZZ_THREADS_MAX];
	uint64_t doorbell, threads;

	page = run_page;
	threads = page->threads;
	if (threads < 1 || threads > SYSFUZZ_THREADS_MAX)
		return (FUZZ_THREADS);
	if (erx_irq_create(ERX_CAP_SELF, 0, ERX_IRQ_SOFT, 0, &doorbell, NULL) != ERX_OK)
		return (FUZZ_NO_DOORBELL);
	atomic_store_explicit(&record_of[0], erx_fiasco_thread_self()->index + 1, memory_order_release);
	for (uint64_t thread = 1; thread < threads; thread++)
		if (!thread_spawn(thread))
			return (FUZZ_SPAWN);
	if (!records_wait(threads, record))
		return (FUZZ_SEMAPHORES);
	limits_place((uint32_t)ERX_BACKEND_HANDLE_NUMBER(doorbell), record, threads);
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

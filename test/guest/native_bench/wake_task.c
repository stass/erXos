/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The wake benchmark's ringing task, loaded from the boot image by wake.c: the A of
 * trigger-take across CPUs, from a space that is not the root's. Its argument is the
 * address of the page the root mapped into it (wake.h). For each ring it waits for the
 * root's go, stamps and rings the doorbell it was passed, and publishes the stamp. Its
 * status is 0, STATUS_AFFINITY when it could not move to the page's CPU, STATUS_STUCK
 * when the root stopped answering, or STATUS_REFUSED at a ring that failed.
 */

#include <stdatomic.h>
#include <stdint.h>

#include "erx/abi.h"
#include "liberx/backend/api.h"
#include "liberx/backend/fiasco/log.h"
#include "liberx/backend/fiasco/task_start.h"
#include "liberx/backend/fiasco/thread.h"
#include "test/guest/native_bench/bench_root.h"
#include "test/guest/native_bench/wake.h"

#define STATUS_AFFINITY	1
#define STATUS_STUCK	2
#define STATUS_REFUSED	3
#define POLL_US		UINT64_C(100)

/* Waits, blocking between looks, for the root's go to reach number, at most the root's own patience. */
static int64_t
await_go(wake_page_t *page, uint32_t number)
{
	const uint64_t until = erx_fiasco_clock_ns() + PATIENCE_NS;

	while (atomic_load_explicit(&page->go, memory_order_acquire) != number) {
		if (erx_fiasco_clock_ns() > until)
			return (STATUS_STUCK);
		erx_fiasco_test_ipc_sleep_us(POLL_US);
	}
	return (0);
}

int64_t
erx_task_main(const uint64_t args[ERX_FIASCO_START_ARGS])
{
	wake_page_t *const page = (wake_page_t *)(uintptr_t)args[0];
	int64_t status;
	int rang;

	if (erx_thread_set_affinity(erx_fiasco_thread_handle(erx_fiasco_thread_self()->index),
	    UINT64_C(1) << page->cpu) != ERX_OK)
		return (STATUS_AFFINITY);
	for (uint32_t number = page->first; number - page->first < page->rings; number++) {
		status = await_go(page, number);
		if (status != 0)
			return (status);
		atomic_store_explicit(&page->stamp, erx_fiasco_counter(), memory_order_relaxed);
		rang = wake_ring(page->bell);
		atomic_store_explicit(&page->status, rang, memory_order_relaxed);
		atomic_store_explicit(&page->rung, number, memory_order_release);
		if (rang != ERX_OK)
			return (STATUS_REFUSED);
	}
	return (0);
}

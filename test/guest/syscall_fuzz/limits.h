/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

#ifndef ERX_SYSFUZZ_LIMITS_H
#define ERX_SYSFUZZ_LIMITS_H

#include <stdint.h>

#include <l4/sys/consts.h>

#include "erx/abi.h"
#include "liberx/backend/fiasco/root_layout.h"
#include "test/guest/syscall_fuzz/gen.h"
#include "test/guest/syscall_fuzz/ops.h"

/*
 * A fuzz task's limits (gen.h): what, with gen.c, decides every call a seed, a thread and
 * an index draw. This file, gen.c, gen.h, ops.h and call.h, which makes each drawn call,
 * are the draw's sources, whose hash a corpus record keeps and its replay must match
 * (tools/lib/erx/native_syscall_fuzz.rb, NativeSyscallFuzz.draw); the constants they take
 * from erx/abi.h and root_layout.h are not hashed.
 * Included by program.c alone.
 */

/* Slots past the object space's last, which every lookup refuses, that ANY and EMPTY draw too. */
#define PAST_SLOTS	4096u
/* erXos's call numbers, the labels the root service knows, lie below this (abi/erx_abi.txt). */
#define SERVICE_LABELS	64u
_Static_assert(ERX_FIASCO_CALL_DOMAIN_SPACE_CREATE < SERVICE_LABELS, "the service's calls lie below SERVICE_LABELS");
/* The bounded timeouts a call draws from, call.h's table. */
#define SYSFUZZ_TIMEOUTS	4u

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
	.timeouts = SYSFUZZ_TIMEOUTS,
	.labels = SERVICE_LABELS,
};

/*
 * Places the slots only the running task knows: the doorbell's IRQ slot, from its handle's
 * number, and the semaphores, whose slots follow the fuzz threads' thread records'
 * indices plus 1, record[0] to record[threads - 1]. liberx's own threads (the reaper and
 * the dispatcher) take indices too, so thread 0's is one range and the spawned threads',
 * which take consecutive indices, another.
 */
static void
limits_place(uint32_t doorbell, const uint32_t record[], uint64_t threads)
{
	range_irq[0] = (erx_sysfuzz_range_t){ ERX_FIASCO_IRQ_SLOT_BASE + doorbell - 1, 1 };
	range_semaphore[0] = (erx_sysfuzz_range_t){ ERX_FIASCO_SLOT_FIRST + record[0] - 1, 1 };
	range_semaphore[1] = (erx_sysfuzz_range_t){ ERX_FIASCO_SLOT_FIRST + record[threads > 1 ? 1 : 0] - 1, (uint32_t)threads - 1 };
	limits.surface[ERX_SYSFUZZ_SEMAPHORE].range_count = threads > 1 ? 2 : 1;
}

#endif /* ERX_SYSFUZZ_LIMITS_H */

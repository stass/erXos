/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

#ifndef ERX_FIASCO_LOCK_H
#define ERX_FIASCO_LOCK_H

#include <stdatomic.h>
#include <stdint.h>

#include <l4/sys/semaphore.h>

#include "liberx/backend/fiasco/root_layout.h"
#include "liberx/backend/fiasco/thread.h"

/*
 * A backend lock (docs/design-fiasco.md, "Locks"): a word that counts the holder and
 * the threads committed to waiting, so 0 is free, 1 held and every unit past 1 a waiter,
 * and a Fiasco semaphore those waiters block on. A thread that finds the lock held gives
 * its CPU up until an unlock hands it the lock, so a waiter above the holder's priority
 * on its CPU lets the holder run on to its unlock. None is held across a Fiasco call or
 * a request, and no thread holds two.
 *
 * Each lock has its own semaphore, which only its lock and unlock touch: every up then
 * matches one addition that found the lock held, so a credit waits only for the waiter
 * it was made for, and no down takes a credit made for another lock.
 */
typedef struct erx_fiasco_lock {
	_Atomic uint32_t	count;
	uint64_t		semaphore;	/* its semaphore's capability */
} erx_fiasco_lock_t;

/*
 * A task's locks, whose semaphores the root makes with the task at fixed slots of its
 * object space, the root's included (root_layout.h, ERX_FIASCO_TASK_LOCK_CAP).
 */
typedef enum erx_fiasco_task_lock {
	ERX_FIASCO_LOCK_THREAD,		/* thread.c: the records' free states, the reaper's list */
	ERX_FIASCO_LOCK_UMTX,		/* umtx.c: the umtx table */
	ERX_FIASCO_LOCK_PARK,		/* park.c: the home group's epochs and lists */
	ERX_FIASCO_LOCK_TASK_COUNT
} erx_fiasco_task_lock_t;
_Static_assert(ERX_FIASCO_LOCK_TASK_COUNT == ERX_FIASCO_TASK_LOCKS,
    "the ABI's fiasco_task_locks counts the task locks liberx names");

/* A free lock over the semaphore whose capability is cap, a constant. */
#define ERX_FIASCO_LOCK_INIT(cap)	{ .count = 0, .semaphore = (cap) }
/* One of a task's locks, free. */
#define ERX_FIASCO_TASK_LOCK_INIT(lock)	ERX_FIASCO_LOCK_INIT(ERX_FIASCO_TASK_LOCK_CAP(lock))

/*
 * Taken at once when the word was 0; otherwise one down, which returns when an unlock
 * hands the lock over. erx_fiasco_semaphore_down retries a down the root's pause
 * cancelled: the cancel either took nothing or reports the credit it raced as taken, so
 * the retry neither loses nor doubles one. The hand-over's ordering is Fiasco's: the up
 * and the down both run under the semaphore's queue lock (semaphore.cpp:48-67,161-184),
 * which orders the previous holder's writes before this holder's reads. The fence only
 * says so to the compiler; it pairs with no atomic of the lock's.
 */
static inline void
erx_fiasco_lock(erx_fiasco_lock_t *lock)
{
	if (atomic_fetch_add_explicit(&lock->count, 1, memory_order_acquire) == 0)
		return;
	(void)erx_fiasco_semaphore_down(lock->semaphore, ERX_FIASCO_UMTX_FOREVER);
	atomic_thread_fence(memory_order_acquire);
}

/* A word above 1 is a waiter, or one about to down, so the unlock hands it the lock. */
static inline void
erx_fiasco_unlock(erx_fiasco_lock_t *lock)
{
	if (atomic_fetch_sub_explicit(&lock->count, 1, memory_order_release) != 1)
		(void)l4_semaphore_up((l4_cap_idx_t)lock->semaphore);
}

#endif /* ERX_FIASCO_LOCK_H */

/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * A backend lock held at the base level and wanted at the ceiling on the same CPU
 * (docs/design-fiasco.md, "Locks", "Locks and priorities"; tools/lib/erx/native_lock.rb).
 * The holder, at the root band's base, takes the lock and spins until the waiter has
 * tried it. The waiter, raised to the band's ceiling on the holder's CPU, then wants
 * the lock: it must give the CPU up so that the holder runs on to its unlock. A
 * watcher above both is the case's deadline: once the waiter tries, it allows the
 * waiter a window to take the lock, and if the window ends first it reports the
 * waiter as stuck and drops it to the base, where it and the holder share the CPU, so
 * the case ends and the run reports it rather than hanging.
 *
 * No thread above the base takes any backend lock but the one under test, since a
 * base-level thread may hold one when it is preempted: the threads signal each other
 * through words they poll between kernel sleeps that take no lock, never through a
 * umtx, whose table has a backend lock of its own. Every thread runs on CPU 0, so the
 * case means the same at any CPU count.
 */

#include <stdatomic.h>
#include <stdbool.h>
#include <stdint.h>

#include "erx/abi.h"
#include "liberx/backend/fiasco/band.h"
#include "liberx/backend/fiasco/console.h"
#include "liberx/backend/fiasco/lock.h"
#include "liberx/backend/fiasco/log.h"
#include "liberx/backend/fiasco/service.h"
#include "liberx/backend/fiasco/thread.h"

#define NS_PER_MS	UINT64_C(1000000)
#define POLL_US		UINT64_C(1000)
#define STACK_BYTES	16384u
#define CPU0		UINT64_C(1)
/* A holder that can run needs one slice to see the waiter and unlock; the window allows many. */
#define WINDOW_NS	(UINT64_C(2000) * NS_PER_MS)
#define PATIENCE_NS	(UINT64_C(60000) * NS_PER_MS)

void erx_fiasco_root_main(void);

enum thread_role { ROLE_WATCHER, ROLE_HOLDER, ROLE_WAITER, ROLES };

static _Alignas(16) uint8_t stacks[ROLES][STACK_BYTES];

/* The lock under test. */
static erx_fiasco_lock_t lock;

/* Each word goes from 0 to 1 once. */
static _Atomic uint32_t watcher_ready;
static _Atomic uint32_t holder_holds;
static _Atomic uint32_t waiter_trying;
static _Atomic uint32_t waiter_took;
static _Atomic uint32_t waiter_stuck;
static _Atomic uint32_t case_done;
/* A level the case needs was refused, so the case tested nothing. */
static _Atomic uint32_t level_refused;
/* Written before waiter_trying, and read only after it. */
static _Atomic uint32_t waiter_index;

static void
say(const char *text)
{
	size_t length = 0;

	while (text[length] != '\0')
		length++;
	erx_fiasco_console_write(text, length);
}

static void
set(_Atomic uint32_t *word)
{
	atomic_store_explicit(word, 1, memory_order_release);
}

static bool
is_set(_Atomic uint32_t *word)
{
	return (atomic_load_explicit(word, memory_order_acquire) != 0);
}

/* Polls until *word is set or the deadline passes, sleeping in the kernel between looks. */
static bool
poll_until(_Atomic uint32_t *word, uint64_t deadline)
{
	while (!is_set(word)) {
		if (erx_fiasco_clock_ns() >= deadline)
			return (false);
		erx_fiasco_test_ipc_sleep_us(POLL_US);
	}
	return (true);
}

static bool
poll_patiently(_Atomic uint32_t *word)
{
	return (poll_until(word, erx_fiasco_clock_ns() + PATIENCE_NS));
}

static uint32_t
self_index(void)
{
	return (erx_fiasco_thread_self()->index);
}

static uint32_t
base_level(void)
{
	return (erx_fiasco_band_levels(ERX_FIASCO_BAND_ROOT).base);
}

static uint32_t
ceiling_level(void)
{
	return (erx_fiasco_band_levels(ERX_FIASCO_BAND_ROOT).ceiling);
}

/* Moves a root thread to a level on CPU 0. */
static bool
move(uint32_t index, uint32_t level)
{
	return (erx_fiasco_test_thread_priority(index, level, CPU0) == ERX_OK);
}

/* Above the ceiling, so its window's end preempts a waiter that never gives the CPU up. */
static void
watcher(uint64_t arg)
{
	(void)arg;
	if (!move(self_index(), ceiling_level() + 1))
		set(&level_refused);
	set(&watcher_ready);
	if (is_set(&level_refused) || !poll_patiently(&waiter_trying))
		erx_thread_exit();
	if (!poll_until(&waiter_took, erx_fiasco_clock_ns() + WINDOW_NS)) {
		set(&waiter_stuck);
		(void)move(atomic_load_explicit(&waiter_index, memory_order_relaxed), base_level());
	}
	(void)move(self_index(), base_level());
	if (poll_patiently(&waiter_took))
		set(&case_done);
	erx_thread_exit();
}

/* At the base: holds the lock until the waiter has tried it. */
static void
holder(uint64_t arg)
{
	(void)arg;
	erx_fiasco_lock(&lock);
	set(&holder_holds);
	while (!is_set(&waiter_trying))
		continue;
	erx_fiasco_unlock(&lock);
	erx_thread_exit();
}

/* At the ceiling on the holder's CPU: wants the lock the holder holds. */
static void
waiter(uint64_t arg)
{
	(void)arg;
	atomic_store_explicit(&waiter_index, self_index(), memory_order_relaxed);
	if (!move(self_index(), ceiling_level()))
		set(&level_refused);
	set(&waiter_trying);
	erx_fiasco_lock(&lock);
	set(&waiter_took);
	erx_fiasco_unlock(&lock);
	/* Back to the base before the exit, which takes the backend's thread lock. */
	(void)move(self_index(), base_level());
	erx_thread_exit();
}

/* A thread of the root on its own stack and CPU 0, started. */
static bool
start(enum thread_role role, void (*entry)(uint64_t))
{
	erx_fiasco_start_t start = { 0 };
	const uint64_t *const words = (const uint64_t *)(const void *)&start;
	erx_utcb_t *const utcb = erx_utcb_self();
	uint64_t thread;

	start.regs.sp = (uint64_t)(uintptr_t)(stacks[role] + STACK_BYTES);
	start.regs.pc = (uint64_t)(uintptr_t)entry;
	for (size_t word = 0; word < sizeof(start) / sizeof(uint64_t); word++)
		atomic_store_explicit(&utcb->mr[word], words[word], memory_order_relaxed);
	return (erx_thread_create(ERX_CAP_SELF, ERX_CAP_SELF, 0, ERX_THREAD_CLASS_WORKER, &thread) == ERX_OK &&
	    erx_thread_set_affinity(thread, CPU0) == ERX_OK && erx_thread_start(thread) == ERX_OK);
}

/* One stage of the case: false, with the stage named, if it did not happen. */
static bool
stage(bool happened, const char *what)
{
	if (!happened) {
		say("erx: lock: ");
		say(what);
		say("\n");
	}
	return (happened);
}

/* The waiter starts only once the watcher is above the ceiling and the holder holds. */
static bool
case_ceiling_over_base(void)
{
	if (!stage(start(ROLE_WATCHER, watcher), "the watcher did not start") ||
	    !stage(poll_patiently(&watcher_ready), "the watcher did not get ready") ||
	    !stage(!is_set(&level_refused), "the watcher's level was refused") ||
	    !stage(start(ROLE_HOLDER, holder), "the holder did not start") ||
	    !stage(poll_patiently(&holder_holds), "the holder did not take the lock") ||
	    !stage(start(ROLE_WAITER, waiter), "the waiter did not start") ||
	    !stage(poll_patiently(&case_done), "the waiter did not take the lock in the run's patience"))
		return (false);
	return (stage(!is_set(&level_refused), "the waiter's level was refused, so nothing was tested") &&
	    stage(!is_set(&waiter_stuck), "the waiter at the ceiling did not take the lock within the window"));
}

void
erx_fiasco_root_main(void)
{
	const char *reason = erx_fiasco_root_up(NULL, 0, 0, NULL, ERX_ENTROPY_GOES_ON, NULL);

	if (reason != NULL) {
		say(reason);
		erx_fiasco_end(ERX_FIASCO_END_ASKED_OFF, NULL);
	}
	say("erx: lock: service up\n");
	say(case_ceiling_over_base() ? "erx: lock: ceiling_over_base ok\n" : "erx: lock: ceiling_over_base FAILED\n");
	say("erx: lock: done\n");
	erx_fiasco_end(ERX_FIASCO_END_ASKED_OFF, NULL);
}

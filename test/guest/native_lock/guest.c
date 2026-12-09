/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * A backend lock under the root's threads (docs/design-fiasco.md, "Locks", "Locks and
 * priorities", and the verification rows "blocking lock" and "A backend lock across
 * CPUs"; tools/lib/erx/native_lock.rb). Three cases share one lock, whose semaphore is
 * the first thread's: that thread waits only in kernel sleeps, so only the lock's lock
 * and unlock touch the semaphore. cancelled_down cancels what the waiter is blocked in
 * once it has had SETTLE_US to reach its down, and the seed that drops the retry shows the
 * cancel lands there. After each case the lock must be quiet: its word 0 and
 * a zero-timeout down on its semaphore timing out, so no unlock left a credit behind.
 *
 * ceiling_over_base: a holder at the root band's base takes the lock and spins until the
 * waiter has tried it; the waiter, raised to the band's ceiling on the holder's CPU, then
 * wants it, and must give the CPU up so the holder runs on to its unlock. A watcher above
 * both is the case's deadline: it allows the waiter a window to take the lock, and if the
 * window ends first it reports the waiter stuck and drops it to the base, where it and
 * the holder share the CPU, so the run reports rather than hangs.
 *
 * across_cpus: two threads at the base, on CPUs 0 and 1 where there are two, each take
 * and release the lock 100,000 times and add to a counter only the lock guards; for the
 * last tenth a thread at the ceiling on CPU 0 contends too. The counter must end at
 * 200,000.
 *
 * cancelled_down: a waiter blocks on the lock a holder holds, and its down is cancelled
 * as the root's pause cancels one; the waiter must not take the lock until the holder's
 * unlock.
 *
 * No thread above the base takes any backend lock but the one under test, since a
 * base-level thread may hold one when it is preempted: the threads signal each other
 * through words they poll between kernel sleeps that take no lock, never through a umtx,
 * whose table has a backend lock of its own.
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
/* A holder that can run needs one slice to see the waiter and unlock; the window allows many. */
#define WINDOW_NS	(UINT64_C(2000) * NS_PER_MS)
#define PATIENCE_NS	(UINT64_C(60000) * NS_PER_MS)
/* Long enough for a thread that was ready to have reached its down and blocked. */
#define SETTLE_US	UINT64_C(20000)
#define ROUNDS		100000u
/* The ceiling thread's pause between its takes, so the base threads on its CPU run. */
#define CONTEND_US	UINT64_C(100)

void erx_fiasco_root_main(void);

enum thread_role { ROLE_WATCHER, ROLE_HOLDER, ROLE_WAITER, ROLE_FIRST, ROLE_SECOND, ROLE_CONTENDER, ROLES };

static _Alignas(16) uint8_t stacks[ROLES][STACK_BYTES];

/* The lock under test; root_main names its semaphore before any thread starts. */
static erx_fiasco_lock_t lock;

/* Each word goes from 0 to 1 once in a case; case_cancelled_down clears those it reuses. */
static _Atomic uint32_t watcher_ready;
static _Atomic uint32_t holder_holds;
static _Atomic uint32_t holder_release;
static _Atomic uint32_t waiter_trying;
static _Atomic uint32_t waiter_took;
static _Atomic uint32_t waiter_stuck;
static _Atomic uint32_t case_done;
static _Atomic uint32_t last_tenth;
static _Atomic uint32_t first_done;
static _Atomic uint32_t second_done;
static _Atomic uint32_t contender_done;
/* A level the case needs was refused, so the case tested nothing. */
static _Atomic uint32_t level_refused;
/* Written before waiter_trying, and read only after it. */
static _Atomic uint32_t waiter_index;
/* Only holders of the lock touch it. */
static uint32_t counter;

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

static void
clear(_Atomic uint32_t *word)
{
	atomic_store_explicit(word, 0, memory_order_relaxed);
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

/* CPU 1's mask where the machine has a second CPU, else CPU 0's. */
static uint64_t
second_cpu(void)
{
	return (erx_fiasco_test_cpu_count() > 1 ? UINT64_C(2) : UINT64_C(1));
}

/* Moves a root thread to a level on CPU 0. */
static bool
move(uint32_t index, uint32_t level)
{
	return (erx_fiasco_test_thread_priority(index, level, UINT64_C(1)) == ERX_OK);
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
spinning_holder(uint64_t arg)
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
ceiling_waiter(uint64_t arg)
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

/* One of the two counting threads; the first marks the last tenth's start. */
static void
counting(_Atomic uint32_t *done, bool marks)
{
	for (uint32_t round = 0; round < ROUNDS; round++) {
		if (marks && round == ROUNDS - ROUNDS / 10)
			set(&last_tenth);
		erx_fiasco_lock(&lock);
		counter++;
		erx_fiasco_unlock(&lock);
	}
	set(done);
	erx_thread_exit();
}

static void
first_counter(uint64_t arg)
{
	(void)arg;
	counting(&first_done, true);
}

static void
second_counter(uint64_t arg)
{
	(void)arg;
	counting(&second_done, false);
}

/* At the ceiling on the first counter's CPU for the last tenth: takes and releases the lock. */
static void
contender(uint64_t arg)
{
	(void)arg;
	if (!poll_patiently(&last_tenth) || !move(self_index(), ceiling_level()))
		set(&level_refused);
	while (!is_set(&level_refused) && !(is_set(&first_done) && is_set(&second_done))) {
		erx_fiasco_lock(&lock);
		erx_fiasco_unlock(&lock);
		erx_fiasco_test_ipc_sleep_us(CONTEND_US);
	}
	(void)move(self_index(), base_level());
	set(&contender_done);
	erx_thread_exit();
}

/* At the base: holds the lock until the case lets it go. */
static void
patient_holder(uint64_t arg)
{
	(void)arg;
	erx_fiasco_lock(&lock);
	set(&holder_holds);
	(void)poll_patiently(&holder_release);
	erx_fiasco_unlock(&lock);
	erx_thread_exit();
}

/* At the base: waits for the lock the holder holds, through the cancel of its down. */
static void
blocked_waiter(uint64_t arg)
{
	(void)arg;
	atomic_store_explicit(&waiter_index, self_index(), memory_order_relaxed);
	set(&waiter_trying);
	erx_fiasco_lock(&lock);
	set(&waiter_took);
	erx_fiasco_unlock(&lock);
	erx_thread_exit();
}

/* A thread of the root on its own stack and the CPUs of mask, started. */
static bool
start(enum thread_role role, void (*entry)(uint64_t), uint64_t mask)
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
	    erx_thread_set_affinity(thread, mask) == ERX_OK && erx_thread_start(thread) == ERX_OK);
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

/* The lock free, no thread waiting, and no credit on its semaphore. */
static bool
quiet(void)
{
	return (stage(atomic_load_explicit(&lock.count, memory_order_acquire) == 0, "the lock's word is not 0") &&
	    stage(!erx_fiasco_semaphore_down(lock.semaphore, erx_fiasco_clock_ns()),
	    "the lock's semaphore holds a credit after the last unlock"));
}

/* The waiter starts only once the watcher is above the ceiling and the holder holds. */
static bool
case_ceiling_over_base(void)
{
	if (!stage(start(ROLE_WATCHER, watcher, UINT64_C(1)), "the watcher did not start") ||
	    !stage(poll_patiently(&watcher_ready), "the watcher did not get ready") ||
	    !stage(!is_set(&level_refused), "the watcher's level was refused") ||
	    !stage(start(ROLE_HOLDER, spinning_holder, UINT64_C(1)), "the holder did not start") ||
	    !stage(poll_patiently(&holder_holds), "the holder did not take the lock") ||
	    !stage(start(ROLE_WAITER, ceiling_waiter, UINT64_C(1)), "the waiter did not start") ||
	    !stage(poll_patiently(&case_done), "the waiter did not take the lock in the run's patience"))
		return (false);
	return (stage(!is_set(&level_refused), "the waiter's level was refused, so nothing was tested") &&
	    stage(!is_set(&waiter_stuck), "the waiter at the ceiling did not take the lock within the window") && quiet());
}

static bool
case_across_cpus(void)
{
	if (!stage(start(ROLE_CONTENDER, contender, UINT64_C(1)), "the contender did not start") ||
	    !stage(start(ROLE_FIRST, first_counter, UINT64_C(1)), "the first counter did not start") ||
	    !stage(start(ROLE_SECOND, second_counter, second_cpu()), "the second counter did not start") ||
	    !stage(poll_patiently(&first_done) && poll_patiently(&second_done),
	    "the counters did not finish in the run's patience") ||
	    !stage(poll_patiently(&contender_done), "the contender did not finish in the run's patience"))
		return (false);
	return (stage(!is_set(&level_refused), "the contender's level was refused, so nothing was tested") &&
	    stage(counter == 2u * ROUNDS, "the counter the lock guards fell short") && quiet());
}

/* The cancel comes once the waiter has committed to its down and had time to block in it. */
static bool
case_cancelled_down(void)
{
	clear(&holder_holds);
	clear(&waiter_trying);
	clear(&waiter_took);
	if (!stage(start(ROLE_HOLDER, patient_holder, UINT64_C(1)), "the holder did not start") ||
	    !stage(poll_patiently(&holder_holds), "the holder did not take the lock") ||
	    !stage(start(ROLE_WAITER, blocked_waiter, second_cpu()), "the waiter did not start") ||
	    !stage(poll_patiently(&waiter_trying), "the waiter did not start trying"))
		return (false);
	while (atomic_load_explicit(&lock.count, memory_order_acquire) < 2)
		erx_fiasco_test_ipc_sleep_us(POLL_US);
	erx_fiasco_test_ipc_sleep_us(SETTLE_US);
	erx_fiasco_test_thread_cancel(atomic_load_explicit(&waiter_index, memory_order_relaxed));
	erx_fiasco_test_ipc_sleep_us(SETTLE_US);
	if (!stage(!is_set(&waiter_took), "the waiter took the lock its holder held once its down was cancelled"))
		return (false);
	set(&holder_release);
	return (stage(poll_patiently(&waiter_took), "the waiter did not take the lock after the unlock") && quiet());
}

static void
report(const char *name, bool passed)
{
	say("erx: lock: ");
	say(name);
	say(passed ? " ok\n" : " FAILED\n");
}

void
erx_fiasco_root_main(void)
{
	const char *reason = erx_fiasco_root_up(NULL, 0, 0, NULL, ERX_ENTROPY_GOES_ON, NULL);

	if (reason != NULL) {
		say(reason);
		erx_fiasco_end(ERX_FIASCO_END_ASKED_OFF, NULL);
	}
	lock.semaphore = erx_fiasco_thread_self()->semaphore;
	say("erx: lock: service up\n");
	report("ceiling_over_base", case_ceiling_over_base());
	report("across_cpus", case_across_cpus());
	report("cancelled_down", case_cancelled_down());
	say("erx: lock: done\n");
	erx_fiasco_end(ERX_FIASCO_END_ASKED_OFF, NULL);
}

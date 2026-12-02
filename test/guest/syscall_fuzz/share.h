/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

#ifndef ERX_SYSFUZZ_SHARE_H
#define ERX_SYSFUZZ_SHARE_H

#include <stdbool.h>
#include <stdint.h>

#include "erx/abi.h"
#include "test/guest/syscall_fuzz/gen.h"

/*
 * What the campaign's stand-in root (guest.c) and its program (program.c) agree on. The
 * root starts each fuzz task with the address of the run's page in the task's space as
 * its argument; a neighbour task starts with argument 0. tools/lib/erx/native_syscall_fuzz.rb
 * holds the root's lines to the round's length and its tasks to SYSFUZZ_THREADS_MAX.
 */
#define SYSFUZZ_PROGRAM		"boot/syscall-fuzz"
#define SYSFUZZ_NEIGHBOUR	UINT64_C(0)
/* A round's length, and how long one fuzz task runs at most within it. */
#define SYSFUZZ_ROUND_MS	1000u
#define SYSFUZZ_TASK_MS		250u
/* The most threads a fuzz task runs at once. */
#define SYSFUZZ_THREADS_MAX	8u
_Static_assert(SYSFUZZ_THREADS_MAX < 10, "the command line gives the threads in one digit");

/*
 * The canaries: pages of the root's own and of the neighbour's, outside the fuzz task,
 * which each fills with the words below before a round and finds unchanged after it,
 * or memory outside the domain changed. The neighbour's status carries its finding as
 * SYSFUZZ_NEIGHBOUR_CHANGED beside the step of its own that failed, or 0.
 */
#define SYSFUZZ_CANARY_PAGES		16u
#define SYSFUZZ_CANARY_WORDS		(SYSFUZZ_CANARY_PAGES * ERX_PAGE_SIZE / sizeof(uint64_t))
#define SYSFUZZ_NEIGHBOUR_KEY		UINT64_C(0x6e65696768626f72)
#define SYSFUZZ_NEIGHBOUR_CHANGED	0x100

/* The neighbour's steps, its status when one goes wrong: a service call, or a canary it could not commit. */
enum {
	SYSFUZZ_NEIGHBOUR_CREATE = 10,
	SYSFUZZ_NEIGHBOUR_TRIGGER,
	SYSFUZZ_NEIGHBOUR_DESTROY,
	SYSFUZZ_NEIGHBOUR_NO_CANARY,
};

/*
 * The canary's index-th word under key: splitmix64's output, so the words look unrelated,
 * with its low bit set, so none is zero and a zero written over one shows.
 */
static inline uint64_t
sysfuzz_canary_word(uint64_t key, uint64_t index)
{
	uint64_t word = key + (index + 1) * UINT64_C(0x9e3779b97f4a7c15);

	word = (word ^ (word >> 30)) * UINT64_C(0xbf58476d1ce4e5b9);
	word = (word ^ (word >> 27)) * UINT64_C(0x94d049bb133111eb);
	return ((word ^ (word >> 31)) | 1);
}

/* Fills the canary of words under key. */
static inline void
sysfuzz_canary_fill(volatile uint64_t *canary, uint64_t key)
{
	for (uint64_t index = 0; index < SYSFUZZ_CANARY_WORDS; index++)
		canary[index] = sysfuzz_canary_word(key, index);
}

/* Whether every word of the canary is still the one filled under key. */
static inline bool
sysfuzz_canary_kept(const volatile uint64_t *canary, uint64_t key)
{
	for (uint64_t index = 0; index < SYSFUZZ_CANARY_WORDS; index++)
		if (canary[index] != sysfuzz_canary_word(key, index))
			return (false);
	return (true);
}

/*
 * A thread's calls are a list of runs of gen.c's indices, each FIRST+COUNT, walked in
 * order: a fuzz run's is the one run of every index, a replay's (the command line's
 * fourth and later erx.arg words) the runs of a recorded finding. A call's number is its
 * place in that list from 0, so in a fuzz run a call's number is its index.
 */
typedef struct {
	uint64_t	first;
	uint64_t	count;
} sysfuzz_run_t;

/* The most runs a replay names over all its threads; the command line holds fewer. */
#define SYSFUZZ_RUNS_MAX	256u

/* The call a fuzz thread has in flight: its number in the thread's list, surface and operation. */
typedef struct {
	uint64_t	number;
	uint32_t	surface;	/* ERX_SYSFUZZ_SURFACES while no call has started */
	uint32_t	op;
} sysfuzz_pending_t;

/*
 * One fuzz thread's part of the run's page: the root writes its runs, as the place of
 * the first and their number in the page's table, and the number of its first call;
 * the thread writes pending.
 */
typedef struct {
	uint32_t		runs_first;
	uint32_t		runs;
	uint64_t		first;
	sysfuzz_pending_t	pending;
} sysfuzz_lane_t;

/*
 * The pages the root maps into each fuzz task and keeps mapped in its own space. The
 * root writes the run's seed, the number of threads, the runs table and each thread's
 * lane before the task starts; each thread writes its call in flight before each call,
 * and every thread counts each call that reached its operation in the one reach table,
 * with atomic adds. The root reads the pages once the task has ended, and holds what the
 * task wrote as a domain's input.
 */
typedef struct {
	uint64_t		seed;
	uint32_t		threads;	/* 1 to SYSFUZZ_THREADS_MAX */
	uint32_t		pad;
	sysfuzz_lane_t		lane[SYSFUZZ_THREADS_MAX];
	sysfuzz_run_t		runs[SYSFUZZ_RUNS_MAX];
	erx_sysfuzz_reach_t	reach;
} sysfuzz_page_t;

#define SYSFUZZ_PAGE_BYTES	(2u * ERX_PAGE_SIZE)
_Static_assert(sizeof(sysfuzz_page_t) <= SYSFUZZ_PAGE_BYTES, "the run's pages hold its page");

#endif /* ERX_SYSFUZZ_SHARE_H */

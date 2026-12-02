/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

#ifndef ERX_SYSFUZZ_SHARE_H
#define ERX_SYSFUZZ_SHARE_H

#include <stdint.h>

#include "erx/abi.h"
#include "test/guest/syscall_fuzz/gen.h"

/*
 * What the campaign's stand-in root (guest.c) and its program (program.c) agree on. The
 * root starts each fuzz task with the address of the run's page in the task's space as
 * its argument; a neighbour task starts with argument 0. tools/lib/erx/native_syscall_fuzz.rb
 * holds the root's lines to the round's length.
 */
#define SYSFUZZ_PROGRAM		"boot/syscall-fuzz"
#define SYSFUZZ_NEIGHBOUR	UINT64_C(0)
/* A round's length, and how long one fuzz task runs at most within it. */
#define SYSFUZZ_ROUND_MS	1000u
#define SYSFUZZ_TASK_MS		250u

/* The call a fuzz task has in flight: its index, surface and operation. */
typedef struct {
	uint64_t	index;
	uint32_t	surface;	/* ERX_SYSFUZZ_SURFACES while no call has started */
	uint32_t	op;
} sysfuzz_pending_t;

/*
 * The page the root maps into each fuzz task and keeps mapped in its own space. The
 * root writes the run's seed, the thread and the first index before the task starts;
 * the task writes the call in flight before each call and counts each call that
 * reached its operation. The root reads the page once the task has ended, and holds
 * what the task wrote as a domain's input.
 */
typedef struct {
	uint64_t		seed;
	uint64_t		first;
	uint32_t		thread;
	uint32_t		pad;
	sysfuzz_pending_t	pending;
	erx_sysfuzz_reach_t	reach;
} sysfuzz_page_t;

_Static_assert(sizeof(sysfuzz_page_t) <= ERX_PAGE_SIZE, "the run's page is one page");

#endif /* ERX_SYSFUZZ_SHARE_H */

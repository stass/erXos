/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * What the wake benchmark's root (wake.c) and its ringing task (wake_task.c) share: the
 * ring of a doorbell, and the page the root maps into the task, through which the root
 * tells the task when to ring and the task gives back when it rang. The task is another
 * space holding only the doorbell, passed to it with its trigger right alone, so its ring
 * reaches the root's group as a doorbell between two domains does.
 */

#ifndef ERX_NATIVE_BENCH_WAKE_H
#define ERX_NATIVE_BENCH_WAKE_H

#include <stdatomic.h>
#include <stdint.h>

#include "erx/abi.h"

/*
 * The page the root maps into the task, whose address is the task's argument. The root
 * writes cpu, first, rings and bell before the task starts. For each ring n, from first,
 * the root raises go to n once the executor is parked; the task stamps, rings, and publishes its stamp and the
 * ring's status, then raises rung to n.
 */
typedef struct {
	uint32_t		cpu;
	uint32_t		first;
	uint32_t		rings;
	uint64_t		bell;
	_Atomic uint32_t	go;
	_Atomic uint32_t	rung;
	_Atomic uint64_t	stamp;
	_Atomic int32_t		status;
} wake_page_t;

#define WAKE_PAGE_BYTES	((sizeof(wake_page_t) + ERX_PAGE_SIZE - 1) / ERX_PAGE_SIZE * ERX_PAGE_SIZE)

/*
 * One ring of the doorbell bell: the direct trigger. Built with
 * ERX_BENCH_SEED_TRIGGER_REQUEST, each ring first makes one root round trip, nullcall's
 * request that the decoder refuses before any body runs (nullcall_refusal), which models
 * the doorbell that went through the service, the "before" of trigger-take's before and
 * after (docs/design-fiasco.md, "Measurements"). A seed request the decoder answered is
 * ERX_EPROTO.
 */
int	wake_ring(uint64_t bell);

#endif /* ERX_NATIVE_BENCH_WAKE_H */

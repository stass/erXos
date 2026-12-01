/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

#ifndef ERX_CORE_SEAT_H
#define ERX_CORE_SEAT_H

/*
 * Where a thread runs (docs/design-runtime.md, "CPUs and threads", "Seats"). No
 * runtime names a CPU: every thread of a group sits at a seat, a position in the
 * group's run, and runs on the CPU at that position. The run is the group's CPUs
 * in order from position `first` of its effective cpuset, wrapping around, as many
 * as its capacity rounded up and at least one. An executor's seat is its slot
 * modulo the run's length; a worker, whose slot is ERX_SLOT_NONE, sits at seat 0.
 *
 * Whoever starts a thread calls erx_seat_cpu: erXos's kernel, and on Fiasco the
 * root, which hands Fiasco a mask of that one CPU. Pure: it reads no hardware
 * and no global state, so it builds for the host and is tested there over every
 * set of a four-CPU machine. This header is C and C++.
 */

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/*
 * A group's run. Only erx_seat_run makes one, so cpuset is never empty, first is
 * below its CPU count and length is 1 to that count.
 */
typedef struct erx_seat_run {
	uint64_t	cpuset;		/* the group's effective cpuset */
	uint32_t	first;		/* the run's first position in cpuset */
	uint32_t	length;		/* its CPUs */
} erx_seat_run_t;

/*
 * The run of a group whose effective cpuset is cpuset, never empty, advised
 * capacity_mcpu thousandths of a CPU from position capacity_first: the first
 * position modulo the set's CPU count, as the kernel publishes it, and the
 * capacity rounded up to whole CPUs, at least one and at most the set's.
 */
erx_seat_run_t	erx_seat_run(uint64_t cpuset, uint32_t capacity_first, uint64_t capacity_mcpu);

/*
 * The seat of a thread at slot: slot modulo the run's length, or 0 for ERX_SLOT_NONE.
 * Below the run's length, so a seat is itself a slot of the same seat.
 */
uint32_t	erx_seat(const erx_seat_run_t *run, uint32_t slot);

/*
 * The CPU a thread at slot runs on: its seat's, slot modulo the run's length or
 * seat 0 for ERX_SLOT_NONE, if allowed holds it, else the lowest CPU of allowed.
 * allowed is the thread's affinity within its group's effective cpuset, never
 * empty. Every slot is a seat of the run, so no value of slot is refused.
 */
uint32_t	erx_seat_cpu(const erx_seat_run_t *run, uint32_t slot, uint64_t allowed);

#ifdef __cplusplus
}
#endif

#endif /* ERX_CORE_SEAT_H */

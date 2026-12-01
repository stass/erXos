/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * Where a thread runs (docs/design-runtime.md, "CPUs and threads", "Seats"). The
 * builtins keep it free of the C library, since erXos's kernel, Fiasco's cores
 * archive and the root all link it.
 */

#include "erx/abi.h"
#include "erx/core/seat.h"

#define MCPU_PER_CPU	1000u

static uint32_t
seat_cpus(uint64_t cpuset)
{
	return ((uint32_t)__builtin_popcountll(cpuset));
}

/* The CPU at position of cpuset, counting its CPUs from the lowest; position is below their count. */
static uint32_t
seat_cpu_at(uint64_t cpuset, uint32_t position)
{
	for (uint32_t skipped = 0; skipped < position; skipped++)
		cpuset &= cpuset - 1;
	return ((uint32_t)__builtin_ctzll(cpuset));
}

erx_seat_run_t
erx_seat_run(uint64_t cpuset, uint32_t capacity_first, uint64_t capacity_mcpu)
{
	const uint32_t cpus = seat_cpus(cpuset);
	const uint64_t whole = capacity_mcpu / MCPU_PER_CPU + (capacity_mcpu % MCPU_PER_CPU != 0);
	uint32_t length = whole < cpus ? (uint32_t)whole : cpus;

	if (length == 0)
		length = 1;
	return ((erx_seat_run_t){ .cpuset = cpuset, .first = capacity_first % cpus, .length = length });
}

uint32_t
erx_seat(const erx_seat_run_t *run, uint32_t slot)
{
	return (slot == ERX_SLOT_NONE ? 0 : slot % run->length);
}

uint32_t
erx_seat_cpu(const erx_seat_run_t *run, uint32_t slot, uint64_t allowed)
{
	const uint32_t cpu = seat_cpu_at(run->cpuset, (run->first + erx_seat(run, slot)) % seat_cpus(run->cpuset));

	if ((allowed >> cpu & 1) != 0)
		return (cpu);
	return ((uint32_t)__builtin_ctzll(allowed));
}

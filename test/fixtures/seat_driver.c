/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * Holds kernel/core/seat.c to the seats of docs/design-runtime.md ("CPUs and
 * threads", "Seats") on a four-CPU machine: every non-empty cpuset, every first
 * position, every run length, every slot an executor can hold and a worker's, and
 * every affinity within the set. The run is modelled here as a list of CPUs, so
 * the core's bit arithmetic is checked against the design's own words. Exits 1
 * at the first case that disagrees, naming it.
 */

#include <stdio.h>
#include <stdlib.h>

#include "erx/abi.h"
#include "erx/core/seat.h"

#define CPUS		4u
#define SET_ALL		((1u << CPUS) - 1)

/* A run as the design states it: the set's CPUs from position first, wrapping, length of them. */
typedef struct model_run {
	uint32_t	cpu[CPUS];
	uint32_t	length;
} model_run_t;

static unsigned long cases;

static void
fail(const char *what, uint64_t cpuset, uint32_t first, uint32_t length, uint32_t slot, uint64_t allowed,
    uint32_t got)
{
	printf("seat: %s: cpuset %#llx first %u length %u slot %u allowed %#llx gives CPU %u\n", what,
	    (unsigned long long)cpuset, first, length, slot, (unsigned long long)allowed, got);
	exit(1);
}

static model_run_t
model_run(uint64_t cpuset, uint32_t first, uint32_t length)
{
	uint32_t set[CPUS];
	uint32_t count = 0;
	model_run_t run = { .length = length };

	for (uint32_t cpu = 0; cpu < CPUS; cpu++)
		if ((cpuset >> cpu & 1) != 0)
			set[count++] = cpu;
	for (uint32_t i = 0; i < length; i++)
		run.cpu[i] = set[(first + i) % count];
	return (run);
}

static uint32_t
lowest(uint64_t set)
{
	for (uint32_t cpu = 0;; cpu++)
		if ((set >> cpu & 1) != 0)
			return (cpu);
}

static void
check_slot(const erx_seat_run_t *run, const model_run_t *model, uint64_t cpuset, uint32_t first, uint32_t slot)
{
	const uint32_t seat_cpu = model->cpu[slot == ERX_SLOT_NONE ? 0 : slot % model->length];

	for (uint64_t allowed = 1; allowed <= SET_ALL; allowed++) {
		uint32_t got;

		if ((allowed & ~cpuset) != 0)
			continue;
		got = erx_seat_cpu(run, slot, allowed);
		cases++;
		if ((allowed >> got & 1) == 0)
			fail("a CPU outside allowed", cpuset, first, model->length, slot, allowed, got);
		if ((allowed >> seat_cpu & 1) != 0 && got != seat_cpu)
			fail("not the seat's CPU", cpuset, first, model->length, slot, allowed, got);
		if ((allowed >> seat_cpu & 1) == 0 && got != lowest(allowed))
			fail("not the lowest of allowed", cpuset, first, model->length, slot, allowed, got);
	}
}

/* For each S, a run of S puts one of slots 0..S-1 and one of slots S..2S-1 on each of its CPUs. */
static void
check_pools(const erx_seat_run_t *run, const model_run_t *model, uint64_t cpuset, uint32_t first)
{
	const uint32_t s = model->length;

	for (uint32_t pool = 0; pool < 2; pool++) {
		uint32_t held = 0;

		for (uint32_t slot = pool * s; slot < (pool + 1) * s; slot++) {
			const uint32_t got = erx_seat_cpu(run, slot, cpuset);

			if ((held >> got & 1) != 0)
				fail("two of a pool on one CPU", cpuset, first, s, slot, cpuset, got);
			held |= 1u << got;
		}
		for (uint32_t i = 0; i < s; i++)
			if ((held >> model->cpu[i] & 1) == 0)
				fail("a CPU of the run holds none of a pool", cpuset, first, s, pool * s, cpuset, model->cpu[i]);
		cases++;
	}
}

int
main(void)
{
	for (uint64_t cpuset = 1; cpuset <= SET_ALL; cpuset++) {
		const uint32_t count = (uint32_t)__builtin_popcountll(cpuset);

		for (uint32_t first = 0; first < 2 * CPUS; first++) {
			for (uint64_t mcpu = 0; mcpu <= (CPUS + 1) * 1000; mcpu += 250) {
				const erx_seat_run_t run = erx_seat_run(cpuset, first, mcpu);
				uint32_t length = (uint32_t)((mcpu + 999) / 1000);
				model_run_t model;

				length = length == 0 ? 1 : length > count ? count : length;
				model = model_run(cpuset, first % count, length);
				if (run.cpuset != cpuset || run.first != first % count || run.length != length)
					fail("the run", cpuset, first, run.length, 0, cpuset, run.first);
				for (uint32_t slot = 0; slot < ERX_GROUP_EXECUTORS_MAX; slot++)
					check_slot(&run, &model, cpuset, first, slot);
				check_slot(&run, &model, cpuset, first, ERX_SLOT_NONE);
				if (erx_seat_cpu(&run, ERX_SLOT_NONE, cpuset) != model.cpu[0])
					fail("a worker off the run's first CPU", cpuset, first, length, ERX_SLOT_NONE, cpuset,
					    erx_seat_cpu(&run, ERX_SLOT_NONE, cpuset));
				check_pools(&run, &model, cpuset, first);
			}
		}
	}
	printf("seat: %lu cases\n", cases);
	return (0);
}

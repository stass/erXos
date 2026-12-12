/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The system-call fuzz campaign's generator (gen.h). Each call is drawn from its own
 * SplitMix64 stream, whose state is a mix of the run's seed, the thread and the index,
 * so a call is the same wherever it falls in a run. Every input a call carries is drawn
 * here, so a dimension the guest adds to a call belongs in erx_sysfuzz_draw too.
 */

#include "test/guest/syscall_fuzz/gen.h"

#define GOLDEN	UINT64_C(0x9e3779b97f4a7c15)

#define SURFACE_NAME(name, text)	[ERX_SYSFUZZ_##name] = text,
static const char *const surface_names[ERX_SYSFUZZ_SURFACES] = {
	ERX_SYSFUZZ_SURFACE_LIST(SURFACE_NAME)
};
#undef SURFACE_NAME

/*
 * The values a register takes besides random and small ones: the ends of each width,
 * where a kernel's bounds and sign conversions sit.
 */
static const uint64_t edges[] = {
	0, 1, UINT64_C(0x7f), UINT64_C(0x80), UINT64_C(0xff), UINT64_C(0xffff),
	UINT64_C(0x7fffffff), UINT64_C(0x80000000), UINT64_C(0xffffffff),
	UINT64_C(0x7fffffffffffffff), UINT64_C(0x8000000000000000), UINT64_MAX,
};

/* SplitMix64's output function. */
static uint64_t
mix(uint64_t z)
{
	z = (z ^ (z >> 30)) * UINT64_C(0xbf58476d1ce4e5b9);
	z = (z ^ (z >> 27)) * UINT64_C(0x94d049bb133111eb);
	return (z ^ (z >> 31));
}

static uint64_t
next(uint64_t *state)
{
	*state += GOLDEN;
	return (mix(*state));
}

/* A value in [0, bound); bound is at least 1, which erx_sysfuzz_limits_valid holds. */
static uint64_t
below(uint64_t *state, uint64_t bound)
{
	return (next(state) % bound);
}

/*
 * The parts of range outside the reserved run: part[0] the slots below it, part[1] those
 * above it, either of them empty. Ends are 64-bit, so no range's end wraps.
 */
static void
unreserved(erx_sysfuzz_range_t range, erx_sysfuzz_range_t reserved, erx_sysfuzz_range_t part[2])
{
	const uint64_t first = range.first, end = first + range.count;
	const uint64_t hole = reserved.first, hole_end = hole + reserved.count;
	const uint64_t low_end = end < hole ? end : hole, high = first > hole_end ? first : hole_end;

	part[0] = (erx_sysfuzz_range_t){ range.first, low_end > first ? (uint32_t)(low_end - first) : 0 };
	part[1] = (erx_sysfuzz_range_t){ (uint32_t)high, end > high ? (uint32_t)(end - high) : 0 };
}

/*
 * A slot of the surface's ranges outside the guest's reserved run, each slot as likely
 * as any other; 0 when it has none.
 */
static uint32_t
slot_of(const erx_sysfuzz_limits_t *limits, const erx_sysfuzz_surface_limits_t *surface, uint64_t *state)
{
	erx_sysfuzz_range_t part[2];
	uint64_t total = 0, pick;

	for (size_t i = 0; i < surface->range_count; i++) {
		unreserved(surface->ranges[i], limits->reserved, part);
		total += (uint64_t)part[0].count + part[1].count;
	}
	if (total == 0)
		return (0);
	pick = below(state, total);
	for (size_t i = 0;; i++) {
		unreserved(surface->ranges[i], limits->reserved, part);
		for (size_t p = 0; p < 2; p++) {
			if (pick < part[p].count)
				return (part[p].first + (uint32_t)pick);
			pick -= part[p].count;
		}
	}
}

/* One register: a third small, a third an edge, a third any value. */
static uint64_t
register_value(uint64_t *state)
{
	switch (below(state, 3)) {
	case 0:
		return (below(state, 256));
	case 1:
		return (edges[below(state, sizeof(edges) / sizeof(edges[0]))]);
	default:
		return (next(state));
	}
}

bool
erx_sysfuzz_limits_valid(const erx_sysfuzz_limits_t *limits)
{
	for (erx_sysfuzz_surface_t surface = 0; surface < ERX_SYSFUZZ_SURFACES; surface++)
		if (limits->surface[surface].ops == 0 || limits->surface[surface].ops > ERX_SYSFUZZ_OPS_MAX)
			return (false);
	return (limits->timeouts != 0 && limits->labels != 0);
}

void
erx_sysfuzz_draw(const erx_sysfuzz_limits_t *limits, uint64_t run_seed, uint32_t thread,
    uint64_t index, erx_sysfuzz_call_t *call)
{
	uint64_t state = mix(mix(run_seed ^ mix(thread + GOLDEN)) ^ index);
	const erx_sysfuzz_surface_limits_t *surface;

	call->surface = (erx_sysfuzz_surface_t)below(&state, ERX_SYSFUZZ_SURFACES);
	surface = &limits->surface[call->surface];
	call->slot = slot_of(limits, surface, &state);
	call->op = (uint32_t)below(&state, surface->ops);
	call->words = (uint32_t)below(&state, (uint64_t)limits->words_max + 1);
	call->items = (uint32_t)below(&state, (uint64_t)limits->items_max + 1);
	call->timeout = (uint32_t)below(&state, limits->timeouts);
	call->label_known = below(&state, 2) == 0;
	call->label = call->label_known ? below(&state, limits->labels) : register_value(&state);
	call->flags = (uint32_t)below(&state, ERX_SYSFUZZ_TAG_FLAGS);
	for (uint32_t i = 0; i < ERX_SYSFUZZ_MRS; i++)
		call->mr[i] = register_value(&state);
}

void
erx_sysfuzz_reach_add(erx_sysfuzz_reach_t *reach, const erx_sysfuzz_call_t *call)
{
	reach->count[call->surface][call->op]++;
}

bool
erx_sysfuzz_reach_complete(const erx_sysfuzz_reach_t *reach, const erx_sysfuzz_limits_t *limits,
    erx_sysfuzz_surface_t *surface, uint32_t *op)
{
	for (erx_sysfuzz_surface_t s = ERX_SYSFUZZ_ANY + 1; s < ERX_SYSFUZZ_SURFACES; s++)
		for (uint32_t o = 0; o < limits->surface[s].ops; o++)
			if (reach->count[s][o] == 0) {
				*surface = s;
				*op = o;
				return (false);
			}
	return (true);
}

const char *
erx_sysfuzz_surface_name(erx_sysfuzz_surface_t surface)
{
	return (surface_names[surface]);
}

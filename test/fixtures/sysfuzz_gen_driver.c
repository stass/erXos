/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The system-call fuzz campaign's generator on the host (test/guest/syscall_fuzz/gen.c,
 * docs/design-fiasco.md, "The system-call fuzz campaign"), for
 * test/host/sysfuzz_gen_test.rb. Each mode prints its first failure and exits 1, or
 * exits 0:
 *   draws	Every call stays within its surface's limits. Every surface, every
 *		operation of each, every timeout, every slot of the object space and every
 *		empty slot is drawn. The gate draws every count of words and of typed items
 *		the tag holds, and some calls whose words and items pass the registers.
 *		Every register is written, and takes small values, large ones and every edge.
 *		No call names a reserved slot, though ANY's range covers them.
 *   replay	Drawing a call twice gives the same call, and changing the seed, the
 *		thread or the index changes it.
 *   limits	Limits with a surface of no operations or of too many, or with no
 *		timeout, are refused, and the driver's own are accepted.
 *   reach	The verdict passes a run that reached every operation of every surface
 *		but ANY, and names each operation that a run left unreached.
 */

#include <stdbool.h>
#include <stdio.h>
#include <string.h>

#include "test/guest/syscall_fuzz/gen.h"

/* Calls drawn per thread, and threads: enough that each of SLOTS is drawn about 50 times. */
#define CALLS		200000u
#define THREADS		2u
#define RUN_SEED	UINT64_C(0x5eed)
#define SLOTS		1024u
#define WORDS_MAX	63u
#define ITEMS_MAX	63u
/* How many registers the gate's tag fills with a typed item taking two. */
#define REGISTERS	63u
#define TIMEOUTS	2u
#define LABELS		5u
/* What the driver fills a call with before a draw, which a register the draw wrote cannot hold. */
#define UNWRITTEN	0xa5
#define UNWRITTEN_WORD	UINT64_C(0xa5a5a5a5a5a5a5a5)

static const erx_sysfuzz_range_t any[] = { { 0, SLOTS } };
static const erx_sysfuzz_range_t irqs[] = { { 300, 2 } };
static const erx_sysfuzz_range_t semaphores[] = { { 200, 4 } };
static const erx_sysfuzz_range_t gate[] = { { 4, 1 } };
static const erx_sysfuzz_range_t empty[] = { { 600, 10 }, { 900, 5 } };
#define EMPTY_SLOTS	15u
/* The driver's own slots, inside ANY's range, that no call may name. */
#define RESERVED_FIRST	500u
#define RESERVED_COUNT	3u

#define RANGES(array)	.ranges = (array), .range_count = sizeof(array) / sizeof((array)[0])

static const erx_sysfuzz_limits_t limits = {
	.surface = {
		[ERX_SYSFUZZ_ANY] = { RANGES(any), .ops = 8 },
		[ERX_SYSFUZZ_IRQ] = { RANGES(irqs), .ops = 4 },
		[ERX_SYSFUZZ_SEMAPHORE] = { RANGES(semaphores), .ops = 2 },
		[ERX_SYSFUZZ_GATE] = { RANGES(gate), .ops = 2 },
		[ERX_SYSFUZZ_EMPTY] = { RANGES(empty), .ops = 8 },
		[ERX_SYSFUZZ_WAIT] = { .ops = 3 },
		[ERX_SYSFUZZ_SELF] = { .ops = 20 },
	},
	.reserved = { RESERVED_FIRST, RESERVED_COUNT },
	.words_max = WORDS_MAX,
	.items_max = ITEMS_MAX,
	.timeouts = TIMEOUTS,
	.labels = LABELS,
};

/* The register values a run must draw: gen.c's edges. */
static const uint64_t edges[] = {
	0, 1, UINT64_C(0x7f), UINT64_C(0x80), UINT64_C(0xff), UINT64_C(0xffff),
	UINT64_C(0x7fffffff), UINT64_C(0x80000000), UINT64_C(0xffffffff),
	UINT64_C(0x7fffffffffffffff), UINT64_C(0x8000000000000000), UINT64_MAX,
};
#define EDGES	(sizeof(edges) / sizeof(edges[0]))

/* What a run of draws saw. */
typedef struct {
	bool	surface_op[ERX_SYSFUZZ_SURFACES][ERX_SYSFUZZ_OPS_MAX];
	bool	timeout[TIMEOUTS];
	bool	label[LABELS];	/* each known label */
	bool	label_any;	/* a label that is any value */
	bool	flags[ERX_SYSFUZZ_TAG_FLAGS];
	bool	any_slot[SLOTS];
	bool	empty_slot[EMPTY_SLOTS];
	bool	gate_words[WORDS_MAX + 1];
	bool	gate_items[ITEMS_MAX + 1];
	bool	gate_past_registers;
	bool	edge[EDGES];
	bool	small;		/* a register below 0x100 */
	bool	large;		/* a register above 0xffffffff that is no edge */
	bool	unwritten;	/* a register the draw left as it was */
	bool	outside;	/* a call outside its surface's limits */
	bool	reserved;	/* a call naming a reserved slot */
} seen_t;

static seen_t seen;

static int
fail(const char *mode, const char *what)
{
	printf("%s: %s\n", mode, what);
	return (1);
}

/* Where slot falls among all the slots of ranges, or false when it is in none. */
static bool
range_position(const erx_sysfuzz_range_t *ranges, size_t count, uint32_t slot, uint32_t *position)
{
	uint32_t before = 0;

	for (size_t i = 0; i < count; i++) {
		if (slot - ranges[i].first < ranges[i].count) {
			*position = before + (slot - ranges[i].first);
			return (true);
		}
		before += ranges[i].count;
	}
	return (false);
}

static bool
within(const erx_sysfuzz_call_t *call)
{
	const erx_sysfuzz_surface_limits_t *surface;
	uint32_t position;

	if (call->surface >= ERX_SYSFUZZ_SURFACES)
		return (false);
	surface = &limits.surface[call->surface];
	if (surface->range_count == 0 ? call->slot != 0 :
	    !range_position(surface->ranges, surface->range_count, call->slot, &position))
		return (false);
	return (call->op < surface->ops && call->words <= WORDS_MAX && call->items <= ITEMS_MAX &&
	    call->timeout < TIMEOUTS && (!call->label_known || call->label < LABELS) &&
	    call->flags < ERX_SYSFUZZ_TAG_FLAGS);
}

static void
note_register(uint64_t value)
{
	bool edge = false;

	for (size_t i = 0; i < EDGES; i++)
		if (value == edges[i]) {
			seen.edge[i] = true;
			edge = true;
		}
	if (value == UNWRITTEN_WORD)
		seen.unwritten = true;
	else if (value < 0x100)
		seen.small = true;
	else if (value > UINT64_C(0xffffffff) && !edge)
		seen.large = true;
}

static void
note(const erx_sysfuzz_call_t *call)
{
	uint32_t position;

	if (call->slot - RESERVED_FIRST < RESERVED_COUNT)
		seen.reserved = true;
	if (!within(call)) {
		seen.outside = true;
		return;
	}
	seen.surface_op[call->surface][call->op] = true;
	seen.timeout[call->timeout] = true;
	if (call->label_known)
		seen.label[call->label] = true;
	else
		seen.label_any = true;
	seen.flags[call->flags] = true;
	for (uint32_t i = 0; i < ERX_SYSFUZZ_MRS; i++)
		note_register(call->mr[i]);
	switch (call->surface) {
	case ERX_SYSFUZZ_ANY:
		seen.any_slot[call->slot] = true;
		break;
	case ERX_SYSFUZZ_EMPTY:
		(void)range_position(empty, sizeof(empty) / sizeof(empty[0]), call->slot, &position);
		seen.empty_slot[position] = true;
		break;
	case ERX_SYSFUZZ_GATE:
		seen.gate_words[call->words] = true;
		seen.gate_items[call->items] = true;
		if (call->words + 2 * call->items > REGISTERS)
			seen.gate_past_registers = true;
		break;
	default:
		break;
	}
}

static bool
all(const bool *flags, size_t count)
{
	for (size_t i = 0; i < count; i++)
		if (!flags[i])
			return (false);
	return (true);
}

static void
draw(uint64_t run_seed, uint32_t thread, uint64_t index, erx_sysfuzz_call_t *call)
{
	memset(call, UNWRITTEN, sizeof(*call));
	erx_sysfuzz_draw(&limits, run_seed, thread, index, call);
}

static int
draws(void)
{
	erx_sysfuzz_call_t call;

	for (uint32_t thread = 0; thread < THREADS; thread++)
		for (uint64_t index = 0; index < CALLS; index++) {
			draw(RUN_SEED, thread, index, &call);
			note(&call);
		}
	if (seen.outside)
		return (fail("draws", "a call outside its surface's limits"));
	if (seen.reserved)
		return (fail("draws", "a call named a reserved slot"));
	for (uint32_t slot = RESERVED_FIRST; slot < RESERVED_FIRST + RESERVED_COUNT; slot++)
		seen.any_slot[slot] = true;
	for (erx_sysfuzz_surface_t surface = 0; surface < ERX_SYSFUZZ_SURFACES; surface++)
		if (!all(seen.surface_op[surface], limits.surface[surface].ops)) {
			printf("draws: an operation of surface %s never drawn\n", erx_sysfuzz_surface_name(surface));
			return (1);
		}
	if (!all(seen.timeout, TIMEOUTS))
		return (fail("draws", "a timeout never drawn"));
	if (!all(seen.label, LABELS) || !seen.label_any)
		return (fail("draws", "a known label, or any label, never drawn"));
	if (!all(seen.flags, ERX_SYSFUZZ_TAG_FLAGS))
		return (fail("draws", "a value of the tag's flags never drawn"));
	if (!all(seen.empty_slot, EMPTY_SLOTS))
		return (fail("draws", "an empty slot never drawn"));
	if (!all(seen.any_slot, SLOTS))
		return (fail("draws", "a slot of the object space never drawn"));
	if (!all(seen.gate_words, WORDS_MAX + 1) || !all(seen.gate_items, ITEMS_MAX + 1))
		return (fail("draws", "a count of words or items the tag holds never drawn on the gate"));
	if (!seen.gate_past_registers)
		return (fail("draws", "no gate call's words and items passed the registers"));
	if (seen.unwritten)
		return (fail("draws", "a register left unwritten"));
	if (!all(seen.edge, EDGES) || !seen.small || !seen.large)
		return (fail("draws", "the registers never took an edge, a small or a large value"));
	return (0);
}

static bool
same(uint64_t run_seed, uint32_t thread, uint64_t index, uint64_t run_seed2, uint32_t thread2, uint64_t index2)
{
	erx_sysfuzz_call_t a, b;

	draw(run_seed, thread, index, &a);
	draw(run_seed2, thread2, index2, &b);
	return (memcmp(&a, &b, sizeof(a)) == 0);
}

static int
replay(void)
{
	for (uint64_t index = 0; index < 1000; index++) {
		if (!same(RUN_SEED, 1, index, RUN_SEED, 1, index))
			return (fail("replay", "a call drawn twice differs"));
		if (same(RUN_SEED, 1, index, RUN_SEED, 1, index + 1))
			return (fail("replay", "the stream ignores the index"));
		if (same(RUN_SEED, 1, index, RUN_SEED, 2, index))
			return (fail("replay", "the stream ignores the thread"));
		if (same(RUN_SEED, 1, index, RUN_SEED + 1, 1, index))
			return (fail("replay", "the stream ignores the seed"));
	}
	return (0);
}

static int
limits_mode(void)
{
	erx_sysfuzz_limits_t changed;

	if (!erx_sysfuzz_limits_valid(&limits))
		return (fail("limits", "the driver's limits were refused"));
	changed = limits;
	changed.surface[ERX_SYSFUZZ_SELF].ops = 0;
	if (erx_sysfuzz_limits_valid(&changed))
		return (fail("limits", "a surface without operations passed"));
	changed.surface[ERX_SYSFUZZ_SELF].ops = ERX_SYSFUZZ_OPS_MAX + 1;
	if (erx_sysfuzz_limits_valid(&changed))
		return (fail("limits", "a surface with too many operations passed"));
	changed = limits;
	changed.timeouts = 0;
	if (erx_sysfuzz_limits_valid(&changed))
		return (fail("limits", "limits without a timeout passed"));
	changed = limits;
	changed.labels = 0;
	if (erx_sysfuzz_limits_valid(&changed))
		return (fail("limits", "limits without a label passed"));
	return (0);
}

static int
reach(void)
{
	erx_sysfuzz_reach_t counts;
	erx_sysfuzz_call_t call;
	erx_sysfuzz_surface_t missing;
	uint32_t missing_op;

	memset(&counts, 0, sizeof(counts));
	memset(&call, 0, sizeof(call));
	for (call.surface = ERX_SYSFUZZ_ANY + 1; call.surface < ERX_SYSFUZZ_SURFACES; call.surface++)
		for (call.op = 0; call.op < limits.surface[call.surface].ops; call.op++)
			erx_sysfuzz_reach_add(&counts, &call);
	if (!erx_sysfuzz_reach_complete(&counts, &limits, &missing, &missing_op))
		return (fail("reach", "a run that reached every operation failed"));
	for (erx_sysfuzz_surface_t surface = ERX_SYSFUZZ_ANY + 1; surface < ERX_SYSFUZZ_SURFACES; surface++)
		for (uint32_t op = 0; op < limits.surface[surface].ops; op++) {
			counts.count[surface][op] = 0;
			if (erx_sysfuzz_reach_complete(&counts, &limits, &missing, &missing_op) ||
			    missing != surface || missing_op != op) {
				printf("reach: an unreached operation %u of surface %s passed\n", op,
				    erx_sysfuzz_surface_name(surface));
				return (1);
			}
			counts.count[surface][op] = 1;
		}
	return (0);
}

int
main(int argc, char **argv)
{
	if (argc == 2 && strcmp(argv[1], "draws") == 0)
		return (draws());
	if (argc == 2 && strcmp(argv[1], "replay") == 0)
		return (replay());
	if (argc == 2 && strcmp(argv[1], "limits") == 0)
		return (limits_mode());
	if (argc == 2 && strcmp(argv[1], "reach") == 0)
		return (reach());
	return (fail("usage", "sysfuzz_gen_driver draws|replay|limits|reach"));
}

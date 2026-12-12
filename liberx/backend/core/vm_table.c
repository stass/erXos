/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "erx/abi.h"
#include "liberx/backend/core/grow_table.h"
#include "liberx/backend/core/mem.h"
#include "liberx/backend/core/vm_table.h"

#define VM_STATE_MASK		UINT64_C(7)
/*
 * Above the state, the mark of a page the current call mapped fresh: what its undo
 * reverses. Zero, the mark of every other page, is safe, since the undo passes it by.
 * The second pass rewrites every page it keeps and the undo every page it reverses,
 * so no page holds a mark between calls.
 */
#define VM_FRESH_SHIFT		3u
#define VM_FRESH_MASK		(UINT64_C(3) << VM_FRESH_SHIFT)

typedef enum vm_fresh {
	VM_FRESH_NOT,		/* not mapped fresh by this call: the undo leaves it */
	VM_FRESH_COMMITTED,	/* committed by this call: the undo gives its page back */
	VM_FRESH_RIGHTS		/* given rights by this call over no access: the undo leaves it with none */
} vm_fresh_t;

_Static_assert((VM_FRESH_MASK & VM_STATE_MASK) == 0 && (VM_FRESH_MASK | VM_STATE_MASK) <= ERX_BACKEND_VM_PAGE_MASK,
    "the fresh mark sits above the state, below the window address");

/* One call's step over one page: false when the kernel refused it. */
typedef bool vm_page_step_t(erx_backend_vm_table_t *, const erx_backend_vm_effects_t *, uint64_t,
    erx_backend_vm_state_t);
/* Native's page numbers stay below this bit, as its addresses stop at 2^39. Only the hash's quality rests on it: a lookup compares the whole key. */
#define VM_LABEL_SHIFT		27u
/* Rights by themselves, as ERX_PROT_* spells them only in combinations. */
#define VM_RIGHT_W		(ERX_PROT_RW & ~ERX_PROT_R)
#define VM_RIGHT_X		(ERX_PROT_RX & ~ERX_PROT_R)
#define VM_RIGHTS_ALL		(ERX_PROT_RW | ERX_PROT_RX)
/* Fibonacci hashing's multiplier: 2^64 divided by the golden ratio. */
#define VM_HASH_MULTIPLIER	UINT64_C(0x9e3779b97f4a7c15)

_Static_assert(sizeof(erx_backend_vm_page_t) == 16, "the page index's slots are 16 bytes");

static uint64_t	count_takes(const erx_backend_vm_table_t *, uint64_t, uint64_t, erx_backend_vm_state_t);
static int	find_free_range(const erx_backend_vm_table_t *, uint64_t, uint64_t *);
static size_t	page_find(const erx_backend_vm_table_t *, uint64_t);
static void	page_forget(erx_backend_vm_table_t *, size_t);
static uint64_t	pages_walk(erx_backend_vm_table_t *, const erx_backend_vm_effects_t *, uint64_t, uint64_t,
    erx_backend_vm_state_t, vm_page_step_t *);
static vm_fresh_t page_freshness(erx_backend_vm_state_t, const erx_backend_vm_steps_t *);
static vm_page_step_t page_map_fresh;
static vm_page_step_t page_unmap_fresh;
static vm_page_step_t page_move;
static void	pages_drop(erx_backend_vm_table_t *, const erx_backend_vm_effects_t *, uint64_t, uint64_t,
    erx_backend_vm_state_t);
static size_t	page_home(const erx_backend_vm_table_t *, uint64_t);
static erx_backend_vm_state_t page_state(const erx_backend_vm_page_t *);
static int	pages_move(erx_backend_vm_table_t *,
		    const erx_backend_vm_effects_t *, uint64_t, uint64_t, erx_backend_vm_state_t);
static int	range_decode(const erx_backend_vm_table_t *, uint64_t, uint64_t, uint64_t *);
static bool	range_overlaps(const erx_backend_vm_table_t *, uint64_t, uint64_t);
static bool	range_reserved(const erx_backend_vm_table_t *, uint64_t, uint64_t);
static void	ranges_add(erx_backend_vm_table_t *, uint64_t, uint64_t);
static uint32_t	ranges_first_after(const erx_backend_vm_table_t *, uint64_t);
static void	ranges_remove(erx_backend_vm_table_t *, uint64_t, uint64_t);
static bool	ranges_split(const erx_backend_vm_table_t *, uint64_t, uint64_t);
static erx_backend_vm_range_t *run_at(const erx_backend_vm_table_t *, uint32_t);
static erx_backend_vm_mapping_t *mapping_at(const erx_backend_vm_table_t *, uint32_t);
static uint32_t	mappings_first_after(const erx_backend_vm_table_t *, uint64_t);
static bool	mappings_meet(const erx_backend_vm_table_t *, uint64_t, uint64_t);
static bool	mappings_cut(const erx_backend_vm_table_t *, uint64_t, uint64_t);
static void	mappings_drop(erx_backend_vm_table_t *, const erx_backend_vm_effects_t *, uint64_t, uint64_t);
static int	plan_one_more_run(const erx_backend_vm_table_t *, erx_backend_vm_plan_t *);
static uint64_t	page_key(const erx_backend_vm_table_t *, uint64_t);
static int	apply_plan(erx_backend_vm_table_t *,
		    const erx_backend_vm_effects_t *, const erx_backend_vm_plan_t *);
static int	plan_reserve(const erx_backend_vm_table_t *, const erx_backend_vm_request_t *,
		    erx_backend_vm_plan_t *);

/*
 * docs/design-fiasco.md's table of protection changes, whole. Write means read
 * and write, execute means read and execute, and a map only adds rights.
 */
static const erx_backend_vm_steps_t vm_steps[ERX_BACKEND_PAGE_STATES][ERX_BACKEND_PAGE_STATES] = {
	[ERX_BACKEND_PAGE_UNCOMMITTED] = {
		[ERX_BACKEND_PAGE_UNCOMMITTED] = { .after = ERX_BACKEND_PAGE_UNCOMMITTED },
		[ERX_BACKEND_PAGE_NONE] = { .after = ERX_BACKEND_PAGE_UNCOMMITTED },
		[ERX_BACKEND_PAGE_R] = { .take = true, .map = ERX_PROT_R, .after = ERX_BACKEND_PAGE_R },
		[ERX_BACKEND_PAGE_RW] = { .take = true, .map = ERX_PROT_RW, .after = ERX_BACKEND_PAGE_RW },
		[ERX_BACKEND_PAGE_RX] = { .take = true, .map = ERX_PROT_RX, .after = ERX_BACKEND_PAGE_RX },
	},
	[ERX_BACKEND_PAGE_NONE] = {
		[ERX_BACKEND_PAGE_UNCOMMITTED] = { .give_back = true, .after = ERX_BACKEND_PAGE_UNCOMMITTED },
		[ERX_BACKEND_PAGE_NONE] = { .after = ERX_BACKEND_PAGE_NONE },
		[ERX_BACKEND_PAGE_R] = { .map = ERX_PROT_R, .after = ERX_BACKEND_PAGE_R },
		[ERX_BACKEND_PAGE_RW] = { .map = ERX_PROT_RW, .after = ERX_BACKEND_PAGE_RW },
		[ERX_BACKEND_PAGE_RX] = { .map = ERX_PROT_RX, .after = ERX_BACKEND_PAGE_RX },
	},
	[ERX_BACKEND_PAGE_R] = {
		[ERX_BACKEND_PAGE_UNCOMMITTED] = { .drop = VM_RIGHTS_ALL, .give_back = true, .after = ERX_BACKEND_PAGE_UNCOMMITTED },
		[ERX_BACKEND_PAGE_NONE] = { .drop = VM_RIGHTS_ALL, .after = ERX_BACKEND_PAGE_NONE },
		[ERX_BACKEND_PAGE_R] = { .after = ERX_BACKEND_PAGE_R },
		[ERX_BACKEND_PAGE_RW] = { .map = ERX_PROT_RW, .after = ERX_BACKEND_PAGE_RW },
		[ERX_BACKEND_PAGE_RX] = { .map = ERX_PROT_RX, .after = ERX_BACKEND_PAGE_RX },
	},
	[ERX_BACKEND_PAGE_RW] = {
		[ERX_BACKEND_PAGE_UNCOMMITTED] = { .drop = VM_RIGHTS_ALL, .give_back = true, .after = ERX_BACKEND_PAGE_UNCOMMITTED },
		[ERX_BACKEND_PAGE_NONE] = { .drop = VM_RIGHTS_ALL, .after = ERX_BACKEND_PAGE_NONE },
		[ERX_BACKEND_PAGE_R] = { .drop = VM_RIGHT_W, .after = ERX_BACKEND_PAGE_R },
		[ERX_BACKEND_PAGE_RW] = { .after = ERX_BACKEND_PAGE_RW },
		[ERX_BACKEND_PAGE_RX] = { .drop = VM_RIGHT_W, .map = ERX_PROT_RX, .after = ERX_BACKEND_PAGE_RX },
	},
	[ERX_BACKEND_PAGE_RX] = {
		[ERX_BACKEND_PAGE_UNCOMMITTED] = { .drop = VM_RIGHTS_ALL, .give_back = true, .after = ERX_BACKEND_PAGE_UNCOMMITTED },
		[ERX_BACKEND_PAGE_NONE] = { .drop = VM_RIGHTS_ALL, .after = ERX_BACKEND_PAGE_NONE },
		[ERX_BACKEND_PAGE_R] = { .drop = VM_RIGHT_X, .after = ERX_BACKEND_PAGE_R },
		[ERX_BACKEND_PAGE_RW] = { .drop = VM_RIGHT_X, .map = ERX_PROT_RW, .after = ERX_BACKEND_PAGE_RW },
		[ERX_BACKEND_PAGE_RX] = { .after = ERX_BACKEND_PAGE_RX },
	},
};

erx_backend_vm_layout_t
erx_backend_vm_layout(uint64_t window_pages)
{
	const uint64_t slots_per_page = ERX_PAGE_SIZE / sizeof(erx_backend_vm_page_t);
	uint64_t slots = slots_per_page;

	while (slots < 2 * window_pages)
		slots *= 2;
	return ((erx_backend_vm_layout_t){ .index_pages = slots / slots_per_page, .index_slots = slots });
}

void
erx_backend_vm_index_init(erx_backend_vm_page_t *pages, size_t slots)
{
	bzero(pages, slots * sizeof(*pages));
}

void
erx_backend_vm_table_init(erx_backend_vm_table_t *table, uint32_t label, erx_backend_vm_page_t *pages, size_t slots,
    uint64_t area_start, uint64_t area_end, const erx_backend_grow_pages_t *records)
{
	*table = (erx_backend_vm_table_t){ .label = label, .pages = pages,
	    .pages_mask = slots - 1, .area_start = area_start, .area_end = area_end, .placement = ERX_PAGE_SIZE };
	erx_backend_grow_table_init(&table->runs, sizeof(erx_backend_vm_range_t), records);
	erx_backend_grow_table_init(&table->mappings, sizeof(erx_backend_vm_mapping_t), records);
}

void
erx_backend_vm_run_init(erx_backend_vm_table_t *table, uintptr_t run, uint64_t area_start, uint64_t size,
    const erx_backend_grow_pages_t *records)
{
	*table = (erx_backend_vm_table_t){ .area_start = area_start, .area_end = area_start + size,
	    .placement = ERX_PAGE_SIZE, .run = run, .over_run = true };
	erx_backend_grow_table_init(&table->runs, sizeof(erx_backend_vm_range_t), records);
	erx_backend_grow_table_init(&table->mappings, sizeof(erx_backend_vm_mapping_t), records);
}

erx_backend_vm_steps_t
erx_backend_vm_steps(erx_backend_vm_state_t from, erx_backend_vm_state_t to)
{
	return (vm_steps[from][to]);
}

int
erx_backend_vm_plan(const erx_backend_vm_table_t *table, const erx_backend_vm_request_t *request,
    erx_backend_vm_plan_t *plan)
{
	uint64_t end;
	int error;

	*plan = (erx_backend_vm_plan_t){ .op = request->op, .start = request->addr };
	/* A run's pages are fixed by its place: nothing may reserve or commit over them, nor key the index. */
	if (table->over_run)
		return (ERX_EINVAL);
	switch (request->op) {
	case ERX_BACKEND_VM_RESERVE:
		return (plan_reserve(table, request, plan));
	case ERX_BACKEND_VM_COMMIT:
		plan->target = ERX_BACKEND_PAGE_RW;
		break;
	case ERX_BACKEND_VM_DECOMMIT:
	case ERX_BACKEND_VM_RELEASE:
		plan->target = ERX_BACKEND_PAGE_UNCOMMITTED;
		break;
	case ERX_BACKEND_VM_PROTECT:
		switch (request->prot) {
		case ERX_PROT_NONE:
			plan->target = ERX_BACKEND_PAGE_NONE;
			break;
		case ERX_PROT_R:
			plan->target = ERX_BACKEND_PAGE_R;
			break;
		case ERX_PROT_RW:
			plan->target = ERX_BACKEND_PAGE_RW;
			break;
		case ERX_PROT_RX:
			plan->target = ERX_BACKEND_PAGE_RX;
			break;
		default:
			return (ERX_EINVAL);
		}
		break;
	}

	error = range_decode(table, request->addr, request->size, &end);
	if (error != 0)
		return (error);
	plan->end = end;

	if (request->op == ERX_BACKEND_VM_PROTECT && !range_reserved(table, plan->start, end))
		return (ERX_ERANGE);
	/* A mapped page's state is its mapping's: only a release over the whole mapping changes it. */
	if (request->op == ERX_BACKEND_VM_PROTECT && mappings_meet(table, plan->start, end))
		return (ERX_ENOTSUP);
	if ((request->op == ERX_BACKEND_VM_COMMIT || request->op == ERX_BACKEND_VM_DECOMMIT) &&
	    mappings_meet(table, plan->start, end))
		return (ERX_EINVAL);
	if (request->op == ERX_BACKEND_VM_RELEASE && mappings_cut(table, plan->start, end))
		return (ERX_EINVAL);
	if (request->op == ERX_BACKEND_VM_RELEASE && ranges_split(table, plan->start, end)) {
		error = plan_one_more_run(table, plan);
		if (error != 0)
			return (error);
	}
	plan->pages_needed = count_takes(table, plan->start, end, plan->target);
	return (0);
}

int
erx_backend_vm_call(erx_backend_vm_table_t *table,
    const erx_backend_vm_effects_t *effects, const erx_backend_vm_request_t *request,
    uint64_t *reserved)
{
	erx_backend_vm_plan_t plan;
	int error;

	error = erx_backend_vm_plan(table, request, &plan);
	if (error != 0)
		return (error);
	/* Room for a run first: only calls that take no page add one, so the pool check still holds after. */
	error = erx_backend_grow_table_room(&table->runs, plan.runs_room);
	if (error != 0)
		return (error);
	if (plan.pages_needed > effects->free_pages())
		return (ERX_ENOMEM);
	error = apply_plan(table, effects, &plan);
	if (error != 0)
		return (error);
	if (reserved != NULL)
		*reserved = plan.start;
	return (0);
}

static int
plan_reserve(const erx_backend_vm_table_t *table, const erx_backend_vm_request_t *request,
    erx_backend_vm_plan_t *plan)
{
	const uint32_t known = ERX_VM_FIXED | ERX_VM_NOREPLACE;
	const bool fixed = (request->flags & ERX_VM_FIXED) != 0;
	uint64_t start, end;
	int error;

	if ((request->flags & ~known) != 0 || ((request->flags & ERX_VM_NOREPLACE) != 0 && !fixed))
		return (ERX_EINVAL);

	if (fixed) {
		start = request->addr;
		error = range_decode(table, start, request->size, &end);
		if (error != 0)
			return (error);
		if ((request->flags & ERX_VM_NOREPLACE) != 0 && range_overlaps(table, start, end))
			return (ERX_EEXIST);
		/* What it replaces is released first, with a release's refusal. */
		if (mappings_cut(table, start, end))
			return (ERX_EINVAL);
	} else {
		/* The address plays no part, so only the size has to decode. */
		error = range_decode(table, table->area_start, request->size, &end);
		if (error == ERX_ERANGE)
			return (ERX_ENOMEM);
		if (error != 0)
			return (error);
		error = find_free_range(table, request->size, &start);
		if (error != 0)
			return (error);
		end = start + request->size;
	}
	/* Removing what a fixed range replaces may split a run before adding one. */
	*plan = (erx_backend_vm_plan_t){ .op = ERX_BACKEND_VM_RESERVE,
	    .target = ERX_BACKEND_PAGE_UNCOMMITTED, .start = start, .end = end };
	return (plan_one_more_run(table, plan));
}

/*
 * A plan that may add a run: the call finds room for it before anything changes, and
 * a table already at its limit refuses it here.
 */
static int
plan_one_more_run(const erx_backend_vm_table_t *table, erx_backend_vm_plan_t *plan)
{
	if (table->nranges >= erx_backend_grow_table_limit(&table->runs))
		return (ERX_ENOMEM);
	plan->runs_room = table->nranges + 1;
	return (0);
}

/*
 * Only a commit or a protect maps, so only they meet a refused map, and they change no
 * run or mapping: their undo is the pages' alone.
 */
static int
apply_plan(erx_backend_vm_table_t *table,
    const erx_backend_vm_effects_t *effects, const erx_backend_vm_plan_t *plan)
{
	/* A reserve replaces what it covers as a release does. */
	const bool releases = plan->op == ERX_BACKEND_VM_RESERVE || plan->op == ERX_BACKEND_VM_RELEASE;
	int error;

	if (releases)
		mappings_drop(table, effects, plan->start, plan->end);
	error = pages_move(table, effects, plan->start, plan->end, plan->target);
	if (error != 0)
		return (error);
	if (releases)
		ranges_remove(table, plan->start, plan->end);
	if (plan->op == ERX_BACKEND_VM_RESERVE)
		ranges_add(table, plan->start, plan->end);
	return (0);
}

/*
 * Each reserved page in [start, end), in ascending address order, in three passes
 * (docs/design-fiasco.md, "The range table"): every fresh map first, the only step
 * the kernel can refuse, then every unmap, by runs, then every other step. A refused
 * fresh map undoes the fresh maps before it, so a refused call changes nothing.
 */
static int
pages_move(erx_backend_vm_table_t *table,
    const erx_backend_vm_effects_t *effects, uint64_t start, uint64_t end,
    erx_backend_vm_state_t target)
{
	/* A move to no access or to uncommitted maps nothing, so it has no fresh pass. */
	if (target != ERX_BACKEND_PAGE_UNCOMMITTED && target != ERX_BACKEND_PAGE_NONE) {
		const uint64_t refused = pages_walk(table, effects, start, end, target, page_map_fresh);

		if (refused != end) {
			(void)pages_walk(table, effects, start, refused, target, page_unmap_fresh);
			return (ERX_ENOMEM);
		}
	}
	pages_drop(table, effects, start, end, target);
	(void)pages_walk(table, effects, start, end, target, page_move);
	return (0);
}

/*
 * The unmaps of the second pass, before any of its raises and gives: each run of
 * adjacent reserved pages that lose the same rights goes in one unmap. Every page of a
 * run has a mapping, since only a mapped page has rights to drop, so no unmap reaches
 * a page the plan leaves alone, a hole or a mapping of an object. A page drops before
 * any raise, so no page is writable and executable at once, and its window goes back
 * to the pool only after the kernel no longer maps it.
 */
static void
pages_drop(erx_backend_vm_table_t *table,
    const erx_backend_vm_effects_t *effects, uint64_t start, uint64_t end,
    erx_backend_vm_state_t target)
{
	uint64_t run_start = 0, run_end = 0;
	uint32_t run_rights = 0;	/* 0: no run is open */

	for (uint32_t run = ranges_first_after(table, start); run < table->nranges; run++) {
		const erx_backend_vm_range_t *const range = run_at(table, run);
		const uint64_t from = range->start > start ? range->start : start;
		const uint64_t to = range->end < end ? range->end : end;

		if (range->start >= end)
			break;
		for (uint64_t addr = from; addr < to; addr += ERX_PAGE_SIZE) {
			const uint32_t drop = erx_backend_vm_steps(page_state(&table->pages[page_find(table, addr)]),
			    target).drop;

			if (drop != 0 && drop == run_rights && addr == run_end) {
				run_end += ERX_PAGE_SIZE;
				continue;
			}
			if (run_rights != 0)
				effects->unmap(table->label, run_start, run_end - run_start, run_rights);
			run_start = addr;
			run_end = addr + ERX_PAGE_SIZE;
			run_rights = drop;
		}
	}
	if (run_rights != 0)
		effects->unmap(table->label, run_start, run_end - run_start, run_rights);
}

/* Runs step over each reserved page in [start, end), ascending; answers the page it refused, or end. */
static uint64_t
pages_walk(erx_backend_vm_table_t *table,
    const erx_backend_vm_effects_t *effects, uint64_t start, uint64_t end,
    erx_backend_vm_state_t target, vm_page_step_t *step)
{
	for (uint32_t run = ranges_first_after(table, start); run < table->nranges; run++) {
		const erx_backend_vm_range_t *const range = run_at(table, run);
		const uint64_t from = range->start > start ? range->start : start;
		const uint64_t to = range->end < end ? range->end : end;

		if (range->start >= end)
			break;
		for (uint64_t addr = from; addr < to; addr += ERX_PAGE_SIZE)
			if (!step(table, effects, addr, target))
				return (addr);
	}
	return (end);
}

/*
 * A fresh map: a commit of an uncommitted page, or rights for a committed page with
 * no access, whose entry the kernel cleared. Only it takes kernel memory.
 */
static vm_fresh_t
page_freshness(erx_backend_vm_state_t before, const erx_backend_vm_steps_t *steps)
{
	if (steps->map == ERX_PROT_NONE)
		return (VM_FRESH_NOT);
	if (before == ERX_BACKEND_PAGE_UNCOMMITTED)
		return (VM_FRESH_COMMITTED);
	return (before == ERX_BACKEND_PAGE_NONE ? VM_FRESH_RIGHTS : VM_FRESH_NOT);
}

/*
 * The first pass over one page: a fresh map is made, and its record written, with its
 * mark, once the kernel has taken it. Every other page is the second pass's. A refused
 * map gives back the page it took and leaves the page as it was.
 */
static bool
page_map_fresh(erx_backend_vm_table_t *table,
    const erx_backend_vm_effects_t *effects, uint64_t addr, erx_backend_vm_state_t target)
{
	erx_backend_vm_page_t *page = &table->pages[page_find(table, addr)];
	const erx_backend_vm_state_t before = page_state(page);
	const erx_backend_vm_steps_t steps = erx_backend_vm_steps(before, target);
	const vm_fresh_t fresh = page_freshness(before, &steps);
	uintptr_t window = (uintptr_t)(page->window_and_state & ~ERX_BACKEND_VM_PAGE_MASK);

	if (fresh == VM_FRESH_NOT)
		return (true);
	/* The plan counted this page, so the pool holds one for it. */
	if (fresh == VM_FRESH_COMMITTED)
		window = effects->take(addr);
	if (effects->map(table->label, window, addr, steps.map) != 0) {
		if (fresh == VM_FRESH_COMMITTED)
			effects->give(window, addr);
		return (false);
	}
	page->key = page_key(table, addr);
	page->window_and_state = (uint64_t)window | (uint64_t)steps.after | ((uint64_t)fresh << VM_FRESH_SHIFT);
	return (true);
}

/*
 * Undoes the first pass over one page, by unmapping, which takes no kernel memory: a
 * page it committed goes back to the pool, and one it gave rights stays committed with
 * no access, its contents kept. A page with no mark is not this call's.
 */
static bool
page_unmap_fresh(erx_backend_vm_table_t *table,
    const erx_backend_vm_effects_t *effects, uint64_t addr, erx_backend_vm_state_t target)
{
	const size_t slot = page_find(table, addr);
	erx_backend_vm_page_t *page = &table->pages[slot];
	const uintptr_t window = (uintptr_t)(page->window_and_state & ~ERX_BACKEND_VM_PAGE_MASK);
	const vm_fresh_t fresh = page->key == 0 ? VM_FRESH_NOT :
	    (vm_fresh_t)((page->window_and_state & VM_FRESH_MASK) >> VM_FRESH_SHIFT);

	(void)target;
	switch (fresh) {
	case VM_FRESH_NOT:
		break;
	case VM_FRESH_COMMITTED:
		effects->unmap(table->label, addr, ERX_PAGE_SIZE, VM_RIGHTS_ALL);
		page_forget(table, slot);
		effects->give(window, addr);
		break;
	case VM_FRESH_RIGHTS:
		effects->unmap(table->label, addr, ERX_PAGE_SIZE, VM_RIGHTS_ALL);
		page->window_and_state = (uint64_t)window | (uint64_t)ERX_BACKEND_PAGE_NONE;
		break;
	}
	return (true);
}

/*
 * The third pass over one page; a page the first pass mapped is already there, and the
 * second has dropped its rights. No step here takes kernel memory: a raise of rights
 * over a present entry is an attribute upgrade (docs/design-fiasco.md, "The range
 * table"), so a kernel that refuses one breaks that premise, and the raise effect ends
 * the machine. Each record it keeps is written without a fresh mark, so the call's
 * marks end with it.
 */
static bool
page_move(erx_backend_vm_table_t *table,
    const erx_backend_vm_effects_t *effects, uint64_t addr, erx_backend_vm_state_t target)
{
	const size_t slot = page_find(table, addr);
	erx_backend_vm_page_t *page = &table->pages[slot];
	const erx_backend_vm_steps_t steps = erx_backend_vm_steps(page_state(page), target);
	uintptr_t window = (uintptr_t)(page->window_and_state & ~ERX_BACKEND_VM_PAGE_MASK);

	/* The plan counted this page, so the pool holds one for it. */
	if (steps.take)
		window = effects->take(addr);
	if (steps.map != ERX_PROT_NONE)
		effects->raise(table->label, window, addr, steps.map);
	if (steps.give_back) {
		page_forget(table, slot);
		effects->give(window, addr);
	} else if (steps.after != ERX_BACKEND_PAGE_UNCOMMITTED) {
		page->key = page_key(table, addr);
		page->window_and_state = (uint64_t)window | (uint64_t)steps.after;
	}
	return (true);
}

static uint64_t
page_key(const erx_backend_vm_table_t *table, uint64_t addr)
{
	return (addr | table->label);
}

/* Fibonacci hashing over page number and label: the product's upper half is the well-mixed part. */
static size_t
page_home(const erx_backend_vm_table_t *table, uint64_t key)
{
	const uint64_t mixed = (key / ERX_PAGE_SIZE) | ((key & ERX_BACKEND_VM_PAGE_MASK) << VM_LABEL_SHIFT);

	return ((size_t)((mixed * VM_HASH_MULTIPLIER) >> 32) & table->pages_mask);
}

static erx_backend_vm_state_t
page_state(const erx_backend_vm_page_t *page)
{
	if (page->key == 0)
		return (ERX_BACKEND_PAGE_UNCOMMITTED);
	return ((erx_backend_vm_state_t)(page->window_and_state & VM_STATE_MASK));
}

/* The slot holding the table's addr, or the empty slot where it would go. */
static size_t
page_find(const erx_backend_vm_table_t *table, uint64_t addr)
{
	const uint64_t key = page_key(table, addr);
	size_t slot = page_home(table, key);

	while (table->pages[slot].key != 0 && table->pages[slot].key != key)
		slot = (slot + 1) & table->pages_mask;
	return (slot);
}

/*
 * Empties a slot. Later entries of its probe run move back, so that no lookup
 * ever stops short at the new hole; there are no tombstones to accumulate.
 */
static void
page_forget(erx_backend_vm_table_t *table, size_t hole)
{
	const size_t mask = table->pages_mask;
	size_t next = hole;

	for (;;) {
		next = (next + 1) & mask;
		if (table->pages[next].key == 0)
			break;
		/* An entry may fill the hole unless its home lies after the hole. */
		if (((next - page_home(table, table->pages[next].key)) & mask) >= ((next - hole) & mask)) {
			table->pages[hole] = table->pages[next];
			hole = next;
		}
	}
	table->pages[hole] = (erx_backend_vm_page_t){ 0 };
}

/* How many pages moving the reserved pages of [start, end) to target takes. */
static uint64_t
count_takes(const erx_backend_vm_table_t *table, uint64_t start, uint64_t end,
    erx_backend_vm_state_t target)
{
	uint64_t cursor = start;
	uint64_t count = 0;

	for (uint32_t run = ranges_first_after(table, start); run < table->nranges; run++) {
		const erx_backend_vm_range_t *const range = run_at(table, run);
		const uint64_t run_end = range->end < end ? range->end : end;

		if (range->start >= end)
			break;
		if (cursor < range->start)
			cursor = range->start;
		for (; cursor < run_end; cursor += ERX_PAGE_SIZE)
			if (erx_backend_vm_steps(page_state(&table->pages[page_find(table, cursor)]), target).take)
				count++;
	}
	return (count);
}

uintptr_t
erx_backend_vm_window(const erx_backend_vm_table_t *table, uint64_t addr)
{
	const erx_backend_vm_page_t *page;

	if (table->over_run)
		return (addr >= table->area_start && addr < table->area_end ?
		    table->run + (uintptr_t)(addr - table->area_start) : 0);
	page = &table->pages[page_find(table, addr)];
	if (page->key == 0)
		return (0);
	return ((uintptr_t)(page->window_and_state & ~ERX_BACKEND_VM_PAGE_MASK));
}

int
erx_backend_vm_map_object(erx_backend_vm_table_t *table, const erx_backend_vm_table_t *object, uint32_t object_index,
    const erx_backend_vm_effects_t *effects, uint64_t addr, uint64_t size, uint64_t offset, uint32_t prot)
{
	uint64_t end, first, object_end;
	uint32_t at;
	int error;

	if ((prot != ERX_PROT_R && prot != ERX_PROT_RW && prot != ERX_PROT_RX) || (offset & ERX_BACKEND_VM_PAGE_MASK) != 0)
		return (ERX_EINVAL);
	error = range_decode(table, addr, size, &end);
	if (error != 0)
		return (error);
	if (!range_reserved(table, addr, end) || __builtin_add_overflow(object->area_start, offset, &first))
		return (ERX_ERANGE);
	/* Every page here would take a page to become read-write only if none is committed. */
	if (count_takes(table, addr, end, ERX_BACKEND_PAGE_RW) != size / ERX_PAGE_SIZE || mappings_meet(table, addr, end))
		return (ERX_EINVAL);
	error = range_decode(object, first, size, &object_end);
	if (error != 0)
		return (error);
	for (uint64_t done = 0; done < size; done += ERX_PAGE_SIZE)
		if (erx_backend_vm_window(object, first + done) == 0)
			return (ERX_ERANGE);
	if (table->nmappings >= erx_backend_grow_table_limit(&table->mappings) ||
	    erx_backend_grow_table_room(&table->mappings, table->nmappings + 1) != 0)
		return (ERX_ENOMEM);

	/* Nothing is mapped at these addresses, so each map gives exactly prot, and its undo takes all of it. */
	for (uint64_t done = 0; done < size; done += ERX_PAGE_SIZE) {
		if (effects->map(table->label, erx_backend_vm_window(object, first + done), addr + done, prot) != 0) {
			if (done != 0)
				effects->unmap(table->label, addr, done, VM_RIGHTS_ALL);
			return (ERX_ENOMEM);
		}
	}
	/* The record is written once the kernel has taken every map; the room for it was made above. */
	at = mappings_first_after(table, addr);
	erx_backend_grow_table_move(&table->mappings, at + 1, at, table->nmappings - at);
	*mapping_at(table, at) = (erx_backend_vm_mapping_t){ .start = addr, .end = end, .offset = offset,
	    .object = object_index, .prot = prot };
	table->nmappings++;
	return (0);
}

void
erx_backend_vm_revoke_object(erx_backend_vm_table_t *table, const erx_backend_vm_effects_t *effects, uint32_t object)
{
	uint32_t kept = 0;

	for (uint32_t index = 0; index < table->nmappings; index++) {
		const erx_backend_vm_mapping_t *const mapping = mapping_at(table, index);

		if (mapping->object == object) {
			effects->unmap(table->label, mapping->start, mapping->end - mapping->start, VM_RIGHTS_ALL);
			continue;
		}
		if (kept != index)
			*mapping_at(table, kept) = *mapping_at(table, index);
		kept++;
	}
	table->nmappings = kept;
}

uint32_t
erx_backend_vm_mappings_of(const erx_backend_vm_table_t *table, uint32_t object)
{
	uint32_t count = 0;

	for (uint32_t index = 0; index < table->nmappings; index++)
		if (mapping_at(table, index)->object == object)
			count++;
	return (count);
}

void
erx_backend_vm_table_clear(erx_backend_vm_table_t *table, const erx_backend_vm_effects_t *effects)
{
	erx_backend_vm_range_t piece;

	while (erx_backend_vm_shed_piece(table, UINT64_MAX, &piece))
		erx_backend_vm_shed(table, effects, &piece);
	erx_backend_grow_table_clear(&table->runs);
	erx_backend_grow_table_clear(&table->mappings);
}

/* The last run's end, so releasing it moves no other run and splits none. */
bool
erx_backend_vm_shed_piece(const erx_backend_vm_table_t *table, uint64_t max_pages, erx_backend_vm_range_t *piece)
{
	const erx_backend_vm_range_t *last;
	uint64_t pages;

	if (table->nranges == 0)
		return (false);
	last = run_at(table, table->nranges - 1);
	pages = (last->end - last->start) / ERX_PAGE_SIZE;
	*piece = (erx_backend_vm_range_t){ .start = pages > max_pages ? last->end - max_pages * ERX_PAGE_SIZE : last->start,
	    .end = last->end };
	return (true);
}

void
erx_backend_vm_shed(erx_backend_vm_table_t *table, const erx_backend_vm_effects_t *effects,
    const erx_backend_vm_range_t *piece)
{
	const uint32_t first = mappings_first_after(table, piece->start);
	const erx_backend_vm_plan_t plan = { .op = ERX_BACKEND_VM_RELEASE, .target = ERX_BACKEND_PAGE_UNCOMMITTED,
	    .start = piece->start, .end = piece->end };

	/* A mapping across the piece's start loses only its part inside, so its record stays and its object hears nothing. */
	if (first < table->nmappings && mapping_at(table, first)->start < piece->start) {
		erx_backend_vm_mapping_t *const cut = mapping_at(table, first);

		effects->unmap(table->label, piece->start, cut->end - piece->start, VM_RIGHTS_ALL);
		cut->end = piece->start;
	}
	/* A release maps nothing, so the kernel refuses none of its steps. */
	(void)apply_plan(table, effects, &plan);
}

/* The area's lowest free range of this size. */
static int
find_free_range(const erx_backend_vm_table_t *table, uint64_t size, uint64_t *start)
{
	const uint64_t mask = table->placement - 1;
	uint64_t gap = table->area_start;

	for (uint32_t run = 0; run < table->nranges; run++) {
		const erx_backend_vm_range_t *const range = run_at(table, run);

		if (gap <= range->start && range->start - gap >= size) {
			*start = gap;
			return (0);
		}
		gap = (range->end + mask) & ~mask;
	}
	if (gap > table->area_end || table->area_end - gap < size)
		return (ERX_ENOMEM);
	*start = gap;
	return (0);
}

/* The exclusive end of a range the area holds, with wrapping refused. */
static int
range_decode(const erx_backend_vm_table_t *table, uint64_t addr, uint64_t size, uint64_t *end)
{
	if ((addr & ERX_BACKEND_VM_PAGE_MASK) != 0 || (size & ERX_BACKEND_VM_PAGE_MASK) != 0 || size == 0)
		return (ERX_EINVAL);
	if (__builtin_add_overflow(addr, size, end) || addr < table->area_start ||
	    *end > table->area_end)
		return (ERX_ERANGE);
	return (0);
}

/* The first run that ends after addr, or nranges. */
static uint32_t
ranges_first_after(const erx_backend_vm_table_t *table, uint64_t addr)
{
	uint32_t low = 0;
	uint32_t high = table->nranges;

	while (low < high) {
		const uint32_t middle = low + (high - low) / 2;

		if (run_at(table, middle)->end > addr)
			high = middle;
		else
			low = middle + 1;
	}
	return (low);
}

static bool
range_overlaps(const erx_backend_vm_table_t *table, uint64_t start, uint64_t end)
{
	const uint32_t run = ranges_first_after(table, start);

	return (run < table->nranges && run_at(table, run)->start < end);
}

/* Adjacent runs merge, so a wholly reserved range lies within one run. */
static bool
range_reserved(const erx_backend_vm_table_t *table, uint64_t start, uint64_t end)
{
	const uint32_t run = ranges_first_after(table, start);

	return (run < table->nranges && run_at(table, run)->start <= start &&
	    run_at(table, run)->end >= end);
}

/* Whether removing [start, end) would leave a run on both its sides. */
static bool
ranges_split(const erx_backend_vm_table_t *table, uint64_t start, uint64_t end)
{
	const uint32_t run = ranges_first_after(table, start);

	return (run < table->nranges && run_at(table, run)->start < start &&
	    run_at(table, run)->end > end);
}

/* Adds a run that overlaps none, merging it with those it touches. The table has room for one more run. */
static void
ranges_add(erx_backend_vm_table_t *table, uint64_t start, uint64_t end)
{
	const uint32_t after = ranges_first_after(table, start);
	const bool joins_before = after > 0 && run_at(table, after - 1)->end == start;
	const bool joins_after = after < table->nranges && run_at(table, after)->start == end;

	if (joins_before && joins_after) {
		run_at(table, after - 1)->end = run_at(table, after)->end;
		erx_backend_grow_table_move(&table->runs, after, after + 1, table->nranges - after - 1);
		table->nranges--;
	} else if (joins_before) {
		run_at(table, after - 1)->end = end;
	} else if (joins_after) {
		run_at(table, after)->start = start;
	} else {
		erx_backend_grow_table_move(&table->runs, after + 1, after, table->nranges - after);
		*run_at(table, after) = (erx_backend_vm_range_t){ .start = start, .end = end };
		table->nranges++;
	}
}

/* Removes every reserved address in [start, end). A split needs room for one more run. */
static void
ranges_remove(erx_backend_vm_table_t *table, uint64_t start, uint64_t end)
{
	uint32_t first = ranges_first_after(table, start);
	uint32_t past;

	if (ranges_split(table, start, end)) {
		erx_backend_grow_table_move(&table->runs, first + 1, first, table->nranges - first);
		run_at(table, first)->end = start;
		run_at(table, first + 1)->start = end;
		table->nranges++;
		return;
	}
	if (first < table->nranges && run_at(table, first)->start < start) {
		run_at(table, first)->end = start;
		first++;
	}
	past = first;
	while (past < table->nranges && run_at(table, past)->end <= end)
		past++;
	if (past < table->nranges && run_at(table, past)->start < end)
		run_at(table, past)->start = end;
	erx_backend_grow_table_move(&table->runs, first, past, table->nranges - past);
	table->nranges -= past - first;
}

/* The run at index, which the table has room for. */
static erx_backend_vm_range_t *
run_at(const erx_backend_vm_table_t *table, uint32_t index)
{
	return (erx_backend_grow_table_at(&table->runs, index));
}

/* The first mapping record that ends after addr, or nmappings. */
static uint32_t
mappings_first_after(const erx_backend_vm_table_t *table, uint64_t addr)
{
	uint32_t low = 0;
	uint32_t high = table->nmappings;

	while (low < high) {
		const uint32_t middle = low + (high - low) / 2;

		if (mapping_at(table, middle)->end > addr)
			high = middle;
		else
			low = middle + 1;
	}
	return (low);
}

static bool
mappings_meet(const erx_backend_vm_table_t *table, uint64_t start, uint64_t end)
{
	const uint32_t first = mappings_first_after(table, start);

	return (first < table->nmappings && mapping_at(table, first)->start < end);
}

/* Whether [start, end) covers part of a mapping and not all of it: one reaches across start or across end. */
static bool
mappings_cut(const erx_backend_vm_table_t *table, uint64_t start, uint64_t end)
{
	const uint32_t first = mappings_first_after(table, start);
	const uint32_t last = mappings_first_after(table, end);

	return ((first < table->nmappings && mapping_at(table, first)->start < start) ||
	    (last < table->nmappings && mapping_at(table, last)->start < end));
}

/*
 * Unmaps and drops each mapping [start, end) meets, which the plan has made sure it
 * covers whole. The record goes before its object hears, so the object's end, if the
 * effect brings it, finds no record of it here.
 */
static void
mappings_drop(erx_backend_vm_table_t *table, const erx_backend_vm_effects_t *effects, uint64_t start, uint64_t end)
{
	const uint32_t first = mappings_first_after(table, start);

	while (first < table->nmappings && mapping_at(table, first)->start < end) {
		const erx_backend_vm_mapping_t gone = *mapping_at(table, first);

		erx_backend_grow_table_move(&table->mappings, first, first + 1, table->nmappings - first - 1);
		table->nmappings--;
		effects->unmap(table->label, gone.start, gone.end - gone.start, VM_RIGHTS_ALL);
		effects->unmapped(gone.object);
	}
}

/* The mapping record at index, which the table has room for. */
static erx_backend_vm_mapping_t *
mapping_at(const erx_backend_vm_table_t *table, uint32_t index)
{
	return (erx_backend_grow_table_at(&table->mappings, index));
}

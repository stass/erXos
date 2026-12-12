/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * Host checks of the Fiasco backend's page pool, range table and object rules, judged against
 * two models written here and not in the core: a fake memory unit, which behaves
 * as Fiasco was measured to (a map adds rights to what is there, an unmap of the
 * read right removes the mapping), and a table of what each page should be.
 *
 *   exhaustive  Every state of four neighbouring pages, every range over them,
 *               every call, with a pool that can cover the call and one that
 *               cannot. The refused call must leave every byte as it was.
 *   random      Long random call sequences over a wide area and a small index,
 *               so probe runs collide and shrink.
 *
 * Prints what it covered and exits 0, or names the first disagreement and exits 1.
 */

#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <signal.h>
#include <unistd.h>

#include "erx/abi.h"
#include "liberx/backend/fiasco/charge_verdict.h"
#include "liberx/backend/fiasco/page_pool.h"
#include "liberx/backend/core/vm_table.h"
#include "liberx/backend/fiasco/vm_rules.h"

#define PAGE		((uint64_t)ERX_PAGE_SIZE)
#define AREA_START	(UINT64_C(0x4000000000))
#define FEW_PAGES	4u
#define RANDOM_AREA_PAGES 256u
#define POOL_PAGES	96u
#define SLOTS		256u
/* A full table of runs: one page of them, with gaps too wide for a page to touch either side. */
#define FULL_RANGES	((unsigned)(PAGE / sizeof(erx_backend_vm_range_t)))
#define FULL_AREA_PAGES	(6u * FULL_RANGES)
/* Rights by themselves: read is ERX_PROT_R. */
#define RIGHT_W		2u
#define RIGHT_X		4u
#define RIGHTS_ALL	7u

/* Tables over runs: each run's pages, a place below the window for them, and more runs than the index has slots. */
#define RUN_PAGES	8u
#define RUN_WINDOW	UINT64_C(0xE00000000)
#define RUNS_MANY	(4u * SLOTS)

/* What a page should be: the core's states, plus lying in a hole. */
#define PAGE_HOLE	(ERX_BACKEND_PAGE_RX + 1)
#define PAGE_KINDS	(PAGE_HOLE + 1)

typedef struct model_page {
	int	 kind;
	uint64_t contents;		/* the page's first word, while committed */
} model_page_t;

/* The fake memory unit: each page's mapping, by page index in the area. */
typedef struct mmu_page {
	uintptr_t window;	/* 0: nothing mapped */
	uint32_t  rights;
} mmu_page_t;

static mmu_page_t	mmu[RANDOM_AREA_PAGES];
static uint8_t		*window_memory;
static erx_fiasco_pool_t pool;
static erx_backend_vm_table_t table;
/* The record pages the runs may still take, and those they hold. */
static uint32_t		records_left = UINT32_MAX;
static uint32_t		records_held;
static erx_backend_vm_page_t index_slots[SLOTS];
static const char	*current_case = "setup";
static unsigned long	 checks;

static _Noreturn void
fail(const char *what, uint64_t detail)
{
	fprintf(stderr, "%s: %s (0x%llx)\n", current_case, what, (unsigned long long)detail);
	exit(1);
}

static size_t
mmu_index(uint64_t addr)
{
	const uint64_t index = (addr - AREA_START) / PAGE;

	if (addr < AREA_START || index >= RANDOM_AREA_PAGES)
		fail("an effect outside the area", addr);
	return ((size_t)index);
}

/*
 * The fresh maps the kernel still accepts: the next one past them is refused, as a
 * spent factory refuses it. A raise of rights over a present mapping takes no memory.
 */
static uint64_t		maps_left = UINT64_MAX;
/* The kernel calls the effects make: an unmap goes as the flexpages Fiasco's effect would send. */
static uint64_t		kernel_maps, kernel_unmaps;

static void
fake_add_rights(mmu_page_t *page, uint64_t addr, uint32_t prot)
{
	page->rights |= prot;
	if ((page->rights & RIGHT_W) != 0 && (page->rights & RIGHT_X) != 0)
		fail("a page writable and executable at once", addr);
}

/*
 * A map is fresh: only a fresh map charges the quota, so only it may be refused,
 * and the core makes one only where nothing is mapped. Over a present entry it raises.
 */
static int
fake_map(uint32_t label, uintptr_t window, uint64_t addr, uint32_t prot)
{
	mmu_page_t *page = &mmu[mmu_index(addr)];

	(void)label;
	if (page->window != 0)
		fail("a map over a present entry", addr);
	if (maps_left == 0)
		return (ERX_ENOMEM);
	maps_left--;
	kernel_maps++;
	page->window = window;
	fake_add_rights(page, addr, prot);
	return (0);
}

/* A raise adds rights to the entry there, which Fiasco keeps: a different page is a bug. */
static void
fake_raise(uint32_t label, uintptr_t window, uint64_t addr, uint32_t prot)
{
	mmu_page_t *page = &mmu[mmu_index(addr)];

	(void)label;
	if (page->window == 0)
		fail("a raise where no page is mapped", addr);
	if (page->window != window)
		fail("a raise over a mapping of a different page", addr);
	kernel_maps++;
	fake_add_rights(page, addr, prot);
}

/* The flexpages that tile [addr, end), as liberx/backend/fiasco/vm.c's unmap sends them. */
static uint64_t
fpages_count(uint64_t addr, uint64_t end)
{
	uint64_t count = 0;

	while (addr < end) {
		addr += UINT64_C(1) << erx_fiasco_vm_fpage_order(addr, end);
		count++;
	}
	return (count);
}

static void
fake_unmap(uint32_t label, uint64_t addr, uint64_t size, uint32_t rights)
{
	(void)label;
	if (size == 0 || size % PAGE != 0)
		fail("an unmap of no whole pages", size);
	kernel_unmaps += fpages_count(addr, addr + size);
	for (uint64_t at = addr; at < addr + size; at += PAGE) {
		mmu_page_t *page = &mmu[mmu_index(at)];

		if (page->window == 0)
			fail("an unmap of nothing", at);
		page->rights &= ~rights;
		if ((rights & ERX_PROT_R) != 0)
			*page = (mmu_page_t){ 0 };
	}
}

/* A record page from the host, full of garbage so a page the core does not zero shows. */
static uintptr_t
fake_record_take(void)
{
	void *page = NULL;

	if (records_left == 0 || posix_memalign(&page, (size_t)PAGE, (size_t)PAGE) != 0)
		return (0);
	records_left--;
	records_held++;
	memset(page, 0xa5, (size_t)PAGE);
	return ((uintptr_t)page);
}

static void
fake_record_give(uintptr_t page)
{
	if (records_held == 0)
		fail("a record page given back twice", page);
	records_held--;
	free((void *)page);
}

static uintptr_t
fake_take(uint64_t addr)
{
	(void)addr;
	return (erx_fiasco_pool_take(&pool));
}

static void
fake_give(uintptr_t window, uint64_t addr)
{
	const uint64_t index = (addr - AREA_START) / PAGE;

	/* The fake memory unit models the area; a page given back there is mapped nowhere. */
	if (addr >= AREA_START && index < RANDOM_AREA_PAGES && mmu[index].window == window)
		fail("a page given back while still mapped", addr);
	erx_fiasco_pool_put(&pool, window);
}

static uint64_t
fake_free_pages(void)
{
	return (pool.free_pages);
}

/* Mapping records dropped, by object record index, as the unmapped effect reports them. */
static uint32_t		unmapped_count[4];

static void
fake_unmapped(uint32_t object)
{
	if (object >= sizeof(unmapped_count) / sizeof(unmapped_count[0]))
		fail("an unmapped object no table mapped", object);
	unmapped_count[object]++;
}

static const erx_backend_vm_effects_t effects = { .map = fake_map, .raise = fake_raise, .unmap = fake_unmap, .take = fake_take,
    .give = fake_give, .free_pages = fake_free_pages, .unmapped = fake_unmapped };
static const erx_backend_grow_pages_t records = { .take = fake_record_take, .give = fake_record_give };

static void	label_reset(void);

static void
world_reset(unsigned pool_pages)
{
	memset(mmu, 0, sizeof(mmu));
	maps_left = UINT64_MAX;
	memset(&pool, 0, sizeof(pool));
	records_left = UINT32_MAX;
	erx_backend_grow_table_clear(&table.runs);
	erx_backend_vm_index_init(index_slots, SLOTS);
	erx_backend_vm_table_init(&table, 0, index_slots, SLOTS, AREA_START,
	    AREA_START + RANDOM_AREA_PAGES * PAGE, &records);
	for (unsigned page = 0; page < pool_pages; page++)
		erx_fiasco_pool_add(&pool, (uintptr_t)(window_memory + page * PAGE));
	label_reset();
}

static uint32_t
prot_of(int kind)
{
	switch (kind) {
	case ERX_BACKEND_PAGE_R:
		return (ERX_PROT_R);
	case ERX_BACKEND_PAGE_RW:
		return (ERX_PROT_RW);
	case ERX_BACKEND_PAGE_RX:
		return (ERX_PROT_RX);
	default:
		return (ERX_PROT_NONE);
	}
}

static bool
kind_committed(int kind)
{
	return (kind == ERX_BACKEND_PAGE_NONE || kind == ERX_BACKEND_PAGE_R ||
	    kind == ERX_BACKEND_PAGE_RW || kind == ERX_BACKEND_PAGE_RX);
}

static int
call(erx_backend_vm_op_t op, uint64_t addr, uint64_t size, uint32_t flags, uint32_t prot, uint64_t *out)
{
	const erx_backend_vm_request_t request = { .op = op, .addr = addr, .size = size, .flags = flags, .prot = prot };

	return (erx_backend_vm_call(&table, &effects, &request, out));
}

/* Every fact the core and the fake memory unit hold agrees with the model. */
static void
world_check(const model_page_t *model, size_t npages, uint64_t pool_total)
{
	uint64_t committed = 0;

	for (size_t index = 0; index < npages; index++) {
		const mmu_page_t *page = &mmu[index];
		const int kind = model[index].kind;

		if (kind_committed(kind))
			committed++;
		if (page->rights != prot_of(kind))
			fail("a page has the wrong rights", index);
		if (prot_of(kind) != ERX_PROT_NONE) {
			if (page->window == 0)
				fail("an accessible page has no window page", index);
			if (*(uint64_t *)page->window != model[index].contents)
				fail("a page lost its contents", index);
		} else if (page->window != 0) {
			fail("an inaccessible page is still mapped", index);
		}
		checks++;
	}
	if (pool.free_pages + committed != pool_total)
		fail("the pool's count does not add up", pool.free_pages);
	if (pool.held_pages != committed)
		fail("the pool's held count is not the committed pages", pool.held_pages);
	/* The machine topic's memory_total: a page given back is not a page added. */
	if (pool.pages != pool_total)
		fail("the pool's page count moved", pool.pages);
}

static void
model_set_reserved(model_page_t *model, size_t npages, int kind)
{
	for (size_t index = 0; index < npages; index++)
		model[index] = (model_page_t){ .kind = kind };
}

/* Brings a fresh world to this state of each page, through the calls themselves. */
static void
world_build(model_page_t *model, const int *kinds, size_t npages, uint64_t *next_word)
{
	for (size_t index = 0; index < npages; index++) {
		const uint64_t addr = AREA_START + index * PAGE;

		model[index] = (model_page_t){ .kind = kinds[index] };
		if (kinds[index] == PAGE_HOLE)
			continue;
		if (call(ERX_BACKEND_VM_RESERVE, addr, PAGE, ERX_VM_FIXED | ERX_VM_NOREPLACE, 0, NULL) != 0)
			fail("a fixed reserve failed", addr);
		if (kinds[index] == ERX_BACKEND_PAGE_UNCOMMITTED)
			continue;
		if (call(ERX_BACKEND_VM_COMMIT, addr, PAGE, 0, 0, NULL) != 0)
			fail("a commit failed", addr);
		if (mmu[index].window == 0)
			fail("a commit mapped nothing", addr);
		model[index].contents = ++(*next_word);
		*(uint64_t *)mmu[index].window = model[index].contents;
		if (call(ERX_BACKEND_VM_PROTECT, addr, PAGE, 0, prot_of(kinds[index]), NULL) != 0)
			fail("a protect failed", addr);
	}
}

/* What one page becomes: the model of the design's table. */
static void
model_page_move(model_page_t *page, int target)
{
	if (page->kind == PAGE_HOLE)
		return;
	if (target == ERX_BACKEND_PAGE_UNCOMMITTED) {
		*page = (model_page_t){ .kind = ERX_BACKEND_PAGE_UNCOMMITTED };
	} else if (page->kind == ERX_BACKEND_PAGE_UNCOMMITTED) {
		if (target != ERX_BACKEND_PAGE_NONE)
			*page = (model_page_t){ .kind = target };
	} else {
		page->kind = target;
	}
}

static uint64_t
model_pages_needed(const model_page_t *model, size_t first, size_t count, int target)
{
	uint64_t needed = 0;

	if (target == ERX_BACKEND_PAGE_UNCOMMITTED || target == ERX_BACKEND_PAGE_NONE)
		return (0);
	for (size_t index = first; index < first + count; index++)
		if (model[index].kind == ERX_BACKEND_PAGE_UNCOMMITTED)
			needed++;
	return (needed);
}

/* The table's runs, read through the table as the core keeps them. */
static void
runs_copy(erx_backend_vm_range_t *out)
{
	for (uint32_t run = 0; run < table.nranges; run++)
		out[run] = *(const erx_backend_vm_range_t *)erx_backend_grow_table_at(&table.runs, run);
}

static bool
runs_same(const erx_backend_vm_range_t *before)
{
	for (uint32_t run = 0; run < table.nranges; run++)
		if (memcmp(&before[run], erx_backend_grow_table_at(&table.runs, run), sizeof(*before)) != 0)
			return (false);
	return (true);
}

/* One call, its model and the bytes of a refusal, then the whole world's check. */
static void
call_and_check(model_page_t *model, size_t npages, erx_backend_vm_op_t op, size_t first, size_t count,
    uint32_t flags, int target, uint64_t pool_total)
{
	static erx_backend_vm_range_t ranges_before[RANDOM_AREA_PAGES];
	static erx_backend_vm_page_t index_before[SLOTS];
	static mmu_page_t mmu_before[RANDOM_AREA_PAGES];
	const uint64_t addr = AREA_START + first * PAGE;
	const uint64_t size = count * PAGE;
	const erx_fiasco_pool_t pool_before = pool;
	const size_t nranges_before = table.nranges;
	bool any_hole = false, any_range = false;
	int expected = 0;
	int error;

	for (size_t index = first; index < first + count; index++) {
		any_hole = any_hole || model[index].kind == PAGE_HOLE;
		any_range = any_range || model[index].kind != PAGE_HOLE;
	}
	if (op == ERX_BACKEND_VM_PROTECT && any_hole)
		expected = ERX_ERANGE;
	else if (op == ERX_BACKEND_VM_RESERVE && (flags & ERX_VM_NOREPLACE) != 0 && any_range)
		expected = ERX_EEXIST;
	else if (model_pages_needed(model, first, count, target) > pool.free_pages)
		expected = ERX_ENOMEM;

	runs_copy(ranges_before);
	memcpy(index_before, index_slots, sizeof(index_slots));
	memcpy(mmu_before, mmu, sizeof(mmu));
	error = call(op, addr, size, flags, prot_of(target), NULL);
	if (error != expected)
		fail("the call's result differs", (uint64_t)(int64_t)error);
	if (error != 0) {
		/* A refused call changes nothing at all. */
		if (!runs_same(ranges_before) ||
		    memcmp(index_before, index_slots, sizeof(index_slots)) != 0 ||
		    memcmp(mmu_before, mmu, sizeof(mmu)) != 0 || nranges_before != table.nranges ||
		    pool_before.head != pool.head || pool_before.free_pages != pool.free_pages)
			fail("a refused call changed something", (uint64_t)(int64_t)error);
	} else if (op == ERX_BACKEND_VM_RESERVE) {
		for (size_t index = first; index < first + count; index++)
			model[index] = (model_page_t){ .kind = ERX_BACKEND_PAGE_UNCOMMITTED };
	} else if (op == ERX_BACKEND_VM_RELEASE) {
		for (size_t index = first; index < first + count; index++)
			model[index] = (model_page_t){ .kind = PAGE_HOLE };
	} else {
		for (size_t index = first; index < first + count; index++)
			model_page_move(&model[index], target);
	}
	world_check(model, npages, pool_total);
}

static void
check_every_state_range_and_call(void)
{
	static const int prot_targets[] = { ERX_BACKEND_PAGE_NONE, ERX_BACKEND_PAGE_R, ERX_BACKEND_PAGE_RW, ERX_BACKEND_PAGE_RX };
	unsigned long combinations = 1, runs = 0;
	model_page_t model[FEW_PAGES];
	int kinds[FEW_PAGES];

	current_case = "exhaustive";
	for (unsigned page = 0; page < FEW_PAGES; page++)
		combinations *= PAGE_KINDS;
	for (unsigned long combination = 0; combination < combinations; combination++) {
		unsigned long rest = combination;
		unsigned committed = 0;

		for (unsigned page = 0; page < FEW_PAGES; page++) {
			kinds[page] = (int)(rest % PAGE_KINDS);
			rest /= PAGE_KINDS;
			committed += kind_committed(kinds[page]) ? 1u : 0u;
		}
		for (size_t first = 0; first < FEW_PAGES; first++) {
			for (size_t count = 1; first + count <= FEW_PAGES; count++) {
				/* Each variant is a pool with room, and one with none left. */
				for (int shortage = 0; shortage < 2; shortage++) {
					const unsigned pool_total = shortage != 0 ? committed : committed + FEW_PAGES;
					uint64_t next_word = 0;

#define ONE_CALL(op, flags, target) do {					\
		world_reset(pool_total);					\
		world_build(model, kinds, FEW_PAGES, &next_word);		\
		call_and_check(model, FEW_PAGES, (op), first, count, (flags),	\
		    (target), pool_total);					\
		runs++;								\
	} while (0)
					ONE_CALL(ERX_BACKEND_VM_COMMIT, 0, ERX_BACKEND_PAGE_RW);
					ONE_CALL(ERX_BACKEND_VM_DECOMMIT, 0, ERX_BACKEND_PAGE_UNCOMMITTED);
					ONE_CALL(ERX_BACKEND_VM_RELEASE, 0, ERX_BACKEND_PAGE_UNCOMMITTED);
					ONE_CALL(ERX_BACKEND_VM_RESERVE, ERX_VM_FIXED, ERX_BACKEND_PAGE_UNCOMMITTED);
					ONE_CALL(ERX_BACKEND_VM_RESERVE, ERX_VM_FIXED | ERX_VM_NOREPLACE, ERX_BACKEND_PAGE_UNCOMMITTED);
					for (size_t index = 0; index < sizeof(prot_targets) / sizeof(prot_targets[0]); index++)
						ONE_CALL(ERX_BACKEND_VM_PROTECT, 0, prot_targets[index]);
#undef ONE_CALL
				}
			}
		}
	}
	printf("exhaustive: %lu calls\n", runs);
}

/* The design's table of protection changes, cell by cell, from one page's view. */
static void
check_steps_table(void)
{
	current_case = "steps";
	for (int from = 0; from < (int)ERX_BACKEND_PAGE_STATES; from++) {
		for (int to = 0; to < (int)ERX_BACKEND_PAGE_STATES; to++) {
			const erx_backend_vm_steps_t steps = erx_backend_vm_steps((erx_backend_vm_state_t)from, (erx_backend_vm_state_t)to);
			const bool from_committed = kind_committed(from);
			const uint32_t from_prot = prot_of(from);
			uint32_t rights = from_prot;
			const int after = from == ERX_BACKEND_PAGE_UNCOMMITTED && to == ERX_BACKEND_PAGE_NONE ?
			    ERX_BACKEND_PAGE_UNCOMMITTED : to;

			/* Only an uncommitted page given access takes one; only leaving commitment gives one back. */
			if (steps.take != (!from_committed && kind_committed(to) && to != ERX_BACKEND_PAGE_NONE))
				fail("steps take a page they should not", (uint64_t)from * 16 + (uint64_t)to);
			if (steps.give_back != (from_committed && to == ERX_BACKEND_PAGE_UNCOMMITTED))
				fail("steps give back a page they should not", (uint64_t)from * 16 + (uint64_t)to);
			if ((int)steps.after != after)
				fail("steps end in the wrong state", (uint64_t)from * 16 + (uint64_t)to);
			if ((steps.drop & ~from_prot) != 0 && (steps.drop & RIGHTS_ALL) != RIGHTS_ALL)
				fail("steps drop a right the page does not have", (uint64_t)from * 16 + (uint64_t)to);
			rights &= ~(uint32_t)steps.drop;
			if ((rights & ERX_PROT_R) == 0)
				rights = 0;
			if (((rights | steps.map) & (RIGHT_W | RIGHT_X)) == (RIGHT_W | RIGHT_X))
				fail("a step leaves write with execute", (uint64_t)from * 16 + (uint64_t)to);
			rights |= steps.map;
			if (rights != prot_of(after))
				fail("steps reach the wrong rights", (uint64_t)from * 16 + (uint64_t)to);
			checks++;
		}
	}
}

static void
check_refusals(void)
{
	static const uint32_t bad_prots[] = { 2, 4, 6, 7, 8, UINT32_MAX };
	const uint64_t area_end = AREA_START + RANDOM_AREA_PAGES * PAGE;
	uint64_t reserved;

	current_case = "refusals";
	world_reset(POOL_PAGES);
	if (call(ERX_BACKEND_VM_RESERVE, 0, PAGE, 0, 0, &reserved) != 0 || reserved != AREA_START)
		fail("the first free range is not the area's start", reserved);
	if (call(ERX_BACKEND_VM_RESERVE, AREA_START + 1, PAGE, ERX_VM_FIXED, 0, NULL) != ERX_EINVAL)
		fail("a misaligned reserve passed", 0);
	if (call(ERX_BACKEND_VM_RESERVE, AREA_START, 1, ERX_VM_FIXED, 0, NULL) != ERX_EINVAL)
		fail("a misaligned size passed", 0);
	if (call(ERX_BACKEND_VM_RESERVE, 0, 0, 0, 0, NULL) != ERX_EINVAL)
		fail("an empty reserve passed", 0);
	if (call(ERX_BACKEND_VM_RESERVE, AREA_START, PAGE, ERX_VM_NOREPLACE, 0, NULL) != ERX_EINVAL)
		fail("noreplace without fixed passed", 0);
	if (call(ERX_BACKEND_VM_RESERVE, AREA_START, PAGE, 4, 0, NULL) != ERX_EINVAL)
		fail("unknown flags passed", 0);
	if (call(ERX_BACKEND_VM_RESERVE, 0, RANDOM_AREA_PAGES * PAGE, 0, 0, NULL) != ERX_ENOMEM)
		fail("a reserve too large for the free space passed", 0);
	if (call(ERX_BACKEND_VM_RESERVE, 0, UINT64_MAX - PAGE + 1, 0, 0, NULL) != ERX_ENOMEM)
		fail("a wrapping reserve passed", 0);
	if (call(ERX_BACKEND_VM_COMMIT, area_end, PAGE, 0, 0, NULL) != ERX_ERANGE ||
	    call(ERX_BACKEND_VM_COMMIT, AREA_START - PAGE, PAGE, 0, 0, NULL) != ERX_ERANGE ||
	    call(ERX_BACKEND_VM_COMMIT, UINT64_MAX - PAGE + 1, PAGE, 0, 0, NULL) != ERX_ERANGE)
		fail("a range outside the area passed", 0);
	for (size_t index = 0; index < sizeof(bad_prots) / sizeof(bad_prots[0]); index++)
		if (call(ERX_BACKEND_VM_PROTECT, AREA_START, PAGE, 0, bad_prots[index], NULL) != ERX_EINVAL)
			fail("a protection that is not one passed", bad_prots[index]);

	/* A full table, of runs with gaps too wide for a page to touch either side. */
	world_reset(POOL_PAGES);
	erx_backend_vm_table_init(&table, 0, index_slots, SLOTS, AREA_START, AREA_START + FULL_AREA_PAGES * PAGE, &records);
	records_left = 2;
	for (unsigned run = 0; run < FULL_RANGES; run++)
		if (call(ERX_BACKEND_VM_RESERVE, AREA_START + 6 * run * PAGE, 3 * PAGE, ERX_VM_FIXED, 0, NULL) != 0)
			fail("filling the table failed", run);
	if (call(ERX_BACKEND_VM_RESERVE, 0, PAGE, 0, 0, NULL) != ERX_ENOMEM)
		fail("a reserve passed with the table full", 0);
	if (call(ERX_BACKEND_VM_RESERVE, AREA_START + 4 * PAGE, PAGE, ERX_VM_FIXED, 0, NULL) != ERX_ENOMEM)
		fail("a reserve needing a run passed with the table full", 0);
	if (call(ERX_BACKEND_VM_RELEASE, AREA_START + PAGE, PAGE, 0, 0, NULL) != ERX_ENOMEM)
		fail("a splitting release passed with the table full", 0);
	if (table.nranges != FULL_RANGES)
		fail("a refusal changed the table", table.nranges);
	if (call(ERX_BACKEND_VM_RELEASE, AREA_START, PAGE, 0, 0, NULL) != 0 || table.nranges != FULL_RANGES)
		fail("a release that adds no run failed", 0);

	/* One below full: a fixed reserve inside a run splits it, then merges back. */
	if (call(ERX_BACKEND_VM_RELEASE, AREA_START + 6 * (FULL_RANGES - 1) * PAGE, 3 * PAGE, 0, 0, NULL) != 0 ||
	    table.nranges != FULL_RANGES - 1)
		fail("a release of a whole run failed", 0);
	if (call(ERX_BACKEND_VM_RESERVE, AREA_START + 7 * PAGE, PAGE, ERX_VM_FIXED, 0, NULL) != 0 ||
	    table.nranges != FULL_RANGES - 1)
		fail("a fixed reserve inside a run changed the count", table.nranges);
}

/* A reserve without an address takes the lowest hole that fits, or there is none. */
static void
call_lowest_fit(model_page_t *model, size_t count)
{
	size_t run = 0;
	size_t found = RANDOM_AREA_PAGES;
	uint64_t reserved = 0;
	int error;

	for (size_t index = 0; index < RANDOM_AREA_PAGES && found == RANDOM_AREA_PAGES; index++) {
		run = model[index].kind == PAGE_HOLE ? run + 1 : 0;
		if (run == count)
			found = index + 1 - count;
	}
	error = call(ERX_BACKEND_VM_RESERVE, 0, count * PAGE, 0, 0, &reserved);
	if (error != (found == RANDOM_AREA_PAGES ? ERX_ENOMEM : 0) ||
	    (error == 0 && reserved != AREA_START + found * PAGE))
		fail("a non-fixed reserve landed wrong", reserved);
	if (error == 0)
		model_set_reserved(&model[found], count, ERX_BACKEND_PAGE_UNCOMMITTED);
	world_check(model, RANDOM_AREA_PAGES, POOL_PAGES);
}

/* Random calls against the model: runs merge and split, probe runs collide and close. */
static void
check_random_calls(unsigned seed, unsigned calls)
{
	static model_page_t model[RANDOM_AREA_PAGES];
	static const int targets[] = { ERX_BACKEND_PAGE_NONE, ERX_BACKEND_PAGE_R, ERX_BACKEND_PAGE_RW, ERX_BACKEND_PAGE_RX };

	current_case = "random";
	world_reset(POOL_PAGES);
	model_set_reserved(model, RANDOM_AREA_PAGES, PAGE_HOLE);
	srand(seed);
	for (unsigned call_number = 0; call_number < calls; call_number++) {
		const size_t first = (size_t)rand() % RANDOM_AREA_PAGES;
		const size_t room = RANDOM_AREA_PAGES - first;
		const size_t count = 1 + (size_t)rand() % (rand() % 8 == 0 || room < 16 ? room : 16);
		const int target = targets[rand() % 4];

		switch (rand() % 6) {
		case 5:
			call_lowest_fit(model, count);
			break;
		case 0:
			call_and_check(model, RANDOM_AREA_PAGES, ERX_BACKEND_VM_RESERVE, first, count, ERX_VM_FIXED, ERX_BACKEND_PAGE_UNCOMMITTED, POOL_PAGES);
			break;
		case 1:
			call_and_check(model, RANDOM_AREA_PAGES, ERX_BACKEND_VM_COMMIT, first, count, 0, ERX_BACKEND_PAGE_RW, POOL_PAGES);
			break;
		case 2:
			call_and_check(model, RANDOM_AREA_PAGES, ERX_BACKEND_VM_DECOMMIT, first, count, 0, ERX_BACKEND_PAGE_UNCOMMITTED, POOL_PAGES);
			break;
		case 3:
			call_and_check(model, RANDOM_AREA_PAGES, ERX_BACKEND_VM_RELEASE, first, count, 0, ERX_BACKEND_PAGE_UNCOMMITTED, POOL_PAGES);
			break;
		default:
			call_and_check(model, RANDOM_AREA_PAGES, ERX_BACKEND_VM_PROTECT, first, count, 0, target, POOL_PAGES);
			break;
		}
		/* New contents through a writable page, so a mix-up of window pages shows. */
		for (size_t index = 0; index < RANDOM_AREA_PAGES; index++) {
			if (mmu[index].window != 0 && (mmu[index].rights & RIGHT_W) != 0) {
				model[index].contents = (uint64_t)rand() + 1;
				*(uint64_t *)mmu[index].window = model[index].contents;
			}
		}
	}
	printf("random: seed %u, %u calls\n", seed, calls);
}

/* Taken pages are zero, whatever they last held, and the pool counts true. */
static void
check_pool(void)
{
	erx_fiasco_pool_t small = { 0 };
	uintptr_t first, second;

	current_case = "pool";
	if (erx_fiasco_pool_take(&small) != 0)
		fail("an empty pool gave a page", 0);
	memset(window_memory, 0x5a, 2 * (size_t)PAGE);
	erx_fiasco_pool_add(&small, (uintptr_t)window_memory);
	erx_fiasco_pool_add(&small, (uintptr_t)(window_memory + PAGE));
	if (small.held_pages != 0)
		fail("building the pool counted a page as held", small.held_pages);
	first = erx_fiasco_pool_take(&small);
	second = erx_fiasco_pool_take(&small);
	if (first == 0 || second == 0 || first == second || small.free_pages != 0 ||
	    erx_fiasco_pool_take(&small) != 0)
		fail("the pool lost count", small.free_pages);
	if (small.held_pages != 2)
		fail("a take did not count the page as held", small.held_pages);
	for (size_t offset = 0; offset < PAGE; offset++)
		if (((uint8_t *)first)[offset] != 0 || ((uint8_t *)second)[offset] != 0)
			fail("a taken page is not zero", offset);
	erx_fiasco_pool_put(&small, first);
	if (small.held_pages != 1 || small.free_pages != 1)
		fail("a put did not take the page off the held count", small.held_pages);
	erx_fiasco_pool_put(&small, second);
	/* A page that was never taken: the count stays at 0 rather than wrap. */
	erx_fiasco_pool_put(&small, first + PAGE * 2);
	if (small.held_pages != 0 || small.free_pages != 3)
		fail("the held count wrapped", small.held_pages);
}

/* Where a table's effects landed, for the cases over more than one table. */
typedef struct label_map {
	uint32_t	label;
	uintptr_t	window;
	uint64_t	addr;
	uint32_t	prot;
} label_map_t;

static label_map_t label_maps[64];
static size_t label_nmaps;
/* Table 1's rights, by page: a map adds, as Fiasco's does. */
static uint32_t label_rights[16];
/*
 * Which of the 16 pages each label has mapped. Tables 1 and 2 start at AREA_START,
 * the object, labelled 3, at PAGE.
 */
static bool label_present[4][16];

static bool *
label_entry(uint32_t label, uint64_t addr)
{
	const uint64_t start = label == 3 ? PAGE : AREA_START;

	if (label == 0 || label > 3 || addr < start || (addr - start) / PAGE >= 16)
		fail("a label's effect outside its pages", addr);
	return (&label_present[label][(addr - start) / PAGE]);
}

/* Every label's pages unmapped, as a fresh world has them. */
static void
label_reset(void)
{
	memset(label_rights, 0, sizeof(label_rights));
	memset(label_present, 0, sizeof(label_present));
	label_nmaps = 0;
}

/*
 * A table 1 page whose mapping the kernel took away itself, as it does for every
 * mapping of an object whose capability was revoked: the core forgets it without an effect.
 */
static void
label_forget(uint64_t addr)
{
	*label_entry(1, addr) = false;
	label_rights[(addr - AREA_START) / PAGE] = 0;
}

static void
label_record(uint32_t label, uintptr_t window, uint64_t addr, uint32_t prot)
{
	if (label_nmaps == sizeof(label_maps) / sizeof(label_maps[0]))
		fail("too many maps", addr);
	label_maps[label_nmaps++] = (label_map_t){ .label = label, .window = window, .addr = addr, .prot = prot };
	if (label == 1) {
		label_rights[(addr - AREA_START) / PAGE] |= prot;
		if ((label_rights[(addr - AREA_START) / PAGE] & (RIGHT_W | RIGHT_X)) == (RIGHT_W | RIGHT_X))
			fail("an alias writable and executable at once", addr);
	}
}

/* A fresh map, the one effect the kernel charges, so the one it may refuse. */
static int
label_map(uint32_t label, uintptr_t window, uint64_t addr, uint32_t prot)
{
	bool *present = label_entry(label, addr);

	if (*present)
		fail("a map over a present entry", addr);
	if (maps_left == 0)
		return (ERX_ENOMEM);
	maps_left--;
	*present = true;
	label_record(label, window, addr, prot);
	return (0);
}

/* A raise of rights over a present entry takes no memory, so the kernel never refuses one. */
static void
label_raise(uint32_t label, uintptr_t window, uint64_t addr, uint32_t prot)
{
	if (!*label_entry(label, addr))
		fail("a raise where no page is mapped", addr);
	label_record(label, window, addr, prot);
}

/* As in Fiasco and the fake memory unit, taking away read takes the whole entry. */
static void
label_unmap(uint32_t label, uint64_t addr, uint64_t size, uint32_t rights)
{
	for (uint64_t at = addr; at < addr + size; at += PAGE) {
		bool *present = label_entry(label, at);

		if (!*present)
			fail("an unmap of nothing", at);
		if (label == 1)
			label_rights[(at - AREA_START) / PAGE] &= ~rights;
		if ((rights & ERX_PROT_R) != 0) {
			*present = false;
			if (label == 1)
				label_rights[(at - AREA_START) / PAGE] = 0;
		}
	}
}

static const erx_backend_vm_effects_t label_effects = { .map = label_map, .raise = label_raise, .unmap = label_unmap, .take = fake_take,
    .give = fake_give, .free_pages = fake_free_pages, .unmapped = fake_unmapped };

static void
label_no_unmap(uint32_t label, uint64_t addr, uint64_t size, uint32_t rights)
{
	(void)label;
	(void)addr;
	(void)size;
	(void)rights;
}

/* The label effects with an unmap that changes nothing, as after the kernel's own unmap of a revoked object. */
static const erx_backend_vm_effects_t forget_label_effects = { .map = label_map, .raise = label_raise,
    .unmap = label_no_unmap, .take = fake_take, .give = fake_give, .free_pages = fake_free_pages, .unmapped = fake_unmapped };

static int
table_call(erx_backend_vm_table_t *which, erx_backend_vm_op_t op, uint64_t addr, uint64_t size, uint32_t flags, uint32_t prot)
{
	const erx_backend_vm_request_t request = { .op = op, .addr = addr, .size = size, .flags = flags, .prot = prot };

	return (erx_backend_vm_call(which, &label_effects, &request, NULL));
}

/* Two tables and an object share one index: the same address names a page per label, and each clears alone. */
static void
check_labels(void)
{
	erx_backend_vm_table_t a, b, object;
	uintptr_t window_a, window_b, window_object;
	uint64_t full;

	current_case = "labels";
	world_reset(POOL_PAGES);
	full = pool.free_pages;
	erx_backend_vm_table_init(&a, 1, index_slots, SLOTS, AREA_START, AREA_START + 16 * PAGE, &records);
	erx_backend_vm_table_init(&b, 2, index_slots, SLOTS, AREA_START, AREA_START + 16 * PAGE, &records);
	erx_backend_vm_table_init(&object, 3, index_slots, SLOTS, PAGE, PAGE + 16 * PAGE, &records);
	if (table_call(&a, ERX_BACKEND_VM_RESERVE, AREA_START, 4 * PAGE, ERX_VM_FIXED, 0) != 0 ||
	    table_call(&b, ERX_BACKEND_VM_RESERVE, AREA_START, 4 * PAGE, ERX_VM_FIXED, 0) != 0 ||
	    table_call(&a, ERX_BACKEND_VM_COMMIT, AREA_START, PAGE, 0, 0) != 0 ||
	    table_call(&b, ERX_BACKEND_VM_COMMIT, AREA_START, PAGE, 0, 0) != 0)
		fail("two tables' calls were refused", 0);
	window_a = erx_backend_vm_window(&a, AREA_START);
	window_b = erx_backend_vm_window(&b, AREA_START);
	if (window_a == 0 || window_b == 0 || window_a == window_b)
		fail("two tables share a page", window_a);
	if (erx_backend_vm_window(&a, AREA_START + PAGE) != 0 || erx_backend_vm_window(&object, AREA_START) != 0)
		fail("a window for an uncommitted page", 0);
	if (table_call(&a, ERX_BACKEND_VM_DECOMMIT, AREA_START, PAGE, 0, 0) != 0 ||
	    erx_backend_vm_window(&b, AREA_START) != window_b)
		fail("one table's decommit reached another's page", window_b);

	if (table_call(&object, ERX_BACKEND_VM_RESERVE, PAGE, 2 * PAGE, ERX_VM_FIXED, 0) != 0 ||
	    table_call(&object, ERX_BACKEND_VM_COMMIT, PAGE, 2 * PAGE, 0, 0) != 0)
		fail("the object's pages were refused", 0);
	window_object = erx_backend_vm_window(&object, 2 * PAGE);
	label_nmaps = 0;
	if (erx_backend_vm_map_object(&a, &object, 3, &label_effects, AREA_START + 2 * PAGE, PAGE, PAGE, ERX_PROT_RW) != 0 ||
	    erx_backend_vm_map_object(&a, &object, 3, &label_effects, AREA_START + 3 * PAGE, PAGE, PAGE, ERX_PROT_RX) != 0)
		fail("two aliases of one page were refused", 0);
	if (label_nmaps != 2 || label_maps[0].window != window_object || label_maps[1].window != window_object ||
	    label_maps[0].label != 1 || label_maps[0].addr != AREA_START + 2 * PAGE || label_maps[0].prot != ERX_PROT_RW ||
	    label_maps[1].addr != AREA_START + 3 * PAGE || label_maps[1].prot != ERX_PROT_RX)
		fail("an alias landed wrong", label_nmaps);
	if (erx_backend_vm_map_object(&a, &object, 3, &label_effects, AREA_START + 2 * PAGE, PAGE, PAGE, ERX_PROT_RX) != ERX_EINVAL)
		fail("a map over a mapping passed", 0);
	label_nmaps = 0;
	if (erx_backend_vm_map_object(&a, &object, 3, &label_effects, AREA_START + 2 * PAGE, PAGE, 0, ERX_PROT_NONE) != ERX_EINVAL ||
	    erx_backend_vm_map_object(&a, &object, 3, &label_effects, AREA_START + 2 * PAGE, PAGE, 0, ERX_PROT_RW | ERX_PROT_RX) != ERX_EINVAL ||
	    erx_backend_vm_map_object(&a, &object, 3, &label_effects, AREA_START + 2 * PAGE, PAGE, 1, ERX_PROT_RW) != ERX_EINVAL ||
	    erx_backend_vm_map_object(&a, &object, 3, &label_effects, AREA_START + 8 * PAGE, PAGE, 0, ERX_PROT_RW) != ERX_ERANGE ||
	    erx_backend_vm_map_object(&a, &object, 3, &label_effects, AREA_START, PAGE, 2 * PAGE, ERX_PROT_RW) != ERX_ERANGE ||
	    erx_backend_vm_map_object(&a, &object, 3, &label_effects, AREA_START, 2 * PAGE, PAGE, ERX_PROT_RW) != ERX_ERANGE)
		fail("a bad alias passed", label_nmaps);
	if (table_call(&a, ERX_BACKEND_VM_COMMIT, AREA_START, PAGE, 0, 0) != 0 ||
	    erx_backend_vm_map_object(&a, &object, 3, &label_effects, AREA_START, PAGE, 0, ERX_PROT_RW) != ERX_EINVAL)
		fail("an alias over a committed page passed", label_nmaps);
	if (label_nmaps != 1)
		fail("a refused alias mapped", label_nmaps);

	erx_backend_vm_table_clear(&a, &label_effects);
	if (a.nranges != 0 || erx_backend_vm_window(&a, AREA_START) != 0 || erx_backend_vm_window(&b, AREA_START) != window_b ||
	    erx_backend_vm_window(&object, 2 * PAGE) != window_object)
		fail("clearing one table reached another's page", window_b);
	erx_backend_vm_table_clear(&b, &label_effects);
	erx_backend_vm_table_clear(&object, &label_effects);
	if (pool.free_pages != full)
		fail("the pool's count did not return", pool.free_pages);
	for (size_t slot = 0; slot < SLOTS; slot++)
		if (index_slots[slot].key != 0)
			fail("the index kept a cleared page", slot);
}

static int
map_into(erx_backend_vm_table_t *which, const erx_backend_vm_table_t *object, uint64_t page, uint64_t pages,
    uint64_t object_page, uint32_t prot)
{
	return (erx_backend_vm_map_object(which, object, 3, &label_effects, AREA_START + page * PAGE, pages * PAGE,
	    object_page * PAGE, prot));
}

/* A fresh table 1 of MAPPING_AREA pages, all reserved, beside an object of 4 committed pages, labelled 3. */
#define MAPPING_AREA	12u

static void
mappings_world(erx_backend_vm_table_t *a, erx_backend_vm_table_t *object)
{
	world_reset(POOL_PAGES);
	memset(unmapped_count, 0, sizeof(unmapped_count));
	erx_backend_vm_table_init(a, 1, index_slots, SLOTS, AREA_START, AREA_START + MAPPING_AREA * PAGE, &records);
	erx_backend_vm_table_init(object, 3, index_slots, SLOTS, PAGE, PAGE + 16 * PAGE, &records);
	if (table_call(object, ERX_BACKEND_VM_RESERVE, PAGE, 4 * PAGE, ERX_VM_FIXED, 0) != 0 ||
	    table_call(object, ERX_BACKEND_VM_COMMIT, PAGE, 4 * PAGE, 0, 0) != 0 ||
	    table_call(a, ERX_BACKEND_VM_RESERVE, AREA_START, MAPPING_AREA * PAGE, ERX_VM_FIXED, 0) != 0)
		fail("a mapping world was refused", 0);
}

static void
mappings_world_clear(erx_backend_vm_table_t *a, erx_backend_vm_table_t *object, uint64_t full)
{
	erx_backend_vm_table_clear(a, &label_effects);
	erx_backend_vm_table_clear(object, &label_effects);
	if (pool.free_pages != full)
		fail("the pool's count did not return", pool.free_pages);
	for (size_t slot = 0; slot < SLOTS; slot++)
		if (index_slots[slot].key != 0)
			fail("the index kept a cleared page", slot);
}

/*
 * Every range of a small table against one mapping at pages [2, 4), for each call
 * that can meet it: a commit or decommit that meets it is ERX_EINVAL, a protect
 * ERX_ENOTSUP, a release that cuts it ERX_EINVAL, each changing nothing, and a
 * release over all of it unmaps both pages and tells its object once.
 */
static void
check_mappings_every_range(void)
{
	static const erx_backend_vm_op_t ops[] = { ERX_BACKEND_VM_COMMIT, ERX_BACKEND_VM_DECOMMIT, ERX_BACKEND_VM_PROTECT,
	    ERX_BACKEND_VM_RELEASE };
	erx_backend_vm_table_t a, object;

	current_case = "mappings: every range against one mapping";
	world_reset(POOL_PAGES);
	const uint64_t full = pool.free_pages;
	for (size_t op = 0; op < sizeof(ops) / sizeof(ops[0]); op++)
		for (uint64_t first = 0; first < 6; first++)
			for (uint64_t past = first + 1; past <= 6; past++) {
				const bool meets = first < 4 && past > 2;
				const bool covers = first <= 2 && past >= 4;
				int expected = 0;
				int status;

				mappings_world(&a, &object);
				if (map_into(&a, &object, 2, 2, 0, ERX_PROT_RW) != 0)
					fail("the mapping was refused", 0);
				if (meets && ops[op] != ERX_BACKEND_VM_RELEASE)
					expected = ops[op] == ERX_BACKEND_VM_PROTECT ? ERX_ENOTSUP : ERX_EINVAL;
				else if (meets && !covers)
					expected = ERX_EINVAL;
				status = table_call(&a, ops[op], AREA_START + first * PAGE, (past - first) * PAGE, 0, ERX_PROT_R);
				checks++;
				if (status != expected)
					fail("a call against a mapping answered wrong", (uint64_t)status);
				if (meets && expected == 0) {
					if (a.nmappings != 0 || unmapped_count[3] != 1 || label_rights[2] != 0 || label_rights[3] != 0)
						fail("a release over a mapping left it", a.nmappings);
				} else if (a.nmappings != 1 || unmapped_count[3] != 0 || label_rights[2] != ERX_PROT_RW ||
				    label_rights[3] != ERX_PROT_RW) {
					fail("a call changed a mapping it did not cover", a.nmappings);
				}
				mappings_world_clear(&a, &object, full);
			}
}

/*
 * A map lands only on reserved addresses that hold neither a committed page nor a
 * mapping, within the object, and is recorded; refusals change nothing; a fixed
 * reserve over a whole mapping drops it as a release does; revoking an object with
 * effects that unmap nothing drops its records, as after the kernel's own unmap; and clearing the table drops the rest.
 */
static void
check_mappings(void)
{
	erx_backend_vm_table_t a, object;
	uint64_t full, before;

	current_case = "mappings";
	world_reset(POOL_PAGES);
	full = pool.free_pages;
	mappings_world(&a, &object);
	if (map_into(&a, &object, 2, 2, 0, ERX_PROT_RW) != 0 || map_into(&a, &object, 6, 1, 3, ERX_PROT_R) != 0)
		fail("two mappings were refused", 0);
	if (label_rights[2] != ERX_PROT_RW || label_rights[3] != ERX_PROT_RW || label_rights[6] != ERX_PROT_R ||
	    a.nmappings != 2 || erx_backend_vm_mappings_of(&a, 3) != 2)
		fail("two mappings landed wrong", a.nmappings);

	before = pool.free_pages;
	label_nmaps = 0;
	if (table_call(&a, ERX_BACKEND_VM_COMMIT, AREA_START + 8 * PAGE, PAGE, 0, 0) != 0)
		fail("a commit beside the mappings was refused", 0);
	label_nmaps = 0;
	if (map_into(&a, &object, 3, 2, 0, ERX_PROT_R) != ERX_EINVAL || map_into(&a, &object, 1, 2, 0, ERX_PROT_R) != ERX_EINVAL ||
	    map_into(&a, &object, 8, 1, 0, ERX_PROT_R) != ERX_EINVAL || map_into(&a, &object, 7, 2, 0, ERX_PROT_R) != ERX_EINVAL)
		fail("a map over a mapping or a committed page passed", label_nmaps);
	if (map_into(&a, &object, 9, 2, 3, ERX_PROT_R) != ERX_ERANGE ||
	    map_into(&a, &object, 9, 1, (UINT64_MAX & ~(PAGE - 1)) / PAGE, ERX_PROT_R) != ERX_ERANGE ||
	    map_into(&a, &object, MAPPING_AREA, 1, 0, ERX_PROT_R) != ERX_ERANGE ||
	    map_into(&a, &object, MAPPING_AREA - 1, 2, 0, ERX_PROT_R) != ERX_ERANGE)
		fail("a map past the object or the reserved addresses passed", label_nmaps);
	if (table_call(&a, ERX_BACKEND_VM_RESERVE, AREA_START + 3 * PAGE, PAGE, ERX_VM_FIXED, 0) != ERX_EINVAL)
		fail("a fixed reserve that cuts a mapping passed", 0);
	if (label_nmaps != 0 || a.nmappings != 2 || unmapped_count[3] != 0 || pool.free_pages != before - 1)
		fail("a refused call changed something", label_nmaps);

	if (table_call(&a, ERX_BACKEND_VM_RESERVE, AREA_START + 5 * PAGE, 3 * PAGE, ERX_VM_FIXED, 0) != 0 ||
	    a.nmappings != 1 || unmapped_count[3] != 1 || label_rights[6] != 0 || label_rights[2] != ERX_PROT_RW)
		fail("a fixed reserve over a whole mapping kept it", a.nmappings);
	erx_backend_vm_revoke_object(&a, &forget_label_effects, 3);
	if (a.nmappings != 0 || unmapped_count[3] != 1 || label_rights[2] != ERX_PROT_RW)
		fail("a revoke with no unmap kept a record or had an effect", a.nmappings);
	label_forget(AREA_START + 2 * PAGE);
	label_forget(AREA_START + 3 * PAGE);
	if (map_into(&a, &object, 2, 1, 0, ERX_PROT_RX) != 0 || map_into(&a, &object, 3, 1, 0, ERX_PROT_RW) != 0)
		fail("a map where a forgotten mapping was was refused", 0);
	erx_backend_vm_table_clear(&a, &label_effects);
	if (unmapped_count[3] != 3 || label_rights[2] != 0 || label_rights[3] != 0)
		fail("clearing a table did not drop its mappings", unmapped_count[3]);
	erx_backend_vm_table_clear(&object, &label_effects);
	if (pool.free_pages != full)
		fail("the pool's count did not return", pool.free_pages);
}

/*
 * Table 1 of mappings_world as a stopped task leaves it: two runs, [0, 5) and [6, 12), with
 * committed pages 0 (read-only), 1, 10 and 11, the object's pages 0 and 1 mapped at [2, 4)
 * and its pages 1 to 3 at [7, 10).
 */
static void
shed_world(erx_backend_vm_table_t *a, erx_backend_vm_table_t *object)
{
	mappings_world(a, object);
	if (table_call(a, ERX_BACKEND_VM_RELEASE, AREA_START + 5 * PAGE, PAGE, 0, 0) != 0 ||
	    table_call(a, ERX_BACKEND_VM_COMMIT, AREA_START, 2 * PAGE, 0, 0) != 0 ||
	    table_call(a, ERX_BACKEND_VM_PROTECT, AREA_START, PAGE, 0, ERX_PROT_R) != 0 ||
	    table_call(a, ERX_BACKEND_VM_COMMIT, AREA_START + 10 * PAGE, 2 * PAGE, 0, 0) != 0 ||
	    map_into(a, object, 2, 2, 0, ERX_PROT_RW) != 0 || map_into(a, object, 7, 3, 1, ERX_PROT_R) != 0)
		fail("a shed world was refused", 0);
}

/*
 * Emptying a table a piece at a time, at every cap from one page to more than the table:
 * each piece is the last run's last pages, at most the cap; it unmaps and gives back
 * every page it covers and changes none below it; a mapping reaching across its start
 * keeps its part below, and the object hears of a mapping exactly when its last part
 * goes; and the pieces end with no run, no mapping, and every page back.
 */
static void
check_shed(void)
{
	erx_backend_vm_table_t a, object;
	erx_backend_vm_range_t piece;

	current_case = "shed";
	for (uint64_t cap = 1; cap <= MAPPING_AREA + 1; cap++) {
		shed_world(&a, &object);
		while (erx_backend_vm_shed_piece(&a, cap, &piece)) {
			const erx_backend_vm_range_t last = *(const erx_backend_vm_range_t *)erx_backend_grow_table_at(&a.runs,
			    a.nranges - 1);
			const uint64_t first = (piece.start - AREA_START) / PAGE;
			const uint32_t records_before = erx_backend_vm_mappings_of(&a, 3);
			const uint32_t told_before = unmapped_count[3];
			uint32_t rights_below[MAPPING_AREA];
			uintptr_t windows_below[MAPPING_AREA];

			checks++;
			if (piece.end != last.end || piece.start < last.start || piece.start >= piece.end ||
			    (piece.end - piece.start) / PAGE > cap ||
			    (piece.start != last.start && (piece.end - piece.start) / PAGE != cap))
				fail("a piece is not the last run's last pages up to the cap", piece.start);
			for (uint64_t page = 0; page < first; page++) {
				rights_below[page] = label_rights[page];
				windows_below[page] = erx_backend_vm_window(&a, AREA_START + page * PAGE);
			}
			erx_backend_vm_shed(&a, &label_effects, &piece);
			for (uint64_t page = 0; page < first; page++)
				if (label_rights[page] != rights_below[page] ||
				    erx_backend_vm_window(&a, AREA_START + page * PAGE) != windows_below[page])
					fail("a shed changed a page below its piece", page);
			for (uint64_t page = first; page < (piece.end - AREA_START) / PAGE; page++)
				if (label_rights[page] != 0 || erx_backend_vm_window(&a, AREA_START + page * PAGE) != 0)
					fail("a shed left a page of its piece mapped or committed", page);
			if (unmapped_count[3] - told_before != records_before - erx_backend_vm_mappings_of(&a, 3))
				fail("an object heard of a mapping that is not gone, or not of one that is", cap);
		}
		if (a.nranges != 0 || a.nmappings != 0 || unmapped_count[3] != 2)
			fail("the pieces left a run or a mapping", cap);
		mappings_world_clear(&a, &object, POOL_PAGES);
	}
}

/*
 * The object rules (vm_rules.c) over every kind, code and sealed flag and protection,
 * judged by what each must never allow: nothing writes a paged object through a
 * mapping or after its seal, an unsealed one maps nowhere, only pool pages and a
 * sealed code object run, only the root makes code, a child is made only of an
 * immutable object's range and never runs, and nothing copies a JIT object. A map needs
 * the entry's MAP, and READ, WRITE or EXEC for each access its protection gives.
 */
static void
check_object_rules(void)
{
	static const uint32_t prots[] = { ERX_PROT_NONE, ERX_PROT_R, ERX_PROT_RW, ERX_PROT_RX };
	const erx_fiasco_vm_traits_t pages = { .kind = ERX_FIASCO_VM_PAGES };
	const erx_fiasco_vm_traits_t physical = { .kind = ERX_FIASCO_VM_PHYSICAL };
	const erx_fiasco_vm_traits_t jit = { .kind = ERX_FIASCO_VM_JIT };
	const erx_fiasco_vm_traits_t sealed = { .kind = ERX_FIASCO_VM_PAGED, .sealed = true };
	const uint64_t huge = UINT64_MAX - PAGE + 1;

	current_case = "object rules";
	for (int kind = ERX_FIASCO_VM_PAGES; kind <= ERX_FIASCO_VM_JIT; kind++)
		for (unsigned flags = 0; flags < 4; flags++) {
			const erx_fiasco_vm_traits_t object = { .kind = (erx_fiasco_vm_kind_t)kind, .code = (flags & 1) != 0,
			    .sealed = (flags & 2) != 0 };
			const bool paged = kind == ERX_FIASCO_VM_PAGED;
			const int copy = erx_fiasco_vm_copy_rule(object, pages);
			const int supply = erx_fiasco_vm_supply_rule(object, pages);
			const bool immutable = kind == ERX_FIASCO_VM_SLICE || (paged && object.sealed);
			const int child = erx_fiasco_vm_child_rule(object, 4 * PAGE, PAGE, 2 * PAGE);

			for (size_t index = 0; index < sizeof(prots) / sizeof(prots[0]); index++) {
				const uint32_t prot = prots[index];
				const int map = erx_fiasco_vm_map_rule(object, prot);
				const uint32_t rights = erx_fiasco_vm_map_rights(prot);

				if ((rights & ERX_HR_MAP) == 0 || ((rights & ERX_HR_READ) != 0) != (prot != ERX_PROT_NONE))
					fail("a map needs no MAP, or READ against its protection", prot);
				if (((rights & ERX_HR_WRITE) != 0) != (prot == ERX_PROT_RW))
					fail("a map's need of WRITE is not its protection's", prot);
				if (((rights & ERX_HR_EXEC) != 0) != (prot == ERX_PROT_RX))
					fail("a map's need of EXEC is not its protection's", prot);
				if (paged && !object.sealed && map == ERX_OK)
					fail("an unsealed paged object maps", prot);
				if (paged && prot == ERX_PROT_RW && map != ERX_ERIGHTS)
					fail("a paged object maps writable", flags);
				if (paged && !object.sealed && prot != ERX_PROT_RW && (prot != ERX_PROT_RX || object.code) &&
				    map != ERX_EBUSY)
					fail("an unsealed paged object's map is not busy", prot);
				if (paged && object.sealed && object.code && (prot == ERX_PROT_R || prot == ERX_PROT_RX) &&
				    map != ERX_OK)
					fail("a sealed code object does not map to run", prot);
				if (prot == ERX_PROT_RX && map == ERX_OK && kind != ERX_FIASCO_VM_PAGES && kind != ERX_FIASCO_VM_JIT &&
				    !(paged && object.code && object.sealed))
					fail("a map runs what may not run", (uint64_t)kind);
				if (kind == ERX_FIASCO_VM_CHILD && map != (prot == ERX_PROT_RX ? ERX_ERIGHTS : ERX_OK))
					fail("a child's map", prot);
				checks++;
			}
			if (immutable && child != ERX_OK)
				fail("a child of an immutable object refused", (uint64_t)child);
			if (!immutable && child != ERX_ETYPE)
				fail("a child of an object that may change accepted", (uint64_t)kind);
			if (paged && copy != ERX_ERIGHTS)
				fail("a paged object takes a copy", (uint64_t)copy);
			if (!paged && supply != ERX_ETYPE)
				fail("a supply into an object that is not paged", (uint64_t)kind);
			if (paged && object.sealed && supply != ERX_ERIGHTS)
				fail("a sealed object takes a supply", (uint64_t)supply);
			if (paged && !object.sealed && (supply != ERX_OK ||
			    erx_fiasco_vm_supply_rule(object, physical) != ERX_ETYPE))
				fail("an unsealed paged object's supply", (uint64_t)supply);
			const erx_fiasco_vm_seal_t seal = erx_fiasco_vm_seal_rule(object);

			if (seal.status != (paged ? ERX_OK : kind == ERX_FIASCO_VM_PAGES ? ERX_ENOTSUP : ERX_ETYPE))
				fail("a seal's status", (uint64_t)kind);
			if (paged && object.code && !object.sealed && !seal.coherent)
				fail("a code object sealed without making its pages coherent", flags);
			checks++;
		}
	for (unsigned root = 0; root < 2; root++) {
		if (erx_fiasco_vm_paged_rule(ERX_MEM_CODE | ERX_MEM_JIT, PAGE, root != 0) != ERX_EINVAL)
			fail("a writable code flag accepted", root);
		if (erx_fiasco_vm_paged_rule(ERX_MEM_CODE << 1, PAGE, root != 0) != ERX_EINVAL ||
		    erx_fiasco_vm_paged_rule(0, 0, root != 0) != ERX_EINVAL ||
		    erx_fiasco_vm_paged_rule(0, PAGE + 1, root != 0) != ERX_EINVAL)
			fail("a paged object's bad arguments accepted", root);
		if (erx_fiasco_vm_paged_rule(0, PAGE, root != 0) != ERX_OK)
			fail("a data object refused", root);
		checks += 4;
	}
	if (erx_fiasco_vm_paged_rule(ERX_MEM_CODE, PAGE, false) != ERX_ERIGHTS)
		fail("code made outside the root", 0);
	if (erx_fiasco_vm_paged_rule(ERX_MEM_CODE, PAGE, true) != ERX_OK)
		fail("the root refused code", 0);
	if (erx_fiasco_vm_child_rule(sealed, 4 * PAGE, 0, 4 * PAGE) != ERX_OK ||
	    erx_fiasco_vm_child_rule(sealed, 4 * PAGE, 3 * PAGE, PAGE) != ERX_OK)
		fail("a child of a range inside its parent refused", 0);
	if (erx_fiasco_vm_child_rule(sealed, 4 * PAGE, 3 * PAGE, 2 * PAGE) != ERX_ERANGE ||
	    erx_fiasco_vm_child_rule(sealed, 4 * PAGE, 4 * PAGE, PAGE) != ERX_ERANGE)
		fail("a child past its parent's end", 0);
	/* An offset and a size whose sum wraps to a page inside the parent. */
	if (erx_fiasco_vm_child_rule(sealed, huge, 2 * PAGE, huge) != ERX_ERANGE)
		fail("a child whose range wraps", 0);
	if (erx_fiasco_vm_child_rule(sealed, 4 * PAGE, 0, 0) != ERX_EINVAL ||
	    erx_fiasco_vm_child_rule(sealed, 4 * PAGE, 1, PAGE) != ERX_EINVAL ||
	    erx_fiasco_vm_child_rule(sealed, 4 * PAGE, 0, PAGE + 1) != ERX_EINVAL)
		fail("a child's bad arguments accepted", 0);
	if (erx_fiasco_vm_copy_rule(pages, jit) != ERX_ETYPE || erx_fiasco_vm_copy_rule(jit, pages) != ERX_ETYPE ||
	    erx_fiasco_vm_supply_rule((erx_fiasco_vm_traits_t){ .kind = ERX_FIASCO_VM_PAGED }, jit) != ERX_ETYPE)
		fail("a JIT object copied", 0);
	checks += 7;
}

/* A program entry's load at offset, file_size bytes of file_size + extra of memory, at prot. */
static erx_elf_load_t
program_load(uint64_t offset, uint64_t file_size, uint64_t extra, uint32_t prot)
{
	return ((erx_elf_load_t){ .source_offset = offset,
	    .segment = { .file_offset = offset, .file_size = file_size, .mem_size = file_size + extra, .prot = prot } });
}

/* Whether load, a value, shares. */
static bool
load_shares(erx_elf_load_t load, const uint8_t *file, uint64_t size)
{
	return (erx_fiasco_vm_program_shares(&load, file, size));
}

/*
 * Which segments of a program entry map from its slice (erx_fiasco_vm_program_shares):
 * read-only and read-execute ones on a page of their own, memory exactly their file
 * bytes, zero to their last page's end or to the file's end, past which the archive's
 * padding is zero. A start of a program laid out as the spawn bench's is (code 390,808
 * bytes, read-only data 37,784, data 5,392) copies the data segment's bytes and nothing
 * else.
 */
static void
check_program_shares(void)
{
	enum { CODE = 390808, RODATA = 37784, DATA = 5392 };
	const uint64_t rodata_at = (CODE + PAGE - 1) / PAGE * PAGE, data_at = rodata_at + (RODATA + PAGE - 1) / PAGE * PAGE;
	const uint64_t size = data_at + DATA;
	uint8_t *const file = calloc(1, (size_t)size);
	const erx_elf_load_t bench[] = { program_load(0, CODE, 0, ERX_PROT_RX), program_load(rodata_at, RODATA, 0, ERX_PROT_R),
	    program_load(data_at, DATA, 4 * PAGE, ERX_PROT_RW) };
	uint64_t copied = 0;

	current_case = "program_shares";
	if (file == NULL)
		fail("no memory for the program's file", size);
	memset(file, 0xd4, CODE);
	memset(file + rodata_at, 0x5a, RODATA);
	memset(file + data_at, 0x77, DATA);
	for (size_t at = 0; at < sizeof(bench) / sizeof(bench[0]); at++) {
		if (!erx_fiasco_vm_program_shares(&bench[at], file, size))
			copied += bench[at].segment.file_size;
	}
	printf("program copied %llu\n", (unsigned long long)copied);
	if (copied != DATA)
		fail("a start copied other than the data segment's bytes", copied);
	if (load_shares(program_load(data_at, DATA, 0, ERX_PROT_RW), file, size))
		fail("a writable program segment shared", data_at);
	if (load_shares(program_load(rodata_at, RODATA, PAGE, ERX_PROT_R), file, size))
		fail("a program segment with memory past its file bytes shared", rodata_at);
	/* The code's last page holds a byte past it, which a shared map would show the task. */
	file[CODE + 17] = 1;
	if (erx_fiasco_vm_program_shares(&bench[0], file, size))
		fail("a program segment shared over a nonzero tail", CODE + 17);
	/* A segment that ends the file shares its last page: the archive pads it with zeroes. */
	if (!load_shares(program_load(data_at, DATA, 0, ERX_PROT_R), file, size))
		fail("a read-only segment that ends the file was copied", data_at);
	free(file);
	checks += 6;
}

/* An index always has twice the slots of the pages it might hold, and fills whole pages. */
static void
check_layout(void)
{
	static const uint64_t sizes[] = { 1, 2, 128, 129, 256, 122188, UINT64_C(1) << 20 };

	current_case = "layout";
	for (size_t index = 0; index < sizeof(sizes) / sizeof(sizes[0]); index++) {
		const erx_backend_vm_layout_t layout = erx_backend_vm_layout(sizes[index]);

		if (layout.index_slots < 2 * sizes[index] ||
		    (layout.index_slots & (layout.index_slots - 1)) != 0 ||
		    layout.index_pages * PAGE != layout.index_slots * sizeof(erx_backend_vm_page_t) ||
		    layout.index_pages == 0)
			fail("the index does not suit the window", sizes[index]);
	}
}

/*
 * The contiguous pool against a table of what each page holds: every run from every
 * state that a sequence of small takes reaches, and the limit at each value around it.
 */
static void
check_contig_take(erx_fiasco_contig_t *pool, bool *held, uint32_t pages, uint32_t limit)
{
	uint32_t first, expected = ERX_FIASCO_CONTIG_NONE;

	for (uint32_t candidate = 0; expected == ERX_FIASCO_CONTIG_NONE && candidate + pages <= limit; candidate++) {
		bool free_run = true;

		for (uint32_t page = candidate; free_run && page < candidate + pages; page++)
			free_run = !held[page];
		if (free_run)
			expected = candidate;
	}
	first = erx_fiasco_contig_take(pool, pages, limit);
	if (!(first == expected))
		fail("contig: first fit, below the limit, over free pages", 0);
	if (first == ERX_FIASCO_CONTIG_NONE)
		return;
	for (uint32_t page = first; page < first + pages; page++)
		held[page] = true;
}

/*
 * A pool of the smallest order holds its own pages and no more: no run longer than
 * it, and no run past its end, whatever limit the caller gives.
 */
static void
check_contig_small(void)
{
	const uint32_t pages = (uint32_t)((UINT64_C(1) << ERX_FIASCO_CONTIG_ORDER_MIN) / ERX_PAGE_SIZE);
	erx_fiasco_contig_t small = { .pages = pages };

	if (!(erx_fiasco_contig_take(&small, pages + 1, UINT32_MAX) == ERX_FIASCO_CONTIG_NONE))
		fail("contig: a run longer than a small pool", 0);
	if (!(erx_fiasco_contig_take(&small, pages - 1, UINT32_MAX) == 0))
		fail("contig: first fit in a small pool", 0);
	if (!(erx_fiasco_contig_take(&small, 2, UINT32_MAX) == ERX_FIASCO_CONTIG_NONE))
		fail("contig: a run past a small pool's end", 0);
	if (!(erx_fiasco_contig_take(&small, 1, UINT32_MAX) == pages - 1))
		fail("contig: a small pool's last page", 0);
}

/*
 * How many of a pool's first pages lie whole inside a device's DMA window: the pool at
 * 16 MiB of 4096 pages, against windows that hold it all, end inside it (one byte short of
 * a page leaves that page out), end below it, start inside or above it, and the widest.
 */
static void
check_contig_reach(void)
{
	const uint64_t at = UINT64_C(16) << 20, page = ERX_PAGE_SIZE, pages = 4096;
	static const struct {
		uint64_t first, last;
		uint32_t reach;
	} cases[] = {
		{ 0, UINT64_C(0x3fffffff), 4096 },
		{ 0, UINT64_MAX, 4096 },
		{ 0, (UINT64_C(16) << 20) + 10 * ERX_PAGE_SIZE - 1, 10 },
		{ 0, (UINT64_C(16) << 20) + 10 * ERX_PAGE_SIZE - 2, 9 },
		{ 0, (UINT64_C(16) << 20) - 1, 0 },
		{ 0, 0, 0 },
		{ UINT64_C(16) << 20, UINT64_MAX, 4096 },
		{ (UINT64_C(16) << 20) + 1, UINT64_MAX, 0 },
		{ UINT64_C(1) << 30, UINT64_MAX, 0 },
	};

	current_case = "contiguous reach";
	for (size_t i = 0; i < sizeof(cases) / sizeof(cases[0]); i++)
		if (erx_fiasco_contig_reach(at, (uint32_t)pages, cases[i].first, cases[i].last) != cases[i].reach)
			fail("contig: the pages inside a window", i);
	if (erx_fiasco_contig_reach(UINT64_MAX - page * pages + 1, (uint32_t)pages, 0, UINT64_MAX) != pages)
		fail("contig: a pool ending at the top of the address space", 0);
}

/*
 * Every device's run of the pool lies inside its DMA range, on the 4 GB Raspberry Pi 4's
 * ranges as its firmware's tree gives them (docs/design-device-dma.md, "Where the Pi 4's
 * device memory lies"): EMMC2's first GiB, the VL805's 960 MiB below the bridge's
 * dma_limit and GENET's whole space. A 16 MiB pool low in the first RAM range serves all
 * three, each run wholly inside its range; one from 512 KiB below 960 MiB, whose first
 * MiB EMMC2 takes, gives the VL805 no run, since its next MiB ends past 960 MiB; one in
 * the second range, from 1 GiB, gives EMMC2 and the VL805 no run at
 * all, never pages they cannot reach.
 *
 * check_contig_reach holds erx_fiasco_contig_reach's arithmetic alone; this holds what the
 * root does with it, reach then take, on one pool per device. The ranges are the rows of
 * docs/design-device-dma.md's table as figures, since the tree that carries them is the
 * firmware's and no build input; a failure's case number is the pool's index times 8
 * plus the range's.
 */
static void
check_contig_pi4_ranges(void)
{
	static const struct {
		uint64_t first, last;
	} ranges[] = {
		{ 0, UINT64_C(0x3fffffff) },
		{ 0, UINT64_C(0x3bffffff) },
		{ 0, UINT64_MAX },
	};
	static const uint64_t pools[] = { UINT64_C(16) << 20, UINT64_C(0x3bf80000),
	    (UINT64_C(1) << 30) + (UINT64_C(16) << 20) };
	const uint32_t run = 256;

	current_case = "contiguous runs inside the Pi 4's ranges";
	for (size_t p = 0; p < sizeof(pools) / sizeof(pools[0]); p++) {
		erx_fiasco_contig_t pool = { .pages = ERX_FIASCO_CONTIG_PAGES };

		for (size_t r = 0; r < sizeof(ranges) / sizeof(ranges[0]); r++) {
			const uint32_t reach = erx_fiasco_contig_reach(pools[p], pool.pages, ranges[r].first, ranges[r].last);
			const uint32_t at = erx_fiasco_contig_take(&pool, run, reach);
			const uint64_t start = pools[p] + (uint64_t)at * ERX_PAGE_SIZE;
			const uint64_t end = start + (uint64_t)run * ERX_PAGE_SIZE - 1;

			if (at == ERX_FIASCO_CONTIG_NONE) {
				if (pools[p] + (uint64_t)run * ERX_PAGE_SIZE - 1 <= ranges[r].last)
					fail("contig: no run for a device whose range holds the pool's start", p * 8 + r);
				continue;
			}
			if (start < ranges[r].first || end > ranges[r].last)
				fail("contig: a run outside its device's range", p * 8 + r);
		}
	}
}

/*
 * The pool's order for a few declared totals, which FiascoVmTest holds to the
 * packer's Manifest::RootStartup.contiguous_pool_bytes: one line each, the total and
 * the pool's bytes, 0 for a total no pool holds.
 */
static void
print_contig_orders(void)
{
	static const uint64_t totals[] = { 0, 1, UINT64_C(1) << 20, UINT64_C(1310720), UINT64_C(2) << 20,
	    (UINT64_C(2) << 20) + 1, (UINT64_C(2) << 20) + ERX_PAGE_SIZE, UINT64_C(9) << 20, UINT64_C(16) << 20,
	    (UINT64_C(16) << 20) + 1, (UINT64_C(16) << 20) + ERX_PAGE_SIZE, UINT64_MAX };

	for (size_t at = 0; at < sizeof(totals) / sizeof(totals[0]); at++) {
		const unsigned order = erx_fiasco_contig_order(totals[at]);

		printf("contig pool %llu %llu\n", (unsigned long long)totals[at],
		    order == 0 ? 0ULL : (unsigned long long)(UINT64_C(1) << order));
	}
}

static void
check_contig(unsigned seed)
{
	erx_fiasco_contig_t pool = { .pages = ERX_FIASCO_CONTIG_PAGES };
	bool held[ERX_FIASCO_CONTIG_PAGES] = { false };

	current_case = "contiguous pool";
	if (!(erx_fiasco_contig_take(&pool, 0, ERX_FIASCO_CONTIG_PAGES) == ERX_FIASCO_CONTIG_NONE))
		fail("contig: an empty run", 0);
	if (!(erx_fiasco_contig_take(&pool, ERX_FIASCO_CONTIG_PAGES + 1, UINT32_MAX) == ERX_FIASCO_CONTIG_NONE))
		fail("contig: a run longer than the pool", 0);
	if (!(erx_fiasco_contig_take(&pool, 1, 0) == ERX_FIASCO_CONTIG_NONE))
		fail("contig: a limit below every page", 0);
	for (uint32_t pages = 1; pages <= ERX_FIASCO_CONTIG_PAGES; pages++) {
		erx_fiasco_contig_t alone = { .pages = ERX_FIASCO_CONTIG_PAGES };
		bool alone_held[ERX_FIASCO_CONTIG_PAGES] = { false };

		check_contig_take(&alone, alone_held, pages, ERX_FIASCO_CONTIG_PAGES);
		check_contig_take(&alone, alone_held, pages, ERX_FIASCO_CONTIG_PAGES);
	}
	srandom((unsigned)seed);
	for (uint32_t round = 0; round < 4000; round++) {
		const uint32_t pages = 1 + (uint32_t)random() % (round % 8 == 0 ? 256 : 8);
		const uint32_t limit = 1 + (uint32_t)random() % ERX_FIASCO_CONTIG_PAGES;

		check_contig_take(&pool, held, pages, limit);
	}
}

/*
 * A run written past the room the table took lands on no page: the core's record
 * lookup gives NULL there. Name it, since a fault prints nothing of its own.
 */
static void
roomless_write(int signal_number)
{
	static const char line[] = "a run written outside the table's room\n";

	(void)signal_number;
	(void)write(2, line, sizeof(line) - 1);
	_exit(1);
}

/*
 * The device window's ranges (erx_fiasco_device_window_take, _give) over eight pages:
 * first fit from the window's start, a gap too small passed over and never overlapped, a
 * given-back range taken again by the next take that fits it, the window's last page
 * taken and a take past its end refused, and a window emptied of every range whole again.
 */
static void
check_device_window(void)
{
	const uint64_t base = RUN_WINDOW;
	erx_fiasco_device_window_t window;
	uint64_t a, b, c, d, e, f;

	current_case = "device window";
	erx_fiasco_device_window_init(&window, base, base + 8 * PAGE, &records);
	if (erx_fiasco_device_window_take(&window, PAGE, &a) != ERX_OK || a != base ||
	    erx_fiasco_device_window_take(&window, 2 * PAGE, &b) != ERX_OK || b != base + PAGE ||
	    erx_fiasco_device_window_take(&window, PAGE, &c) != ERX_OK || c != base + 3 * PAGE)
		fail("ranges not placed first fit, apart, from the start", window.ntaken);
	erx_fiasco_device_window_give(&window, b);
	/* Two free pages below c: three pages go above it, and two take the freed range. */
	if (erx_fiasco_device_window_take(&window, 3 * PAGE, &d) != ERX_OK || d != base + 4 * PAGE)
		fail("a range overlaps a live one or passes a gap that holds it", d);
	if (erx_fiasco_device_window_take(&window, 2 * PAGE, &e) != ERX_OK || e != b)
		fail("a given-back range was not taken again", e);
	if (erx_fiasco_device_window_take(&window, 2 * PAGE, &f) != ERX_ENOMEM)
		fail("a take past the window's end was admitted", f);
	if (erx_fiasco_device_window_take(&window, PAGE, &f) != ERX_OK || f != base + 7 * PAGE)
		fail("the window's last page was not taken", f);
	erx_fiasco_device_window_give(&window, c);
	erx_fiasco_device_window_give(&window, a);
	erx_fiasco_device_window_give(&window, f);
	erx_fiasco_device_window_give(&window, d);
	erx_fiasco_device_window_give(&window, e);
	if (window.ntaken != 0 || erx_fiasco_device_window_take(&window, 8 * PAGE, &a) != ERX_OK || a != base)
		fail("an emptied window is not whole again", window.ntaken);
	erx_fiasco_device_window_give(&window, a);
	erx_backend_grow_table_clear(&window.taken);
	checks++;
}

/*
 * Tables over runs (erx_backend_vm_run_init): each address of a run's area is the run's
 * page at the same offset, its last page included and none past it or below it; a request
 * on one is refused; and none keys the page index, so more runs than the index has slots
 * leave the task table's commit and lookup ending as before. A mapping of a run's pages
 * puts the run's own pages in the task's space, and an offset past the run is refused.
 */
static void
check_run_tables(void)
{
	static erx_backend_vm_table_t runs[RUNS_MANY];
	const erx_backend_vm_request_t commit = { .op = ERX_BACKEND_VM_COMMIT, .addr = PAGE, .size = PAGE };
	erx_backend_vm_plan_t plan;

	current_case = "run tables";
	world_reset(POOL_PAGES);
	for (uint32_t run = 0; run < RUNS_MANY; run++) {
		const uint64_t first = RUN_WINDOW + (uint64_t)run * RUN_PAGES * PAGE;

		erx_backend_vm_run_init(&runs[run], (uintptr_t)first, PAGE, RUN_PAGES * PAGE, &records);
		for (uint64_t page = 0; page < RUN_PAGES; page++)
			if (erx_backend_vm_window(&runs[run], PAGE + page * PAGE) != first + page * PAGE)
				fail("a run's page is not the run's at its offset", page);
		if (erx_backend_vm_window(&runs[run], PAGE + RUN_PAGES * PAGE) != 0)
			fail("an address past a run's end has a page", run);
		if (erx_backend_vm_window(&runs[run], 0) != 0)
			fail("an address below a run's area has a page", run);
	}
	for (size_t slot = 0; slot < SLOTS; slot++)
		if (index_slots[slot].key != 0)
			fail("a run keyed the page index", slot);
	if (erx_backend_vm_plan(&runs[0], &commit, &plan) != ERX_EINVAL)
		fail("a request on a run was not refused", 0);
	if (call(ERX_BACKEND_VM_RESERVE, AREA_START, 4 * PAGE, ERX_VM_FIXED, 0, NULL) != 0 ||
	    call(ERX_BACKEND_VM_COMMIT, AREA_START, PAGE, 0, 0, NULL) != 0 || erx_backend_vm_window(&table, AREA_START) == 0)
		fail("the task table's commit and lookup beside the runs", 0);
	if (erx_backend_vm_map_object(&table, &runs[1], 1, &effects, AREA_START + PAGE, 2 * PAGE, (RUN_PAGES - 2) * PAGE,
	    ERX_PROT_RW) != 0 || mmu[1].window != RUN_WINDOW + (2 * RUN_PAGES - 2) * PAGE ||
	    mmu[2].window != RUN_WINDOW + (2 * RUN_PAGES - 1) * PAGE)
		fail("a mapping of a run's last pages shows other pages", mmu[1].window);
	if (erx_backend_vm_map_object(&table, &runs[1], 1, &effects, AREA_START + 3 * PAGE, PAGE, RUN_PAGES * PAGE,
	    ERX_PROT_RW) != ERX_ERANGE)
		fail("a mapping past a run's end was not refused", 0);
	erx_backend_vm_table_clear(&table, &effects);
	unmapped_count[1] = 0;
	checks++;
}

static void
no_unmap(uint32_t label, uint64_t addr, uint64_t size, uint32_t rights)
{
	(void)label;
	(void)addr;
	(void)size;
	(void)rights;
}

/* The fake memory unit's effects, but with an unmap that leaves it alone, as after the kernel's own unmap. */
static const erx_backend_vm_effects_t forget_effects = { .map = fake_map, .raise = fake_raise, .unmap = no_unmap,
    .take = fake_take, .give = fake_give, .free_pages = fake_free_pages, .unmapped = fake_unmapped };

/* The kernel's unmap of a run's pages from every other space: each mapping of them goes, whichever record made it. */
static void
kernel_unmap_run(const erx_backend_vm_table_t *object)
{
	for (size_t page = 0; page < RANDOM_AREA_PAGES; page++)
		for (uint64_t offset = 0; offset < RUN_PAGES * PAGE; offset += PAGE)
			if (mmu[page].window != 0 && mmu[page].window == erx_backend_vm_window(object, PAGE + offset))
				mmu[page] = (mmu_page_t){ 0 };
}

/* A revoke of the object at this record index as liberx/backend/fiasco/vm.c makes it for the object's kind. */
static void
object_revoke(erx_fiasco_vm_kind_t kind, const erx_backend_vm_table_t *object, uint32_t index)
{
	if (erx_fiasco_vm_revoke_by_records(kind)) {
		erx_backend_vm_revoke_object(&table, &effects, index);
		return;
	}
	kernel_unmap_run(object);
	erx_backend_vm_revoke_object(&table, &forget_effects, index);
}

/*
 * Two slices over the same archive pages, each mapped once: revoking the first unmaps
 * its own records' ranges and drops them, telling no object of a mapping gone, and the
 * second's mapping of the same pages stays, as it would not if the slice's pages were
 * unmapped from every space.
 */
static void
check_slice_revoke(void)
{
	erx_backend_vm_table_t first, second;

	current_case = "slice revoke";
	world_reset(POOL_PAGES);
	memset(unmapped_count, 0, sizeof(unmapped_count));
	erx_backend_vm_run_init(&first, (uintptr_t)RUN_WINDOW, PAGE, RUN_PAGES * PAGE, &records);
	erx_backend_vm_run_init(&second, (uintptr_t)RUN_WINDOW, PAGE, RUN_PAGES * PAGE, &records);
	if (call(ERX_BACKEND_VM_RESERVE, AREA_START, 8 * PAGE, ERX_VM_FIXED, 0, NULL) != 0 ||
	    erx_backend_vm_map_object(&table, &first, 1, &effects, AREA_START + PAGE, 2 * PAGE, 0, ERX_PROT_R) != 0 ||
	    erx_backend_vm_map_object(&table, &second, 2, &effects, AREA_START + 5 * PAGE, 2 * PAGE, 0, ERX_PROT_R) != 0)
		fail("two slices' mappings were refused", 0);
	object_revoke(ERX_FIASCO_VM_SLICE, &first, 1);
	checks++;
	if (mmu[1].window != 0 || mmu[2].window != 0 || erx_backend_vm_mappings_of(&table, 1) != 0)
		fail("a revoked slice's mapping stayed", mmu[1].window);
	if (mmu[5].window != RUN_WINDOW || mmu[6].window != RUN_WINDOW + PAGE || mmu[5].rights != ERX_PROT_R ||
	    erx_backend_vm_mappings_of(&table, 2) != 1)
		fail("a revoke of one slice took the other's mapping of the same pages", mmu[5].window);
	if (unmapped_count[1] != 0 || unmapped_count[2] != 0)
		fail("a revoke told an object of a mapping gone", unmapped_count[1]);
	erx_backend_vm_table_clear(&table, &effects);
	unmapped_count[2] = 0;
}

/* A page's kind in a refusal case: a core state, or a hole, which only a commit passes over. */
#define REFUSAL_KINDS	PAGE_KINDS

/*
 * Fiasco's answers to a charged step: success, the quota's own refusal, and every
 * other error, which is the root's defect and must never pass for a refusal.
 */
static void
check_charge_verdicts(void)
{
	enum { REFUSAL = -2016 };
	static const int64_t defects[] = { -1, -12, -22, REFUSAL + 1, REFUSAL - 1, INT64_MIN };

	current_case = "charge verdicts";
	if (erx_fiasco_charge_verdict(0, REFUSAL) != ERX_FIASCO_CHARGE_TAKEN ||
	    erx_fiasco_charge_verdict(7, REFUSAL) != ERX_FIASCO_CHARGE_TAKEN)
		fail("a charged step Fiasco took was not taken", 0);
	if (erx_fiasco_charge_verdict(REFUSAL, REFUSAL) != ERX_FIASCO_CHARGE_REFUSED)
		fail("the quota's refusal was not a refusal", 0);
	for (size_t i = 0; i < sizeof(defects) / sizeof(defects[0]); i++) {
		if (erx_fiasco_charge_verdict(defects[i], REFUSAL) != ERX_FIASCO_CHARGE_DEFECT)
			fail("a status other than the quota's refusal passed for one", (uint64_t)defects[i]);
		checks++;
	}
}

/*
 * sigma0's answers to an I/O-memory map into the root (docs/design-fiasco.md, "The
 * construction"): every chunk mapped; the root's quota refusing a chunk's page table or
 * mapping node, after some chunks or none, which arrives as the library's IPC failure with the
 * receive's map failure in the error word; sigma0's refusal of a range it does not hold, RAM
 * among them, also with the map failure an earlier refusal left in the error word; and every
 * other answer, a defect of the root's, which must never pass for either refusal: a
 * misaligned request, an IPC failure of another kind, and a status the library never gives.
 */
static void
check_iomem_verdicts(void)
{
	enum { IPC = ERX_FIASCO_SIGMA0_IPC_FAILED };
	static const struct {
		int64_t library;
		uint64_t error;
		const char *what;
	} defects[] = {
		{ -1, 0, "a misaligned request passed for the quota's refusal" },
		{ -1, ERX_FIASCO_IPC_RECEIVE_MAP_FAILED, "a misaligned request passed for the quota's refusal" },
		{ IPC, 0, "an IPC failure other than the receive's map failure passed for the quota's refusal" },
		{ IPC, ERX_FIASCO_IPC_RECEIVE_MAP_FAILED - 1, "an IPC failure other than the receive's map failure passed for the quota's refusal" },
		{ IPC, 0x04, "an IPC failure other than the receive's map failure passed for the quota's refusal" },
		{ IPC, 0x13, "an IPC failure other than the receive's map failure passed for the quota's refusal" },
		{ 1, 0, "a status sigma0's library never gives passed" }
	};

	current_case = "sigma0 map verdicts";
	if (erx_fiasco_charge_iomem_verdict(0, 0) != ERX_FIASCO_CHARGE_TAKEN ||
	    erx_fiasco_charge_iomem_verdict(0, ERX_FIASCO_IPC_RECEIVE_MAP_FAILED) != ERX_FIASCO_CHARGE_TAKEN)
		fail("a sigma0 map every chunk of which was mapped was not taken", 0);
	if (erx_fiasco_charge_iomem_verdict(IPC, ERX_FIASCO_IPC_RECEIVE_MAP_FAILED) != ERX_FIASCO_CHARGE_REFUSED)
		fail("the quota's refusal of a sigma0 map was not a refusal", 0);
	if (erx_fiasco_charge_iomem_verdict(ERX_FIASCO_SIGMA0_UNHELD, 0) != ERX_FIASCO_CHARGE_UNHELD ||
	    erx_fiasco_charge_iomem_verdict(ERX_FIASCO_SIGMA0_UNHELD, ERX_FIASCO_IPC_RECEIVE_MAP_FAILED) != ERX_FIASCO_CHARGE_UNHELD)
		fail("sigma0's refusal of a range it does not hold was not one", 0);
	for (size_t i = 0; i < sizeof(defects) / sizeof(defects[0]); i++) {
		if (erx_fiasco_charge_iomem_verdict(defects[i].library, defects[i].error) != ERX_FIASCO_CHARGE_DEFECT)
			fail(defects[i].what, defects[i].error);
		checks++;
	}
}

/*
 * The flexpage planner over every run of up to FPAGE_PAGES pages from every page below
 * FPAGE_PAGES, from a high aligned base and from just below the top of the address
 * space: the flexpages tile the run exactly, each a page at least and aligned to its
 * size, and there are no more than the fewest any tiling by aligned powers of two
 * allows, a count found here by search rather than by the planner's rule.
 */
#define FPAGE_PAGES	96u

static unsigned
fewest_blocks(uint64_t first, uint64_t pages)
{
	unsigned best[FPAGE_PAGES + 1];

	best[pages] = 0;
	for (uint64_t at = pages; at-- > 0;) {
		best[at] = UINT32_MAX;
		for (uint64_t block = 1; block <= pages - at; block *= 2)
			if ((first + at) % block == 0 && best[at + block] + 1 < best[at])
				best[at] = best[at + block] + 1;
	}
	return (best[0]);
}

static void
fpage_run_check(uint64_t first, uint64_t pages)
{
	const uint64_t end = (first + pages) * PAGE;
	uint64_t count = 0;

	for (uint64_t at = first * PAGE; at < end; count++) {
		const unsigned order = erx_fiasco_vm_fpage_order(at, end);
		const uint64_t size = UINT64_C(1) << order;

		if (size < PAGE)
			fail("a flexpage below a page", at);
		if (at % size != 0)
			fail("a flexpage off its alignment", at);
		if (size > end - at)
			fail("a flexpage past its run's end", at);
		at += size;
	}
	if (count > fewest_blocks(first, pages))
		fail("more flexpages than the fewest tiling", first * PAGE);
	checks++;
}

static void
check_fpage_orders(void)
{
	const uint64_t bases[] = { 0, AREA_START / PAGE, (UINT64_MAX / PAGE + 1) - 2 * FPAGE_PAGES };

	current_case = "flexpages";
	for (size_t base = 0; base < sizeof(bases) / sizeof(bases[0]); base++)
		for (uint64_t first = 0; first < FPAGE_PAGES; first++)
			for (uint64_t pages = 1; pages <= FPAGE_PAGES; pages++)
				fpage_run_check(bases[base] + first, pages);
}

/*
 * The kernel calls of an mmap and a munmap of n anonymous pages as the posix layer makes
 * them (musl's mmap: a reserve, then a protect to read-write; its munmap: a release). The
 * mmap maps each page once, n kernel calls, and unmaps nothing; the munmap maps nothing
 * and unmaps the committed run as the fewest flexpages: one for an aligned power of two,
 * at most 2 log2(n + 1) for any run.
 */
static void
check_call_counts(void)
{
	static const struct {
		uint64_t first, pages, unmaps;
	} cases[] = { { 0, 1, 1 }, { 0, 64, 1 }, { 1, 64, 7 }, { 0, 96, 2 }, { 5, 3, 2 } };

	current_case = "call counts";
	for (size_t at = 0; at < sizeof(cases) / sizeof(cases[0]); at++) {
		const uint64_t addr = AREA_START + cases[at].first * PAGE, size = cases[at].pages * PAGE;
		uint64_t got;

		world_reset(POOL_PAGES);
		if (call(ERX_BACKEND_VM_RESERVE, addr, size, ERX_VM_FIXED, ERX_PROT_NONE, &got) != 0)
			fail("a reserve for the counts refused", addr);
		kernel_maps = kernel_unmaps = 0;
		if (call(ERX_BACKEND_VM_PROTECT, addr, size, 0, ERX_PROT_RW, NULL) != 0)
			fail("an mmap's protect refused", addr);
		if (kernel_maps != cases[at].pages || kernel_unmaps != 0)
			fail("an mmap of n pages took other than n kernel calls", kernel_maps + kernel_unmaps);
		kernel_maps = kernel_unmaps = 0;
		if (call(ERX_BACKEND_VM_RELEASE, addr, size, 0, ERX_PROT_NONE, NULL) != 0)
			fail("a munmap refused", addr);
		if (kernel_maps != 0 || kernel_unmaps != cases[at].unmaps)
			fail("a munmap took other than its fewest flexpages", kernel_maps + kernel_unmaps);
		for (uint64_t page = 0; page < RANDOM_AREA_PAGES; page++)
			if (mmu[page].window != 0)
				fail("a munmap left a page mapped", AREA_START + page * PAGE);
		checks++;
	}
}

/*
 * Every three-page range of every kind, committed or protected to each mapped state,
 * with the kernel refusing each fresh map the call makes in turn: the call answers
 * ERX_ENOMEM and changes nothing, the pool holding every page it took. The same call
 * then made without a refusal moves every page, so the records were left true too.
 */
static void
check_refused_maps(void)
{
	enum { PAGES = 3 };
	static const int targets[] = { ERX_BACKEND_PAGE_R, ERX_BACKEND_PAGE_RW, ERX_BACKEND_PAGE_RX, -1 };
	unsigned refusals = 0;

	current_case = "refused maps";
	for (unsigned combo = 0; combo < REFUSAL_KINDS * REFUSAL_KINDS * REFUSAL_KINDS; combo++) {
		const int kinds[PAGES] = { (int)(combo % REFUSAL_KINDS), (int)(combo / REFUSAL_KINDS % REFUSAL_KINDS),
		    (int)(combo / (REFUSAL_KINDS * REFUSAL_KINDS)) };
		const bool holes = kinds[0] == PAGE_HOLE || kinds[1] == PAGE_HOLE || kinds[2] == PAGE_HOLE;

		for (size_t which = 0; which < sizeof(targets) / sizeof(targets[0]); which++) {
			/* -1 is a commit, which makes every page read-write and passes over holes. */
			const bool commit = targets[which] < 0;
			const int target = commit ? ERX_BACKEND_PAGE_RW : targets[which];

			if (holes && !commit)
				continue;
			for (uint64_t accepted = 0; accepted < PAGES; accepted++) {
				model_page_t model[PAGES];
				uint64_t word = 0, fresh = 0;
				int status;

				world_reset(POOL_PAGES);
				world_build(model, kinds, PAGES, &word);
				for (size_t index = 0; index < PAGES; index++)
					if ((kinds[index] == ERX_BACKEND_PAGE_UNCOMMITTED || kinds[index] == ERX_BACKEND_PAGE_NONE))
						fresh++;
				maps_left = accepted;
				status = commit ? call(ERX_BACKEND_VM_COMMIT, AREA_START, PAGES * PAGE, 0, 0, NULL) :
				    call(ERX_BACKEND_VM_PROTECT, AREA_START, PAGES * PAGE, 0, prot_of(target), NULL);
				maps_left = UINT64_MAX;
				if (status != (accepted < fresh ? ERX_ENOMEM : 0))
					fail("a call met a refused map with the wrong status", (uint64_t)status);
				if (status == 0) {
					for (size_t index = 0; index < PAGES; index++)
						model_page_move(&model[index], target);
					world_check(model, PAGES, POOL_PAGES);
					continue;
				}
				refusals++;
				world_check(model, PAGES, POOL_PAGES);
				status = commit ? call(ERX_BACKEND_VM_COMMIT, AREA_START, PAGES * PAGE, 0, 0, NULL) :
				    call(ERX_BACKEND_VM_PROTECT, AREA_START, PAGES * PAGE, 0, prot_of(target), NULL);
				if (status != 0)
					fail("the call after a refused one was refused", (uint64_t)status);
				for (size_t index = 0; index < PAGES; index++)
					model_page_move(&model[index], target);
				world_check(model, PAGES, POOL_PAGES);
			}
		}
	}
	if (refusals == 0)
		fail("no call met a refused map", 0);
}

/* An object map the kernel refuses part way leaves no page mapped and no record, and the same map then succeeds. */
static void
check_refused_object_map(void)
{
	erx_backend_vm_table_t a, object;

	current_case = "refused object map";
	world_reset(POOL_PAGES);
	erx_backend_vm_table_init(&a, 1, index_slots, SLOTS, AREA_START, AREA_START + 16 * PAGE, &records);
	erx_backend_vm_table_init(&object, 3, index_slots, SLOTS, PAGE, PAGE + 16 * PAGE, &records);
	if (table_call(&a, ERX_BACKEND_VM_RESERVE, AREA_START, 4 * PAGE, ERX_VM_FIXED, 0) != 0 ||
	    table_call(&object, ERX_BACKEND_VM_RESERVE, PAGE, 4 * PAGE, ERX_VM_FIXED, 0) != 0 ||
	    table_call(&object, ERX_BACKEND_VM_COMMIT, PAGE, 4 * PAGE, 0, 0) != 0)
		fail("the refused map's setup was refused", 0);
	maps_left = 2;
	if (erx_backend_vm_map_object(&a, &object, 3, &label_effects, AREA_START, 4 * PAGE, 0, ERX_PROT_RW) != ERX_ENOMEM)
		fail("a refused object map was not answered ERX_ENOMEM", 0);
	maps_left = UINT64_MAX;
	for (unsigned page = 0; page < 4; page++)
		if (label_rights[page] != 0)
			fail("a refused object map left a page mapped", page);
	if (a.nmappings != 0)
		fail("a refused object map left its record", a.nmappings);
	if (erx_backend_vm_map_object(&a, &object, 3, &label_effects, AREA_START, 4 * PAGE, 0, ERX_PROT_RW) != 0)
		fail("the map after a refused one was refused", 0);
	for (unsigned page = 0; page < 4; page++)
		if (label_rights[page] != ERX_PROT_RW)
			fail("the map after a refused one left a page unmapped", page);
	erx_backend_vm_table_clear(&a, &label_effects);
	erx_backend_vm_table_clear(&object, &label_effects);
}

int
main(int argc, char **argv)
{
	const unsigned seed = argc > 1 ? (unsigned)strtoul(argv[1], NULL, 10) : 20261104u;

	signal(SIGSEGV, roomless_write);
	signal(SIGBUS, roomless_write);
	if (posix_memalign((void **)&window_memory, ERX_PAGE_SIZE, (size_t)(POOL_PAGES * PAGE)) != 0)
		return (1);
	check_pool();
	check_contig(seed);
	check_contig_small();
	check_contig_reach();
	check_contig_pi4_ranges();
	check_device_window();
	print_contig_orders();
	check_layout();
	check_object_rules();
	check_refusals();
	check_every_state_range_and_call();
	check_random_calls(seed, 20000);
	check_random_calls(seed + 1, 20000);
	check_steps_table();
	check_labels();
	check_run_tables();
	check_slice_revoke();
	check_mappings_every_range();
	check_mappings();
	check_shed();
	check_charge_verdicts();
	check_iomem_verdicts();
	check_refused_maps();
	check_fpage_orders();
	check_call_counts();
	check_refused_object_map();
	check_program_shares();
	erx_backend_grow_table_clear(&table.runs);
	if (records_held != 0)
		fail("record pages left after every table was cleared", records_held);
	printf("ok: %lu checks\n", checks);
	free(window_memory);
	return (0);
}

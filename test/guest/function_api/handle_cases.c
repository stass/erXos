/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * Handles to memory objects (docs/design-fiasco.md, "Capabilities in Fiasco's object
 * space", and its tests' table, docs/design-fiasco.md, "The backend's cases"), which
 * only native has calls for: hosted gets them with the rest of the handle rows. A
 * stale handle is told from a live one by a map two pages long, which the stale
 * handle's own object of one page refuses and the two-page object made after it
 * would take, so a handle that named its successor shows.
 *
 * generations must run before any other case destroys an object: every record is then
 * either live or never used, so its first object takes a record at generation 0, the
 * value a generation that wrapped would come back to.
 */

#include <stdbool.h>
#include <stdint.h>

#include "erx/abi.h"
#include "liberx/backend/api.h"
#include "liberx/backend/fiasco/object.h"
#include "liberx/backend/fiasco/service.h"
#include "liberx/backend/fiasco/thread.h"
#include "liberx/backend/fiasco/vm.h"
#include "liberx/backend/runtime_entry.h"
#include "test/guest/function_api/cases.h"

/* Closes a handle an integer-typed call returned (erx_cap_close takes erx_cap_t). */
static int
handle_close(uint64_t handle)
{
	return (erx_cap_close((erx_cap_t){ .raw = handle }));
}

bool	function_api_case_generations(void);
bool	function_api_case_stale_handle(void);
bool	function_api_case_dup_and_close(void);
bool	function_api_case_memory_where_another_belongs(void);
bool	function_api_case_call_rights(void);

#define PAGE	((uint64_t)ERX_PAGE_SIZE)

/* What a two-page map through mem answers, with nothing left mapped or reserved either way. */
static int
map_two_pages(uint64_t mem)
{
	uint64_t addr;
	int status;

	if (erx_vm_reserve(ERX_CAP_SELF, 0, 2 * PAGE, 0, &addr) != ERX_OK)
		return (ERX_ENOMEM);
	status = erx_vm_map(ERX_CAP_SELF, addr, 2 * PAGE, mem, 0, ERX_PROT_RW);
	if (erx_vm_release(ERX_CAP_SELF, addr, 2 * PAGE) != ERX_OK)
		return (ERX_EFAULT);
	return (status);
}

/* A record at its last generation retires when its object goes, and the next create takes another. */
/* Call table rows: `erx_cap_dup` (FD1, FD3, FD4, FD5, FD6) and `erx_mem_create` (FD5, FD9). */
bool
function_api_case_generations(void)
{
	uint64_t first, aged, next;

	if (erx_mem_create(ERX_CAP_SELF, PAGE, 0, &first) != ERX_OK || erx_object_destroy(first) != ERX_OK)
		return (false);
	erx_fiasco_test_object_age();
	if (erx_mem_create(ERX_CAP_SELF, PAGE, 0, &aged) != ERX_OK || erx_object_destroy(aged) != ERX_OK ||
	    erx_mem_create(ERX_CAP_SELF, 2 * PAGE, 0, &next) != ERX_OK)
		return (false);
	return (map_two_pages(first) == ERX_ESTALE && map_two_pages(aged) == ERX_ESTALE &&
	    handle_close(first) == ERX_ESTALE && handle_close(aged) == ERX_ESTALE && erx_object_destroy(next) == ERX_OK &&
	    handle_close(next) == ERX_ESTALE);
}

/* A handle value's entry number, its bits below the generation (abi/kernel.txt, "Capability values and tables"). */
static uint64_t
handle_entry(uint64_t handle)
{
	return (handle & ((UINT64_C(1) << ERX_CAP_SLOT_BITS) - 1));
}

/*
 * The space-create, image-map and pass wrappers pass a stale handle's lookup failure on
 * unchanged, whichever argument names it (docs/design-fiasco.md, "Handles").
 */
static bool
wrappers_stale(uint64_t gone)
{
	uint64_t gate, space = ERX_CAP_NULL, start;
	bool stale;

	if (erx_gate_create(ERX_CAP_SELF, &gate) != ERX_OK)
		return (false);
	/* erx_space_create(budget, parent, fault, label, flags, cap_limit): a stale parent, fault gate, budget. */
	stale = erx_space_create(ERX_CAP_SELF, gone, gate, 0, 0, 4, &space) == ERX_ESTALE &&
	    erx_space_create(ERX_CAP_SELF, ERX_CAP_SELF, gone, 0, 0, 4, &space) == ERX_ESTALE &&
	    erx_space_create(gone, ERX_CAP_SELF, gate, 0, 0, 4, &space) == ERX_ESTALE && space == ERX_CAP_NULL &&
	    erx_image_map(gone, ERX_CAP_NULL, 0, &start) == ERX_ESTALE && erx_cap_pass(ERX_CAP_SELF, gone, 1) == ERX_ESTALE;
	/* A wrapper that took the stale handle made a space: end it, so a failure leaves nothing behind. */
	if (space != ERX_CAP_NULL)
		(void)erx_object_destroy(space);
	return (handle_close(gate) == ERX_OK && stale);
}

/*
 * After a close, the old value is ERX_ESTALE once its entry holds a handle again, to a
 * memory object that a two-page map would take. Free entries are taken first in, first
 * out, so dups closed again go behind the closed entry and the dups reach it after at most
 * the table's free entries, fewer than ERX_CAPS_MAX. The successor comes first, so it
 * cannot take the closed entry itself. The wrappers refuse the closed value too: its entry
 * holds a live memory object, so a lookup that checked the kind first would answer ERX_ETYPE.
 */
static bool
stale_after_reuse(void)
{
	uint64_t closed, successor, copy = ERX_CAP_NULL;
	bool reused = false;

	if (erx_mem_create(ERX_CAP_SELF, 2 * PAGE, 0, &successor) != ERX_OK)
		return (false);
	if (erx_mem_create(ERX_CAP_SELF, PAGE, 0, &closed) != ERX_OK || handle_close(closed) != ERX_OK)
		return (false);
	for (uint32_t tries = 0; !reused && tries < ERX_CAPS_MAX; tries++) {
		if (erx_cap_dup(successor, UINT32_MAX, &copy) != ERX_OK)
			break;
		reused = handle_entry(copy) == handle_entry(closed);
		if (!reused && handle_close(copy) != ERX_OK)
			break;
	}
	return (reused && map_two_pages(closed) == ERX_ESTALE && wrappers_stale(closed) &&
	    handle_close(closed) == ERX_ESTALE &&
	    map_two_pages(copy) == ERX_OK && erx_object_destroy(successor) == ERX_OK && handle_close(copy) == ERX_ESTALE);
}

/*
 * A handle to a destroyed object is ERX_ESTALE, its entry freed by the destroy, so a close
 * of it is ERX_ESTALE too, in every wrapper that takes it; and it stays so once its record
 * holds a new object. A closed handle's old value stays so once its entry is taken again.
 */
/* Call table row: `erx_cap_dup` (FD1, FD3, FD4, FD5, FD6). */
bool
function_api_case_stale_handle(void)
{
	uint64_t gone, successor, copy;

	if (erx_mem_create(ERX_CAP_SELF, PAGE, 0, &gone) != ERX_OK || erx_object_destroy(gone) != ERX_OK)
		return (false);
	if (map_two_pages(gone) != ERX_ESTALE || erx_cap_dup(gone, UINT32_MAX, &copy) != ERX_ESTALE ||
	    erx_object_destroy(gone) != ERX_ESTALE || !wrappers_stale(gone))
		return (false);
	if (erx_mem_create(ERX_CAP_SELF, 2 * PAGE, 0, &successor) != ERX_OK)
		return (false);
	return (map_two_pages(gone) == ERX_ESTALE && erx_object_destroy(gone) == ERX_ESTALE &&
	    handle_close(gone) == ERX_ESTALE && erx_object_destroy(successor) == ERX_OK &&
	    handle_close(successor) == ERX_ESTALE && stale_after_reuse());
}

/*
 * A dup names the same object; the object outlives its first handle and goes with its
 * last, giving its pages back; a mapped object outlives every handle and goes with its
 * last mapping; and its creator destroys a mapped object, which revokes the mapping. A dup
 * of a dup is how this case sees a handle is good, since a map would keep the object.
 */
/* Call table rows: `erx_cap_dup` (FD1, FD3, FD4, FD5, FD6) and `erx_mem_create` (FD5, FD9). */
bool
function_api_case_dup_and_close(void)
{
	const uint64_t before = erx_vm_free_pages();
	uint64_t mem, copy, probe, mapped, addr, held, cost;

	if (erx_mem_create(ERX_CAP_SELF, 2 * PAGE, 0, &mem) != ERX_OK || erx_cap_dup(mem, UINT32_MAX, &copy) != ERX_OK || copy == mem ||
	    erx_vm_free_pages() >= before)
		return (false);
	if (handle_close(mem) != ERX_OK || erx_cap_dup(copy, UINT32_MAX, &probe) != ERX_OK || handle_close(probe) != ERX_OK ||
	    handle_close(mem) != ERX_ESTALE ||
	    handle_close(0) != ERX_ESTALE || erx_cap_dup(0, UINT32_MAX, &mem) != ERX_ESTALE)
		return (false);
	if (handle_close(copy) != ERX_OK || erx_vm_free_pages() != before)
		return (false);
	/* An object holds its range table's record pages as well as its data page: cost counts both. */
	cost = erx_vm_free_pages();
	if (erx_mem_create(ERX_CAP_SELF, PAGE, 0, &mapped) != ERX_OK)
		return (false);
	cost -= erx_vm_free_pages();
	if (erx_vm_reserve(ERX_CAP_SELF, 0, PAGE, 0, &addr) != ERX_OK ||
	    erx_vm_map(ERX_CAP_SELF, addr, PAGE, mapped, 0, ERX_PROT_RW) != ERX_OK)
		return (false);
	*(volatile uint64_t *)(uintptr_t)addr = 0x5eed;
	held = erx_vm_free_pages();
	if (handle_close(mapped) != ERX_OK || *(volatile uint64_t *)(uintptr_t)addr != 0x5eed || erx_vm_free_pages() != held ||
	    erx_vm_release(ERX_CAP_SELF, addr, PAGE) != ERX_OK || erx_vm_free_pages() != held + cost)
		return (false);
	/* The destroy revokes the mapping, so nothing reads the page after it; the release then finds no mapping. */
	if (erx_mem_create(ERX_CAP_SELF, PAGE, 0, &mapped) != ERX_OK || erx_vm_reserve(ERX_CAP_SELF, 0, PAGE, 0, &addr) != ERX_OK ||
	    erx_vm_map(ERX_CAP_SELF, addr, PAGE, mapped, 0, ERX_PROT_RW) != ERX_OK)
		return (false);
	held = erx_vm_free_pages();
	return (erx_object_destroy(mapped) == ERX_OK && erx_vm_free_pages() == held + cost &&
	    erx_vm_map(ERX_CAP_SELF, addr, PAGE, mapped, 0, ERX_PROT_RW) == ERX_ESTALE &&
	    erx_vm_release(ERX_CAP_SELF, addr, PAGE) == ERX_OK && handle_close(mapped) == ERX_ESTALE);
}

/*
 * A memory object where a call takes another (docs/design-fiasco.md, the admission
 * table): image_slice's image is the archive alone, named by ERX_CAP_NULL, so a memory
 * object there makes no slice, refused at admission with ERX_ERIGHTS since a shared
 * memory object's entry holds its kind's default set, which has no CARVE; and
 * time_set_offset names the time page alone, so another object reached through an entry
 * holding WRITE is ERX_ETYPE.
 */
/* Call table rows: `erx_image_slice` (FD10) and the time page row (FD27). */
bool
function_api_case_memory_where_another_belongs(void)
{
	uint64_t mem, slice = 0;
	bool passed;

	if (erx_mem_create(ERX_CAP_SELF, PAGE, 0, &mem) != ERX_OK)
		return (false);
	passed = erx_image_slice(ERX_CAP_SELF, mem, 0, 1, &slice) == ERX_ERIGHTS && slice == 0 &&
	    erx_time_set_offset((erx_cap_t){ .raw = mem }, 0) == ERX_ETYPE;
	if (slice != 0)
		(void)handle_close(slice);
	return (handle_close(mem) == ERX_OK && passed);
}

/*
 * Call rights, written from the admission table (docs/design-fiasco.md, "Handles") and
 * design-kernel.md's "Kernel calls", never from the wire's rows, so a right the wire
 * names wrongly shows here (docs/design-fiasco.md, "Verification"). Each call goes
 * through a duplicate of a full entry whose mask drops the one right the design names
 * for that argument, and answers ERX_ERIGHTS with nothing changed: no entry in any
 * table and no page taken. Each also goes through the full entry itself, so the dropped
 * right alone is what refuses it.
 */

/* What a refused call must leave as it was: the entries every table holds, and the free pages. */
typedef struct table_state {
	uint32_t	handles;
	uint64_t	pages;
} table_state_t;

static table_state_t
table_state(void)
{
	return ((table_state_t){ .handles = erx_fiasco_object_handles_used_all(), .pages = erx_vm_free_pages() });
}

/* What a step of the case answers, with the step named in the transcript when it failed. */
static bool
rights_step(const char *step, bool passed)
{
	if (!passed) {
		function_api_say("erx: function-api: call_rights: ");
		function_api_say(step);
		function_api_say(" failed\n");
	}
	return (passed);
}

/* Whether a call through an entry lacking a right answered ERX_ERIGHTS with the tables as before. */
static bool
rights_refused(const char *step, table_state_t before, int status)
{
	const table_state_t after = table_state();

	return (rights_step(step, status == ERX_ERIGHTS && after.handles == before.handles && after.pages == before.pages));
}

/* A duplicate of handle whose mask drops right alone, or 0 when the duplicate is refused. */
static uint64_t
rights_lacking(uint64_t handle, uint32_t right)
{
	uint64_t copy = 0;

	return (erx_cap_dup(handle, UINT32_MAX & ~right, &copy) == ERX_OK ? copy : 0);
}

/* Closes the handles a step made, each whether or not another's close failed. */
static void
rights_close(uint64_t first, uint64_t second)
{
	if (first != 0)
		(void)handle_close(first);
	if (second != 0)
		(void)handle_close(second);
}

/*
 * image_map's image: memory (MAP). This root runs with no archive and so makes no
 * slice; a memory object stands for one, since admission reads an argument's type and
 * rights alone, and the full entry passes it to the body's ERX_ETYPE for a memory
 * object that is no slice.
 */
static bool
rights_image_map(void)
{
	uint64_t mem, lacking, start;
	table_state_t before;
	bool passed;

	if (erx_mem_create(ERX_CAP_SELF, PAGE, 0, &mem) != ERX_OK)
		return (false);
	lacking = rights_lacking(mem, ERX_HR_MAP);
	before = table_state();
	passed = lacking != 0 && rights_refused("image_map", before, erx_image_map(ERX_CAP_SELF, lacking, 0, &start)) &&
	    erx_image_map(ERX_CAP_SELF, mem, 0, &start) == ERX_ETYPE;
	rights_close(lacking, mem);
	return (passed);
}

/*
 * mem_child's parent: memory (READ, CHILD), asked by the service request alone: the
 * function's own copy from the parent, which follows it, needs READ too, and would
 * refuse in the request's place were the request's row to lose it. A child the request
 * made wrongly is closed. The parent is sealed.
 */
static bool
rights_child_refused(const char *step, uint64_t parent)
{
	const erx_fiasco_mem_child_request_t request = { .caller = erx_fiasco_thread_self()->index, .parent.raw = parent,
	    .budget.raw = ERX_CAP_SELF, .offset = 0, .size = PAGE };
	const table_state_t before = table_state();
	erx_fiasco_reply_t reply = { .first = 0 };
	const int status = erx_fiasco_service_call(ERX_FIASCO_CALL_MEM_CHILD, &request, sizeof(request), &reply);

	if (status == ERX_OK)
		rights_close(reply.first, 0);
	return (rights_refused(step, before, status));
}

/*
 * mem_supply's and mem_seal's mem: memory (SUPPLY); then mem_child's parent without
 * READ, and without CHILD. The paged object refused a seal is still unsealed, which the
 * supply through the full entry after it shows, as a sealed object takes none; the
 * full entry's seal then makes it a parent, and the full entry's child goes through.
 */
static bool
rights_paged(void)
{
	uint64_t src = 0, paged = 0, lacking = 0, unread = 0, childless = 0, child = 0;
	table_state_t before;
	bool passed;

	if (erx_mem_create(ERX_CAP_SELF, PAGE, 0, &src) != ERX_OK || erx_mem_create_paged(ERX_CAP_SELF, PAGE, 0, &paged) != ERX_OK) {
		rights_close(src, 0);
		return (false);
	}
	lacking = rights_lacking(paged, ERX_HR_SUPPLY);
	unread = rights_lacking(paged, ERX_HR_READ);
	childless = rights_lacking(paged, ERX_HR_CHILD);
	passed = lacking != 0 && unread != 0 && childless != 0;

	before = table_state();
	passed = passed && rights_refused("mem_supply", before, erx_mem_supply(lacking, 0, src, 0, PAGE));
	before = table_state();
	passed = passed && rights_refused("mem_seal", before, erx_mem_seal(lacking));
	passed = passed && rights_step("still unsealed", erx_mem_supply(paged, 0, src, 0, PAGE) == ERX_OK);
	passed = passed && rights_step("seal", erx_mem_seal(paged) == ERX_OK);

	passed = passed && rights_child_refused("mem_child unread", unread);
	passed = passed && rights_child_refused("mem_child childless", childless);
	passed = passed && rights_step("child", erx_mem_child(paged, ERX_CAP_SELF, 0, PAGE, &child) == ERX_OK);
	rights_close(child, childless);
	rights_close(unread, lacking);
	rights_close(paged, src);
	return (passed);
}

/* mem_dma_addr's mem: memory (PHYS), on contiguous memory, the kind a device address is asked of. */
static bool
rights_dma_addr(void)
{
	uint64_t mem, lacking, addr;
	table_state_t before;
	bool passed;

	if (erx_mem_create_contiguous(ERX_CAP_SELF, 0, PAGE, 0, &mem) != ERX_OK)
		return (false);
	lacking = rights_lacking(mem, ERX_HR_PHYS);
	before = table_state();
	passed = lacking != 0 && rights_refused("mem_dma_addr", before, erx_mem_dma_addr(lacking, 0, &addr)) &&
	    erx_mem_dma_addr(mem, 0, &addr) == ERX_OK;
	rights_close(lacking, mem);
	return (passed);
}

/*
 * irq_bind's irq: IRQ object (BIND). A bound object binds again only within its own
 * group, a bind into another being ERX_ENOTSUP, so the full entry's bind into a second
 * group after the refused bind into the first shows the refused one left it unbound.
 */
static bool
rights_irq_bind(void)
{
	uint64_t irq = 0, lacking = 0, other = 0;
	table_state_t before;
	bool passed;

	if (erx_group_create(ERX_CAP_SELF, 0, &other) != ERX_OK || erx_irq_create(ERX_CAP_SELF, 0, ERX_IRQ_SOFT, 0, &irq, NULL) != ERX_OK) {
		rights_close(other, 0);
		return (false);
	}
	lacking = rights_lacking(irq, ERX_HR_BIND);
	before = table_state();
	passed = lacking != 0 && rights_refused("irq_bind", before, erx_irq_bind(lacking, function_api_group(), 1)) &&
	    rights_step("unbound", erx_irq_bind(irq, other, 1) == ERX_OK) && erx_irq_bind(irq, ERX_CAP_NULL, 0) == ERX_OK;
	rights_close(lacking, irq);
	rights_close(other, 0);
	return (passed);
}

/*
 * budget_create's parent: budget (CARVE). A budget the refused call made wrongly is closed.
 * Then the budget row's resize from the root: the one wall grows within the root's. The carved
 * budget is a wall, the one kind the row creates on Fiasco (an elastic kind is ERX_ENOTSUP). The
 * backend makes none of the row's other refusals (docs/track/fiasco.dl, "budgets are not walls").
 */
static bool
rights_carve(void)
{
	uint64_t budget, lacking, refused = 0, carved = 0;
	table_state_t before;
	bool passed;

	if (erx_budget_create(ERX_CAP_SELF, ERX_BUDGET_WALL, 4, 4, &budget) != ERX_OK)
		return (false);
	lacking = rights_lacking(budget, ERX_HR_CARVE);
	before = table_state();
	passed = lacking != 0 &&
	    rights_refused("budget_create", before, erx_budget_create(lacking, ERX_BUDGET_WALL, 1, 1, &refused)) &&
	    erx_budget_create(budget, ERX_BUDGET_WALL, 1, 1, &carved) == ERX_OK &&
	    rights_step("resize", erx_budget_resize(budget, 8, 8) == ERX_OK);
	rights_close(refused, carved);
	rights_close(lacking, budget);
	return (passed);
}

/*
 * Call table rows: `erx_image_slice` (FD10), `erx_mem_create_paged` (FD9), `erx_mem_child`,
 * `erx_mem_create_contiguous` (FD12, FD13), `erx_irq_create` (FD13, FD14, FD23) and `erx_budget_create` (FD25).
 */
bool
function_api_case_call_rights(void)
{
	const uint64_t before = erx_vm_free_pages();
	bool passed = rights_step("image_map", rights_image_map());

	/* Every call's step runs, so the transcript names each one that failed. */
	passed = rights_step("paged", rights_paged()) && passed;
	passed = rights_step("dma_addr", rights_dma_addr()) && passed;
	passed = rights_step("irq_bind", rights_irq_bind()) && passed;
	passed = rights_step("carve", rights_carve()) && passed;
	return (rights_step("pages", erx_vm_free_pages() == before) && passed);
}

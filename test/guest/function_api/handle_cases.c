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
#include "liberx/backend/fiasco/vm.h"
#include "liberx/backend/runtime_entry.h"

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
		if (erx_cap_dup(successor, &copy) != ERX_OK)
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
bool
function_api_case_stale_handle(void)
{
	uint64_t gone, successor, copy;

	if (erx_mem_create(ERX_CAP_SELF, PAGE, 0, &gone) != ERX_OK || erx_object_destroy(gone) != ERX_OK)
		return (false);
	if (map_two_pages(gone) != ERX_ESTALE || erx_cap_dup(gone, &copy) != ERX_ESTALE ||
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
bool
function_api_case_dup_and_close(void)
{
	const uint64_t before = erx_vm_free_pages();
	uint64_t mem, copy, probe, mapped, addr, held, cost;

	if (erx_mem_create(ERX_CAP_SELF, 2 * PAGE, 0, &mem) != ERX_OK || erx_cap_dup(mem, &copy) != ERX_OK || copy == mem ||
	    erx_vm_free_pages() >= before)
		return (false);
	if (handle_close(mem) != ERX_OK || erx_cap_dup(copy, &probe) != ERX_OK || handle_close(probe) != ERX_OK ||
	    handle_close(mem) != ERX_ESTALE ||
	    handle_close(0) != ERX_ESTALE || erx_cap_dup(0, &mem) != ERX_ESTALE)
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
 * object there is ERX_ETYPE and makes no slice; and time_set_offset names the time page
 * alone, so another object reached through an entry holding WRITE is ERX_ETYPE. The
 * image_slice half reaches its body because every memory object here holds the memory
 * type's whole rights mask, CARVE among them (object.c, erx_fiasco_object_create); once a
 * create records its kind's default set, admission answers it ERX_ERIGHTS instead.
 */
bool
function_api_case_memory_where_another_belongs(void)
{
	uint64_t mem, slice = 0;
	bool passed;

	if (erx_mem_create(ERX_CAP_SELF, PAGE, 0, &mem) != ERX_OK)
		return (false);
	passed = erx_image_slice(ERX_CAP_SELF, mem, 0, 1, &slice) == ERX_ETYPE && slice == 0 &&
	    erx_time_set_offset((erx_cap_t){ .raw = mem }, 0) == ERX_ETYPE;
	if (slice != 0)
		(void)handle_close(slice);
	return (handle_close(mem) == ERX_OK && passed);
}

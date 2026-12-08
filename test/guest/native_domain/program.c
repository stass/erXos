/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The tiny native program a domain of the native_domain suite runs
 * (test/guest/native_domain/guest.c). Its first thread's argument is its boot
 * page's address; the page's first argument word says what to do: "halt"
 * returns HALT_STATUS once the page reads as a domain's, "fault" stores
 * through a null pointer, "wait" sleeps until its domain is stopped, and
 * CODE_WORD followed by a code object's value in its table checks what the
 * session's copy allows (code_check), "space" asks for a domain's space
 * (space_check), "own_budget" asks for a sub-space (own_budget_check), and "slots"
 * looks for a task, factory, thread or scheduler capability in every slot (slots_check).
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "erx/abi.h"
#include "liberx/backend/api.h"
#include "liberx/backend/fiasco/service.h"
#include "liberx/backend/fiasco/task_start.h"
#include "test/guest/native_domain/modes.h"
#include "test/guest/native_domain/slot_probe.h"

/* Whether the release slice, mapped at the boot page's address, begins with RELEASE_TEXT. */
static bool
release_reads(const erx_boot_info_t *info)
{
	const char *text = (const char *)(uintptr_t)info->release_addr;

	if (info->release.raw == ERX_CAP_NULL || text == NULL)
		return (false);
	for (size_t at = 0; RELEASE_TEXT[at] != '\0'; at++)
		if (text[at] != RELEASE_TEXT[at])
			return (false);
	return (true);
}

/*
 * The session's copy of a code object, the value hex names in CODE_DIGITS
 * lower-case digits: it maps neither writable nor, unsealed, to run, and
 * does not destroy its object; it is filled from the release slice, sealed,
 * refuses a supply once sealed, and then maps to run with the bytes it was
 * filled with. HALT_STATUS, or CODE_STATUS plus the first refused step.
 */
static int64_t
code_check(const erx_boot_info_t *info, const char *hex)
{
	const uint64_t text = sizeof(RELEASE_TEXT) - 1;
	uint64_t code = 0, addr;
	const char *mapped;

	for (size_t at = 0; at < CODE_DIGITS; at++) {
		const char digit = hex[at];

		if (!((digit >= '0' && digit <= '9') || (digit >= 'a' && digit <= 'f')))
			return (CODE_STATUS + 1);
		code = code << 4 | (uint64_t)(digit <= '9' ? digit - '0' : digit - 'a' + 10);
	}
	if (erx_vm_reserve(ERX_CAP_SELF, 0, ERX_PAGE_SIZE, 0, &addr) != ERX_OK)
		return (CODE_STATUS + 2);
	if (erx_vm_map(ERX_CAP_SELF, addr, ERX_PAGE_SIZE, code, 0, ERX_PROT_RW) != ERX_ERIGHTS)
		return (CODE_STATUS + 3);
	if (erx_object_destroy(code) != ERX_ERIGHTS)
		return (CODE_STATUS + 4);
	if (erx_vm_map(ERX_CAP_SELF, addr, ERX_PAGE_SIZE, code, 0, ERX_PROT_RX) != ERX_EBUSY)
		return (CODE_STATUS + 5);
	if (erx_mem_supply(code, 0, info->release.raw, 0, text) != ERX_OK)
		return (CODE_STATUS + 6);
	if (erx_mem_seal(code) != ERX_OK)
		return (CODE_STATUS + 7);
	if (erx_mem_supply(code, 0, info->release.raw, 0, text) != ERX_ERIGHTS)
		return (CODE_STATUS + 8);
	if (erx_vm_map(ERX_CAP_SELF, addr, ERX_PAGE_SIZE, code, 0, ERX_PROT_RX) != ERX_OK)
		return (CODE_STATUS + 9);
	mapped = (const char *)(uintptr_t)addr;
	for (size_t at = 0; at < text; at++)
		if (mapped[at] != RELEASE_TEXT[at])
			return (CODE_STATUS + 10);
	return (HALT_STATUS);
}

/*
 * erx_space_create_domain is the root's alone (docs/design-fiasco.md, the admission
 * table's domain_space_create row): a domain's call answers ERX_ENOTSUP and makes no
 * task, so the space value the stub writes only on success stays ERX_CAP_NULL. Each
 * argument is one the domain's own rights admit: the budget its boot page names, which
 * the domain library gives ALLOC and SPACES because guest.c asks for this domain with
 * ERX_DOM_SPACES; its own space; a gate it makes for the faults; the app band. So with
 * the caller rule gone the root makes the task and the stub returns its space, rather
 * than admission refusing an argument. Fiasco's backend keeps no per-domain object
 * count yet (the object limits belong to the release build), so the space returned is
 * how the run sees a task made; the root's table and pages after the run (guest.c,
 * case_end) show that nothing outlived the domain. HALT_STATUS when refused; else
 * SPACE_STATUS plus 1 when no grant or gate could be made to ask with, plus 2 when the
 * root made a space, and SPACE_STATUS otherwise.
 */
static int64_t
space_check(const erx_boot_info_t *info)
{
	const erx_share_t grant = { .quota_ns = ERX_QUOTA_NONE, .cpuset = info->cpuset, .slice_us = ERX_SLICE_MIN_US };
	const erx_space_domain_t domain = { .band = ERX_BAND_APP, .space_band = ERX_BAND_APP };
	erx_grant_effective_t effective;
	uint64_t gate, space = ERX_CAP_NULL;
	int status;

	if (erx_grant_effective(&grant, info->cpuset, &effective) != NULL ||
	    erx_gate_create(info->budget.raw, &gate) != ERX_OK)
		return (SPACE_STATUS + 1);
	status = erx_space_create_domain(info->budget.raw, ERX_CAP_SELF, gate, 0, 0, ERX_PROGRAM_CAP_LIMIT, &domain,
	    &effective, &space);
	(void)erx_cap_close((erx_cap_t){ .raw = gate });
	if (status == ERX_ENOTSUP && space == ERX_CAP_NULL)
		return (HALT_STATUS);
	return (status == ERX_OK && space != ERX_CAP_NULL ? SPACE_STATUS + 2 : SPACE_STATUS);
}

/*
 * What a domain's own budget allows (docs/design-system.md, "Authority"): SPACES only
 * where the system domain gave it, on the budget it installed. ERX_CAP_SELF as a
 * budget, the budget the domain's space is charged to, carries ALLOC alone in a task
 * (docs/design-fiasco.md, "Reserved values"), so a sub-space asked for with it is
 * ERX_ERIGHTS whatever the domain holds; one asked for with the installed budget is
 * made exactly when the boot page names a sub-space group, which the domain library
 * gives with SPACES. A sub-space made stays for the domain's end to take (guest.c,
 * case_end). HALT_STATUS, else OWN_BUDGET_STATUS plus the step that failed.
 */
static int64_t
own_budget_check(const erx_boot_info_t *info)
{
	const bool spaces = info->spaces_group.raw != ERX_CAP_NULL;
	uint64_t gate, space = ERX_CAP_NULL;
	int status;

	if (erx_gate_create(info->budget.raw, &gate) != ERX_OK)
		return (OWN_BUDGET_STATUS + 1);
	if (erx_space_create(ERX_CAP_SELF, ERX_CAP_SELF, gate, 0, 0, ERX_PROGRAM_CAP_LIMIT, &space) != ERX_ERIGHTS ||
	    space != ERX_CAP_NULL)
		return (OWN_BUDGET_STATUS + 2);
	status = erx_space_create(info->budget.raw, ERX_CAP_SELF, gate, 0, 0, ERX_PROGRAM_CAP_LIMIT, &space);
	(void)erx_cap_close((erx_cap_t){ .raw = gate });
	if (status != (spaces ? ERX_OK : ERX_ERIGHTS) || (space != ERX_CAP_NULL) != spaces)
		return (OWN_BUDGET_STATUS + 3);
	return (HALT_STATUS);
}

/* Whether text begins with prefix. */
static bool
word_starts(const char *text, const char *prefix)
{
	for (size_t at = 0; prefix[at] != '\0'; at++)
		if (text[at] != prefix[at])
			return (false);
	return (true);
}

static bool
word_is(const char *word, const char *text)
{
	size_t at = 0;

	for (; text[at] != '\0'; at++)
		if (word[at] != text[at])
			return (false);
	return (word[at] == '\0');
}

/*
 * No slot of a domain holds a task, factory, thread or scheduler capability
 * (docs/design-fiasco.md, "Who holds what"): the root places in a task only its
 * pager gate, its threads' semaphores and its handles' IRQ objects. Every slot
 * of the object space is asked. HALT_STATUS, else SLOTS_STATUS plus the kind found
 * plus the slot's number shifted left by SLOTS_SHIFT.
 */
static int64_t
slots_check(void)
{
	for (uint64_t slot = 0; slot < ERX_FIASCO_OBJ_SPACE_SLOTS; slot++) {
		const slot_kind_t kind = slot_kind((l4_cap_idx_t)(slot << L4_CAP_SHIFT));

		if (kind != SLOT_NONE)
			return (SLOTS_STATUS + kind + (int64_t)(slot << SLOTS_SHIFT));
	}
	return (HALT_STATUS);
}

int64_t
erx_task_main(const uint64_t args[ERX_FIASCO_START_ARGS])
{
	const uint64_t argument = args[0];
	const erx_boot_info_t *info = (const erx_boot_info_t *)(uintptr_t)argument;
	const char *word = (const char *)(uintptr_t)(argument + info->args_off);
	static _Atomic uint32_t never;

	if (info->version != ERX_BOOT_VERSION || info->domain_id <= 4 || info->args_len == 0 ||
	    info->budget.raw == ERX_CAP_NULL || info->time_page.raw == ERX_CAP_NULL || !release_reads(info))
		return (BAD_PAGE_STATUS);
	if (word_is(word, "halt"))
		return (HALT_STATUS);
	if (word_starts(word, CODE_WORD))
		return (code_check(info, word + sizeof(CODE_WORD) - 1));
	if (word_is(word, "space"))
		return (space_check(info));
	if (word_is(word, "own_budget"))
		return (own_budget_check(info));
	if (word_is(word, "slots"))
		return (slots_check());
	if (word_is(word, "fault"))
		*(volatile uint64_t *)(uintptr_t)0 = 1;
	for (;;)
		(void)erx_umtx_wait((uint64_t)(uintptr_t)&never, 0, ERX_WAIT_FOREVER);
}

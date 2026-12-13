/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The rows of docs/design-fiasco.md's call table that only native carries and that no other
 * case reaches with the answers its row gives: the shared objects' map, the copy between
 * objects, paged objects and their children, the time page's setter, a space's create and
 * stop, a fault gate, and the executor rule. Each case varies one argument of a request
 * the row takes, so the answer it expects is that argument's refusal, and ends with the
 * request taken, so a refusal for some other reason shows. The device list runs them after
 * the handle cases (device_cases.c).
 */

#include <stdatomic.h>
#include <stdbool.h>
#include <stdint.h>

#include "erx/abi.h"
#include "liberx/backend/api.h"
#include "liberx/backend/fiasco/service.h"
#include "liberx/backend/fiasco/time.h"
#include "liberx/backend/runtime_entry.h"
#include "test/guest/function_api/cases.h"

bool	function_api_case_mem_map_refusals(void);
bool	function_api_case_mem_copy(void);
bool	function_api_case_paged_and_child(void);
bool	function_api_case_time_offset_refusals(void);
bool	function_api_case_space_and_gate(void);
bool	function_api_case_executor_blocking_refused(void);

#define PAGE		((uint64_t)ERX_PAGE_SIZE)
#define PATTERN		UINT64_C(0x5eed0f1a2b3c4d5e)
#define SPACE_LABEL	UINT64_C(0x5ace)
/* How long a wait that nothing ends is given: long enough to tell from no wait at all. */
#define SHORT_NS	UINT64_C(20000000)
/* How long a stopped space's exit record is waited for. */
#define RECORD_NS	UINT64_C(10000000000)

static int
handle_close(uint64_t handle)
{
	return (erx_cap_close((erx_cap_t){ .raw = handle }));
}

static bool	expect(int, int, int);

/* Closes a handle a case made, if it made one: whether the close, or nothing, went through. */
static bool
close_made(uint64_t handle)
{
	return (handle == 0 || expect(__LINE__, handle_close(handle), ERX_OK));
}

/* A duplicate of handle without right, or 0 when the duplicate is refused. */
static uint64_t
lacking(uint64_t handle, uint32_t right)
{
	uint64_t copy = 0;

	return (erx_cap_dup(handle, UINT32_MAX & ~right, &copy) == ERX_OK ? copy : 0);
}

/* Maps size bytes of mem from offset at a fresh reservation, *addr; a refused map leaves nothing reserved. */
static int
map_fresh(uint64_t mem, uint64_t offset, uint64_t size, uint32_t prot, uint64_t *addr)
{
	int status = erx_vm_reserve(ERX_CAP_SELF, 0, size, 0, addr);

	if (status != ERX_OK)
		return (status);
	status = erx_vm_map(ERX_CAP_SELF, *addr, size, mem, offset, prot);
	if (status != ERX_OK)
		(void)erx_vm_release(ERX_CAP_SELF, *addr, size);
	return (status);
}

static uint64_t
word_at(uint64_t addr)
{
	return (*(volatile const uint64_t *)(uintptr_t)addr);
}

static void
word_store(uint64_t addr, uint64_t value)
{
	*(volatile uint64_t *)(uintptr_t)addr = value;
}

/* Writes value in decimal, with its sign, where the transcript goes. */
static void
say_number(int64_t value)
{
	char text[24];
	size_t at = sizeof(text);
	uint64_t magnitude = value < 0 ? (uint64_t)0 - (uint64_t)value : (uint64_t)value;

	text[--at] = '\0';
	do {
		text[--at] = (char)('0' + magnitude % 10);
		magnitude /= 10;
	} while (magnitude != 0);
	if (value < 0)
		text[--at] = '-';
	function_api_say(&text[at]);
}

/* Whether a call answered want; when not, the transcript names the line and both answers. */
static bool
expect(int line, int got, int want)
{
	if (got == want)
		return (true);
	function_api_say("erx: function-api: row_cases.c:");
	say_number(line);
	function_api_say(": answered ");
	say_number(got);
	function_api_say(", expected ");
	say_number(want);
	function_api_say("\n");
	return (false);
}

/*
 * A map off a page, of size 0, past the object's end (by checked arithmetic too), over
 * committed or mapped pages is refused; two mappings of one
 * object show the same bytes, and a release over a whole mapping removes it; a map over
 * the hole the release left is ERX_ERANGE, as a protect over a hole is.
 */
/* Call table row: `erx_mem_create`, `erx_vm_map` (FD5, FD9). */
bool
function_api_case_mem_map_refusals(void)
{
	uint64_t mem, base;
	bool ok;

	if (erx_mem_create(ERX_CAP_SELF, PAGE, 0, &mem) != ERX_OK)
		return (false);
	if (erx_vm_reserve(ERX_CAP_SELF, 0, 4 * PAGE, 0, &base) != ERX_OK) {
		(void)handle_close(mem);
		return (false);
	}
	ok = expect(__LINE__, erx_vm_map(ERX_CAP_SELF, base, 0, mem, 0, ERX_PROT_RW), ERX_EINVAL) &&
	    expect(__LINE__, erx_vm_map(ERX_CAP_SELF, base + 1, PAGE, mem, 0, ERX_PROT_RW), ERX_EINVAL) &&
	    expect(__LINE__, erx_vm_map(ERX_CAP_SELF, base, PAGE + 1, mem, 0, ERX_PROT_RW), ERX_EINVAL) &&
	    expect(__LINE__, erx_vm_map(ERX_CAP_SELF, base, PAGE, mem, 1, ERX_PROT_RW), ERX_EINVAL) &&
	    expect(__LINE__, erx_vm_map(ERX_CAP_SELF, base, PAGE, mem, PAGE, ERX_PROT_RW), ERX_ERANGE) &&
	    expect(__LINE__, erx_vm_map(ERX_CAP_SELF, base, 2 * PAGE, mem, 0, ERX_PROT_RW), ERX_ERANGE) &&
	    expect(__LINE__, erx_vm_map(ERX_CAP_SELF, base, PAGE, mem, UINT64_MAX - PAGE + 1, ERX_PROT_RW), ERX_ERANGE);
	ok = ok && expect(__LINE__, erx_vm_commit(ERX_CAP_SELF, base + 3 * PAGE, PAGE), ERX_OK) &&
	    expect(__LINE__, erx_vm_map(ERX_CAP_SELF, base + 3 * PAGE, PAGE, mem, 0, ERX_PROT_RW), ERX_EINVAL);
	ok = ok && expect(__LINE__, erx_vm_map(ERX_CAP_SELF, base, PAGE, mem, 0, ERX_PROT_RW), ERX_OK) &&
	    expect(__LINE__, erx_vm_map(ERX_CAP_SELF, base + PAGE, PAGE, mem, 0, ERX_PROT_R), ERX_OK);
	if (ok) {
		word_store(base, PATTERN);
		ok = word_at(base + PAGE) == PATTERN && expect(__LINE__, erx_vm_map(ERX_CAP_SELF, base, PAGE, mem, 0, ERX_PROT_RW), ERX_EINVAL);
	}
	ok = expect(__LINE__, erx_vm_release(ERX_CAP_SELF, base, 4 * PAGE), ERX_OK) && ok;
	ok = ok && expect(__LINE__, erx_vm_map(ERX_CAP_SELF, base, PAGE, mem, 0, ERX_PROT_RW), ERX_ERANGE);
	return (expect(__LINE__, handle_close(mem), ERX_OK) && ok);
}

/*
 * The copy moves the source's bytes; a range past either object, an overflowing one
 * included, is refused before a byte moves; a destination without WRITE, a source without
 * READ, and a duplicate whose mask names the right its source lacks, are refused; a closed
 * handle is stale.
 */
/* Call table rows: `erx_mem_copy` (FD11) and `erx_cap_dup` (FD1, FD3, FD4, FD5, FD6). */
bool
function_api_case_mem_copy(void)
{
	uint64_t src = 0, dst = 0, unwritable = 0, unreadable = 0, again = 0, gone = 0, at_src = 0, at_dst = 0;
	bool ok;

	ok = expect(__LINE__, erx_mem_create(ERX_CAP_SELF, 2 * PAGE, 0, &src), ERX_OK) && expect(__LINE__, erx_mem_create(ERX_CAP_SELF, 2 * PAGE, 0, &dst), ERX_OK) &&
	    expect(__LINE__, erx_mem_create(ERX_CAP_SELF, PAGE, 0, &gone), ERX_OK) && expect(__LINE__, handle_close(gone), ERX_OK) &&
	    expect(__LINE__, map_fresh(src, 0, 2 * PAGE, ERX_PROT_RW, &at_src), ERX_OK) && expect(__LINE__, map_fresh(dst, 0, 2 * PAGE, ERX_PROT_RW, &at_dst), ERX_OK);
	if (ok) {
		word_store(at_src + PAGE + 8, PATTERN);
		ok = expect(__LINE__, erx_mem_copy(dst, 0, src, PAGE, PAGE), ERX_OK) && word_at(at_dst + 8) == PATTERN;
	}
	ok = ok && expect(__LINE__, erx_mem_copy(dst, PAGE, src, 0, 2 * PAGE), ERX_ERANGE) &&
	    expect(__LINE__, erx_mem_copy(dst, 0, src, PAGE, 2 * PAGE), ERX_ERANGE) && expect(__LINE__, erx_mem_copy(dst, UINT64_MAX, src, 0, 2), ERX_ERANGE) &&
	    expect(__LINE__, erx_mem_copy(dst, 0, src, UINT64_MAX, 2), ERX_ERANGE) && expect(__LINE__, erx_mem_copy(gone, 0, src, 0, PAGE), ERX_ESTALE) &&
	    expect(__LINE__, erx_mem_copy(dst, 0, gone, 0, PAGE), ERX_ESTALE);
	unwritable = ok ? lacking(dst, ERX_HR_WRITE) : 0;
	unreadable = ok ? lacking(src, ERX_HR_READ) : 0;
	ok = ok && unwritable != 0 && unreadable != 0 && expect(__LINE__, erx_cap_dup(unwritable, UINT32_MAX, &again), ERX_OK) &&
	    expect(__LINE__, erx_mem_copy(unwritable, 0, src, 0, PAGE), ERX_ERIGHTS) && expect(__LINE__, erx_mem_copy(again, 0, src, 0, PAGE), ERX_ERIGHTS) &&
	    expect(__LINE__, erx_mem_copy(dst, 0, unreadable, 0, PAGE), ERX_ERIGHTS);
	if (at_dst != 0)
		ok = expect(__LINE__, erx_vm_release(ERX_CAP_SELF, at_dst, 2 * PAGE), ERX_OK) && ok;
	if (at_src != 0)
		ok = expect(__LINE__, erx_vm_release(ERX_CAP_SELF, at_src, 2 * PAGE), ERX_OK) && ok;
	ok = close_made(again) && ok;
	ok = close_made(unreadable) && ok;
	ok = close_made(unwritable) && ok;
	ok = close_made(dst) && ok;
	ok = close_made(src) && ok;
	return (ok);
}

/*
 * A paged object takes a flag other than code with ERX_EINVAL; unsealed it maps with
 * ERX_EBUSY and takes no plain copy; a supply past either end is ERX_ERANGE; sealed it
 * takes a seal again, no supply and no writable map, and maps read-only with what was
 * supplied. A seal of an object erx_mem_create made is ERX_ENOTSUP. Its child holds the
 * parent's bytes and its own writes, and never runs; a child of size 0 or off
 * a page is ERX_EINVAL, past the parent ERX_ERANGE, and of a mutable object ERX_ETYPE; a
 * child's entry carries no CHILD, so a child of the child is ERX_ERIGHTS.
 */
/* Call table rows: `erx_mem_create_paged` (FD9) and `erx_mem_child`. */
bool
function_api_case_paged_and_child(void)
{
	uint64_t src = 0, paged = 0, child = 0, other = 0, at_src = 0, at_paged = 0, at_child = 0, addr;
	bool ok;

	ok = expect(__LINE__, erx_mem_create_paged(ERX_CAP_SELF, PAGE, UINT32_C(1) << 5, &other), ERX_EINVAL) &&
	    expect(__LINE__, erx_mem_create(ERX_CAP_SELF, 2 * PAGE, 0, &src), ERX_OK) && expect(__LINE__, erx_mem_create_paged(ERX_CAP_SELF, 2 * PAGE, 0, &paged), ERX_OK) &&
	    expect(__LINE__, map_fresh(src, 0, 2 * PAGE, ERX_PROT_RW, &at_src), ERX_OK);
	ok = ok && expect(__LINE__, map_fresh(paged, 0, PAGE, ERX_PROT_R, &addr), ERX_EBUSY) && expect(__LINE__, erx_mem_copy(paged, 0, src, 0, PAGE), ERX_ERIGHTS) &&
	    expect(__LINE__, erx_mem_supply(paged, PAGE, src, 0, 2 * PAGE), ERX_ERANGE) && expect(__LINE__, erx_mem_supply(paged, 0, src, PAGE, 2 * PAGE), ERX_ERANGE) &&
	    expect(__LINE__, erx_mem_supply(paged, UINT64_MAX, src, 0, 2), ERX_ERANGE) && expect(__LINE__, erx_mem_seal(src), ERX_ENOTSUP);
	if (ok) {
		word_store(at_src + 8, PATTERN);
		ok = expect(__LINE__, erx_mem_supply(paged, 0, src, 0, 2 * PAGE), ERX_OK) && expect(__LINE__, erx_mem_seal(paged), ERX_OK) &&
		    expect(__LINE__, erx_mem_seal(paged), ERX_OK) && expect(__LINE__, erx_mem_supply(paged, 0, src, 0, PAGE), ERX_ERIGHTS) &&
		    expect(__LINE__, map_fresh(paged, 0, PAGE, ERX_PROT_RW, &addr), ERX_ERIGHTS) &&
		    expect(__LINE__, map_fresh(paged, 0, PAGE, ERX_PROT_R, &at_paged), ERX_OK) && word_at(at_paged + 8) == PATTERN;
	}
	ok = ok && expect(__LINE__, erx_mem_child(paged, ERX_CAP_SELF, 0, 0, &other), ERX_EINVAL) &&
	    expect(__LINE__, erx_mem_child(paged, ERX_CAP_SELF, 1, PAGE, &other), ERX_EINVAL) &&
	    expect(__LINE__, erx_mem_child(paged, ERX_CAP_SELF, 0, PAGE + 1, &other), ERX_EINVAL) &&
	    expect(__LINE__, erx_mem_child(paged, ERX_CAP_SELF, PAGE, 2 * PAGE, &other), ERX_ERANGE) &&
	    expect(__LINE__, erx_mem_child(src, ERX_CAP_SELF, 0, PAGE, &other), ERX_ETYPE) &&
	    expect(__LINE__, erx_mem_child(paged, ERX_CAP_SELF, 0, PAGE, &child), ERX_OK) &&
	    expect(__LINE__, erx_mem_child(child, ERX_CAP_SELF, 0, PAGE, &other), ERX_ERIGHTS) &&
	    expect(__LINE__, map_fresh(child, 0, PAGE, ERX_PROT_RX, &addr), ERX_ERIGHTS) && expect(__LINE__, map_fresh(child, 0, PAGE, ERX_PROT_RW, &at_child), ERX_OK);
	if (ok) {
		ok = word_at(at_child + 8) == PATTERN;
		word_store(at_child + 8, ~PATTERN);
		ok = ok && word_at(at_child + 8) == ~PATTERN && word_at(at_paged + 8) == PATTERN;
	}
	if (at_child != 0)
		ok = expect(__LINE__, erx_vm_release(ERX_CAP_SELF, at_child, PAGE), ERX_OK) && ok;
	if (at_paged != 0)
		ok = expect(__LINE__, erx_vm_release(ERX_CAP_SELF, at_paged, PAGE), ERX_OK) && ok;
	if (at_src != 0)
		ok = expect(__LINE__, erx_vm_release(ERX_CAP_SELF, at_src, 2 * PAGE), ERX_OK) && ok;
	ok = close_made(child) && ok;
	ok = close_made(paged) && ok;
	ok = close_made(src) && ok;
	return (ok);
}

/*
 * The setter takes the time page alone, any other memory object ERX_ETYPE, and refuses an
 * offset past time_offset_max with ERX_EINVAL; a closed handle is stale.
 */
/* Call table row: the time page, `erx_time_set_offset` (FD27). */
bool
function_api_case_time_offset_refusals(void)
{
	const erx_cap_t time_page = { .raw = erx_fiasco_time_object() };
	uint64_t mem;

	if (erx_mem_create(ERX_CAP_SELF, PAGE, 0, &mem) != ERX_OK)
		return (false);
	if (!expect(__LINE__, erx_time_set_offset((erx_cap_t){ .raw = mem }, 0), ERX_ETYPE)) {
		(void)handle_close(mem);
		return (false);
	}
	if (handle_close(mem) != ERX_OK)
		return (false);
	return (expect(__LINE__, erx_time_set_offset((erx_cap_t){ .raw = mem }, 0), ERX_ESTALE) &&
	    expect(__LINE__, erx_time_set_offset(time_page, ERX_TIME_OFFSET_MAX + 1), ERX_EINVAL));
}

/*
 * A space's create refuses a table past the backend's largest, a parent that is no space, a
 * fault handle that is no gate, ERX_CAP_NULL as the fault gate outside the launcher's test
 * create, and a stale parent; the create it takes, stopped, leaves its exit record at its
 * fault gate under the space's label. A wait on a fault gate with nothing queued ends at
 * its deadline. A call through the gate is ERX_ENOTSUP before its pass, through the
 * creator's own handle, and once it is a fault gate; through a closed handle ERX_ESTALE, and
 * through a memory object's or a budget's handle ERX_ETYPE.
 */
/* Call table rows: `erx_space_create` (FD1, FD9, FD17, FD20, FD21) and `erx_gate_create`, `erx_ipc_call` (FD3, FD19). */
bool
function_api_case_space_and_gate(void)
{
	uint64_t gate = 0, mem = 0, gone = 0, budget = 0, space = 0, label = 0, deadline;
	erx_msgtag_t tag = { 0 };
	erx_fault_t record = { 0 };
	bool ok;

	ok = expect(__LINE__, erx_gate_create(ERX_CAP_SELF, &gate), ERX_OK) && expect(__LINE__, erx_mem_create(ERX_CAP_SELF, PAGE, 0, &mem), ERX_OK) &&
	    expect(__LINE__, erx_mem_create(ERX_CAP_SELF, PAGE, 0, &gone), ERX_OK) && expect(__LINE__, handle_close(gone), ERX_OK) &&
	    expect(__LINE__, erx_budget_create(ERX_CAP_SELF, ERX_BUDGET_WALL, 1, 1, &budget), ERX_OK);
	ok = ok && expect(__LINE__, erx_ipc_call(gate, 0, 0, 0, &tag), ERX_ENOTSUP) && expect(__LINE__, erx_ipc_call(gone, 0, 0, 0, &tag), ERX_ESTALE) &&
	    expect(__LINE__, erx_ipc_call(mem, 0, 0, 0, &tag), ERX_ETYPE) && expect(__LINE__, erx_ipc_call(budget, 0, 0, 0, &tag), ERX_ETYPE);
	ok = ok &&
	    expect(__LINE__, erx_space_create(ERX_CAP_SELF, ERX_CAP_SELF, gate, SPACE_LABEL, 0, erx_space_cap_limit_max() + 1, &space), ERX_EINVAL) &&
	    expect(__LINE__, erx_space_create(ERX_CAP_SELF, mem, gate, SPACE_LABEL, 0, ERX_PROGRAM_CAP_LIMIT, &space), ERX_ETYPE) &&
	    expect(__LINE__, erx_space_create(ERX_CAP_SELF, ERX_CAP_SELF, mem, SPACE_LABEL, 0, ERX_PROGRAM_CAP_LIMIT, &space), ERX_ETYPE) &&
	    expect(__LINE__, erx_space_create(ERX_CAP_SELF, ERX_CAP_SELF, ERX_CAP_NULL, SPACE_LABEL, 0, ERX_PROGRAM_CAP_LIMIT, &space), ERX_ESTALE) &&
	    expect(__LINE__, erx_space_create(ERX_CAP_SELF, gone, gate, SPACE_LABEL, 0, ERX_PROGRAM_CAP_LIMIT, &space), ERX_ESTALE) && space == 0;
	ok = ok && expect(__LINE__, erx_gate_bind(gate, ERX_CAP_SELF_THREAD, 0), ERX_OK);
	if (ok) {
		deadline = erx_clock_ns() + SHORT_NS;
		ok = expect(__LINE__, erx_ipc_wait(deadline, &tag, &label), ERX_ETIMEDOUT) && erx_clock_ns() >= deadline;
	}
	ok = ok && expect(__LINE__, erx_space_create(ERX_CAP_SELF, ERX_CAP_SELF, gate, SPACE_LABEL, 0, ERX_PROGRAM_CAP_LIMIT, &space), ERX_OK) &&
	    expect(__LINE__, erx_ipc_call(gate, 0, 0, 0, &tag), ERX_ENOTSUP) &&
	    expect(__LINE__, erx_space_stop(space, 0), ERX_OK) && expect(__LINE__, erx_ipc_wait(erx_clock_ns() + RECORD_NS, &tag, &label), ERX_OK);
	if (ok) {
		uint64_t words[sizeof(record) / sizeof(uint64_t)];

		for (size_t word = 0; word < sizeof(words) / sizeof(words[0]); word++)
			words[word] = atomic_load_explicit(&erx_utcb_self()->mr[word], memory_order_relaxed);
		__builtin_memcpy(&record, words, sizeof(words));
		ok = erx_msgtag_raw_kind_get(tag.raw) == ERX_MSG_RECORD && label == SPACE_LABEL && record.kind == ERX_FAULT_EXIT;
	}
	if (gate != 0)
		ok = expect(__LINE__, erx_gate_bind(gate, ERX_CAP_NULL, 0), ERX_OK) && ok;
	ok = close_made(space) && ok;
	ok = close_made(mem) && ok;
	ok = close_made(budget) && ok;
	ok = close_made(gate) && ok;
	return (ok);
}

/* What the executor's three waits answered. */
static struct {
	_Atomic int32_t	wait;
	_Atomic int32_t	call;
	_Atomic int32_t	reply_wait;
} blocking;

/* An executor's waits, each answered before it could wait, and left in blocking. */
static void
blocking_helper(uint64_t arg)
{
	erx_msgtag_t tag;
	uint64_t label;

	(void)arg;
	atomic_store(&blocking.wait, erx_ipc_wait(erx_clock_ns() + SHORT_NS, &tag, &label));
	atomic_store(&blocking.call, erx_ipc_call(ERX_CAP_NULL, 0, erx_clock_ns() + SHORT_NS, erx_clock_ns() + SHORT_NS, &tag));
	atomic_store(&blocking.reply_wait, erx_ipc_reply_wait(0, erx_clock_ns() + SHORT_NS, &tag, &label));
	function_api_bump_done();
	erx_thread_exit();
}

/* An executor's IPC wait, call and reply wait are each ERX_EWOULDBLOCK, as liberx's stub refuses them. */
/* Call table row: a blocking call from an executor (FD18). */
bool
function_api_case_executor_blocking_refused(void)
{
	atomic_store(&function_api_done, 0);
	atomic_store(&blocking.wait, ERX_OK);
	atomic_store(&blocking.call, ERX_OK);
	atomic_store(&blocking.reply_wait, ERX_OK);
	return (expect(__LINE__, function_api_spawn_executor(blocking_helper, 0), ERX_OK) && function_api_wait_for(&function_api_done, 1) &&
	    expect(__LINE__, atomic_load(&blocking.wait), ERX_EWOULDBLOCK) && expect(__LINE__, atomic_load(&blocking.call), ERX_EWOULDBLOCK) &&
	    expect(__LINE__, atomic_load(&blocking.reply_wait), ERX_EWOULDBLOCK));
}

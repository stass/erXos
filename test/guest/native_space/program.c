/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The tasks of the mapping suite, loaded from the boot image by
 * test/guest/native_space/guest.c, which maps their pages, or passes them a handle to
 * map, before their first thread runs. The status is the report: 0 is success, any
 * other names the first step that went wrong, and a revoked reader's fault goes to
 * its fault gate, where it stays blocked until the root stops it.
 */

#include <stdatomic.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "erx/abi.h"
#include "liberx/backend/api.h"
#include "liberx/backend/core/handles.h"
#include "liberx/backend/fiasco/root_layout.h"
#include "liberx/backend/fiasco/log.h"
#include "liberx/backend/fiasco/park.h"
#include "liberx/backend/fiasco/service.h"
#include "liberx/backend/fiasco/task_start.h"
#include "liberx/backend/fiasco/time.h"
#include "liberx/backend/fiasco/thread.h"
#include "liberx/backend/fiasco/vm.h"
#include "test/guest/native_space/modes.h"
#include "test/guest/native_space/raw_gate.h"

#define PAGE	((uint64_t)ERX_PAGE_SIZE)
/* The handle table of each space the creator makes. */
#define CREATED_CAP_LIMIT	16u

_Static_assert(PROGRAM_TAG_ARG == ERX_PROGRAM_ARG_EXEC,
    "the tag's register is exec's, which only liberx's program layer reads, and this task's entry is its own");

/* A word of the program's writable data, of which each task has its own copy. */
static volatile uint64_t data_word = DATA_PATTERN;

static uint64_t
shared_word(uint64_t page)
{
	return (atomic_load_explicit((_Atomic uint64_t *)(uintptr_t)(SHARED_ADDR + page * PAGE), memory_order_acquire));
}

/* Writes the writer's pattern on each page after finding the root's there. */
static int64_t
mode_writer(void)
{
	for (uint64_t page = 0; page < SHARED_PAGES; page++) {
		if (shared_word(page) != ROOT_PATTERN + page)
			return (10);
		atomic_store_explicit((_Atomic uint64_t *)(uintptr_t)(SHARED_ADDR + page * PAGE), WRITER_PATTERN + page,
		    memory_order_release);
	}
	return (erx_vm_release(ERX_CAP_SELF, SHARED_ADDR, SHARED_PAGES * PAGE) == ERX_OK ? 0 : 11);
}

static int64_t
mode_reader(void)
{
	for (uint64_t page = 0; page < SHARED_PAGES; page++)
		if (shared_word(page) != WRITER_PATTERN + page)
			return (20);
	return (erx_vm_release(ERX_CAP_SELF, SHARED_ADDR, SHARED_PAGES * PAGE) == ERX_OK ? 0 : 21);
}

/* Reads until the root's destroy revokes the page, so the next read faults at the task's gate. */
static int64_t
mode_revoked(uint64_t slot)
{
	if (shared_word(0) != ROOT_PATTERN)
		return (30);
	atomic_store_explicit((_Atomic uint64_t *)(uintptr_t)(SIGNAL_ADDR + slot * sizeof(uint64_t)), 1,
	    memory_order_release);
	while (shared_word(0) == ROOT_PATTERN)
		;
	return (31);
}

/*
 * Reads the first word mapped at SHARED_ADDR over and over, storing how many reads it has
 * made at its signal word, so the root sees it still reads; a revoke of the mapping faults it.
 */
static int64_t
mode_slice_read(uint64_t slot)
{
	_Atomic uint64_t *const reads = (_Atomic uint64_t *)(uintptr_t)(SIGNAL_ADDR + slot * sizeof(uint64_t));
	const uint64_t word = shared_word(0);

	for (uint64_t count = 1;; count++) {
		if (shared_word(0) != word)
			return (32);
		atomic_store_explicit(reads, count, memory_order_release);
	}
}

/* The starting registers erx_thread_create reads from the head of the calling thread's public UTCB. */
static void
first_registers(uint64_t pc, uint64_t argument)
{
	erx_fiasco_start_t start = { 0 };
	const uint64_t *const words = (const uint64_t *)(const void *)&start;

	start.regs.pc = pc;
	start.regs.gpr[0] = argument;
	for (size_t word = 0; word < sizeof(start) / sizeof(uint64_t); word++)
		atomic_store_explicit(&erx_utcb_self()->mr[word], words[word], memory_order_relaxed);
}

/* The next record at the gate bound to the calling thread, as erx_ipc_wait leaves it in its public UTCB. */
static bool
record_take(erx_fault_t *record, uint64_t *label)
{
	uint64_t words[sizeof(*record) / sizeof(uint64_t)];
	erx_msgtag_t tag;

	if (erx_ipc_wait(erx_fiasco_clock_ns() + CREATOR_WAIT_NS, &tag, label) != ERX_OK)
		return (false);
	for (size_t word = 0; word < sizeof(words) / sizeof(words[0]); word++)
		words[word] = atomic_load_explicit(&erx_utcb_self()->mr[word], memory_order_relaxed);
	__builtin_memcpy(record, words, sizeof(words));
	return (true);
}

/*
 * Spaces below its own: a child, and a grandchild below the child, each reporting to a
 * gate of its own, and the child given a page of its object; then a parent that names
 * no space. The child runs this program, index 0 of the slice the root passed: the map
 * refuses an index past the slice, a target that is no space, an image that is no
 * slice, and the whole archive, which only the root names, even at the program's
 * entry. The child's first thread takes FIRST_TAG, a second create there is
 * ERX_ENOTSUP, and the start through the root's handle of a first thread in a task
 * this one did not create, a value of the root's table and not of this one's,
 * ERX_ESTALE. The child's end stops the
 * grandchild below it, and both exit records come to the gate, a child's before its
 * parent's (docs/design-fiasco.md, "Task exit"): the grandchild's with ERX_EXIT_PARENT,
 * then the child's with its own status. Its own end frees what is left.
 */
static int64_t
mode_creator(uint64_t argument, uint64_t budget)
{
	const uint64_t slice = argument >> CREATOR_SLICE_SHIFT & CREATOR_SLICE_MASK;
	const uint64_t entry = argument >> CREATOR_ENTRY_SHIFT & CREATOR_ENTRY_MASK;
	const uint64_t others = argument >> CREATOR_THREAD_SHIFT;
	uint64_t gate, mem, child, grandchild, refused, pc, thread, label;
	erx_fault_t record;

	if (erx_gate_create(ERX_CAP_SELF, &gate) != ERX_OK || erx_mem_create(ERX_CAP_SELF, PAGE, 0, &mem) != ERX_OK)
		return (40);
	if (erx_space_create(budget, ERX_CAP_SELF, gate, CREATOR_LABEL, 0, CREATED_CAP_LIMIT, &child) != ERX_OK)
		return (41);
	if (erx_space_create(budget, child, gate, CREATOR_LABEL + 1, 0, CREATED_CAP_LIMIT, &grandchild) != ERX_OK)
		return (42);
	if (erx_vm_reserve(child, SHARED_ADDR, PAGE, ERX_VM_FIXED | ERX_VM_NOREPLACE, NULL) != ERX_OK ||
	    erx_vm_map(child, SHARED_ADDR, PAGE, mem, 0, ERX_PROT_RW) != ERX_OK)
		return (43);
	if (erx_space_create(budget, mem, gate, 3, 0, CREATED_CAP_LIMIT, &refused) != ERX_ETYPE)
		return (44);
	if (erx_image_map(child, slice, 1, &pc) != ERX_ERANGE || erx_image_map(mem, slice, 0, &pc) != ERX_ETYPE ||
	    erx_image_map(child, mem, 0, &pc) != ERX_ETYPE || erx_image_map(child, ERX_CAP_NULL, entry, &pc) != ERX_EINVAL)
		return (45);
	if (erx_image_map(child, slice, 0, &pc) != ERX_OK)
		return (46);
	first_registers(pc, FIRST_TAG << SLOT_SHIFT | MODE_FIRST);
	if (erx_thread_create(ERX_CAP_SELF, child, 0, ERX_THREAD_CLASS_WORKER, &thread) != ERX_OK ||
	    erx_thread_create(ERX_CAP_SELF, child, 0, ERX_THREAD_CLASS_WORKER, &refused) != ERX_ENOTSUP)
		return (47);
	if (erx_thread_start(others) != ERX_ESTALE)
		return (48);
	if (erx_gate_bind(gate, ERX_CAP_SELF_THREAD, 0) != ERX_OK || erx_thread_start(thread) != ERX_OK)
		return (49);
	if (!record_take(&record, &label) || record.kind != ERX_FAULT_EXIT)
		return (120);
	if (label != CREATOR_LABEL + 1 || record.status != ERX_EXIT_PARENT)
		return (121);
	if (!record_take(&record, &label) || record.kind != ERX_FAULT_EXIT)
		return (122);
	if (label != CREATOR_LABEL || record.status != FIRST_STATUS)
		return (123);
	return (0);
}

/* The first thread of a task the root started: its argument arrives whole. */
static int64_t
mode_first(uint64_t argument)
{
	return (argument >> SLOT_SHIFT == FIRST_TAG ? FIRST_STATUS : 50);
}

/*
 * Maps the object whose handle the root passed into this task without WRITE, finds the
 * root's pattern read-only, and releases the range. First it asks for the object
 * read-write by the raw request, which the root refuses with ERX_ERIGHTS (the
 * "writable peer side" case of docs/design-fiasco.md). A mapping the root made
 * anyway, the one writable mapping of the object this task could hold, is written
 * through and the task ends with 53, which fails the root's case (guest.c,
 * case_passing).
 */
static int64_t
mode_holder(uint64_t mem)
{
	const int writable = erx_vm_map(ERX_CAP_SELF, SHARED_ADDR, SHARED_PAGES * PAGE, mem, 0, ERX_PROT_RW);

	if (writable == ERX_OK) {
		for (uint64_t page = 0; page < SHARED_PAGES; page++)
			atomic_store_explicit((_Atomic uint64_t *)(uintptr_t)(SHARED_ADDR + page * PAGE), 0,
			    memory_order_release);
		(void)erx_vm_release(ERX_CAP_SELF, SHARED_ADDR, SHARED_PAGES * PAGE);
		return (53);
	}
	if (writable != ERX_ERIGHTS)
		return (54);
	if (erx_vm_map(ERX_CAP_SELF, SHARED_ADDR, SHARED_PAGES * PAGE, mem, 0, ERX_PROT_R) != ERX_OK)
		return (50);
	for (uint64_t page = 0; page < SHARED_PAGES; page++)
		if (shared_word(page) != ROOT_PATTERN + page)
			return (51);
	return (erx_vm_release(ERX_CAP_SELF, SHARED_ADDR, SHARED_PAGES * PAGE) == ERX_OK ? 0 : 52);
}

/* Reads the wall clock from the time page the service mapped: the root's first setting, then its second. */
static int64_t
mode_time(void)
{
	const uint64_t deadline = erx_time_monotonic_ns() + TIME_SLACK_NS;
	uint64_t wall;

	if (!erx_time_wall_ns(&wall) || wall < TIME_FIRST_NS || wall - TIME_FIRST_NS > TIME_SLACK_NS)
		return (60);
	atomic_store_explicit((_Atomic uint64_t *)(uintptr_t)SIGNAL_ADDR, 1, memory_order_release);
	do {
		if (!erx_time_wall_ns(&wall))
			return (61);
		if (erx_time_monotonic_ns() > deadline)
			return (62);
	} while (wall < TIME_SECOND_NS);
	return (wall - TIME_SECOND_NS > TIME_SLACK_NS ? 63 : 0);
}

/* The service's setter asked directly, as a task's liberx would if it linked the root's stub. */
static int
clock_ask(uint64_t time_page)
{
	const erx_fiasco_time_set_offset_request_t request = { .caller = erx_fiasco_thread_self()->index,
	    .time_page.raw = time_page, .offset_ns = CLOCK_ASKED_NS };
	erx_fiasco_reply_t reply;

	return (erx_fiasco_service_call(ERX_FIASCO_CALL_TIME_SET_OFFSET, &request, sizeof(request), &reply));
}

/*
 * Asks the service to set the clock through the time page's handle the root passed without
 * WRITE, through a memory object the root passed with WRITE, and through a value that names
 * no entry: ERX_ERIGHTS, ERX_ETYPE and ERX_ESTALE. Then reaches the page's words past the
 * setter through the same handle: a writable map and a copy into the page are ERX_ERIGHTS,
 * while a read-only map and a copy out of it, which READ allows, go through. The copy into
 * the page carries the bytes just copied out, so a missing check leaves the clock as it was.
 */
static int64_t
mode_clock(uint64_t argument)
{
	const uint64_t time_page = (argument & ((UINT64_C(1) << CLOCK_OTHER_SHIFT) - 1)) >> SLOT_SHIFT;
	const uint64_t other = argument >> CLOCK_OTHER_SHIFT;

	if (clock_ask(time_page) != ERX_ERIGHTS)
		return (70);
	if (clock_ask(other) != ERX_ETYPE)
		return (71);
	if (clock_ask(ERX_CAP_NULL) != ERX_ESTALE)
		return (72);
	if (erx_vm_reserve(ERX_CAP_SELF, CLOCK_MAP_ADDR, PAGE, ERX_VM_FIXED | ERX_VM_NOREPLACE, NULL) != ERX_OK)
		return (73);
	if (erx_vm_map(ERX_CAP_SELF, CLOCK_MAP_ADDR, PAGE, time_page, 0, ERX_PROT_RW) != ERX_ERIGHTS)
		return (74);
	if (erx_vm_map(ERX_CAP_SELF, CLOCK_MAP_ADDR, PAGE, time_page, 0, ERX_PROT_R) != ERX_OK)
		return (75);
	if (erx_mem_copy(other, 0, time_page, 0, PAGE) != ERX_OK)
		return (76);
	return (erx_mem_copy(time_page, 0, other, 0, PAGE) == ERX_ERIGHTS ? 0 : 77);
}

/* What the bell's executor ends with, BELL_RUNNING until it ends. */
#define BELL_RUNNING	INT64_C(-1)
#define BELL_WAIT_NS	UINT64_C(10000000000)
#define BELL_STACK_BYTES	16384u
/* gate_uncallable's call's deadline, which only a call that reached a thread would wait out. */
#define UNCALLABLE_WAIT_NS	UINT64_C(10000000)

static _Alignas(16) uint8_t executor_stack[BELL_STACK_BYTES];
static _Atomic int64_t bell_result = BELL_RUNNING;
/* The label the executor waits for, written before it starts. */
static uint64_t bell_label;

/*
 * An executor of the task's home group: parks until a take gives bell_label, then acks
 * the bell and rings the back object, each if the argument names one, from this task's
 * own handles to both.
 */
static void
bell_executor(uint64_t argument)
{
	const uint64_t bell = argument >> BELL_SHIFT & HANDLE_MASK, back = argument >> BACK_SHIFT & HANDLE_MASK;
	const erx_group_stat_t *const status = erx_fiasco_group_status();
	const uint32_t slot = erx_fiasco_thread_self()->executor_slot;
	const uint64_t deadline = erx_fiasco_clock_ns() + BELL_WAIT_NS;
	uint64_t label = 0;
	int64_t result = 61;
	int taken = 0;

	while (taken == 0) {
		const uint64_t group_epoch = atomic_load_explicit(&status->epoch, memory_order_acquire);
		const uint64_t own = atomic_load_explicit(&status->exec[slot].epoch, memory_order_acquire);

		taken = erx_group_take_ready(1);
		if (taken == 0 && erx_park(group_epoch, own, deadline) == ERX_ETIMEDOUT)
			break;
	}
	if (taken == 1 && erx_utcb_mr_load(erx_utcb_self(), 0, &label) && label == bell_label)
		result = (bell == ERX_CAP_NULL || erx_irq_ack(bell) == ERX_OK) &&
		    (back == ERX_CAP_NULL || erx_irq_trigger(back) == ERX_OK) ? 0 : 62;
	atomic_store_explicit(&bell_result, result, memory_order_release);
	erx_thread_exit();
}

/*
 * Creates, unstarted, an executor of this task's home group that runs entry(argument) on
 * executor_stack, which only one such thread of a task uses, into *thread.
 */
static bool
executor_create(void (*entry)(uint64_t), uint64_t argument, uint64_t *thread)
{
	erx_fiasco_start_t start = { 0 };
	const uint64_t *const words = (const uint64_t *)(const void *)&start;

	start.regs.gpr[0] = argument;
	start.regs.sp = (uint64_t)(uintptr_t)(executor_stack + sizeof(executor_stack));
	start.regs.pc = (uint64_t)(uintptr_t)entry;
	/* erx_thread_create takes the new thread's starting registers from the caller's UTCB. */
	for (size_t word = 0; word < sizeof(start) / sizeof(uint64_t); word++)
		(void)erx_utcb_mr_store(erx_utcb_self(), word, words[word]);
	return (erx_thread_create(ERX_CAP_SELF, ERX_CAP_SELF, ERX_CAP_NULL, ERX_THREAD_CLASS_EXECUTOR, thread) == ERX_OK);
}

/* From the first thread, a worker, once: starts the executor for label, and returns its result once it has one. */
static int64_t
bell_run(uint64_t argument, uint64_t label)
{
	const uint64_t deadline = erx_fiasco_clock_ns() + 2 * BELL_WAIT_NS;
	int64_t result;
	uint64_t thread;

	bell_label = label;
	if (!executor_create(bell_executor, argument, &thread) || erx_thread_start(thread) != ERX_OK)
		return (60);
	while ((result = atomic_load_explicit(&bell_result, memory_order_acquire)) == BELL_RUNNING &&
	    erx_fiasco_clock_ns() < deadline)
		erx_yield();
	return (result == BELL_RUNNING ? 63 : result);
}

/* A word of a side of the channel, where this task mapped it at addr. */
static _Atomic uint64_t *
channel_word(uint64_t addr, uint64_t word)
{
	return ((_Atomic uint64_t *)(uintptr_t)(addr + word * sizeof(uint64_t)));
}

/*
 * Maps the channel in this task's own space as each party does: the side it writes at
 * own_addr read-write, and its peer's at peer_addr read-only.
 */
static bool
channel_map(uint64_t own_addr, uint64_t own, uint64_t peer_addr, uint64_t peer)
{
	return (erx_vm_reserve(ERX_CAP_SELF, own_addr, PAGE, ERX_VM_FIXED | ERX_VM_NOREPLACE, NULL) == ERX_OK &&
	    erx_vm_map(ERX_CAP_SELF, own_addr, PAGE, own, 0, ERX_PROT_RW) == ERX_OK &&
	    erx_vm_reserve(ERX_CAP_SELF, peer_addr, PAGE, ERX_VM_FIXED | ERX_VM_NOREPLACE, NULL) == ERX_OK &&
	    erx_vm_map(ERX_CAP_SELF, peer_addr, PAGE, peer, 0, ERX_PROT_R) == ERX_OK);
}

/* One erx_cap_pass item in the calling thread's public UTCB: a copy of handle with the rights mask. */
static void
item_put(size_t item, uint64_t handle, uint32_t mask)
{
	uint64_t desc = 0;

	(void)erx_msg_item_desc_rights_set(&desc, mask);
	(void)erx_utcb_mr_store(erx_utcb_self(), 2 * item, desc);
	(void)erx_utcb_mr_store(erx_utcb_self(), 2 * item + 1, handle);
}

/* What erx_cap_pass made of one item: the handle's value in the target's table. */
static uint64_t
item_value(size_t item)
{
	uint64_t value = ERX_CAP_NULL;

	(void)erx_utcb_mr_load(erx_utcb_self(), 2 * item + 1, &value);
	return (value);
}

/*
 * Carves through the two budget entries the root passed (MODE_CARVE): through the one
 * without CARVE admission refuses the carve, ERX_ERIGHTS; through the one without SPACES
 * the carve is made, and the new budget holds the carved kind's rights that entry holds,
 * and DESTROY, so no SPACES. A space create through it then stops at its budget,
 * ERX_ERIGHTS, before its parent argument, which names no space (ERX_ESTALE).
 */
static int64_t
mode_carve(uint64_t argument)
{
	const uint64_t no_carve = argument >> SLOT_SHIFT & HANDLE_MASK;
	const uint64_t no_spaces = argument >> CARVE_NO_SPACES_SHIFT & HANDLE_MASK;
	uint64_t refused = ERX_CAP_NULL, carved = ERX_CAP_NULL, space = ERX_CAP_NULL;
	int64_t missed = 0;

	if (erx_budget_create(no_carve, ERX_BUDGET_WALL, 1, 1, &refused) != ERX_ERIGHTS || refused != ERX_CAP_NULL)
		missed |= CARVE_MISSED_REFUSED;
	if (erx_budget_create(no_spaces, ERX_BUDGET_WALL, 1, 1, &carved) != ERX_OK)
		return (missed | CARVE_MISSED_MADE);
	if (erx_space_create(carved, ERX_CAP_NULL, ERX_CAP_NULL, 0, 0, 1, &space) != ERX_ERIGHTS)
		missed |= CARVE_MISSED_SPACES;
	if (erx_object_destroy(carved) != ERX_OK)
		missed |= CARVE_MISSED_DESTROY;
	return (missed);
}

/* What MODE_SHRINK adds to its child's status when the child ends with another than 0. */
#define SHRINK_CHILD_FAILED	INT64_C(100)

/*
 * Asks for WRITE on the time page handle the root passed without it (MODE_SHRINK): a
 * duplicate, whose request to the setter is refused like its source's; and a pass into a
 * child below its own space with WRITE in the mask, beside a memory object of its own
 * that holds WRITE. The pass reports the source's rights, and the child, MODE_CLOCK,
 * is refused through the time page's handle as its creator was.
 */
static int64_t
mode_shrink(uint64_t argument, uint64_t budget)
{
	const uint32_t read = ERX_HR_READ | ERX_HR_MAP, write = read | ERX_HR_WRITE;
	const uint64_t time_page = argument >> SLOT_SHIFT & HANDLE_MASK;
	const uint64_t slice = argument >> SHRINK_SLICE_SHIFT & HANDLE_MASK;
	uint64_t copy, gate, mem, child, time_value, mem_value, pc, thread, label, desc = 0;
	erx_fault_t record;

	if (erx_cap_dup(time_page, UINT32_MAX, &copy) != ERX_OK)
		return (80);
	if (clock_ask(copy) != ERX_ERIGHTS)
		return (81);
	if (erx_gate_create(ERX_CAP_SELF, &gate) != ERX_OK || erx_mem_create(ERX_CAP_SELF, PAGE, 0, &mem) != ERX_OK ||
	    erx_space_create(budget, ERX_CAP_SELF, gate, SHRINK_LABEL, 0, CREATED_CAP_LIMIT, &child) != ERX_OK)
		return (82);
	item_put(0, time_page, write);
	item_put(1, mem, write);
	if (erx_cap_pass(ERX_CAP_SELF, child, 2) != ERX_OK || !erx_utcb_mr_load(erx_utcb_self(), 0, &desc))
		return (83);
	time_value = item_value(0);
	mem_value = item_value(1);
	/* The child's first entries are young, so both values fit MODE_CLOCK's fields. */
	if (time_value >> (CLOCK_OTHER_SHIFT - SLOT_SHIFT) != 0 || mem_value >> (64 - CLOCK_OTHER_SHIFT) != 0)
		return (84);
	if (erx_image_map(child, slice, 0, &pc) != ERX_OK)
		return (85);
	first_registers(pc, MODE_CLOCK | time_value << SLOT_SHIFT | mem_value << CLOCK_OTHER_SHIFT);
	if (erx_thread_create(ERX_CAP_SELF, child, 0, ERX_THREAD_CLASS_WORKER, &thread) != ERX_OK ||
	    erx_gate_bind(gate, ERX_CAP_SELF_THREAD, 0) != ERX_OK || erx_thread_start(thread) != ERX_OK)
		return (86);
	if (!record_take(&record, &label) || record.kind != ERX_FAULT_EXIT || label != SHRINK_LABEL)
		return (87);
	if (record.status != 0)
		return (SHRINK_CHILD_FAILED + record.status);
	return (erx_msg_item_desc_rights_get(desc) == read ? 0 : 88);
}

/*
 * The service's child of a page of parent asked directly; a create it allows is closed at
 * once. The status is the service's alone.
 */
static int
child_ask(uint64_t parent)
{
	const erx_fiasco_mem_child_request_t request = { .caller = erx_fiasco_thread_self()->index, .parent.raw = parent,
	    .budget.raw = ERX_CAP_SELF, .offset = 0, .size = PAGE };
	erx_fiasco_reply_t reply;
	const int status = erx_fiasco_service_call(ERX_FIASCO_CALL_MEM_CHILD, &request, sizeof(request), &reply);

	if (status == ERX_OK)
		(void)erx_cap_close((erx_cap_t){ .raw = reply.first });
	return (status);
}

/*
 * The rights the call table names for four calls (docs/design-kernel.md, "Kernel calls"),
 * through the handles the root passed at SHARED_ADDR (modes.h, RIGHTS_SLICE_READ on):
 * erx_image_map needs the slice's MAP, erx_mem_child its parent's READ and CHILD,
 * erx_mem_seal SUPPLY and erx_mem_dma_addr PHYS. Each refusal is ERX_ERIGHTS and leaves
 * nothing behind: no handle or address written, and no image loaded into the space, which
 * the map through the slice held MAP alone then loads (so bit 1 also proves the refused
 * map loaded nothing). The child's refusals ask the service directly, since liberx's stub
 * follows the service's create with a copy that would refuse a parent without READ on
 * its own. Each check missed sets its bit, RIGHTS_MISSED_* (modes.h).
 */
static int64_t
mode_rights(uint64_t budget)
{
	const uint64_t unset = UINT64_C(0x5e7);
	uint64_t gate, child, handles[RIGHTS_HANDLES], pc, made, addr, closed;
	int64_t missed = 0;

	for (size_t at = 0; at < RIGHTS_HANDLES; at++)
		handles[at] = atomic_load_explicit((_Atomic uint64_t *)(uintptr_t)SHARED_ADDR + at, memory_order_acquire);
	if (erx_gate_create(ERX_CAP_SELF, &gate) != ERX_OK ||
	    erx_space_create(budget, ERX_CAP_SELF, gate, RIGHTS_LABEL, 0, CREATED_CAP_LIMIT, &child) != ERX_OK)
		return (RIGHTS_MISSED_SETUP);
	/*
	 * `caller root` (docs/design-fiasco.md, "Who may call"): budget_resize is the root's
	 * alone, and the dispatch answers a task ERX_ENOTSUP before admission looks the closed
	 * handle up, which would answer ERX_ESTALE.
	 */
	if (erx_gate_create(ERX_CAP_SELF, &closed) != ERX_OK || erx_cap_close((erx_cap_t){ .raw = closed }) != ERX_OK ||
	    erx_budget_resize(closed, 0, 0) != ERX_ENOTSUP)
		missed |= RIGHTS_MISSED_CALLER_ROOT;
	if (erx_image_map(child, handles[RIGHTS_SLICE_READ], 0, &pc) != ERX_ERIGHTS)
		missed |= RIGHTS_MISSED_SLICE_READ;
	if (erx_image_map(child, handles[RIGHTS_SLICE_MAP], 0, &pc) != ERX_OK)
		missed |= RIGHTS_MISSED_SLICE_MAP;
	if (child_ask(handles[RIGHTS_PARENT_NO_CHILD]) != ERX_ERIGHTS)
		missed |= RIGHTS_MISSED_PARENT_NO_CHILD;
	if (child_ask(handles[RIGHTS_PARENT_NO_READ]) != ERX_ERIGHTS)
		missed |= RIGHTS_MISSED_PARENT_NO_READ;
	made = unset;
	if (erx_mem_child(handles[RIGHTS_PARENT], ERX_CAP_SELF, 0, PAGE, &made) != ERX_OK ||
	    erx_cap_close((erx_cap_t){ .raw = made }) != ERX_OK)
		missed |= RIGHTS_MISSED_PARENT;
	if (erx_mem_seal(handles[RIGHTS_OPEN]) != ERX_ERIGHTS)
		missed |= RIGHTS_MISSED_OPEN;
	if (erx_mem_seal(handles[RIGHTS_OPEN_SUPPLY]) != ERX_OK)
		missed |= RIGHTS_MISSED_OPEN_SUPPLY;
	addr = unset;
	if (erx_mem_dma_addr(handles[RIGHTS_RUN_NO_PHYS], 0, &addr) != ERX_ERIGHTS || addr != unset)
		missed |= RIGHTS_MISSED_RUN_NO_PHYS;
	if (erx_mem_dma_addr(handles[RIGHTS_RUN], 0, &addr) != ERX_OK)
		missed |= RIGHTS_MISSED_RUN;
	return (missed);
}

/*
 * What the maker installs into its child, in order: each without DUP, GIVE or DESTROY, the
 * program's side READ, WRITE and MAP, the session's side READ and MAP and the session's
 * bell TRIGGER alone, as a session installs them.
 */
enum { INSTALL_BUDGET, INSTALL_GROUP, INSTALL_PROGRAM_SIDE, INSTALL_SESSION_SIDE, INSTALL_SESSION_BELL, INSTALL_OTHER,
    INSTALL_ITEMS };
#define INSTALL_RIGHTS	(UINT32_MAX & ~(ERX_HR_DUP | ERX_HR_GIVE | ERX_HR_DESTROY))

/* The rights the maker passes each item with. */
static uint32_t
install_rights(size_t item)
{
	if (item == INSTALL_PROGRAM_SIDE)
		return (ERX_HR_READ | ERX_HR_WRITE | ERX_HR_MAP);
	if (item == INSTALL_SESSION_SIDE)
		return (ERX_HR_READ | ERX_HR_MAP);
	return (item == INSTALL_SESSION_BELL ? ERX_HR_TRIGGER : INSTALL_RIGHTS);
}

/* What MODE_MAKER adds to its child's status when the child ends with another than PROGRAM_STATUS. */
#define CHILD_FAILED	INT64_C(1000)

/*
 * Installs the program's handles into child as a session does, after the passes a
 * task may not make: of a space or gate handle, into its own space, or into a handle
 * that names no space. Fills values with what the pass made of each item.
 */
static int64_t
maker_install(uint64_t child, uint64_t gate, const uint64_t handles[INSTALL_ITEMS], uint64_t values[INSTALL_ITEMS])
{
	item_put(0, child, INSTALL_RIGHTS);
	if (erx_cap_pass(ERX_CAP_SELF, child, 1) != ERX_ENOTSUP)
		return (100);
	item_put(0, gate, INSTALL_RIGHTS);
	if (erx_cap_pass(ERX_CAP_SELF, child, 1) != ERX_ENOTSUP)
		return (101);
	item_put(0, handles[INSTALL_PROGRAM_SIDE], INSTALL_RIGHTS);
	if (erx_cap_pass(ERX_CAP_SELF, ERX_CAP_SELF, 1) != ERX_ENOTSUP)
		return (102);
	if (erx_cap_pass(ERX_CAP_SELF, handles[INSTALL_PROGRAM_SIDE], 1) != ERX_ETYPE)
		return (103);
	/* At most ERX_MSG_CAPS items a call. */
	for (size_t first = 0; first < INSTALL_ITEMS; first += ERX_MSG_CAPS) {
		const size_t count = INSTALL_ITEMS - first < ERX_MSG_CAPS ? INSTALL_ITEMS - first : ERX_MSG_CAPS;

		for (size_t item = 0; item < count; item++)
			item_put(item, handles[first + item], install_rights(first + item));
		if (erx_cap_pass(ERX_CAP_SELF, child, (uint32_t)count) != ERX_OK)
			return (104);
		for (size_t item = 0; item < count; item++)
			values[first + item] = item_value(item);
	}
	return (0);
}

/*
 * The child's starting registers, as a session writes a program's: the installed
 * values in program_arg's object registers, budget to doorbell, PROGRAM_MARK with its
 * index in the registers past them, where a session puts its feature words, and
 * PROGRAM_TAG in the last.
 */
static void
program_registers(uint64_t pc, const uint64_t values[INSTALL_ITEMS])
{
	erx_fiasco_start_t start = { 0 };
	const uint64_t *const words = (const uint64_t *)(const void *)&start;

	start.regs.pc = pc;
	for (uint32_t index = 0; index < ERX_FIASCO_START_ARGS; index++)
		start.regs.gpr[index] = PROGRAM_MARK | index;
	start.regs.gpr[ERX_PROGRAM_ARG_BUDGET] = values[INSTALL_BUDGET];
	start.regs.gpr[ERX_PROGRAM_ARG_GROUP] = values[INSTALL_GROUP];
	start.regs.gpr[ERX_PROGRAM_ARG_OWN_SIDE] = values[INSTALL_PROGRAM_SIDE];
	start.regs.gpr[ERX_PROGRAM_ARG_PEER_SIDE] = values[INSTALL_SESSION_SIDE];
	start.regs.gpr[ERX_PROGRAM_ARG_DOORBELL] = values[INSTALL_SESSION_BELL];
	start.regs.gpr[PROGRAM_TAG_ARG] = PROGRAM_TAG;
	for (size_t word = 0; word < sizeof(start) / sizeof(uint64_t); word++)
		atomic_store_explicit(&erx_utcb_self()->mr[word], words[word], memory_order_relaxed);
}

/*
 * Waits until the child has written its side. The child's dispatcher registers before
 * the child's own code runs (erx_fiasco_task_main), and that registration makes the
 * waiting bind of the child's doorbell, so a ring from then on is delivered live.
 */
static bool
child_running(void)
{
	const uint64_t deadline = erx_fiasco_clock_ns() + BELL_WAIT_NS;

	while (atomic_load_explicit(channel_word(PROGRAM_SIDE_ADDR, 0), memory_order_acquire) != WRITER_PATTERN) {
		if (erx_fiasco_clock_ns() >= deadline)
			return (false);
		erx_yield();
	}
	return (true);
}

/*
 * Starts the ringer (MODE_RINGER), a second program of the session: a space below this
 * task's own, charged to budget, the one the root passed this task, reporting to gate, that runs index 0 of the
 * slice. The one handle it gets is a copy of the child's doorbell, passed with TRIGGER
 * alone, as the pass reports, so admission refuses the ringer's unbind of it, which takes BIND.
 */
static int64_t
ringer_start(uint64_t budget, uint64_t slice, uint64_t gate, uint64_t program_bell)
{
	uint64_t ringer, pc, desc = 0, thread;

	if (erx_space_create(budget, ERX_CAP_SELF, gate, RINGER_LABEL, 0, CREATED_CAP_LIMIT, &ringer) != ERX_OK ||
	    erx_image_map(ringer, slice, 0, &pc) != ERX_OK)
		return (85);
	item_put(0, program_bell, ERX_HR_TRIGGER);
	if (erx_cap_pass(ERX_CAP_SELF, ringer, 1) != ERX_OK || !erx_utcb_mr_load(erx_utcb_self(), 0, &desc) ||
	    erx_msg_item_desc_type_get(desc) != ERX_K_IRQ || erx_msg_item_desc_rights_get(desc) != ERX_HR_TRIGGER ||
	    item_value(0) == ERX_CAP_NULL)
		return (86);
	first_registers(pc, MODE_RINGER | item_value(0) << SLOT_SHIFT);
	if (erx_thread_create(ERX_CAP_SELF, ringer, 0, ERX_THREAD_CLASS_WORKER, &thread) != ERX_OK ||
	    erx_thread_start(thread) != ERX_OK)
		return (87);
	return (0);
}

/* What MODE_MAKER adds to the ringer's status when the ringer ends with another than 0. */
#define RINGER_FAILED	INT64_C(2000)

/*
 * Takes both programs' exit records, in either order: the child's with PROGRAM_STATUS
 * and the ringer's with 0. Each program's own status names the step it failed at, above
 * CHILD_FAILED or RINGER_FAILED. No record is 80, a fault record 88, and a label taken
 * twice or unknown 81.
 */
static int64_t
maker_ends(void)
{
	erx_fault_t record;
	uint64_t label;
	bool child_ended = false, ringer_ended = false;

	while (!child_ended || !ringer_ended) {
		if (!record_take(&record, &label))
			return (80);
		if (record.kind != ERX_FAULT_EXIT)
			return (88);
		if (label == MAKER_LABEL && !child_ended) {
			if (record.status != PROGRAM_STATUS)
				return (CHILD_FAILED + record.status);
			child_ended = true;
		} else if (label == RINGER_LABEL && !ringer_ended) {
			if (record.status != 0)
				return (RINGER_FAILED + record.status);
			ringer_ended = true;
		} else {
			return (81);
		}
	}
	return (0);
}

/*
 * What a session makes for each program, from this task's own authority (MODE_MAKER):
 * a budget carved from the one the root passed it (BUDGET_ARG), a budget carved from that,
 * a group, another group and a bell charged to them, and a child below its own space,
 * charged to the first budget, that will run index 0 of the slice the root passed in
 * the new group. A task resizes no budget and makes no line. From its own budget it
 * makes the channel: the program's side and the session's side, which it maps as a session
 * does (channel_map), and the program's doorbell (program_bell), which it binds into the
 * new group, its creator's to bind into though the child becomes its home, and it binds
 * the bell, the session's doorbell, into its own home group. It installs the budget,
 * the group, both sides, the bell and the other group into the child (maker_install),
 * leaves the other group's value in its own side, and starts the child with the values
 * in its argument registers (mode_program). Once the child has written its side
 * (child_running), a second program of the session, the ringer, rings the child's
 * doorbell through a copy of the handle passed to it (ringer_start). The child's first
 * thread ends with PROGRAM_STATUS and the ringer's with 0 (maker_ends), and the ring of
 * the bell the child made before it ended reaches this task's executor. The first
 * budget's destroy takes everything charged to either budget, the bell included.
 */
static int64_t
mode_maker(uint64_t argument, uint64_t held)
{
	const uint64_t slice = argument >> MAKER_SLICE_SHIFT & HANDLE_MASK;
	uint64_t budget, carved, group, other, bell, program_side, session_side, program_bell, refused, gate, child, pc,
	    thread;
	uint64_t handles[INSTALL_ITEMS], values[INSTALL_ITEMS];
	int64_t step;

	if (erx_budget_create(held, ERX_BUDGET_WALL, MAKER_PAGES, MAKER_PAGES, &budget) != ERX_OK ||
	    erx_budget_create(budget, ERX_BUDGET_ELASTIC, 1, 2, &carved) != ERX_OK)
		return (70);
	if (erx_budget_resize(budget, 1, 1) != ERX_ENOTSUP)
		return (71);
	if (erx_group_create(budget, 0, &group) != ERX_OK || erx_group_create(budget, 0, &other) != ERX_OK ||
	    erx_irq_create(carved, 0, ERX_IRQ_SOFT, 0, &bell, NULL) != ERX_OK)
		return (72);
	if (erx_irq_create(budget, 0, ERX_IRQ_LINE, 0, &refused, NULL) != ERX_ENOTSUP)
		return (73);
	if (erx_gate_create(budget, &gate) != ERX_OK ||
	    erx_space_create(budget, ERX_CAP_SELF, gate, MAKER_LABEL, 0, CREATED_CAP_LIMIT, &child) != ERX_OK ||
	    erx_image_map(child, slice, 0, &pc) != ERX_OK)
		return (74);
	if (erx_mem_create(ERX_CAP_SELF, PAGE, 0, &program_side) != ERX_OK || erx_mem_create(ERX_CAP_SELF, PAGE, 0, &session_side) != ERX_OK ||
	    erx_irq_create(ERX_CAP_SELF, 0, ERX_IRQ_SOFT, 0, &program_bell, NULL) != ERX_OK ||
	    !channel_map(SESSION_SIDE_ADDR, session_side, PROGRAM_SIDE_ADDR, program_side))
		return (75);
	if (erx_irq_bind(program_bell, group, CHANNEL_LABEL) != ERX_OK)
		return (76);
	if (erx_irq_bind(bell, ERX_CAP_SELF, BELL_LABEL) != ERX_OK)
		return (77);
	handles[INSTALL_BUDGET] = budget;
	handles[INSTALL_GROUP] = group;
	handles[INSTALL_PROGRAM_SIDE] = program_side;
	handles[INSTALL_SESSION_SIDE] = session_side;
	handles[INSTALL_SESSION_BELL] = bell;
	handles[INSTALL_OTHER] = other;
	step = maker_install(child, gate, handles, values);
	if (step != 0)
		return (step);
	atomic_store_explicit(channel_word(SESSION_SIDE_ADDR, CHANNEL_OTHER_WORD), values[INSTALL_OTHER],
	    memory_order_release);
	program_registers(pc, values);
	if (erx_thread_create(ERX_CAP_SELF, child, group, ERX_THREAD_CLASS_WORKER, &thread) != ERX_OK)
		return (78);
	if (erx_gate_bind(gate, ERX_CAP_SELF_THREAD, 0) != ERX_OK || erx_thread_start(thread) != ERX_OK)
		return (79);
	if (!child_running())
		return (84);
	step = ringer_start(held, slice, gate, program_bell);
	if (step == 0)
		step = maker_ends();
	if (step != 0)
		return (step);
	step = bell_run(bell << BELL_SHIFT | ERX_CAP_NULL << BACK_SHIFT, BELL_LABEL);
	if (step != 0)
		return (step);
	/* The channel's objects go after the program's budget, as a session deletes them. */
	if (erx_object_destroy(budget) != ERX_OK || erx_irq_trigger(bell) != ERX_ESTALE)
		return (82);
	return (erx_object_destroy(program_bell) == ERX_OK && erx_object_destroy(program_side) == ERX_OK &&
	    erx_object_destroy(session_side) == ERX_OK ? 0 : 83);
}

/*
 * The child MODE_MAKER starts (PROGRAM_TAG): checks each marked register, maps its own
 * side read-write and its peer side, the session's, read-only, finds the other group's
 * value in the peer side, makes a doorbell of its own from the
 * passed budget, which the other group, neither its home nor its own, refuses, and
 * may neither unbind nor move the session's doorbell, which it holds without BIND. Writes
 * WRITER_PATTERN in its own side, and, once its executor took the program's doorbell under
 * CHANNEL_LABEL, rings the session's doorbell. Ends with PROGRAM_STATUS.
 */
static int64_t
mode_program(const uint64_t args[ERX_FIASCO_START_ARGS])
{
	uint64_t own, other;
	int64_t step;

	for (uint32_t at = ERX_PROGRAM_ARG_DOORBELL + 1; at < PROGRAM_TAG_ARG; at++)
		if (args[at] != (PROGRAM_MARK | at))
			return (130);
	if (args[ERX_PROGRAM_ARG_BUDGET] == ERX_CAP_NULL || args[ERX_PROGRAM_ARG_GROUP] == ERX_CAP_NULL ||
	    !channel_map(PROGRAM_SIDE_ADDR, args[ERX_PROGRAM_ARG_OWN_SIDE], SESSION_SIDE_ADDR, args[ERX_PROGRAM_ARG_PEER_SIDE]))
		return (133);
	if (erx_irq_create(args[ERX_PROGRAM_ARG_BUDGET], 0, ERX_IRQ_SOFT, 0, &own, NULL) != ERX_OK)
		return (134);
	other = atomic_load_explicit(channel_word(SESSION_SIDE_ADDR, CHANNEL_OTHER_WORD), memory_order_acquire);
	if (erx_irq_bind(own, other, BELL_LABEL) != ERX_ETYPE)
		return (135);
	if (erx_irq_bind(args[ERX_PROGRAM_ARG_DOORBELL], ERX_CAP_NULL, 0) != ERX_ERIGHTS ||
	    erx_irq_bind(args[ERX_PROGRAM_ARG_DOORBELL], ERX_CAP_SELF, BELL_LABEL) != ERX_ERIGHTS)
		return (136);
	atomic_store_explicit(channel_word(PROGRAM_SIDE_ADDR, 0), WRITER_PATTERN, memory_order_release);
	step = bell_run(ERX_CAP_NULL << BELL_SHIFT | args[ERX_PROGRAM_ARG_DOORBELL] << BACK_SHIFT, CHANNEL_LABEL);
	return (step == 0 ? PROGRAM_STATUS : step);
}

/*
 * The ringer MODE_MAKER starts beside its child, holding the child's doorbell, which the
 * maker bound into the child's group with TRIGGER alone: it may not unbind it, which
 * takes BIND, and its ring reaches the child's executor under
 * CHANNEL_LABEL. Ends with 0.
 */
static int64_t
mode_ringer(uint64_t doorbell)
{
	if (erx_irq_bind(doorbell, ERX_CAP_NULL, 0) != ERX_ERIGHTS)
		return (140);
	return (erx_irq_trigger(doorbell) == ERX_OK ? 0 : 141);
}

/* The Fiasco slot of a gate handle's entry, where the root placed its capability. */
static uint64_t
entry_slot(uint64_t handle)
{
	return (erx_fiasco_window_slot_cap(ERX_FIASCO_TASK_KIND_TASK, ERX_FIASCO_WINDOW_GATE,
	    (uint32_t)(ERX_BACKEND_HANDLE_NUMBER(handle) - 1)));
}

/* A tag of words words and no item. */
static erx_msgtag_t
words_tag(unsigned words)
{
	erx_msgtag_t tag = { 0 };

	(void)erx_msgtag_raw_words_set(&tag.raw, words);
	return (tag);
}

/* A message of words words, from GATE_WORD with index first on, in the public UTCB. */
static erx_msgtag_t
gate_message(uint64_t first, unsigned words)
{
	for (unsigned word = 0; word < words; word++)
		(void)erx_utcb_mr_store(erx_utcb_self(), word, GATE_WORD | (first + word));
	return (words_tag(words));
}

/* The pass refusals of MODE_GATE, each its own step: ERX_OK once all hold. */
static int64_t
gate_refusals(uint64_t budget, uint64_t faults, uint64_t calls, uint64_t child)
{
	uint64_t other;

	/* An unbound gate does not pass, so a message gate always has a receiver. */
	item_put(0, calls, ERX_HR_CALL);
	if (erx_cap_pass(ERX_CAP_SELF, child, 1) != ERX_ENOTSUP)
		return (150);
	/* A gate a space names as its fault gate does not pass. */
	item_put(0, faults, ERX_HR_CALL);
	if (erx_cap_pass(ERX_CAP_SELF, child, 1) != ERX_ENOTSUP)
		return (151);
	/* A label past the mark's room is refused. */
	if (erx_gate_bind(calls, ERX_CAP_SELF_THREAD, ERX_FIASCO_GATE_LABEL_END) != ERX_EINVAL ||
	    erx_gate_bind(calls, ERX_CAP_SELF_THREAD, GATE_LABEL) != ERX_OK)
		return (152);
	/* The pass holds CALL alone, whatever the item asks. */
	item_put(0, calls, ERX_HR_CALL | ERX_HR_SERVE | ERX_HR_DESTROY);
	if (erx_cap_pass(ERX_CAP_SELF, child, 1) != ERX_OK ||
	    erx_msg_item_desc_rights_get(atomic_load_explicit(&erx_utcb_self()->mr[0], memory_order_relaxed)) != ERX_HR_CALL)
		return (153);
	/* A message gate is no space's fault gate, and has no unbind. */
	if (erx_space_create(budget, ERX_CAP_SELF, calls, GATE_CHILD_LABEL, 0, CREATED_CAP_LIMIT, &other) != ERX_ENOTSUP ||
	    erx_gate_bind(calls, ERX_CAP_NULL, 0) != ERX_ENOTSUP)
		return (154);
	return (ERX_OK);
}

/*
 * Serves the child's calls until its exit record: two words answered with their sum, any
 * other count with none, a send's reply finding no caller and the wait not going on. Each
 * wait starts with a window open at the window entry's slot, which the wait closes, so the
 * slot stays empty through every call. The tag's kind tells the one delivery of bell, bound
 * under the gate's label, from the child's call of no words, and the record from both. The
 * first message is the child's first call, so its trigger and ack through the gate's handle
 * delivered nothing. Returns GATE_ENDED with the item call's status the last call carried.
 */
static int64_t
gate_serve(void)
{
	const uint64_t deadline = erx_fiasco_clock_ns() + CREATOR_WAIT_NS;
	const uint64_t window = erx_fiasco_window_slot_cap(ERX_FIASCO_TASK_KIND_TASK, ERX_FIASCO_WINDOW_IRQ,
	    GATE_WINDOW_ENTRY);
	uint64_t label, first = 0, second = 0, item_status = UINT64_MAX;
	unsigned sends = 0, deliveries = 0, calls = 0;
	erx_msgtag_t got, answer;
	erx_fault_t record;
	uint64_t words[sizeof(record) / sizeof(uint64_t)];
	int status;

	raw_window_open(window);
	status = erx_ipc_wait(deadline, &got, &label);
	for (;;) {
		if (status == ERX_ENOCALLER) {
			sends++;
			raw_window_open(window);
			status = erx_ipc_wait(deadline, &got, &label);
			continue;
		}
		if (status != ERX_OK)
			return (160);
		if (label == GATE_CHILD_LABEL)
			break;
		if (label != GATE_LABEL || !raw_slot_empty(window))
			return (161);
		if (erx_msgtag_raw_kind_get(got.raw) == ERX_MSG_DELIVERY) {
			if (erx_msgtag_raw_words_get(got.raw) != 0)
				return (164);
			deliveries++;
			raw_window_open(window);
			status = erx_ipc_wait(deadline, &got, &label);
			continue;
		}
		if (erx_msgtag_raw_kind_get(got.raw) != ERX_MSG_MESSAGE || (calls++ == 0 &&
		    (erx_msgtag_raw_words_get(got.raw) != 2 || !erx_utcb_mr_load(erx_utcb_self(), 0, &first) ||
		    first != (GATE_WORD | 1))))
			return (165);
		answer = words_tag(0);
		if (erx_msgtag_raw_words_get(got.raw) == 2 && erx_utcb_mr_load(erx_utcb_self(), 0, &first) &&
		    erx_utcb_mr_load(erx_utcb_self(), 1, &second)) {
			if (first == (GATE_WORD | 6))
				item_status = second;
			(void)erx_utcb_mr_store(erx_utcb_self(), 0, first + second);
			(void)erx_msgtag_raw_words_set(&answer.raw, 1);
		}
		raw_window_open(window);
		status = erx_ipc_reply_wait(answer.raw, deadline, &got, &label);
	}
	for (size_t word = 0; word < sizeof(words) / sizeof(words[0]); word++)
		words[word] = atomic_load_explicit(&erx_utcb_self()->mr[word], memory_order_relaxed);
	__builtin_memcpy(&record, words, sizeof(words));
	if (erx_msgtag_raw_kind_get(got.raw) != ERX_MSG_RECORD || record.kind != ERX_FAULT_EXIT)
		return (162);
	/* The child's own step, its status, from 170 on. */
	if (record.status != 0)
		return (record.status > 0 && record.status < 1000 ? record.status : 166);
	if (sends != 1 || deliveries != 1)
		return (167);
	return (item_status <= 0xffff ? GATE_ENDED | (int64_t)item_status : 163);
}

/* gate_dead's thread's clear word, which its reaper stores 0 to once the thread is deleted. */
static _Atomic uint32_t gate_dead_word = 1;

/* gate_dead's second thread: bound to the gate across its pass, it ends at once. */
static void
gate_dead_thread(uint64_t argument)
{
	(void)argument;
	erx_thread_exit();
}

/*
 * A message gate whose thread has ended, for the child to call (MODE_CALLER): bound to a
 * second thread of this task, as a gate is bound to any thread of its binder's own, and
 * passed into the child at CALL while bound; the thread then exits, and this returns once
 * the reaper has deleted it, so every call of the child's comes after the deletion. Its
 * handle travels in the child's argument without its generation, which is 0 in the
 * child's fresh table, as for the gate at SLOT_SHIFT. Its
 * Fiasco gate keeps its reference to the dead thread, which refuses every call. *value is
 * the child's entry.
 */
static int64_t
gate_dead(uint64_t budget, uint64_t child, uint64_t *value)
{
	const uint64_t deadline = erx_fiasco_clock_ns() + CREATOR_WAIT_NS;
	uint64_t gate, thread;

	if (erx_gate_create(budget, &gate) != ERX_OK || !executor_create(gate_dead_thread, 0, &thread) ||
	    erx_gate_bind(gate, thread, GATE_LABEL) != ERX_OK)
		return (168);
	item_put(0, gate, ERX_HR_CALL);
	if (erx_cap_pass(ERX_CAP_SELF, child, 1) != ERX_OK)
		return (169);
	*value = item_value(0);
	if (erx_fiasco_thread_set_clear_word(thread, (uint64_t)(uintptr_t)&gate_dead_word) != ERX_OK ||
	    erx_thread_start(thread) != ERX_OK)
		return (159);
	while (atomic_load_explicit(&gate_dead_word, memory_order_acquire) != 0) {
		if (erx_fiasco_clock_ns() >= deadline)
			return (149);
		erx_yield();
	}
	return (ERX_OK);
}

/*
 * A copy of calls without CALL, made after the pass made the gate's IPC gate: the one
 * placement puts the IPC gate only at an entry that holds CALL (erx_fiasco_gate_place),
 * so the copy's slot in this task's gate window is empty and a call through it, with a
 * deadline, is the root's to answer, ERX_ERIGHTS. Were the IPC gate placed, the call would
 * reach this thread, the gate's, which is not receiving, and end at the deadline.
 */
static int64_t
gate_uncallable(uint64_t calls)
{
	const uint64_t deadline = erx_fiasco_clock_ns() + UNCALLABLE_WAIT_NS;
	erx_msgtag_t reply;
	uint64_t copy;
	int status;

	if (erx_cap_dup(calls, UINT32_MAX & ~ERX_HR_CALL, &copy) != ERX_OK)
		return (148);
	status = erx_ipc_call(copy, words_tag(0).raw, deadline, deadline, &reply);
	if (erx_cap_close((erx_cap_t){ .raw = copy }) != ERX_OK)
		return (146);
	if (status != ERX_ERIGHTS)
		return (147);
	return (ERX_OK);
}

/*
 * A session's file gate, made from this task's own authority (MODE_GATE): a gate the
 * child's space names as its fault gate, and a message gate bound to this thread with
 * GATE_LABEL and passed into the child at CALL alone, after the pass refusals
 * (gate_refusals), a copy of it without CALL that no call goes through (gate_uncallable),
 * and a second message gate whose thread has ended (gate_dead). A soft
 * IRQ object bound to this thread under the same label is triggered once. The child
 * (MODE_CALLER) calls through the gates; this thread serves the calls and takes the
 * trigger and the child's exit record on the same receive (gate_serve).
 */
static int64_t
mode_gate(uint64_t argument, uint64_t held)
{
	const uint64_t slice = argument >> MAKER_SLICE_SHIFT & HANDLE_MASK;
	uint64_t budget, faults, calls, child, pc, thread, value, dead, bell;
	int64_t step;

	if (erx_budget_create(held, ERX_BUDGET_WALL, MAKER_PAGES, MAKER_PAGES, &budget) != ERX_OK ||
	    erx_gate_create(budget, &faults) != ERX_OK || erx_gate_create(budget, &calls) != ERX_OK ||
	    erx_space_create(budget, ERX_CAP_SELF, faults, GATE_CHILD_LABEL, 0, CREATED_CAP_LIMIT, &child) != ERX_OK ||
	    erx_image_map(child, slice, 0, &pc) != ERX_OK || erx_gate_bind(faults, ERX_CAP_SELF_THREAD, 0) != ERX_OK)
		return (155);
	step = gate_refusals(budget, faults, calls, child);
	if (step != ERX_OK)
		return (step);
	/* Before the next call, which writes the message registers the pass answered in. */
	value = item_value(0);
	step = gate_uncallable(calls);
	if (step != ERX_OK)
		return (step);
	step = gate_dead(budget, child, &dead);
	if (step != ERX_OK)
		return (step);
	if (erx_irq_create(budget, 0, ERX_IRQ_SOFT, 0, &bell, NULL) != ERX_OK ||
	    erx_irq_bind(bell, ERX_CAP_SELF_THREAD, GATE_LABEL) != ERX_OK || erx_irq_trigger(bell) != ERX_OK)
		return (158);
	first_registers(pc, MODE_CALLER | value << SLOT_SHIFT | dead << GATE_DEAD_SHIFT);
	if (erx_thread_create(ERX_CAP_SELF, child, 0, ERX_THREAD_CLASS_WORKER, &thread) != ERX_OK || erx_thread_start(thread) != ERX_OK)
		return (156);
	step = gate_serve();
	return (erx_object_destroy(budget) == ERX_OK ? step : 157);
}

/* The IPC error of the alias thread's grant, ALIAS_SENDING until it has one. */
#define ALIAS_SENDING	UINT64_MAX
static _Atomic uint64_t alias_send_error = ALIAS_SENDING;

/* The second thread of MODE_ALIAS: grants the page at ALIAS_ADDR through the gate at slot. */
static void
alias_sender(uint64_t slot)
{
	atomic_store_explicit(&alias_send_error, raw_send_grant(slot, ALIAS_ADDR), memory_order_release);
	erx_thread_exit();
}

/* Starts alias_sender, an executor of this task's group. */
static bool
alias_sender_start(uint64_t slot)
{
	uint64_t thread;

	return (executor_create(alias_sender, slot, &thread) && erx_thread_start(thread) == ERX_OK);
}

/* A word of the page at addr, which this task maps there. */
static uint64_t
alias_word(uint64_t addr)
{
	return (atomic_load_explicit((_Atomic uint64_t *)(uintptr_t)addr, memory_order_relaxed));
}

/*
 * What became of a page granted to ALIAS_TARGET_ADDR: whether it stays there once the root
 * takes it back at ALIAS_ADDR, and whether the pool gives it out again while it does.
 */
static int64_t
alias_moved(void)
{
	uint64_t kept;

	if (alias_word(ALIAS_TARGET_ADDR) != ALIAS_PATTERN)
		return (184);
	if (erx_vm_decommit(ERX_CAP_SELF, ALIAS_ADDR, PAGE) != ERX_OK)
		return (185);
	/* A read, not a fault: the page is still mapped here, and the pool has it back. */
	kept = alias_word(ALIAS_TARGET_ADDR);
	if (erx_vm_reserve(ERX_CAP_SELF, ALIAS_REUSE_ADDR, PAGE, ERX_VM_FIXED | ERX_VM_NOREPLACE, NULL) != ERX_OK ||
	    erx_vm_commit(ERX_CAP_SELF, ALIAS_REUSE_ADDR, PAGE) != ERX_OK)
		return (189);
	atomic_store_explicit((_Atomic uint64_t *)(uintptr_t)ALIAS_REUSE_ADDR, ALIAS_REUSE_PATTERN, memory_order_relaxed);
	if (alias_word(ALIAS_TARGET_ADDR) == ALIAS_REUSE_PATTERN)
		return (ALIAS_REUSED);
	return (kept == ALIAS_PATTERN ? ALIAS_MOVED : ALIAS_SCRUBBED);
}

/*
 * A task's grant of its own page to a window of its own (MODE_ALIAS, modes.h): the gate
 * bound to this thread reaches this task's own slots once the gate has passed into a child
 * and this task copies its entry, so a second thread can send this thread a typed item.
 * The status says the step that went wrong: 180 the private page, 181 the gate and the child,
 * 182 the pass or the copy, 183 the second thread, 190 the item not refused with both
 * overflows, 192 the page gone from ALIAS_ADDR, 191 the budget's destroy; alias_moved gives
 * 184, 185 and 189 for its own steps and the outcomes modes.h names.
 */
static int64_t
mode_alias(uint64_t held)
{
	const uint64_t deadline = erx_fiasco_clock_ns() + CREATOR_WAIT_NS;
	uint64_t budget, faults, calls, child, copy, wait_error, send_error;
	unsigned items = 0;

	if (erx_vm_reserve(ERX_CAP_SELF, ALIAS_ADDR, PAGE, ERX_VM_FIXED | ERX_VM_NOREPLACE, NULL) != ERX_OK ||
	    erx_vm_commit(ERX_CAP_SELF, ALIAS_ADDR, PAGE) != ERX_OK)
		return (180);
	atomic_store_explicit((_Atomic uint64_t *)(uintptr_t)ALIAS_ADDR, ALIAS_PATTERN, memory_order_relaxed);
	if (erx_budget_create(held, ERX_BUDGET_WALL, MAKER_PAGES, MAKER_PAGES, &budget) != ERX_OK ||
	    erx_gate_create(budget, &faults) != ERX_OK || erx_gate_create(budget, &calls) != ERX_OK ||
	    erx_space_create(budget, ERX_CAP_SELF, faults, GATE_CHILD_LABEL, 0, CREATED_CAP_LIMIT, &child) != ERX_OK ||
	    erx_gate_bind(faults, ERX_CAP_SELF_THREAD, 0) != ERX_OK ||
	    erx_gate_bind(calls, ERX_CAP_SELF_THREAD, GATE_LABEL) != ERX_OK)
		return (181);
	item_put(0, calls, ERX_HR_CALL);
	if (erx_cap_pass(ERX_CAP_SELF, child, 1) != ERX_OK || erx_cap_dup(calls, ERX_HR_CALL, &copy) != ERX_OK ||
	    raw_slot_empty(entry_slot(copy)))
		return (182);
	if (!alias_sender_start(entry_slot(copy)))
		return (183);
	raw_memory_window_open(ALIAS_TARGET_ADDR);
	wait_error = raw_wait(ALIAS_WAIT_US, &items);
	raw_window_close();
	while ((send_error = atomic_load_explicit(&alias_send_error, memory_order_acquire)) == ALIAS_SENDING &&
	    erx_fiasco_clock_ns() < deadline)
		erx_yield();
	if (send_error == 0 && wait_error == 0 && items == 1)
		return (alias_moved());
	/*
	 * Fiasco ends the grant with the send phase's overflow and the wait with the receive phase's,
	 * so the window took nothing.
	 */
	if (send_error != RAW_SEND_OVERFLOW || wait_error != RAW_RECEIVE_OVERFLOW)
		return (190);
	/* A grant that went through and was then reported refused would leave this read to fault. */
	if (alias_word(ALIAS_ADDR) != ALIAS_PATTERN)
		return (192);
	return (erx_object_destroy(budget) == ERX_OK ? 0 : 191);
}

/*
 * Whether the calling task's windows are a task's, which its start widened from the root's
 * (root_layout.h): in each, the last entry reaches its slot, and the next and 0 none.
 */
static bool
windows_widened(void)
{
	const uint64_t last = ERX_FIASCO_WINDOW_ENTRIES;

	return (erx_fiasco_window_slot(ERX_FIASCO_WINDOW_IRQ, last) == (ERX_FIASCO_IRQ_SLOT_BASE + last - 1) << L4_CAP_SHIFT &&
	    erx_fiasco_window_slot(ERX_FIASCO_WINDOW_IRQ, last + 1) == L4_INVALID_CAP &&
	    erx_fiasco_window_slot(ERX_FIASCO_WINDOW_GATE, last) == (ERX_FIASCO_GATE_SLOT_BASE + last - 1) << L4_CAP_SHIFT &&
	    erx_fiasco_window_slot(ERX_FIASCO_WINDOW_GATE, last + 1) == L4_INVALID_CAP &&
	    erx_fiasco_window_slot(ERX_FIASCO_WINDOW_GATE, 0) == L4_INVALID_CAP);
}

/*
 * The program behind a session's file gate (MODE_CALLER): its windows are a task's
 * (windows_widened, status 176); a trigger and an ack through
 * the gate's handle find its IRQ slot empty and deliver nothing (ERX_ESTALE, FD1); a call
 * through the gate whose thread has ended is ERX_EDEAD, not reaching the server
 * (docs/design-fiasco.md, "Message gates"); a call through the stub is
 * answered; a raw call with a typed item, the child's own gate, gains nothing, and its
 * status is kept; a raw call of no words is answered with none; a raw send is taken and
 * costs the server nothing; and the next call is answered, carrying the item call's status.
 */
static int64_t
mode_caller(uint64_t gate, uint64_t dead)
{
	const uint64_t slot = entry_slot(gate);
	const uint64_t deadline = erx_fiasco_clock_ns() + CREATOR_WAIT_NS;
	erx_msgtag_t reply;
	uint64_t sum = 0, item_status;

	if (!windows_widened())
		return (176);
	if (erx_irq_trigger(gate) != ERX_ESTALE)
		return (174);
	if (erx_irq_ack(gate) != ERX_ESTALE)
		return (175);
	if (erx_ipc_call(dead, words_tag(0).raw, deadline, deadline, &reply) != ERX_EDEAD)
		return (177);
	if (erx_ipc_call(gate, gate_message(1, 2).raw, ERX_WAIT_FOREVER, ERX_WAIT_FOREVER, &reply) != ERX_OK ||
	    erx_msgtag_raw_words_get(reply.raw) != 1 || !erx_utcb_mr_load(erx_utcb_self(), 0, &sum) || sum != 2 * GATE_WORD + 3)
		return (170);
	item_status = raw_call_item(slot, GATE_WORD);
	if (!raw_call_empty_answered(slot))
		return (171);
	if (raw_send(slot, GATE_WORD | 5) != 0)
		return (172);
	(void)erx_utcb_mr_store(erx_utcb_self(), 0, GATE_WORD | 6);
	(void)erx_utcb_mr_store(erx_utcb_self(), 1, item_status);
	if (erx_ipc_call(gate, words_tag(2).raw, ERX_WAIT_FOREVER, ERX_WAIT_FOREVER, &reply) != ERX_OK ||
	    erx_msgtag_raw_words_get(reply.raw) != 1)
		return (173);
	return (0);
}

static bool
bytes_equal(const uint8_t *bytes, const char *text, size_t length)
{
	for (size_t index = 0; index < length; index++)
		if (bytes[index] != (uint8_t)text[index])
			return (false);
	return (true);
}

/* Whether entry is the file at path, holding these bytes, which it reads where the root mapped the slice. */
static bool
entry_is(const erx_release_entry_t *entry, const char *contents, size_t size)
{
	return (entry->size == size && bytes_equal((const uint8_t *)(uintptr_t)(SLICE_ADDR + entry->offset), contents, size));
}

/*
 * Lists the slice the root passed with erx_release_entry, as a domain's runtime lists
 * its release: each path without its domains/sample/ prefix, the long one whole from
 * its pieces, each file's bytes at its offset from the mapping, and no third entry.
 */
static int64_t
mode_release(uint64_t slice)
{
	static erx_release_entry_t entry;
	const size_t part = sizeof(RELEASE_LONG_PART) - 1;

	if (erx_fiasco_release_entry(slice, 0, true, &entry) != ERX_OK || entry.path_length != sizeof(RELEASE_ALPHA) - 1 ||
	    !bytes_equal(entry.path, RELEASE_ALPHA, entry.path_length) ||
	    !entry_is(&entry, RELEASE_ALPHA_BYTES, sizeof(RELEASE_ALPHA_BYTES) - 1))
		return (80);
	if (erx_fiasco_release_entry(slice, 1, true, &entry) != ERX_OK ||
	    entry.path_length != RELEASE_LONG_PARTS * part + sizeof(RELEASE_LONG_TAIL) - 1 ||
	    !entry_is(&entry, RELEASE_LONG_BYTES, sizeof(RELEASE_LONG_BYTES) - 1))
		return (81);
	for (size_t index = 0; index < RELEASE_LONG_PARTS; index++)
		if (!bytes_equal(entry.path + index * part, RELEASE_LONG_PART, part))
			return (82);
	if (!bytes_equal(entry.path + RELEASE_LONG_PARTS * part, RELEASE_LONG_TAIL, sizeof(RELEASE_LONG_TAIL) - 1))
		return (83);
	return (erx_fiasco_release_entry(slice, 2, false, &entry) == ERX_ERANGE ? 0 : 84);
}

static int64_t
mode_data(void)
{
	if (data_word != DATA_PATTERN)
		return (100);
	data_word = WRITER_PATTERN;
	return (data_word == WRITER_PATTERN ? 0 : 101);
}

/* The first word of erx_task_main's code, through the task's own mapping of it. */
static volatile uint64_t *
code_word(void)
{
	return ((volatile uint64_t *)(uintptr_t)&erx_task_main);
}

/* A write to code shared with every task that runs the image: it faults, so the return is a failure. */
static int64_t
mode_code_write(void)
{
	*code_word() = WRITER_PATTERN;
	return (110);
}

/* A task may not make code, and runs the root's sealed code object, mapped at CODE_ADDR. */
static int64_t
mode_code_run(void)
{
	int64_t (*const code)(void) = (int64_t (*)(void))(uintptr_t)CODE_ADDR;
	uint64_t mem;

	if (erx_mem_create_paged(ERX_CAP_SELF, PAGE, ERX_MEM_CODE, &mem) != ERX_ERIGHTS)
		return (120);
	return (code());
}

int64_t
erx_task_main(const uint64_t args[ERX_FIASCO_START_ARGS])
{
	const uint64_t argument = args[0], budget = args[BUDGET_ARG];

	if (args[PROGRAM_TAG_ARG] == PROGRAM_TAG)
		return (mode_program(args));
	switch (argument & MODE_MASK) {
	case MODE_WRITER:
		return (mode_writer());
	case MODE_READER:
		return (mode_reader());
	case MODE_REVOKED:
		return (mode_revoked(argument >> SLOT_SHIFT));
	case MODE_SLICE_READ:
		return (mode_slice_read(argument >> SLOT_SHIFT));
	case MODE_GROUP:
		return (erx_group_take_ready(1) == ERX_ETYPE ? 0 : 51);
	case MODE_CREATOR:
		return (mode_creator(argument, budget));
	case MODE_FIRST:
		return (mode_first(argument));
	case MODE_HOLDER:
		return (mode_holder(argument >> SLOT_SHIFT));
	case MODE_TIME:
		return (mode_time());
	case MODE_CLOCK:
		return (mode_clock(argument));
	case MODE_SHRINK:
		return (mode_shrink(argument, budget));
	case MODE_RIGHTS:
		return (mode_rights(budget));
	case MODE_CARVE:
		return (mode_carve(argument));
	case MODE_BELL:
		return (bell_run(argument, BELL_LABEL));
	case MODE_MAKER:
		return (mode_maker(argument, budget));
	case MODE_GATE:
		return (mode_gate(argument, budget));
	case MODE_ALIAS:
		return (mode_alias(budget));
	case MODE_CALLER:
		return (mode_caller(argument >> SLOT_SHIFT & HANDLE_MASK, argument >> GATE_DEAD_SHIFT & HANDLE_MASK));
	case MODE_RINGER:
		return (mode_ringer(argument >> SLOT_SHIFT));
	case MODE_RELEASE:
		return (mode_release(argument >> SLOT_SHIFT));
	case MODE_DATA:
		return (mode_data());
	case MODE_CODE_READ:
		return ((int64_t)*code_word());
	case MODE_CODE_WRITE:
		return (mode_code_write());
	case MODE_CODE_RUN:
		return (mode_code_run());
	default:
		return (90);
	}
}

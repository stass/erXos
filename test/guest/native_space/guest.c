/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The root of the mapping suite: memory objects mapped between the root and two tasks of
 * test/guest/native_space/program.c, a destroy that revokes them, and the bounds of a
 * map into a created space, and fault gates: a revoked task's fault reaches the root's
 * gate, and the gate calls' refusals and queue; and spaces: a task that creates spaces
 * below its own, the create's refusals, and a release at the last handle's close; a
 * created space's first thread, which the root makes and starts; budgets and groups as
 * records; handles the root passes into a task with erx_cap_pass; a budget whose
 * last handle a task holds, which ends after that task's end; a program's budgets,
 * group and doorbell that a task makes itself; and slices of the
 * image, which a task lists with erx_release_entry, and erx_mem_copy. Each case says
 * one line, which tools/lib/erx/native_space.rb holds the transcript to.
 */

#include <stdatomic.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "erx/abi.h"
#include "liberx/backend/api.h"
#include "liberx/backend/core/group_report.h"
#include "liberx/backend/core/handles.h"
#include "liberx/backend/fiasco/console.h"
#include "liberx/backend/fiasco/fault_gate.h"
#include "liberx/backend/fiasco/group.h"
#include "liberx/backend/fiasco/launcher.h"
#include "liberx/backend/fiasco/log.h"
#include "liberx/backend/fiasco/object.h"
#include "liberx/backend/fiasco/park.h"
#include "liberx/backend/fiasco/root_layout.h"
#include "liberx/backend/fiasco/root_open.h"
#include "liberx/backend/fiasco/service.h"
#include "erx/pack.h"
#include "liberx/backend/fiasco/service_task_impl.h"
#include "liberx/backend/fiasco/thread.h"
#include "liberx/backend/fiasco/time.h"
#include "liberx/backend/fiasco/vm.h"
#include "liberx/backend/runtime_entry.h"
#include "test/guest/native_space/modes.h"
#include "test/guest/native_space/raw_gate.h"

/* Closes a handle an integer-typed call returned (erx_cap_close takes erx_cap_t). */
static int
handle_close(uint64_t handle)
{
	return (erx_cap_close((erx_cap_t){ .raw = handle }));
}

#define PROGRAM		"boot/native-space"
/* The same program packed as an image entry, as a domain runtime is. */
#define IMAGE_PROGRAM	"boot/native-space-image"
/* The same program again, one byte of it changed after packing (NativeSpace::CORRUPT_PATH). */
#define CORRUPT_PROGRAM	"boot/native-space-corrupt"
/*
 * The file bytes of the program's writable segments, which the image's build plans with
 * erx_elf_plan's host build (tools/lib/erx/native_space.rb, data_bytes): the root reads no
 * executable header itself.
 */
#ifndef ERX_PROGRAM_DATA_BYTES
#error "the build passes the program's writable file bytes, which tools/lib/erx/native_space.rb plans"
#endif
#define PROGRAM_DATA_BYTES	ERX_PROGRAM_DATA_BYTES
#define PAGE		((uint64_t)ERX_PAGE_SIZE)
#define WAIT_NS		UINT64_C(10000000000)
#define SHORT_NS	UINT64_C(1000000)
/* Long enough for a spinning task to reach its fault after a revoke. */
#define SETTLE_NS	UINT64_C(200000000)
/* The handle table of each task the root makes. */
#define TASK_CAP_LIMIT	64u
/* A task_budget's guarantee and cap, room for MODE_MAKER's carve of MAKER_PAGES. */
#define TASK_BUDGET_PAGES	(4 * MAKER_PAGES)
/* Each case's labels and statuses, so a record shows which space and which stop it came from. */
#define REVOKE_LABEL	UINT64_C(0x5e0000000000a000)
#define REVOKE_STATUS	77
/* The slice revoke case's two tasks, slot 0 and slot 1. */
#define SLICE_REVOKE_LABEL	UINT64_C(0x5e00000000020000)
#define QUEUE_LABEL	UINT64_C(0x5e0000000000b000)
/* The thread binds' labels, and the notice case's spaces' labels and its gate's creates and destroys. */
#define BIND_LABEL	UINT64_C(0xb1d0000000000001)
#define NOTICE_LABEL	UINT64_C(0x5e00000000010000)
#define NOTICE_ROUNDS	1000u
/*
 * The empty-notice wait's deadline, and how late it may end: with a notice always queued the
 * receive never blocks, so the wait ends one receive, one take and one clock read past its
 * deadline, a few microseconds, plus the root's own scheduling, which the design leaves unbounded.
 */
#define EMPTY_WAIT_NS	UINT64_C(50000000)
#define EMPTY_LATE_NS	UINT64_C(1000000)
/* A futex word no one wakes, which the notice case's umtx wait blocks on. */
static _Atomic uint32_t notice_never_woken;
#define RELEASE_LABEL	UINT64_C(0x5e0000000000c000)
#define BUDGET_LABEL	UINT64_C(0x5e0000000000d000)
#define HELD_LABEL	UINT64_C(0x5e0000000000e000)
#define IMAGE_LABEL	UINT64_C(0x5e0000000000f000)
#define IMAGE_STATUS	78
/* The most tasks one case holds at once: case_created's other task, creator, child and grandchild. */
#define WARM_TASKS	4u
/* More pages than one erx_mem_copy request copies. */
#define COPY_PAGES	66u

void erx_fiasco_root_main(void);

static uint32_t program_entry;
/* The program's entry, the same in every task the launcher makes from its fixed image. */
static uint64_t program_pc;

static void	item_put(size_t, uint64_t, uint32_t, bool);
static uint64_t	item_word(size_t, size_t);
static bool	task_budget(uint64_t, uint32_t, uint64_t *, uint64_t *);
static int64_t	task_finish(uint64_t, uint64_t, uint64_t);

static void
say(const char *text)
{
	size_t length = 0;

	while (text[length] != '\0')
		length++;
	erx_fiasco_console_write(text, length);
}

static void
say_case(const char *name, bool passed)
{
	say("erx: space: ");
	say(name);
	say(passed ? " ok\n" : " FAILED\n");
}

/* Says " name value", one field of a line under way. */
static void
say_field(const char *name, uint64_t value)
{
	char digits[24];
	size_t used = sizeof(digits) - 1;

	digits[used] = '\0';
	do {
		digits[--used] = (char)('0' + value % 10);
		value /= 10;
	} while (value != 0 && used > 0);
	say(" ");
	say(name);
	say(" ");
	say(&digits[used]);
}

/* Says a count the case compares, so a failure shows what it saw. */
static void
say_count(const char *name, uint64_t value)
{
	say("erx: space:");
	say_field(name, value);
	say("\n");
}

/* Names a step of a case that did not hold, so a failure shows which; returns ok. */
static bool
say_step(const char *name, const char *step, bool ok)
{
	if (!ok) {
		say("erx: space: ");
		say(name);
		say(": ");
		say(step);
		say(" FAILED\n");
	}
	return (ok);
}

/* A task made from the program with its image, whose first thread has not started, and a range reserved there. */
static bool
task_make(uint64_t *space, uint64_t addr, uint64_t pages)
{
	return (erx_fiasco_launch_make(program_entry, 0, space, &program_pc) == ERX_OK &&
	    erx_vm_reserve(*space, addr, pages * PAGE, ERX_VM_FIXED | ERX_VM_NOREPLACE, NULL) == ERX_OK);
}

/* A task the case does not start: stopped and joined, so nothing of it remains. */
static void
task_drop(uint64_t space)
{
	int64_t ignored;

	(void)erx_space_stop(space, 0);
	(void)erx_fiasco_task_join(space, &ignored);
}

/* The tag of a wait of the root's first thread, which the function that waited reads at once. */
static erx_msgtag_t tag;

/* A task made from the program with its image, its records going to gate under label, whose first thread has not started. */
static bool
task_make_gated(uint64_t *space, uint64_t gate, uint64_t label)
{
	uint64_t pc;

	if (erx_space_create(ERX_CAP_SELF, ERX_CAP_SELF, gate, label, 0, TASK_CAP_LIMIT, space) != ERX_OK)
		return (false);
	if (erx_image_map(*space, 0, program_entry, &pc) == ERX_OK)
		return (true);
	task_drop(*space);
	return (false);
}

/*
 * The next record at the gates bound to the calling thread, with its label:
 * a message of a record's words and no items. Any thread of the root's may wait here.
 */
static bool
record_wait(uint64_t deadline, erx_fault_t *record, uint64_t *label)
{
	const erx_utcb_t *const utcb = erx_utcb_self();
	uint64_t words[sizeof(*record) / sizeof(uint64_t)];
	erx_msgtag_t got;

	if (erx_ipc_wait(deadline, &got, label) != ERX_OK ||
	    erx_msgtag_raw_words_get(got.raw) != sizeof(words) / sizeof(words[0]) ||
	    erx_msgtag_raw_items_get(got.raw) != 0)
		return (false);
	for (size_t word = 0; word < sizeof(words) / sizeof(words[0]); word++)
		words[word] = atomic_load_explicit(&utcb->mr[word], memory_order_relaxed);
	__builtin_memcpy(record, words, sizeof(words));
	return (true);
}

/* An exit record of the space under label, from a stop of the root's with status. */
static bool
exit_record_is(const erx_fault_t *record, uint64_t label, uint64_t got_label, int64_t status)
{
	return (record->kind == ERX_FAULT_EXIT && record->status == status && record->space == ERX_FIASCO_TASK_ROOT &&
	    record->thread == UINT64_MAX && got_label == label);
}

/*
 * Blocks the calling thread for ns, on a futex word no one wakes. A root loop that polls
 * for a task's progress, rather than waiting in an IPC or a join, blocks through this
 * between looks: the root's threads run in the root band, above the app band of the tasks
 * it makes, and a task's threads stay on the CPU the root service made them on, so a root
 * that polls without blocking keeps its tasks from ever running (docs/design-fiasco.md,
 * "Bands"). It sleeps out the whole time though the wait ends early, so a settle never
 * depends on the umtx wait the notice case checks.
 */
static void
root_sleep(uint64_t ns)
{
	static _Atomic uint32_t never_woken;
	const uint64_t deadline = erx_fiasco_clock_ns() + ns;

	while (erx_fiasco_clock_ns() < deadline)
		(void)erx_umtx_wait((uint64_t)(uintptr_t)&never_woken, 0, deadline);
}

/* Whether a task sets the signal word at addr before the deadline. */
static bool
signal_wait(uint64_t addr, uint64_t deadline)
{
	while (atomic_load_explicit((_Atomic uint64_t *)(uintptr_t)addr, memory_order_acquire) == 0) {
		if (erx_fiasco_clock_ns() >= deadline)
			return (false);
		root_sleep(SHORT_NS);
	}
	return (true);
}

/* Writes value plus the page's number at the head of each of mem's pages, through a mapping of the root's own. */
static bool
object_fill(uint64_t mem, uint64_t pages, uint64_t value)
{
	uint64_t addr;

	if (erx_vm_reserve(ERX_CAP_SELF, 0, pages * PAGE, 0, &addr) != ERX_OK ||
	    erx_vm_map(ERX_CAP_SELF, addr, pages * PAGE, mem, 0, ERX_PROT_RW) != ERX_OK)
		return (false);
	for (uint64_t page = 0; page < pages; page++)
		atomic_store_explicit((_Atomic uint64_t *)(uintptr_t)(addr + page * PAGE), value + page, memory_order_release);
	return (erx_vm_release(ERX_CAP_SELF, addr, pages * PAGE) == ERX_OK);
}

/*
 * The root maps an object read-write into the writer and read-only into the reader and
 * closes its handle. The writer's bytes reach the reader; the object outlives the
 * handle and the writer's release, and its pages come back at the reader's release.
 */
static void
case_between_tasks(void)
{
	const uint64_t before = erx_fiasco_vm_free_pages();
	int64_t writer_status;
	uint64_t writer = 0, reader = 0, mem, object_cost, reader_from, reader_cost, after_writer;
	bool passed = erx_mem_create(ERX_CAP_SELF, SHARED_PAGES * PAGE, 0, &mem) == ERX_OK;

	/* An object holds its range table's record pages as well as its data pages. */
	object_cost = before - erx_fiasco_vm_free_pages();
	passed = passed && object_fill(mem, SHARED_PAGES, ROOT_PATTERN);

	/* What the reader holds of its own, so what the writer leaves behind can be told from the object. */
	reader_from = erx_fiasco_vm_free_pages();
	passed = passed && task_make(&reader, SHARED_ADDR, SHARED_PAGES) &&
	    erx_vm_map(reader, SHARED_ADDR, SHARED_PAGES * PAGE, mem, 0, ERX_PROT_R) == ERX_OK;
	reader_cost = reader_from - erx_fiasco_vm_free_pages();
	passed = passed && task_make(&writer, SHARED_ADDR, SHARED_PAGES) &&
	    erx_vm_map(writer, SHARED_ADDR, SHARED_PAGES * PAGE, mem, 0, ERX_PROT_RW) == ERX_OK &&
	    handle_close(mem) == ERX_OK;
	writer_status = task_finish(writer, MODE_WRITER, ERX_CAP_NULL);
	say_count("writer_status", (uint64_t)writer_status);
	passed = passed && writer_status == 0;
	after_writer = erx_fiasco_vm_free_pages();
	say_count("pages_held", before - after_writer);
	say_count("pages_expected", reader_cost + object_cost);
	passed = passed && before - after_writer == reader_cost + object_cost;
	say_case("writer_released", passed);
	passed = passed && task_finish(reader, MODE_READER, ERX_CAP_NULL) == 0 && erx_fiasco_vm_free_pages() == before;
	say_case("between_tasks", passed);
}

/*
 * A map into a created space: over a mapping or a committed page, and a release or a
 * protect or decommit that meets a mapping, are refused and change nothing; an offset
 * that wraps, pages past the object or the area, and a space that is no live child are
 * refused too.
 */
static void
case_bounds(void)
{
	const uint64_t before = erx_fiasco_vm_free_pages();
	const uint64_t past = (UINT64_MAX / PAGE) * PAGE;
	uint64_t space, mem, committed;
	bool passed = task_make(&space, SHARED_ADDR, 4) && erx_mem_create(ERX_CAP_SELF, 2 * PAGE, 0, &mem) == ERX_OK &&
	    erx_vm_map(space, SHARED_ADDR, 2 * PAGE, mem, 0, ERX_PROT_RW) == ERX_OK &&
	    erx_vm_commit(space, SHARED_ADDR + 3 * PAGE, PAGE) == ERX_OK;

	committed = erx_fiasco_vm_free_pages();
	passed = passed &&
	    erx_vm_map(space, SHARED_ADDR + PAGE, 2 * PAGE, mem, 0, ERX_PROT_R) == ERX_EINVAL &&
	    erx_vm_map(space, SHARED_ADDR + 3 * PAGE, PAGE, mem, 0, ERX_PROT_R) == ERX_EINVAL &&
	    erx_vm_release(space, SHARED_ADDR, PAGE) == ERX_EINVAL &&
	    erx_vm_decommit(space, SHARED_ADDR + PAGE, PAGE) == ERX_EINVAL &&
	    erx_space_protect(space, SHARED_ADDR, 2 * PAGE, ERX_PROT_R) == ERX_ENOTSUP &&
	    erx_vm_map(space, SHARED_ADDR + 2 * PAGE, PAGE, mem, past, ERX_PROT_R) == ERX_ERANGE &&
	    erx_vm_map(space, SHARED_ADDR + 2 * PAGE, PAGE, mem, 2 * PAGE, ERX_PROT_R) == ERX_ERANGE &&
	    erx_vm_map(space, past, PAGE, mem, 0, ERX_PROT_R) == ERX_ERANGE &&
	    erx_vm_map(space + 1000, SHARED_ADDR + 2 * PAGE, PAGE, mem, 0, ERX_PROT_R) == ERX_ESTALE &&
	    erx_fiasco_vm_free_pages() == committed &&
	    erx_vm_release(space, SHARED_ADDR, 2 * PAGE) == ERX_OK;
	task_drop(space);
	passed = passed && handle_close(mem) == ERX_OK && erx_fiasco_vm_free_pages() == before;
	say_case("bounds", passed);
}

/*
 * An object mapped read-only into two running tasks is destroyed by its creator: each
 * task's next read faults, and its fault record, a memory fault whose thread is
 * unknown, reaches the root's gate under the task's label. The faulting threads stay
 * blocked until the root stops each task, whose exit record follows; the pages come
 * back. A signal page the root shares with them says each has read the object first.
 */
static void
case_revoke(void)
{
	const uint64_t before = erx_fiasco_vm_free_pages();
	uint64_t spaces[2], mem, signal, signal_addr, gate;
	bool passed = erx_mem_create(ERX_CAP_SELF, PAGE, 0, &mem) == ERX_OK && object_fill(mem, 1, ROOT_PATTERN) &&
	    erx_mem_create(ERX_CAP_SELF, PAGE, 0, &signal) == ERX_OK && erx_vm_reserve(ERX_CAP_SELF, 0, PAGE, 0, &signal_addr) == ERX_OK &&
	    erx_vm_map(ERX_CAP_SELF, signal_addr, PAGE, signal, 0, ERX_PROT_RW) == ERX_OK &&
	    erx_gate_create(ERX_CAP_SELF, &gate) == ERX_OK && erx_gate_bind(gate, ERX_CAP_SELF_THREAD, 0) == ERX_OK;
	uint64_t deadline, seen = 0;

	for (uint64_t slot = 0; slot < 2 && passed; slot++)
		passed = task_make_gated(&spaces[slot], gate, REVOKE_LABEL + slot) &&
		    erx_vm_reserve(spaces[slot], SHARED_ADDR, PAGE, ERX_VM_FIXED | ERX_VM_NOREPLACE, NULL) == ERX_OK &&
		    erx_vm_reserve(spaces[slot], SIGNAL_ADDR, PAGE, ERX_VM_FIXED | ERX_VM_NOREPLACE, NULL) == ERX_OK &&
		    erx_vm_map(spaces[slot], SHARED_ADDR, PAGE, mem, 0, ERX_PROT_R) == ERX_OK &&
		    erx_vm_map(spaces[slot], SIGNAL_ADDR, PAGE, signal, 0, ERX_PROT_RW) == ERX_OK &&
		    erx_fiasco_launch_start(spaces[slot], program_pc, MODE_REVOKED | slot << SLOT_SHIFT) == ERX_OK;
	deadline = erx_fiasco_clock_ns() + WAIT_NS;
	for (uint64_t slot = 0; slot < 2 && passed; slot++)
		passed = signal_wait(signal_addr + slot * sizeof(uint64_t), deadline);
	passed = passed && erx_object_destroy(mem) == ERX_OK;
	/*
	 * Both tasks fault at once; the second is stopped before any record is read, and its
	 * fault record outlives the stop, ahead of its exit record. The faults come in either
	 * order, each naming its space under its label.
	 */
	root_sleep(SETTLE_NS);
	passed = passed && erx_space_stop(spaces[1], REVOKE_STATUS) == ERX_OK;
	for (uint64_t taken = 0; taken < 2 && passed; taken++) {
		erx_fault_t record;
		uint64_t label, slot;

		passed = record_wait(erx_fiasco_clock_ns() + WAIT_NS, &record, &label);
		slot = label - REVOKE_LABEL;
		passed = passed && slot < 2 && (seen & (UINT64_C(1) << slot)) == 0 && record.kind == ERX_FAULT_MEMORY &&
		    record.thread == UINT64_MAX && record.space != ERX_FIASCO_TASK_ROOT && record.addr == SHARED_ADDR;
		seen |= passed ? UINT64_C(1) << slot : 0;
	}
	say_count("revoke_faults", seen);
	for (uint64_t slot = 2; slot-- > 0 && passed;) {
		erx_fault_t record;
		uint64_t label;
		int64_t status = 0;

		passed = (slot == 1 || erx_space_stop(spaces[slot], REVOKE_STATUS) == ERX_OK) &&
		    record_wait(erx_fiasco_clock_ns() + WAIT_NS, &record, &label) &&
		    exit_record_is(&record, REVOKE_LABEL + slot, label, REVOKE_STATUS) &&
		    erx_fiasco_task_join_until(spaces[slot], erx_fiasco_clock_ns() + WAIT_NS, &status) == ERX_OK &&
		    status == REVOKE_STATUS;
	}
	passed = passed && erx_vm_release(ERX_CAP_SELF, signal_addr, PAGE) == ERX_OK && handle_close(mem) == ERX_ESTALE &&
	    handle_close(signal) == ERX_OK && erx_object_destroy(gate) == ERX_OK && handle_close(gate) == ERX_ESTALE &&
	    erx_fiasco_vm_free_pages() == before;
	say_case("revoke", passed);
}

/*
 * Two slices of the same program entry, each mapped read-only into a running task of its
 * own, map the same archive pages, yet ending one revokes only the mappings made through
 * it. The first task's next read faults at the root's gate; the second's count of reads
 * still rises after the revoke, and when the root stops it, its exit record comes with no
 * fault of its own ahead of it. A fault is the mapping gone, not a stale handle: the tasks
 * hold no handle of the slices.
 */
static void
case_slice_revoke(void)
{
	const uint64_t before = erx_fiasco_vm_free_pages();
	uint64_t spaces[2], slices[2], signal, signal_addr = 0, gate, deadline, reads = 0;
	bool passed = erx_mem_create(ERX_CAP_SELF, PAGE, 0, &signal) == ERX_OK &&
	    erx_vm_reserve(ERX_CAP_SELF, 0, PAGE, 0, &signal_addr) == ERX_OK &&
	    erx_vm_map(ERX_CAP_SELF, signal_addr, PAGE, signal, 0, ERX_PROT_RW) == ERX_OK &&
	    erx_gate_create(ERX_CAP_SELF, &gate) == ERX_OK && erx_gate_bind(gate, ERX_CAP_SELF_THREAD, 0) == ERX_OK;
	_Atomic uint64_t *const survivor = (_Atomic uint64_t *)(uintptr_t)(signal_addr + sizeof(uint64_t));
	erx_fault_t record;
	uint64_t label;

	for (uint64_t slot = 0; slot < 2 && passed; slot++)
		passed = erx_image_slice(ERX_CAP_SELF, 0, program_entry, 1, &slices[slot]) == ERX_OK &&
		    task_make_gated(&spaces[slot], gate, SLICE_REVOKE_LABEL + slot) &&
		    erx_vm_reserve(spaces[slot], SHARED_ADDR, PAGE, ERX_VM_FIXED | ERX_VM_NOREPLACE, NULL) == ERX_OK &&
		    erx_vm_reserve(spaces[slot], SIGNAL_ADDR, PAGE, ERX_VM_FIXED | ERX_VM_NOREPLACE, NULL) == ERX_OK &&
		    erx_vm_map(spaces[slot], SHARED_ADDR, PAGE, slices[slot], 0, ERX_PROT_R) == ERX_OK &&
		    erx_vm_map(spaces[slot], SIGNAL_ADDR, PAGE, signal, 0, ERX_PROT_RW) == ERX_OK &&
		    erx_fiasco_launch_start(spaces[slot], program_pc, MODE_SLICE_READ | slot << SLOT_SHIFT) == ERX_OK;
	deadline = erx_fiasco_clock_ns() + WAIT_NS;
	for (uint64_t slot = 0; slot < 2 && passed; slot++)
		passed = signal_wait(signal_addr + slot * sizeof(uint64_t), deadline);
	passed = passed && erx_object_destroy(slices[0]) == ERX_OK;
	/* The first task's fault, under its label, at the address the revoked slice was mapped. */
	passed = passed && record_wait(erx_fiasco_clock_ns() + WAIT_NS, &record, &label) &&
	    label == SLICE_REVOKE_LABEL && record.kind == ERX_FAULT_MEMORY && record.thread == UINT64_MAX &&
	    record.space != ERX_FIASCO_TASK_ROOT && record.addr == SHARED_ADDR;
	if (passed) {
		reads = atomic_load_explicit(survivor, memory_order_acquire);
		root_sleep(SETTLE_NS);
		passed = atomic_load_explicit(survivor, memory_order_acquire) > reads;
	}
	say_count("slice_revoke_reads", reads);
	for (uint64_t slot = 0; slot < 2 && passed; slot++) {
		int64_t status = 0;

		passed = erx_space_stop(spaces[slot], REVOKE_STATUS) == ERX_OK &&
		    record_wait(erx_fiasco_clock_ns() + WAIT_NS, &record, &label) &&
		    exit_record_is(&record, SLICE_REVOKE_LABEL + slot, label, REVOKE_STATUS) &&
		    erx_fiasco_task_join_until(spaces[slot], erx_fiasco_clock_ns() + WAIT_NS, &status) == ERX_OK &&
		    status == REVOKE_STATUS;
	}
	passed = passed && erx_vm_release(ERX_CAP_SELF, signal_addr, PAGE) == ERX_OK && handle_close(slices[0]) == ERX_ESTALE &&
	    handle_close(slices[1]) == ERX_OK && handle_close(signal) == ERX_OK && erx_object_destroy(gate) == ERX_OK &&
	    handle_close(gate) == ERX_ESTALE && erx_fiasco_vm_free_pages() == before;
	say_case("slice_revoke", passed);
}

/*
 * What the gate calls refuse: a call through a fault gate's handle (ERX_ENOTSUP), one
 * through an IRQ object's handle (ERX_ETYPE) and one through a duplicate without CALL
 * (ERX_ERIGHTS), which the root answers once Fiasco refuses the call; a call that names
 * an item, a send, a lone reply and a reply with no caller; a bind wider than a message
 * gate's label; a bind of a handle that names no gate, or no
 * entry; a bind to another task's thread; a space whose fault names no gate. A bound thread
 * with nothing queued waits until its deadline.
 */
static void
case_gate_refusals(void)
{
	uint64_t gate, mem, irq = 0, space = 0, thread = 0, refused, label, item_tag = 0, uncalled = ERX_CAP_NULL;
	erx_msgtag_t reply;
	bool passed = erx_gate_create(ERX_CAP_SELF, &gate) == ERX_OK && erx_mem_create(ERX_CAP_SELF, PAGE, 0, &mem) == ERX_OK &&
	    erx_irq_create(ERX_CAP_SELF, 0, ERX_IRQ_SOFT, 0, &irq, NULL) == ERX_OK && task_make_gated(&space, gate, 1) &&
	    erx_thread_create(ERX_CAP_SELF, space, 0, ERX_THREAD_CLASS_WORKER, &thread) == ERX_OK;

	(void)erx_msgtag_raw_items_set(&item_tag, 1);
	passed = passed && erx_ipc_call(gate, 0, 0, 0, &reply) == ERX_ENOTSUP && erx_ipc_call(gate, item_tag, 0, 0, &reply) == ERX_EINVAL &&
	    erx_ipc_call(irq, 0, 0, 0, &reply) == ERX_ETYPE &&
	    erx_cap_dup(gate, UINT32_MAX & ~ERX_HR_CALL, &uncalled) == ERX_OK && erx_ipc_call(uncalled, 0, 0, 0, &reply) == ERX_ERIGHTS &&
	    erx_ipc_send(gate, 0, 0) == ERX_ENOTSUP && erx_ipc_reply(0) == ERX_ENOTSUP &&
	    erx_ipc_reply_wait(0, 0, &reply, &label) == ERX_ENOCALLER &&
	    erx_gate_bind(gate, ERX_CAP_SELF_THREAD, ERX_FIASCO_GATE_LABEL_END) == ERX_EINVAL &&
	    erx_gate_bind(mem, ERX_CAP_SELF_THREAD, 0) == ERX_ETYPE &&
	    erx_gate_bind(gate + 1000, ERX_CAP_SELF_THREAD, 0) == ERX_ESTALE &&
	    erx_gate_bind(gate, thread, 0) == ERX_ENOTSUP &&
	    erx_gate_bind(gate, erx_fiasco_thread_handle(ERX_FIASCO_TASK_THREADS - 1), 0) == ERX_EINVAL &&
	    erx_space_create(ERX_CAP_SELF, ERX_CAP_SELF, mem, 0, 0, TASK_CAP_LIMIT, &refused) == ERX_ETYPE &&
	    erx_gate_bind(gate, ERX_CAP_SELF_THREAD, 0) == ERX_OK &&
	    erx_ipc_wait(erx_fiasco_clock_ns() + SHORT_NS, &tag, &label) == ERX_ETIMEDOUT &&
	    erx_gate_bind(gate, ERX_CAP_NULL, 0) == ERX_OK;
	if (space != 0) {
		int64_t status;

		/* The exit record waits at the unbound gate until the join withdraws it. */
		passed = passed && erx_space_stop(space, 0) == ERX_OK && erx_fiasco_task_join(space, &status) == ERX_OK &&
		    erx_ipc_wait(erx_fiasco_clock_ns() + SHORT_NS, &tag, &label) == ERX_ETIMEDOUT;
	}
	passed = (uncalled == ERX_CAP_NULL || handle_close(uncalled) == ERX_OK) && passed;
	passed = passed && handle_close(mem) == ERX_OK && handle_close(gate) == ERX_OK && handle_close(irq) == ERX_OK;
	say_case("gate_refusals", passed);
}

/*
 * A gate with no thread bound keeps its records, and the thread a later bind names
 * takes them in order. A gate's destroy drops what it holds and leaves its spaces with
 * none, so a later record of theirs is dropped.
 */
static void
case_gate_queue(void)
{
	const uint64_t before = erx_fiasco_vm_free_pages();
	uint64_t gate, other, first, second, third, label;
	erx_fault_t record;
	int64_t status;
	bool passed = erx_gate_create(ERX_CAP_SELF, &gate) == ERX_OK && task_make_gated(&first, gate, QUEUE_LABEL) &&
	    task_make_gated(&second, gate, QUEUE_LABEL + 1);

	passed = passed && erx_space_stop(second, 6) == ERX_OK && erx_space_stop(first, 5) == ERX_OK &&
	    erx_gate_bind(gate, ERX_CAP_SELF_THREAD, 0) == ERX_OK &&
	    record_wait(erx_fiasco_clock_ns() + WAIT_NS, &record, &label) && exit_record_is(&record, QUEUE_LABEL + 1, label, 6) &&
	    record_wait(erx_fiasco_clock_ns() + WAIT_NS, &record, &label) && exit_record_is(&record, QUEUE_LABEL, label, 5) &&
	    erx_fiasco_task_join(first, &status) == ERX_OK && status == 5 &&
	    erx_fiasco_task_join(second, &status) == ERX_OK && status == 6;
	/* Destroyed with a record queued: the record goes, and so does the next of a space that named it. */
	passed = passed && erx_gate_create(ERX_CAP_SELF, &other) == ERX_OK && task_make_gated(&first, other, QUEUE_LABEL) &&
	    task_make_gated(&third, other, QUEUE_LABEL + 2) && erx_gate_bind(other, ERX_CAP_SELF_THREAD, 0) == ERX_OK &&
	    erx_space_stop(first, 7) == ERX_OK && erx_object_destroy(other) == ERX_OK &&
	    erx_space_stop(third, 8) == ERX_OK &&
	    erx_ipc_wait(erx_fiasco_clock_ns() + SHORT_NS, &tag, &label) == ERX_ETIMEDOUT &&
	    erx_fiasco_task_join(first, &status) == ERX_OK && status == 7 &&
	    erx_fiasco_task_join(third, &status) == ERX_OK && status == 8 &&
	    erx_gate_bind(other, ERX_CAP_SELF_THREAD, 0) == ERX_ESTALE;
	passed = passed && handle_close(other) == ERX_ESTALE && handle_close(gate) == ERX_OK &&
	    erx_fiasco_vm_free_pages() == before;
	say_case("gate_queue", passed);
}

/*
 * The root's windows, the ones every task's stubs start with until its start widens them
 * (root_layout.h), so they are what a task whose start was missed has: the IRQ window's
 * last entry reaches its slot and the next none, and there is no gate window. Neither
 * reaches the root's own slots past its IRQ window, its pool's among them.
 */
static void
case_windows_root(void)
{
	const uint64_t last = ERX_FIASCO_ROOT_HANDLES;

	say_case("windows_root",
	    erx_fiasco_window_slot(ERX_FIASCO_WINDOW_IRQ, last) == (ERX_FIASCO_IRQ_SLOT_BASE + last - 1) << L4_CAP_SHIFT &&
	    erx_fiasco_window_slot(ERX_FIASCO_WINDOW_IRQ, last + 1) == L4_INVALID_CAP &&
	    erx_fiasco_window_slot(ERX_FIASCO_WINDOW_IRQ, 0) == L4_INVALID_CAP &&
	    erx_fiasco_window_slot(ERX_FIASCO_WINDOW_GATE, 1) == L4_INVALID_CAP);
}

/*
 * The gates case_gate_root_close makes: past the pool's task pairs, a pair for each two
 * slots up to the gate slot of the root's entry 2,048.
 */
#define FILL_GATES_MAX	((ERX_FIASCO_GATE_SLOT_BASE + 2048u - ERX_FIASCO_POOL_SLOT) / 2u - ERX_FIASCO_POOL_TASK_PAIRS)

static uint64_t fill_gates[FILL_GATES_MAX];

/* The root's slot at a started task's gate slot of gate's entry, where the root's pool lies. */
static uint64_t
gate_slot_of(uint64_t gate)
{
	return (erx_fiasco_window_slot_cap(ERX_FIASCO_TASK_KIND_TASK, ERX_FIASCO_WINDOW_GATE,
	    ERX_BACKEND_HANDLE_NUMBER(gate) - 1));
}

/*
 * A gate's close in the root unmaps nothing, since the root's slot at a gate slot's index
 * is its pool's (root_layout.h). The root makes gates, each with its notice in the first
 * slot of a pool pair, so the victim is the first gate whose gate slot is a pair's first
 * slot; then gates until a notice fills that slot. A call through the victim is
 * ERX_ENOTSUP, as the root has no gate window, and its close leaves the notice in the
 * slot. The transcript shows the victim's entry and the gates made.
 */
static void
case_gate_root_close(void)
{
	uint32_t made = 0, victim = FILL_GATES_MAX;
	uint64_t slot = 0;
	erx_msgtag_t reply;
	bool passed = true, closed = false;

	while (passed && made < FILL_GATES_MAX && (victim == FILL_GATES_MAX || !raw_root_slot_full(slot))) {
		passed = erx_gate_create(ERX_CAP_SELF, &fill_gates[made]) == ERX_OK;
		if (passed && victim == FILL_GATES_MAX && ((gate_slot_of(fill_gates[made]) >> L4_CAP_SHIFT) - ERX_FIASCO_POOL_SLOT) % 2u == 0) {
			victim = made;
			slot = gate_slot_of(fill_gates[made]);
		}
		made += passed ? 1u : 0u;
	}
	say_count("gate_root_close_entry", victim < made ? ERX_BACKEND_HANDLE_NUMBER(fill_gates[victim]) : 0);
	say_count("gate_root_close_fill", made);
	passed = passed && victim < made && raw_root_slot_full(slot) && erx_ipc_call(fill_gates[victim], 0, 0, 0, &reply) == ERX_ENOTSUP;
	closed = victim < made && handle_close(fill_gates[victim]) == ERX_OK;
	passed = passed && closed && raw_root_slot_full(slot);
	while (made > 0)
		if (--made != victim || !closed)
			passed = handle_close(fill_gates[made]) == ERX_OK && passed;
	say_case("gate_root_close", passed);
}

/*
 * True, once a stop's later steps have had SETTLE_NS to run: a stop's exit record is
 * posted when the task's memory is back, after the stop call returns.
 */
static bool
settled(void)
{
	root_sleep(SETTLE_NS);
	return (true);
}

/* A delivery of no words, a doorbell's, under want before the deadline. */
static bool
bell_wait(uint64_t deadline, uint64_t want)
{
	uint64_t label;

	return (erx_ipc_wait(deadline, &tag, &label) == ERX_OK && erx_msgtag_raw_words_get(tag.raw) == 0 && label == want);
}

/* A umtx wait on a word no one wakes ends ns from now, not before. */
static bool
umtx_quiet(uint64_t ns)
{
	const uint64_t deadline = erx_fiasco_clock_ns() + ns;

	return (erx_umtx_wait((uint64_t)(uintptr_t)&notice_never_woken, 0, deadline) == ERX_ETIMEDOUT &&
	    erx_fiasco_clock_ns() >= deadline);
}

/* A wait that ends at its deadline, not before, with nothing delivered. */
static bool
nothing_until(uint64_t deadline)
{
	uint64_t label;

	return (erx_ipc_wait(deadline, &tag, &label) == ERX_ETIMEDOUT && erx_fiasco_clock_ns() >= deadline);
}

/* Closes every handle made, each on its own so one refusal leaves the others' closes, naming each refused. */
static bool
closed_all(const char *name, const uint64_t *handles, size_t count)
{
	bool ok = true;

	for (size_t at = 0; at < count; at++)
		if (handles[at] != ERX_CAP_NULL)
			ok = say_step(name, "close", handle_close(handles[at]) == ERX_OK) && ok;
	return (ok);
}

/*
 * A thread an IRQ object is bound to is no dispatcher (docs/design-fiasco.md, "Urgency",
 * "A bind to a thread"), whose deliveries are its group's readiness alone: the root, which
 * names no dispatcher before its first group, binds an object to its own thread, and naming
 * that thread its dispatcher is ERX_ETYPE; the object's fire still ends the thread's own
 * wait. It runs before groups.
 */
static void
case_dispatcher_bound(void)
{
	const erx_fiasco_dispatcher_request_t request = { .caller = erx_fiasco_thread_self()->index,
	    .thread.raw = erx_fiasco_thread_handle(erx_fiasco_thread_self()->index) };
	erx_fiasco_reply_t reply;
	uint64_t irq = ERX_CAP_NULL;
	bool passed = say_step("dispatcher_bound", "bind", erx_irq_create(ERX_CAP_SELF, 0, ERX_IRQ_SOFT, 0, &irq, NULL) == ERX_OK &&
	    erx_irq_bind(irq, ERX_CAP_SELF_THREAD, BIND_LABEL) == ERX_OK);

	passed = say_step("dispatcher_bound", "refused", passed &&
	    erx_fiasco_service_call(ERX_FIASCO_CALL_DISPATCHER_SET, &request, sizeof(request), &reply) == ERX_ETYPE);
	passed = say_step("dispatcher_bound", "delivered", passed && erx_irq_trigger(irq) == ERX_OK &&
	    bell_wait(erx_fiasco_clock_ns() + WAIT_NS, BIND_LABEL));
	passed = closed_all("dispatcher_bound", &irq, 1) && passed;
	say_case("dispatcher_bound", passed);
}

/*
 * IRQ objects bound to the calling thread, beside a fault gate bound to it and an object bound
 * into the root's home group, whose entry of the label page they share (docs/design-fiasco.md,
 * "Urgency", "A bind to a thread"): each fire ends the thread's one wait with its own label and
 * no words, an empty gate adding nothing; a bind to the thread again changes the label, one to
 * the root's home group is refused while the object is bound, and the unbind ends its
 * deliveries. Each delivery holds the object until its holder acks it, as for a group. It
 * runs after groups, whose first create gave the root the home group ERX_CAP_SELF names.
 */
static void
case_thread_binds(void)
{
	uint64_t irq = ERX_CAP_NULL, other = ERX_CAP_NULL, homed = ERX_CAP_NULL, gate = ERX_CAP_NULL;
	bool passed = erx_irq_create(ERX_CAP_SELF, 0, ERX_IRQ_SOFT, 0, &homed, NULL) == ERX_OK &&
	    erx_irq_bind(homed, ERX_CAP_SELF, BIND_LABEL + 3) == ERX_OK &&
	    erx_irq_create(ERX_CAP_SELF, 0, ERX_IRQ_SOFT, 0, &irq, NULL) == ERX_OK &&
	    erx_irq_create(ERX_CAP_SELF, 0, ERX_IRQ_SOFT, 0, &other, NULL) == ERX_OK &&
	    erx_gate_create(ERX_CAP_SELF, &gate) == ERX_OK && erx_gate_bind(gate, ERX_CAP_SELF_THREAD, 0) == ERX_OK;

	passed = say_step("thread_binds", "bind", passed && erx_irq_bind(irq, ERX_CAP_SELF_THREAD, BIND_LABEL) == ERX_OK &&
	    erx_irq_bind(other, ERX_CAP_SELF_THREAD, BIND_LABEL + 1) == ERX_OK);
	passed = say_step("thread_binds", "fires", passed && erx_irq_trigger(other) == ERX_OK &&
	    bell_wait(erx_fiasco_clock_ns() + WAIT_NS, BIND_LABEL + 1) && erx_irq_trigger(irq) == ERX_OK &&
	    bell_wait(erx_fiasco_clock_ns() + WAIT_NS, BIND_LABEL));
	passed = say_step("thread_binds", "move", passed && erx_irq_bind(irq, ERX_CAP_SELF_THREAD, BIND_LABEL + 2) == ERX_OK &&
	    erx_irq_bind(irq, ERX_CAP_SELF, BIND_LABEL) == ERX_ENOTSUP && erx_irq_ack(irq) == ERX_OK && erx_irq_trigger(irq) == ERX_OK &&
	    bell_wait(erx_fiasco_clock_ns() + WAIT_NS, BIND_LABEL + 2));
	passed = say_step("thread_binds", "unbind", passed && erx_irq_bind(irq, ERX_CAP_NULL, 0) == ERX_OK &&
	    erx_irq_ack(irq) == ERX_OK && erx_irq_trigger(irq) == ERX_OK && nothing_until(erx_fiasco_clock_ns() + SHORT_NS));
	passed = closed_all("thread_binds", (const uint64_t[]){ irq, other, homed, gate }, 4) && passed;
	say_case("thread_binds", passed);
}

/*
 * One gate's create, destroy and close, each named where it fails. The close runs
 * whatever the destroy answered: a destroyed gate's handle is stale, and one whose
 * destroy was refused still closes, so no round leaves a handle behind.
 */
static bool
gate_churn(void)
{
	uint64_t gate;
	bool destroyed;

	if (!say_step("gate_notice", "create", erx_gate_create(ERX_CAP_SELF, &gate) == ERX_OK))
		return (false);
	destroyed = say_step("gate_notice", "destroy", erx_object_destroy(gate) == ERX_OK);
	return (say_step("gate_notice", "close", handle_close(gate) == (destroyed ? ERX_ESTALE : ERX_OK)) && destroyed);
}

/*
 * A fault gate's notice (docs/design-fiasco.md, "Fault gates"; the backend's table, "Coalesced
 * posts", "Withdrawal and ends", "The semaphore untouched"). Two exits posted while the gate's
 * thread is outside its wait leave one notice, and two waits return both records, the second
 * on the notice the first's take triggers, which a short deadline gives the time to arrive
 * from the service's CPU. A record withdrawn before the wait, by its space's join,
 * and a gate destroyed with its notice queued, leave waits that time out at their deadlines. A
 * umtx wait ends at its deadline and not before though a task faults during it, its record
 * posted and its notice queued at the waiting thread (the task runs only while the root
 * blocks, on one CPU), and the next wait returns the record. Creates and destroys of a gate
 * give back every pair of the slot pool its notice took.
 */
static void
case_gate_notice(void)
{
	uint32_t pairs;
	bool churned = true;
	uint64_t gate = ERX_CAP_NULL, first, second, label;
	erx_fault_t record;
	int64_t status;
	bool passed = erx_gate_create(ERX_CAP_SELF, &gate) == ERX_OK && erx_gate_bind(gate, ERX_CAP_SELF_THREAD, 0) == ERX_OK &&
	    task_make_gated(&first, gate, NOTICE_LABEL) && task_make_gated(&second, gate, NOTICE_LABEL + 1);

	passed = say_step("gate_notice", "coalesced", passed && erx_space_stop(first, 1) == ERX_OK &&
	    erx_space_stop(second, 2) == ERX_OK && settled() && record_wait(erx_fiasco_clock_ns() + WAIT_NS, &record, &label) &&
	    exit_record_is(&record, NOTICE_LABEL, label, 1) && record_wait(erx_fiasco_clock_ns() + SHORT_NS, &record, &label) &&
	    exit_record_is(&record, NOTICE_LABEL + 1, label, 2) && erx_fiasco_task_join(first, &status) == ERX_OK &&
	    erx_fiasco_task_join(second, &status) == ERX_OK);
	passed = say_step("gate_notice", "withdrawn", passed && task_make_gated(&first, gate, NOTICE_LABEL) &&
	    erx_space_stop(first, 3) == ERX_OK && erx_fiasco_task_join(first, &status) == ERX_OK &&
	    nothing_until(erx_fiasco_clock_ns() + SHORT_NS));
	passed = say_step("gate_notice", "semaphore", passed && task_make_gated(&first, gate, NOTICE_LABEL) &&
	    erx_fiasco_launch_start(first, program_pc, MODE_CODE_WRITE) == ERX_OK && umtx_quiet(SETTLE_NS) &&
	    record_wait(erx_fiasco_clock_ns() + SHORT_NS, &record, &label) && label == NOTICE_LABEL &&
	    record.kind == ERX_FAULT_MEMORY && erx_space_stop(first, 4) == ERX_OK &&
	    record_wait(erx_fiasco_clock_ns() + WAIT_NS, &record, &label) &&
	    exit_record_is(&record, NOTICE_LABEL, label, 4) && erx_fiasco_task_join(first, &status) == ERX_OK);
	passed = say_step("gate_notice", "destroyed", passed && task_make_gated(&first, gate, NOTICE_LABEL) &&
	    erx_space_stop(first, 5) == ERX_OK && settled() && erx_object_destroy(gate) == ERX_OK &&
	    nothing_until(erx_fiasco_clock_ns() + SHORT_NS) && erx_fiasco_task_join(first, &status) == ERX_OK);
	passed = handle_close(gate) == ERX_ESTALE && passed;
	/* Apart from the steps above, so a failure there leaves this count its own. */
	pairs = erx_fiasco_test_pool_free();
	for (uint32_t round = 0; round < NOTICE_ROUNDS && churned; round++)
		churned = gate_churn();
	passed = say_step("gate_notice", "pairs", churned && erx_fiasco_test_pool_free() == pairs) && passed;
	say_case("gate_notice", passed);
}

/*
 * Empty notices (docs/design-fiasco.md, "Verification"): with the service's hook triggering a
 * gate's notice again at every take that finds nothing, a notice is always queued at the
 * gate's thread and no record ever is. The root's own empty take queues the first; a wait
 * then ends with ERX_ETIMEDOUT at its deadline, not before and no later than EMPTY_LATE_NS
 * after, since each empty take reads the clock. Then a doorbell bound to the same thread and
 * fired from another thread of the task during such a wait is returned by that wait or by
 * the thread's next one (gate_empty_bell). A notice is left queued at the destroy, whose
 * withdrawal gate_notice's destroyed step checks.
 */
#define EMPTY_BELL_LABEL	(BIND_LABEL + 5)

static bool	gate_empty_bell(void);

static void
case_gate_empty(void)
{
	const erx_fiasco_gate_take_request_t request = { .caller = erx_fiasco_thread_self()->index };
	erx_fiasco_reply_t reply;
	uint64_t gate = ERX_CAP_NULL, deadline = 0, ended = 0, label;
	bool passed = erx_gate_create(ERX_CAP_SELF, &gate) == ERX_OK && erx_gate_bind(gate, ERX_CAP_SELF_THREAD, 0) == ERX_OK;

	atomic_store(&erx_fiasco_test_notice_on_empty, true);
	passed = passed && erx_fiasco_service_call(ERX_FIASCO_CALL_GATE_TAKE, &request, sizeof(request), &reply) == ERX_OK &&
	    reply.first == 0;
	if (passed) {
		deadline = erx_fiasco_clock_ns() + EMPTY_WAIT_NS;
		passed = erx_ipc_wait(deadline, &tag, &label) == ERX_ETIMEDOUT;
		ended = erx_fiasco_clock_ns();
	}
	atomic_store(&erx_fiasco_test_notice_on_empty, false);
	passed = say_step("gate_empty", "deadline", passed && ended >= deadline && ended - deadline <= EMPTY_LATE_NS);
	passed = say_step("gate_empty", "doorbell", passed && gate_empty_bell());
	if (gate != ERX_CAP_NULL)
		passed = erx_object_destroy(gate) == ERX_OK && handle_close(gate) == ERX_ESTALE && passed;
	say_case("gate_empty", passed);
}

/*
 * The hold's cases (docs/design-fiasco.md, "Verification", "A trigger before the receive" and
 * "A shortened deadline"). Each wait is the root's first thread's, bound to a fault gate and,
 * for the deadline case, to a doorbell; the service hook erx_fiasco_test_notice_on_empty,
 * through one empty take of the root's own, queues the notice whose empty take the stub's
 * hold (erx_fiasco_test_hold) follows. Each hold runs on the waiting thread, after an empty
 * take and before the next receive, and the stub clears nothing: each hold clears the hook
 * when it is done, and stamps hold_released as it returns.
 */
#define HOLD_LABEL	(NOTICE_LABEL + 2)
#define DEADLINE_BELL_LABEL	(BIND_LABEL + 4)
/* The deadline case's long wait, which a fire that did not end it would sleep out. */
#define DEADLINE_WAIT_NS	UINT64_C(13000000000)
/* The paced notices: one at every empty take for PACE_ROUNDS rounds of PACE_NS. */
#define PACE_NS		UINT64_C(10000000)
#define PACE_ROUNDS	3u
/*
 * How late the paced wait may end. Its last receive blocks, unlike gate_empty's, so the
 * idle CPU's wake-up by the host adds to Fiasco's 200 us floor: 3.6 ms was seen under HVF.
 * The seed it guards against ends the wait PACE_ROUNDS * PACE_NS late.
 */
#define PACED_LATE_NS	UINT64_C(10000000)
/*
 * The most of one receive and one take that gate_held's bound counts, and of one receive that
 * gate_deadline's held step counts: 1.8 ms was seen under TCG slowed by background scheduling,
 * and a wait that found its record by polling the take every 10 ms or more fails.
 */
#define RECEIVE_TAKE_MAX_NS	UINT64_C(10000000)
/* How long the firing thread sleeps before it fires, so the wait is in its receive by then. */
#define FIRE_AFTER_NS	UINT64_C(20000000)
#define HELPER_STACK_BYTES	16384u

static _Alignas(16) uint8_t helper_stack[HELPER_STACK_BYTES];
static uint64_t hold_space, hold_bell;
static bool hold_launched;
static _Atomic uint64_t hold_released, bell_fired;
static unsigned hold_paces;

/* One notice queued at the calling thread, with no record: one empty take under the service's hook. */
static bool
notice_queued(void)
{
	const erx_fiasco_gate_take_request_t request = { .caller = erx_fiasco_thread_self()->index };
	erx_fiasco_reply_t reply;
	bool queued;

	atomic_store(&erx_fiasco_test_notice_on_empty, true);
	queued = erx_fiasco_service_call(ERX_FIASCO_CALL_GATE_TAKE, &request, sizeof(request), &reply) == ERX_OK &&
	    reply.first == 0;
	atomic_store(&erx_fiasco_test_notice_on_empty, false);
	return (queued);
}

/* Ends a hold: the hook cleared, and the moment the waiting thread goes back to its wait. */
static void
hold_end(void)
{
	atomic_store(&erx_fiasco_test_hold, NULL);
	atomic_store(&hold_released, erx_fiasco_clock_ns());
}

/* Starts the held task, which faults writing its code, and lets its record's post complete. */
static void
hold_fault(void)
{
	hold_launched = erx_fiasco_launch_start(hold_space, program_pc, MODE_CODE_WRITE) == ERX_OK;
	if (hold_launched)
		(void)umtx_quiet(SETTLE_NS);
	hold_end();
}

/* Fires the doorbell bound to the held thread. */
static void
hold_fire(void)
{
	(void)erx_irq_trigger(hold_bell);
	hold_end();
}

/* Paces the notices the service queues at every empty take, PACE_NS apart, then stops them. */
static void
hold_pace(void)
{
	if (hold_paces++ < PACE_ROUNDS) {
		root_sleep(PACE_NS);
		return;
	}
	atomic_store(&erx_fiasco_test_notice_on_empty, false);
	hold_end();
}

/* A second thread of the root's task: fires the doorbell once the wait is in its receive. */
static void
bell_fire_thread(uint64_t bell)
{
	root_sleep(FIRE_AFTER_NS);
	atomic_store(&bell_fired, erx_fiasco_clock_ns());
	(void)erx_irq_trigger(bell);
	erx_thread_exit();
}

/*
 * Starts entry(argument) on a worker thread of the root's task, on helper_stack, which one
 * such thread uses at a time. Its handle goes to *thread, which the caller closes whether or
 * not the start succeeded.
 */
static bool
helper_start(void (*entry)(uint64_t), uint64_t argument, uint64_t *thread)
{
	erx_fiasco_start_t start = { 0 };
	const uint64_t *const words = (const uint64_t *)(const void *)&start;

	start.regs.gpr[0] = argument;
	start.regs.sp = (uint64_t)(uintptr_t)(helper_stack + sizeof(helper_stack));
	start.regs.pc = (uint64_t)(uintptr_t)entry;
	/* erx_thread_create takes the new thread's starting registers from the caller's UTCB. */
	for (size_t word = 0; word < sizeof(start) / sizeof(uint64_t); word++)
		(void)erx_utcb_mr_store(erx_utcb_self(), word, words[word]);
	return (erx_thread_create(ERX_CAP_SELF, ERX_CAP_SELF, 0, ERX_THREAD_CLASS_WORKER, thread) == ERX_OK &&
	    erx_thread_start(*thread) == ERX_OK);
}

/* Whether a wait that ended at ended ended within allowance of since, a moment stamped (not 0). */
static bool
prompt_within(uint64_t since, uint64_t ended, uint64_t allowance)
{
	return (since != 0 && ended >= since && ended - since <= allowance);
}

/*
 * How long after a hold's release its wait may end: SHORT_NS beyond the receive (and take)
 * measured_ns that the thread's own wait for a delivery already queued took on this machine,
 * counted up to RECEIVE_TAKE_MAX_NS.
 */
static uint64_t
released_allowance(uint64_t measured_ns)
{
	return (SHORT_NS + (measured_ns < RECEIVE_TAKE_MAX_NS ? measured_ns : RECEIVE_TAKE_MAX_NS));
}

/* Whether the last wait, which ended now, ended within SHORT_NS of since. */
static bool
prompt_since(uint64_t since)
{
	return (prompt_within(since, erx_fiasco_clock_ns(), SHORT_NS));
}

/*
 * The doorbell of "Empty notices": with the service queuing the gate's notice again at every
 * empty take, so the thread's receive always finds one, a doorbell bound to the same thread
 * and fired FIRE_AFTER_NS into a wait of EMPTY_WAIT_NS is returned by that wait or, if the
 * wait ended first, by the thread's next one, which the hook no longer feeds.
 */
static bool
gate_empty_bell(void)
{
	uint64_t bell = ERX_CAP_NULL, firer = ERX_CAP_NULL, label = 0;
	int first = ERX_EINVAL;
	bool rang = false;
	bool made = erx_irq_create(ERX_CAP_SELF, 0, ERX_IRQ_SOFT, 0, &bell, NULL) == ERX_OK &&
	    erx_irq_bind(bell, ERX_CAP_SELF_THREAD, EMPTY_BELL_LABEL) == ERX_OK && notice_queued();

	if (made) {
		atomic_store(&erx_fiasco_test_notice_on_empty, true);
		made = helper_start(bell_fire_thread, bell, &firer);
		if (made)
			first = erx_ipc_wait(erx_fiasco_clock_ns() + EMPTY_WAIT_NS, &tag, &label);
		atomic_store(&erx_fiasco_test_notice_on_empty, false);
	}
	if (first == ERX_OK)
		rang = erx_msgtag_raw_words_get(tag.raw) == 0 && label == EMPTY_BELL_LABEL;
	else if (first == ERX_ETIMEDOUT)
		rang = bell_wait(erx_fiasco_clock_ns() + WAIT_NS, EMPTY_BELL_LABEL);
	rang = rang && erx_irq_ack(bell) == ERX_OK;
	/*
	 * The firing thread ends after its fire; the settle lets its end run, so the next helper may
	 * take the stack, and its reap may have made the handle stale.
	 */
	if (firer != ERX_CAP_NULL) {
		int closed;

		(void)settled();
		closed = handle_close(firer);

		rang = (closed == ERX_OK || closed == ERX_ESTALE) && rang;
	}
	if (bell != ERX_CAP_NULL)
		rang = handle_close(bell) == ERX_OK && rang;
	return (made && rang);
}

/*
 * A trigger before the receive: the gate's thread is held after an empty take while a task
 * faults and its record's post triggers the notice, which Fiasco keeps pending at the thread
 * outside its receive; released, the wait returns the record within SHORT_NS beyond one
 * receive and one take. The task's exit record follows its stop, and the thread's
 * wait for it measures that receive and take on this machine, up to RECEIVE_TAKE_MAX_NS: on a
 * slow TCG host one take alone is most of SHORT_NS. The seed's released wait sleeps to its
 * deadline and gets nothing.
 */
static void
case_gate_held(void)
{
	uint64_t gate = ERX_CAP_NULL, label;
	erx_fault_t record;
	int64_t status;
	uint64_t released = 0, ended = 0, queued_ns = 0;
	bool got = false, stopped = false, joined = false;
	bool passed = erx_gate_create(ERX_CAP_SELF, &gate) == ERX_OK && erx_gate_bind(gate, ERX_CAP_SELF_THREAD, 0) == ERX_OK;
	const bool made = passed && task_make_gated(&hold_space, gate, HOLD_LABEL);

	passed = passed && made;

	atomic_store(&hold_released, 0);
	hold_launched = false;
	passed = passed && notice_queued();
	if (passed) {
		atomic_store(&erx_fiasco_test_hold, hold_fault);
		got = record_wait(erx_fiasco_clock_ns() + WAIT_NS, &record, &label) && label == HOLD_LABEL &&
		    record.kind == ERX_FAULT_MEMORY;
		ended = erx_fiasco_clock_ns();
		released = atomic_load(&hold_released);
	}
	/* A launch the hold could not make shows as its own step, not only as the record's. */
	if (passed && !hold_launched)
		passed = say_step("gate_held", "launch", false);
	atomic_store(&erx_fiasco_test_hold, NULL);
	/* Stopped and joined whatever the record step found, so no task outlives the case. */
	if (made) {
		/*
		 * The stop's later steps post the exit record within SETTLE_NS, so its wait is one
		 * receive and one take; were it not queued yet, RECEIVE_TAKE_MAX_NS bounds what that
		 * adds to the record step's bound. The join comes after: it withdraws the task's records.
		 */
		stopped = erx_space_stop(hold_space, 6) == ERX_OK && settled();
		if (stopped) {
			const uint64_t asked = erx_fiasco_clock_ns();

			stopped = record_wait(asked + WAIT_NS, &record, &label) && exit_record_is(&record, HOLD_LABEL, label, 6);
			if (stopped)
				queued_ns = erx_fiasco_clock_ns() - asked;
		}
		joined = erx_fiasco_task_join(hold_space, &status) == ERX_OK;
	}
	if (passed && !(got && prompt_within(released, ended, released_allowance(queued_ns)))) {
		/* Which failed: the record, the release's stamp or its promptness, on one line. */
		say("erx: space: gate_held: record");
		say_field("got", got);
		say_field("released_ns", released);
		say_field("ended_ns", ended);
		say_field("queued_ns", queued_ns);
		say("\n");
		passed = false;
	}
	passed = say_step("gate_held", "record", passed);
	passed = say_step("gate_held", "exit", passed && stopped && joined);
	if (gate != ERX_CAP_NULL)
		passed = erx_object_destroy(gate) == ERX_OK && handle_close(gate) == ERX_ESTALE && passed;
	say_case("gate_held", passed);
}

/*
 * A shortened deadline: a thread bound to a fault gate and to a doorbell waits against a
 * deadline DEADLINE_WAIT_NS away, and the doorbell fired from another thread of the task ends
 * the wait within SHORT_NS. One fired while the hold keeps the thread before its receive
 * ends the wait within SHORT_NS of the release beyond one receive of a doorbell already
 * pending, which a wait for the doorbell fired just before it measures on this machine, up
 * to RECEIVE_TAKE_MAX_NS. Then the service queues a notice at every empty take for the first
 * PACE_ROUNDS * PACE_NS of a wait EMPTY_WAIT_NS long, with no record posted: each receive
 * takes its timeout from the deadline afresh, so the wait ends at its deadline, not before and
 * no later than PACED_LATE_NS after.
 */
static void
case_gate_deadline(void)
{
	uint64_t gate = ERX_CAP_NULL, firer = ERX_CAP_NULL, label = 0;
	uint64_t released = 0, held_ended = 0, pending_ns = 0, deadline = 0, ended = 0;
	int held = ERX_EINVAL, paced = ERX_EINVAL;
	bool held_rang = false, measured = false;
	bool passed = erx_gate_create(ERX_CAP_SELF, &gate) == ERX_OK && erx_gate_bind(gate, ERX_CAP_SELF_THREAD, 0) == ERX_OK &&
	    erx_irq_create(ERX_CAP_SELF, 0, ERX_IRQ_SOFT, 0, &hold_bell, NULL) == ERX_OK &&
	    erx_irq_bind(hold_bell, ERX_CAP_SELF_THREAD, DEADLINE_BELL_LABEL) == ERX_OK;

	atomic_store(&bell_fired, 0);
	passed = say_step("gate_deadline", "fired", passed && helper_start(bell_fire_thread, hold_bell, &firer) &&
	    bell_wait(erx_fiasco_clock_ns() + DEADLINE_WAIT_NS, DEADLINE_BELL_LABEL) &&
	    prompt_since(atomic_load(&bell_fired)) && erx_irq_ack(hold_bell) == ERX_OK);
	atomic_store(&hold_released, 0);
	passed = passed && notice_queued();
	if (passed) {
		atomic_store(&erx_fiasco_test_hold, hold_fire);
		held = erx_ipc_wait(erx_fiasco_clock_ns() + DEADLINE_WAIT_NS, &tag, &label);
		held_ended = erx_fiasco_clock_ns();
		released = atomic_load(&hold_released);
	}
	atomic_store(&erx_fiasco_test_hold, NULL);
	held_rang = held == ERX_OK && erx_msgtag_raw_words_get(tag.raw) == 0 && label == DEADLINE_BELL_LABEL;
	/* The same receive with no hold: the doorbell fired and pending first, then the wait alone timed. */
	if (passed && erx_irq_ack(hold_bell) == ERX_OK && erx_irq_trigger(hold_bell) == ERX_OK) {
		const uint64_t asked = erx_fiasco_clock_ns();

		measured = bell_wait(asked + DEADLINE_WAIT_NS, DEADLINE_BELL_LABEL);
		pending_ns = erx_fiasco_clock_ns() - asked;
		measured = erx_irq_ack(hold_bell) == ERX_OK && measured;
	}
	if (passed && !(held_rang && measured && prompt_within(released, held_ended, released_allowance(pending_ns)))) {
		/* Which failed: the wait, its label, the measurement or the promptness, on one line; status negated. */
		say("erx: space: gate_deadline: held");
		say_field("status", (uint64_t)-(int64_t)held);
		say_field("label", label);
		say_field("released_ns", released);
		say_field("ended_ns", held_ended);
		say_field("measured", measured);
		say_field("pending_ns", pending_ns);
		say("\n");
		passed = false;
	}
	passed = say_step("gate_deadline", "held", passed);
	hold_paces = 0;
	passed = passed && notice_queued();
	if (passed) {
		atomic_store(&erx_fiasco_test_notice_on_empty, true);
		atomic_store(&erx_fiasco_test_hold, hold_pace);
		deadline = erx_fiasco_clock_ns() + EMPTY_WAIT_NS;
		paced = erx_ipc_wait(deadline, &tag, &label);
		ended = erx_fiasco_clock_ns();
	}
	atomic_store(&erx_fiasco_test_hold, NULL);
	atomic_store(&erx_fiasco_test_notice_on_empty, false);
	if (ended != 0)
		say_count("gate_deadline_late_ns", ended - deadline);
	if (passed && !(paced == ERX_ETIMEDOUT && hold_paces > PACE_ROUNDS && ended >= deadline &&
	    ended - deadline <= PACED_LATE_NS)) {
		/* Which failed: the wait's answer (negated), the paces or when it ended against its deadline. */
		say("erx: space: gate_deadline: paced");
		say_field("status", (uint64_t)-(int64_t)paced);
		say_field("paces", hold_paces);
		say_field("deadline_ns", deadline);
		say_field("ended_ns", ended);
		say("\n");
		passed = false;
	}
	passed = say_step("gate_deadline", "paced", passed);
	/* The thread has ended by now, and its reap may have made the handle stale. */
	if (firer != ERX_CAP_NULL) {
		const int closed = handle_close(firer);

		passed = say_step("gate_deadline", "firer", closed == ERX_OK || closed == ERX_ESTALE) && passed;
	}
	passed = closed_all("gate_deadline", (const uint64_t[]){ hold_bell }, 1) && passed;
	if (gate != ERX_CAP_NULL)
		passed = erx_object_destroy(gate) == ERX_OK && handle_close(gate) == ERX_ESTALE && passed;
	say_case("gate_deadline", passed);
}

/*
 * Withdrawal and ends, its rebind and its thread's exit (docs/design-fiasco.md,
 * "Verification"): the take hold (erx_fiasco_test_take_hold) keeps a gate's thread between
 * the notice it received and its take. Rebind: while the root's first thread is held there,
 * the hold binds the gate to a second thread of the root's task; the first thread's take is
 * empty, so its wait ends at its deadline with nothing, and the second thread's wait returns
 * the record. Exit: a second thread bound to the gate ends in the hold, with two records
 * queued; the gate bound to the first thread then gives it both, in order.
 */
#define ENDS_LABEL	(NOTICE_LABEL + 3)

/* The case's gate, its second thread, what that thread's wait got, and what the hold did. */
static uint64_t ends_gate, ends_thread, ends_label;
static erx_fault_t ends_record;
static int ends_rebound;
static _Atomic bool ends_got, ends_done, ends_held;

/* Binds the gate to the second thread, on the first thread held before its take. */
static void
hold_rebind(void)
{
	ends_rebound = erx_gate_bind(ends_gate, ends_thread, 0);
	atomic_store(&ends_held, true);
}

/* Ends the held thread before its take. */
static void
hold_exit(void)
{
	atomic_store(&ends_held, true);
	atomic_store(&ends_done, true);
	erx_thread_exit();
}

/* The second thread: waits for a record until deadline, says whether it got one, and ends. */
static void
ends_waiter(uint64_t deadline)
{
	atomic_store(&ends_got, record_wait(deadline, &ends_record, &ends_label));
	atomic_store(&ends_done, true);
	erx_thread_exit();
}

/* Starts the second thread, waiting until WAIT_NS from now; ends_ended follows whatever this answers. */
static bool
ends_start(void)
{
	atomic_store(&ends_got, false);
	atomic_store(&ends_done, false);
	atomic_store(&ends_held, false);
	ends_thread = ERX_CAP_NULL;
	return (helper_start(ends_waiter, erx_fiasco_clock_ns() + WAIT_NS, &ends_thread));
}

/*
 * Waits, blocking between looks, until the second thread has ended its wait, then gives its
 * end the settle to run, so the next helper may take the stack; closes its handle, which its
 * reap may have made stale. Whether it ended.
 */
static bool
ends_ended(void)
{
	const uint64_t deadline = erx_fiasco_clock_ns() + WAIT_NS + SETTLE_NS;
	int closed;

	while (!atomic_load(&ends_done) && erx_fiasco_clock_ns() < deadline)
		root_sleep(SHORT_NS);
	(void)settled();
	closed = ends_thread == ERX_CAP_NULL ? ERX_OK : handle_close(ends_thread);
	atomic_store(&erx_fiasco_test_take_hold, NULL);
	return (atomic_load(&ends_done) && (closed == ERX_OK || closed == ERX_ESTALE));
}

/*
 * The rebind: the root's first thread, bound to the gate, is held after its notice while the
 * hold binds the gate to the second thread; the first thread's wait ends at its deadline with
 * nothing, and the second thread's returns space's exit record.
 */
static bool
ends_rebind(uint64_t space)
{
	bool passed = erx_gate_bind(ends_gate, ERX_CAP_SELF_THREAD, 0) == ERX_OK && ends_start();

	ends_rebound = ERX_EINVAL;
	if (passed)
		atomic_store(&erx_fiasco_test_take_hold, hold_rebind);
	passed = passed && erx_space_stop(space, 7) == ERX_OK && settled() && nothing_until(erx_fiasco_clock_ns() + SHORT_NS) &&
	    atomic_load(&ends_held) && ends_rebound == ERX_OK;
	passed = ends_ended() && passed;
	return (passed && atomic_load(&ends_got) && exit_record_is(&ends_record, ENDS_LABEL, ends_label, 7));
}

/*
 * The exit: the second thread, bound to the gate, ends in the hold with the exit records of
 * first and second queued; the gate bound to the root's first thread then gives it both, in order.
 */
static bool
ends_exit(uint64_t first, uint64_t second)
{
	erx_fault_t record;
	uint64_t label;
	bool passed = ends_start() && erx_gate_bind(ends_gate, ends_thread, 0) == ERX_OK;

	if (passed)
		atomic_store(&erx_fiasco_test_take_hold, hold_exit);
	passed = passed && erx_space_stop(first, 8) == ERX_OK && erx_space_stop(second, 9) == ERX_OK;
	passed = ends_ended() && passed;
	return (passed && atomic_load(&ends_held) && !atomic_load(&ends_got) &&
	    erx_gate_bind(ends_gate, ERX_CAP_SELF_THREAD, 0) == ERX_OK &&
	    record_wait(erx_fiasco_clock_ns() + WAIT_NS, &record, &label) && exit_record_is(&record, ENDS_LABEL + 1, label, 8) &&
	    record_wait(erx_fiasco_clock_ns() + WAIT_NS, &record, &label) && exit_record_is(&record, ENDS_LABEL + 2, label, 9));
}

static void
case_gate_ends(void)
{
	uint64_t space[3] = { 0 };
	int64_t status;
	const bool made = erx_gate_create(ERX_CAP_SELF, &ends_gate) == ERX_OK && task_make_gated(&space[0], ends_gate, ENDS_LABEL) &&
	    task_make_gated(&space[1], ends_gate, ENDS_LABEL + 1) && task_make_gated(&space[2], ends_gate, ENDS_LABEL + 2);
	/* Each step its own verdict, so a fault that breaks both shows in both. */
	const bool rebound = say_step("gate_ends", "rebind", made && ends_rebind(space[0]));
	const bool exited = say_step("gate_ends", "exit", made && ends_exit(space[1], space[2]));
	bool passed = made && rebound && exited;

	/* Each task stopped, again if a step did, and joined whatever the steps found, so none outlives the case. */
	for (size_t at = 0; at < sizeof(space) / sizeof(space[0]); at++) {
		if (space[at] == 0)
			continue;
		(void)erx_space_stop(space[at], 0);
		passed = say_step("gate_ends", "join", erx_fiasco_task_join(space[at], &status) == ERX_OK) && passed;
	}
	if (ends_gate != ERX_CAP_NULL)
		passed = erx_object_destroy(ends_gate) == ERX_OK && handle_close(ends_gate) == ERX_ESTALE && passed;
	say_case("gate_ends", passed);
}

/*
 * A task creates spaces below its own and one with a bad parent, and runs the program in
 * its child from a slice of the program's entry that the root passed it (MODE_CREATOR in
 * program.c). The root also makes another task's first thread and passes the value
 * of its handle, which names nothing in the creator's table: the root's own start of
 * it then succeeds. Each
 * task's end stops and frees what it made, so the pool's pages come back.
 */
static void
case_created(void)
{
	const uint64_t before = erx_fiasco_vm_free_pages();
	uint64_t space = 0, other = 0, slice = 0, thread = 0, budget = ERX_CAP_NULL, held = ERX_CAP_NULL;
	int64_t status = INT64_MIN, other_status = INT64_MIN;
	bool passed = erx_image_slice(ERX_CAP_SELF, 0, program_entry, 1, &slice) == ERX_OK &&
	    erx_fiasco_launch_make(program_entry, 0, &other, &program_pc) == ERX_OK;

	if (passed) {
		erx_fiasco_launch_set_registers(program_pc, (const uint64_t[ERX_FIASCO_START_ARGS]){ FIRST_TAG << SLOT_SHIFT | MODE_FIRST });
		passed = erx_thread_create(ERX_CAP_SELF, other, 0, ERX_THREAD_CLASS_WORKER, &thread) == ERX_OK &&
		    erx_fiasco_launch_make(program_entry, 0, &space, &program_pc) == ERX_OK && task_budget(space, ERX_HR_SPACES, &budget, &held);
	}
	if (passed) {
		item_put(0, slice, ERX_HR_READ | ERX_HR_MAP, false);
		passed = erx_cap_pass(ERX_CAP_SELF, space, 1) == ERX_OK && item_word(0, 1) <= CREATOR_SLICE_MASK &&
		    program_entry <= CREATOR_ENTRY_MASK && thread <= UINT32_MAX;
	}
	if (passed)
		status = task_finish(space, MODE_CREATOR | item_word(0, 1) << CREATOR_SLICE_SHIFT |
		    (uint64_t)program_entry << CREATOR_ENTRY_SHIFT | thread << CREATOR_THREAD_SHIFT, held);
	else if (space != 0)
		task_drop(space);
	if (thread != 0 && erx_thread_start(thread) == ERX_OK)
		(void)erx_fiasco_task_join_until(other, erx_fiasco_clock_ns() + WAIT_NS, &other_status);
	else if (other != 0)
		task_drop(other);
	say_count("created_status", (uint64_t)status);
	say_count("created_other_status", (uint64_t)other_status);
	passed = (slice == 0 || handle_close(slice) == ERX_OK) && (budget == ERX_CAP_NULL || handle_close(budget) == ERX_OK) &&
	    passed;
	say_case("created", passed && status == 0 && other_status == FIRST_STATUS &&
	    erx_fiasco_vm_free_pages() == before);
}

/*
 * What the root's create refuses: a parent or a fault gate that names no space or gate it holds,
 * ERX_CAP_NULL among them, which only the launcher's test create takes as no gate.
 */
static void
case_space_refusals(void)
{
	uint64_t mem, refused;
	bool passed = erx_mem_create(ERX_CAP_SELF, PAGE, 0, &mem) == ERX_OK;

	passed = passed && erx_space_create(ERX_CAP_SELF, mem, ERX_CAP_NULL, 0, 0, TASK_CAP_LIMIT, &refused) == ERX_ETYPE &&
	    erx_space_create(ERX_CAP_SELF, ERX_CAP_SELF, mem, 0, 0, TASK_CAP_LIMIT, &refused) == ERX_ETYPE &&
	    erx_space_create(ERX_CAP_SELF, ERX_CAP_SELF, ERX_CAP_NULL, 0, 0, TASK_CAP_LIMIT, &refused) == ERX_ESTALE;
	passed = handle_close(mem) == ERX_OK && passed;
	say_case("space_refusals", passed);
}

/*
 * The last handle's close releases a space: it stops and is deleted in that call, so
 * its exit record is withdrawn before the bound thread can take it, and its pages
 * come back.
 */
static void
case_released(void)
{
	const uint64_t before = erx_fiasco_vm_free_pages();
	uint64_t gate, space, label;
	bool passed = erx_gate_create(ERX_CAP_SELF, &gate) == ERX_OK && erx_gate_bind(gate, ERX_CAP_SELF_THREAD, 0) == ERX_OK &&
	    task_make_gated(&space, gate, RELEASE_LABEL) && handle_close(space) == ERX_OK &&
	    erx_ipc_wait(erx_fiasco_clock_ns() + SHORT_NS, &tag, &label) == ERX_ETIMEDOUT;

	passed = passed && handle_close(gate) == ERX_OK && erx_fiasco_vm_free_pages() == before;
	say_case("released", passed);
}

/*
 * Where case_stop_steps reserves its task's addresses, 256 MiB of them, 128 of the
 * service's teardown pieces, and the pages it commits at their start, which the last
 * pieces give back.
 */
#define STEPS_ADDR	UINT64_C(0x4100000000)
#define STEPS_RESERVED	UINT64_C(65536)
#define STEPS_PAGES	UINT64_C(4096)
#define STEPS_STATUS	23

/*
 * A stop answers before its space's memory is back, and the service answers other calls
 * while it gives the pages back a piece at a time: the free count the root reads between
 * its joins rises while the space is still stopping. Another space's release right after
 * the stop finishes only that space's teardown, so the first is still stopping after it.
 * The join that takes the status finds every page back.
 */
static void
case_stop_steps(void)
{
	const uint64_t before = erx_fiasco_vm_free_pages();
	uint64_t space, released, seen, last = 0, rises = 0, deadline;
	int64_t status = INT64_MIN;
	int joined = ERX_ETIMEDOUT;
	bool passed = task_make(&space, STEPS_ADDR, STEPS_RESERVED) &&
	    erx_vm_commit(space, STEPS_ADDR, STEPS_PAGES * PAGE) == ERX_OK && task_make(&released, STEPS_ADDR, 1);

	passed = passed && erx_space_stop(space, STEPS_STATUS) == ERX_OK && handle_close(released) == ERX_OK &&
	    erx_fiasco_task_join_until(space, erx_fiasco_clock_ns(), &status) == ERX_ETIMEDOUT;

	deadline = erx_fiasco_clock_ns() + WAIT_NS;
	while (passed && joined == ERX_ETIMEDOUT) {
		seen = erx_fiasco_vm_free_pages();
		rises += last != 0 && seen > last;
		last = seen;
		joined = erx_fiasco_task_join_until(space, erx_fiasco_clock_ns(), &status);
		passed = erx_fiasco_clock_ns() < deadline;
	}
	say_count("stop_steps_rises", rises);
	say_case("stop_steps", passed && joined == ERX_OK && status == STEPS_STATUS && rises > 0 &&
	    erx_fiasco_vm_free_pages() == before);
}

/*
 * Starts the first thread of a task the launcher made, in group, at the program's entry
 * with the argument, and with budget, the value of a task_budget or ERX_CAP_NULL, at BUDGET_ARG.
 */
static bool
group_start(uint64_t space, uint64_t group, uint64_t argument, uint64_t budget)
{
	uint64_t thread;

	erx_fiasco_launch_set_registers(program_pc,
	    (const uint64_t[ERX_FIASCO_START_ARGS]){ [0] = argument, [BUDGET_ARG] = budget });
	return (erx_thread_create(ERX_CAP_SELF, space, group, ERX_THREAD_CLASS_WORKER, &thread) == ERX_OK &&
	    erx_thread_start(thread) == ERX_OK);
}

/*
 * Runs a task the launcher made to its end, its first thread started with argument and
 * budget (group_start), and takes its status; INT64_MIN when it does not start or does
 * not end within WAIT_NS, and then the task is stopped, so nothing of it remains.
 */
static int64_t
task_finish(uint64_t space, uint64_t argument, uint64_t budget)
{
	int64_t status = INT64_MIN;

	if (!group_start(space, ERX_CAP_NULL, argument, budget) ||
	    erx_fiasco_task_join_until(space, erx_fiasco_clock_ns() + WAIT_NS, &status) != ERX_OK) {
		task_drop(space);
		return (INT64_MIN);
	}
	return (status);
}

/*
 * Groups as records (docs/design-fiasco.md, "Budgets and groups as records"). The
 * root's first group is its home, as the root's dispatcher is the first thread made in
 * it, so a root thread in a second group is a second home group, refused, and the first
 * cannot be destroyed while the root has threads. A domain's group takes its task as
 * home with the task's first thread, and goes with the task, so the root's handle to it
 * is stale once the task is joined. The root's dispatcher stays, so only cases that
 * may find the root with a group of its own follow. The second group takes a grant.
 */
static void
case_groups(void)
{
	const erx_share_t grant = { .cpuset = UINT64_C(0x1) };
	const erx_share_t empty = { .cpuset = 0 };
	uint64_t own, second, domain, space, thread;
	int64_t status = INT64_MIN;
	bool passed = erx_group_create(ERX_CAP_SELF, 0, &own) == ERX_OK && erx_group_create(ERX_CAP_SELF, 0, &second) == ERX_OK &&
	    erx_group_create(ERX_CAP_SELF, 0, &domain) == ERX_OK;

	/* A group the root holds that is not its own takes a grant the service checks and keeps none of. */
	erx_group_grant_store(erx_utcb_self(), &grant);
	passed = passed && erx_group_configure(second) == ERX_OK;
	erx_group_grant_store(erx_utcb_self(), &empty);
	passed = passed && erx_group_configure(second) == ERX_EINVAL &&
	    erx_thread_create(ERX_CAP_SELF, ERX_CAP_SELF, second, ERX_THREAD_CLASS_WORKER, &thread) == ERX_ENOTSUP &&
	    erx_object_destroy(own) == ERX_ENOTSUP && erx_object_destroy(second) == ERX_OK;
	if (passed && erx_fiasco_launch_make(program_entry, 0, &space, &program_pc) == ERX_OK) {
		if (!group_start(space, domain, MODE_GROUP, ERX_CAP_NULL))
			task_drop(space);
		else if (erx_fiasco_task_join_until(space, erx_fiasco_clock_ns() + WAIT_NS, &status) != ERX_OK)
			status = INT64_MIN;
	}
	say_count("groups_status", (uint64_t)status);
	say_case("groups", passed && status == 0 && erx_object_destroy(domain) == ERX_ESTALE);
}

/*
 * The root makes a created space's first thread and starts it at the image's entry with
 * its argument (MODE_FIRST in program.c). A second create there is ERX_ENOTSUP and a
 * second start ERX_EINVAL. The task ends with the thread's status, and its pages come
 * back. No create follows the start: the thread may have ended its task by then, and a
 * create in an ended space is refused for that instead.
 */
static void
case_first_thread(void)
{
	const uint64_t before = erx_fiasco_vm_free_pages();
	uint64_t space, thread, refused;
	int64_t status;
	bool passed;

	if (erx_fiasco_launch_make(program_entry, 0, &space, &program_pc) != ERX_OK) {
		say_case("first_thread", false);
		return;
	}
	erx_fiasco_launch_set_registers(program_pc, (const uint64_t[ERX_FIASCO_START_ARGS]){ FIRST_TAG << SLOT_SHIFT | MODE_FIRST });
	if (erx_thread_create(ERX_CAP_SELF, space, 0, ERX_THREAD_CLASS_WORKER, &thread) != ERX_OK ||
	    erx_thread_create(ERX_CAP_SELF, space, 0, ERX_THREAD_CLASS_WORKER, &refused) != ERX_ENOTSUP ||
	    erx_thread_start(thread) != ERX_OK) {
		task_drop(space);
		say_case("first_thread", false);
		return;
	}
	passed = erx_thread_start(thread) == ERX_EINVAL;
	if (erx_fiasco_task_join_until(space, erx_fiasco_clock_ns() + WAIT_NS, &status) != ERX_OK) {
		say_case("first_thread", false);
		return;
	}
	say_count("first_thread_status", (uint64_t)status);
	say_case("first_thread", passed && status == FIRST_STATUS && erx_fiasco_vm_free_pages() == before);
}

/*
 * A created space's first thread through its creator's entry (docs/design-fiasco.md,
 * "Rights", "Passing a handle"): a duplicate masked without CONTROL starts nothing,
 * ERX_ERIGHTS, and a duplicate of that copy with every right in its mask regains none; a
 * copy masked without DUP is not duplicated again, ERX_ERIGHTS;
 * and a pass of the entry into the space is ERX_ENOTSUP, since no thread handle passes,
 * leaving the item as written and every table as it was. The thread never starts, so
 * the task is dropped, and its pages come back.
 */
static void
case_first_thread_entry(void)
{
	const uint64_t before = erx_fiasco_vm_free_pages();
	uint64_t space, thread = ERX_CAP_NULL, masked = ERX_CAP_NULL, again = ERX_CAP_NULL, undup = ERX_CAP_NULL, refused;
	uint32_t used;
	bool passed;

	if (erx_fiasco_launch_make(program_entry, 0, &space, &program_pc) != ERX_OK) {
		say_case("first_thread_entry", false);
		return;
	}
	passed = erx_thread_create(ERX_CAP_SELF, space, 0, ERX_THREAD_CLASS_WORKER, &thread) == ERX_OK;
	passed = say_step("first_thread_entry", "masked", passed &&
	    erx_cap_dup(thread, UINT32_MAX & ~ERX_HR_CONTROL, &masked) == ERX_OK &&
	    erx_thread_start(masked) == ERX_ERIGHTS && erx_cap_dup(masked, UINT32_MAX, &again) == ERX_OK &&
	    erx_thread_start(again) == ERX_ERIGHTS && erx_cap_dup(thread, UINT32_MAX & ~ERX_HR_DUP, &undup) == ERX_OK &&
	    erx_cap_dup(undup, UINT32_MAX, &refused) == ERX_ERIGHTS);
	used = erx_fiasco_object_handles_used_all();
	item_put(0, thread, ERX_HR_CONTROL, false);
	passed = say_step("first_thread_entry", "pass", passed && erx_cap_pass(ERX_CAP_SELF, space, 1) == ERX_ENOTSUP &&
	    item_word(0, 1) == thread && erx_fiasco_object_handles_used_all() == used);
	passed = handle_close(masked) == ERX_OK && handle_close(again) == ERX_OK && handle_close(undup) == ERX_OK && passed;
	task_drop(space);
	say_case("first_thread_entry", passed && erx_fiasco_vm_free_pages() == before);
}

/*
 * What the budget calls answer: a create under the root's budget or a carved one; a
 * kind that is neither wall nor elastic, or a parent that names no budget, refused; a
 * resize recorded unchecked, the root's own budget refused, since ERX_CAP_SELF carries
 * no DESTROY (ERX_ERIGHTS, docs/design-fiasco.md, "The admission table"); a watch
 * refused; a report of a carved budget refused, since object_info's object is a space
 * (ERX_ETYPE), and the root's answering, its used partial. A budget's last close ends
 * what is charged to it, as a destroy does.
 */
static void
case_budget_calls(void)
{
	const uint64_t before = erx_fiasco_vm_free_pages();
	erx_info_budget_t report;
	uint64_t budget, carved, mem, refused;
	bool passed = erx_budget_create(ERX_CAP_SELF, ERX_BUDGET_WALL, 4, 4, &budget) == ERX_OK &&
	    erx_budget_create(budget, ERX_BUDGET_ELASTIC, 1, 2, &carved) == ERX_OK &&
	    erx_mem_create(carved, PAGE, 0, &mem) == ERX_OK;

	passed = passed && erx_budget_create(ERX_CAP_SELF, 0, 4, 4, &refused) == ERX_EINVAL &&
	    erx_budget_create(mem, ERX_BUDGET_WALL, 4, 4, &refused) == ERX_ETYPE &&
	    erx_budget_resize(budget, 1, UINT64_C(1) << 40) == ERX_OK && erx_budget_resize(ERX_CAP_SELF, 1, 1) == ERX_ERIGHTS &&
	    erx_budget_watch(budget, ERX_CAP_NULL, 1) == ERX_ENOTSUP &&
	    erx_object_info(budget, ERX_INFO_BUDGET, 0, &report, sizeof(report)) == ERX_ETYPE &&
	    erx_object_info(ERX_CAP_SELF, ERX_INFO_BUDGET, 0, &report, sizeof(report)) == ERX_OK && report.reported == 0 &&
	    report.used != 0;
	passed = passed && handle_close(budget) == ERX_OK && erx_object_destroy(carved) == ERX_ESTALE &&
	    erx_object_destroy(mem) == ERX_ESTALE && handle_close(carved) == ERX_ESTALE && handle_close(mem) == ERX_ESTALE;
	say_case("budget_calls", passed && erx_fiasco_vm_free_pages() == before);
}

/*
 * The domain library's undo and end (include/erx/dom.h, ERX_DOM_UNDO_BY_BUDGET): a
 * domain's own budget and its outer budget, a connection's budget carved from the outer
 * one with a budget carved from that, and the domain's objects charged to them: its
 * fault gate, its space, running, an object mapped into it, and a connection's two
 * sides, one on each carved budget. Destroying the two budgets ends it
 * all: the space stops and goes, every handle answers ERX_ESTALE, and the pages come
 * back.
 */
static void
case_budget_destroy(void)
{
	const uint64_t before = erx_fiasco_vm_free_pages();
	uint64_t own, outer, link, deep, gate, space, shared, side, deep_side, signal, signal_addr, pc;
	bool passed = erx_budget_create(ERX_CAP_SELF, ERX_BUDGET_WALL, 64, 64, &own) == ERX_OK &&
	    erx_budget_create(ERX_CAP_SELF, ERX_BUDGET_ELASTIC, 8, 16, &outer) == ERX_OK &&
	    erx_budget_create(outer, ERX_BUDGET_WALL, 2, 2, &link) == ERX_OK && erx_gate_create(own, &gate) == ERX_OK &&
	    erx_space_create(own, ERX_CAP_SELF, gate, BUDGET_LABEL, 0, TASK_CAP_LIMIT, &space) == ERX_OK &&
	    erx_image_map(space, 0, program_entry, &pc) == ERX_OK && erx_mem_create(own, PAGE, 0, &shared) == ERX_OK &&
	    object_fill(shared, 1, ROOT_PATTERN) && erx_mem_create(link, PAGE, 0, &side) == ERX_OK &&
	    erx_budget_create(link, ERX_BUDGET_WALL, 1, 1, &deep) == ERX_OK &&
	    erx_mem_create(deep, PAGE, 0, &deep_side) == ERX_OK &&
	    erx_mem_create(ERX_CAP_SELF, PAGE, 0, &signal) == ERX_OK && erx_vm_reserve(ERX_CAP_SELF, 0, PAGE, 0, &signal_addr) == ERX_OK &&
	    erx_vm_map(ERX_CAP_SELF, signal_addr, PAGE, signal, 0, ERX_PROT_RW) == ERX_OK &&
	    erx_vm_reserve(space, SHARED_ADDR, PAGE, ERX_VM_FIXED | ERX_VM_NOREPLACE, NULL) == ERX_OK &&
	    erx_vm_reserve(space, SIGNAL_ADDR, PAGE, ERX_VM_FIXED | ERX_VM_NOREPLACE, NULL) == ERX_OK &&
	    erx_vm_map(space, SHARED_ADDR, PAGE, shared, 0, ERX_PROT_R) == ERX_OK &&
	    erx_vm_map(space, SIGNAL_ADDR, PAGE, signal, 0, ERX_PROT_RW) == ERX_OK &&
	    erx_fiasco_launch_start(space, program_pc, MODE_REVOKED) == ERX_OK;

	/* The task has read the object, so it runs when its budget goes. */
	passed = passed && signal_wait(signal_addr, erx_fiasco_clock_ns() + WAIT_NS);
	passed = passed && erx_object_destroy(own) == ERX_OK && erx_object_destroy(outer) == ERX_OK;
	passed = passed && erx_object_destroy(space) == ERX_ESTALE && erx_object_destroy(gate) == ERX_ESTALE &&
	    erx_object_destroy(shared) == ERX_ESTALE && erx_object_destroy(side) == ERX_ESTALE &&
	    erx_object_destroy(link) == ERX_ESTALE && erx_object_destroy(deep) == ERX_ESTALE &&
	    erx_object_destroy(deep_side) == ERX_ESTALE && erx_object_destroy(own) == ERX_ESTALE;
	/* The destroys freed every entry naming what went, so each close finds none. */
	passed = passed && handle_close(space) == ERX_ESTALE && handle_close(gate) == ERX_ESTALE &&
	    handle_close(shared) == ERX_ESTALE && handle_close(side) == ERX_ESTALE && handle_close(link) == ERX_ESTALE &&
	    handle_close(deep) == ERX_ESTALE && handle_close(deep_side) == ERX_ESTALE && handle_close(own) == ERX_ESTALE &&
	    handle_close(outer) == ERX_ESTALE && erx_vm_release(ERX_CAP_SELF, signal_addr, PAGE) == ERX_OK &&
	    handle_close(signal) == ERX_OK;
	say_count("budget_free_pages", erx_fiasco_vm_free_pages());
	say_case("budget_destroy", passed && erx_fiasco_vm_free_pages() == before);
}

/* Writes a pass's item into the calling thread's public UTCB: the handle, its rights mask, and whether it moves. */
static void
item_put(size_t item, uint64_t cap, uint32_t mask, bool move)
{
	uint64_t desc = 0;

	(void)erx_msg_item_desc_rights_set(&desc, mask);
	(void)erx_msg_item_desc_move_set(&desc, move);
	(void)erx_utcb_mr_store(erx_utcb_self(), 2 * item, desc);
	(void)erx_utcb_mr_store(erx_utcb_self(), 2 * item + 1, cap);
}

/* One of the item's two words as the UTCB holds them now. */
static uint64_t
item_word(size_t item, size_t word)
{
	uint64_t value = 0;

	(void)erx_utcb_mr_load(erx_utcb_self(), 2 * item + word, &value);
	return (value);
}

/* Whether a pass rewrote the item as a handle of the type with exactly these rights. */
static bool
item_typed(size_t item, erx_ktype_t type, uint32_t rights)
{
	const uint64_t desc = item_word(item, 0);

	return (erx_msg_item_desc_type_get(desc) == type && erx_msg_item_desc_rights_get(desc) == rights &&
	    erx_msg_item_desc_move_get(desc) == 0 && item_word(item, 1) != ERX_CAP_NULL);
}

/* Whether a pass rewrote the item as a memory object's handle with exactly these rights. */
static bool
item_passed(size_t item, uint32_t rights)
{
	return (item_typed(item, ERX_K_MEMORY, rights));
}

/*
 * A budget the root carves from its own for a task that makes spaces or carves, and
 * passes into space with ALLOC and rights, those the task's mode needs beyond it: a test
 * task's own budget carries ALLOC alone (BUDGET_ARG in modes.h). held is its value in the task's table, a young entry's;
 * the case closes budget, the root's handle, once the task has ended.
 */
static bool
task_budget(uint64_t space, uint32_t rights, uint64_t *budget, uint64_t *held)
{
	if (erx_budget_create(ERX_CAP_SELF, ERX_BUDGET_WALL, TASK_BUDGET_PAGES, TASK_BUDGET_PAGES, budget) != ERX_OK)
		return (false);
	item_put(0, *budget, ERX_HR_ALLOC | rights, false);
	if (erx_cap_pass(ERX_CAP_SELF, space, 1) != ERX_OK || !item_typed(0, ERX_K_BUDGET, ERX_HR_ALLOC | rights))
		return (false);
	*held = item_word(0, 1);
	return (true);
}

/*
 * Whether a pass into task of one item naming handle, its descriptor naming the type
 * the handle must have (a checked pass) or else setting a bit no descriptor defines, is
 * refused with status and leaves the item as written.
 */
static bool
item_refused(uint64_t task, uint64_t handle, bool typed, int status)
{
	uint64_t desc = ERX_HR_READ;

	if (typed)
		(void)erx_msg_item_desc_type_set(&desc, ERX_K_MEMORY);
	else
		desc |= UINT64_C(1) << 40;
	(void)erx_utcb_mr_store(erx_utcb_self(), 0, desc);
	(void)erx_utcb_mr_store(erx_utcb_self(), 1, handle);
	return (erx_cap_pass(ERX_CAP_SELF, task, 1) == status && item_word(0, 0) == desc && item_word(0, 1) == handle);
}

/*
 * The root passes a copy and a move of handles to one object into a created task. Each
 * item comes back with its value in the task's table, the memory type, and its mask
 * intersected with the type's rights less DESTROY; the moved handle is gone from the
 * root's table. A pass of four into a table with room for three passes three and is
 * ERX_ELIMIT at the fourth. A pass stops at its first refused item, a gate, leaving the
 * one before it passed and the one after it as written; a checked pass, a descriptor
 * with an undefined bit, a space's handle, a pass from another space or into the
 * root's own, and more than four items are refused. Then the root closes its own
 * handle, and the task maps the copy and finds the root's pattern, which it can only
 * if a copy counts in the object. The task's end closes what it was passed, so the
 * pages come back.
 */
static void
case_passing(void)
{
	const uint64_t before = erx_fiasco_vm_free_pages();
	const uint32_t write = ERX_HR_READ | ERX_HR_WRITE | ERX_HR_MAP;
	uint64_t mem = ERX_CAP_NULL, moved = ERX_CAP_NULL, gate = ERX_CAP_NULL, held, task = 0, small = 0;
	int64_t status = INT64_MIN;
	bool passed = erx_mem_create(ERX_CAP_SELF, SHARED_PAGES * PAGE, 0, &mem) == ERX_OK &&
	    object_fill(mem, SHARED_PAGES, ROOT_PATTERN) && erx_cap_dup(mem, UINT32_MAX, &moved) == ERX_OK &&
	    erx_gate_create(ERX_CAP_SELF, &gate) == ERX_OK && task_make(&task, SHARED_ADDR, SHARED_PAGES) &&
	    erx_space_create(ERX_CAP_SELF, ERX_CAP_SELF, gate, 0, 0, 4, &small) == ERX_OK;

	item_put(0, mem, ERX_HR_READ | ERX_HR_MAP, false);
	item_put(1, moved, write | ERX_HR_DESTROY, true);
	passed = passed && erx_cap_pass(ERX_CAP_SELF, task, 2) == ERX_OK && item_passed(0, ERX_HR_READ | ERX_HR_MAP) &&
	    item_passed(1, write) && item_word(0, 1) != item_word(1, 1) && handle_close(moved) == ERX_ESTALE;
	held = item_word(0, 1);

	for (size_t item = 0; item < ERX_MSG_CAPS; item++)
		item_put(item, mem, ERX_HR_READ, false);
	passed = passed && erx_cap_pass(ERX_CAP_SELF, small, ERX_MSG_CAPS) == ERX_ELIMIT && item_passed(0, ERX_HR_READ) &&
	    item_passed(1, ERX_HR_READ) && item_passed(2, ERX_HR_READ) && item_word(3, 1) == mem;

	item_put(0, mem, ERX_HR_READ, false);
	item_put(1, gate, ERX_HR_SERVE, false);
	item_put(2, mem, ERX_HR_READ, true);
	passed = passed && erx_cap_pass(ERX_CAP_SELF, task, 3) == ERX_ENOTSUP && item_passed(0, ERX_HR_READ) &&
	    item_word(1, 1) == gate && item_word(2, 1) == mem && erx_msg_item_desc_move_get(item_word(2, 0)) == 1;
	passed = passed && item_refused(task, mem, true, ERX_ENOTSUP) && item_refused(task, mem, false, ERX_EINVAL);
	item_put(0, task, ERX_HR_INSPECT, false);
	passed = passed && erx_cap_pass(ERX_CAP_SELF, task, 1) == ERX_ENOTSUP &&
	    erx_cap_pass(task, task, 1) == ERX_ENOTSUP && erx_cap_pass(ERX_CAP_SELF, ERX_CAP_SELF, 1) == ERX_ENOTSUP &&
	    erx_cap_pass(ERX_CAP_SELF, task, ERX_MSG_CAPS + 1) == ERX_EINVAL;

	passed = handle_close(mem) == ERX_OK && passed;
	if (task != 0)
		status = task_finish(task, MODE_HOLDER | held << SLOT_SHIFT, ERX_CAP_NULL);
	if (small != 0)
		task_drop(small);
	say_count("holder_status", (uint64_t)status);
	passed = passed && status == 0;
	passed = handle_close(gate) == ERX_OK && passed && erx_fiasco_vm_free_pages() == before;
	say_case("passing", passed);
}

/* Whether the root group's epoch moves past epoch before the deadline: some object of the group fired. */
static bool
epoch_moves(uint64_t epoch)
{
	const uint64_t deadline = erx_fiasco_clock_ns() + WAIT_NS;

	while (atomic_load_explicit(&erx_fiasco_group_status()->epoch, memory_order_acquire) == epoch)
		if (erx_fiasco_clock_ns() >= deadline)
			return (false);
	return (true);
}

/*
 * Doorbells between tasks (docs/design-fiasco.md, "Interrupts and readiness"). The
 * root binds a bell to a domain group that has no home yet, so the bind waits, and
 * rings it before the task has a thread: the bind, made once the task's first thread
 * fixes the home and its dispatcher registers, delivers that ring. The root passes the
 * task its handles to the bell and to an object bound to the root's own group; the
 * task's executor takes the bell's label, acks the bell and rings the root's object,
 * which moves the root group's epoch. The task's end takes its group and the bell's
 * bind with it, so the bell's destroy finds it unbound; the other is destroyed bound.
 * A bound object's bind to another group is refused. After case_groups, whose first
 * group is the root's own, which ERX_CAP_SELF names.
 */
static void
case_doorbells(void)
{
	const uint64_t epoch = atomic_load_explicit(&erx_fiasco_group_status()->epoch, memory_order_acquire);
	uint64_t domain = ERX_CAP_NULL, bell = ERX_CAP_NULL, back = ERX_CAP_NULL, task = 0, argument;
	int64_t status = INT64_MIN;
	bool passed = erx_group_create(ERX_CAP_SELF, 0, &domain) == ERX_OK && erx_irq_create(ERX_CAP_SELF, 0, ERX_IRQ_SOFT, 0, &bell, NULL) == ERX_OK &&
	    erx_irq_create(ERX_CAP_SELF, 0, ERX_IRQ_SOFT, 0, &back, NULL) == ERX_OK && erx_irq_bind(bell, domain, BELL_LABEL) == ERX_OK &&
	    erx_irq_bind(bell, ERX_CAP_SELF, BELL_LABEL) == ERX_ENOTSUP &&
	    erx_irq_bind(back, ERX_CAP_SELF, BACK_LABEL) == ERX_OK && erx_irq_trigger(bell) == ERX_OK &&
	    erx_fiasco_launch_make(program_entry, 0, &task, &program_pc) == ERX_OK;

	item_put(0, bell, ERX_HR_TRIGGER | ERX_HR_ACK, false);
	item_put(1, back, ERX_HR_TRIGGER, false);
	passed = passed && erx_cap_pass(ERX_CAP_SELF, task, 2) == ERX_OK &&
	    erx_msg_item_desc_type_get(item_word(0, 0)) == ERX_K_IRQ && erx_msg_item_desc_type_get(item_word(1, 0)) == ERX_K_IRQ;
	argument = MODE_BELL | (item_word(0, 1) & HANDLE_MASK) << BELL_SHIFT | (item_word(1, 1) & HANDLE_MASK) << BACK_SHIFT;
	if (passed && group_start(task, domain, argument, ERX_CAP_NULL)) {
		if (erx_fiasco_task_join_until(task, erx_fiasco_clock_ns() + WAIT_NS, &status) != ERX_OK)
			status = INT64_MIN;
	} else if (task != 0) {
		task_drop(task);
	}
	say_count("bell_status", (uint64_t)status);
	passed = passed && status == 0 && epoch_moves(epoch);
	passed = passed && erx_object_destroy(domain) == ERX_ESTALE && erx_object_destroy(bell) == ERX_OK &&
	    erx_object_destroy(back) == ERX_OK && erx_irq_trigger(bell) == ERX_ESTALE;
	say_case("doorbells", passed);
}

/*
 * A task makes a program's records from its own authority, as a session does (MODE_MAKER
 * in program.c): budgets, groups, a channel and a child that runs, from a slice of the
 * program's entry the root passed it, in the new group, with the handles the task
 * passed it and their values in its argument registers, and a second program that rings
 * the child's doorbell through a copy passed with TRIGGER alone. The root starts the
 * task in a domain group, its home, into which the task binds its bell, and waits for it
 * up to MADE_WAIT_NS, longer than the task's own nested waits, so the transcript shows
 * the step at which a failed task stopped. The task's end takes the domain group with it,
 * and the pages come back. After case_doorbells, as the root already has a group of its
 * own.
 */
#define MADE_WAIT_NS	(3 * WAIT_NS)

static void
case_made(void)
{
	const uint64_t before = erx_fiasco_vm_free_pages();
	uint64_t domain = ERX_CAP_NULL, slice = ERX_CAP_NULL, budget = ERX_CAP_NULL, task = 0, held = ERX_CAP_NULL;
	int64_t status = INT64_MIN;
	bool passed = erx_group_create(ERX_CAP_SELF, 0, &domain) == ERX_OK && erx_image_slice(ERX_CAP_SELF, 0, program_entry, 1, &slice) == ERX_OK &&
	    erx_fiasco_launch_make(program_entry, 0, &task, &program_pc) == ERX_OK && task_budget(task, ERX_HR_SPACES | ERX_HR_CARVE, &budget, &held);

	item_put(0, slice, ERX_HR_READ | ERX_HR_MAP, false);
	passed = passed && erx_cap_pass(ERX_CAP_SELF, task, 1) == ERX_OK;
	if (passed && group_start(task, domain, MODE_MAKER | (item_word(0, 1) & HANDLE_MASK) << MAKER_SLICE_SHIFT, held)) {
		if (erx_fiasco_task_join_until(task, erx_fiasco_clock_ns() + MADE_WAIT_NS, &status) != ERX_OK)
			status = INT64_MIN;
	} else if (task != 0) {
		task_drop(task);
	}
	say_count("made_status", (uint64_t)status);
	passed = passed && status == 0 && erx_object_destroy(domain) == ERX_ESTALE;
	passed = handle_close(slice) == ERX_OK && (budget == ERX_CAP_NULL || handle_close(budget) == ERX_OK) && passed;
	say_case("made", passed && erx_fiasco_vm_free_pages() == before);
}

/*
 * Raw calls at a message gate (docs/design-file-requests.md, "Tests", the row "Raw calls at the gate"):
 * a task makes a gate, binds it to its own thread and passes it into a child at CALL
 * alone, which calls through it (MODE_GATE and MODE_CALLER in program.c), and is refused
 * through a gate whose thread has ended. The root's own
 * pass of a gate is refused, since the root's band runs above the base. The transcript
 * shows the status Fiasco gives the child's call whose item met the server's closed
 * window, which the task's status carries below GATE_ENDED.
 */
static void
case_gate_calls(void)
{
	const uint64_t before = erx_fiasco_vm_free_pages();
	uint64_t domain = ERX_CAP_NULL, slice = ERX_CAP_NULL, budget = ERX_CAP_NULL, task = 0, held = ERX_CAP_NULL;
	uint64_t gate = ERX_CAP_NULL;
	int64_t status = INT64_MIN;
	bool passed = erx_group_create(ERX_CAP_SELF, 0, &domain) == ERX_OK && erx_image_slice(ERX_CAP_SELF, 0, program_entry, 1, &slice) == ERX_OK &&
	    erx_fiasco_launch_make(program_entry, 0, &task, &program_pc) == ERX_OK && task_budget(task, ERX_HR_SPACES | ERX_HR_CARVE, &budget, &held);

	passed = passed && erx_gate_create(ERX_CAP_SELF, &gate) == ERX_OK && erx_gate_bind(gate, ERX_CAP_SELF_THREAD, 1) == ERX_OK;
	item_put(0, gate, ERX_HR_CALL, false);
	passed = passed && erx_cap_pass(ERX_CAP_SELF, task, 1) == ERX_ENOTSUP;
	item_put(0, slice, ERX_HR_READ | ERX_HR_MAP, false);
	passed = passed && erx_cap_pass(ERX_CAP_SELF, task, 1) == ERX_OK;
	if (passed && group_start(task, domain, MODE_GATE | (item_word(0, 1) & HANDLE_MASK) << MAKER_SLICE_SHIFT, held)) {
		if (erx_fiasco_task_join_until(task, erx_fiasco_clock_ns() + MADE_WAIT_NS, &status) != ERX_OK)
			status = INT64_MIN;
	} else if (task != 0) {
		task_drop(task);
	}
	say_count("gate_calls_status", (uint64_t)status);
	if ((status & ~INT64_C(0xffff)) == GATE_ENDED)
		say_count("gate_item_ipc_error", (uint64_t)(status & 0xffff));
	/* Fiasco ends the item call with the send phase's overflow, L4_error::Overflow (abi/l4_error.cpp). */
	passed = passed && status == (GATE_ENDED | 8) && erx_object_destroy(domain) == ERX_ESTALE;
	passed = (gate == ERX_CAP_NULL || erx_object_destroy(gate) == ERX_OK) && handle_close(slice) == ERX_OK &&
	    (budget == ERX_CAP_NULL || handle_close(budget) == ERX_OK) && passed;
	say_case("gate_calls", passed && erx_fiasco_vm_free_pages() == before);
}

/*
 * Typed items come only from sigma0 (docs/design-fiasco.md, "Typed items come only from
 * sigma0"): a task in its domain group grants one of its own private pages, through a gate
 * bound to its own first thread, to a receive window that thread opens elsewhere in the task
 * (MODE_ALIAS in program.c). Fiasco refuses the item, so the page stays at the one address
 * the root recorded, and the root's later unmap and return of it to the pool find it there.
 * The transcript shows the task's status: 0 for the refusal, ALIAS_MOVED, ALIAS_SCRUBBED or
 * ALIAS_REUSED when the page moved, which modes.h describes.
 */
static void
case_typed_items(void)
{
	const uint64_t before = erx_fiasco_vm_free_pages();
	uint64_t domain = ERX_CAP_NULL, budget = ERX_CAP_NULL, task = 0, held = ERX_CAP_NULL;
	int64_t status = INT64_MIN;
	bool passed = erx_group_create(ERX_CAP_SELF, 0, &domain) == ERX_OK &&
	    erx_fiasco_launch_make(program_entry, 0, &task, &program_pc) == ERX_OK && task_budget(task, ERX_HR_SPACES | ERX_HR_CARVE, &budget, &held);

	if (passed && group_start(task, domain, MODE_ALIAS, held)) {
		if (erx_fiasco_task_join_until(task, erx_fiasco_clock_ns() + MADE_WAIT_NS, &status) != ERX_OK)
			status = INT64_MIN;
	} else if (task != 0) {
		task_drop(task);
	}
	say_count("typed_items_status", (uint64_t)status);
	passed = passed && status == 0 && erx_object_destroy(domain) == ERX_ESTALE;
	passed = (budget == ERX_CAP_NULL || handle_close(budget) == ERX_OK) && passed;
	say_case("typed_items", passed && erx_fiasco_vm_free_pages() == before);
}

/*
 * A task that holds the last handle of the budget its own space is charged to ends that
 * budget with its own end. The root moves the budget and a group charged to it into
 * the space, so it keeps no handle to either, and starts the space's first thread,
 * which ends with FIRST_STATUS. The space ends once: its end closes its handles, and
 * the budget's end, which waits until the space's row is reset, deletes the space and
 * everything else charged to the budget. The deletion withdraws the exit record, as
 * every deletion does, so none reaches the root's gate; the root's handles to the
 * space and to a memory object charged to the budget are stale, and the pages come
 * back.
 */
static void
case_budget_held(void)
{
	static const char name[] = "budget_held";
	const uint64_t before = erx_fiasco_vm_free_pages();
	uint64_t gate = ERX_CAP_NULL, budget = ERX_CAP_NULL, group = ERX_CAP_NULL, space = ERX_CAP_NULL;
	uint64_t mem = ERX_CAP_NULL, copy, thread, pc, label, deadline;
	erx_fault_t record;
	bool passed = say_step(name, "objects",
		    erx_gate_create(ERX_CAP_SELF, &gate) == ERX_OK && erx_gate_bind(gate, ERX_CAP_SELF_THREAD, 0) == ERX_OK &&
		    erx_budget_create(ERX_CAP_SELF, ERX_BUDGET_WALL, 64, 64, &budget) == ERX_OK &&
		    erx_group_create(budget, 0, &group) == ERX_OK && erx_mem_create(budget, PAGE, 0, &mem) == ERX_OK &&
		    erx_space_create(budget, ERX_CAP_SELF, gate, HELD_LABEL, 0, TASK_CAP_LIMIT, &space) == ERX_OK &&
		    erx_image_map(space, 0, program_entry, &pc) == ERX_OK);

	item_put(0, budget, ERX_HR_ALLOC | ERX_HR_DESTROY, true);
	item_put(1, group, ERX_HR_ATTACH | ERX_HR_SIGNAL, true);
	passed = passed && say_step(name, "pass", erx_cap_pass(ERX_CAP_SELF, space, 2) == ERX_OK);
	passed = passed && say_step(name, "items_typed",
		    item_typed(0, ERX_K_BUDGET, ERX_HR_ALLOC) && item_typed(1, ERX_K_GROUP, ERX_HR_ATTACH | ERX_HR_SIGNAL));
	passed = passed && say_step(name, "moved_stale",
		    handle_close(budget) == ERX_ESTALE && handle_close(group) == ERX_ESTALE);
	erx_fiasco_launch_set_registers(program_pc, (const uint64_t[ERX_FIASCO_START_ARGS]){ FIRST_TAG << SLOT_SHIFT | MODE_FIRST });
	passed = passed && say_step(name, "thread_start",
		    erx_thread_create(ERX_CAP_SELF, space, 0, ERX_THREAD_CLASS_WORKER, &thread) == ERX_OK &&
		    erx_thread_start(thread) == ERX_OK);

	/*
	 * The space's stop and the budget's end are one request, so the object stays until both
	 * are done. The end runs beside this loop and frees every entry naming the object, so a
	 * copy made just before it is already gone at its close, which answers ERX_ESTALE; the
	 * object is then gone, and no further copy is made.
	 */
	deadline = erx_fiasco_clock_ns() + WAIT_NS;
	while (passed && erx_cap_dup(mem, UINT32_MAX, &copy) == ERX_OK) {
		const int closed = handle_close(copy);

		if (closed == ERX_ESTALE) {
			passed = say_step(name, "stale_copy_ends", erx_cap_dup(mem, UINT32_MAX, &copy) == ERX_ESTALE);
			break;
		}
		passed = say_step(name, "copy_close", closed == ERX_OK) &&
		    say_step(name, "budget_end_in_time", erx_fiasco_clock_ns() < deadline);
		if (passed)
			root_sleep(SHORT_NS);
	}
	passed = passed && say_step(name, "mem_stale", erx_object_destroy(mem) == ERX_ESTALE);
	passed = passed && say_step(name, "space_stale", erx_object_destroy(space) == ERX_ESTALE);
	passed = passed && say_step(name, "no_record", !record_wait(erx_fiasco_clock_ns() + SETTLE_NS, &record, &label));
	passed = say_step(name, "closes",
		    handle_close(mem) == ERX_ESTALE && handle_close(space) == ERX_ESTALE && handle_close(gate) == ERX_OK) &&
	    passed;
	say_count("held_free_pages", erx_fiasco_vm_free_pages());
	say_case(name, say_step(name, "pages", erx_fiasco_vm_free_pages() == before) && passed);
}

/*
 * A slice of the image's two domains/sample/ files, mapped read-only into a task and
 * passed to it, which lists it with erx_release_entry (program.c). A run past the
 * index is ERX_ERANGE, a writable map of the slice ERX_ERIGHTS, and an entry asked of
 * a memory object that is no slice ERX_ETYPE.
 */
static void
case_slices(uint32_t first)
{
	static erx_release_entry_t entry;
	const uint64_t before = erx_fiasco_vm_free_pages();
	uint64_t space = 0, slice = 0, mem = 0, refused;
	int64_t status = INT64_MIN;
	bool passed = erx_image_slice(ERX_CAP_SELF, 0, first, 2, &slice) == ERX_OK &&
	    erx_image_slice(ERX_CAP_SELF, 0, first, UINT64_C(1) << 32, &refused) == ERX_ERANGE &&
	    erx_mem_create(ERX_CAP_SELF, PAGE, 0, &mem) == ERX_OK && erx_fiasco_release_entry(mem, 0, false, &entry) == ERX_ETYPE &&
	    task_make(&space, SLICE_ADDR, SLICE_PAGES) &&
	    erx_vm_map(space, SLICE_ADDR, SLICE_PAGES * PAGE, slice, 0, ERX_PROT_RW) == ERX_ERIGHTS &&
	    erx_vm_map(space, SLICE_ADDR, SLICE_PAGES * PAGE, slice, 0, ERX_PROT_R) == ERX_OK;

	if (passed) {
		item_put(0, slice, ERX_HR_READ, false);
		passed = erx_cap_pass(ERX_CAP_SELF, space, 1) == ERX_OK;
	}
	if (passed)
		status = task_finish(space, MODE_RELEASE | item_word(0, 1) << SLOT_SHIFT, ERX_CAP_NULL);
	else if (space != 0)
		task_drop(space);
	say_count("release_status", (uint64_t)status);
	passed = passed && status == 0;
	passed = (slice == 0 || handle_close(slice) == ERX_OK) && (mem == 0 || handle_close(mem) == ERX_OK) && passed;
	say_case("slices", passed && erx_fiasco_vm_free_pages() == before);
}

/* An object of size bytes mapped read-write into the root at *addr. */
static bool
copy_object(uint64_t size, uint64_t *mem, uint64_t *addr)
{
	return (erx_mem_create(ERX_CAP_SELF, size, 0, mem) == ERX_OK && erx_vm_reserve(ERX_CAP_SELF, 0, size, 0, addr) == ERX_OK &&
	    erx_vm_map(ERX_CAP_SELF, *addr, size, *mem, 0, ERX_PROT_RW) == ERX_OK);
}

static uint64_t
copy_word(uint64_t addr)
{
	return (*(volatile const uint64_t *)(uintptr_t)addr);
}

/*
 * erx_mem_copy of more pages than one request copies, eight bytes off the source's
 * page boundaries; a range a byte past the destination and a source offset whose sum
 * wraps are ERX_ERANGE and leave the destination as it was, a copy into a slice
 * ERX_ERIGHTS, and one from a destroyed object ERX_ESTALE.
 */
static void
case_copy(uint32_t first)
{
	const uint64_t size = COPY_PAGES * PAGE;
	const uint64_t before = erx_fiasco_vm_free_pages();
	uint64_t src = 0, dst = 0, slice = 0, src_addr = 0, dst_addr = 0;
	bool passed = copy_object(size, &src, &src_addr) && copy_object(size, &dst, &dst_addr) &&
	    erx_image_slice(ERX_CAP_SELF, 0, first, 1, &slice) == ERX_OK;

	for (uint64_t page = 0; passed && page < COPY_PAGES; page++)
		*(volatile uint64_t *)(uintptr_t)(src_addr + page * PAGE + sizeof(uint64_t)) = ROOT_PATTERN + page;
	passed = passed && erx_mem_copy(dst, 0, src, sizeof(uint64_t), size - sizeof(uint64_t)) == ERX_OK;
	for (uint64_t page = 0; passed && page < COPY_PAGES; page++)
		passed = copy_word(dst_addr + page * PAGE) == ROOT_PATTERN + page;
	passed = passed && erx_mem_copy(dst, 1, src, 0, size) == ERX_ERANGE &&
	    erx_mem_copy(dst, 0, src, UINT64_MAX - 7, 16) == ERX_ERANGE && copy_word(dst_addr) == ROOT_PATTERN &&
	    erx_mem_copy(slice, 0, src, 0, sizeof(uint64_t)) == ERX_ERIGHTS;
	if (src_addr != 0)
		passed = erx_vm_release(ERX_CAP_SELF, src_addr, size) == ERX_OK && passed;
	if (dst_addr != 0)
		passed = erx_vm_release(ERX_CAP_SELF, dst_addr, size) == ERX_OK && passed;
	passed = passed && erx_object_destroy(src) == ERX_OK && erx_mem_copy(dst, 0, src, 0, sizeof(uint64_t)) == ERX_ESTALE;
	passed = (src == 0 || handle_close(src) == ERX_ESTALE) && (dst == 0 || handle_close(dst) == ERX_OK) &&
	    (slice == 0 || handle_close(slice) == ERX_OK) && passed;
	say_case("copy", passed && erx_fiasco_vm_free_pages() == before);
}

/* mov x0, #CODE_STATUS; ret: the code the root supplies into its code objects. */
static const uint32_t code_function[] = { UINT32_C(0xd2800000) | (uint32_t)CODE_STATUS << 5, UINT32_C(0xd65f03c0) };
#define CODE_BYTES	sizeof(code_function)

/* A page of the root's own, mapped read-write at *addr, holding code_function. */
static bool
code_stage(uint64_t *mem, uint64_t *addr)
{
	if (!copy_object(PAGE, mem, addr))
		return (false);
	for (size_t word = 0; word < sizeof(code_function) / sizeof(code_function[0]); word++)
		((volatile uint32_t *)(uintptr_t)*addr)[word] = code_function[word];
	return (true);
}

/*
 * A code object maps nowhere unsealed (ERX_EBUSY), takes a supply, is sealed, and then
 * refuses a further supply, a copy and a writable map (ERX_ERIGHTS); mapped to run into
 * a task, which may not make one itself, it runs there. A data object, sealed, may not
 * run, and ERX_MEM_CODE with the writable ERX_MEM_JIT is ERX_EINVAL.
 */
static void
case_code_objects(void)
{
	const uint64_t before = erx_fiasco_vm_free_pages();
	uint64_t space = 0, code = 0, data = 0, stage = 0, stage_addr = 0, refused = 0;
	bool started = false;
	bool passed = task_make(&space, CODE_ADDR, 1) && code_stage(&stage, &stage_addr) &&
	    erx_mem_create_paged(ERX_CAP_SELF, PAGE, ERX_MEM_CODE, &code) == ERX_OK && erx_mem_create_paged(ERX_CAP_SELF, PAGE, 0, &data) == ERX_OK;

	passed = passed && erx_mem_create_paged(ERX_CAP_SELF, PAGE, ERX_MEM_CODE | ERX_MEM_JIT, &refused) == ERX_EINVAL &&
	    erx_vm_map(space, CODE_ADDR, PAGE, code, 0, ERX_PROT_RX) == ERX_EBUSY &&
	    erx_mem_supply(code, 0, stage, 0, CODE_BYTES) == ERX_OK && erx_mem_seal(code) == ERX_OK &&
	    erx_mem_supply(code, 0, stage, 0, CODE_BYTES) == ERX_ERIGHTS &&
	    erx_mem_copy(code, 0, stage, 0, CODE_BYTES) == ERX_ERIGHTS &&
	    erx_vm_map(space, CODE_ADDR, PAGE, code, 0, ERX_PROT_RW) == ERX_ERIGHTS &&
	    erx_mem_seal(data) == ERX_OK && erx_vm_map(space, CODE_ADDR, PAGE, data, 0, ERX_PROT_RX) == ERX_ERIGHTS &&
	    erx_vm_map(space, CODE_ADDR, PAGE, code, 0, ERX_PROT_RX) == ERX_OK;
	if (passed) {
		started = true;
		passed = task_finish(space, MODE_CODE_RUN, ERX_CAP_NULL) == CODE_STATUS;
	}
	if (space != 0 && !started)
		task_drop(space);
	if (stage_addr != 0)
		passed = erx_vm_release(ERX_CAP_SELF, stage_addr, PAGE) == ERX_OK && passed;
	passed = (stage == 0 || handle_close(stage) == ERX_OK) && (code == 0 || handle_close(code) == ERX_OK) &&
	    (data == 0 || handle_close(data) == ERX_OK) && passed;
	say_case("code_objects", passed && erx_fiasco_vm_free_pages() == before);
}

/*
 * erx_mem_supply's bounds: a range past the object's end, one a page past it, and a
 * target or source offset whose sum wraps are ERX_ERANGE and leave the object as it
 * was; a supply into an object that is not paged is ERX_ETYPE. The sealed object then
 * reads exactly the one supply that was in bounds.
 */
static void
case_supply_bounds(void)
{
	const uint64_t before = erx_fiasco_vm_free_pages();
	uint64_t code = 0, stage = 0, stage_addr = 0, addr = 0;
	bool passed = code_stage(&stage, &stage_addr) && erx_mem_create_paged(ERX_CAP_SELF, PAGE, ERX_MEM_CODE, &code) == ERX_OK;

	passed = passed && erx_mem_supply(code, CODE_BYTES, stage, 0, PAGE) == ERX_ERANGE &&
	    erx_mem_supply(code, PAGE, stage, 0, PAGE) == ERX_ERANGE &&
	    erx_mem_supply(code, UINT64_MAX - 7, stage, 0, 16) == ERX_ERANGE &&
	    erx_mem_supply(code, 0, stage, UINT64_MAX - 7, 16) == ERX_ERANGE &&
	    erx_mem_supply(stage, 0, stage, PAGE / 2, CODE_BYTES) == ERX_ETYPE &&
	    erx_mem_supply(code, 0, stage, 0, CODE_BYTES) == ERX_OK && erx_mem_seal(code) == ERX_OK &&
	    erx_vm_reserve(ERX_CAP_SELF, 0, PAGE, 0, &addr) == ERX_OK &&
	    erx_vm_map(ERX_CAP_SELF, addr, PAGE, code, 0, ERX_PROT_R) == ERX_OK;
	passed = passed && copy_word(addr) == copy_word(stage_addr) && copy_word(addr + CODE_BYTES) == 0;
	if (addr != 0)
		passed = erx_vm_release(ERX_CAP_SELF, addr, PAGE) == ERX_OK && passed;
	if (stage_addr != 0)
		passed = erx_vm_release(ERX_CAP_SELF, stage_addr, PAGE) == ERX_OK && passed;
	passed = (stage == 0 || handle_close(stage) == ERX_OK) && (code == 0 || handle_close(code) == ERX_OK) && passed;
	say_case("supply_bounds", passed && erx_fiasco_vm_free_pages() == before);
}

/*
 * erx_mem_child of a sealed code object: the child reads its parent's bytes, maps
 * read-write but never to run (ERX_ERIGHTS), and a write to it leaves the parent as it
 * was. A child of an unsealed paged object and of a plain one is ERX_ETYPE, and of a child
 * ERX_ERIGHTS, since a copy-on-write child's entry holds no CHILD (its creation kind);
 * a range past the parent's end, or one whose sum wraps, ERX_ERANGE; a size off a page
 * ERX_EINVAL. Every page comes back once the handles are closed.
 */
static void
case_child_objects(void)
{
	const uint64_t before = erx_fiasco_vm_free_pages();
	uint64_t code = 0, data = 0, child = 0, stage = 0, stage_addr = 0, child_addr = 0, code_addr = 0, refused = 0;
	bool passed = code_stage(&stage, &stage_addr) && erx_mem_create_paged(ERX_CAP_SELF, PAGE, ERX_MEM_CODE, &code) == ERX_OK &&
	    erx_mem_create_paged(ERX_CAP_SELF, PAGE, 0, &data) == ERX_OK && erx_mem_supply(code, 0, stage, 0, CODE_BYTES) == ERX_OK;

	passed = passed && erx_mem_child(code, ERX_CAP_SELF, 0, PAGE, &refused) == ERX_ETYPE && erx_mem_seal(code) == ERX_OK &&
	    erx_mem_child(data, ERX_CAP_SELF, 0, PAGE, &refused) == ERX_ETYPE &&
	    erx_mem_child(stage, ERX_CAP_SELF, 0, PAGE, &refused) == ERX_ETYPE &&
	    erx_mem_child(code, ERX_CAP_SELF, PAGE, PAGE, &refused) == ERX_ERANGE &&
	    erx_mem_child(code, ERX_CAP_SELF, PAGE, UINT64_MAX - PAGE + 1, &refused) == ERX_ERANGE &&
	    erx_mem_child(code, ERX_CAP_SELF, 0, PAGE / 2, &refused) == ERX_EINVAL &&
	    erx_mem_child(code, ERX_CAP_SELF, 0, PAGE, &child) == ERX_OK &&
	    erx_mem_child(child, ERX_CAP_SELF, 0, PAGE, &refused) == ERX_ERIGHTS &&
	    erx_vm_reserve(ERX_CAP_SELF, 0, PAGE, 0, &child_addr) == ERX_OK &&
	    erx_vm_map(ERX_CAP_SELF, child_addr, PAGE, child, 0, ERX_PROT_RX) == ERX_ERIGHTS &&
	    erx_vm_map(ERX_CAP_SELF, child_addr, PAGE, child, 0, ERX_PROT_RW) == ERX_OK &&
	    erx_vm_reserve(ERX_CAP_SELF, 0, PAGE, 0, &code_addr) == ERX_OK &&
	    erx_vm_map(ERX_CAP_SELF, code_addr, PAGE, code, 0, ERX_PROT_R) == ERX_OK;
	passed = passed && copy_word(child_addr) == copy_word(stage_addr) && copy_word(child_addr + CODE_BYTES) == 0;
	if (passed) {
		*(volatile uint64_t *)(uintptr_t)child_addr = ~copy_word(stage_addr);
		passed = copy_word(child_addr) == ~copy_word(stage_addr) && copy_word(code_addr) == copy_word(stage_addr);
	}
	if (child_addr != 0)
		passed = erx_vm_release(ERX_CAP_SELF, child_addr, PAGE) == ERX_OK && passed;
	if (code_addr != 0)
		passed = erx_vm_release(ERX_CAP_SELF, code_addr, PAGE) == ERX_OK && passed;
	if (stage_addr != 0)
		passed = erx_vm_release(ERX_CAP_SELF, stage_addr, PAGE) == ERX_OK && passed;
	passed = (stage == 0 || handle_close(stage) == ERX_OK) && (code == 0 || handle_close(code) == ERX_OK) &&
	    (data == 0 || handle_close(data) == ERX_OK) && (child == 0 || handle_close(child) == ERX_OK) && passed;
	say_case("child_objects", passed && erx_fiasco_vm_free_pages() == before);
}

/*
 * The rights four calls need (MODE_RIGHTS in program.c): the root passes a task the
 * slice of the program's entry READ alone and MAP alone, a sealed code object without
 * CHILD, without READ and with both, an unsealed paged object without SUPPLY and another
 * with SUPPLY alone, and a contiguous run without PHYS and with it, and writes the task's
 * values of them at SHARED_ADDR. The task is refused each call through the entry that
 * lacks a right and allowed it through the one that holds it. Its refused seal left its
 * object open, so the root's supply into it succeeds, and its allowed seal sealed the
 * other, which refuses the supply; every page comes back.
 */
static void
case_call_rights(void)
{
	static const uint32_t rights[RIGHTS_HANDLES] = {
		[RIGHTS_SLICE_READ] = ERX_HR_READ, [RIGHTS_SLICE_MAP] = ERX_HR_MAP,
		[RIGHTS_PARENT_NO_CHILD] = ERX_HR_READ | ERX_HR_MAP, [RIGHTS_PARENT_NO_READ] = ERX_HR_CHILD | ERX_HR_MAP,
		[RIGHTS_PARENT] = ERX_HR_READ | ERX_HR_CHILD, [RIGHTS_OPEN] = ERX_HR_READ | ERX_HR_MAP,
		[RIGHTS_OPEN_SUPPLY] = ERX_HR_SUPPLY, [RIGHTS_RUN_NO_PHYS] = ERX_HR_READ | ERX_HR_WRITE | ERX_HR_MAP,
		[RIGHTS_RUN] = ERX_HR_PHYS,
	};
	const uint64_t before = erx_fiasco_vm_free_pages();
	uint64_t slice = 0, code = 0, open = 0, sealed = 0, run = 0, stage = 0, stage_addr = 0, table = 0, table_addr = 0;
	uint64_t space = 0, budget = ERX_CAP_NULL, held = ERX_CAP_NULL;
	int64_t status = INT64_MIN;
	bool passed = code_stage(&stage, &stage_addr) && erx_mem_create_paged(ERX_CAP_SELF, PAGE, ERX_MEM_CODE, &code) == ERX_OK &&
	    erx_mem_supply(code, 0, stage, 0, CODE_BYTES) == ERX_OK && erx_mem_seal(code) == ERX_OK &&
	    erx_mem_create_paged(ERX_CAP_SELF, PAGE, 0, &open) == ERX_OK && erx_mem_create_paged(ERX_CAP_SELF, PAGE, 0, &sealed) == ERX_OK &&
	    erx_mem_create_contiguous(ERX_CAP_SELF, 0, PAGE, 0, &run) == ERX_OK &&
	    erx_image_slice(ERX_CAP_SELF, 0, program_entry, 1, &slice) == ERX_OK && copy_object(PAGE, &table, &table_addr) &&
	    task_make(&space, SHARED_ADDR, 1) && task_budget(space, ERX_HR_SPACES, &budget, &held);
	const uint64_t objects[RIGHTS_HANDLES] = { slice, slice, code, code, code, open, sealed, run, run };

	/* In rounds of at most ERX_MSG_CAPS items, the most one pass takes. */
	for (size_t first = 0; passed && first < RIGHTS_HANDLES; first += ERX_MSG_CAPS) {
		const size_t count = RIGHTS_HANDLES - first < ERX_MSG_CAPS ? RIGHTS_HANDLES - first : ERX_MSG_CAPS;

		for (size_t item = 0; item < count; item++)
			item_put(item, objects[first + item], rights[first + item], false);
		passed = erx_cap_pass(ERX_CAP_SELF, space, count) == ERX_OK;
		for (size_t item = 0; passed && item < count; item++) {
			passed = item_passed(item, rights[first + item]);
			((volatile uint64_t *)(uintptr_t)table_addr)[first + item] = item_word(item, 1);
		}
	}
	passed = passed && erx_vm_map(space, SHARED_ADDR, PAGE, table, 0, ERX_PROT_R) == ERX_OK;
	if (passed)
		status = task_finish(space, MODE_RIGHTS, held);
	else if (space != 0)
		task_drop(space);
	say_count("call_rights_missed", (uint64_t)status);
	passed = passed && status == 0 && erx_mem_supply(open, 0, stage, 0, CODE_BYTES) == ERX_OK &&
	    erx_mem_supply(sealed, 0, stage, 0, CODE_BYTES) == ERX_ERIGHTS;
	if (table_addr != 0)
		passed = erx_vm_release(ERX_CAP_SELF, table_addr, PAGE) == ERX_OK && passed;
	if (stage_addr != 0)
		passed = erx_vm_release(ERX_CAP_SELF, stage_addr, PAGE) == ERX_OK && passed;
	passed = (stage == 0 || handle_close(stage) == ERX_OK) && (code == 0 || handle_close(code) == ERX_OK) &&
	    (open == 0 || handle_close(open) == ERX_OK) && (sealed == 0 || handle_close(sealed) == ERX_OK) &&
	    (run == 0 || handle_close(run) == ERX_OK) && (slice == 0 || handle_close(slice) == ERX_OK) &&
	    (table == 0 || handle_close(table) == ERX_OK) && (budget == ERX_CAP_NULL || handle_close(budget) == ERX_OK) &&
	    passed;
	say_case("call_rights", passed && erx_fiasco_vm_free_pages() == before);
}

/*
 * A child of a two-page sealed object from its second page: it reads that page's bytes,
 * eight bytes in, and not the first page's, which holds the same bytes at its start.
 */
static void
case_child_offset(void)
{
	const uint64_t before = erx_fiasco_vm_free_pages();
	uint64_t wide = 0, child = 0, stage = 0, stage_addr = 0, addr = 0;
	bool passed = code_stage(&stage, &stage_addr) && erx_mem_create_paged(ERX_CAP_SELF, 2 * PAGE, 0, &wide) == ERX_OK &&
	    erx_mem_supply(wide, 0, stage, 0, CODE_BYTES) == ERX_OK &&
	    erx_mem_supply(wide, PAGE + 8, stage, 0, CODE_BYTES) == ERX_OK && erx_mem_seal(wide) == ERX_OK &&
	    erx_mem_child(wide, ERX_CAP_SELF, PAGE, PAGE, &child) == ERX_OK &&
	    erx_vm_reserve(ERX_CAP_SELF, 0, PAGE, 0, &addr) == ERX_OK &&
	    erx_vm_map(ERX_CAP_SELF, addr, PAGE, child, 0, ERX_PROT_R) == ERX_OK;

	passed = passed && copy_word(addr + 8) == copy_word(stage_addr) && copy_word(addr) == 0;
	if (addr != 0)
		passed = erx_vm_release(ERX_CAP_SELF, addr, PAGE) == ERX_OK && passed;
	if (stage_addr != 0)
		passed = erx_vm_release(ERX_CAP_SELF, stage_addr, PAGE) == ERX_OK && passed;
	passed = (stage == 0 || handle_close(stage) == ERX_OK) && (wide == 0 || handle_close(wide) == ERX_OK) &&
	    (child == 0 || handle_close(child) == ERX_OK) && passed;
	say_case("child_offset", passed && erx_fiasco_vm_free_pages() == before);
}

/*
 * The root's own tables, and the service's rows for the first WARM_TASKS task indices,
 * as many as one case holds at once (case_created), take their pages here, so no case
 * counts them against its pool.
 */
static void
warm_up(void)
{
	uint64_t mem, addr, gate, label, tasks[WARM_TASKS] = { 0 };

	for (size_t made = 0; made < WARM_TASKS; made++) {
		if (erx_fiasco_launch_make(program_entry, 0, &tasks[made], &program_pc) != ERX_OK) {
			say("erx: space: warm-up refused\n");
			break;
		}
	}
	for (size_t made = WARM_TASKS; made > 0; made--)
		if (tasks[made - 1] != 0)
			task_drop(tasks[made - 1]);

	if (erx_mem_create(ERX_CAP_SELF, PAGE, 0, &mem) != ERX_OK || erx_vm_reserve(ERX_CAP_SELF, 0, PAGE, 0, &addr) != ERX_OK ||
	    erx_vm_map(ERX_CAP_SELF, addr, PAGE, mem, 0, ERX_PROT_RW) != ERX_OK ||
	    erx_vm_release(ERX_CAP_SELF, addr, PAGE) != ERX_OK || handle_close(mem) != ERX_OK)
		say("erx: space: warm-up refused\n");
	/* The gate table, and the list of waiting threads up to the root's first thread. */
	if (erx_gate_create(ERX_CAP_SELF, &gate) != ERX_OK || erx_gate_bind(gate, ERX_CAP_SELF_THREAD, 0) != ERX_OK ||
	    erx_ipc_wait(erx_fiasco_clock_ns() + SHORT_NS, &tag, &label) != ERX_ETIMEDOUT || handle_close(gate) != ERX_OK)
		say("erx: space: warm-up refused\n");
}

/* Sets wall time to wall_ns from now on, through the offset the setter takes. */
static bool
set_wall(uint64_t wall_ns)
{
	return (erx_time_set_offset((erx_cap_t){ .raw = erx_fiasco_time_object() },
	    wall_ns - erx_time_monotonic_ns()) == ERX_OK);
}

/* The setter stores offset_ns exactly, as erx_time_offset reads it back. */
static bool
set_exact(uint64_t offset_ns)
{
	int64_t offset;
	bool cold;

	return (erx_time_set_offset((erx_cap_t){ .raw = erx_fiasco_time_object() }, offset_ns) == ERX_OK &&
	    erx_time_offset(&offset, &cold) && !cold && (uint64_t)offset == offset_ns);
}

/* An offset past the range is refused and leaves the page's offset as it was. */
static bool
set_refused(uint64_t offset_ns, uint64_t kept_ns)
{
	int64_t offset;
	bool cold;

	return (erx_time_set_offset((erx_cap_t){ .raw = erx_fiasco_time_object() }, offset_ns) == ERX_EINVAL &&
	    erx_time_offset(&offset, &cold) && (uint64_t)offset == kept_ns);
}

/*
 * A task reads the wall clock the root set before the task was made, raises its signal,
 * and then sees the root move it: the task reads the root's one page, not a copy. Then
 * the setter's range: 0 and time_offset_max are stored exactly, one past it and -1 are
 * refused (docs/design-time.md, "Verification and testing").
 */
static void
case_time(void)
{
	uint64_t signal, signal_addr, space, deadline;
	int64_t status = INT64_MIN;
	bool passed = set_wall(TIME_FIRST_NS) && erx_mem_create(ERX_CAP_SELF, PAGE, 0, &signal) == ERX_OK &&
	    erx_vm_reserve(ERX_CAP_SELF, 0, PAGE, 0, &signal_addr) == ERX_OK &&
	    erx_vm_map(ERX_CAP_SELF, signal_addr, PAGE, signal, 0, ERX_PROT_RW) == ERX_OK && task_make(&space, SIGNAL_ADDR, 1) &&
	    erx_vm_map(space, SIGNAL_ADDR, PAGE, signal, 0, ERX_PROT_RW) == ERX_OK &&
	    erx_fiasco_launch_start(space, program_pc, MODE_TIME) == ERX_OK;
	const bool started = passed;

	/* A task that fails its first read never signals, and its join still shows why. */
	deadline = erx_fiasco_clock_ns() + WAIT_NS;
	while (passed && atomic_load_explicit((_Atomic uint64_t *)(uintptr_t)signal_addr, memory_order_acquire) == 0 &&
	    erx_fiasco_task_join_until(space, erx_fiasco_clock_ns() + SHORT_NS, &status) == ERX_ETIMEDOUT)
		passed = erx_fiasco_clock_ns() < deadline;
	passed = passed && status == INT64_MIN && set_wall(TIME_SECOND_NS);
	if (started && status == INT64_MIN)
		(void)erx_fiasco_task_join_until(space, erx_fiasco_clock_ns() + WAIT_NS, &status);
	say_count("time_status", (uint64_t)status);
	passed = passed && status == 0 && set_exact(0) && set_exact(ERX_TIME_OFFSET_MAX) &&
	    set_refused(ERX_TIME_OFFSET_MAX + 1, ERX_TIME_OFFSET_MAX) && set_refused(UINT64_MAX, ERX_TIME_OFFSET_MAX) &&
	    set_wall(TIME_SECOND_NS) && erx_vm_release(ERX_CAP_SELF, signal_addr, PAGE) == ERX_OK &&
	    handle_close(signal) == ERX_OK;
	say_case("time", passed);
}

/*
 * The wall clock (docs/design-fiasco.md, "The release's cases"): the root's handle to the
 * time page holds WRITE, which no other holder has. The root passes a task a copy without
 * it, and a memory object of the root's with it; the task's own requests to the service,
 * through either or through a value that names no entry, are refused, as are its writable
 * map of the page and its copy into it (MODE_CLOCK), and the page keeps the root's offset,
 * its multiplier, which a zeroed page would clear, and the setter's sequence.
 */
static void
case_clock(void)
{
	const uint32_t reader = ERX_HR_READ | ERX_HR_MAP, writer = reader | ERX_HR_WRITE;
	uint64_t other = ERX_CAP_NULL, task = 0, time_held, other_held;
	const erx_time_page_t *const page = erx_time_page();
	uint64_t mult, seq;
	int64_t status = INT64_MIN, offset = 0;
	bool cold = true;
	bool passed = set_exact(CLOCK_HELD_NS) && erx_mem_create(ERX_CAP_SELF, PAGE, 0, &other) == ERX_OK &&
	    task_make(&task, SHARED_ADDR, SHARED_PAGES);

	item_put(0, erx_fiasco_time_object(), reader, false);
	item_put(1, other, writer, false);
	mult = atomic_load_explicit(&page->mult, memory_order_acquire);
	seq = atomic_load_explicit(&page->seq, memory_order_acquire);
	passed = passed && erx_cap_pass(ERX_CAP_SELF, task, 2) == ERX_OK && item_passed(0, reader) && item_passed(1, writer);
	time_held = item_word(0, 1);
	other_held = item_word(1, 1);
	/* The task's first entries are young, so both values fit the argument's fields. */
	passed = passed && time_held >> (CLOCK_OTHER_SHIFT - SLOT_SHIFT) == 0 && other_held >> (64 - CLOCK_OTHER_SHIFT) == 0;
	if (task != 0 && passed)
		status = task_finish(task, MODE_CLOCK | time_held << SLOT_SHIFT | other_held << CLOCK_OTHER_SHIFT, ERX_CAP_NULL);
	else if (task != 0)
		task_drop(task);
	say_count("clock_status", (uint64_t)status);
	passed = passed && status == 0 && erx_time_offset(&offset, &cold) && !cold && (uint64_t)offset == CLOCK_HELD_NS &&
	    atomic_load_explicit(&page->mult, memory_order_acquire) == mult &&
	    atomic_load_explicit(&page->seq, memory_order_acquire) == seq;
	passed = (other == ERX_CAP_NULL || handle_close(other) == ERX_OK) && passed;
	say_case("clock", passed);
}

/*
 * Rights only shrink (docs/design-fiasco.md, "Rights" and "The release's cases"): the
 * root passes a task the time page handle READ, MAP and DUP, without WRITE, and the slice
 * its child loads from READ and MAP (the image map needs MAP). The task asks for WRITE
 * again, by a duplicate and by a pass into a child it creates (MODE_SHRINK in program.c).
 * Neither copy holds WRITE, so the setter refuses the task and its child, and the page
 * keeps the root's offset.
 */
static void
case_rights_shrink(void)
{
	const uint32_t read = ERX_HR_READ | ERX_HR_MAP;
	uint64_t slice = ERX_CAP_NULL, task = 0, budget = ERX_CAP_NULL, held = ERX_CAP_NULL, time_held, slice_held;
	int64_t status = INT64_MIN, offset = 0;
	bool cold = true;
	bool passed = set_exact(CLOCK_HELD_NS) && erx_image_slice(ERX_CAP_SELF, 0, program_entry, 1, &slice) == ERX_OK &&
	    task_make(&task, SHARED_ADDR, SHARED_PAGES) && task_budget(task, ERX_HR_SPACES, &budget, &held);

	item_put(0, erx_fiasco_time_object(), read | ERX_HR_DUP, false);
	item_put(1, slice, read, false);
	passed = passed && erx_cap_pass(ERX_CAP_SELF, task, 2) == ERX_OK && item_passed(0, read | ERX_HR_DUP);
	time_held = item_word(0, 1);
	slice_held = item_word(1, 1);
	/* The task's first entries are young, so both values fit the argument's fields. */
	passed = passed && time_held >> (SHRINK_SLICE_SHIFT - SLOT_SHIFT) == 0 &&
	    slice_held >> (SHRINK_SLICE_SHIFT - SLOT_SHIFT) == 0;
	if (task != 0 && passed)
		status = task_finish(task, MODE_SHRINK | time_held << SLOT_SHIFT | slice_held << SHRINK_SLICE_SHIFT, held);
	else if (task != 0)
		task_drop(task);
	say_count("rights_shrink_status", (uint64_t)status);
	passed = passed && status == 0 && erx_time_offset(&offset, &cold) && !cold && (uint64_t)offset == CLOCK_HELD_NS;
	passed = (slice == ERX_CAP_NULL || handle_close(slice) == ERX_OK) && (budget == ERX_CAP_NULL || handle_close(budget) == ERX_OK) &&
	    passed;
	say_case("rights_shrink", passed);
}

/*
 * A carve keeps only the parent entry's rights (docs/design-fiasco.md, "Rights"): the
 * root carves a budget from its own and passes it to a task twice, once without CARVE
 * and once without SPACES; the task's carve through the first is refused and its carve
 * through the second holds no SPACES (MODE_CARVE in program.c).
 */
static void
case_carve(void)
{
	const uint32_t no_carve = ERX_HR_ALLOC | ERX_HR_SPACES | ERX_HR_INSPECT;
	const uint32_t no_spaces = ERX_HR_ALLOC | ERX_HR_CARVE | ERX_HR_INSPECT;
	const uint64_t before = erx_fiasco_vm_free_pages();
	uint64_t budget = ERX_CAP_NULL, task = 0, carve_held, spaces_held;
	int64_t status = INT64_MIN;
	bool passed = erx_budget_create(ERX_CAP_SELF, ERX_BUDGET_WALL, 4, 4, &budget) == ERX_OK &&
	    task_make(&task, SHARED_ADDR, SHARED_PAGES);

	item_put(0, budget, no_carve, false);
	item_put(1, budget, no_spaces, false);
	passed = passed && erx_cap_pass(ERX_CAP_SELF, task, 2) == ERX_OK && item_typed(0, ERX_K_BUDGET, no_carve) &&
	    item_typed(1, ERX_K_BUDGET, no_spaces);
	carve_held = item_word(0, 1);
	spaces_held = item_word(1, 1);
	/* The task's first entries are young, so both values fit the argument's fields. */
	passed = passed && carve_held >> (CARVE_NO_SPACES_SHIFT - SLOT_SHIFT) == 0 &&
	    spaces_held >> (CARVE_NO_SPACES_SHIFT - SLOT_SHIFT) == 0;
	if (task != 0 && passed)
		status = task_finish(task, MODE_CARVE | carve_held << SLOT_SHIFT | spaces_held << CARVE_NO_SPACES_SHIFT, ERX_CAP_NULL);
	else if (task != 0)
		task_drop(task);
	say_count("carve_status", (uint64_t)status);
	passed = passed && status == 0;
	passed = (budget == ERX_CAP_NULL || handle_close(budget) == ERX_OK) && passed;
	say_case("carve", passed && erx_fiasco_vm_free_pages() == before);
}

/* A task of the image entry, its records going to gate under label, started with argument. */
static bool
image_task_start(uint32_t entry, uint64_t budget, uint64_t gate, uint64_t label, uint64_t argument, uint64_t *space)
{
	uint64_t pc;

	if (erx_space_create(budget, ERX_CAP_SELF, gate, label, 0, TASK_CAP_LIMIT, space) != ERX_OK)
		return (false);
	if (erx_image_map(*space, 0, entry, &pc) == ERX_OK && pc == program_pc &&
	    erx_fiasco_launch_start(*space, pc, argument) == ERX_OK)
		return (true);
	task_drop(*space);
	return (false);
}

/*
 * Starts a task of the image entry under budget and waits for its status. Its records go
 * to a gate nobody serves, which goes once the task has ended.
 */
static int64_t
image_task_run(uint32_t entry, uint64_t budget, uint64_t argument)
{
	uint64_t gate, space;
	int64_t status = INT64_MIN;

	if (erx_gate_create(ERX_CAP_SELF, &gate) != ERX_OK)
		return (INT64_MIN);
	if (!image_task_start(entry, budget, gate, 0, argument, &space) ||
	    erx_fiasco_task_join_until(space, erx_fiasco_clock_ns() + WAIT_NS, &status) != ERX_OK)
		status = INT64_MIN;
	if (erx_object_destroy(gate) != ERX_OK)
		status = INT64_MIN;
	return (status);
}

/*
 * The program packed as an image entry (docs/design-fiasco.md, "The call table",
 * erx_image_map): every task that runs it maps its code and read-only data from the
 * archive's own pages, through one slice the root makes at its start and charges to
 * itself, and copies only its writable data.
 *
 * The first map is in a space under a budget of its own, which the case destroys once
 * that task has ended; every later task still runs, so nothing the first map made the
 * slice code with ended with that budget.
 * A map of the image entry copies only the program's writable file bytes, as the same
 * program's program entry does (case_program_shared). Each task finds the program's writable word
 * as linked, though the task before it wrote it. A task that writes its own code faults
 * at its gate, and the tasks before and after it read the same word there.
 */
static void
case_image_shared(uint32_t entry)
{
	const uint64_t data = PROGRAM_DATA_BYTES;
	uint64_t budget, quiet = ERX_CAP_NULL, image_space, gate, writer, label, steady, copied;
	int64_t status = INT64_MIN, code_before, code_after;
	erx_fault_t record;
	bool passed = erx_budget_create(ERX_CAP_SELF, ERX_BUDGET_WALL, 64, 64, &budget) == ERX_OK &&
	    image_task_run(entry, budget, MODE_DATA) == 0 && erx_object_destroy(budget) == ERX_OK &&
	    erx_gate_create(ERX_CAP_SELF, &quiet) == ERX_OK;

	steady = erx_fiasco_vm_free_pages();
	copied = erx_fiasco_test_image_copied();
	passed = passed && image_task_start(entry, ERX_CAP_SELF, quiet, 0, MODE_DATA, &image_space);
	copied = erx_fiasco_test_image_copied() - copied;
	passed = passed && erx_fiasco_task_join_until(image_space, erx_fiasco_clock_ns() + WAIT_NS, &status) == ERX_OK &&
	    status == 0;
	say_count("image_copied_bytes", copied);
	passed = passed && data != 0 && copied == data && image_task_run(entry, ERX_CAP_SELF, MODE_DATA) == 0;

	code_before = passed ? image_task_run(entry, ERX_CAP_SELF, MODE_CODE_READ) : INT64_MIN;
	passed = passed && code_before != INT64_MIN && code_before != 0 &&
	    erx_gate_create(ERX_CAP_SELF, &gate) == ERX_OK && erx_gate_bind(gate, ERX_CAP_SELF_THREAD, 0) == ERX_OK &&
	    image_task_start(entry, ERX_CAP_SELF, gate, IMAGE_LABEL, MODE_CODE_WRITE, &writer) &&
	    record_wait(erx_fiasco_clock_ns() + WAIT_NS, &record, &label) && label == IMAGE_LABEL &&
	    record.kind == ERX_FAULT_MEMORY && record.space != ERX_FIASCO_TASK_ROOT &&
	    erx_space_stop(writer, IMAGE_STATUS) == ERX_OK &&
	    record_wait(erx_fiasco_clock_ns() + WAIT_NS, &record, &label) &&
	    exit_record_is(&record, IMAGE_LABEL, label, IMAGE_STATUS) &&
	    erx_fiasco_task_join_until(writer, erx_fiasco_clock_ns() + WAIT_NS, &status) == ERX_OK &&
	    status == IMAGE_STATUS && erx_object_destroy(gate) == ERX_OK;
	code_after = passed ? image_task_run(entry, ERX_CAP_SELF, MODE_CODE_READ) : INT64_MIN;
	passed = passed && code_after == code_before && erx_fiasco_vm_free_pages() == steady;
	if (quiet != ERX_CAP_NULL)
		passed = erx_object_destroy(quiet) == ERX_OK && passed;
	say_case("image_shared", passed);
}

/*
 * A start of a program entry copies only its writable segment's file bytes
 * (docs/design-fiasco.md, "The call table", erx_image_map): task.ld lays its code and
 * read-only data out on pages of their own, so they map from the entry's slice, and the
 * service's copy counter (erx_fiasco_test_image_copied) moves across one launch by the
 * file bytes of the plan's writable segments alone.
 */
static void
case_program_shared(void)
{
	const uint64_t data = PROGRAM_DATA_BYTES;
	uint64_t copied = erx_fiasco_test_image_copied(), space;
	bool passed = erx_fiasco_launch_make(program_entry, 0, &space, &program_pc) == ERX_OK;

	copied = erx_fiasco_test_image_copied() - copied;
	if (passed)
		task_drop(space);
	say_count("program_copied_bytes", copied);
	say_count("program_data_bytes", data);
	say_case("program_shared", passed && data != 0 && copied == data);
}

/*
 * A program entry whose file no longer matches its hash maps into no space: every map of a
 * program entry, a copy included, takes the file's verdict first, ERX_ECORRUPT when it
 * is refused, and copies nothing.
 */
static void
case_program_verdict(uint32_t entry)
{
	uint64_t gate, space, pc, copied = erx_fiasco_test_image_copied();
	int status = ERX_OK;
	bool passed = erx_gate_create(ERX_CAP_SELF, &gate) == ERX_OK;

	if (passed && erx_space_create(ERX_CAP_SELF, ERX_CAP_SELF, gate, 0, 0, TASK_CAP_LIMIT, &space) == ERX_OK) {
		status = erx_image_map(space, 0, entry, &pc);
		task_drop(space);
	}
	passed = passed && erx_object_destroy(gate) == ERX_OK;
	say_case("program_verdict", passed && status == ERX_ECORRUPT && erx_fiasco_test_image_copied() == copied);
}

void
erx_fiasco_root_main(void)
{
	erx_boot_handoff_view_t handoff;
	static erx_pack_accepted_t root_accepted;
	const erx_pack_view_t *const pack = erx_pack_accepted_view(&root_accepted);
	const char *reason = erx_fiasco_root_open(&handoff, &root_accepted, NULL);
	uint32_t release_first = 0, image_entry = 0, corrupt_entry = 0;

	if (reason == NULL)
		reason = erx_fiasco_root_up((const void *)(uintptr_t)handoff.image.start, (size_t)handoff.image.size, 0,
		    NULL, erx_entropy_rule(&handoff), NULL);
	if (reason != NULL) {
		say(reason);
		erx_fiasco_end(ERX_FIASCO_END_ASKED_OFF, NULL);
	}
	say_case("program_found", erx_fiasco_launcher_find(pack, PROGRAM, &program_entry) == ERX_OK);
	warm_up();
	case_between_tasks();
	case_bounds();
	case_revoke();
	case_slice_revoke();
	case_gate_refusals();
	case_gate_queue();
	case_windows_root();
	case_gate_root_close();
	case_gate_notice();
	case_gate_empty();
	case_gate_held();
	case_gate_deadline();
	case_gate_ends();
	case_created();
	case_space_refusals();
	case_released();
	case_stop_steps();
	case_first_thread();
	case_first_thread_entry();
	case_budget_calls();
	case_budget_destroy();
	case_dispatcher_bound();
	case_groups();
	case_thread_binds();
	case_passing();
	case_time();
	case_clock();
	case_rights_shrink();
	case_carve();
	case_budget_held();
	case_doorbells();
	case_made();
	case_gate_calls();
	case_typed_items();
	if (erx_fiasco_launcher_find(pack, RELEASE_FIRST_PATH, &release_first) != ERX_OK)
		say("erx: space: no domain release\n");
	case_slices(release_first);
	case_copy(release_first);
	case_code_objects();
	case_supply_bounds();
	case_child_objects();
	case_call_rights();
	case_child_offset();
	if (erx_fiasco_launcher_find(pack, IMAGE_PROGRAM, &image_entry) != ERX_OK)
		say("erx: space: no image program\n");
	case_image_shared(image_entry);
	case_program_shared();
	if (erx_fiasco_launcher_find(pack, CORRUPT_PROGRAM, &corrupt_entry) != ERX_OK)
		say("erx: space: no corrupt program\n");
	case_program_verdict(corrupt_entry);
	say("erx: space: done\n");
	(void)erx_machine_end(0, ERX_END_OFF);
	erx_fiasco_sleep_forever();
}

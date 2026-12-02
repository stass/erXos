/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The system-call fuzz campaign's stand-in root (docs/design-fiasco.md, "The system-call
 * fuzz campaign"), on a release build of the kernel. The command line's first erx.arg
 * word is the run's seed, sixteen lowercase hexadecimal digits, and its second the number
 * of rounds. Each round the root launches a neighbour task, then fuzz tasks one after
 * another until the round's end, each a task of its own made as the domain library makes
 * a domain's, with a fault gate of the root's and the run's page mapped in; a fuzz task
 * runs until a fault or an exit of its own, or until its deadline, when the root stops it,
 * and the next one carries on after the call the last had in flight. Then the neighbour's
 * status says whether the root's service still answered it. Every round prints one line,
 * and the run ends with each operation's reach and the verdict.
 *
 * Lines (tools/lib/erx/native_syscall_fuzz.rb reads them):
 *	erx: sysfuzz: seed S rounds R
 *	erx: sysfuzz: round N next I tasks T faults F exits E stops P refused Q neighbour ok|FAILED STATUS
 *	erx: sysfuzz: reach SURFACE OP COUNT
 *	erx: sysfuzz: verdict complete | verdict missing SURFACE OP
 *	erx: sysfuzz: done
 */

#include <stdatomic.h>
#include <stdbool.h>
#include <stdint.h>

#include "erx/abi.h"
#include "erx/core/boot_args.h"
#include "erx/pack.h"
#include "liberx/backend/api.h"
#include "liberx/backend/fiasco/console.h"
#include "liberx/backend/fiasco/launcher.h"
#include "liberx/backend/fiasco/log.h"
#include "liberx/backend/fiasco/root_open.h"
#include "liberx/backend/fiasco/service.h"
#include "liberx/backend/fiasco/thread.h"
#include "test/guest/syscall_fuzz/gen.h"
#include "test/guest/syscall_fuzz/ops.h"
#include "test/guest/syscall_fuzz/share.h"

#define MS_NS		UINT64_C(1000000)
/* How long past the round's end the root waits for the neighbour's exit. */
#define NEIGHBOUR_SLACK_NS	(2000u * MS_NS)
/* The status the root stops a task with. */
#define STATUS_STOPPED	77
#define SEED_DIGITS	16u
#define ROUNDS_MAX	UINT64_C(1000000)

void erx_fiasco_root_main(void);

static uint32_t program_entry;
static uint64_t run_seed, run_rounds;
static volatile sysfuzz_page_t *page;
static uint64_t page_mem;
static erx_sysfuzz_reach_t reach;
static erx_msgtag_t tag;

static void
say(const char *text)
{
	size_t length = 0;

	while (text[length] != '\0')
		length++;
	erx_fiasco_console_write(text, length);
}

static void
say_number(uint64_t value)
{
	char digits[20];
	size_t used = 0;

	do {
		digits[used++] = (char)('0' + value % 10);
		value /= 10;
	} while (value != 0);
	while (used > 0) {
		const char one[2] = { digits[--used], '\0' };

		say(one);
	}
}

static void
say_hex(uint64_t value)
{
	static const char digits[] = "0123456789abcdef";
	char text[SEED_DIGITS + 1];

	for (uint32_t digit = 0; digit < SEED_DIGITS; digit++)
		text[digit] = digits[(value >> (60 - 4 * digit)) & 0xf];
	text[SEED_DIGITS] = '\0';
	say(text);
}

/* Ends the run with the reason; the runner reads the line as the run's failure. */
static void
stop_run(const char *reason)
{
	say("erx: sysfuzz: stopped: ");
	say(reason);
	say("\n");
	(void)erx_machine_end(0, ERX_END_OFF);
	erx_fiasco_sleep_forever();
}

/* A word of digits in base 16 or 10, no longer than max_digits, into *value. */
static bool
word_number(const char *word, size_t length, uint32_t base, size_t max_digits, uint64_t *value)
{
	uint64_t number = 0;

	if (length == 0 || length > max_digits)
		return (false);
	for (size_t at = 0; at < length; at++) {
		const char c = word[at];
		uint32_t digit;

		if (c >= '0' && c <= '9')
			digit = (uint32_t)(c - '0');
		else if (base == 16 && c >= 'a' && c <= 'f')
			digit = (uint32_t)(c - 'a' + 10);
		else
			return (false);
		number = number * base + digit;
	}
	*value = number;
	return (true);
}

/* The seed and the rounds from the first two erx.arg words. */
static bool
read_arguments(const erx_boot_handoff_view_t *handoff)
{
	erx_boot_args_t args;
	const char *word;
	size_t cursor = 0, length;

	return (erx_boot_args_parse(handoff->bootargs, handoff->bootargs_len, &args) &&
	    erx_boot_args_next_arg(handoff->bootargs, handoff->bootargs_len, &cursor, &word, &length) &&
	    length == SEED_DIGITS && word_number(word, length, 16, SEED_DIGITS, &run_seed) &&
	    erx_boot_args_next_arg(handoff->bootargs, handoff->bootargs_len, &cursor, &word, &length) &&
	    word_number(word, length, 10, 7, &run_rounds) && run_rounds >= 1 && run_rounds <= ROUNDS_MAX);
}

/* The run's page: one page of memory, mapped in the root's own space too. */
static bool
page_make(void)
{
	uint64_t addr;

	if (erx_mem_create(0, ERX_PAGE_SIZE, 0, &page_mem) != ERX_OK ||
	    erx_vm_reserve(ERX_CAP_SELF, 0, ERX_PAGE_SIZE, 0, &addr) != ERX_OK ||
	    erx_vm_map(ERX_CAP_SELF, addr, ERX_PAGE_SIZE, page_mem, 0, ERX_PROT_RW) != ERX_OK)
		return (false);
	page = (volatile sysfuzz_page_t *)(uintptr_t)addr;
	return (true);
}

/* How a fuzz task ended. */
typedef enum {
	ENDED_FAULT,
	ENDED_EXIT,
	ENDED_STOP,
	ENDED_REFUSED,		/* it never started */
} ended_t;

/* The next record at the root's fault gate for the task under label, or false at the deadline. */
static bool
record_wait(uint64_t label, uint64_t deadline, erx_fault_t *record)
{
	const erx_utcb_t *const utcb = erx_utcb_self();
	uint64_t words[sizeof(*record) / sizeof(uint64_t)], got;

	for (;;) {
		const int status = erx_ipc_wait(deadline, &tag, &got);

		if (status == ERX_ETIMEDOUT)
			return (false);
		if (status != ERX_OK)
			stop_run("the fault gate's wait refused");
		if (got != label || erx_msgtag_raw_words_get(tag.raw) != sizeof(words) / sizeof(words[0]))
			continue;
		for (size_t word = 0; word < sizeof(words) / sizeof(words[0]); word++)
			words[word] = atomic_load_explicit(&utcb->mr[word], memory_order_relaxed);
		__builtin_memcpy(record, words, sizeof(words));
		return (true);
	}
}

/*
 * One fuzz task, from its first call at *next to its end; *next is then the call after
 * the one it had in flight. Its counts join the run's. A call in flight when the task
 * ended is not counted: its thread may have faulted before the call was made.
 */
static ended_t
fuzz_task(uint64_t gate, uint64_t label, uint64_t *next, uint64_t round_end)
{
	const uint64_t first = *next;
	uint64_t space = 0, addr, pc, deadline;
	int64_t status;
	erx_fault_t record;
	ended_t ended;
	sysfuzz_pending_t pending;

	__builtin_memset((void *)(uintptr_t)page, 0, sizeof(*page));
	page->seed = run_seed;
	page->first = first;
	page->thread = 0;
	page->pending.index = first;
	page->pending.surface = ERX_SYSFUZZ_SURFACES;
	if (erx_space_create(0, ERX_CAP_SELF, gate, label, 0, erx_space_cap_limit_max(), &space) != ERX_OK)
		return (ENDED_REFUSED);
	if (erx_vm_reserve(space, 0, ERX_PAGE_SIZE, 0, &addr) != ERX_OK ||
	    erx_vm_map(space, addr, ERX_PAGE_SIZE, page_mem, 0, ERX_PROT_RW) != ERX_OK ||
	    erx_image_map(space, 0, program_entry, &pc) != ERX_OK) {
		(void)erx_space_stop(space, STATUS_STOPPED);
		(void)erx_fiasco_task_join(space, &status);
		return (ENDED_REFUSED);
	}
	/* A refused start stops and joins the task itself. */
	if (erx_fiasco_launch_start(space, pc, addr) != ERX_OK)
		return (ENDED_REFUSED);
	deadline = erx_fiasco_clock_ns() + SYSFUZZ_TASK_MS * MS_NS;
	if (deadline > round_end)
		deadline = round_end;
	if (!record_wait(label, deadline, &record))
		ended = ENDED_STOP;
	else
		ended = record.kind == ERX_FAULT_EXIT ? ENDED_EXIT : ENDED_FAULT;
	(void)erx_space_stop(space, STATUS_STOPPED);
	if (erx_fiasco_task_join(space, &status) != ERX_OK)
		stop_run("a fuzz task's join refused");

	/* The page is the task's to write: every count and index from it is bounded here. */
	pending = page->pending;
	for (uint32_t surface = 0; surface < ERX_SYSFUZZ_SURFACES; surface++)
		for (uint32_t op = 0; op < ERX_SYSFUZZ_OPS_MAX; op++)
			reach.count[surface][op] += page->reach.count[surface][op];
	*next = pending.surface < ERX_SYSFUZZ_SURFACES && pending.index >= first && pending.index < UINT64_MAX ?
	    pending.index + 1 : first + 1;
	return (ended);
}

/* Each operation's reach, over ops.h's table, and the verdict. */
static void
report(void)
{
	erx_sysfuzz_limits_t limits = { .timeouts = 1, .labels = 1 };
	erx_sysfuzz_surface_t missing_surface;
	uint32_t missing_op;

	for (uint32_t surface = 0; surface < ERX_SYSFUZZ_SURFACES; surface++) {
		limits.surface[surface].ops = surface_ops[surface].count;
		for (uint32_t op = 0; op < surface_ops[surface].count; op++) {
			say("erx: sysfuzz: reach ");
			say(erx_sysfuzz_surface_name((erx_sysfuzz_surface_t)surface));
			say(" ");
			say_number(op);
			say(" ");
			say_number(reach.count[surface][op]);
			say("\n");
		}
	}
	if (erx_sysfuzz_reach_complete(&reach, &limits, &missing_surface, &missing_op)) {
		say("erx: sysfuzz: verdict complete\n");
	} else {
		say("erx: sysfuzz: verdict missing ");
		say(erx_sysfuzz_surface_name(missing_surface));
		say(" ");
		say_number(missing_op);
		say("\n");
	}
}

static void
round_run(uint64_t round, uint64_t gate, uint64_t *next, uint64_t *label)
{
	uint64_t neighbour_space, counts[4] = { 0 }, tasks = 0;
	const uint64_t round_end = erx_fiasco_clock_ns() + SYSFUZZ_ROUND_MS * MS_NS;
	int64_t status = INT64_MIN;
	bool answered;

	if (erx_fiasco_launch(program_entry, 0, SYSFUZZ_NEIGHBOUR, &neighbour_space) != ERX_OK)
		stop_run("the neighbour's launch refused");
	while (erx_fiasco_clock_ns() < round_end) {
		counts[fuzz_task(gate, ++*label, next, round_end)]++;
		tasks++;
	}
	answered = erx_fiasco_task_join_until(neighbour_space, round_end + NEIGHBOUR_SLACK_NS, &status) == ERX_OK;
	if (!answered) {
		(void)erx_space_stop(neighbour_space, STATUS_STOPPED);
		(void)erx_fiasco_task_join(neighbour_space, &status);
	}
	say("erx: sysfuzz: round ");
	say_number(round);
	say(" next ");
	say_number(*next);
	say(" tasks ");
	say_number(tasks);
	say(" faults ");
	say_number(counts[ENDED_FAULT]);
	say(" exits ");
	say_number(counts[ENDED_EXIT]);
	say(" stops ");
	say_number(counts[ENDED_STOP]);
	say(" refused ");
	say_number(counts[ENDED_REFUSED]);
	say(answered && status == 0 ? " neighbour ok 0\n" : " neighbour FAILED ");
	if (!(answered && status == 0)) {
		if (!answered)
			say("timeout\n");
		else if (status < 0)
			say("negative\n");
		else {
			say_number((uint64_t)status);
			say("\n");
		}
	}
}

void
erx_fiasco_root_main(void)
{
	erx_boot_handoff_view_t handoff;
	static erx_pack_accepted_t root_accepted;
	const erx_pack_view_t *const pack = erx_pack_accepted_view(&root_accepted);
	const char *reason = erx_fiasco_root_open(&handoff, &root_accepted, NULL);
	uint64_t gate, next = 0, label = 0;

	if (reason == NULL)
		reason = erx_fiasco_root_up((const void *)(uintptr_t)handoff.image.start, (size_t)handoff.image.size, 0, NULL, NULL);
	if (reason != NULL)
		stop_run(reason);
	if (!read_arguments(&handoff))
		stop_run("the command line names no seed and rounds");
	if (erx_fiasco_launcher_find(pack, SYSFUZZ_PROGRAM, &program_entry) != ERX_OK)
		stop_run("no program");
	if (!page_make())
		stop_run("the run's page refused");
	if (erx_gate_create(0, &gate) != ERX_OK || erx_gate_bind(gate, ERX_CAP_SELF_THREAD, 0) != ERX_OK)
		stop_run("the fault gate refused");
	say("erx: sysfuzz: seed ");
	say_hex(run_seed);
	say(" rounds ");
	say_number(run_rounds);
	say("\n");
	for (uint64_t round = 1; round <= run_rounds; round++)
		round_run(round, gate, &next, &label);
	report();
	say("erx: sysfuzz: done\n");
	(void)erx_machine_end(0, ERX_END_OFF);
	erx_fiasco_sleep_forever();
}

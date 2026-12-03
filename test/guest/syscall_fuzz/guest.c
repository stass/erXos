/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The system-call fuzz campaign's stand-in root (docs/design-fiasco.md, "The system-call
 * fuzz campaign"), on a release build of the kernel. The command line's erx.arg words are
 * the run's seed, sixteen lowercase hexadecimal digits, the number of rounds and the
 * number of threads of each fuzz task; a replay adds one word a thread, its list of calls
 * as runs of gen.c's indices, FIRST+COUNT joined by commas, which every round makes again.
 * A fuzz run's threads each carry on through every index from round to round. Each round
 * the root fills its canary, launches a
 * neighbour task, then fuzz tasks one after another until the round's end, each a task
 * of its own made as the domain library makes a domain's, with a fault gate of the
 * root's and the run's page mapped in. A fuzz task's threads make their calls at once;
 * it runs until a fault or an exit of its own, or until its deadline, when the root
 * stops it, and in the next one each thread carries on after the call it had in flight.
 * Then the neighbour's status says whether the root's service still answered it and
 * whether its canary was kept, and the root checks its own. After each task the root
 * also checks its service thread's UTCB past the message registers (utcb_canary_kept).
 * Every task prints one line, with each thread's calls and that check, every round one,
 * and the run ends with each operation's reach and the verdict.
 *
 * Lines (tools/lib/erx/native_syscall_fuzz.rb reads them):
 *	erx: sysfuzz: seed S rounds R threads T [replay]
 *	erx: sysfuzz: task K starts FIRST ... (one number a thread, before the task is made)
 *	erx: sysfuzz: task K ended fault|exit|stop|refused calls FIRST+COUNT ... (one pair a thread) utcb ok|CHANGED
 * FIRST and COUNT number calls in the thread's list, from 0 (share.h).
 *	erx: sysfuzz: round N neighbour ok 0|FAILED STATUS memory root ok|CHANGED neighbour ok|CHANGED|unknown
 *	erx: sysfuzz: reach SURFACE OP COUNT
 *	erx: sysfuzz: verdict complete | verdict missing SURFACE OP
 *	erx: sysfuzz: done
 */

#include <stdatomic.h>
#include <stdbool.h>
#include <stdint.h>

#include <l4/sys/utcb.h>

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

/*
 * The root's UTCB canary. Every fuzz task's gate is bound to the root's service thread
 * (service_task.c, task_objects_make), so a message whose items the kernel lets run past
 * the sender's message registers is written, in the service thread's UTCB, past its own:
 * over the buffer descriptor, the buffer registers and the thread control registers, and
 * on into the next slot of the root's kernel-given UTCB area. A tag counts words and
 * items in six bits each, and each item takes two words, so such a write ends at word
 * TAG_COUNT_MAX + 2 * (TAG_COUNT_MAX - 1): the next slot's word UTCB_NEXT_WORDS - 1. The
 * root fills the words of that span nothing else writes, the buffer registers from
 * UTCB_BR_FIRST (the kernel's page fault IPC rewrites the descriptor and those before it)
 * and the next slot's first UTCB_NEXT_WORDS, with the canary's words, and checks them
 * after each task. The descriptor, the buffer registers before UTCB_BR_FIRST and the
 * thread control registers stay unwatched. The service has the area's second slot
 * (service.c, service_start), so the next is its third, inside the area: the watchdog
 * thread's (watchdog_thread.c) in a root that starts one, unused in this root, which
 * starts none and must not.
 */
#define TAG_COUNT_MAX		63u
#define UTCB_WORDS		(L4_UTCB_OFFSET / sizeof(uint64_t))
#define UTCB_REACH_WORDS	(TAG_COUNT_MAX + 2u * (TAG_COUNT_MAX - 1u) + 1u)
#define UTCB_NEXT_WORDS		(UTCB_REACH_WORDS - UTCB_WORDS)
#define UTCB_BR_FIRST		2u
#define UTCB_BR_WORDS		(sizeof(l4_utcb_br_u((l4_utcb_t *)0)->br) / sizeof(uint64_t))
_Static_assert(UTCB_REACH_WORDS > UTCB_WORDS && UTCB_NEXT_WORDS < UTCB_WORDS, "a write runs into the next slot only");

void erx_fiasco_root_main(void);

static uint32_t program_entry;
static uint64_t run_seed, run_rounds, run_threads;
/* Each thread's list of calls: a fuzz run's one run of every index, or a replay's runs. */
static bool replaying;
static sysfuzz_run_t runs[SYSFUZZ_RUNS_MAX];
static uint32_t runs_used, runs_first[SYSFUZZ_THREADS_MAX], runs_of[SYSFUZZ_THREADS_MAX];
/* The number of calls in each thread's list. */
static uint64_t calls_of[SYSFUZZ_THREADS_MAX];
static volatile sysfuzz_page_t *page;
static uint64_t page_mem;
/* The root's canary, which nothing but the root maps. */
static volatile uint64_t *canary;
static erx_sysfuzz_reach_t reach;
/* The service thread's buffer registers and the next UTCB slot, as the root watches them. */
static volatile uint64_t *utcb_br, *utcb_next;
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

/*
 * One thread's list from a replay word, FIRST+COUNT runs joined by commas, into the
 * runs table after those taken; false on a word out of that grammar, a run past the
 * last index, a list past 2^64 - 1 calls or a full table.
 */
static bool
read_list(uint64_t thread, const char *word, size_t length)
{
	size_t at = 0;

	runs_first[thread] = runs_used;
	while (at < length) {
		size_t plus = at, end;
		sysfuzz_run_t run;

		while (plus < length && word[plus] != '+')
			plus++;
		end = plus;
		while (end < length && word[end] != ',')
			end++;
		if (plus == length || runs_used == SYSFUZZ_RUNS_MAX ||
		    !word_number(word + at, plus - at, 10, 19, &run.first) ||
		    !word_number(word + plus + 1, end - plus - 1, 10, 19, &run.count) ||
		    run.first + run.count < run.first || calls_of[thread] + run.count < calls_of[thread] ||
		    (end < length && end + 1 == length))
			return (false);
		runs[runs_used++] = run;
		calls_of[thread] += run.count;
		at = end + 1;
	}
	runs_of[thread] = runs_used - runs_first[thread];
	return (runs_of[thread] > 0);
}

/*
 * Each thread's list: a replay's words, one a thread and no more, or with none a fuzz
 * run's one run of every index for each thread.
 */
static bool
read_lists(const erx_boot_handoff_view_t *handoff, size_t cursor)
{
	const char *word;
	size_t length;

	replaying = erx_boot_args_next_arg(handoff->bootargs, handoff->bootargs_len, &cursor, &word, &length);
	for (uint64_t thread = 0; thread < run_threads; thread++) {
		if (!replaying) {
			runs_first[thread] = runs_used;
			runs_of[thread] = 1;
			runs[runs_used++] = (sysfuzz_run_t){ 0, UINT64_MAX };
			calls_of[thread] = UINT64_MAX;
		} else if ((thread > 0 && !erx_boot_args_next_arg(handoff->bootargs, handoff->bootargs_len, &cursor,
		    &word, &length)) || !read_list(thread, word, length)) {
			return (false);
		}
	}
	return (!replaying || !erx_boot_args_next_arg(handoff->bootargs, handoff->bootargs_len, &cursor, &word, &length));
}

/* The seed, the rounds and the threads from the first three erx.arg words, then the lists. */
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
	    word_number(word, length, 10, 7, &run_rounds) && run_rounds >= 1 && run_rounds <= ROUNDS_MAX &&
	    erx_boot_args_next_arg(handoff->bootargs, handoff->bootargs_len, &cursor, &word, &length) &&
	    word_number(word, length, 10, 1, &run_threads) && run_threads >= 1 && run_threads <= SYSFUZZ_THREADS_MAX &&
	    read_lists(handoff, cursor));
}

/* Memory of size bytes, mapped read-write in the root's own space, at *addr; its object in *mem. */
static bool
root_memory(uint64_t size, uint64_t *mem, uint64_t *addr)
{
	return (erx_mem_create(ERX_CAP_SELF, size, 0, mem) == ERX_OK && erx_vm_reserve(ERX_CAP_SELF, 0, size, 0, addr) == ERX_OK &&
	    erx_vm_map(ERX_CAP_SELF, *addr, size, *mem, 0, ERX_PROT_RW) == ERX_OK);
}

/* The run's pages, which each fuzz task maps too, and the root's canary, which none does. */
static bool
pages_make(void)
{
	uint64_t page_addr, canary_mem, canary_addr;

	if (!root_memory(SYSFUZZ_PAGE_BYTES, &page_mem, &page_addr) ||
	    !root_memory(SYSFUZZ_CANARY_PAGES * ERX_PAGE_SIZE, &canary_mem, &canary_addr))
		return (false);
	page = (volatile sysfuzz_page_t *)(uintptr_t)page_addr;
	canary = (volatile uint64_t *)(uintptr_t)canary_addr;
	return (true);
}

/*
 * The service thread's UTCB is the slot after the root's first thread's, as service_start
 * binds it, and the next slot follows it.
 */
static void
utcb_canary_place(void)
{
	l4_utcb_t *const service = (l4_utcb_t *)((char *)l4_utcb() + L4_UTCB_OFFSET);

	utcb_br = (volatile uint64_t *)l4_utcb_br_u(service)->br;
	utcb_next = (volatile uint64_t *)(uintptr_t)((char *)service + L4_UTCB_OFFSET);
}

/*
 * The UTCB canary's word at index (the buffer registers first, then the next slot's
 * words) under key: the canary's words after the root canary's, with bit 3, a buffer
 * item's map type (fiasco/kernel/src/abi/l4_msg_item.cpp), clear, so no word the root
 * leaves in a buffer register could take a mapping should the kernel read it as one.
 */
static uint64_t
utcb_canary_word(uint64_t key, uint64_t index)
{
	return (sysfuzz_canary_word(key, SYSFUZZ_CANARY_WORDS + index) & ~UINT64_C(8));
}

static void
utcb_canary_fill(uint64_t key)
{
	for (uint64_t word = UTCB_BR_FIRST; word < UTCB_BR_WORDS; word++)
		utcb_br[word] = utcb_canary_word(key, word);
	for (uint64_t word = 0; word < UTCB_NEXT_WORDS; word++)
		utcb_next[word] = utcb_canary_word(key, UTCB_BR_WORDS + word);
}

static bool
utcb_canary_kept(uint64_t key)
{
	for (uint64_t word = UTCB_BR_FIRST; word < UTCB_BR_WORDS; word++)
		if (utcb_br[word] != utcb_canary_word(key, word))
			return (false);
	for (uint64_t word = 0; word < UTCB_NEXT_WORDS; word++)
		if (utcb_next[word] != utcb_canary_word(key, UTCB_BR_WORDS + word))
			return (false);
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
 * The task's line: its number and how it ended, then each thread's calls as FIRST+COUNT,
 * from the first index the task started it at to the one *next now holds, then whether
 * the UTCB canary was kept.
 */
static void
task_line(uint64_t label, ended_t ended, const uint64_t first[SYSFUZZ_THREADS_MAX], const uint64_t next[SYSFUZZ_THREADS_MAX],
    bool utcb_kept)
{
	static const char *const endings[] = {
		[ENDED_FAULT] = "fault", [ENDED_EXIT] = "exit", [ENDED_STOP] = "stop", [ENDED_REFUSED] = "refused",
	};

	say("erx: sysfuzz: task ");
	say_number(label);
	say(" ended ");
	say(endings[ended]);
	say(" calls");
	for (uint64_t thread = 0; thread < run_threads; thread++) {
		say(" ");
		say_number(first[thread]);
		say("+");
		say_number(next[thread] - first[thread]);
	}
	say(utcb_kept ? " utcb ok\n" : " utcb CHANGED\n");
}

/*
 * Where each thread of the task that just ended carries on: after the call it had in
 * flight, or at its first again if it made none. The page is the task's to write, so a
 * number from it counts only within the thread's own list from its first call.
 */
static void
lanes_advance(const uint64_t first[SYSFUZZ_THREADS_MAX], uint64_t next[SYSFUZZ_THREADS_MAX])
{
	for (uint64_t thread = 0; thread < run_threads; thread++) {
		const sysfuzz_pending_t pending = page->lane[thread].pending;

		next[thread] = pending.surface < ERX_SYSFUZZ_SURFACES && pending.number >= first[thread] &&
		    pending.number < calls_of[thread] ? pending.number + 1 : first[thread];
	}
}

/*
 * Starts the task under label with the run's page, each thread at its first index, and
 * waits for its end: a fault or an exit of its own, or the deadline, when the root stops it.
 */
static ended_t
fuzz_task_run(uint64_t gate, uint64_t label, const uint64_t first[SYSFUZZ_THREADS_MAX], uint64_t round_end)
{
	uint64_t space = 0, addr, pc, deadline;
	int64_t status;
	erx_fault_t record;
	ended_t ended;

	__builtin_memset((void *)(uintptr_t)page, 0, sizeof(*page));
	page->seed = run_seed;
	page->threads = (uint32_t)run_threads;
	for (uint32_t run = 0; run < runs_used; run++)
		page->runs[run] = runs[run];
	for (uint64_t thread = 0; thread < run_threads; thread++) {
		page->lane[thread].runs_first = runs_first[thread];
		page->lane[thread].runs = runs_of[thread];
		page->lane[thread].first = first[thread];
		page->lane[thread].pending.surface = ERX_SYSFUZZ_SURFACES;
	}
	if (erx_space_create(ERX_CAP_SELF, ERX_CAP_SELF, gate, label, 0, erx_space_cap_limit_max(), &space) != ERX_OK)
		return (ENDED_REFUSED);
	if (erx_vm_reserve(space, 0, SYSFUZZ_PAGE_BYTES, 0, &addr) != ERX_OK ||
	    erx_vm_map(space, addr, SYSFUZZ_PAGE_BYTES, page_mem, 0, ERX_PROT_RW) != ERX_OK ||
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
	return (ended);
}

/*
 * The line before a task is made, with each thread's first call, so that a kernel stop
 * or hang while it runs names its calls.
 */
static void
task_starts_line(uint64_t label, const uint64_t first[SYSFUZZ_THREADS_MAX])
{
	say("erx: sysfuzz: task ");
	say_number(label);
	say(" starts");
	for (uint64_t thread = 0; thread < run_threads; thread++) {
		say(" ");
		say_number(first[thread]);
	}
	say("\n");
}

/*
 * One fuzz task, each thread from its first call at next[thread] to the task's end, with
 * a line before and one after; next[thread] is then where the thread carries on. Its counts join the run's.
 * A call in flight when the task ended is not counted: its thread may have faulted before
 * the call was made. A UTCB canary found changed is filled again, so each task's line
 * says what changed while that task ran.
 */
static void
fuzz_task(uint64_t gate, uint64_t label, uint64_t next[SYSFUZZ_THREADS_MAX], uint64_t round_end, uint64_t key)
{
	uint64_t first[SYSFUZZ_THREADS_MAX];
	ended_t ended;
	bool utcb_kept;

	for (uint64_t thread = 0; thread < run_threads; thread++)
		first[thread] = next[thread];
	task_starts_line(label, first);
	ended = fuzz_task_run(gate, label, first, round_end);
	utcb_kept = utcb_canary_kept(key);
	if (!utcb_kept)
		utcb_canary_fill(key);
	/* The page is the task's to write: every count and index from it is bounded here. */
	for (uint32_t surface = 0; surface < ERX_SYSFUZZ_SURFACES; surface++)
		for (uint32_t op = 0; op < ERX_SYSFUZZ_OPS_MAX; op++)
			reach.count[surface][op] += page->reach.count[surface][op];
	lanes_advance(first, next);
	task_line(label, ended, first, next, utcb_kept);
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

/* What the neighbour's end says: whether it answered, the step that failed, and its canary. */
typedef enum { CANARY_KEPT, CANARY_CHANGED, CANARY_UNKNOWN } canary_t;
typedef struct {
	const char	*failed;	/* NULL when it answered every call */
	uint64_t	 step;		/* the step that failed, when failed is "" */
	canary_t	 canary;
} neighbour_verdict_t;

/*
 * The neighbour's verdict from its join and status. Only a neighbour that ended of its
 * own accord, with a status of its own, says anything of its canary.
 */
static neighbour_verdict_t
neighbour_verdict(bool joined, int64_t status)
{
	uint64_t step;

	if (!joined)
		return ((neighbour_verdict_t){ .failed = "timeout", .canary = CANARY_UNKNOWN });
	if (status < 0)
		return ((neighbour_verdict_t){ .failed = "negative", .canary = CANARY_UNKNOWN });
	step = (uint64_t)status & ~(uint64_t)SYSFUZZ_NEIGHBOUR_CHANGED;
	return ((neighbour_verdict_t){
		.failed = step == 0 ? NULL : "",
		.step = step,
		.canary = step == SYSFUZZ_NEIGHBOUR_NO_CANARY ? CANARY_UNKNOWN :
		    ((uint64_t)status & SYSFUZZ_NEIGHBOUR_CHANGED) != 0 ? CANARY_CHANGED : CANARY_KEPT,
	});
}

/* Whether a thread's list has calls left from next, which only a replay's runs out of. */
static bool
calls_left(const uint64_t next[SYSFUZZ_THREADS_MAX])
{
	for (uint64_t thread = 0; thread < run_threads; thread++)
		if (next[thread] < calls_of[thread])
			return (true);
	return (false);
}

/*
 * One round: the root's canaries filled, the neighbour launched, fuzz tasks until the
 * round's end or every list's end, then the round's line, with the neighbour's status
 * and both canaries. A fuzz run's threads carry on from round to round; a replay's make
 * their lists again from the first call each round.
 */
static void
round_run(uint64_t round, uint64_t gate, uint64_t next[SYSFUZZ_THREADS_MAX], uint64_t *label)
{
	const uint64_t round_end = erx_fiasco_clock_ns() + SYSFUZZ_ROUND_MS * MS_NS;
	const uint64_t key = run_seed + round;
	static const char *const canaries[] = {
		[CANARY_KEPT] = " neighbour ok\n", [CANARY_CHANGED] = " neighbour CHANGED\n", [CANARY_UNKNOWN] = " neighbour unknown\n",
	};
	uint64_t neighbour_space;
	int64_t status = INT64_MIN;
	neighbour_verdict_t verdict;
	bool joined, root_kept;

	if (replaying)
		for (uint64_t thread = 0; thread < run_threads; thread++)
			next[thread] = 0;
	sysfuzz_canary_fill(canary, key);
	utcb_canary_fill(key);
	if (erx_fiasco_launch(program_entry, 0, SYSFUZZ_NEIGHBOUR, &neighbour_space) != ERX_OK)
		stop_run("the neighbour's launch refused");
	while (erx_fiasco_clock_ns() < round_end && calls_left(next))
		fuzz_task(gate, ++*label, next, round_end, key);
	joined = erx_fiasco_task_join_until(neighbour_space, round_end + NEIGHBOUR_SLACK_NS, &status) == ERX_OK;
	if (!joined) {
		(void)erx_space_stop(neighbour_space, STATUS_STOPPED);
		(void)erx_fiasco_task_join(neighbour_space, &status);
	}
	root_kept = sysfuzz_canary_kept(canary, key);
	verdict = neighbour_verdict(joined, status);
	say("erx: sysfuzz: round ");
	say_number(round);
	if (verdict.failed == NULL) {
		say(" neighbour ok 0");
	} else {
		say(" neighbour FAILED ");
		if (verdict.failed[0] != '\0')
			say(verdict.failed);
		else
			say_number(verdict.step);
	}
	say(root_kept ? " memory root ok" : " memory root CHANGED");
	say(canaries[verdict.canary]);
}

void
erx_fiasco_root_main(void)
{
	erx_boot_handoff_view_t handoff;
	static erx_pack_accepted_t root_accepted;
	const erx_pack_view_t *const pack = erx_pack_accepted_view(&root_accepted);
	const char *reason = erx_fiasco_root_open(&handoff, &root_accepted, NULL);
	uint64_t gate, next[SYSFUZZ_THREADS_MAX] = { 0 }, label = 0;

	if (reason == NULL)
		reason = erx_fiasco_root_up((const void *)(uintptr_t)handoff.image.start, (size_t)handoff.image.size, 0, NULL,
		    erx_entropy_rule(&handoff), NULL);
	if (reason != NULL)
		stop_run(reason);
	if (!read_arguments(&handoff))
		stop_run("the command line names no seed, rounds and threads, or a list out of its grammar");
	if (erx_fiasco_launcher_find(pack, SYSFUZZ_PROGRAM, &program_entry) != ERX_OK)
		stop_run("no program");
	if (!pages_make())
		stop_run("the run's page or the canary refused");
	utcb_canary_place();
	if (erx_gate_create(ERX_CAP_SELF, &gate) != ERX_OK || erx_gate_bind(gate, ERX_CAP_SELF_THREAD, 0) != ERX_OK)
		stop_run("the fault gate refused");
	say("erx: sysfuzz: seed ");
	say_hex(run_seed);
	say(" rounds ");
	say_number(run_rounds);
	say(" threads ");
	say_number(run_threads);
	say(replaying ? " replay\n" : "\n");
	for (uint64_t round = 1; round <= run_rounds; round++)
		round_run(round, gate, next, &label);
	report();
	say("erx: sysfuzz: done\n");
	(void)erx_machine_end(0, ERX_END_OFF);
	erx_fiasco_sleep_forever();
}

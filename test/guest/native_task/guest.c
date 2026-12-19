/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The root of the second-task suite: it loads test/guest/native_task/program.c from the
 * boot image and runs one task per case, in order. Each case says one line, and
 * tools/lib/erx/native_task.rb holds the transcript to them. A fault's crash frame comes
 * between the line that says where it will land and the line that says the machine went on.
 */

#include <stdbool.h>
#include <stdint.h>

#include "erx/abi.h"
#include "liberx/backend/api.h"
#include "liberx/backend/fiasco/console.h"
#include "liberx/backend/fiasco/launcher.h"
#include "liberx/backend/fiasco/log.h"
#include "liberx/backend/fiasco/object.h"
#include "liberx/backend/fiasco/root_open.h"
#include "liberx/backend/fiasco/service.h"
#include "erx/pack.h"
#include "liberx/backend/fiasco/service_task_impl.h"
#include "liberx/backend/fiasco/vm.h"
#include "liberx/backend/fiasco/thread.h"
#include "test/guest/native_task/modes.h"

#define PROGRAM		"boot/native-task"
#define DATA		"boot/native-task-data"
#define RACE_ROUNDS	1000u
/*
 * How many milliseconds the root waits, blocked, for a task's threads to be live (task_live).
 * The root runs at the base level, above the app level of its tasks, so a yield would give
 * the CPU only to the root's own threads and the task would never run on one CPU.
 */
#define LIVE_WAITS	10000u
#define LIVE_WAIT_US	UINT64_C(1000)
/*
 * How long, blocked, a task_live count must then hold. A count one thread short equals the
 * pool's free count only between two of the task's thread starts, so it fails unless the task
 * stalls this long between them. The sleep also lets the last spawn request finish in the
 * root's service, which takes a thread's pair as the request starts and can be read before it
 * ends, so a case that measures next does not measure that request too.
 */
#define LIVE_SETTLE_US	UINT64_C(50000)
/* The band case's window, in which the root counts its work, and how many windows it takes the best of. */
#define BAND_WINDOW_NS		UINT64_C(50000000)
#define BAND_WINDOWS		3u
/*
 * The quantum case's bounds on the median turn, in us, around the root's 1000 us slice. With
 * config/fiasco/kernel.defconfig choosing no one-shot timer, Fiasco ticks every 1 ms (its Kconfig's
 * SCHED_GRANULARITY), so a turn is one to two ticks; one-shot would give 1 ms. The bounds leave
 * room for HVF and still refuse Fiasco's own 10 ms quantum, which a task takes whose threads read
 * the slice from their own row rather than their domain's.
 */
#define QUANTUM_MIN_US		250
#define QUANTUM_MAX_US		4000
/*
 * The share case: the sched benchmark's landing cell of share-equal, four spinners for three
 * 1 s windows (docs/design-bench.md, "The gates").
 */
#if !defined(ERX_SHARE_SPINNERS) || !defined(ERX_SHARE_WINDOWS)
#error "the build passes the share case's sizes, which tools/lib/erx/native_task.rb holds its lines to"
#endif
#define SHARE_SPINNERS		ERX_SHARE_SPINNERS
#define SHARE_WINDOWS		ERX_SHARE_WINDOWS
#define SHARE_WINDOW_MS		1000u
/*
 * The UTCB area probes: where they start in the root's space (16 TiB), how far apart they lie,
 * one page's order, and the order of the smallest area Fiasco grants, 16 KiB.
 */
#define UTCB_PROBE		UINT64_C(0x100000000000)
#define UTCB_PROBE_STEP		UINT64_C(0x10000)
#define UTCB_PAGE_ORDER		12u
#define UTCB_AREA_MIN_ORDER	14u

void erx_fiasco_root_main(void);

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
	char digits[24];
	int used = 0;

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
say_case(const char *name, bool passed)
{
	say("erx: task: ");
	say(name);
	say(passed ? " ok\n" : " FAILED\n");
}

static void
say_status(int64_t status)
{
	say("erx: task: status ");
	if (status < 0) {
		say("-");
		say_number((uint64_t)0 - (uint64_t)status);
	} else {
		say_number((uint64_t)status);
	}
	say("\n");
}

static void
say_address(uint64_t addr)
{
	static const char digits[] = "0123456789abcdef";
	char line[] = "erx: task: address 0000000000000000\n";

	for (int digit = 0; digit < 16; digit++)
		line[19 + digit] = digits[(addr >> (60 - 4 * digit)) & 0xf];
	say(line);
}

static uint32_t program_entry;

/* One task, from launch to join; its index and its pages are free again when this returns. */
static int64_t
task_run(uint32_t flags, uint64_t mode, uint64_t *space)
{
	int64_t status = INT64_MIN;
	int result = erx_fiasco_launch(program_entry, flags, mode, space);

	if (result == ERX_OK)
		result = erx_fiasco_task_join(*space, &status);
	return (result == ERX_OK ? status : INT64_MIN);
}

/* A case that ends by itself: its status, its capabilities gone, and both pools' counts back. */
static void
case_ends(const char *name, uint32_t flags, uint64_t mode, int64_t expected)
{
	const uint64_t before = erx_fiasco_vm_free_pages();
	const uint32_t pairs = erx_fiasco_test_pool_free();
	uint64_t space = 0;
	const int64_t status = task_run(flags, mode, &space);

	say_status(status);
	say_case(name, status == expected && erx_fiasco_test_pool_slots_gone() &&
	    erx_fiasco_vm_free_pages() == before && erx_fiasco_test_pool_free() == pairs);
}

/*
 * One round of the FP state case: two tasks, each its own space, load their FP registers from
 * different patterns and yield to each other on CPU 0, then on CPU 1 when there is one. Whether
 * both ended with 0, each keeping its own registers and starting with zero in them.
 */
static bool
fp_round(uint32_t cpus)
{
	uint64_t first = 0, second = 0;
	int64_t first_status = INT64_MIN, second_status = INT64_MIN;
	const bool first_made = erx_fiasco_launch(program_entry, 0, FP_STATE_ARGUMENT(0x11, cpus), &first) == ERX_OK;
	const bool second_made = erx_fiasco_launch(program_entry, 0, FP_STATE_ARGUMENT(0x71, cpus), &second) == ERX_OK;

	if (first_made && erx_fiasco_task_join(first, &first_status) != ERX_OK)
		first_status = INT64_MIN;
	if (second_made && erx_fiasco_task_join(second, &second_status) != ERX_OK)
		second_status = INT64_MIN;
	say_status(first_status);
	say_status(second_status);
	return (first_status == 0 && second_status == 0);
}

/*
 * The FP state case (docs/design-fiasco.md, "Verification", FP state), in two rounds. The
 * second round's threads are fresh threads started after the first round's loaded their
 * registers and ended, so their zero check also shows that no thread starts with an ended
 * one's state. The counts are taken between the rounds: the first round is the first time
 * two tasks live at once, which grows one of the root's tables by a page (docs/design-fiasco.md,
 * "Table sizes"), and a table keeps its pages.
 */
static void
case_fp_state(void)
{
	const uint32_t cpus = erx_fiasco_test_cpu_count();
	const bool first = fp_round(cpus);
	const uint64_t before = erx_fiasco_vm_free_pages();
	const uint32_t pairs = erx_fiasco_test_pool_free();
	const bool second = fp_round(cpus);

	say_case("fp_state", first && second && erx_fiasco_test_pool_slots_gone() && erx_fiasco_vm_free_pages() == before &&
	    erx_fiasco_test_pool_free() == pairs);
}

/*
 * A task the root makes with erx_space_create, as the domain library makes a domain's,
 * not through the launcher: it is no test task, so its raw write is refused. Its fault
 * gate, which every such create names, is made before the counts are read and goes
 * after they are compared, so the counts see only the task.
 */
static void
case_write_refused(void)
{
	uint64_t gate = ERX_CAP_NULL, space = 0, pc;
	int result = erx_gate_create(ERX_CAP_SELF, &gate);
	const uint64_t before = erx_fiasco_vm_free_pages();
	const uint32_t pairs = erx_fiasco_test_pool_free();
	int64_t status = INT64_MIN;
	bool counted;

	if (result == ERX_OK)
		result = erx_space_create(ERX_CAP_SELF, ERX_CAP_SELF, gate, 0, 0, erx_space_cap_limit_max(), &space);
	if (result == ERX_OK && erx_image_map(space, 0, program_entry, &pc) != ERX_OK) {
		(void)erx_space_stop(space, ERX_EINVAL);
		(void)erx_fiasco_task_join(space, &status);
		result = ERX_EINVAL;
	}
	/* A refused start stops and joins the task itself. */
	if (result == ERX_OK)
		result = erx_fiasco_launch_start(space, pc, MODE_WRITE_REFUSED);
	if (result == ERX_OK)
		result = erx_fiasco_task_join(space, &status);
	counted = erx_fiasco_test_pool_slots_gone() && erx_fiasco_vm_free_pages() == before &&
	    erx_fiasco_test_pool_free() == pairs;
	if (gate != ERX_CAP_NULL && erx_object_destroy(gate) != ERX_OK)
		result = ERX_EINVAL;
	say_status(status);
	say_case("write_refused", result == ERX_OK && status == 0 && counted);
}

/*
 * The program's own bytes, packed as a data file entry (DATA): the root maps only an
 * image or a program entry as code, so the map is ERX_EINVAL although the bytes plan.
 */
static void
case_file_refused(const erx_pack_view_t *pack)
{
	uint64_t gate = ERX_CAP_NULL, space = 0, pc;
	uint32_t data;
	int64_t status = INT64_MIN;
	int mapped = ERX_OK;
	int result = erx_fiasco_launcher_find(pack, DATA, &data);

	if (result == ERX_OK)
		result = erx_gate_create(ERX_CAP_SELF, &gate);
	if (result == ERX_OK)
		result = erx_space_create(ERX_CAP_SELF, ERX_CAP_SELF, gate, 0, 0, erx_space_cap_limit_max(), &space);
	if (result == ERX_OK) {
		mapped = erx_image_map(space, 0, data, &pc);
		(void)erx_space_stop(space, ERX_EINVAL);
		(void)erx_fiasco_task_join(space, &status);
	}
	if (gate != ERX_CAP_NULL && erx_object_destroy(gate) != ERX_OK)
		result = ERX_EINVAL;
	say_case("file_refused", result == ERX_OK && mapped == ERX_EINVAL);
}

/* Passes one handle of the root's into space, as a copy with every right; the pass's answer. */
static int
pass_one(uint64_t space, uint64_t handle)
{
	uint64_t desc = 0;

	(void)erx_msg_item_desc_rights_set(&desc, UINT32_MAX);
	(void)erx_utcb_mr_store(erx_utcb_self(), 0, desc);
	(void)erx_utcb_mr_store(erx_utcb_self(), 1, handle);
	return (erx_cap_pass(ERX_CAP_SELF, space, 1));
}

/* A reap or a dispatcher_set naming a thread argument, through the root's gate. */
static int
own_thread_call(uint32_t call, uint64_t thread)
{
	const erx_fiasco_thread_reap_request_t request = { .caller = erx_fiasco_thread_self()->index, .thread.raw = thread };
	erx_fiasco_reply_t reply;

	_Static_assert(sizeof(erx_fiasco_thread_reap_request_t) == sizeof(erx_fiasco_dispatcher_request_t),
	    "a reap and a dispatcher_set carry the same two words");
	return (erx_fiasco_service_call(call, &request, sizeof(request), &reply));
}

/*
 * The root's handle to a created space's first thread is an entry of its handle table
 * (docs/design-fiasco.md, "Thread creation"), reached through the one lookup: it
 * duplicates and closes, a closed value and a value of its number at another generation
 * are ERX_ESTALE, it does not pass, its copy starts the thread, and once the space has
 * ended the copy is ERX_ESTALE and the root's table holds what it held before. An own
 * thread's handle is no entry, so it passes nothing. A reap and a dispatcher_set act only
 * on the caller's own threads, so the entry is ERX_ENOTSUP for both.
 */
static void
case_first_thread_handle(void)
{
	uint64_t gate = ERX_CAP_NULL, space = 0, pc = 0, thread = ERX_CAP_NULL, copy = ERX_CAP_NULL;
	int result = erx_gate_create(ERX_CAP_SELF, &gate);
	const uint32_t used = erx_fiasco_object_handles_used_root();
	enum { STEPS = 13 };
	static const int expected[STEPS] = { ERX_OK, ERX_ESTALE, ERX_OK, ERX_ESTALE, ERX_ESTALE, ERX_ENOTSUP, ERX_ESTALE,
	    ERX_OK, ERX_ESTALE, ERX_ESTALE, ERX_OK, ERX_ENOTSUP, ERX_ENOTSUP };
	int got[STEPS];
	int64_t status = INT64_MIN;
	bool matched = true;

	for (size_t step = 0; step < STEPS; step++)
		got[step] = ERX_EINVAL;
	if (result == ERX_OK)
		result = erx_space_create(ERX_CAP_SELF, ERX_CAP_SELF, gate, 0, 0, erx_space_cap_limit_max(), &space);
	if (result == ERX_OK)
		result = erx_image_map(space, 0, program_entry, &pc);
	if (result == ERX_OK) {
		erx_fiasco_launch_set_registers(pc, (const uint64_t[ERX_FIASCO_START_ARGS]){ MODE_YIELD });
		result = erx_thread_create(ERX_CAP_SELF, space, 0, ERX_THREAD_CLASS_WORKER, &thread);
	}
	/* Each step's answer, said in order, against what it must be. */
	if (result == ERX_OK) {
		got[0] = erx_cap_dup(thread, UINT32_MAX, &copy);
		got[1] = erx_thread_start(thread ^ (UINT64_C(1) << ERX_CAP_SLOT_BITS));
		got[2] = erx_cap_close((erx_cap_t){ .raw = thread });
		got[3] = erx_cap_close((erx_cap_t){ .raw = thread });
		got[4] = erx_thread_start(thread);
		got[5] = pass_one(space, copy);
		got[6] = pass_one(space, erx_fiasco_thread_handle(erx_fiasco_thread_self()->index));
		got[11] = own_thread_call(ERX_FIASCO_CALL_THREAD_REAP, copy);
		got[12] = own_thread_call(ERX_FIASCO_CALL_DISPATCHER_SET, copy);
		got[7] = erx_thread_start(copy);
		result = got[7];
	}
	if (result == ERX_OK) {
		result = erx_fiasco_task_join(space, &status);
	} else if (space != 0) {
		(void)erx_space_stop(space, ERX_EINVAL);
		(void)erx_fiasco_task_join(space, &status);
	}
	got[8] = erx_thread_start(copy);
	got[9] = erx_cap_close((erx_cap_t){ .raw = copy });
	got[10] = erx_fiasco_object_handles_used_root() == used ? ERX_OK : ERX_ELIMIT;
	if (gate != ERX_CAP_NULL && erx_object_destroy(gate) != ERX_OK)
		result = ERX_EINVAL;
	for (size_t step = 0; step < STEPS; step++) {
		say_status(got[step]);
		matched = matched && got[step] == expected[step];
	}
	say_status(status);
	say_case("first_thread_handle", result == ERX_OK && status == 0 && matched);
}

/*
 * A space argument acts on the space its handle names, never on the caller's own: a range
 * call on a space the root created succeeds while it lives and is ERX_EINVAL once it has
 * stopped, where the root's own, live space would take it. Only the launcher's test create admits ERX_CAP_NULL as its
 * fault gate, so the root's erx_space_create with none answers the lookup's refusal and
 * makes nothing (docs/design-fiasco.md, "Handles"). Once joined, the root's table holds
 * what it held before.
 */
static void
case_space_named(void)
{
	uint64_t gate = ERX_CAP_NULL, space = 0, none = 0, reserved = 0;
	const uint32_t used = erx_fiasco_object_handles_used_root();
	enum { STEPS = 7 };
	static const int expected[STEPS] = { ERX_ESTALE, ERX_OK, ERX_OK, ERX_OK, ERX_EINVAL, ERX_OK, ERX_OK };
	int got[STEPS] = { ERX_EINVAL, ERX_EINVAL, ERX_EINVAL, ERX_EINVAL, ERX_OK, ERX_EINVAL, ERX_EINVAL };
	int64_t status = INT64_MIN;
	bool matched = true;

	got[0] = erx_space_create(ERX_CAP_SELF, ERX_CAP_SELF, ERX_CAP_NULL, 0, 0, erx_space_cap_limit_max(), &none);
	if (erx_gate_create(ERX_CAP_SELF, &gate) == ERX_OK)
		got[1] = erx_space_create(ERX_CAP_SELF, ERX_CAP_SELF, gate, 0, 0, erx_space_cap_limit_max(), &space);
	if (got[1] == ERX_OK) {
		got[2] = erx_vm_reserve(space, 0, ERX_PAGE_SIZE, 0, &reserved);
		got[3] = erx_space_stop(space, 3);
		got[4] = erx_vm_reserve(space, 0, ERX_PAGE_SIZE, 0, &reserved);
		got[5] = erx_fiasco_task_join(space, &status);
	}
	got[6] = erx_fiasco_object_handles_used_root() == used + 1 ? ERX_OK : ERX_ELIMIT;
	if (gate != ERX_CAP_NULL && erx_object_destroy(gate) != ERX_OK)
		matched = false;
	for (size_t step = 0; step < STEPS; step++) {
		say_status(got[step]);
		matched = matched && got[step] == expected[step];
	}
	say_status(status);
	say_case("space_named", matched && none == 0 && status == 3);
}

/*
 * A task cannot make a line, and reaches no IRQ object through a handle it was not given:
 * the root holds an object while the task runs, the task's probes of its own handles 1 to
 * IRQ_SCAN reach nothing, and the root still holds the object afterwards. The doorbell the
 * task makes last goes with the task.
 */
static void
case_irq_refused(void)
{
	const uint64_t before = erx_fiasco_vm_free_pages();
	uint64_t bell = 0, space = 0;
	const bool made = erx_irq_create(ERX_CAP_SELF, 0, ERX_IRQ_SOFT, 0, &bell, NULL) == ERX_OK;
	const int64_t status = made ? task_run(0, MODE_IRQ_REFUSED, &space) : INT64_MIN;
	const bool kept = made && erx_object_destroy(bell) == ERX_OK;

	say_status(status);
	say_case("irq_refused", made && status == 0 && kept && erx_fiasco_test_pool_slots_gone() &&
	    erx_fiasco_vm_free_pages() == before);
}

/*
 * Fiasco refuses a UTCB area whose kernel alias could differ from its user address in bits
 * 12 and 13 (docs/design-fiasco.md, "Congruent UTCB areas"): a one-page area, and a 16 KiB
 * area at an address aligned only to a page. It grants a 16 KiB area aligned to its size.
 * Each probe lies UTCB_PROBE_STEP apart at UTCB_PROBE, far above the root's managed memory
 * (vm.c's area table ends at 512 GiB), so an area granted overlaps nothing the root uses.
 */
static void
case_utcb_area_congruent(void)
{
	const int64_t small = erx_fiasco_test_ku_mem_add(UTCB_PROBE, UTCB_PAGE_ORDER);
	const int64_t misaligned = erx_fiasco_test_ku_mem_add(UTCB_PROBE + UTCB_PROBE_STEP + ERX_PAGE_SIZE,
	    UTCB_AREA_MIN_ORDER);
	const int64_t granted = erx_fiasco_test_ku_mem_add(UTCB_PROBE + 2 * UTCB_PROBE_STEP, UTCB_AREA_MIN_ORDER);

	/* The statuses in order: the one-page area, the misaligned area, the aligned area. */
	say_status(small);
	say_status(misaligned);
	say_status(granted);
	say_case("utcb_area_congruent", small == ERX_FIASCO_TEST_KU_MEM_REFUSED &&
	    misaligned == ERX_FIASCO_TEST_KU_MEM_REFUSED && granted == 0);
}

/*
 * Whether a task launched when the slot pool had free_before pairs free brought its threads
 * up within LIVE_WAITS and kept them up through LIVE_SETTLE_US: the pool is down by the task's
 * own ERX_FIASCO_TASK_PAIRS pairs and one for each of its threads, its TASK_OWN_THREADS and
 * the mode_threads its mode starts.
 */
static bool
task_live(uint32_t free_before, uint32_t mode_threads)
{
	const uint32_t live = free_before - ERX_FIASCO_TASK_PAIRS - (TASK_OWN_THREADS + mode_threads);

	for (uint32_t wait = 0; wait < LIVE_WAITS && erx_fiasco_test_pool_free() != live; wait++)
		erx_fiasco_test_ipc_sleep_us(LIVE_WAIT_US);
	if (erx_fiasco_test_pool_free() != live)
		return (false);
	erx_fiasco_test_ipc_sleep_us(LIVE_SETTLE_US);
	return (erx_fiasco_test_pool_free() == live);
}

/*
 * The root stops a task that has not stopped itself, with the root's own status, once its
 * threads are live (task_live), and the slot pool's pairs are all free again after the join.
 */
static void
case_root_stops(void)
{
	const uint64_t before = erx_fiasco_vm_free_pages();
	const uint32_t pairs = erx_fiasco_test_pool_free();
	uint64_t space;
	int64_t status = 0;
	const bool launched = erx_fiasco_launch(program_entry, 0, MODE_WAIT, &space) == ERX_OK;
	bool live_seen, passed;

	live_seen = launched && task_live(pairs, WAIT_THREADS);
	/* Stopped and joined even when its threads never came up, so a failure leaves nothing running. */
	passed = launched && erx_space_stop(space, 33) == ERX_OK &&
	    erx_fiasco_task_join(space, &status) == ERX_OK && status == 33 && live_seen;
	say_case("root_stops", passed && erx_fiasco_vm_free_pages() == before && erx_fiasco_test_pool_free() == pairs);
}

/* The most work the root's thread does in one window of BAND_WINDOWS. */
static uint64_t
band_work(void)
{
	uint64_t best = 0;

	for (uint32_t window = 0; window < BAND_WINDOWS; window++) {
		const uint64_t deadline = erx_fiasco_clock_ns() + BAND_WINDOW_NS;
		uint64_t done = 0;

		while (erx_fiasco_clock_ns() < deadline)
			done++;
		if (done > best)
			best = done;
	}
	return (best);
}

/*
 * The band case (docs/design-fiasco.md, "Verification", band): the root's thread, at the base
 * level, does at least half its work alone while a launched task, at the app level, spins
 * SPIN_THREADS threads on the root's CPU. Were the task at the base level, the spinners would
 * share that CPU with the root's thread, a quantum each in turn, and the root would do about a
 * fifth (0.20 of it under HVF and TCG alike). The bound is half, not near the work alone,
 * because a loaded host under TCG makes the two windows differ by a fifth on its own.
 */
static void
case_band(void)
{
	const uint32_t pairs = erx_fiasco_test_pool_free();
	const uint64_t alone = band_work();
	uint64_t beside = 0, space;
	int64_t status = 0;
	const bool launched = erx_fiasco_launch(program_entry, 0, MODE_SPIN, &space) == ERX_OK;
	bool live_seen, passed;

	live_seen = launched && task_live(pairs, SPIN_THREADS);
	if (live_seen)
		beside = band_work();
	/* Stopped and joined even when its threads never came up, so a failure leaves nothing running. */
	passed = launched && erx_space_stop(space, 33) == ERX_OK &&
	    erx_fiasco_task_join(space, &status) == ERX_OK && status == 33 && live_seen;
	/* The statuses in order: the work alone, the work beside the spinners. */
	say_status((int64_t)alone);
	say_status((int64_t)beside);
	say_case("band", passed && beside >= alone / 2 && erx_fiasco_test_pool_free() == pairs);
}

/*
 * The wake order case (docs/design-fiasco.md, "Bands"): threads that become ready at one
 * level while a higher level runs take their turns in the order they became ready. The
 * root's thread, at the base level, spins while the kernel's timeouts wake a task's B and
 * then its C, at the app level, beside the task's A, which was spinning there before them.
 * Once the root stops, A runs first, then B, then C; were each wake queued at the front of
 * its level, C would run first and A last.
 *
 * The order is judged only for a run whose wakes fell in the root's spin (modes.h). Outside
 * it a correct kernel gives other orders: a wake at A's own level while A runs preempts A and
 * takes the front, so B woken before the spin runs first (213), and B and C woken by one
 * timer interrupt before the root runs come out C, B, A (321). A host that holds back CPU 0's
 * timer interrupt makes either happen; such a run ends WAKE_ORDER_LATE and is run again. The
 * spin's end is not checked: it runs WAKE_ORDER_SPIN_US past B's end, so C's interrupt may
 * come that late less WAKE_ORDER_GAP_US and still fall in it.
 */
#define WAKE_ORDER_SETUP_US	30000u

/*
 * One run: the task's status, or WAKE_ORDER_LATE when the root's spin began within a
 * microsecond of B's end or after it. A failure of the task's own stays its status.
 */
static int64_t
wake_order_run(int *result)
{
	const uint64_t at_us = erx_fiasco_clock_ns() / 1000 + WAKE_ORDER_SETUP_US + WAKE_ORDER_LEAD_US;
	const uint64_t spin_from = (at_us - WAKE_ORDER_LEAD_US) * 1000;
	const uint64_t spin_end = (at_us + WAKE_ORDER_SPIN_US) * 1000;
	int64_t status = INT64_MIN;
	uint64_t space, now, began;

	*result = erx_fiasco_launch(program_entry, 0, WAKE_ORDER_ARGUMENT(at_us), &space);
	if (*result != ERX_OK)
		return (status);
	now = erx_fiasco_clock_ns();
	if (now < spin_from)
		erx_fiasco_test_ipc_sleep_us((spin_from - now) / 1000);
	began = erx_fiasco_clock_ns();
	while (erx_fiasco_clock_ns() < spin_end)
		;
	*result = erx_fiasco_task_join(space, &status);
	return (status < 0 || began < (at_us - 1) * 1000 ? status : WAKE_ORDER_LATE);
}

static void
case_wake_order(void)
{
	int64_t status = WAKE_ORDER_LATE;
	int result = ERX_OK;
	uint32_t runs = 0;

	while (result == ERX_OK && status == WAKE_ORDER_LATE && runs < WAKE_ORDER_RUNS) {
		status = wake_order_run(&result);
		runs++;
	}
	say("erx: task: wake_order_runs ");
	say_number(runs);
	say("\n");
	say_status(result == ERX_OK ? status : INT64_MIN);
	say_case("wake_order", result == ERX_OK && status == WAKE_ORDER_RAN);
}

/*
 * The quantum case (docs/design-fiasco.md, "Bands"): a launched task's threads take their
 * domain row's slice as their quantum, here the root's ERX_FIASCO_ROOT_SLICE_US. The task's own
 * row is not a domain row and holds no slice, so a thread that read the slice there would
 * take Fiasco's 10 ms default.
 */
_Static_assert(ERX_FIASCO_ROOT_SLICE_US == 1000, "the quantum case's bounds are around a 1000 us slice");

static void
case_quantum(void)
{
	uint64_t space;
	const int64_t turn = task_run(0, MODE_TURNS, &space);

	say_status(turn);
	say_case("quantum", turn >= QUANTUM_MIN_US && turn <= QUANTUM_MAX_US);
}

/*
 * The share case (docs/design-bench.md, "2. `sched`: how a CPU is shared"): SHARE_SPINNERS
 * recording spinners of one task on the last CPU, off the root's unless the machine has one,
 * while the root waits in its join. The task writes its windows, which
 * tools/lib/erx/native_task.rb reads back; here the task's status and its pools are judged.
 */
static void
case_share(void)
{
	const uint32_t cpus = erx_fiasco_test_cpu_count();

	case_ends("share", 0, SHARE_ARGUMENT(SHARE_SPINNERS, cpus - 1, SHARE_WINDOWS, SHARE_WINDOW_MS), 0);
}

/*
 * The CPU ceiling case (docs/design-fiasco.md, "Verification", CPU ceiling): a domain at the
 * driver band whose CPU set is the last CPU, not the root service's, spins SPIN_THREADS
 * threads started with no mask, one of them moved by a raw request naming every CPU, while an
 * echo, a launched task at the lower app band, counts on CPU 0, the root service's. The root
 * narrows every start and move to the domain's set, so the echo counts at least half as far
 * as alone, where a spinner on its CPU would leave it next to nothing. A grant whose set
 * names only a CPU past the online ones is refused, with its diagnostic, by the check every
 * domain's admission takes its grant through. One CPU has no CPU outside the root service's,
 * so there the case is unsupported past the admission check.
 */
/*
 * The echo beside the domain's spinners: its count, or INT64_MIN when it has not ended within
 * ECHO_PATIENCE_NS, a spinner on its CPU having kept it from running. *echo is then the task
 * still to join once the spinners stop, and ERX_CAP_NULL otherwise.
 */
#define ECHO_PATIENCE_NS	UINT64_C(2000000000)

static int64_t
echo_beside(uint64_t *echo)
{
	int64_t count = INT64_MIN;

	if (erx_fiasco_launch(program_entry, 0, MODE_ECHO, echo) != ERX_OK) {
		*echo = ERX_CAP_NULL;
		return (INT64_MIN);
	}
	if (erx_fiasco_task_join_until(*echo, erx_fiasco_clock_ns() + ECHO_PATIENCE_NS, &count) != ERX_OK)
		return (INT64_MIN);
	*echo = ERX_CAP_NULL;
	return (count);
}

static void
case_cpu_ceiling(void)
{
	const uint32_t cpus = erx_fiasco_test_cpu_count();
	const uint64_t online = erx_fiasco_cpus_online(), set = UINT64_C(1) << (cpus - 1);
	const erx_share_t past = { .cpuset = UINT64_C(1) << cpus, .quota_ns = ERX_QUOTA_NONE, .slice_us = ERX_FIASCO_ROOT_SLICE_US };
	const erx_share_t share = { .cpuset = set, .quota_ns = ERX_QUOTA_NONE, .slice_us = ERX_FIASCO_ROOT_SLICE_US };
	const erx_space_domain_t domain = { .band = ERX_BAND_DRIVER, .space_band = ERX_BAND_DRIVER };
	erx_grant_effective_t unused, effective;
	const char *const refused = erx_grant_effective(&past, online, &unused);
	uint64_t gate = ERX_CAP_NULL, space = 0, alone_echo, echo = ERX_CAP_NULL, pc;
	int64_t alone, beside = INT64_MIN, status = INT64_MIN;
	uint32_t pairs;
	bool passed;

	say("erx: task: admission refused: ");
	say(refused != NULL ? refused : "nothing");
	say("\n");
	say_case("cpu_ceiling_admission", refused != NULL);
	if (cpus == 1) {
		say("erx: task: cpu_ceiling unsupported on one CPU\n");
		return;
	}
	alone = task_run(0, MODE_ECHO, &alone_echo);
	passed = erx_grant_effective(&share, online, &effective) == NULL &&
	    erx_gate_create(ERX_CAP_SELF, &gate) == ERX_OK;
	pairs = erx_fiasco_test_pool_free();
	if (passed)
		passed = erx_space_create_domain(ERX_CAP_SELF, ERX_CAP_SELF, gate, 0, 0, erx_space_cap_limit_max(), &domain,
		    &effective, &space) == ERX_OK;
	if (passed && (erx_image_map(space, 0, program_entry, &pc) != ERX_OK ||
	    erx_fiasco_launch_start(space, pc, CEILING_ARGUMENT(online, set)) != ERX_OK)) {
		(void)erx_space_stop(space, ERX_EINVAL);
		(void)erx_fiasco_task_join(space, &status);
		passed = false;
	}
	if (passed && task_live(pairs, SPIN_THREADS))
		beside = echo_beside(&echo);
	/* Stopped and joined even when its threads never came up, so a failure leaves nothing running. */
	if (space != 0 && passed)
		passed = erx_space_stop(space, 33) == ERX_OK && erx_fiasco_task_join(space, &status) == ERX_OK && status == 33;
	if (echo != ERX_CAP_NULL) {
		int64_t late;

		(void)erx_fiasco_task_join(echo, &late);
	}
	if (gate != ERX_CAP_NULL && erx_object_destroy(gate) != ERX_OK)
		passed = false;
	/* The statuses in order: the echo alone, the echo beside the domain's spinners, the domain's. */
	say_status(alone);
	say_status(beside);
	say_status(status);
	say_case("cpu_ceiling", passed && alone > 0 && beside >= alone / 2);
}

/* A thread requesting while another faults, and the label reused at once each time. */
static void
case_race(void)
{
	const uint64_t before = erx_fiasco_vm_free_pages();
	bool passed = true;

	for (uint32_t round = 0; round < RACE_ROUNDS && passed; round++) {
		uint64_t space;

		passed = task_run(0, MODE_RACE, &space) == ERX_FIASCO_TASK_STATUS_FAULT;
	}
	say_case("request_against_exit", passed && erx_fiasco_test_dropped() == 0 &&
	    erx_fiasco_vm_free_pages() == before);
}

void
erx_fiasco_root_main(void)
{
	erx_boot_handoff_view_t handoff;
	static erx_pack_accepted_t root_accepted;
	const erx_pack_view_t *const pack = erx_pack_accepted_view(&root_accepted);
	const char *reason = erx_fiasco_root_open(&handoff, &root_accepted, NULL);

	if (reason == NULL)
		reason = erx_fiasco_root_up((const void *)(uintptr_t)handoff.image.start, (size_t)handoff.image.size, 0,
		    NULL, erx_entropy_rule(&handoff), NULL);
	if (reason != NULL) {
		say(reason);
		erx_fiasco_end(ERX_FIASCO_END_ASKED_OFF, NULL);
	}
	say_case("program_found", erx_fiasco_launcher_find(pack, PROGRAM, &program_entry) == ERX_OK);
	say("erx: task: cpus ");
	say_number(erx_fiasco_test_cpu_count());
	say("\n");

	case_ends("yield", 0, MODE_YIELD, 0);
	case_fp_state();
	case_ends("service", ERX_SPACE_JIT, MODE_SERVICE, 0);
	say_address(ALIAS_RX);
	case_ends("write_rx", ERX_SPACE_JIT, MODE_WRITE_RX, ERX_FIASCO_TASK_STATUS_FAULT);
	say_address(ALIAS_RW);
	case_ends("run_rw", ERX_SPACE_JIT, MODE_RUN_RW, ERX_FIASCO_TASK_STATUS_FAULT);
	say_address(DROPPED);
	case_ends("write_dropped", 0, MODE_WRITE_DROPPED, ERX_FIASCO_TASK_STATUS_FAULT);
	case_ends("no_jit", 0, MODE_NO_JIT, 0);
	case_irq_refused();
	case_ends("capability_sent", 0, MODE_CAP_SENT, 0);
	case_utcb_area_congruent();
	case_ends("device_refused", 0, MODE_DEVICE_REFUSED, 0);
	case_ends("machine_end_refused", 0, MODE_MACHINE_END, 0);
	case_ends("pool_rounds", 0, MODE_POOL_ROUNDS, 0);
	case_ends("log", 0, MODE_LOG, 0);
	case_ends("write", 0, MODE_WRITE, 0);
	case_write_refused();
	case_file_refused(pack);
	case_first_thread_handle();
	case_space_named();
	case_ends("spin_stop", 0, MODE_SPIN_STOP, STATUS_SPIN_STOP);
	case_band();
	case_share();
	case_quantum();
	case_wake_order();
	case_root_stops();
	case_cpu_ceiling();
	case_race();
	say("erx: task: done\n");
	(void)erx_machine_end(0, ERX_END_OFF);
	erx_fiasco_sleep_forever();
}

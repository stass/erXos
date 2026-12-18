/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * erx_peer_bench: the POSIX counterparts of the native bench guest's cells, for the other
 * systems erXos is compared with (docs/design-bench.md, "Other systems on the same
 * Raspberry Pi 4"), and posix, what a program sees (docs/design-bench.md, "What a program
 * sees: `posix` and `erl`"), which runs on erXos too. One run times one benchmark, as one
 * boot of the native bench image does, and prints its BENCH lines (and a sustained cell's
 * WINDOW lines) and then one CLOCK line, the lines the guests print, through the guests'
 * own line library, so tools/lib/erx/bench_measurement.rb reads every system alike:
 *
 *	erx_peer_bench nullcall|vm|wake|sched|xdomain
 *	erx_peer_bench posix CPUS
 *
 * posix is given the machine's CPU count, 1 to 256, which it never asks the system for:
 * on erXos musl's sysconf answers 1 whatever the machine.
 *
 * It is the one file the other system's compiler is given; it includes the guests' line,
 * histogram, clock, sweep and window sources, which come with it from the tree's
 * test/guest/bench and liberx/backend/core/mem.h. The profiles' sizes and the xdomain
 * cells' parameters are the build's, as tools/lib/erx/peer_bench.rb derives them:
 *
 *	cc -std=c17 -O2 -pthread -I ROOT $(PeerBench.flags) ROOT/bench/peer/erx_peer_bench.c
 *
 * erXos builds it as a program with ERX_PEER_ERXOS defined (tools/lib/erx/posix_bench.rb),
 * and there it is posix alone: the others need fork or Linux's /proc.
 *
 * Every interval is ticks of one clock: the architecture's system counter where user mode
 * may read it, clock "counter", and otherwise CLOCK_MONOTONIC in nanoseconds, clock
 * "monotonic"; on erXos the counter as erx_fiasco_counter reads it, and where the build
 * defines ERX_PEER_COUNTER (Genode's) the counter without the probe, since whether such a
 * system delivers a refused read as a signal is unverified. Threads are pinned with
 * sched_setaffinity on Linux and erXos and pthread_setaffinity_np on FreeBSD, the one
 * placement call Genode's C library, built from FreeBSD's, also has; that and the
 * wake handshake, which reads B's state from Linux's /proc, are where the file differs by
 * system. The main thread of a native-set or posix
 * benchmark runs on CPU 0, the service's CPU, and the pair its CLOCK line calibrates is
 * CPU 0 and the last, as a native boot's is; an xdomain run is not pinned. A posix run
 * given "unpinned" after its CPU count pins nothing, for a system whose placement call
 * is refused (Genode's): its single-thread cells run wherever the system puts the thread,
 * every cell that times a peer thread, on the same CPU or across CPUs, is unsupported,
 * and its CLOCK line calibrates no pair.
 *
 * An operation the design's counterparts table names no counterpart for, or whose
 * counterpart the system or the machine cannot run, is reported unsupported with the
 * reason, never timed as something else. A setup failure prints a FAILED line and
 * ends the run with no CLOCK line, so the host rejects the run rather than read part of it.
 */

#if defined(__linux__) || defined(ERX_PEER_ERXOS)
#define _GNU_SOURCE
#endif

#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <pthread.h>
#if defined(__FreeBSD__) && !defined(ERX_PEER_ERXOS)
#include <pthread_np.h>
#endif
#include <sched.h>
#include <setjmp.h>
#include <signal.h>
#include <spawn.h>
#include <stdatomic.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <time.h>
#include <unistd.h>

#include <arpa/inet.h>
#include <netinet/in.h>

#include <sys/mman.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <sys/wait.h>

#if defined(ERX_PEER_ERXOS)
#include "liberx/backend/fiasco/log.h"
#elif defined(__FreeBSD__)
#include <sys/param.h>
#include <sys/cpuset.h>
#elif !defined(__linux__)
#error "erx_peer_bench pins threads on Linux, FreeBSD and erXos only"
#endif

#include "test/guest/bench/bench_hist.c"
#include "test/guest/bench/bench_clock.c"
#include "test/guest/bench/bench_periodic.c"
#include "test/guest/bench/bench_window.c"
#include "test/guest/bench/bench_line.c"

#if !defined(ERX_BENCH_FAST_WARMUP) || !defined(ERX_BENCH_FAST_SAMPLES) || !defined(ERX_BENCH_PERIODIC_SAMPLES) || \
    !defined(ERX_BENCH_SUSTAINED_SAMPLES) || !defined(ERX_BENCH_SUSTAINED_WARMUP_MS) ||                              \
    !defined(ERX_BENCH_EXPENSIVE_WARMUP) || !defined(ERX_BENCH_EXPENSIVE_SAMPLES) ||                                 \
    !defined(ERX_PEER_XDOMAIN_BYTES) || !defined(ERX_PEER_XDOMAIN_ENCODED) || !defined(ERX_PEER_RUN_DEADLINE_S) ||   \
    !defined(ERX_PEER_OWN_SAMPLES_MOST)
#error "the build passes the landing profiles' sizes, the operations' own sizes, the xdomain cells' parameters and the run's deadline"
#endif

#define READ_PAIRS	10000u
#define ROUNDS		1000u
#define LINE_BYTES	(65536u + ERX_BENCH_LINE_CHECKSUM_BYTES)
/*
 * The longest piece of a line the program writes, its newline not counted. A longer line
 * is written as its first PIECE_BYTES bytes and then MORE lines, each MORE and at most the
 * next PIECE_BYTES - (sizeof(MORE) - 1) bytes, which the host's reader joins back into the
 * line (docs/design-bench.md, "A benchmark"). Genode's build sets ERX_PEER_PIECE_BYTES
 * from its LOG service's line (GenodeBuild::MACHINE); elsewhere no line is split.
 */
#if defined(ERX_PEER_PIECE_BYTES)
#define PIECE_BYTES	ERX_PEER_PIECE_BYTES
#else
#define PIECE_BYTES	LINE_BYTES
#endif
#define MORE		"MORE "
/* A boot's name, as a typed run is given it. */
#define NAME_DIGITS	32
_Static_assert(PIECE_BYTES > sizeof(MORE) - 1 && PIECE_BYTES <= LINE_BYTES,
    "a piece holds more than its MORE and fits a line");
#define NS_PER_SECOND	UINT64_C(1000000000)
#define MS_PER_SECOND	UINT64_C(1000)
/* A park-deadline period: 1 ms. The first deadline is this many periods after the run starts. */
#define PERIODS_PER_SECOND	UINT64_C(1000)
#define PERIODIC_LEAD	10u
/* B waits this long for a wake; a wait that reaches it lost its wake. */
#define WAKE_PATIENCE_S	1
/* The protect check's child ends with this when its write faults. */
#define FAULTED		3
/* The sample the seeded lost wake's A does not wake, as the native bench root's. */
#ifdef ERX_BENCH_SEED_LOST_WAKE
#define SEED_SKIPPED	(ERX_BENCH_FAST_WARMUP + 3u)
#else
#define SEED_SKIPPED	UINT32_MAX
#endif
/* share-equal's landing cell's parameters, which tools/lib/erx/benches/sched.rb declares. */
#define SHARE_THREADS	4u
#define SHARE_WINDOW_MS	1000u
/*
 * A spinner's gap longer than half of this slice is a lost turn: the slice erXos's root
 * configures, since POSIX schedulers configure none, so a lost turn means the same on
 * every system.
 */
#define SHARE_SLICE_US	UINT64_C(1000)
/*
 * The size of posix's pattern file, and the part every sequential read and write and every
 * pipe-stream write moves; also the largest round trip but xdomain's.
 */
#define PART_BYTES	65536u
#define TRIP_BYTES_MAX	(PART_BYTES > ERX_PEER_XDOMAIN_BYTES ? PART_BYTES : ERX_PEER_XDOMAIN_BYTES)
#define NO_COUNTERPART	"no counterpart named in the design"
#define ONE_CPU		"the machine has one CPU"
#define UNPINNED	"threads are not pinned on this system"
#define WAKE_UNREADABLE	"the blocked state of B is not readable on this system"
#define WRONG_RESULT	"wrong result"
#define MOST_SAMPLES_2(a, b)	((a) > (b) ? (a) : (b))
#define MOST_SAMPLES	\
	MOST_SAMPLES_2(MOST_SAMPLES_2(ERX_BENCH_FAST_SAMPLES, ERX_BENCH_PERIODIC_SAMPLES), \
	    MOST_SAMPLES_2(ERX_BENCH_EXPENSIVE_SAMPLES, ERX_PEER_OWN_SAMPLES_MOST))

/* The run's clock: its name as the lines give it, its frequency and its read. */
static const char *clock_name;
static uint64_t clock_hz;
static uint64_t (*clock_read)(void);

static unsigned cpus;
/* Set by a posix run given "unpinned": no thread is pinned and no cell with a peer runs. */
static bool unpinned;
static const char *benchmark;
static size_t page_bytes;
/*
 * The words the run was given after the program's name, which its CLOCK line reports, and
 * the boot's name a typed run is given last, or NULL (docs/design-bench.md, "The program
 * rows on the board"): given one, the run brackets its lines with naming lines.
 */
static const char *const *given;
static size_t ngiven;
static const char *boot_name;

static char line[LINE_BYTES];
/* Each cell's histogram, which a line carries. */
static erx_bench_hist_t hist;
/* The fast runs' warm-up and the read calibration's deltas, never a cell's. */
static erx_bench_hist_t scratch;
static erx_bench_reads_t read_pairs[READ_PAIRS];
static erx_bench_token_t token;
static erx_bench_round_t rounds[ROUNDS];
static uint64_t samples[MOST_SAMPLES];

/* Ends the run with a FAILED line naming what failed: a setup failure, which prints no cell. */
static _Noreturn void
peer_fail(const char *what)
{
	printf("erx: bench: %s FAILED\n", what);
	fflush(stdout);
	exit(1);
}

static void
peer_say(const char *text)
{
	fputs(text, stdout);
	fflush(stdout);
}

/* The naming line of a typed run's boot, followed by form ("" or " done"). */
static void
peer_name_line(const char *form)
{
	if (printf("erx: bench: boot %s%s\n", boot_name, form) < 0 || fflush(stdout) != 0)
		peer_fail("a line was not written");
}

/*
 * Writes prefix and n bytes of text as one line, given to stdio whole with its newline,
 * which erXos's musl writes in one write: a console can put another writer's line
 * between two writes of a program's line (docs/design-live.md, "Log lines and program
 * output"). prefix and text fill at most PIECE_BYTES, as peer_print_line cuts.
 */
static void
peer_print_piece(const char *prefix, const char *text, size_t n)
{
	static char piece[PIECE_BYTES + 1];
	const size_t head = strlen(prefix);
	const size_t size = head + n + 1;

	memcpy(piece, prefix, head);
	memcpy(piece + head, text, n);
	piece[head + n] = '\n';
	if (fwrite(piece, 1, size, stdout) != size || fflush(stdout) != 0)
		peer_fail("a line was not written");
}

/*
 * Writes the length bytes of line, split into pieces of at most PIECE_BYTES, with stdout
 * locked so no other thread's output lands among its pieces. A line that filled line is
 * one the formatter may have cut.
 */
static void
peer_print_line(size_t length)
{
	const size_t more = PIECE_BYTES - (sizeof(MORE) - 1);
	size_t at = length < PIECE_BYTES ? length : PIECE_BYTES;

	if (length == 0 || length >= sizeof(line) - 1)
		peer_fail("a line did not fit");
	flockfile(stdout);
	peer_print_piece("", line, at);
	while (at < length) {
		const size_t n = length - at < more ? length - at : more;

		peer_print_piece(MORE, line + at, n);
		at += n;
	}
	if (boot_name != NULL)
		peer_name_line("");
	funlockfile(stdout);
}

/* The clocks. */

#if defined(ERX_PEER_ERXOS)
/*
 * erXos's program reads the counter through erx_fiasco_counter, the one read of it a linked
 * program may make, and does not probe: a program on Fiasco catches no signal.
 */
static void
clock_choose(void)
{
	clock_name = "counter";
	clock_hz = erx_fiasco_counter_hz();
	clock_read = erx_fiasco_counter;
}
#else
static uint64_t
monotonic_ns(void)
{
	struct timespec now;

	if (clock_gettime(CLOCK_MONOTONIC, &now) != 0)
		peer_fail("CLOCK_MONOTONIC did not read");
	return ((uint64_t)now.tv_sec * NS_PER_SECOND + (uint64_t)now.tv_nsec);
}

#if defined(__aarch64__)
/* The virtual counter, as erx_fiasco_counter reads it, and its frequency register. */
static uint64_t
counter_ticks(void)
{
	uint64_t ticks;

	__asm__ volatile("isb\n\tmrs %0, cntvct_el0\n\tisb" : "=r"(ticks) : : "memory");
	return (ticks);
}

static uint64_t
counter_frequency(void)
{
	uint64_t frequency;

	__asm__ volatile("mrs %0, cntfrq_el0" : "=r"(frequency));
	return (frequency);
}

#if !defined(ERX_PEER_COUNTER)
static sigjmp_buf counter_trap;

static void
counter_trapped(int signal)
{
	(void)signal;
	siglongjmp(counter_trap, 1);
}

/* Whether user mode may read the counter: a read the system refuses traps as SIGILL. */
static bool
counter_readable(uint64_t *frequency)
{
	struct sigaction trap, old;
	volatile bool readable = false;

	memset(&trap, 0, sizeof(trap));
	trap.sa_handler = counter_trapped;
	sigemptyset(&trap.sa_mask);
	if (sigaction(SIGILL, &trap, &old) != 0)
		peer_fail("SIGILL could not be caught");
	if (sigsetjmp(counter_trap, 1) == 0) {
		*frequency = counter_frequency();
		(void)counter_ticks();
		readable = true;
	}
	if (sigaction(SIGILL, &old, NULL) != 0)
		peer_fail("SIGILL could not be restored");
	return (readable && *frequency != 0);
}
#endif
#endif

static void
clock_choose(void)
{
#if defined(__aarch64__) && defined(ERX_PEER_COUNTER)
	clock_name = "counter";
	clock_hz = counter_frequency();
	clock_read = counter_ticks;
	if (clock_hz == 0)
		peer_fail("the counter's frequency reads 0");
#else
#if defined(__aarch64__)
	uint64_t frequency = 0;

	if (counter_readable(&frequency)) {
		clock_name = "counter";
		clock_hz = frequency;
		clock_read = counter_ticks;
		return;
	}
#endif
	clock_name = "monotonic";
	clock_hz = NS_PER_SECOND;
	clock_read = monotonic_ns;
#endif
}
#endif

/*
 * The probe (docs/design-bench.md, "What a program sees: `posix` and `erl`"), which a
 * cell's untimed first run reads to tell a call the system does not offer from a wrong
 * answer: the call that last failed and either its error or, where invalid is set, the
 * answer it gave that POSIX does not allow or the cell cannot take. Every failure sets
 * call, error and invalid; batch_run clears it, so a failure it reports is its own. Each
 * thread keeps its own, so a peer thread's reads and writes never race with the main
 * thread's record, the one a cell reads.
 */
static _Thread_local struct {
	const char *call;
	int error;
	bool invalid;
	long answer;
} refusal;

/* Whether a call answering -1 and errno on failure succeeded; a failure is kept for the probe. */
static bool
posix_ok(const char *call, long answer)
{
	if (answer != -1)
		return (true);
	refusal.call = call;
	refusal.error = errno;
	refusal.invalid = false;
	return (false);
}

/* Whether a call answering an error number, as pthread's do, succeeded; a failure is kept for the probe. */
static bool
pthread_ok(const char *call, int error)
{
	if (error == 0)
		return (true);
	refusal.call = call;
	refusal.error = error;
	refusal.invalid = false;
	return (false);
}

/* Records call's answer, one POSIX does not allow or the cell cannot take, for the probe; always false. */
static bool
answer_invalid(const char *call, long answer)
{
	refusal.call = call;
	refusal.error = 0;
	refusal.invalid = true;
	refusal.answer = answer;
	return (false);
}

/* Pinning. */

static void
pin_to(unsigned cpu)
{
	if (unpinned)
		return;
#if defined(__linux__) || defined(ERX_PEER_ERXOS)
	cpu_set_t set;

	CPU_ZERO(&set);
	CPU_SET(cpu, &set);
	if (sched_setaffinity(0, sizeof(set), &set) != 0)
		peer_fail("a thread could not be pinned");
#else
	cpuset_t set;

	CPU_ZERO(&set);
	CPU_SET(cpu, &set);
	if (pthread_setaffinity_np(pthread_self(), sizeof(set), &set) != 0)
		peer_fail("a thread could not be pinned");
#endif
}

typedef struct {
	unsigned cpu;
	bool pinned;
	void (*entry)(uint64_t);
	uint64_t index;
} peer_start_t;

static void *
peer_thread_main(void *argument)
{
	const peer_start_t start = *(const peer_start_t *)argument;

	free(argument);
	if (start.pinned)
		pin_to(start.cpu);
	start.entry(start.index);
	return (NULL);
}

/* Starts entry(index) on a new thread, pinned to cpu where pinned is set; a refusal is kept for the probe. */
static bool
thread_try_start(pthread_t *thread, unsigned cpu, bool pinned, void (*entry)(uint64_t), uint64_t index)
{
	peer_start_t *const start = malloc(sizeof(*start));

	if (start == NULL)
		peer_fail("no memory for a thread");
	*start = (peer_start_t){ .cpu = cpu, .pinned = pinned, .entry = entry, .index = index };
	if (pthread_ok("pthread_create", pthread_create(thread, NULL, peer_thread_main, start)))
		return (true);
	free(start);
	return (false);
}

static pthread_t
thread_start(unsigned cpu, bool pinned, void (*entry)(uint64_t), uint64_t index)
{
	pthread_t thread;

	if (!thread_try_start(&thread, cpu, pinned, entry, index))
		peer_fail("no thread");
	return (thread);
}

static pthread_t
peer_thread_start(unsigned cpu, void (*entry)(uint64_t), uint64_t index)
{
	return (thread_start(cpu, true, entry, index));
}

static void
peer_thread_join(pthread_t thread)
{
	if (pthread_join(thread, NULL) != 0)
		peer_fail("a thread could not be joined");
}

/* Cells and the CLOCK line. */

static erx_bench_cell_t
peer_cell(const char *operation, const char *placement)
{
	return ((erx_bench_cell_t){ .benchmark = benchmark, .operation = operation, .load = "idle",
	    .placement = placement, .clock = clock_name, .batch = 1, .frequency_hz = clock_hz, .status = "measured" });
}

static void
peer_print(erx_bench_cell_t cell, const uint64_t *values, size_t n)
{
	erx_bench_sample_t top[ERX_BENCH_LARGEST];

	erx_bench_cell_summarize(&cell, &hist, values, n, top);
	peer_print_line(erx_bench_line_cell(line, sizeof(line), &cell));
}

static void
peer_print_unsupported(const char *operation, const char *placement, const char *reason)
{
	erx_bench_cell_t cell = peer_cell(operation, placement);

	cell.status = "unsupported";
	cell.reason = reason;
	peer_print(cell, NULL, 0);
}

static void
calibrate_b(uint64_t index)
{
	(void)index;
	erx_bench_rounds_b(&token, clock_read, ROUNDS);
}

/* One calibration of the main thread's CPU, 0, against the last, whose side is a new thread. */
static erx_bench_offset_t
calibrate(void)
{
	const pthread_t b = peer_thread_start(cpus - 1, calibrate_b, 0);
	erx_bench_offset_t offset;

	erx_bench_rounds_a(&token, clock_read, rounds, ROUNDS);
	peer_thread_join(b);
	offset = erx_bench_offset(rounds, ROUNDS, erx_bench_read_calibration(read_pairs, READ_PAIRS, &scratch).increment);
	return (offset);
}

static void
print_clock(const erx_bench_pair_t *pair, size_t npairs)
{
	const erx_bench_read_cal_t reads = erx_bench_read_calibration(read_pairs, READ_PAIRS, &scratch);
	/* A timed wait takes its deadline in nanoseconds, so it rounds to one. */
	const erx_bench_calibration_t clock = { .clock = clock_name, .frequency_hz = clock_hz,
	    .increment = reads.increment, .read_cost = reads.read_cost,
	    .wait_rounding = (clock_hz + NS_PER_SECOND - 1) / NS_PER_SECOND, .cycles_per_tick_milli = 0,
	    .pairs = pair, .npairs = npairs, .arguments = given, .narguments = ngiven };

	peer_print_line(erx_bench_line_clock(line, sizeof(line), &clock));
}

/*
 * A one-way cell stamped across CPU 0 and the last under the cross-CPU rule
 * (docs/design-bench.md, "The one clock"): the pair is calibrated before and after sample()
 * fills samples, each sample is corrected by the hull's middle and the hull's half-width
 * is the cell's uncertainty, or the cell is unsupported with the rule's reason. A cell
 * sample() marks failed or unsupported keeps its status, reason and counts, and no
 * samples. Answers the pair for the CLOCK line.
 */
static erx_bench_pair_t
across_cell(erx_bench_cell_t cell, size_t (*sample)(erx_bench_cell_t *cell))
{
	erx_bench_pair_t pair = { .cpus = { 0, cpus - 1 } };
	erx_bench_sample_t top[ERX_BENCH_LARGEST];
	erx_bench_offset_t hull;
	const char *unsupported;
	size_t taken;
	int64_t middle;

	pair.before = calibrate();
	taken = sample(&cell);
	pair.after = calibrate();
	if (strcmp(cell.status, "measured") != 0) {
		peer_print(cell, samples, 0);
		return (pair);
	}
	hull = erx_bench_offset_hull(pair.before, pair.after);
	middle = hull.empty ? 0 : hull.low + (hull.high - hull.low) / 2;
	for (size_t at = 0; at < taken; at++) {
		/* A corrected sample below zero lies within the uncertainty the cell states. */
		const int64_t corrected = (int64_t)samples[at] - middle;

		samples[at] = corrected < 0 ? 0 : (uint64_t)corrected;
	}
	/* The bound is a tenth of the corrected median, as the host holds it. */
	erx_bench_cell_summarize(&cell, &hist, samples, taken, top);
	unsupported = erx_bench_cell_unsupported(true, pair.before, pair.after, erx_bench_hist_median(&hist));
	if (unsupported != NULL) {
		cell.status = "unsupported";
		cell.reason = unsupported;
		peer_print(cell, samples, 0);
		return (pair);
	}
	cell.has_uncertainty = true;
	cell.uncertainty = erx_bench_offset_half_width(hull);
	peer_print(cell, samples, taken);
	return (pair);
}

/*
 * A cell's run (docs/design-bench.md, "Short operations" and "Profiles"). Its operation's
 * steps each answer whether they gave the right result: a batch is prepared untimed, its
 * operations timed back to back and undone untimed. Every run starts with the probe, the
 * operation made once untimed; then a fast run times ERX_BENCH_FAST_WARMUP batches of one
 * and ERX_BENCH_FAST_SAMPLES batches of the size the warm-up's median asks, a sample a
 * batch's mean, and an expensive run its cell's sizes' warm-up operations and then their
 * samples, each timed alone. A run's reason is NULL exactly when it
 * measured. A fast run keeps its total, the ticks its timed batches spanned before any is
 * divided, so the host derives a mean finer than a tick (docs/design-bench.md, "Short
 * operations").
 */
typedef struct {
	bool (*prepare)(uint64_t at);
	bool (*act)(uint64_t at);
	bool (*undo)(uint64_t at);
} peer_op_t;

/*
 * An expensive cell's sizes: the operations it times untimed first, then the samples. A
 * cell runs the expensive profile's landing sizes (EXPENSIVE), or its operation's own
 * where the operation's declaration sets them, which the build passes named after the
 * operation (OWN_SIZES; PeerBench.flags); none of them exceeds MOST_SAMPLES.
 */
typedef struct {
	uint32_t warmup;
	uint32_t samples;
} peer_sizes_t;

static const peer_sizes_t expensive_sizes = { ERX_BENCH_EXPENSIVE_WARMUP, ERX_BENCH_EXPENSIVE_SAMPLES };
#define EXPENSIVE	.sizes = &expensive_sizes
#define OWN_SIZES(NAME)	.sizes = &(const peer_sizes_t){ ERX_PEER_##NAME##_WARMUP, ERX_PEER_##NAME##_SAMPLES }

typedef struct {
	uint64_t batch;
	size_t taken;
	const char *status;
	const char *reason;
	bool has_total;
	uint64_t total;
} peer_run_t;

static bool
nothing(uint64_t at)
{
	(void)at;
	return (true);
}

static bool
batch_run(const peer_op_t *op, uint64_t n, uint64_t *ticks)
{
	uint64_t start;
	bool right = true;

	refusal.call = NULL;
	for (uint64_t at = 0; at < n && right; at++)
		right = op->prepare(at);
	start = clock_read();
	for (uint64_t at = 0; at < n && right; at++)
		right = op->act(at);
	*ticks = clock_read() - start;
	for (uint64_t at = 0; at < n && right; at++)
		right = op->undo(at);
	return (right);
}

/*
 * Why a run failed: the call the main thread last kept and its answer, either one the
 * cell cannot take or a failure with its errno; with no call kept, every call
 * succeeded and the result was wrong.
 */
static const char *
failed_reason(void)
{
	static char reason[112];

	if (refusal.call == NULL)
		return (WRONG_RESULT);
	if (refusal.invalid)
		snprintf(reason, sizeof(reason), "%s answered %ld", refusal.call, refusal.answer);
	else
		snprintf(reason, sizeof(reason), "%s failed with errno %d (%s)", refusal.call, refusal.error,
		    strerror(refusal.error));
	return (reason);
}

/* A probe whose stat of the bench toybox answered ENOENT: the system has none. */
#define NO_TOYBOX	"no bench toybox"

/*
 * A run its probe ended: unsupported where the last refusal was ENOSYS, ENOTSUP or
 * EAFNOSUPPORT, which only socket calls answer (a system without that address family),
 * naming the call; else failed, for failed_reason's reason.
 */
static peer_run_t
probe_refused(void)
{
	static char reason[80];
	const bool lacking = refusal.call != NULL && !refusal.invalid &&
	    (refusal.error == ENOSYS || refusal.error == ENOTSUP || refusal.error == EAFNOSUPPORT);

	if (refusal.call != NULL && strcmp(refusal.call, NO_TOYBOX) == 0 && refusal.error == ENOENT)
		return ((peer_run_t){ .batch = 1, .taken = 0, .status = "unsupported", .reason = NO_TOYBOX });
	if (!lacking)
		return ((peer_run_t){ .batch = 1, .taken = 0, .status = "failed", .reason = failed_reason() });
	snprintf(reason, sizeof(reason), "%s answered %s", refusal.call,
	    refusal.error == ENOSYS ? "ENOSYS" : refusal.error == ENOTSUP ? "ENOTSUP" : "EAFNOSUPPORT");
	return ((peer_run_t){ .batch = 1, .taken = 0, .status = "unsupported", .reason = reason });
}

static peer_run_t
probe(const peer_op_t *op)
{
#if !defined(ERX_PEER_SEED_NO_PROBE)
	{
		uint64_t ticks;

		if (!batch_run(op, 1, &ticks))
			return (probe_refused());
	}
#else
	/* The seeded fault: no probe, so a call the system lacks fails the timed loop instead. */
	(void)op;
#endif
	return ((peer_run_t){ .batch = 1, .taken = 0, .status = "measured", .reason = NULL });
}

static peer_run_t
run_wrong(peer_run_t run)
{
	run.status = "failed";
	run.reason = failed_reason();
	return (run);
}

static peer_run_t
fast_run(const peer_op_t *op)
{
	peer_run_t run = probe(op);
	uint64_t ticks;

	if (run.reason != NULL)
		return (run);
	for (size_t at = 0; at < ERX_BENCH_HIST_BUCKETS; at++)
		scratch.count[at] = 0;
	scratch.samples = 0;
	for (uint32_t warm = 0; warm < ERX_BENCH_FAST_WARMUP; warm++) {
		if (!batch_run(op, 1, &ticks))
			return (run_wrong(run));
		erx_bench_hist_add(&scratch, ticks);
	}
	run.batch = erx_bench_batch_for(erx_bench_hist_median(&scratch));
	run.has_total = true;
	for (; run.taken < ERX_BENCH_FAST_SAMPLES; run.taken++) {
		if (!batch_run(op, run.batch, &ticks))
			return (run_wrong(run));
		samples[run.taken] = ticks / run.batch;
		run.total += ticks;
	}
	return (run);
}

static peer_run_t
expensive_run(const peer_op_t *op, const peer_sizes_t *sizes)
{
	peer_run_t run = probe(op);
	uint64_t ticks;

	if (run.reason != NULL)
		return (run);
	for (uint32_t warm = 0; warm < sizes->warmup; warm++)
		if (!batch_run(op, 1, &ticks))
			return (run_wrong(run));
	for (; run.taken < sizes->samples; run.taken++) {
		if (!batch_run(op, 1, &ticks))
			return (run_wrong(run));
		samples[run.taken] = ticks;
	}
	return (run);
}

/*
 * Prints cell as run left it, failed when its untimed check is false; an expensive cell
 * carries its raw samples, and a measured fast cell its total.
 */
static void
run_print(erx_bench_cell_t cell, peer_run_t run, bool (*check)(void))
{
	cell.batch = run.batch;
	cell.status = run.status;
	cell.reason = run.reason;
	if (run.reason == NULL && check != NULL && !check()) {
		cell.status = "failed";
		cell.reason = "the untimed check failed";
	}
	cell.has_total = run.has_total && cell.reason == NULL;
	cell.total = run.total;
	cell.nraw = cell.raw != NULL ? run.taken : 0;
	peer_print(cell, samples, run.taken);
}

/* Byte streams between two sides: a pipe pair, or a socket pair, and an echo at the far end. */

static bool
read_full(int fd, void *buf, size_t size)
{
	uint8_t *at = buf;

	while (size > 0) {
		const ssize_t got = read(fd, at, size);

		if (got < 0 && errno == EINTR)
			continue;
		if (got <= 0)
			return (got == 0 ? answer_invalid("read", 0) : posix_ok("read", got));
		at += got;
		size -= (size_t)got;
	}
	return (true);
}

static bool
write_full(int fd, const void *buf, size_t size)
{
	const uint8_t *at = buf;

	while (size > 0) {
		const ssize_t put = write(fd, at, size);

		if (put < 0 && errno == EINTR)
			continue;
		if (put <= 0)
			return (put == 0 ? answer_invalid("write", 0) : posix_ok("write", put));
		at += put;
		size -= (size_t)put;
	}
	return (true);
}

/*
 * The near end of a round trip: where the request goes and the reply comes from, the
 * request, and whether each side polls for POLLIN before it reads (posix's poll-rtt).
 */
static int trip_out = -1, trip_in = -1;
static size_t trip_bytes;
static bool trip_polled;
static uint64_t trip_sequence;
static uint8_t trip_request[TRIP_BYTES_MAX];
static uint8_t trip_reply[TRIP_BYTES_MAX];
static uint8_t echo_message[TRIP_BYTES_MAX];

/*
 * poll for POLLIN on fd: poll's answer, -1 with its errno, or 0 when it reported anything
 * but POLLIN, whose revents are kept for the probe.
 */
static int
poll_in(int fd)
{
	struct pollfd ready = { .fd = fd, .events = POLLIN, .revents = 0 };
	const int answer = poll(&ready, 1, -1);

	if (answer == 1 && (ready.revents & POLLIN) == 0) {
		(void)answer_invalid("the revents of poll", ready.revents);
		return (0);
	}
	return (answer);
}

/* Echoes messages of size bytes from in to out until in ends. */
static void
echo(int in, int out, size_t size)
{
#if defined(ERX_PEER_SEED_FLIPPED_REPLY)
	uint64_t echoed = 0;
#endif

	while ((!trip_polled || poll_in(in) == 1) && read_full(in, echo_message, size)) {
#if defined(ERX_PEER_SEED_FLIPPED_REPLY)
		/* The seeded fault: one reply in a hundred has a byte flipped. */
		if (++echoed % 100 == 0)
			echo_message[size - 1] ^= 1;
#endif
		if (!write_full(out, echo_message, size))
			return;
	}
}

/* One round trip: the request out, the reply in, equal to the request, whose first bytes carry its number. */
static bool
round_trip(uint64_t at)
{
	const uint64_t sequence = trip_sequence++;
	int polled = 1;

	(void)at;
	memcpy(trip_request, &sequence, trip_bytes < sizeof(sequence) ? trip_bytes : sizeof(sequence));
	if (!write_full(trip_out, trip_request, trip_bytes))
		return (false);
	if (trip_polled && !posix_ok("poll", polled = poll_in(trip_in)))
		return (false);
	return (polled == 1 && read_full(trip_in, trip_reply, trip_bytes) &&
	    memcmp(trip_reply, trip_request, trip_bytes) == 0);
}

/* An echo thread's ends: it echoes from echo_in to echo_out until echo_in ends. */
static int echo_in = -1, echo_out = -1;

static void
echo_thread(uint64_t index)
{
	(void)index;
	echo(echo_in, echo_out, trip_bytes);
}

/* Pages: each written page holds a seed at its start and its complement at its end. */

static uint8_t *vm_pages[ERX_BENCH_BATCH_MAX];

static void
page_fill(uint8_t *page, uint64_t seed)
{
	const uint64_t last = ~seed;

	memcpy(page, &seed, sizeof(seed));
	memcpy(page + page_bytes - sizeof(last), &last, sizeof(last));
}

static bool
page_holds(const uint8_t *page, uint64_t seed)
{
	uint64_t first, last;

	memcpy(&first, page, sizeof(first));
	memcpy(&last, page + page_bytes - sizeof(last), sizeof(last));
	return (first == seed && last == ~seed);
}

/* A page never written reads zero where page_fill writes. */
static bool
page_blank(const uint8_t *page)
{
	uint64_t first, last;

	memcpy(&first, page, sizeof(first));
	memcpy(&last, page + page_bytes - sizeof(last), sizeof(last));
	return (first == 0 && last == 0);
}

#if !defined(ERX_PEER_ERXOS)
/*
 * A native-set benchmark's cells between its two calibrations of CPU 0 against the last,
 * and its CLOCK line: with no pair on one CPU.
 */
static void
calibrated(void (*cells)(void))
{
	erx_bench_pair_t pair = { .cpus = { 0, cpus - 1 } };

	pin_to(0);
	if (cpus == 1) {
		cells();
		print_clock(NULL, 0);
		return;
	}
	pair.before = calibrate();
	cells();
	pair.after = calibrate();
	print_clock(&pair, 1);
}

/* Times op and prints its cell: failed with a wrong result, or when its untimed check is false. */
static void
fast_cell(const char *operation, const char *placement, const erx_bench_param_t *params, size_t nparams,
    const peer_op_t *op, bool (*check)(void))
{
	erx_bench_cell_t cell = peer_cell(operation, placement);

	cell.params = params;
	cell.nparams = nparams;
	run_print(cell, fast_run(op), check);
}

/*
 * Forks an echo process reading in and writing out, pinned to cpu where pinned is set; it
 * closes the near end, near, so its read ends when the near side's does.
 */
static pid_t
echo_process(int in, int out, int near, unsigned cpu, bool pinned)
{
	const pid_t child = fork();

	if (child < 0)
		peer_fail("no echo process");
	if (child == 0) {
		close(near);
		if (pinned)
			pin_to(cpu);
		echo(in, out, trip_bytes);
		_exit(0);
	}
	return (child);
}

/* Ends the near side's streams and reaps the echo process, which must end with 0. */
static void
echo_reap(pid_t child)
{
	int status;

	close(trip_out);
	close(trip_in);
	trip_out = trip_in = -1;
	while (waitpid(child, &status, 0) < 0)
		if (errno != EINTR)
			peer_fail("the echo process could not be reaped");
	if (!WIFEXITED(status) || WEXITSTATUS(status) != 0)
		peer_fail("the echo process did not end with 0");
}

/*
 * nullcall: getppid for kernel, and an 8-byte round trip over a pair of pipes from CPU 0
 * to an echo on the cell's CPU: an echo thread of this process for root-same-space, an
 * echo process for root-cross-space.
 */

static pid_t parent_pid;

static bool
ppid_call(uint64_t at)
{
	(void)at;
	return (getppid() == parent_pid);
}

/* Opens the request pipe there and the reply pipe back, and the 8-byte request. */
static void
pipes_open(int there[2], int back[2])
{
	if (pipe(there) != 0 || pipe(back) != 0)
		peer_fail("no pipe");
	trip_bytes = 8;
	memset(trip_request, 0xa5, trip_bytes);
}

static const peer_op_t pipe_trip = { nothing, round_trip, nothing };

/* root-same-space: to an echo thread on echo_cpu, which ends when there[1] closes. */
static void
pipe_thread_cell(const char *placement, unsigned echo_cpu)
{
	int there[2], back[2];
	pthread_t thread;

	pipes_open(there, back);
	echo_in = there[0];
	echo_out = back[1];
	thread = peer_thread_start(echo_cpu, echo_thread, 0);
	trip_out = there[1];
	trip_in = back[0];
	fast_cell("root-same-space", placement, NULL, 0, &pipe_trip, NULL);
	close(there[1]);
	peer_thread_join(thread);
	close(there[0]);
	close(back[0]);
	close(back[1]);
	trip_out = trip_in = echo_in = echo_out = -1;
}

/* root-cross-space: to an echo process on echo_cpu. */
static void
pipe_process_cell(const char *placement, unsigned echo_cpu)
{
	int there[2], back[2];
	pid_t child;

	pipes_open(there, back);
	/* The echo holds back[0] too, which it never reads; there[1]'s close alone ends it. */
	child = echo_process(there[0], back[1], there[1], echo_cpu, true);
	close(there[0]);
	close(back[1]);
	trip_out = there[1];
	trip_in = back[0];
	fast_cell("root-cross-space", placement, NULL, 0, &pipe_trip, NULL);
	echo_reap(child);
}

static void
nullcall_cells(void)
{
	static const peer_op_t kernel = { nothing, ppid_call, nothing };

	parent_pid = getppid();
	pipe_thread_cell("service-cpu", 0);
	if (cpus > 1)
		pipe_thread_cell("other-cpu", cpus - 1);
	else
		peer_print_unsupported("root-same-space", "other-cpu", ONE_CPU);
	pipe_process_cell("service-cpu", 0);
	if (cpus > 1)
		pipe_process_cell("other-cpu", cpus - 1);
	else
		peer_print_unsupported("root-cross-space", "other-cpu", ONE_CPU);
	fast_cell("kernel", "same-cpu", NULL, 0, &kernel, NULL);
}

/*
 * vm: one page per operation, over an area of ERX_BENCH_BATCH_MAX pages, each its own
 * anonymous mapping: commit maps it, touch writes it first, protect makes it read-only,
 * decommit frees its memory with madvise. Each cell's untimed check is the native one's
 * where POSIX can make it.
 */


static bool
page_zero(const uint8_t *page)
{
	for (size_t at = 0; at < page_bytes; at++)
		if (page[at] != 0)
			return (false);
	return (true);
}

static bool
map_one(uint64_t at)
{
	void *const page = mmap(NULL, page_bytes, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);

	vm_pages[at] = page == MAP_FAILED ? NULL : page;
	return (vm_pages[at] != NULL);
}

static bool
unmap_one(uint64_t at)
{
	const bool unmapped = munmap(vm_pages[at], page_bytes) == 0;

	vm_pages[at] = NULL;
	return (unmapped);
}

static bool
touch_one(uint64_t at)
{
	page_fill(vm_pages[at], at);
	return (true);
}

static bool
map_touched(uint64_t at)
{
	return (map_one(at) && touch_one(at));
}

static bool
protect_one(uint64_t at)
{
	return (mprotect(vm_pages[at], page_bytes, PROT_READ) == 0);
}

#if defined(__linux__)
static bool
decommit_one(uint64_t at)
{
	return (madvise(vm_pages[at], page_bytes, MADV_DONTNEED) == 0);
}
#endif

/* The committed page reads zero. */
static bool
commit_check(void)
{
	const bool right = map_one(0) && page_zero(vm_pages[0]);

	return (unmap_one(0) && right);
}

/* The first write reads back. */
static bool
touch_check(void)
{
	const bool right = map_touched(0) && page_holds(vm_pages[0], 0);

	return (unmap_one(0) && right);
}

static void
fault_exit(int signal)
{
	(void)signal;
	_exit(FAULTED);
}

/* A write to page, which must fault: the child that makes it ends with FAULTED from its handler. */
static bool
write_faults(uint8_t *page)
{
	const pid_t child = fork();
	int status;

	if (child < 0)
		peer_fail("no process for the protect check");
	if (child == 0) {
		struct sigaction fault;

		memset(&fault, 0, sizeof(fault));
		fault.sa_handler = fault_exit;
		sigemptyset(&fault.sa_mask);
		if (sigaction(SIGSEGV, &fault, NULL) != 0 || sigaction(SIGBUS, &fault, NULL) != 0)
			_exit(1);
		page_fill(page, 1);
		_exit(0);
	}
	while (waitpid(child, &status, 0) < 0)
		if (errno != EINTR)
			peer_fail("the protect check's process could not be reaped");
	return (WIFEXITED(status) && WEXITSTATUS(status) == FAULTED);
}

/* A written page reads back after read-only and back, and a write to a read-only page faults. */
static bool
protect_check(void)
{
	bool right = map_touched(0) && protect_one(0) && page_holds(vm_pages[0], 0) && write_faults(vm_pages[0]) &&
	    mprotect(vm_pages[0], page_bytes, PROT_READ | PROT_WRITE) == 0 && page_holds(vm_pages[0], 0);

	return (unmap_one(0) && right);
}

#if defined(__linux__)
/* The decommitted page reads zero: Linux's MADV_DONTNEED zero-fills a private anonymous page. */
static bool
decommit_check(void)
{
	const bool right = map_touched(0) && decommit_one(0) && page_zero(vm_pages[0]);

	return (unmap_one(0) && right);
}
#endif

static void
vm_cells(void)
{
	static const peer_op_t commit = { nothing, map_one, unmap_one };
	static const peer_op_t touch = { map_one, touch_one, unmap_one };
	static const peer_op_t protect = { map_touched, protect_one, unmap_one };

	peer_print_unsupported("reserve", "service-cpu", NO_COUNTERPART);
	fast_cell("commit", "service-cpu", NULL, 0, &commit, commit_check);
	fast_cell("touch", "service-cpu", NULL, 0, &touch, touch_check);
	fast_cell("protect", "service-cpu", NULL, 0, &protect, protect_check);
#if defined(__linux__)
	{
		static const peer_op_t decommit = { map_touched, decommit_one, unmap_one };

		fast_cell("decommit", "service-cpu", NULL, 0, &decommit, decommit_check);
	}
#else
	/* FreeBSD's MADV_FREE frees a page lazily and leaves its contents undefined. */
	peer_print_unsupported("decommit", "service-cpu", "no madvise here frees a page to zero");
#endif
	peer_print_unsupported("release", "service-cpu", NO_COUNTERPART);
}

/*
 * wake: park-deadline is clock_nanosleep to an absolute CLOCK_MONOTONIC deadline on the
 * sweep's deadlines, on CPU 0; wake-cross-cpu is a thread B on the last CPU blocked on a
 * condition variable, which A on CPU 0 signals once B is waiting, B stamping its return:
 * one sample is B's return stamp less A's stamp before the signal, a one-way interval
 * across the calibrated pair.
 */
/* The CLOCK_MONOTONIC time at which the run's clock reads deadline, rounded up. */
static struct timespec
monotonic_at(uint64_t deadline)
{
	const uint64_t now = clock_read(), base = monotonic_ns();
	const uint64_t ahead = deadline > now ? deadline - now : 0;
	uint64_t ns;
	struct timespec at;

	/* Every deadline is at most PERIODIC_LEAD + 1 periods ahead, so the product fits. */
	ns = base + (ahead * NS_PER_SECOND + clock_hz - 1) / clock_hz;
	at.tv_sec = (time_t)(ns / NS_PER_SECOND);
	at.tv_nsec = (long)(ns % NS_PER_SECOND);
	return (at);
}


static erx_bench_stamp_t stamps[ERX_BENCH_PERIODIC_SAMPLES];
static erx_bench_periodic_t periodic;

static void
park_deadline(void)
{
	const uint64_t period = clock_hz / PERIODS_PER_SECOND, first = clock_read() + PERIODIC_LEAD * period;
	erx_bench_cell_t cell = peer_cell("park-deadline", "service-cpu");
	erx_bench_sample_t top[ERX_BENCH_LARGEST];
	size_t on_time = 0;
	uint32_t k = 0;
	size_t taken = 0;
	bool refused = false;

	while (taken < ERX_BENCH_PERIODIC_SAMPLES && !refused) {
		const struct timespec at = monotonic_at(erx_bench_periodic_deadline(first, period, k));
		int answer;

		while ((answer = clock_nanosleep(CLOCK_MONOTONIC, TIMER_ABSTIME, &at, NULL)) == EINTR)
			continue;
		refused = answer != 0;
		if (refused)
			break;
		stamps[taken] = (erx_bench_stamp_t){ .k = k, .returned = clock_read() };
		k = erx_bench_periodic_next(first, period, k, stamps[taken].returned);
		taken++;
	}
	erx_bench_periodic_classify(first, period, stamps, taken, &periodic);
	for (size_t at = 0; at < taken; at++) {
		const uint64_t deadline = erx_bench_periodic_deadline(first, period, stamps[at].k);

		if (stamps[at].returned >= deadline)
			samples[on_time++] = stamps[at].returned - deadline;
	}
	erx_bench_cell_summarize(&cell, &hist, samples, on_time, top);
	cell.hist = &periodic.late;
	cell.early = periodic.early;
	cell.missed = periodic.missed;
	cell.periodic = &periodic;
	if (refused) {
		cell.status = "failed";
		cell.reason = "clock_nanosleep refused a deadline";
	} else if (periodic.early != 0) {
		cell.status = "failed";
		cell.reason = "early return";
	}
	peer_print_line(erx_bench_line_cell(line, sizeof(line), &cell));
}

#if defined(__linux__)
/*
 * The wake handshake (docs/design-bench.md, the counterparts' C table). Thread B waits for
 * the sequence word to reach each sample's number in pthread_cond_timedwait, its absolute
 * deadline WAKE_PATIENCE_S away on CLOCK_MONOTONIC. Thread A takes the mutex once B has
 * released it into that wait, reads B's state in /proc/self/task/<tid>/stat until it is
 * S, stamps, sets the word, signals, releases the mutex and blocks reading the answer
 * pipe; B stamps its return and writes the stamp, or that its wait timed out, to the
 * pipe. B returning with the word changed is the wake, and ETIMEDOUT a lost wake. FreeBSD
 * shows no thread's state there, so its way to see B blocked is settled with its board
 * package, and until then its wake cells are unsupported (wake_cells).
 */
static struct {
	pthread_mutex_t lock;
	pthread_cond_t poke;	/* B waits on it, on CLOCK_MONOTONIC, for word */
	pthread_cond_t ready;	/* A waits on it for waiting */
	uint32_t waiting;	/* the sample B waits for */
	uint32_t word;		/* the sample A woke B for */
	pid_t b_task;		/* B's thread, as /proc names it */
	int answer[2];		/* the pipe B answers A on */
} shake = { .lock = PTHREAD_MUTEX_INITIALIZER };

/* What B writes A after each sample: its stamp, and whether its wait timed out. */
typedef struct {
	uint64_t stamp;
	bool lost;
} wake_answer_t;

static void
shake_lock(void)
{
	if (pthread_mutex_lock(&shake.lock) != 0)
		peer_fail("the handshake's lock was refused");
}

/* B's side of sample number: publish it, wait for the word, stamp the return. */
static wake_answer_t
b_sample(uint32_t number)
{
	struct timespec patience;
	uint64_t stamp;
	int waited = 0;

	if (clock_gettime(CLOCK_MONOTONIC, &patience) != 0)
		peer_fail("CLOCK_MONOTONIC did not read");
	patience.tv_sec += WAKE_PATIENCE_S;
	shake_lock();
	shake.waiting = number;
	pthread_cond_signal(&shake.ready);
	while (shake.word != number && waited == 0)
		waited = pthread_cond_timedwait(&shake.poke, &shake.lock, &patience);
	stamp = clock_read();
	pthread_mutex_unlock(&shake.lock);
	if (waited != 0 && waited != ETIMEDOUT)
		peer_fail("pthread_cond_timedwait refused its wait");
	/* ETIMEDOUT is a lost wake whatever the word reads by then, as the native park's is. */
	return ((wake_answer_t){ .stamp = stamp, .lost = waited == ETIMEDOUT });
}

/* B: each sample, answered to A; a lost wake ends B's samples. */
static void
wake_b(uint64_t total)
{
	shake_lock();
	shake.b_task = gettid();
	pthread_mutex_unlock(&shake.lock);
	for (uint32_t number = 1; number <= total; number++) {
		const wake_answer_t answer = b_sample(number);

		if (!write_full(shake.answer[1], &answer, sizeof(answer)))
			peer_fail("B's answer was not written");
		if (answer.lost)
			return;
	}
}

/* The state letter of thread task, the field after its command's closing parenthesis. */
static char
task_state(pid_t task)
{
	char path[64], text[512];
	const char *command_end;
	ssize_t got;
	int fd;

	snprintf(path, sizeof(path), "/proc/self/task/%ld/stat", (long)task);
	fd = open(path, O_RDONLY | O_CLOEXEC);
	if (fd < 0)
		peer_fail("B's /proc stat did not open");
	got = read(fd, text, sizeof(text) - 1);
	close(fd);
	if (got <= 0)
		peer_fail("B's /proc stat did not read");
	text[got] = '\0';
	/* The command may hold any byte; the fields after it are numbers. */
	command_end = strrchr(text, ')');
	if (command_end == NULL || command_end[1] != ' ' || command_end[2] == '\0')
		peer_fail("B's /proc stat did not parse");
	return (command_end[2]);
}

/*
 * A's side of sample number: once B waits for it and shows asleep, stamp and, if wake is
 * set, set the word and signal. A holds the lock B gives up only inside its wait, and
 * after giving it up the C library's wait sleeps only in the kernel (musl's
 * pthread_cond_timedwait.c), so S is B asleep there. Answers A's stamp.
 */
static uint64_t
a_sample(uint32_t number, bool wake)
{
	uint64_t poked;

	shake_lock();
	while (shake.waiting != number)
		pthread_cond_wait(&shake.ready, &shake.lock);
	for (const uint64_t patience = clock_read() + clock_hz * WAKE_PATIENCE_S; task_state(shake.b_task) != 'S';) {
		if (clock_read() > patience)
			peer_fail("B never showed asleep in its wait");
		sched_yield();
	}
	poked = clock_read();
	if (wake) {
		shake.word = number;
		pthread_cond_signal(&shake.poke);
	}
	pthread_mutex_unlock(&shake.lock);
	return (poked);
}

/*
 * A: each sample, waking B unless the sample is skip, and B's stamp less A's from the
 * answer pipe. Answers the samples taken after the warm-up, and sets *lost when B's wait
 * timed out.
 */
static size_t
wake_a(uint32_t total, uint32_t skip, uint64_t *raw, bool *lost)
{
	size_t taken = 0;

	*lost = false;
	for (uint32_t number = 1; number <= total; number++) {
		const uint64_t poked = a_sample(number, number != skip);
		wake_answer_t answer;

		if (!read_full(shake.answer[0], &answer, sizeof(answer)))
			peer_fail("B's answer was not read");
		if (answer.lost) {
			*lost = true;
			break;
		}
		if (number > ERX_BENCH_FAST_WARMUP)
			raw[taken++] = answer.stamp - poked;
	}
	return (taken);
}

/* One cell's handshakes with B on b_cpu and A on CPU 0, into samples. */
static size_t
wake_samples(unsigned b_cpu, uint32_t skip, bool *lost)
{
	const uint32_t total = ERX_BENCH_FAST_WARMUP + ERX_BENCH_FAST_SAMPLES;
	pthread_t b;
	size_t taken;

	shake.waiting = shake.word = 0;
	if (pipe(shake.answer) != 0)
		peer_fail("no pipe");
	b = peer_thread_start(b_cpu, wake_b, total);
	taken = wake_a(total, skip, samples, lost);
	peer_thread_join(b);
	close(shake.answer[0]);
	close(shake.answer[1]);
	return (taken);
}

static void
handshake_init(void)
{
	pthread_condattr_t monotonic;

	if (pthread_condattr_init(&monotonic) != 0 || pthread_condattr_setclock(&monotonic, CLOCK_MONOTONIC) != 0 ||
	    pthread_cond_init(&shake.poke, &monotonic) != 0 || pthread_cond_init(&shake.ready, NULL) != 0)
		peer_fail("no condition variable");
	pthread_condattr_destroy(&monotonic);
}

/* wake-same-cpu: A and B both on CPU 0, so one counter stamps both and needs no calibration. */
static void
wake_same_cpu(void)
{
	erx_bench_cell_t cell = peer_cell("wake-same-cpu", "same-cpu");
	bool lost;
	const size_t taken = wake_samples(0, SEED_SKIPPED, &lost);

	if (lost) {
		/* The samples before the lost wake stand: no calibration needs vouching for. */
		cell.status = "failed";
		cell.reason = "lost wake";
		cell.lost = 1;
	}
	peer_print(cell, samples, taken);
}

/* wake-cross-cpu's samples, for across_cell: a lost wake fails the cell. */
static size_t
wake_cross_samples(erx_bench_cell_t *cell)
{
	bool lost;
	const size_t taken = wake_samples(cpus - 1, UINT32_MAX, &lost);

	if (lost) {
		cell->status = "failed";
		cell->reason = "lost wake";
		cell->lost = 1;
	}
	return (taken);
}

#endif

/*
 * The cells after park-deadline, and the CLOCK line. Where B's state cannot be read, the
 * wake cells are unsupported and the pair is still calibrated, so park-deadline imports.
 */
static void
wake_cells(void)
{
	erx_bench_pair_t pair = { .cpus = { 0, cpus - 1 } };

#if defined(__linux__)
	handshake_init();
	wake_same_cpu();
#else
	peer_print_unsupported("wake-same-cpu", "same-cpu", WAKE_UNREADABLE);
#endif
	peer_print_unsupported("trigger-take", "same-cpu", NO_COUNTERPART);
	peer_print_unsupported("trigger-take", "cross-cpu", NO_COUNTERPART);
	if (cpus == 1) {
		peer_print_unsupported("wake-cross-cpu", "cross-cpu", ONE_CPU);
		print_clock(NULL, 0);
		return;
	}
#if defined(__linux__)
	pair = across_cell(peer_cell("wake-cross-cpu", "cross-cpu"), wake_cross_samples);
#else
	pair.before = calibrate();
	peer_print_unsupported("wake-cross-cpu", "cross-cpu", WAKE_UNREADABLE);
	pair.after = calibrate();
#endif
	print_clock(&pair, 1);
}

static void
wake_run(void)
{
	pin_to(0);
	park_deadline();
	wake_cells();
}

/*
 * sched: share-equal's spinners, SHARE_THREADS threads pinned to the last CPU at the
 * default priority, each reading the clock in a loop through the warm-up and the windows,
 * which test/guest/bench/bench_window.c keeps as the native spinners' are. The main thread,
 * on CPU 0, joins them and only then prints the WINDOW lines and the cell, so no line is
 * written while a window runs.
 */

static struct {
	uint64_t start;
	uint64_t first;
	uint64_t window;
} share;
static erx_bench_window_t share_windows[SHARE_THREADS][ERX_BENCH_SUSTAINED_SAMPLES];

static void
share_spinner(uint64_t index)
{
	const uint64_t lost_after = erx_bench_window_lost_after(clock_hz, SHARE_SLICE_US);
	uint64_t last = share.start;

	/* The warm-up keeps only its last read before the first window, so a late start is window 0's gap. */
	for (uint64_t now = clock_read(); now < share.first; now = clock_read())
		last = now;
	for (uint32_t window = 0; window < ERX_BENCH_SUSTAINED_SAMPLES; window++) {
		const uint64_t end = share.first + (uint64_t)(window + 1) * share.window;
		erx_bench_window_t kept = last < end ? (erx_bench_window_t){ 0, 0, 0, 0 } :
		    erx_bench_window_empty(share.window, lost_after);

		while (last < end) {
			const uint64_t now = clock_read();

			erx_bench_window_read(&kept, end - share.window, end, last, now, lost_after);
			last = now;
		}
		share_windows[index][window] = kept;
	}
}

static void
share_equal(void)
{
	static const erx_bench_param_t params[] = { { "threads", NULL, SHARE_THREADS },
		{ "window-ms", NULL, SHARE_WINDOW_MS } };
	erx_bench_cell_t cell = peer_cell("share-equal", "other-cpu");
	pthread_t spinners[SHARE_THREADS];

	cell.params = params;
	cell.nparams = sizeof(params) / sizeof(params[0]);
	cell.windowed = true;
	if (cpus == 1) {
		cell.status = "unsupported";
		cell.reason = ONE_CPU;
		peer_print_line(erx_bench_line_cell(line, sizeof(line), &cell));
		return;
	}
	share.start = clock_read();
	share.first = share.start + clock_hz * ERX_BENCH_SUSTAINED_WARMUP_MS / MS_PER_SECOND;
	share.window = clock_hz * SHARE_WINDOW_MS / MS_PER_SECOND;
	for (uint32_t spinner = 0; spinner < SHARE_THREADS; spinner++)
		spinners[spinner] = peer_thread_start(cpus - 1, share_spinner, spinner);
	for (uint32_t spinner = 0; spinner < SHARE_THREADS; spinner++)
		peer_thread_join(spinners[spinner]);
	for (uint32_t window = 0; window < ERX_BENCH_SUSTAINED_SAMPLES; window++)
		for (uint32_t spinner = 0; spinner < SHARE_THREADS; spinner++)
			peer_print_line(erx_bench_line_window(line, sizeof(line), window, spinner,
			    &share_windows[spinner][window]));
	cell.windows = ERX_BENCH_SUSTAINED_SAMPLES;
	peer_print_line(erx_bench_line_cell(line, sizeof(line), &cell));
}

/*
 * xdomain: a round trip of ERX_PEER_XDOMAIN_BYTES over a UNIX-domain socket pair, to an
 * echo thread of the same process for local-rtt and to an echo process for
 * xdomain-pingpong; neither side is pinned, as a runtime's processes are not. Its CLOCK
 * line calibrates no pair, as an xdomain boot's does not.
 */

static void
xdomain_run(void)
{
	static const erx_bench_param_t params[] = { { "bytes", NULL, ERX_PEER_XDOMAIN_BYTES },
		{ "encoded", NULL, ERX_PEER_XDOMAIN_ENCODED } };
	static const peer_op_t op = { nothing, round_trip, nothing };
	const size_t nparams = sizeof(params) / sizeof(params[0]);
	int ends[2];
	pthread_t thread;
	pid_t child;

	trip_bytes = ERX_PEER_XDOMAIN_BYTES;
	memset(trip_request, 0xa5, trip_bytes);

	if (socketpair(AF_UNIX, SOCK_STREAM, 0, ends) != 0)
		peer_fail("no socket pair");
	echo_in = echo_out = ends[1];
	thread = thread_start(0, false, echo_thread, 0);
	trip_out = trip_in = ends[0];
	fast_cell("local-rtt", "runtime", params, nparams, &op, NULL);
	/* The echo thread's read ends when its peer's end closes. */
	shutdown(ends[0], SHUT_RDWR);
	peer_thread_join(thread);
	close(ends[0]);
	close(ends[1]);

	if (socketpair(AF_UNIX, SOCK_STREAM, 0, ends) != 0)
		peer_fail("no socket pair");
	child = echo_process(ends[1], ends[1], ends[0], 0, false);
	close(ends[1]);
	trip_out = ends[0];
	trip_in = dup(ends[0]);
	if (trip_in < 0)
		peer_fail("no descriptor");
	fast_cell("xdomain-pingpong", "runtime", params, nparams, &op, NULL);
	echo_reap(child);
	print_clock(NULL, 0);
}
#endif

/*
 * posix: what a program sees (docs/design-bench.md, "What a program sees: `posix` and
 * `erl`"). Ordinary POSIX calls and UNIX IPC, the same file on erXos, as a program of
 * root's session, and on the other systems, in the cells tools/lib/erx/benches/posix.rb
 * declares, with the parameters it gives them. The main thread runs on CPU 0; a cell's
 * second thread runs on CPU 0 for same-cpu and on the last CPU for cross-cpu, which on one
 * CPU is unsupported. Each cell's untimed set-up and its calls' first run are its probe:
 * a call answering ENOSYS or ENOTSUP makes it unsupported, naming the call. Its files are
 * in /tmp, each made untimed by the cell that reads it, and removed untimed at the end.
 */

#define POSIX_FILE	"/tmp/erx_peer_bench.file"
#define POSIX_BIG	"/tmp/erx_peer_bench.big"
#define POSIX_COPY	"/tmp/erx_peer_bench.copy"
/* mutex-handoff: A holds the lock this long after B says it is about to lock it. */
#define HANDOFF_WAITS_PER_SECOND	UINT64_C(10000)

/* The pattern every file and stream is made of; and the buffers reads land in. */
static uint8_t pattern[PART_BYTES];
static uint8_t part[PART_BYTES];
static uint8_t part_back[PART_BYTES];

/*
 * One cell: its name, conditions and parameters as the declaration gives them, its
 * sizes (NULL for a fast cell), whether it times a peer thread beside the main one (whose
 * placement means something only where both are pinned), its operation, and its untimed
 * set-up, end and check after the loop, each optional. The numeric parameters reach the acts through
 * posix (posix_load).
 */
typedef struct {
	const char *operation;
	const char *placement;
	const erx_bench_param_t *params;
	size_t nparams;
	const peer_sizes_t *sizes;
	bool peer;
	peer_op_t op;
	bool (*begin)(void);
	void (*end)(void);
	bool (*check)(void);
} posix_cell_t;

/* The running cell's state, set afresh for each cell. */
static struct {
	uint64_t bytes;		/* the bytes parameter */
	uint64_t pages;		/* the pages parameter */
	uint64_t ns;		/* the ns parameter: the sleep asked, which each sample is less */
	uint64_t processes;	/* the processes parameter: a ring's members, this one among them */
	unsigned peer_cpu;	/* the second thread's CPU */
	int fd;			/* the cell's open file, or -1 */
	int lowest;		/* the lowest free descriptor, which open answers first */
	int fds[ERX_BENCH_BATCH_MAX];
	pid_t pid;
	uint64_t last_ns;	/* clock-gettime's last answer */
	int there[2];		/* the pipe A writes to the peer */
	int back[2];		/* the pipe the peer answers on */
	pthread_t peer;
	bool peer_started;
} posix;

static void
posix_load(const posix_cell_t *cell)
{
	posix.bytes = posix.pages = posix.ns = posix.processes = posix.last_ns = 0;
	posix.peer_cpu = strcmp(cell->placement, "cross-cpu") == 0 ? cpus - 1 : 0;
	posix.fd = posix.lowest = -1;
	posix.there[0] = posix.there[1] = posix.back[0] = posix.back[1] = -1;
	posix.peer_started = false;
	for (size_t at = 0; at < cell->nparams; at++) {
		const erx_bench_param_t *const param = &cell->params[at];

		if (param->text != NULL)
			continue;
		if (strcmp(param->name, "bytes") == 0)
			posix.bytes = param->count;
		else if (strcmp(param->name, "pages") == 0)
			posix.pages = param->count;
		else if (strcmp(param->name, "ns") == 0)
			posix.ns = param->count;
		else if (strcmp(param->name, "processes") == 0)
			posix.processes = param->count;
		else
			peer_fail("a posix cell has a parameter no act reads");
	}
}

/* Whether a read or write answered exactly want bytes; a refusal is kept for the probe. */
static bool
posix_full(const char *call, ssize_t answer, uint64_t want)
{
	return (posix_ok(call, (long)answer) && (uint64_t)answer == want);
}

static void
descriptor_drop(int *fd)
{
	if (*fd >= 0)
		close(*fd);
	*fd = -1;
}

/* Trivial calls. */

/* A process ID is a positive integer (POSIX, Definitions, "Process ID"). */
static bool
getpid_begin(void)
{
	posix.pid = getpid();
	return (posix.pid > 0 || answer_invalid("getpid", (long)posix.pid));
}

static bool
getpid_same(uint64_t at)
{
	(void)at;
	return (getpid() == posix.pid);
}

static bool
clock_forward(uint64_t at)
{
	struct timespec now;
	uint64_t ns;

	(void)at;
	if (!posix_ok("clock_gettime", clock_gettime(CLOCK_MONOTONIC, &now)))
		return (false);
	ns = (uint64_t)now.tv_sec * NS_PER_SECOND + (uint64_t)now.tv_nsec;
	if (ns < posix.last_ns)
		return (false);
	posix.last_ns = ns;
	return (true);
}

/* Files. */

/* Writes path afresh: bytes of the pattern, in parts. */
static bool
file_make(const char *path, uint64_t bytes)
{
	const int fd = open(path, O_WRONLY | O_CREAT | O_TRUNC, 0644);
	bool made = posix_ok("open", fd);

	for (uint64_t offset = 0; made && offset < bytes; offset += PART_BYTES)
		made = posix_full("write", write(fd, pattern, PART_BYTES), PART_BYTES);
	if (fd >= 0)
		made = posix_ok("close", close(fd)) && made;
	return (made);
}

static bool
file_open(const char *path, int flags)
{
	posix.fd = open(path, flags, 0644);
	return (posix_ok("open", posix.fd));
}

static void
file_end(void)
{
	descriptor_drop(&posix.fd);
}

static bool
made_begin(void)
{
	return (file_make(POSIX_FILE, PART_BYTES));
}

static bool
read_begin(void)
{
	return (made_begin() && file_open(POSIX_FILE, O_RDONLY));
}

static bool
write_begin(void)
{
	return (made_begin() && file_open(POSIX_FILE, O_RDWR));
}

/* open's and close's: the lowest free descriptor, which every open of the loop starts from. */
static bool
lowest_begin(void)
{
	if (!read_begin())
		return (false);
	posix.lowest = posix.fd;
	file_end();
	return (true);
}

/* The open of a batch's at'th operation: the lowest free descriptor, at above the batch's first. */
static bool
open_lowest(uint64_t at)
{
	posix.fds[at] = open(POSIX_FILE, O_RDONLY);
	return (posix_ok("open", posix.fds[at]) && posix.fds[at] == posix.lowest + (int)at);
}

static bool
close_opened(uint64_t at)
{
#if defined(ERX_PEER_SEED_LEAKED_CLOSE)
	/* The seeded fault: one close in a hundred is skipped, so a later open answers higher. */
	static uint64_t closes;

	if (++closes % 100 == 0)
		return (true);
#endif
	return (posix_ok("close", close(posix.fds[at])));
}

/* After the loop one more open still answers the lowest, so no close left a descriptor behind. */
static bool
lowest_check(void)
{
	const int fd = open(POSIX_FILE, O_RDONLY);
	const bool lowest = fd == posix.lowest;

	if (fd >= 0)
		close(fd);
	return (lowest);
}

static bool
stat_right(const struct stat *st)
{
	return (st->st_size == (off_t)PART_BYTES && S_ISREG(st->st_mode));
}

static bool
fstat_file(uint64_t at)
{
	struct stat st;

	(void)at;
	return (posix_ok("fstat", fstat(posix.fd, &st)) && stat_right(&st));
}

static bool
stat_path(uint64_t at)
{
	struct stat st;

	(void)at;
	return (posix_ok("stat", stat(POSIX_FILE, &st)) && stat_right(&st));
}

static bool
pread_first(uint64_t at)
{
	(void)at;
	return (posix_full("pread", pread(posix.fd, part, posix.bytes, 0), posix.bytes));
}

static bool
pwrite_first(uint64_t at)
{
	(void)at;
	return (posix_full("pwrite", pwrite(posix.fd, pattern, posix.bytes, 0), posix.bytes));
}

/* The bytes the last pread read are the pattern. */
static bool
read_check(void)
{
	return (memcmp(part, pattern, posix.bytes) == 0);
}

/* The bytes written read back. */
static bool
write_check(void)
{
	return (pread(posix.fd, part, posix.bytes, 0) == (ssize_t)posix.bytes && read_check());
}

static bool
big_read_begin(void)
{
	return (file_make(POSIX_BIG, posix.bytes) && file_open(POSIX_BIG, O_RDONLY));
}

static bool
big_write_begin(void)
{
	return (file_open(POSIX_BIG, O_WRONLY | O_CREAT | O_TRUNC));
}

static bool
copy_begin(void)
{
	return (file_make(POSIX_BIG, posix.bytes));
}

static bool
read_through(uint64_t at)
{
	bool right = true;

	(void)at;
	for (uint64_t offset = 0; right && offset < posix.bytes; offset += PART_BYTES)
		right = posix_full("pread", pread(posix.fd, part, PART_BYTES, (off_t)offset), PART_BYTES);
	return (right);
}

static bool
write_through(uint64_t at)
{
	bool right = true;

	(void)at;
	for (uint64_t offset = 0; right && offset < posix.bytes; offset += PART_BYTES)
		right = posix_full("pwrite", pwrite(posix.fd, pattern, PART_BYTES, (off_t)offset), PART_BYTES);
	return (right);
}

/* The big file copied in parts to a truncated second file, both opened and closed. */
static bool
copy_through(uint64_t at)
{
	const int from = open(POSIX_BIG, O_RDONLY), to = open(POSIX_COPY, O_WRONLY | O_CREAT | O_TRUNC, 0644);
	bool right = posix_ok("open", from) && posix_ok("open", to);

	(void)at;
	for (uint64_t offset = 0; right && offset < posix.bytes; offset += PART_BYTES)
		right = posix_full("read", read(from, part, PART_BYTES), PART_BYTES) &&
		    posix_full("write", write(to, part, PART_BYTES), PART_BYTES);
	if (from >= 0)
		right = posix_ok("close", close(from)) && right;
	if (to >= 0)
		right = posix_ok("close", close(to)) && right;
	return (right);
}

/* The copy reads back equal, and no longer. */
static bool
copy_check(void)
{
	const int from = open(POSIX_BIG, O_RDONLY), to = open(POSIX_COPY, O_RDONLY);
	bool equal = from >= 0 && to >= 0;

	for (uint64_t offset = 0; equal && offset < posix.bytes; offset += PART_BYTES)
		equal = pread(from, part, PART_BYTES, (off_t)offset) == PART_BYTES &&
		    pread(to, part_back, PART_BYTES, (off_t)offset) == PART_BYTES && memcmp(part, part_back, PART_BYTES) == 0;
	equal = equal && pread(to, part_back, 1, (off_t)posix.bytes) == 0;
	if (from >= 0)
		close(from);
	if (to >= 0)
		close(to);
	return (equal);
}

/* UNIX IPC: two pipes between A, the main thread, and its peer, a second thread. */

/* Opens the pipes and starts the peer, entry, reading echo_in and answering on echo_out. */
static bool
pipes_peer(void (*entry)(uint64_t))
{
	if (!posix_ok("pipe", pipe(posix.there)) || !posix_ok("pipe", pipe(posix.back)))
		return (false);
	echo_in = posix.there[0];
	echo_out = posix.back[1];
	trip_out = posix.there[1];
	trip_in = posix.back[0];
	posix.peer_started = thread_try_start(&posix.peer, posix.peer_cpu, true, entry, 0);
	return (posix.peer_started);
}

/* Closes A's end of the request pipe, which ends the peer's reads, joins it and closes the rest. */
static void
pipes_end(void)
{
	descriptor_drop(&posix.there[1]);
	if (posix.peer_started)
		peer_thread_join(posix.peer);
	descriptor_drop(&posix.there[0]);
	descriptor_drop(&posix.back[0]);
	descriptor_drop(&posix.back[1]);
	trip_out = trip_in = echo_in = echo_out = -1;
	trip_polled = false;
}

static bool
rtt_begin(void)
{
	if (posix.bytes > sizeof(trip_request))
		peer_fail("a round trip is larger than its buffer");
	trip_bytes = (size_t)posix.bytes;
	memcpy(trip_request, pattern, trip_bytes);
	return (pipes_peer(echo_thread));
}

static bool
poll_begin(void)
{
	trip_polled = true;
	return (rtt_begin());
}

/* pipe-stream: A's parts, each the pattern led by its number, and B's count and checksum. */
static struct {
	uint8_t out[PART_BYTES];
	uint8_t in[PART_BYTES];
	uint64_t sum;			/* the checksum of the stream A writes */
	_Atomic uint64_t got;		/* the bytes B read of its last stream */
	_Atomic uint64_t got_sum;	/* their checksum */
} stream;

/* The checksum of a stream so far, sum, and its next part: order matters, so a part out of place shows. */
static uint64_t
stream_add(uint64_t sum, const uint8_t *next)
{
	uint64_t word, words = 0;

	for (size_t at = 0; at < PART_BYTES; at += sizeof(word)) {
		memcpy(&word, next + at, sizeof(word));
		words += word;
	}
	return (((sum << 1) | (sum >> 63)) + words);
}

/* The checksum of a whole stream of bytes as A writes it: the pattern in parts, each led by its number. */
static uint64_t
stream_expected(uint64_t bytes)
{
	static uint8_t part_made[PART_BYTES];
	uint64_t sum = 0;

	memcpy(part_made, pattern, PART_BYTES);
	for (uint64_t number = 0; number < bytes / PART_BYTES; number++) {
		memcpy(part_made, &number, sizeof(number));
		sum = stream_add(sum, part_made);
	}
	return (sum);
}

/* Reads one stream of bytes from fd in parts; whether it all arrived, and its checksum in *sum. */
static bool
stream_take(int fd, uint64_t bytes, uint64_t *sum)
{
	*sum = 0;
	for (uint64_t got = 0; got < bytes; got += PART_BYTES) {
		if (!read_full(fd, stream.in, PART_BYTES))
			return (false);
		*sum = stream_add(*sum, stream.in);
	}
	return (true);
}

/* A's side of one stream of bytes: every part, the pattern led by its number, written to fd in order. */
static bool
stream_send(int fd, uint64_t bytes)
{
	memcpy(stream.out, pattern, PART_BYTES);
	for (uint64_t number = 0; number < bytes / PART_BYTES; number++) {
#if defined(ERX_PEER_SEED_SWAPPED_PARTS)
		/* The seeded fault: parts 0 and 1 change places, which only the checksum's order shows. */
		const uint64_t sent = number < 2 ? number ^ 1u : number;
#else
		const uint64_t sent = number;
#endif

		memcpy(stream.out, &sent, sizeof(sent));
		if (!write_full(fd, stream.out, PART_BYTES))
			return (false);
	}
	return (true);
}

/* B: reads each stream to its end, keeps its count and checksum, and answers one byte. */
static void
stream_reader(uint64_t index)
{
	const uint8_t answer = 1;
	uint64_t sum;

	(void)index;
	while (stream_take(echo_in, posix.bytes, &sum)) {
		atomic_store(&stream.got, posix.bytes);
		atomic_store(&stream.got_sum, sum);
		if (!write_full(echo_out, &answer, sizeof(answer)))
			return;
	}
}

static bool
stream_begin(void)
{
	stream.sum = stream_expected(posix.bytes);
	atomic_store(&stream.got, 0);
	atomic_store(&stream.got_sum, 0);
	return (pipes_peer(stream_reader));
}

/* A: the stream in parts, then B's answer; B's count and checksum equal A's. */
static bool
stream_one(uint64_t at)
{
	uint8_t answer;

	(void)at;
	return (stream_send(trip_out, posix.bytes) && read_full(trip_in, &answer, sizeof(answer)) && answer == 1 &&
	    atomic_load(&stream.got) == posix.bytes && atomic_load(&stream.got_sum) == stream.sum);
}

/* Threads and time. */

/* cond-pingpong: A and B take turns through one mutex and two condition variables. */
static struct {
	pthread_mutex_t lock;
	pthread_cond_t to_b;
	pthread_cond_t to_a;
	uint64_t turn;	/* odd while B's turn is due, even once B has taken it */
	bool stop;
	bool wrong;	/* B saw a turn out of order */
} pingpong = { .lock = PTHREAD_MUTEX_INITIALIZER, .to_b = PTHREAD_COND_INITIALIZER,
	.to_a = PTHREAD_COND_INITIALIZER };

static void
pingpong_b(uint64_t index)
{
	uint64_t next = 1;

	(void)index;
	pthread_mutex_lock(&pingpong.lock);
	for (;;) {
		while (pingpong.turn % 2 == 0 && !pingpong.stop)
			pthread_cond_wait(&pingpong.to_b, &pingpong.lock);
		if (pingpong.stop)
			break;
		if (pingpong.turn != next)
			pingpong.wrong = true;
		next = pingpong.turn + 2;
		pingpong.turn++;
		pthread_cond_signal(&pingpong.to_a);
	}
	pthread_mutex_unlock(&pingpong.lock);
}

static bool
pingpong_begin(void)
{
	pingpong.turn = 0;
	pingpong.stop = pingpong.wrong = false;
	posix.peer_started = thread_try_start(&posix.peer, posix.peer_cpu, true, pingpong_b, 0);
	return (posix.peer_started);
}

static void
pingpong_end(void)
{
	pthread_mutex_lock(&pingpong.lock);
	pingpong.stop = true;
	pthread_cond_broadcast(&pingpong.to_b);
	pthread_mutex_unlock(&pingpong.lock);
	if (posix.peer_started)
		peer_thread_join(posix.peer);
}

/* One sample: A's turn to B and back, every turn seen in order. */
static bool
pingpong_turn(uint64_t at)
{
	uint64_t mine;
	bool right;

	(void)at;
	if (!pthread_ok("pthread_mutex_lock", pthread_mutex_lock(&pingpong.lock)))
		return (false);
	mine = ++pingpong.turn;
	pthread_cond_signal(&pingpong.to_b);
	while (pingpong.turn == mine)
		pthread_cond_wait(&pingpong.to_a, &pingpong.lock);
	right = pingpong.turn == mine + 1 && !pingpong.wrong;
	pthread_mutex_unlock(&pingpong.lock);
	return (right);
}

static void *
thread_returns(void *argument)
{
	return (argument);
}

static bool
create_join(uint64_t at)
{
	pthread_t thread;
	void *value = NULL;

	(void)at;
	return (pthread_ok("pthread_create", pthread_create(&thread, NULL, thread_returns, &posix)) &&
	    pthread_ok("pthread_join", pthread_join(thread, &value)) && value == &posix);
}

static bool
sleep_once(uint64_t at)
{
#if defined(ERX_PEER_SEED_SHORT_SLEEP)
	/* The seeded fault: half the sleep asked, so every sample is an early return. */
	const uint64_t ns = posix.ns / 2;
#else
	const uint64_t ns = posix.ns;
#endif
	const struct timespec asked = { .tv_sec = (time_t)(ns / NS_PER_SECOND), .tv_nsec = (long)(ns % NS_PER_SECOND) };

	(void)at;
	return (posix_ok("nanosleep", nanosleep(&asked, NULL)));
}

/*
 * A sleep's samples: each interval less the sleep asked, in whole ticks rounded down, so
 * an interval under it is surely an early return, a wrong answer, which is counted and
 * not kept.
 */
static void
sleep_less(erx_bench_cell_t *cell, peer_run_t *run)
{
	const uint64_t asked = posix.ns * clock_hz / NS_PER_SECOND;
	size_t kept = 0;

	for (size_t at = 0; at < run->taken; at++)
		if (samples[at] >= asked)
			samples[kept++] = samples[at] - asked;
	cell->early = run->taken - kept;
	run->taken = kept;
	if (cell->early != 0) {
		run->status = "failed";
		run->reason = "early return";
	}
}

/*
 * mutex-handoff, under the cross-CPU rule: B, on the last CPU, says it is about to lock the
 * mutex A holds; A waits 100 us, stamps and unlocks; B stamps when its lock returns. A
 * sample is B's stamp less A's.
 */
static struct {
	pthread_mutex_t lock;
	_Atomic uint32_t go;	/* the sample A asks B for */
	_Atomic uint32_t about;	/* the sample B is about to lock for */
	_Atomic uint32_t done;	/* the sample B has stamped */
	uint32_t handed;	/* the sample A unlocked for, written under the lock */
	uint64_t stamp;		/* B's stamp, which done publishes */
	_Atomic bool wrong;	/* B did not get the lock A unlocked */
} handoff = { .lock = PTHREAD_MUTEX_INITIALIZER };

static void
handoff_b(uint64_t total)
{
	for (uint32_t number = 1; number <= total; number++) {
		bool locked;

		while (atomic_load(&handoff.go) != number)
			continue;
		atomic_store(&handoff.about, number);
		locked = pthread_mutex_lock(&handoff.lock) == 0;
		handoff.stamp = clock_read();
		if (!locked || handoff.handed != number)
			atomic_store(&handoff.wrong, true);
		if (locked)
			pthread_mutex_unlock(&handoff.lock);
		atomic_store(&handoff.done, number);
	}
}

static uint64_t
handoff_sample(uint32_t number, uint64_t wait)
{
	uint64_t unlocked;

	if (pthread_mutex_lock(&handoff.lock) != 0)
		peer_fail("the handoff's mutex was refused");
	handoff.handed = number;
	atomic_store(&handoff.go, number);
	while (atomic_load(&handoff.about) != number)
		continue;
	for (const uint64_t until = clock_read() + wait; clock_read() < until;)
		continue;
	unlocked = clock_read();
	pthread_mutex_unlock(&handoff.lock);
	while (atomic_load(&handoff.done) != number)
		continue;
	return (handoff.stamp - unlocked);
}

/* The handoff's samples, after its warm-up, for across_cell; B is its probe's call. */
static size_t
handoff_samples(erx_bench_cell_t *cell)
{
	const uint32_t total = ERX_BENCH_FAST_WARMUP + ERX_BENCH_FAST_SAMPLES;
	const uint64_t wait = (clock_hz + HANDOFF_WAITS_PER_SECOND - 1) / HANDOFF_WAITS_PER_SECOND;
	pthread_t b;
	size_t taken = 0;

	atomic_store(&handoff.go, 0);
	atomic_store(&handoff.about, 0);
	atomic_store(&handoff.done, 0);
	atomic_store(&handoff.wrong, false);
	refusal.call = NULL;
	if (!thread_try_start(&b, cpus - 1, true, handoff_b, total)) {
		const peer_run_t run = probe_refused();

		cell->status = run.status;
		cell->reason = run.reason;
		return (0);
	}
	for (uint32_t number = 1; number <= total; number++) {
		const uint64_t sample = handoff_sample(number, wait);

		if (number > ERX_BENCH_FAST_WARMUP)
			samples[taken++] = sample;
	}
	peer_thread_join(b);
	if (atomic_load(&handoff.wrong)) {
		cell->status = "failed";
		cell->reason = WRONG_RESULT;
	}
	return (taken);
}

/* Memory: areas of pages, each its own anonymous private mapping. */

static size_t
area_bytes(void)
{
	return ((size_t)posix.pages * page_bytes);
}

static uint8_t *
area_page(uint64_t area, uint64_t page)
{
	return (vm_pages[area] + page * page_bytes);
}

static bool
area_map(uint64_t at)
{
	void *const area = mmap(NULL, area_bytes(), PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);

	vm_pages[at] = area == MAP_FAILED ? NULL : area;
	return (posix_ok("mmap", area == MAP_FAILED ? -1 : 0));
}

/* Unmaps area at, keeping its address for unmapped. */
static bool
area_unmap(uint64_t at)
{
	return (posix_ok("munmap", munmap(vm_pages[at], area_bytes())));
}

/* Every page of area at reads zero, at both ends. */
static bool
area_blank(uint64_t at)
{
	for (uint64_t page = 0; page < posix.pages; page++)
		if (!page_blank(area_page(at, page)))
			return (false);
	return (true);
}

static bool
area_blank_unmap(uint64_t at)
{
	const bool blank = area_blank(at);

	return (area_unmap(at) && blank);
}

static bool
munmap_act(uint64_t at)
{
#if defined(ERX_PEER_SEED_NOOP_MUNMAP)
	/* The seeded fault: munmap does nothing, so the mprotect after it succeeds. */
	(void)at;
	return (true);
#else
	return (area_unmap(at));
#endif
}

/* mprotect of area at's range fails with ENOMEM, POSIX's answer for an unmapped page. */
static bool
unmapped(uint64_t at)
{
	const int answer = mprotect(vm_pages[at], area_bytes(), PROT_READ);

	if (answer == -1 && errno == ENOMEM)
		return (true);
	/* A refusal is kept for the probe; a success is a munmap that did nothing. */
	(void)posix_ok("mprotect", answer);
	return (false);
}

/* touch: a sample is a page; operation at writes page at % pages of area at / pages. */
static uint64_t touch_written[ERX_BENCH_BATCH_MAX];

static bool
touch_prepare(uint64_t at)
{
	const uint64_t area = at / posix.pages;

	if (at % posix.pages == 0) {
		if (!area_map(area))
			return (false);
		touch_written[area] = 0;
	}
	touch_written[area]++;
	return (true);
}

static bool
touch_page(uint64_t at)
{
	page_fill(area_page(at / posix.pages, at % posix.pages), at);
	return (true);
}

/* At an area's first operation, once every write is done: its pages read back, then it is unmapped. */
static bool
touch_undo(uint64_t at)
{
	const uint64_t area = at / posix.pages;
	bool right = true;

	if (at % posix.pages != 0)
		return (true);
	for (uint64_t page = 0; right && page < touch_written[area]; page++)
		right = page_holds(area_page(area, page), at + page);
	return (area_unmap(area) && right);
}

static bool
area_fill(uint64_t at)
{
	for (uint64_t page = 0; page < posix.pages; page++)
		page_fill(area_page(at, page), page);
	return (true);
}

static bool
map_cycle(uint64_t at)
{
	return (area_map(at) && area_fill(at) && area_unmap(at));
}

/* map-cycle's checks, untimed: the pages read zero, then their writes, and the range is unmapped. */
static bool
cycle_check(void)
{
	bool right = area_map(0) && area_blank(0) && area_fill(0);

	for (uint64_t page = 0; right && page < posix.pages; page++)
		right = page_holds(area_page(0, page), page);
	return (right && area_unmap(0) && unmapped(0));
}

/*
 * Processes, directories and whole workloads (docs/design-bench.md, "Processes", "Files"
 * and "Whole workloads"). A child of the program is the program started again by
 * posix_spawn at ERX_PEER_SELF, where the system's image puts it, in a mode named after
 * CHILD: "main" stamps and writes the stamp and its process id to its standard output, a
 * pipe, "exit" exits EXIT_SELF at once, and "ring" passes a ring's token from its
 * standard input to its output. posix_spawn answers an error number, which is kept for
 * the probe as pthread's are, so on a system whose posix_spawn answers ENOSYS every cell
 * that spawns is unsupported.
 *
 * The workloads run the bench's toybox, the one multicall program at ERX_PEER_TOYBOX
 * (tools/lib/erx/bench_toybox.rb), started with the applet as its first argument, over
 * the corpus tools/lib/erx/bench_corpus.rb generates: a tree of ERX_PEER_CORPUS_DIRS
 * directories of ERX_PEER_CORPUS_FILES files each, of which ERX_PEER_CORPUS_MATCHES hold
 * ERX_PEER_CORPUS_KEY, and its archive. Each cell that runs it begins with a stat of
 * ERX_PEER_TOYBOX, so a system whose image holds no toybox there is unsupported before
 * any spawn, and a spawn that fails once the toybox is there fails its cell.
 */

#if !defined(ERX_PEER_SELF)
#define ERX_PEER_SELF	"/erx_peer_bench"
#endif
#define CHILD		"child"
#define EXIT_SELF	7
#define RING_MOST	8u
#define RING_BYTES_MOST	16384u
#define POSIX_DIR	"/tmp/erx_peer_bench.d"
#define DIR_FILES	1000u
#define DIR_NAME_BYTES	40u
#define TWO_PROCESSES	"a cell stamped by two processes runs in the one-CPU form only"
#define CORPUS_TREE	"/bench/tree"
#define CORPUS_ARCHIVE	"/bench/tree.tar"
#define UNTAR_DIR	"/tmp/erx_peer_bench.untar"
#define PATH_BYTES	256u
#define COUNT_BYTES	32u

extern char **environ;

/* The ring's pipes, member k reading ring.pipes[k - 1] and writing ring.pipes[k], and its children. */
static struct {
	int pipes[RING_MOST][2];
	pid_t pids[RING_MOST];
	unsigned started;	/* the members started, this one among them */
	uint8_t round;		/* the last token sent */
} ring;

/* The memory a ring's member writes before it passes the token on. */
static uint8_t ring_area[RING_BYTES_MOST];

/* The names of the directory rows' files, made untimed by their set-up. */
static char dir_names[DIR_FILES][DIR_NAME_BYTES];

/*
 * Starts path with argv, its standard input in and its output out where each is not -1,
 * every other descriptor of the parent closed by its O_CLOEXEC, and SIGPIPE at its
 * default, as a shell would start it; its id in *pid. Any of posix_spawn's calls failing
 * is posix_spawn's refusal.
 */
static bool
spawned_with_error(pid_t *pid, const char *path, char *const argv[], int in, int out, int err)
{
	posix_spawn_file_actions_t actions;
	posix_spawnattr_t attributes;
	sigset_t pipe_signal;
	int error;

	sigemptyset(&pipe_signal);
	sigaddset(&pipe_signal, SIGPIPE);
	error = posix_spawn_file_actions_init(&actions);
	if (error != 0)
		return (pthread_ok("posix_spawn", error));
	error = posix_spawnattr_init(&attributes);
	if (error != 0) {
		posix_spawn_file_actions_destroy(&actions);
		return (pthread_ok("posix_spawn", error));
	}
	error = posix_spawnattr_setsigdefault(&attributes, &pipe_signal);
	if (error == 0)
		error = posix_spawnattr_setflags(&attributes, POSIX_SPAWN_SETSIGDEF);
	if (error == 0 && in >= 0)
		error = posix_spawn_file_actions_adddup2(&actions, in, 0);
	if (error == 0 && out >= 0)
		error = posix_spawn_file_actions_adddup2(&actions, out, 1);
	if (error == 0 && err >= 0)
		error = posix_spawn_file_actions_adddup2(&actions, err, 2);
	if (error == 0)
		error = posix_spawn(pid, path, &actions, &attributes, argv, environ);
	posix_spawnattr_destroy(&attributes);
	posix_spawn_file_actions_destroy(&actions);
	return (pthread_ok("posix_spawn", error));
}

/* spawned_with_error, the child's standard error the program's own. */
static bool
spawned(pid_t *pid, const char *path, char *const argv[], int in, int out)
{
	return (spawned_with_error(pid, path, argv, in, out, -1));
}

/* Starts the program as a child in mode, given arg where it is not NULL, its standard input in and output out. */
static bool
self_spawn(pid_t *pid, const char *mode, const char *arg, int in, int out)
{
	char *const argv[] = { (char *)"erx_peer_bench", (char *)CHILD, (char *)mode, (char *)arg, NULL };

	return (spawned(pid, ERX_PEER_SELF, argv, in, out));
}

/* Waits for child pid; whether it exited, its status in *status. */
static bool
reaped_status(pid_t pid, int *status)
{
	int raw = 0;
	pid_t got;

	do
		got = waitpid(pid, &raw, 0);
	while (got == -1 && errno == EINTR);
	if (!posix_ok("waitpid", got))
		return (false);
	if (got != pid)
		return (answer_invalid("waitpid", (long)got));
	if (!WIFEXITED(raw))
		return (answer_invalid("waitpid status", (long)raw));
	*status = WEXITSTATUS(raw);
	return (true);
}

/* Waits for child pid; whether it exited with status want. */
static bool
reaped(pid_t pid, int want)
{
	int status;

	return (reaped_status(pid, &status) && (status == want || answer_invalid("the child exit status", status)));
}

/* The clock a spawn-main child stamps with: the parent's, named by clock_choose. */
static uint64_t (*child_clock(const char *name))(void)
{
#if defined(ERX_PEER_ERXOS)
	(void)name;
	return (erx_fiasco_counter);
#elif defined(__aarch64__)
	return (strcmp(name, "counter") == 0 ? counter_ticks : monotonic_ns);
#else
	(void)name;
	return (monotonic_ns);
#endif
}

/* spawn-main's child, given the parent's clock: its stamp first, then its id, both written to its standard output. */
static int
child_main(const char *clock)
{
	const uint64_t stamp = child_clock(clock)();
	const int64_t said[2] = { (int64_t)stamp, (int64_t)getpid() };

	return (write_full(1, said, sizeof(said)) ? 0 : 1);
}

/*
 * A ring's member, given the bytes it writes: each token read from its standard input
 * is passed on to its output after it writes that much of its memory, until the input
 * ends, which the ring's end and a member's death alike make it do.
 */
static int
child_ring(const char *arg)
{
	char *end;
	long bytes;
	uint8_t token;
	ssize_t got;

	errno = 0;
	bytes = strtol(arg, &end, 10);
	if (errno != 0 || end == arg || *end != '\0' || bytes < 0 || bytes > (long)RING_BYTES_MOST)
		return (2);
	while ((got = read(0, &token, 1)) != 0) {
		if (got < 0 && errno == EINTR)
			continue;
		if (got < 0)
			return (1);
		memset(ring_area, token, (size_t)bytes);
		if (!write_full(1, &token, 1))
			return (1);
	}
	return (0);
}

static void pattern_fill(void);

/* A child's byte count argument, 1 to most; 0 for any other text. */
static uint64_t
child_bytes(const char *arg, uint64_t most)
{
	char *end;
	unsigned long long bytes;

	if (arg[0] < '1' || arg[0] > '9')
		return (0);
	errno = 0;
	bytes = strtoull(arg, &end, 10);
	return (errno == 0 && *end == '\0' && bytes <= most ? (uint64_t)bytes : 0);
}

/* rate's pipe-rtt peer, given the message's size: echoes each message from its standard input to its output until the input ends. */
static int
child_echo(const char *arg)
{
	const uint64_t bytes = child_bytes(arg, TRIP_BYTES_MAX);

	if (bytes == 0)
		return (2);
	echo(0, 1, (size_t)bytes);
	return (0);
}

/*
 * tcp-stream's B, given a stream's length in whole parts: reads streams from its standard
 * input and answers each on its output with one byte, 1 where the stream's checksum is
 * the one A's stream has, 0 where it is not; it exits 0 when its input ends.
 */
static int
child_sink(const char *arg)
{
	const uint64_t bytes = child_bytes(arg, UINT64_MAX - PART_BYTES);
	uint64_t want, sum;

	if (bytes == 0 || bytes % PART_BYTES != 0)
		return (2);
	pattern_fill();
	want = stream_expected(bytes);
	while (stream_take(0, bytes, &sum)) {
		const uint8_t answer = sum == want;

		if (!write_full(1, &answer, sizeof(answer)))
			return (1);
	}
	return (0);
}

/* A child's run, argv[1] being CHILD: its mode and its one argument; 2 for any other. */
static int
child_run(int argc, char **argv)
{
	if (argc == 4 && strcmp(argv[2], "main") == 0)
		return (child_main(argv[3]));
	if (argc == 3 && strcmp(argv[2], "exit") == 0)
		return (EXIT_SELF);
	if (argc == 4 && strcmp(argv[2], "ring") == 0)
		return (child_ring(argv[3]));
	if (argc == 4 && strcmp(argv[2], "echo") == 0)
		return (child_echo(argv[3]));
	if (argc == 4 && strcmp(argv[2], "sink") == 0)
		return (child_sink(argv[3]));
	return (2);
}

/* spawn-main's one sample: from the parent's stamp before posix_spawn to the child's first statement. */
static bool
spawn_main_once(uint64_t *ticks)
{
	int64_t said[2];
	int ends[2];
	pid_t pid = -1;
	uint64_t start;
	bool right;

	if (!posix_ok("pipe2", pipe2(ends, O_CLOEXEC)))
		return (false);
	start = clock_read();
	right = self_spawn(&pid, "main", clock_name, -1, ends[1]);
	close(ends[1]);
	right = right && read_full(ends[0], said, sizeof(said));
	close(ends[0]);
	if (pid > 0)
		right = reaped(pid, 0) && right;
	if (!right)
		return (false);
	if (said[1] != (int64_t)pid)
		return (answer_invalid("the child getpid", (long)said[1]));
	if ((uint64_t)said[0] < start)
		return (answer_invalid("the child stamp", (long)said[0]));
	*ticks = (uint64_t)said[0] - start;
	return (true);
}

/*
 * spawn-main, printed beside the table's cells: an expensive cell whose samples two
 * processes stamp, so it runs in the one-CPU form only; its first sample is its probe,
 * as expensive_run's is.
 */
static peer_run_t
spawn_main_run(void)
{
	peer_run_t run = { .batch = 1, .taken = 0, .status = "measured", .reason = NULL };
	uint64_t ticks;

	refusal.call = NULL;
	if (!spawn_main_once(&ticks))
		return (probe_refused());
	for (uint32_t warm = 0; warm < ERX_BENCH_EXPENSIVE_WARMUP; warm++)
		if (!spawn_main_once(&ticks))
			return (run_wrong(run));
	for (; run.taken < ERX_BENCH_EXPENSIVE_SAMPLES; run.taken++) {
		if (!spawn_main_once(&ticks))
			return (run_wrong(run));
		samples[run.taken] = ticks;
	}
	return (run);
}

static void
spawn_main_print(void)
{
	erx_bench_cell_t cell = peer_cell("spawn-main", "same-cpu");

	cell.raw = samples;
	if (cpus != 1) {
		cell.status = "unsupported";
		cell.reason = TWO_PROCESSES;
		peer_print(cell, samples, 0);
		return;
	}
	run_print(cell, spawn_main_run(), NULL);
}

/* spawn-wait of the program itself, which exits EXIT_SELF at once. */
static bool
spawn_wait_self(uint64_t at)
{
	pid_t pid = -1;

	(void)at;
	return (self_spawn(&pid, "exit", NULL, -1, -1) && reaped(pid, EXIT_SELF));
}

/*
 * tcp-stream: one loopback TCP connection, A's end in posix.fd and B's the standard input
 * and output of a child in sink mode, which checks each stream against the checksum it
 * computes itself and answers one byte, 1 where the stream arrived whole and in order.
 */

/*
 * A connected pair of TCP sockets over 127.0.0.1: *near connected through a listener on
 * a port the system chooses, *far the connection the listener accepted, both closed on
 * exec; the listener is closed again. A refusal is kept for the probe.
 */
static bool
tcp_pair(int *near, int *far)
{
	struct sockaddr_in at = { .sin_family = AF_INET, .sin_port = 0 };
	socklen_t length = sizeof(at);
	const int listener = socket(AF_INET, SOCK_STREAM | SOCK_CLOEXEC, 0);
	bool right;

	at.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
	*near = *far = -1;
	if (!posix_ok("socket", listener))
		return (false);
	right = posix_ok("bind", bind(listener, (struct sockaddr *)&at, sizeof(at))) &&
	    posix_ok("listen", listen(listener, 1)) &&
	    posix_ok("getsockname", getsockname(listener, (struct sockaddr *)&at, &length)) &&
	    posix_ok("socket", *near = socket(AF_INET, SOCK_STREAM | SOCK_CLOEXEC, 0)) &&
	    posix_ok("connect", connect(*near, (struct sockaddr *)&at, sizeof(at))) &&
	    posix_ok("accept", *far = accept(listener, NULL, NULL)) &&
	    posix_ok("fcntl", fcntl(*far, F_SETFD, FD_CLOEXEC));
	close(listener);
	return (right);
}

static bool
tcp_stream_begin(void)
{
	char bytes[24];
	int far;
	bool right;

	posix.pid = -1;
	snprintf(bytes, sizeof(bytes), "%llu", (unsigned long long)posix.bytes);
	right = tcp_pair(&posix.fd, &far) && self_spawn(&posix.pid, "sink", bytes, far, far);
	descriptor_drop(&far);
	return (right);
}

/* Closes A's end, which ends B's input, and reaps B, which exits 0 at the end of its input. */
static void
tcp_stream_end(void)
{
	descriptor_drop(&posix.fd);
	if (posix.pid > 0)
		(void)reaped(posix.pid, 0);
	posix.pid = -1;
}

/* A: the stream in parts over the connection, then B's one byte, 1 for a stream whole and in order. */
static bool
tcp_stream_one(uint64_t at)
{
	uint8_t answer;

	(void)at;
	return (stream_send(posix.fd, posix.bytes) && read_full(posix.fd, &answer, sizeof(answer)) &&
	    (answer == 1 || answer_invalid("the stream reader", answer)));
}

/* The directory rows' fresh directory and the names of its files. */
static bool
dir_begin(void)
{
	for (unsigned at = 0; at < DIR_FILES; at++)
		snprintf(dir_names[at], sizeof(dir_names[at]), "%s/f%04u", POSIX_DIR, at);
	return (posix_ok("mkdir", mkdir(POSIX_DIR, 0755)));
}

static void
dir_end(void)
{
	for (unsigned at = 0; at < DIR_FILES; at++)
		(void)unlink(dir_names[at]);
	(void)rmdir(POSIX_DIR);
}

static bool
dir_create(unsigned at)
{
	const int fd = open(dir_names[at], O_WRONLY | O_CREAT | O_EXCL, 0644);

	return (posix_ok("open", fd) && posix_ok("close", close(fd)));
}

/* create-unlink's interval: every file created empty, then every one unlinked. */
static bool
create_unlink(uint64_t at)
{
	bool right = true;

	(void)at;
	for (unsigned file = 0; file < DIR_FILES && right; file++)
		right = dir_create(file);
	for (unsigned file = 0; file < DIR_FILES && right; file++)
		right = posix_ok("unlink", unlink(dir_names[file]));
	return (right);
}

/* readdir's set-up: the directory with its files, made untimed. */
static bool
listed_begin(void)
{
	bool right = dir_begin();

	for (unsigned file = 0; file < DIR_FILES && right; file++)
		right = dir_create(file);
	return (right);
}

/* readdir's interval: the directory read to its end; its names besides . and .. are its files. */
static bool
read_dir(uint64_t at)
{
	DIR *const dir = opendir(POSIX_DIR);
	struct dirent *entry;
	long names = 0;
	bool right;

	(void)at;
	if (dir == NULL)
		return (posix_ok("opendir", -1));
	for (errno = 0; (entry = readdir(dir)) != NULL; errno = 0)
		if (strcmp(entry->d_name, ".") != 0 && strcmp(entry->d_name, "..") != 0)
			names++;
	right = errno == 0 || posix_ok("readdir", -1);
	right = posix_ok("closedir", closedir(dir)) && right;
	return (right && (names == (long)DIR_FILES || answer_invalid("readdir names", names)));
}

/*
 * ctx-ring's set-up: the ring's pipes and its other members, member k reading pipe k - 1
 * and writing pipe k as its standard input and output. This member keeps only the write
 * end of pipe 0 and the read end of the last, so a member that dies ends the ring with
 * an end of input or EPIPE, never a wait.
 */
static bool
ring_begin(void)
{
	char bytes[24];

	ring.started = 1;
	ring.round = 0;
	for (unsigned at = 0; at < RING_MOST; at++)
		ring.pipes[at][0] = ring.pipes[at][1] = -1;
	if (posix.processes < 2 || posix.processes > RING_MOST || posix.bytes > RING_BYTES_MOST)
		peer_fail("a ctx-ring cell's processes or bytes are out of range");
	for (unsigned at = 0; at < posix.processes; at++)
		if (!posix_ok("pipe2", pipe2(ring.pipes[at], O_CLOEXEC)))
			return (false);
	snprintf(bytes, sizeof(bytes), "%llu", (unsigned long long)posix.bytes);
	for (; ring.started < posix.processes; ring.started++) {
		const unsigned k = ring.started;

		if (!self_spawn(&ring.pids[k], "ring", bytes, ring.pipes[k - 1][0], ring.pipes[k][1]))
			return (false);
		descriptor_drop(&ring.pipes[k - 1][0]);
		descriptor_drop(&ring.pipes[k][1]);
	}
	return (true);
}

/* The ring's end: every pipe end this member holds closed, so each member's input ends in turn, and each reaped. */
static void
ring_end(void)
{
	int status;

	for (unsigned at = 0; at < RING_MOST; at++) {
		descriptor_drop(&ring.pipes[at][0]);
		descriptor_drop(&ring.pipes[at][1]);
	}
	for (unsigned at = 1; at < ring.started; at++)
		(void)reaped_status(ring.pids[at], &status);
	ring.started = 0;
}

/* ctx-ring's sample: one round, this member writing its bytes and the token coming back unchanged. */
static bool
ring_round(uint64_t at)
{
	const uint8_t token = (uint8_t)('a' + ring.round++ % 26u);
	uint8_t back;

	(void)at;
	memset(ring_area, token, (size_t)posix.bytes);
	return (write_full(ring.pipes[0][1], &token, 1) &&
	    read_full(ring.pipes[posix.processes - 1][0], &back, 1) &&
	    (back == token || answer_invalid("the ring token", (long)back)));
}

#if !defined(ERX_PEER_TOYBOX) || !defined(ERX_PEER_CORPUS_DIRS) || !defined(ERX_PEER_CORPUS_FILES) || \
    !defined(ERX_PEER_CORPUS_MATCHES) || !defined(ERX_PEER_CORPUS_KEY)
#error "the build passes the bench toybox's path and the corpus's shape (PeerBench.flags)"
#endif

/* The corpus's key and the toybox's path as strings; the build passes each as a bare word, which every build system keeps. */
#define CORPUS_STRING_(word)	#word
#define CORPUS_STRING(word)	CORPUS_STRING_(word)
#define CORPUS_KEY	CORPUS_STRING(ERX_PEER_CORPUS_KEY)
#define TOYBOX		CORPUS_STRING(ERX_PEER_TOYBOX)
#define STDERR_BYTES	512u

/*
 * The applet cells' begin: the bench toybox is there, by a stat of its path, so a
 * system without one is unsupported (NO_TOYBOX) and never a spawn's failure. Seeded with
 * ERX_PEER_SEED_NO_TOYBOX_STAT, the begin finds it whatever the stat says, so on a
 * system without it every sample's spawn fails and the cell is failed, never a number.
 */
static bool
toybox_begin(void)
{
#if defined(ERX_PEER_SEED_NO_TOYBOX_STAT)
	return (true);
#else
	struct stat st;

	if (stat(TOYBOX, &st) == 0)
		return (true);
	(void)posix_ok(errno == ENOENT ? NO_TOYBOX : "stat", -1);
	return (false);
#endif
}

/*
 * Starts the bench's toybox with argv, the applet first and at most five arguments after
 * it, its standard input in, output out and error err where each is not -1; more
 * arguments are refused, never cut.
 */
static bool
applet_spawn(pid_t *pid, char *const argv[], int in, int out, int err)
{
	char *args[8] = { (char *)"toybox" };
	size_t n = 1;

	while (argv[n - 1] != NULL && n < sizeof(args) / sizeof(args[0]) - 1) {
		args[n] = argv[n - 1];
		n++;
	}
	if (argv[n - 1] != NULL)
		return (answer_invalid("applet arguments past five", (long)n));
	args[n] = NULL;
	return (spawned_with_error(pid, TOYBOX, args, in, out, err));
}

/* spawn-wait of toybox's true, which exits 0. */
static bool
spawn_wait_true(uint64_t at)
{
	char *const argv[] = { (char *)"true", NULL };
	pid_t pid = -1;

	(void)at;
	return (applet_spawn(&pid, argv, -1, -1, -1) && reaped(pid, 0));
}

/*
 * Reads the count pipe to its end into text and the stages' shared error pipe to its
 * end, polling both so a stage that fills its error pipe never stalls the pipeline;
 * how many error bytes came in *errors, each passed on to this program's standard error,
 * so a row that fails on them shows what the stage said.
 */
static bool
pipeline_drain(int count, int error, char *text, size_t size, size_t *errors)
{
	struct pollfd fds[2] = { { .fd = count, .events = POLLIN }, { .fd = error, .events = POLLIN } };
	char sink[STDERR_BYTES];
	size_t got = 0;
	bool right = true;

	*errors = 0;
	while (right && (fds[0].fd >= 0 || fds[1].fd >= 0)) {
		if (poll(fds, 2, -1) < 0) {
			right = errno == EINTR || posix_ok("poll", -1);
			continue;
		}
		for (int at = 0; at < 2; at++) {
			char *into = at == 0 ? text + got : sink;
			const size_t room = at == 0 ? size - 1 - got : sizeof(sink);
			ssize_t n;

			if (fds[at].fd < 0 || fds[at].revents == 0)
				continue;
			n = read(fds[at].fd, into, room);
			if (n < 0 && errno != EINTR)
				right = posix_ok("read", -1);
			else if (n == 0 || (at == 0 && room == 0))
				fds[at].fd = -1;
			else if (n > 0 && at == 0)
				got += (size_t)n;
			else if (n > 0) {
				*errors += (size_t)n;
				(void)write(STDERR_FILENO, sink, (size_t)n);
			}
		}
	}
	text[got] = '\0';
	return (right);
}

/*
 * pipeline's interval: toybox find's names to toybox xargs running toybox grep -l, and
 * those to toybox wc -l, from the first spawn to the last waitpid; the count wc prints
 * is the corpus's. Every stage's standard error is one pipe the program drains, which
 * must stay empty: xargs exits 123 where one of its greps exited 1 to 125, which grep
 * does for a batch of names none of which matched, as batches that differ between
 * systems may, and also for an error, which grep reports on its standard error.
 * Seeded with ERX_PEER_SEED_NO_XARGS, find's names go to wc whole, so the count is every
 * file's; with ERX_PEER_SEED_GREP_MISSING, grep is also given a file that does not
 * exist, so xargs exits 123 with grep's complaint on the error pipe.
 */
static bool
pipeline_once(uint64_t at)
{
	char *const find[] = { (char *)"find", (char *)CORPUS_TREE, (char *)"-type", (char *)"f", NULL };
#if defined(ERX_PEER_SEED_GREP_MISSING)
	char *const xargs[] = { (char *)"xargs", (char *)TOYBOX, (char *)"grep", (char *)"-l", (char *)CORPUS_KEY,
	    (char *)CORPUS_TREE "/missing", NULL };
#else
	char *const xargs[] = { (char *)"xargs", (char *)TOYBOX, (char *)"grep", (char *)"-l", (char *)CORPUS_KEY, NULL };
#endif
	char *const wc[] = { (char *)"wc", (char *)"-l", NULL };
	int names[2] = { -1, -1 }, found[2] = { -1, -1 }, count[2] = { -1, -1 }, error[2] = { -1, -1 };
	pid_t pids[3] = { -1, -1, -1 };
	char text[COUNT_BYTES];
	size_t errors = 0;
	int xargs_status = 0;
	char *end;
	long counted;
	bool right;

	(void)at;
	text[0] = '\0';
	right = posix_ok("pipe2", pipe2(names, O_CLOEXEC)) && posix_ok("pipe2", pipe2(found, O_CLOEXEC)) &&
	    posix_ok("pipe2", pipe2(count, O_CLOEXEC)) && posix_ok("pipe2", pipe2(error, O_CLOEXEC)) &&
	    applet_spawn(&pids[0], find, -1, names[1], error[1]) &&
#if defined(ERX_PEER_SEED_NO_XARGS)
	    applet_spawn(&pids[2], wc, names[0], count[1], error[1]);
	(void)xargs;
#else
	    applet_spawn(&pids[1], xargs, names[0], found[1], error[1]) &&
	    applet_spawn(&pids[2], wc, found[0], count[1], error[1]);
#endif
	descriptor_drop(&names[0]);
	descriptor_drop(&names[1]);
	descriptor_drop(&found[0]);
	descriptor_drop(&found[1]);
	descriptor_drop(&count[1]);
	descriptor_drop(&error[1]);
	if (right)
		right = pipeline_drain(count[0], error[0], text, sizeof(text), &errors);
	descriptor_drop(&count[0]);
	descriptor_drop(&error[0]);
	if (pids[0] > 0)
		right = reaped(pids[0], 0) && right;
	if (pids[1] > 0)
		right = reaped_status(pids[1], &xargs_status) &&
		    (xargs_status == 0 || xargs_status == 123 || answer_invalid("xargs exit status", xargs_status)) && right;
	if (pids[2] > 0)
		right = reaped(pids[2], 0) && right;
	if (!right)
		return (false);
	if (errors != 0)
		return (answer_invalid("standard error bytes of the stages", (long)errors));
	counted = strtol(text, &end, 10);
	return ((end != text && strcmp(end, "\n") == 0 && counted == ERX_PEER_CORPUS_MATCHES) ||
	    answer_invalid("wc count", counted));
}

/* Reads path whole into buf, PART_BYTES at most; its length in *n. */
static bool
file_whole(const char *path, uint8_t *buf, size_t *n)
{
	const int fd = open(path, O_RDONLY);
	bool right = posix_ok("open", fd);
	ssize_t got = 1;

	for (*n = 0; right && got > 0 && *n < PART_BYTES; *n += got > 0 ? (size_t)got : 0) {
		got = read(fd, buf + *n, PART_BYTES - *n);
		right = got >= 0 || posix_ok("read", got);
	}
	if (fd >= 0)
		right = posix_ok("close", close(fd)) && right;
	return (right && (*n < PART_BYTES || answer_invalid("a corpus file size", (long)*n)));
}

/* Runs toybox's applet argv to its end; whether it exited 0. */
static bool
applet_run(char *const argv[])
{
	pid_t pid = -1;

	return (applet_spawn(&pid, argv, -1, -1, -1) && reaped(pid, 0));
}

/* untar's fresh directory, made untimed before each extraction. */
static bool
untar_prepare(uint64_t at)
{
	(void)at;
	return (posix_ok("mkdir", mkdir(UNTAR_DIR, 0755)));
}

/*
 * untar's interval: toybox's tar extracting the corpus's archive into the fresh
 * directory. Seeded with ERX_PEER_SEED_LAST_MEMBER_DROPPED, tar leaves the archive's last
 * member out, so untar_undo finds that file missing and names it.
 */
static bool
untar_once(uint64_t at)
{
#if defined(ERX_PEER_SEED_LAST_MEMBER_DROPPED)
	char last[PATH_BYTES];
	char *const tar[] = { (char *)"tar", (char *)"xf", (char *)CORPUS_ARCHIVE, (char *)"-C", (char *)UNTAR_DIR, last,
	    NULL };

	snprintf(last, sizeof(last), "--exclude=d%02u/f%02u", ERX_PEER_CORPUS_DIRS - 1u, ERX_PEER_CORPUS_FILES - 1u);
#else
	char *const tar[] = { (char *)"tar", (char *)"xf", (char *)CORPUS_ARCHIVE, (char *)"-C", (char *)UNTAR_DIR, NULL };
#endif

	(void)at;
	return (applet_run(tar));
}

/* untar's check and removal, untimed: every extracted file's bytes equal the tree's, then rm -r. */
static bool
untar_undo(uint64_t at)
{
	char *const rm[] = { (char *)"rm", (char *)"-r", (char *)UNTAR_DIR, NULL };
	static char which[PATH_BYTES];
	char from[PATH_BYTES], to[PATH_BYTES];
	size_t want = 0, got = 0;
	bool right = true;

	(void)at;
	for (unsigned dir = 0; dir < ERX_PEER_CORPUS_DIRS && right; dir++)
		for (unsigned file = 0; file < ERX_PEER_CORPUS_FILES && right; file++) {
			snprintf(from, sizeof(from), "%s/d%02u/f%02u", CORPUS_TREE, dir, file);
			snprintf(to, sizeof(to), "%s/d%02u/f%02u", UNTAR_DIR, dir, file);
			snprintf(which, sizeof(which), "extracted d%02u f%02u", dir, file);
			right = file_whole(from, part, &want) &&
			    ((file_whole(to, part_back, &got) && want == got && memcmp(part, part_back, want) == 0) ||
			    answer_invalid(which, (long)got));
		}
	return (applet_run(rm) && right);
}

/* untar's end: the directory a failed extraction left, removed. */
static void
untar_end(void)
{
	char *const rm[] = { (char *)"rm", (char *)"-rf", (char *)UNTAR_DIR, NULL };

	(void)applet_run(rm);
}

/* The cells, in tools/lib/erx/benches/posix.rb's order; mutex-handoff, spawn-main and the applets' are posix_run's. */

#define PARAMS(...)							\
	.params = (const erx_bench_param_t[]){ __VA_ARGS__ },		\
	.nparams = sizeof((const erx_bench_param_t[]){ __VA_ARGS__ }) / sizeof(erx_bench_param_t)
#define BYTES(n)	{ .name = "bytes", .count = (n) }
#define PAGES(n)	{ .name = "pages", .count = (n) }
#define PEER_THREAD	{ .name = "peer", .text = "thread" }
#define NS(n)		{ .name = "ns", .count = (n) }
#define PROCESSES(n)	{ .name = "processes", .count = (n) }
#define PROGRAM(text_)	{ .name = "program", .text = (text_) }
#define BIG_BYTES	UINT64_C(16777216)
#define STREAM_BYTES	UINT64_C(67108864)

static const posix_cell_t posix_cells[] = {
	{ "getpid", "same-cpu", .op = { nothing, getpid_same, nothing }, .begin = getpid_begin },
	{ "clock-gettime", "same-cpu", .op = { nothing, clock_forward, nothing } },
	{ "open", "same-cpu", .op = { nothing, open_lowest, close_opened }, .begin = lowest_begin,
	  .check = lowest_check },
	{ "close", "same-cpu", .op = { open_lowest, close_opened, nothing }, .begin = lowest_begin,
	  .check = lowest_check },
	{ "fstat", "same-cpu", .op = { nothing, fstat_file, nothing }, .begin = read_begin, .end = file_end },
	{ "stat", "same-cpu", .op = { nothing, stat_path, nothing }, .begin = made_begin },
	{ "read", "same-cpu", PARAMS(BYTES(4096)), .op = { nothing, pread_first, nothing }, .begin = read_begin,
	  .end = file_end, .check = read_check },
	{ "read", "same-cpu", PARAMS(BYTES(65536)), .op = { nothing, pread_first, nothing }, .begin = read_begin,
	  .end = file_end, .check = read_check },
	{ "write", "same-cpu", PARAMS(BYTES(4096)), .op = { nothing, pwrite_first, nothing }, .begin = write_begin,
	  .end = file_end, .check = write_check },
	{ "write", "same-cpu", PARAMS(BYTES(65536)), .op = { nothing, pwrite_first, nothing }, .begin = write_begin,
	  .end = file_end, .check = write_check },
	{ "read-seq", "same-cpu", PARAMS(BYTES(BIG_BYTES)), EXPENSIVE, .op = { nothing, read_through, nothing },
	  .begin = big_read_begin, .end = file_end },
	{ "write-seq", "same-cpu", PARAMS(BYTES(BIG_BYTES)), EXPENSIVE,
	  .op = { nothing, write_through, nothing }, .begin = big_write_begin, .end = file_end },
	{ "copy", "same-cpu", PARAMS(BYTES(BIG_BYTES)), EXPENSIVE, .op = { nothing, copy_through, nothing },
	  .begin = copy_begin, .check = copy_check },
	{ "pipe-rtt", "same-cpu", PARAMS(PEER_THREAD, BYTES(1)), .op = { nothing, round_trip, nothing },
	  .peer = true, .begin = rtt_begin, .end = pipes_end },
	{ "pipe-rtt", "same-cpu", PARAMS(PEER_THREAD, BYTES(65536)), .op = { nothing, round_trip, nothing },
	  .peer = true, .begin = rtt_begin, .end = pipes_end },
	{ "pipe-rtt", "cross-cpu", PARAMS(PEER_THREAD, BYTES(1)), .op = { nothing, round_trip, nothing },
	  .peer = true, .begin = rtt_begin, .end = pipes_end },
	{ "pipe-rtt", "cross-cpu", PARAMS(PEER_THREAD, BYTES(65536)), .op = { nothing, round_trip, nothing },
	  .peer = true, .begin = rtt_begin, .end = pipes_end },
	{ "poll-rtt", "same-cpu", PARAMS(PEER_THREAD, BYTES(1)), .op = { nothing, round_trip, nothing },
	  .peer = true, .begin = poll_begin, .end = pipes_end },
	{ "pipe-stream", "same-cpu", PARAMS(PEER_THREAD, BYTES(STREAM_BYTES)), EXPENSIVE,
	  .op = { nothing, stream_one, nothing }, .peer = true, .begin = stream_begin, .end = pipes_end },
	{ "cond-pingpong", "same-cpu", .op = { nothing, pingpong_turn, nothing },
	  .peer = true, .begin = pingpong_begin, .end = pingpong_end },
	{ "poll-rtt", "cross-cpu", PARAMS(PEER_THREAD, BYTES(1)), .op = { nothing, round_trip, nothing },
	  .peer = true, .begin = poll_begin, .end = pipes_end },
	{ "pipe-stream", "cross-cpu", PARAMS(PEER_THREAD, BYTES(STREAM_BYTES)), EXPENSIVE,
	  .op = { nothing, stream_one, nothing }, .peer = true, .begin = stream_begin, .end = pipes_end },
	{ "cond-pingpong", "cross-cpu", .op = { nothing, pingpong_turn, nothing },
	  .peer = true, .begin = pingpong_begin, .end = pingpong_end },
	{ "thread-create-join", "same-cpu", .op = { nothing, create_join, nothing } },
	{ "nanosleep", "same-cpu", PARAMS(NS(1000000)), EXPENSIVE,
	  .op = { nothing, sleep_once, nothing } },
	{ "mmap", "same-cpu", PARAMS(PAGES(1)), .op = { nothing, area_map, area_blank_unmap } },
	{ "mmap", "same-cpu", PARAMS(PAGES(64)), .op = { nothing, area_map, area_blank_unmap } },
	{ "munmap", "same-cpu", PARAMS(PAGES(1)), .op = { area_map, munmap_act, unmapped } },
	{ "munmap", "same-cpu", PARAMS(PAGES(64)), .op = { area_map, munmap_act, unmapped } },
	{ "touch", "same-cpu", PARAMS(PAGES(64)), .op = { touch_prepare, touch_page, touch_undo } },
	{ "map-cycle", "same-cpu", PARAMS(PAGES(64)), .op = { nothing, map_cycle, nothing }, .check = cycle_check },
	{ "spawn-wait", "same-cpu", PARAMS(PROGRAM("self")), EXPENSIVE, .op = { nothing, spawn_wait_self, nothing } },
	{ "create-unlink", "same-cpu", EXPENSIVE, .op = { nothing, create_unlink, nothing }, .begin = dir_begin,
	  .end = dir_end },
	{ "readdir", "same-cpu", EXPENSIVE, .op = { nothing, read_dir, nothing }, .begin = listed_begin,
	  .end = dir_end },
	{ "ctx-ring", "same-cpu", PARAMS(PROCESSES(2), BYTES(0)), .op = { nothing, ring_round, nothing }, .peer = true,
	  .begin = ring_begin, .end = ring_end },
	{ "ctx-ring", "same-cpu", PARAMS(PROCESSES(2), BYTES(16384)), .op = { nothing, ring_round, nothing }, .peer = true,
	  .begin = ring_begin, .end = ring_end },
	{ "ctx-ring", "same-cpu", PARAMS(PROCESSES(8), BYTES(0)), .op = { nothing, ring_round, nothing }, .peer = true,
	  .begin = ring_begin, .end = ring_end },
	{ "ctx-ring", "same-cpu", PARAMS(PROCESSES(8), BYTES(16384)), .op = { nothing, ring_round, nothing }, .peer = true,
	  .begin = ring_begin, .end = ring_end },
	{ "tcp-stream", "same-cpu", PARAMS(BYTES(STREAM_BYTES)), EXPENSIVE, .op = { nothing, tcp_stream_one, nothing },
	  .peer = true, .begin = tcp_stream_begin, .end = tcp_stream_end },
};

/*
 * Runs one cell and prints it: unsupported where its threads are not pinned and it times a
 * peer, and on one CPU across CPUs; else as its probe and run leave it.
 */
static void
posix_cell_run(const posix_cell_t *spec)
{
	erx_bench_cell_t cell = peer_cell(spec->operation, spec->placement);
	peer_run_t run;

	cell.params = spec->params;
	cell.nparams = spec->nparams;
	cell.raw = spec->sizes != NULL ? samples : NULL;
	if (unpinned && spec->peer) {
		cell.status = "unsupported";
		cell.reason = UNPINNED;
		peer_print(cell, samples, 0);
		return;
	}
	if (strcmp(spec->placement, "cross-cpu") == 0 && cpus == 1) {
		cell.status = "unsupported";
		cell.reason = ONE_CPU;
		peer_print(cell, samples, 0);
		return;
	}
	posix_load(spec);
	refusal.call = NULL;
	if (spec->begin != NULL && !spec->begin())
		run = probe_refused();
	else
		run = spec->sizes != NULL ? expensive_run(&spec->op, spec->sizes) : fast_run(&spec->op);
	if (run.reason == NULL && posix.ns != 0)
		sleep_less(&cell, &run);
	run_print(cell, run, spec->check);
	if (spec->end != NULL)
		spec->end();
}

/*
 * The cells that run toybox's applets, the command set the workloads compare (the cells'
 * "commands" parameter), run as the table's are; the probe finds a system without it.
 */
#define APPLET_OP(prepare, act, undo)	{ prepare, act, undo }
#define APPLET_END(end)	end
#define COMMANDS	{ .name = "commands", .text = "toybox" }

static const posix_cell_t applet_cells[] = {
	{ "spawn-wait", "same-cpu", PARAMS(PROGRAM("true")), EXPENSIVE,
	  .op = APPLET_OP(nothing, spawn_wait_true, nothing), .begin = toybox_begin },
	{ "pipeline", "same-cpu", PARAMS(COMMANDS), OWN_SIZES(PIPELINE),
	  .op = APPLET_OP(nothing, pipeline_once, nothing), .begin = toybox_begin },
	{ "untar", "same-cpu", PARAMS(COMMANDS), OWN_SIZES(UNTAR),
	  .op = APPLET_OP(untar_prepare, untar_once, untar_undo), .begin = toybox_begin, .end = APPLET_END(untar_end) },
};

static void
applet_cells_run(void)
{
	for (size_t at = 0; at < sizeof(applet_cells) / sizeof(applet_cells[0]); at++)
		posix_cell_run(&applet_cells[at]);
}

/* The pattern every file and stream is made of. */
static void
pattern_fill(void)
{
	for (size_t at = 0; at < sizeof(pattern); at++)
		pattern[at] = (uint8_t)(at * 131u + (at >> 8) + 7u);
}

static void
posix_run(void)
{
	erx_bench_pair_t pair;

	pattern_fill();
	pin_to(0);
	for (size_t at = 0; at < sizeof(posix_cells) / sizeof(posix_cells[0]); at++)
		posix_cell_run(&posix_cells[at]);
	spawn_main_print();
	applet_cells_run();
	/* unlink may be refused where the program layer lacks it; the files then stay in /tmp. */
	(void)unlink(POSIX_FILE);
	(void)unlink(POSIX_BIG);
	(void)unlink(POSIX_COPY);
	if (cpus == 1 || unpinned) {
		peer_print_unsupported("mutex-handoff", "cross-cpu", unpinned ? UNPINNED : ONE_CPU);
		print_clock(NULL, 0);
		return;
	}
	pair = across_cell(peer_cell("mutex-handoff", "cross-cpu"), handoff_samples);
	print_clock(&pair, 1);
}

/*
 * The rate benchmark (docs/design-bench.md, "The construction: a rate cell", "The C rows"): each cell runs
 * one act over and over by one copy, or by one for each CPU the run is given, and counts
 * the passes each copy ends in each window of a fixed plan. Copy 0 is the program; copies
 * 1 to N-1 are the program started with posix_spawn in its copy mode, a pipe from copy 0
 * on standard input and one to copy 0 on standard output. No copy is bound to a CPU. Each
 * copy sets up, writes copy 0 one byte, and waits for the plan's start on its input; at
 * the plan's end it writes its report and exits 0. A row whose act the program does not
 * have is reported unsupported, never left out.
 */

#define RATE_SELF_BYTES	512u
#define RATE_BLOCK_BYTES	UINT64_C(1024)
#define RATE_BUFFER_MAX	4096u
#define RATE_COPIES_MAX	256u
#define RATE_NO_ACT	"erx_peer_bench has no act for this row"
#define RATE_FILE	"/tmp/erx_peer_bench.rate.%u.%c"

#if !defined(ERX_BENCH_RATE_SAMPLES) || !defined(ERX_BENCH_RATE_WARMUP_MS)
#error "the build passes the rate profile's landing sizes"
#endif

/*
 * One rate cell: its operation and parameters as the declaration gives them, n_copies 0
 * for the N-copy form, and its act: set up for a copy, one pass and its check, and the
 * untimed end of the plan, which checks what the passes left and removes the copy's
 * files. A row with no act (act NULL) is reported unsupported.
 */
typedef struct {
	const char *operation;
	uint32_t n_copies;
	uint64_t buffer;
	uint64_t blocks;
	uint64_t scripts;
	uint32_t window_ms;
	bool (*begin)(uint32_t copy);
	bool (*act)(uint64_t pass);
	bool (*end)(uint64_t passes);
} rate_cell_t;

/* What a copy tells copy 0 at the plan's end: whether its passes held, and its windows. */
typedef struct {
	uint32_t failed;	/* 1 when a pass, its set-up or its end failed */
	uint32_t late;		/* 1 when it read the start after the warm-up ended */
	uint64_t late_ticks;	/* how far into window 0 it read the start */
	uint64_t failed_pass;
	uint64_t counts[ERX_BENCH_RATE_SAMPLES];
} rate_report_t;

/* The running copy's state, set afresh for each cell. */
static struct {
	uint64_t bytes;		/* copy-blocks' file length */
	uint64_t buffer;	/* copy-blocks' transfer */
	uint64_t transfers;	/* copy-blocks' transfers per sweep */
	int fds[2];		/* pipe-self's pipe, copy-blocks' files A and B, or pipe-rtt's ends to and from its peer */
	pid_t peer;		/* pipe-rtt's peer, a child in echo mode, or -1 */
	char paths[2][48];	/* copy-blocks' files */
	uint8_t data[RATE_BUFFER_MAX];
} rate;

/* The program's own path, which a copy is started from, and the environment it is given. */
static const char *self_path;
extern char **environ;

static bool
rate_self_begin(uint32_t copy)
{
	(void)copy;
	return (posix_ok("pipe", pipe(rate.fds)));
}

/* Writes 512 bytes, the pass number in the first 8, and reads them back equal. */
static bool
rate_self_act(uint64_t pass)
{
	uint8_t back[RATE_SELF_BYTES];

	memcpy(rate.data, pattern, RATE_SELF_BYTES);
	memcpy(rate.data, &pass, sizeof(pass));
	return (write_full(rate.fds[1], rate.data, RATE_SELF_BYTES) && read_full(rate.fds[0], back, RATE_SELF_BYTES) &&
	    memcmp(back, rate.data, RATE_SELF_BYTES) == 0);
}

static bool
rate_self_end(uint64_t passes)
{
	(void)passes;
	return (close(rate.fds[0]) == 0 && close(rate.fds[1]) == 0);
}

/* The pattern of copy-blocks' file A: each 8-byte word holds its own offset. */
static void
rate_words(uint8_t *buf, uint64_t offset, uint64_t bytes)
{
	for (uint64_t at = 0; at < bytes; at += sizeof(uint64_t)) {
		const uint64_t word = offset + at;

		memcpy(buf + at, &word, sizeof(word));
	}
}

static bool
rate_words_hold(const uint8_t *buf, uint64_t offset, uint64_t bytes)
{
	for (uint64_t at = 0; at < bytes; at += sizeof(uint64_t)) {
		uint64_t word;

		memcpy(&word, buf + at, sizeof(word));
		if (word != offset + at)
			return (false);
	}
	return (true);
}

static bool rate_blocks_end(uint64_t passes);

/* Files A, holding the pattern, and B, empty, of blocks KiB each, under the copy's own names. */
static bool
rate_blocks_begin(uint32_t copy)
{
	bool made = true;

	rate.fds[0] = rate.fds[1] = -1;
	snprintf(rate.paths[0], sizeof(rate.paths[0]), RATE_FILE, copy, 'a');
	snprintf(rate.paths[1], sizeof(rate.paths[1]), RATE_FILE, copy, 'b');
	made = posix_ok("open", rate.fds[0] = open(rate.paths[0], O_RDWR | O_CREAT | O_TRUNC, 0600)) &&
	    posix_ok("open", rate.fds[1] = open(rate.paths[1], O_RDWR | O_CREAT | O_TRUNC, 0600));
	for (uint64_t at = 0; made && at < rate.bytes; at += rate.buffer) {
		rate_words(rate.data, at, rate.buffer);
		made = posix_full("pwrite", pwrite(rate.fds[0], rate.data, rate.buffer, (off_t)at), rate.buffer);
	}
	if (!made) {
		(void)rate_blocks_end(0);
		return (false);
	}
	return (true);
}

/* One transfer: buffer bytes of A at the pass's offset in the sweep, written to B there. */
static bool
rate_blocks_act(uint64_t pass)
{
	const off_t offset = (off_t)((pass % rate.transfers) * rate.buffer);

	return (pread(rate.fds[0], rate.data, rate.buffer, offset) == (ssize_t)rate.buffer &&
	    pwrite(rate.fds[1], rate.data, rate.buffer, offset) == (ssize_t)rate.buffer);
}

/* Finishes the sweep the passes ended in, untimed, so B is whole, then B equals A. */
static bool
rate_blocks_end(uint64_t passes)
{
	bool held = rate.fds[0] >= 0 && rate.fds[1] >= 0;

	for (uint64_t pass = passes; held && pass % rate.transfers != 0; pass++)
		held = rate_blocks_act(pass);
	for (uint64_t at = 0; held && passes > 0 && at < rate.bytes; at += rate.buffer)
		held = pread(rate.fds[1], rate.data, rate.buffer, (off_t)at) == (ssize_t)rate.buffer &&
		    rate_words_hold(rate.data, at, rate.buffer);
	for (int i = 0; i < 2; i++) {
		if (rate.fds[i] >= 0)
			(void)close(rate.fds[i]);
		/* unlink may be refused where the program layer lacks it; the file then stays in /tmp. */
		(void)unlink(rate.paths[i]);
	}
	return (held);
}

/*
 * pipe-rtt: the copy's own peer, the program started in echo mode with pipe 1 as its
 * standard input and pipe 2 as its output; a pass is posix's round_trip of an 8-byte
 * message carrying its sequence number, out through pipe 1 and back through pipe 2.
 */
static bool rate_rtt_end(uint64_t passes);

static bool
rate_rtt_begin(uint32_t copy)
{
	int there[2] = { -1, -1 }, back[2] = { -1, -1 };
	char bytes[24];
	bool started;

	(void)copy;
	rate.peer = -1;
	snprintf(bytes, sizeof(bytes), "%zu", sizeof(uint64_t));
	started = posix_ok("pipe2", pipe2(there, O_CLOEXEC)) && posix_ok("pipe2", pipe2(back, O_CLOEXEC)) &&
	    self_spawn(&rate.peer, "echo", bytes, there[0], back[1]);
	descriptor_drop(&there[0]);
	descriptor_drop(&back[1]);
	rate.fds[0] = trip_out = there[1];
	rate.fds[1] = trip_in = back[0];
	trip_bytes = sizeof(uint64_t);
	trip_sequence = 0;
	trip_polled = false;
	if (!started)
		(void)rate_rtt_end(0);
	return (started);
}

/* Closes pipe 1, which ends the peer's input, and reaps the peer, which exits 0. */
static bool
rate_rtt_end(uint64_t passes)
{
	bool held = true;

	(void)passes;
	descriptor_drop(&rate.fds[0]);
	if (rate.peer > 0)
		held = reaped(rate.peer, 0);
	rate.peer = -1;
	descriptor_drop(&rate.fds[1]);
	trip_out = trip_in = -1;
	return (held);
}

/* spawn-wait: the program started exiting EXIT_SELF and reaped; the set-up's one untimed start is the cell's probe. */
static bool
rate_spawn_begin(uint32_t copy)
{
	(void)copy;
	return (spawn_wait_self(0));
}

static bool
rate_spawn_end(uint64_t passes)
{
	(void)passes;
	return (true);
}

#define RATE_ACT(name, n, ms)	{ name, n, 0, 0, 0, ms, NULL, NULL, NULL }
#define RATE_RTT(n)		{ "pipe-rtt", n, 0, 0, 0, 1000, rate_rtt_begin, round_trip, rate_rtt_end }
#define RATE_SPAWN(n)		{ "spawn-wait", n, 0, 0, 0, 1000, rate_spawn_begin, spawn_wait_self, rate_spawn_end }
#define RATE_SELF(n)		{ "pipe-self", n, 0, 0, 0, 1000, rate_self_begin, rate_self_act, rate_self_end }
#define RATE_BLOCKS(n, buf, blk)	\
	{ "copy-blocks", n, buf, blk, 0, 1000, rate_blocks_begin, rate_blocks_act, rate_blocks_end }

/* rate's cells, as the declaration (tools/lib/erx/benches/rate.rb) gives them. */
static const rate_cell_t rate_cells[] = {
	RATE_SELF(1), RATE_SELF(0),
	RATE_RTT(1), RATE_RTT(0),
	RATE_SPAWN(1), RATE_SPAWN(0),
	RATE_ACT("exec-loop", 1, 1000), RATE_ACT("exec-loop", 0, 1000),
	RATE_BLOCKS(1, 256, 500), RATE_BLOCKS(1, 1024, 2000), RATE_BLOCKS(1, 4096, 8000),
	RATE_BLOCKS(0, 256, 500), RATE_BLOCKS(0, 1024, 2000), RATE_BLOCKS(0, 4096, 8000),
	{ "shell-script", 1, 0, 0, 1, 5000, NULL, NULL, NULL },
	{ "shell-script", 1, 0, 0, 8, 5000, NULL, NULL, NULL },
};

static uint32_t
rate_copies(const rate_cell_t *cell)
{
	return (cell->n_copies == 0 ? cpus : cell->n_copies);
}

/* The cell's state for a copy: copy-blocks' transfer, sweep and file length. */
static void
rate_load(const rate_cell_t *cell)
{
	rate.bytes = cell->blocks * RATE_BLOCK_BYTES;
	rate.buffer = cell->buffer;
	rate.transfers = cell->buffer == 0 ? 0 : rate.bytes / cell->buffer;
}

/*
 * One copy's plan from start: its set-up is done, so it acts until the first read past the
 * plan's end, counting each pass in the window its last read fell in; then the untimed end.
 */
static void
rate_plan_run(const rate_cell_t *cell, uint64_t start, rate_report_t *report)
{
	const erx_bench_rate_plan_t plan = { .first = start + clock_hz * ERX_BENCH_RATE_WARMUP_MS / MS_PER_SECOND,
		.length = clock_hz * cell->window_ms / MS_PER_SECOND, .windows = ERX_BENCH_RATE_SAMPLES };
	const uint64_t began = clock_read();
	uint64_t pass = 0;

	report->late = began >= plan.first;
	report->late_ticks = report->late ? began - plan.first : 0;
	do {
		if (!cell->act(pass)) {
			report->failed = 1;
			report->failed_pass = pass;
			break;
		}
		pass++;
	} while (erx_bench_rate_pass(&plan, report->counts, clock_read()));
	if (!cell->end(report->failed ? 0 : pass) && !report->failed) {
		report->failed = 1;
		report->failed_pass = pass;
	}
}

/* Copy mode: the copy's set-up, its ready byte, the start, its plan and its report. */
static _Noreturn void
rate_copy_main(const rate_cell_t *cell, uint32_t copy)
{
	rate_report_t report;
	uint64_t start;
	const uint8_t ready = 1;

	memset(&report, 0, sizeof(report));
	rate_load(cell);
	if (!cell->begin(copy))
		_exit(3);
	if (!write_full(STDOUT_FILENO, &ready, 1) || !read_full(STDIN_FILENO, &start, sizeof(start))) {
		/* Copy 0 stopped the cell before the start: undo the set-up, its files included. */
		(void)cell->end(0);
		_exit(4);
	}
	rate_plan_run(cell, start, &report);
	_exit(write_full(STDOUT_FILENO, &report, sizeof(report)) ? 0 : 5);
}

/* A started copy: its id and copy 0's ends of its two pipes. */
typedef struct {
	pid_t pid;
	int to;
	int from;
} rate_copy_t;

/*
 * Starts copy number copy of the cell at index: its arguments name the cell and the copy,
 * and its standard input and output are the two pipes. 0, or the error posix_spawn or a
 * pipe answered.
 */
static int
rate_spawn(size_t index, uint32_t copy, rate_copy_t *started)
{
	char cell_arg[16], copy_arg[16];
	char *argv[] = { (char *)self_path, (char *)"rate-copy", cell_arg, copy_arg, NULL };
	posix_spawn_file_actions_t actions;
	int there[2], back[2], error;

	if (pipe(there) != 0)
		return (errno);
	if (pipe(back) != 0) {
		error = errno;
		(void)close(there[0]);
		(void)close(there[1]);
		return (error);
	}
	/* Copy 0's ends stay out of every copy, so a copy's end shows as the end of its pipes. */
	(void)fcntl(there[1], F_SETFD, FD_CLOEXEC);
	(void)fcntl(back[0], F_SETFD, FD_CLOEXEC);
	snprintf(cell_arg, sizeof(cell_arg), "%zu", index);
	snprintf(copy_arg, sizeof(copy_arg), "%u", copy);
	error = posix_spawn_file_actions_init(&actions);
	if (error == 0) {
		error = posix_spawn_file_actions_adddup2(&actions, there[0], STDIN_FILENO);
		if (error == 0)
			error = posix_spawn_file_actions_adddup2(&actions, back[1], STDOUT_FILENO);
		/* The copy keeps its two ends only as its standard input and output. */
		if (error == 0 && there[0] != STDIN_FILENO)
			error = posix_spawn_file_actions_addclose(&actions, there[0]);
		if (error == 0 && back[1] != STDOUT_FILENO)
			error = posix_spawn_file_actions_addclose(&actions, back[1]);
		/* A bare name, as erXos's shell gives argv[0], is found on PATH, as the shell found it. */
		if (error == 0 && strchr(self_path, '/') == NULL)
			error = posix_spawnp(&started->pid, self_path, &actions, NULL, argv, environ);
		else if (error == 0)
			error = posix_spawn(&started->pid, self_path, &actions, NULL, argv, environ);
		(void)posix_spawn_file_actions_destroy(&actions);
	}
	(void)close(there[0]);
	(void)close(back[1]);
	started->to = there[1];
	started->from = back[0];
	if (error != 0) {
		(void)close(there[1]);
		(void)close(back[0]);
	}
	return (error);
}

/* Prints the cell's BENCH line, with status and reason, after its WINDOW lines if any. */
static void
rate_print(const rate_cell_t *cell, const char *status, const char *reason, uint64_t windows)
{
	erx_bench_param_t params[4];
	size_t n = 0;
	erx_bench_cell_t line_cell = peer_cell(cell->operation, "unbound");

	params[n++] = (erx_bench_param_t){ "copies", NULL, rate_copies(cell) };
	if (cell->buffer != 0) {
		params[n++] = (erx_bench_param_t){ "buffer", NULL, cell->buffer };
		params[n++] = (erx_bench_param_t){ "blocks", NULL, cell->blocks };
	}
	if (cell->scripts != 0)
		params[n++] = (erx_bench_param_t){ "scripts", NULL, cell->scripts };
	params[n++] = (erx_bench_param_t){ "window-ms", NULL, cell->window_ms };
	line_cell.params = params;
	line_cell.nparams = n;
	line_cell.windowed = true;
	line_cell.windows = windows;
	line_cell.status = status;
	line_cell.reason = reason;
	peer_print_line(erx_bench_line_cell(line, sizeof(line), &line_cell));
}

/* Waits for a started copy and names how it ended other than by exiting 0, or NULL. */
static const char *
rate_reap(pid_t pid, uint32_t copy)
{
	static char ended[64];
	int status;

	if (waitpid(pid, &status, 0) != pid)
		snprintf(ended, sizeof(ended), "copy %u could not be waited for", copy);
	else if (WIFEXITED(status) && WEXITSTATUS(status) == 0)
		return (NULL);
	else if (WIFEXITED(status))
		snprintf(ended, sizeof(ended), "copy %u exited with status %d", copy, WEXITSTATUS(status));
	else
		snprintf(ended, sizeof(ended), "copy %u ended by signal %d", copy, WIFSIGNALED(status) ? WTERMSIG(status) : 0);
	return (ended);
}

/*
 * One cell: start copies 1 to N-1, the first start its probe; copy 0's own set-up, a
 * probe too; every ready byte; the start, written to every copy; copy 0's plan; every
 * report and every copy's end; then the WINDOW lines, window by window and copy by copy,
 * and the BENCH line.
 */
static void
rate_cell_run(size_t index)
{
	static rate_copy_t started[RATE_COPIES_MAX];
	static rate_report_t reports[RATE_COPIES_MAX];
	static char reason[96];
	const rate_cell_t *cell = &rate_cells[index];
	const uint32_t copies = rate_copies(cell);
	const char *status = "measured", *why = NULL;
	uint32_t spawned = 1;
	bool begun = false;
	uint64_t start;
	uint8_t ready;

	if (cell->act == NULL) {
		rate_print(cell, "unsupported", RATE_NO_ACT, 0);
		return;
	}
	memset(reports, 0, sizeof(reports[0]) * copies);
	rate_load(cell);
	for (; spawned < copies; spawned++) {
		const int error = rate_spawn(index, spawned, &started[spawned]);

		if (error != 0) {
			snprintf(reason, sizeof(reason), "posix_spawn answered %s",
			    error == ENOSYS ? "ENOSYS" : error == ENOTSUP ? "ENOTSUP" : strerror(error));
			status = spawned == 1 && (error == ENOSYS || error == ENOTSUP) ? "unsupported" : "failed";
			why = reason;
			break;
		}
	}
	/* Copy 0's set-up is a probe too: a call the system lacks makes the cell unsupported, naming it. */
	refusal.call = NULL;
	if (why == NULL && !cell->begin(0)) {
		const peer_run_t refused = probe_refused();

		status = refused.status;
		why = refused.reason;
	} else if (why == NULL) {
		begun = true;
	}
	for (uint32_t copy = 1; why == NULL && copy < copies; copy++)
		if (!read_full(started[copy].from, &ready, 1)) {
			snprintf(reason, sizeof(reason), "copy %u ended before it was ready", copy);
			status = "failed", why = reason;
		}
	/* Copy 0's plan ends with its own untimed end; a cell stopped before it undoes the set-up. */
	if (why != NULL && begun)
		(void)cell->end(0);
	if (why == NULL) {
		start = clock_read();
		for (uint32_t copy = 1; copy < copies; copy++)
			(void)write_full(started[copy].to, &start, sizeof(start));
		rate_plan_run(cell, start, &reports[0]);
		for (uint32_t copy = 1; copy < copies; copy++)
			if (!read_full(started[copy].from, &reports[copy], sizeof(reports[copy])) && why == NULL) {
				snprintf(reason, sizeof(reason), "the windows of copy %u did not reach copy 0", copy);
				status = "failed", why = reason;
			}
	}
	for (uint32_t copy = 1; copy < spawned; copy++) {
		const char *ended;

		(void)close(started[copy].to);
		(void)close(started[copy].from);
		ended = rate_reap(started[copy].pid, copy);
		if (ended != NULL && why == NULL) {
			snprintf(reason, sizeof(reason), "%s", ended);
			status = "failed", why = reason;
		}
	}
	for (uint32_t copy = 0; why == NULL && copy < copies; copy++) {
		if (reports[copy].failed) {
			snprintf(reason, sizeof(reason), "copy %u failed pass %llu", copy,
			    (unsigned long long)reports[copy].failed_pass);
			status = "failed", why = reason;
		}
	}
	for (uint32_t copy = 0; why == NULL && copy < copies; copy++) {
		if (reports[copy].late) {
			snprintf(reason, sizeof(reason), "copy %u began %llu ms into window 0", copy,
			    (unsigned long long)(reports[copy].late_ticks * MS_PER_SECOND / clock_hz));
			status = "partial", why = reason;
		}
	}
	if (why != NULL && strcmp(status, "partial") != 0) {
		rate_print(cell, status, why, 0);
		return;
	}
	for (uint32_t window = 0; window < ERX_BENCH_RATE_SAMPLES; window++)
		for (uint32_t copy = 0; copy < copies; copy++)
			peer_print_line(erx_bench_line_rate_window(line, sizeof(line), window, copy,
			    reports[copy].counts[window]));
	rate_print(cell, status, why, ERX_BENCH_RATE_SAMPLES);
}

static void
rate_run(void)
{
	pattern_fill();
	if (cpus > RATE_COPIES_MAX)
		peer_fail("more CPUs than a rate cell has copies");
	for (size_t at = 0; at < sizeof(rate_cells) / sizeof(rate_cells[0]); at++)
		rate_cell_run(at);
	/* The copies are bound to no CPU and the run calibrates no pair. */
	print_clock(NULL, 0);
}

/* Copy mode's arguments: the cell's index and the copy's, each within its bound. */
static long
rate_number(const char *text, unsigned long below)
{
	char *end;
	unsigned long value;

	if (text[0] < '0' || text[0] > '9')
		return (-1);
	errno = 0;
	value = strtoul(text, &end, 10);
	return (errno == 0 && *end == '\0' && value < below ? (long)value : -1);
}

#if !defined(ERX_PEER_ERXOS)
static void nullcall_run(void) { calibrated(nullcall_cells); }
static void vm_run(void) { calibrated(vm_cells); }
static void sched_run(void) { calibrated(share_equal); }
#endif

/*
 * The benchmarks; posix and rate are given the CPU count, and posix may be told to pin
 * nothing; the others ask the system.
 */
static const struct {
	const char *name;
	void (*run)(void);
	bool given_cpus;
} benchmarks[] = {
#if !defined(ERX_PEER_ERXOS)
	{ "nullcall", nullcall_run, false },
	{ "vm", vm_run, false },
	{ "wake", wake_run, false },
	{ "sched", sched_run, false },
	{ "xdomain", xdomain_run, false },
#endif
	{ "posix", posix_run, true },
	{ "rate", rate_run, true },
};

/* Whether text is a boot's name: thirty-two lowercase hexadecimal digits. */
static bool
name_given(const char *text)
{
	size_t n = 0;

	for (; text[n] != '\0'; n++)
		if (!((text[n] >= '0' && text[n] <= '9') || (text[n] >= 'a' && text[n] <= 'f')))
			return (false);
	return (n == NAME_DIGITS);
}

/* The CPU count a posix run is given, 1 to 256, or 0 for any other argument. */
static long
cpus_given(const char *text)
{
#if defined(ERX_PEER_SEED_SYSCONF_CPUS)
	/* The seeded fault: the count the system answers, which on erXos is 1 whatever the machine. */
	(void)text;
	return (sysconf(_SC_NPROCESSORS_ONLN));
#else
	char *end;
	unsigned long count;

	if (text[0] < '1' || text[0] > '9')
		return (0);
	errno = 0;
	count = strtoul(text, &end, 10);
	return (errno == 0 && *end == '\0' && count <= 256 ? (long)count : 0);
#endif
}

int
main(int argc, char **argv)
{
	const size_t count = sizeof(benchmarks) / sizeof(benchmarks[0]);
	const long page = sysconf(_SC_PAGESIZE);
	size_t chosen = count;
	long online = 0;
	int wanted = 2;

	/* A child the posix benchmark started runs its mode and nothing else. */
	if (argc >= 2 && strcmp(argv[1], CHILD) == 0)
		return (child_run(argc, argv));
	self_path = argv[0];
#if defined(__linux__)
	/* Linux's /init mounts /proc and starts the program under another argv[0]. */
	self_path = "/proc/self/exe";
#endif
	if (argc == 4 && strcmp(argv[1], "rate-copy") == 0) {
		const long index = rate_number(argv[2], sizeof(rate_cells) / sizeof(rate_cells[0]));
		const long copy = rate_number(argv[3], RATE_COPIES_MAX);

		if (index < 0 || copy < 1 || rate_cells[index].act == NULL)
			return (2);
		signal(SIGPIPE, SIG_IGN);
		alarm(ERX_PEER_RUN_DEADLINE_S);
		clock_choose();
		pattern_fill();
		rate_copy_main(&rate_cells[index], (uint32_t)copy);
	}
	for (size_t at = 0; argc >= 2 && at < count; at++)
		if (strcmp(argv[1], benchmarks[at].name) == 0)
			chosen = at;
	/*
	 * A run given the CPU count takes it after the name, a posix run "unpinned" after it
	 * (a rate run binds no copy, so it is never told), and a boot's name last.
	 */
	if (chosen < count && benchmarks[chosen].given_cpus) {
		wanted = 3;
		unpinned = argc > wanted && strcmp(benchmarks[chosen].name, "posix") == 0 &&
		    strcmp(argv[wanted], "unpinned") == 0;
		wanted += unpinned;
		if (argc > wanted && name_given(argv[wanted]))
			boot_name = argv[wanted++];
	}
	if (chosen < count && argc == wanted)
		online = benchmarks[chosen].given_cpus ? cpus_given(argv[2]) : 1;
	if (online == 0) {
#if !defined(ERX_PEER_ERXOS)
		fputs("usage: erx_peer_bench nullcall|vm|wake|sched|xdomain\n", stderr);
#endif
		fputs("usage: erx_peer_bench posix CPUS [unpinned] [NAME], CPUS from 1 to 256, NAME 32 hex digits\n",
		    stderr);
		fputs("usage: erx_peer_bench rate CPUS [NAME], CPUS from 1 to 256, NAME 32 hex digits\n", stderr);
		return (2);
	}
	if (!benchmarks[chosen].given_cpus)
		online = sysconf(_SC_NPROCESSORS_ONLN);
	if (online < 1 || online > 256 || page < 64)
		peer_fail("the CPU count or the page size did not read");
	benchmark = benchmarks[chosen].name;
	given = (const char *const *)argv + 1;
	ngiven = (size_t)argc - 1;
	cpus = (unsigned)online;
	page_bytes = (size_t)page;
	/* A write to an echo that ended fails with EPIPE, which the run reports. */
	signal(SIGPIPE, SIG_IGN);
	/* The run ends by SIGALRM at its deadline, so a stalled side ends it with no CLOCK line. */
	alarm(ERX_PEER_RUN_DEADLINE_S);
	clock_choose();
	erx_bench_read_pairs(clock_read, read_pairs, READ_PAIRS);
	if (boot_name != NULL)
		peer_name_line("");
	peer_say("erx: bench: timing\n");
	benchmarks[chosen].run();
	peer_say("erx: bench: done\n");
	if (boot_name != NULL)
		peer_name_line(" done");
	return (0);
}

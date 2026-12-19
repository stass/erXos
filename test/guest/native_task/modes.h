/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

#ifndef ERX_NATIVE_TASK_MODES_H
#define ERX_NATIVE_TASK_MODES_H

#include <stdint.h>

/* What the program does: the root's argument to it. */
#define MODE_SERVICE	1	/* memory, a thread, the JIT alias, a rewrite across CPUs: ends with 0 */
#define MODE_WRITE_RX	2	/* a write through the read-execute alias */
#define MODE_RUN_RW	3	/* a jump into the read-write alias */
#define MODE_NO_JIT	4	/* in a space without ERX_SPACE_JIT: a JIT object is refused */
#define MODE_SPIN_STOP	5	/* a thread spinning on each CPU while the first stops the task */
#define MODE_RACE	6	/* a thread looping on commit while the first faults */
#define MODE_WAIT	7	/* sleeps until the root stops the task */
#define MODE_IRQ_REFUSED	8	/* IRQ calls from a task: a line refused, no handle reaches an object, a doorbell made */
#define MODE_LOG	9	/* forges the root's lines with erx_debug_log: ends with 0 */
#define MODE_WRITE	10	/* writes every byte value through a task's standard output: ends with 0 */
#define MODE_DEVICE_REFUSED	11	/* device memory from a task: a physical or contiguous create refused */
#define MODE_YIELD	12	/* two threads on one CPU hand a count back and forth by yielding: ends with 0 */
#define MODE_MACHINE_END	13	/* erx_machine_end from a task, refused with ERX_ENOTSUP: ends with 0 */
#define MODE_POOL_ROUNDS	14	/* more thread creates, starts and exits than the root's slot pool holds pairs: ends with 0 */
#define MODE_WRITE_REFUSED	15	/* from a task the launcher did not make: the launcher's create and a raw write refused: ends with 0 */
#define MODE_SPIN	16	/* SPIN_THREADS threads spinning on CPU 0 until the root stops the task */
#define MODE_TURNS	17	/* two threads spin on CPU 0: ends with the median turn of one, in us, or a negative status */
#define MODE_SHARE	18	/* recording spinners on one CPU write each window through the task's write: ends with 0 */
#define MODE_CYCLES	19	/* the cycle counter over one second of the system counter: ends with its cycles per tick in thousandths */
#define MODE_CAP_SENT	20	/* a capability sent to the service right after a doorbell's create: refused, the doorbell kept: ends with 0 */
#define MODE_WAKE_ORDER	21	/* two threads asleep until the root's spin while a third spins: ends with their order (WAKE_ORDER_ARGUMENT) */
#define MODE_CEILING	22	/* in a domain of one CPU: spinners, one moved by a raw mask, until the root stops the task (CEILING_ARGUMENT) */
#define MODE_ECHO	23	/* counts on CPU 0 for ECHO_WINDOW_MS: ends with its count, or a negative status */
#define MODE_WRITE_DROPPED	24	/* a write to a page after a protect dropped its write right */
#define MODE_FP_STATE	25	/* FP registers kept across switches and a move to CPU 1: ends with 0 (FP_STATE_ARGUMENT) */

/*
 * The argument names its mode in its low byte; only MODE_SHARE, MODE_WAKE_ORDER, MODE_CEILING and
 * MODE_FP_STATE read the rest, which SHARE_ARGUMENT, WAKE_ORDER_ARGUMENT, CEILING_ARGUMENT and
 * FP_STATE_ARGUMENT pack. SHARE_ARGUMENT packs its
 * spinners, the one CPU they are pinned to, its windows, and each window's length in
 * milliseconds (docs/design-bench.md, "2. `sched`: how a CPU is shared").
 */
#define MODE_BITS	UINT64_C(0xff)
#define SHARE_ARGUMENT(spinners, cpu, windows, window_ms)						\
	((uint64_t)MODE_SHARE | (uint64_t)(spinners) << 8 | (uint64_t)(cpu) << 16 | (uint64_t)(windows) << 24 |	\
	    (uint64_t)(window_ms) << 32)
#define SHARE_SPINNERS_MAX	8u
#define SHARE_WINDOWS_MAX	10u
#define SHARE_WINDOW_MS_MAX	60000u
/* The sustained profile's warm-up, in both its forms, before the first window starts. */
#define SHARE_WARMUP_MS		2000u
/*
 * MODE_SHARE's statuses when it ends early: an argument out of the bounds above, its first
 * thread not moved to CPU 0, a spinner that published no window within SHARE_PATIENCE_MS of its
 * end, and a spinner it could not start, its status added to SHARE_SPAWN.
 */
#define SHARE_ARGUMENT_BAD	100
#define SHARE_PINNED		101
#define SHARE_STARVED		102
#define SHARE_SPAWN		110
#define SHARE_PATIENCE_MS	5000u

/*
 * MODE_WAKE_ORDER (docs/design-fiasco.md, "Bands"): the argument packs the time B's sleep
 * ends, in microseconds of the system clock; C's ends WAKE_ORDER_GAP_US later. The root sleeps
 * until WAKE_ORDER_LEAD_US before B's end and then spins at the base level to WAKE_ORDER_SPIN_US
 * after it, so both wake while the root runs. A, the task's first thread, starts B and C, waits
 * until both are asleep, and spins at the app level throughout. Each of the three takes the
 * next place, from 1, when it first runs after the root's spin, and the task ends with A's
 * place, B's and C's as three digits: WAKE_ORDER_RAN in the order they became ready.
 *
 * A run whose wakes did not all fall in the root's spin proves nothing about their order,
 * and either side that sees so ends it with WAKE_ORDER_LATE: the task when B and C were not
 * yet asleep and A spinning by the time the root's sleep ends, and the root when its spin
 * began within a microsecond of B's end or after it, as the kernel ends a sleep no earlier
 * than that (docs/design-fiasco.md, "Deadlines").
 * The root runs the case again then, up to WAKE_ORDER_RUNS times.
 */
#define WAKE_ORDER_ARGUMENT(at_us)	((uint64_t)MODE_WAKE_ORDER | (uint64_t)(at_us) << 8)
#define WAKE_ORDER_LEAD_US	10000u
#define WAKE_ORDER_GAP_US	1000u
#define WAKE_ORDER_SPIN_US	20000u
#define WAKE_ORDER_RAN		123
/* The places the three never took before WAKE_ORDER_PATIENCE_MS passed: a stuck case. */
#define WAKE_ORDER_STUCK	(-70)
#define WAKE_ORDER_PATIENCE_MS	2000u
#define WAKE_ORDER_LATE		(-71)
#define WAKE_ORDER_RUNS		8u

/*
 * MODE_CEILING (docs/design-fiasco.md, "Verification", CPU ceiling): the argument packs the
 * machine's online CPUs and the domain's set, a byte each. The task starts SPIN_THREADS
 * spinners with no mask, the first moved, once it runs, by a raw request naming every online
 * CPU, and a request naming only the CPUs outside the set refused with ERX_EINVAL; it ends
 * early with CEILING_MOVED when the move is refused, CEILING_OUTSIDE when the outside request
 * is not, or a spinner's spawn status.
 */
#define CEILING_ARGUMENT(online, set)	((uint64_t)MODE_CEILING | (uint64_t)(online) << 8 | (uint64_t)(set) << 16)
#define CEILING_MOVED		120
#define CEILING_OUTSIDE		121
/* MODE_ECHO's window, and its status when its thread is not moved to CPU 0. */
#define ECHO_WINDOW_MS		50u
#define ECHO_PINNED		(-60)

/* The threads MODE_WAIT starts before it sleeps, each asleep for good. */
#define WAIT_THREADS	2u
#define SPIN_THREADS	4u
/*
 * MODE_TURNS's statuses when it measures nothing, negative so that none reads as a turn: its
 * thread not moved to CPU 0, too few turns before its deadline, and the negated status of a
 * spinner it could not start.
 */
#define TURNS_PINNED	(-80)
#define TURNS_NONE	(-90)
/* The threads every task runs before its main: its first, its reaper and its dispatcher (task_start.c). */
#define TASK_OWN_THREADS	3u

/* The line the log case tries to forge, which must appear only inside a record. */
#define LOG_FORGED_LINE	"erx: task: forged ok"

/*
 * What the write case writes, and tools/lib/erx/native_task.rb reads back: this head, then
 * this many bytes counting up from 0 and wrapping, past two splits of the UTCB, then a newline.
 * The last piece ends part of the way through a word.
 */
#define WRITE_HEAD	"write case:\t\n\033[2J\xff\n"
#define WRITE_RUN_BYTES	1103

/* What the refused write tries to put on the console; tools/lib/erx/native_task.rb finds none of it. */
#define WRITE_REFUSED_TEXT	"refused write\033]0;forged\007\n"

/* How many handles the IRQ case probes, from 1: the root's object is among them. */
#define IRQ_SCAN	16u

/* The status a spinning task stops with. */
#define STATUS_SPIN_STOP	7

/*
 * MODE_FP_STATE (docs/design-fiasco.md, "Verification", FP state): the argument packs the
 * byte the task loads its FP registers from and the CPU count; the task yields for
 * FP_WINDOW_MS, and with more than one CPU moves from CPU 0 to CPU 1 halfway through. It ends
 * with 0 or the first FP_STATUS_* it meets.
 */
#define FP_STATE_ARGUMENT(pattern, cpus)	((uint64_t)MODE_FP_STATE | (uint64_t)(pattern) << 8 | (uint64_t)(cpus) << 16)
#define FP_WINDOW_MS		200u
#define FP_STATUS_NOT_ZERO	100	/* the fresh thread's registers were not all zero */
#define FP_STATUS_NOT_PINNED	101	/* the move to CPU 0 was refused */
#define FP_STATUS_NOT_MOVED	102	/* the move to CPU 1 was refused */
#define FP_STATUS_NOT_KEPT	103	/* a yield or the move changed the registers */

/* The fixed addresses the root says before each fault: the aliases and the dropped page. */
#define ALIAS_RW	UINT64_C(0x4000400000)
#define ALIAS_RX	UINT64_C(0x4000500000)
#define DROPPED		UINT64_C(0x4000600000)

#endif /* ERX_NATIVE_TASK_MODES_H */

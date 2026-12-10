/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

#ifndef ERX_FIASCO_ROOT_LAYOUT_H
#define ERX_FIASCO_ROOT_LAYOUT_H

#include <stdint.h>

#include <l4/sys/consts.h>

#include "erx/abi.h"
#include "liberx/backend/fiasco/service_wire.h"

/*
 * The root's layout plan: where the root's capability slots lie past Fiasco's base
 * capabilities, numbered on from the thread table's runs, which thread.h declares, and the
 * IRQ slot of a handle table's entry in every task's. It names Fiasco's base capabilities, so
 * only the backend's own sources and its guests include it; the thread table's header,
 * which musl's seam includes, stays free of Fiasco's headers.
 */

/*
 * The facts the plan starts from are the ABI's (abi/erx_abi.txt): ERX_FIASCO_BASE_CAPS, the
 * slots of Fiasco's base capabilities, which Fiasco's header fixes and the assertion below
 * checks; ERX_FIASCO_TASK_THREADS, a task's threads, each with a slot in each of the two
 * per-thread runs; ERX_FIASCO_TASK_LOCKS, a task's locks, whose semaphores follow both runs
 * in every task's object space, the root's included (lock.h); ERX_FIASCO_OBJ_SPACE_SLOTS,
 * the slots of Fiasco's object space under config/fiasco/kernel.defconfig, a two-level
 * table of 512 directory entries of 128 slots each, whose slot ERX_FIASCO_OBJ_SPACE_SLOTS
 * is the first a lookup refuses (docs/design-fiasco.md, "Handles"); ERX_FIASCO_ROOT_HANDLES,
 * the root's handle limit, a declared figure, since what the system domain holds at once
 * is its policy's; and ERX_FIASCO_IRQS_MAX, the IRQ objects the machine holds at once,
 * each with a slot of the root's.
 */

/* The slot of erx_fiasco_thread_semaphore_cap(0), the first past Fiasco's base capabilities. */
#define ERX_FIASCO_SLOT_FIRST	ERX_FIASCO_BASE_CAPS
_Static_assert(ERX_FIASCO_BASE_CAPS == (L4_BASE_CAPS_LAST >> L4_CAP_SHIFT) + 1u,
    "the ABI's fiasco_base_caps holds Fiasco's base capabilities and no more");
/*
 * The slot of a task's first lock's semaphore, the same in every task: the first slot past
 * the per-thread runs, the semaphores and then the threads. Lock i's is the base plus i,
 * which ERX_FIASCO_TASK_LOCK_CAP gives as a constant, so a lock's initializer names it.
 */
#define ERX_FIASCO_TASK_LOCK_SLOT_BASE	(ERX_FIASCO_SLOT_FIRST + 2u * ERX_FIASCO_TASK_THREADS)
#define ERX_FIASCO_TASK_LOCK_CAP(lock)	((uint64_t)(ERX_FIASCO_TASK_LOCK_SLOT_BASE + (lock)) << L4_CAP_SHIFT)
/*
 * A task's two windows, the same in every task: the IRQ window, whose slot for entry i
 * holds the capability of an IRQ entry, and after it the gate window, whose slot for entry
 * i holds a message gate's. Each holds ERX_FIASCO_WINDOW_ENTRIES slots, half the object
 * space's past the task's locks, so a holder's capability at an entry's slot in one window
 * is always of that window's kind. Entry i's slots are the bases plus i, which
 * erx_fiasco_window_slot_cap gives.
 */
#define ERX_FIASCO_IRQ_SLOT_BASE	(ERX_FIASCO_TASK_LOCK_SLOT_BASE + ERX_FIASCO_TASK_LOCKS)
#define ERX_FIASCO_WINDOW_ENTRIES	((ERX_FIASCO_OBJ_SPACE_SLOTS - ERX_FIASCO_IRQ_SLOT_BASE) / 2u)
#define ERX_FIASCO_GATE_SLOT_BASE	(ERX_FIASCO_IRQ_SLOT_BASE + ERX_FIASCO_WINDOW_ENTRIES)
/*
 * The most cap_limit erx_space_create takes: it counts ERX_CAP_NULL, which has no slot,
 * so the last entry's slots are each window's last.
 */
#define ERX_FIASCO_CAP_LIMIT_MAX	(ERX_FIASCO_WINDOW_ENTRIES + 1u)

/*
 * The root's layout past both per-thread runs, as erx_fiasco_root_slot_cap numbers its
 * slots: its numbering continues the thread capabilities', so the first is the slot of
 * its first task lock's semaphore. Its task locks' semaphores, as in every task; its
 * window of IRQ slots, one for each entry of its handle table, which starts at the IRQ
 * slot base; then its service gate and thread, the watchdog's slot, the semaphores of its
 * trace and mailbox locks, one slot for each IRQ object of the machine's, which irq.c
 * keeps, and the slot pool, which service_task.c takes pairs of. One list, so that no two
 * users can pick the same slot.
 */
enum {
	ERX_FIASCO_SLOT_TASK_LOCKS = ERX_FIASCO_TASK_THREADS,
	ERX_FIASCO_SLOT_ROOT_WINDOW = ERX_FIASCO_SLOT_TASK_LOCKS + ERX_FIASCO_TASK_LOCKS,
	ERX_FIASCO_SLOT_SERVICE_GATE = ERX_FIASCO_SLOT_ROOT_WINDOW + ERX_FIASCO_ROOT_HANDLES,
	ERX_FIASCO_SLOT_SERVICE_THREAD,
	ERX_FIASCO_SLOT_WATCHDOG,
	ERX_FIASCO_SLOT_TRACE_LOCK,
	ERX_FIASCO_SLOT_MAILBOX_LOCK,
	ERX_FIASCO_SLOT_IRQS,
	ERX_FIASCO_SLOT_POOL = ERX_FIASCO_SLOT_IRQS + ERX_FIASCO_IRQS_MAX
};

/*
 * The slot pool and its shares are derived from the facts above and ERX_FIASCO_ROOT_SLOTS,
 * the root's own slots, by the ABI's generator (tools/lib/erx/abi_model.rb,
 * fiasco_root_tables), which the manifest check reads too: ERX_FIASCO_POOL_SLOT, its first
 * slot; ERX_FIASCO_POOL_PAIRS, every slot from there to the end of the object space, two a
 * pair, an odd last slot unused; ERX_FIASCO_POOL_TASK_PAIRS, a task's pairs for each row the task
 * table can hold, held back whole, the first of the pool's pairs; and
 * ERX_FIASCO_POOL_THREAD_PAIRS, the rest, the threads', one pair each. The plan above must
 * end where the generator's pool begins, which it does when it names ERX_FIASCO_ROOT_SLOTS
 * slots of the root's own.
 */
_Static_assert(ERX_FIASCO_SLOT_FIRST + ERX_FIASCO_TASK_THREADS + ERX_FIASCO_SLOT_POOL == ERX_FIASCO_POOL_SLOT,
    "the plan names the ABI's fiasco_root_slots slots of the root's own, so the pool starts at fiasco_pool_slot");
_Static_assert(ERX_FIASCO_POOL_PAIRS <= UINT16_MAX, "a pair's number, its index plus one, fits the 16 bits of erx_slot_pair_t");
_Static_assert(ERX_FIASCO_CAP_LIMIT_MAX <= ERX_CAPS_MAX, "a window's bound is within erXos's own");
_Static_assert(ERX_FIASCO_CAP_LIMIT_MAX >= ERX_DOMAIN_CAP_LIMIT,
    "a domain's handle table, sized for a session's (abi/erx_abi.txt, programs_quota), fits a task's window");
_Static_assert(ERX_FIASCO_CAP_LIMIT_MAX >= ERX_PROGRAM_CAP_LIMIT,
    "a program's image table, made with erx_space_cap_limit_max, holds at least program_cap_limit");

uint64_t	erx_fiasco_root_slot_cap(uint32_t);
/* The capability of the root's slot slot, as a constant, for a root lock's initializer. */
#define ERX_FIASCO_ROOT_SLOT_CAP(slot)	((uint64_t)(ERX_FIASCO_SLOT_FIRST + ERX_FIASCO_TASK_THREADS + (slot)) << L4_CAP_SHIFT)
_Static_assert(ERX_FIASCO_ROOT_SLOT_CAP(ERX_FIASCO_SLOT_TASK_LOCKS) == ERX_FIASCO_TASK_LOCK_CAP(0),
    "the root's numbering of its slots continues the thread capabilities' into its task locks");
_Static_assert(ERX_FIASCO_ROOT_SLOT_CAP(ERX_FIASCO_SLOT_ROOT_WINDOW) == (uint64_t)ERX_FIASCO_IRQ_SLOT_BASE << L4_CAP_SHIFT,
    "the root's window starts at the IRQ slot base");
_Static_assert(ERX_FIASCO_GATE_SLOT_BASE + ERX_FIASCO_WINDOW_ENTRIES <= ERX_FIASCO_OBJ_SPACE_SLOTS,
    "a task's gate window ends within the object space");
/* A task's windows, each holding one type's capabilities, which the root places. */
typedef enum erx_fiasco_window {
	ERX_FIASCO_WINDOW_IRQ,
	ERX_FIASCO_WINDOW_GATE,
	ERX_FIASCO_WINDOWS
} erx_fiasco_window_t;

/*
 * The kinds of task whose windows differ: the root, whose own slots lie past its IRQ
 * window, and every other task. A task's stubs take it for the root's kind until its start
 * says it is a task
 * (erx_fiasco_windows_task), so a task whose start was missed keeps the root's windows and
 * fails closed; the service takes a task's kind from its index (erx_fiasco_task_kind). How
 * many entries each kind's windows hold is one table (thread.c, window_entries), which both
 * the stubs and the service read through erx_fiasco_window_slot_cap.
 */
typedef enum erx_fiasco_task_kind {
	ERX_FIASCO_TASK_KIND_ROOT,
	ERX_FIASCO_TASK_KIND_TASK,
	ERX_FIASCO_TASK_KINDS
} erx_fiasco_task_kind_t;

/*
 * The slot of a handle table's entry index in window, in a task of kind: the window's base
 * plus index while index is within kind's window, and L4_INVALID_CAP past it, so no caller
 * reaches a slot of another window or one of the root's own. The capability the root
 * places in the IRQ window for an IRQ entry is what the holder triggers and acks, and the
 * one in the gate window for a gate entry what it calls.
 */
uint64_t	erx_fiasco_window_slot_cap(erx_fiasco_task_kind_t kind, erx_fiasco_window_t window, uint32_t index);

/*
 * The calling task's slot of handle's entry in window, by the caller's kind; a number of 0
 * is L4_INVALID_CAP too.
 */
uint64_t	erx_fiasco_window_slot(erx_fiasco_window_t window, uint64_t handle);
/* Says that the caller is a task, not the root, before its first thread starts another. */
void		erx_fiasco_windows_task(void);
/* The root's slot of the machine's IRQ object irq; a number past ERX_FIASCO_IRQS_MAX ends the machine. */
uint64_t	erx_fiasco_irq_object_cap(uint32_t irq);

#endif /* ERX_FIASCO_ROOT_LAYOUT_H */

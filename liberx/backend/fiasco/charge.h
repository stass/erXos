/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

#ifndef ERX_FIASCO_CHARGE_H
#define ERX_FIASCO_CHARGE_H

#include <stdint.h>

#include <l4/sys/types.h>

#include "erx/cdefs.h"
#include "liberx/backend/core/slot_pool.h"

/*
 * The root's steps that take kernel memory (docs/design-fiasco.md, "The
 * construction"): every Fiasco call that charges a task's quota, which the
 * fiasco-charge chokepoint keeps to charge.c, and the undoing of a placement in
 * a holder's window, which charges nothing, so that one module alone reaches a
 * window's slots. Each step answers ERX_OK once Fiasco has accepted it, or
 * ERX_ENOMEM when it refused it and nothing was made, mapped or added; a window
 * placement answers ERX_ENOTSUP for an entry past the holder's window. The
 * caller writes its own record only after ERX_OK, and otherwise undoes what its
 * call made before, by unmapping and deleting alone, which take no kernel memory.
 */

/* Maps the root's window page at window into task at addr, with Fiasco's page rights. */
int	erx_fiasco_charge_map(uint64_t task, uintptr_t window, unsigned rights, uint64_t addr) ERX_WARN_UNUSED_RESULT;
/*
 * Has sigma0 map size bytes of device memory at physical base into the root at window, all
 * page-aligned, uncached. The quota's refusal is ERX_ENOMEM, and sigma0's refusal of a range
 * it does not hold as I/O memory, RAM among them, ERX_ERANGE. sigma0 keeps the chunks it
 * mapped before a refused one, so on either the caller unmaps the whole window.
 */
int	erx_fiasco_charge_iomem(uint64_t base, uint64_t size, uint64_t window) ERX_WARN_UNUSED_RESULT;
/*
 * The placements: each places one kind of the root's capabilities in task, and names no
 * capability, so what a task holds is a gate, a semaphore or an IRQ and never a task
 * capability, the premise of the range table's raise (docs/design-fiasco.md, "The range
 * table"). The task's own gate, as its pager:
 */
int	erx_fiasco_charge_place_pager(uint32_t task) ERX_WARN_UNUSED_RESULT;
/* The semaphore of task's thread index, in that thread's semaphore slot. */
int	erx_fiasco_charge_place_semaphore(uint32_t task, uint32_t index) ERX_WARN_UNUSED_RESULT;
/* The semaphore of task's lock, an erx_fiasco_task_lock_t, in that lock's slot of the task. */
int	erx_fiasco_charge_place_lock(uint32_t task, uint32_t lock) ERX_WARN_UNUSED_RESULT;
/*
 * The root's IRQ object irq, read-only, in the IRQ slot of task's entry numbered number
 * (a handle's number); ERX_ENOTSUP when the entry is past the task's IRQ window.
 */
int	erx_fiasco_charge_place_irq(uint32_t task, uint32_t irq, uint32_t number) ERX_WARN_UNUSED_RESULT;
/*
 * A message gate's pool pair, whose first slot holds its Fiasco IPC gate (fault_gate.c): a
 * type of its own, apart from a thread's or a task's pool pair, so a gate placement names a
 * gate's pair and never a capability or another object's pair.
 */
typedef struct erx_fiasco_gate_pair {
	erx_slot_pair_t	pair;
} erx_fiasco_gate_pair_t;
/*
 * The root's IPC gate of the pair gate, read-only, which a holder can call, in the gate slot
 * of task's entry numbered number; ERX_ENOTSUP when the entry is past the task's gate window,
 * as every entry of the root's is.
 */
int	erx_fiasco_charge_place_gate(uint32_t task, erx_fiasco_gate_pair_t gate, uint32_t number) ERX_WARN_UNUSED_RESULT;
/* Empties the IRQ or gate slot of task's entry numbered number, when the task's window has one. */
void	erx_fiasco_charge_unplace_irq(uint32_t task, uint32_t number);
void	erx_fiasco_charge_unplace_gate(uint32_t task, uint32_t number);
/* Makes a task at cap, with its first kernel-user area. */
int	erx_fiasco_charge_task(uint64_t cap, l4_fpage_t area) ERX_WARN_UNUSED_RESULT;
int	erx_fiasco_charge_thread(uint64_t cap) ERX_WARN_UNUSED_RESULT;
int	erx_fiasco_charge_semaphore(uint64_t cap) ERX_WARN_UNUSED_RESULT;
/* Makes a gate at cap bound to thread, whose calls carry label. */
int	erx_fiasco_charge_gate(uint64_t cap, uint64_t thread, uint64_t label) ERX_WARN_UNUSED_RESULT;
int	erx_fiasco_charge_irq(uint64_t cap) ERX_WARN_UNUSED_RESULT;
/*
 * Adds one kernel-user area to task. Fiasco keeps the areas of a request that it
 * added before refusing one, so the root adds one per call, and a refused one
 * Fiasco has freed itself.
 */
int	erx_fiasco_charge_ku_mem(uint64_t task, l4_fpage_t area) ERX_WARN_UNUSED_RESULT;

#ifdef ERX_FIASCO_TEST_HOOKS
/* The handle probe's raw placement in the root's own space, whose answer the probe reads by the slots alone. */
void	erx_fiasco_charge_test_place(uint64_t from, uint64_t to);
/* The UTCB probe's add to the root's own space, answering Fiasco's status, which the probe reads. */
int64_t	erx_fiasco_charge_test_ku_mem(l4_fpage_t area);
#endif

#endif /* ERX_FIASCO_CHARGE_H */

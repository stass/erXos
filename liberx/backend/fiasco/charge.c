/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The root's one route to the Fiasco calls that charge a task's quota
 * (docs/design-fiasco.md, "The construction"). Each one's refusal for want of
 * memory is answered ERX_ENOMEM, and the caller undoes its call; any other error
 * is the root's defect and ends the machine. Every one charges the root's own
 * factory, from which every task is made, so a refusal is not yet any one
 * domain's: one domain spending kernel memory refuses the others' steps too,
 * until each domain has a factory of its own (docs/track/fiasco).
 *
 * The refusals, read in the kernel (fiasco/kernel/src):
 *  - A map or a placement goes through the one generic map, whose refusal for a
 *    page table, capability slot or mapping-database entry it cannot allocate is
 *    Map_failed (kern/map_util.cpp:749,770,785), and, through the same path, for a
 *    mapping tree at its depth limit, a root defect taken for a refusal.
 *    Task::sys_map answers it with commit_error (kern/task.cpp:787), the IPC error
 *    16 (abi/l4_error.cpp:22), which l4_error answers as
 *    -(L4_EIPC_LO + L4_IPC_SEMAPFAILED); the _Static_assert below pins the value.
 *  - A create answers -err (Factory::kinvoke, kern/factory.cpp:180,202), err set to
 *    ENomem before the object's factory allocates; placing the new object in the
 *    root's space fails with ENomem too (kern/factory.cpp:137). Every other code
 *    (a short or long message, an Overflow receive error, a task's or gate's EInval or
 *    EPerm, sys_map's EPerm and EInval) answers an argument only the root supplies.
 *  - An added kernel-user area answers ENomem when it cannot allocate
 *    (kern/task.cpp:262,278); EExists and EInval answer an area in use or
 *    malformed (:280,283).
 *  - sigma0's I/O-memory map is a map item sigma0 sends the root, so the root's quota
 *    refuses it with the same Map_failed, which the kernel gives the receiver in the
 *    receive phase (kern/thread-ipc.cpp:487-491; abi/l4_error.cpp), and sigma0's
 *    library folds into its IPC failure, keeping the code in the thread's error word
 *    (charge_verdict.h). sigma0's refusal of a range no one region of its I/O memory
 *    holds, RAM among them, is ERX_ERANGE; a misaligned request and any other IPC error
 *    answer arguments only the root supplies.
 * A root defect taken for a refusal fails safe: the call is undone and answers ERX_ENOMEM.
 */

#include <l4/sys/consts.h>
#include <l4/sys/err.h>
#include <l4/sys/factory.h>
#include <l4/sys/ipc.h>
#include <l4/sys/task.h>
#include <l4/sys/types.h>
#include <l4/sys/utcb.h>
#include <l4/sigma0/sigma0.h>

#include <stddef.h>
#include <stdint.h>

#include "erx/abi.h"
#include "liberx/backend/fiasco/charge.h"
#include "liberx/backend/fiasco/charge_verdict.h"
#include "liberx/backend/fiasco/end.h"
#include "liberx/backend/fiasco/root_layout.h"
#include "liberx/backend/fiasco/service_task_impl.h"
#include "liberx/backend/fiasco/thread_impl.h"

static int	charged(l4_msgtag_t, l4_ret_t, const char *);
static _Noreturn void charge_defect(const char *, l4_ret_t);
static void	line_add(char *, size_t *, size_t, const char *);
static int	place(uint32_t, uint64_t, unsigned, uint64_t);
static int	window_place(uint32_t, erx_fiasco_window_t, uint32_t, uint64_t);
static void	unplace(uint32_t, erx_fiasco_window_t, uint32_t);
static uint64_t	window_slot(uint32_t, erx_fiasco_window_t, uint32_t);

#define MAP_REFUSED	(-(L4_EIPC_LO + L4_IPC_SEMAPFAILED))
#define CREATE_REFUSED	(-L4_ENOMEM)

_Static_assert(MAP_REFUSED == -(2000 + 16), "a map's refusal is Map_failed, 16, in the IPC error range");
_Static_assert(CREATE_REFUSED == -12, "a create's refusal is ENOMEM, 12");
_Static_assert(-L4SIGMA0_IPCERROR == ERX_FIASCO_SIGMA0_IPC_FAILED, "sigma0's library answers an IPC failure -2");
_Static_assert(-L4SIGMA0_NOFPAGE == ERX_FIASCO_SIGMA0_UNHELD, "sigma0's library answers sigma0's refusal -3");
_Static_assert(L4_IPC_ERROR_MASK == 0x1f, "an IPC error code is the error word's low five bits");
_Static_assert(L4_IPC_REMAPFAILED == ERX_FIASCO_IPC_RECEIVE_MAP_FAILED &&
    L4_IPC_REMAPFAILED == (L4_IPC_SEMAPFAILED | 1), "a map refused in the receive phase is Map_failed with the receive bit");

int
erx_fiasco_charge_map(uint64_t task, uintptr_t window, unsigned rights, uint64_t addr)
{
	return (charged(l4_task_map((l4_cap_idx_t)task, L4_BASE_TASK_CAP, l4_fpage(window, L4_PAGESHIFT, rights),
	    l4_map_control(addr, 0, 0)),
	    MAP_REFUSED, "map"));
}

int
erx_fiasco_charge_iomem(uint64_t base, uint64_t size, uint64_t window)
{
	/*
	 * sigma0's library leaves the calling thread's receive window armed. Every receive of the
	 * root closes the window first (receive.h); the root's other threads make only
	 * calls to trusted partners.
	 */
	const int library = l4sigma0_map_iomem(L4_BASE_PAGER_CAP, (l4_addr_t)base, (l4_addr_t)window, (l4_addr_t)size, 0);
	const uint64_t error = library == ERX_FIASCO_SIGMA0_IPC_FAILED ? l4_utcb_tcr()->error & L4_IPC_ERROR_MASK : 0;

	switch (erx_fiasco_charge_iomem_verdict(library, error)) {
	case ERX_FIASCO_CHARGE_TAKEN:
		return (ERX_OK);
	case ERX_FIASCO_CHARGE_REFUSED:
		return (ERX_ENOMEM);
	case ERX_FIASCO_CHARGE_UNHELD:
		return (ERX_ERANGE);
	case ERX_FIASCO_CHARGE_DEFECT:
		break;
	}
	if (library == ERX_FIASCO_SIGMA0_IPC_FAILED)
		charge_defect("sigma0 map's IPC", -(l4_ret_t)error);
	charge_defect("sigma0 map", library);
}

int
erx_fiasco_charge_place_pager(uint32_t task)
{
	return (place(task, erx_fiasco_task_gate_cap(task), L4_CAP_FPAGE_RWS, L4_BASE_PAGER_CAP));
}

int
erx_fiasco_charge_place_semaphore(uint32_t task, uint32_t index)
{
	return (place(task, erx_fiasco_task_semaphore_cap(task, index), L4_CAP_FPAGE_RWS,
	    erx_fiasco_thread_semaphore_cap(index)));
}

int
erx_fiasco_charge_place_lock(uint32_t task, uint32_t lock)
{
	return (place(task, erx_fiasco_task_lock_cap(task, lock), L4_CAP_FPAGE_RWS, ERX_FIASCO_TASK_LOCK_CAP(lock)));
}

int
erx_fiasco_charge_place_irq(uint32_t task, uint32_t irq, uint32_t number)
{
	return (window_place(task, ERX_FIASCO_WINDOW_IRQ, number, erx_fiasco_irq_object_cap(irq)));
}

int
erx_fiasco_charge_place_gate(uint32_t task, erx_fiasco_gate_pair_t gate, uint32_t number)
{
	return (window_place(task, ERX_FIASCO_WINDOW_GATE, number, erx_fiasco_task_pool_pair_cap(gate.pair)));
}

void
erx_fiasco_charge_unplace_irq(uint32_t task, uint32_t number)
{
	unplace(task, ERX_FIASCO_WINDOW_IRQ, number);
}

void
erx_fiasco_charge_unplace_gate(uint32_t task, uint32_t number)
{
	unplace(task, ERX_FIASCO_WINDOW_GATE, number);
}

/*
 * The one placement in a window: cap, read-only, at the slot of task's entry numbered
 * number, or ERX_ENOTSUP when the entry is past the task's window.
 */
static int
window_place(uint32_t task, erx_fiasco_window_t window, uint32_t number, uint64_t cap)
{
	const uint64_t slot = window_slot(task, window, number);

	if (slot == L4_INVALID_CAP)
		return (ERX_ENOTSUP);
	return (place(task, cap, L4_CAP_FPAGE_RO, slot));
}

/* The one unplacement, of what window_place put in a window. */
static void
unplace(uint32_t task, erx_fiasco_window_t window, uint32_t number)
{
	const uint64_t slot = window_slot(task, window, number);

	if (slot != L4_INVALID_CAP)
		(void)l4_task_unmap((l4_cap_idx_t)erx_fiasco_task_cap(task),
		    l4_obj_fpage((l4_cap_idx_t)slot, 0, L4_CAP_FPAGE_RWSD), L4_FP_ALL_SPACES);
}

int
erx_fiasco_charge_task(uint64_t cap, l4_fpage_t area)
{
	return (charged(l4_factory_create_task(L4_BASE_FACTORY_CAP, (l4_cap_idx_t)cap, &area), CREATE_REFUSED, "task create"));
}

int
erx_fiasco_charge_thread(uint64_t cap)
{
	return (charged(l4_factory_create_thread(L4_BASE_FACTORY_CAP, (l4_cap_idx_t)cap), CREATE_REFUSED, "thread create"));
}

int
erx_fiasco_charge_semaphore(uint64_t cap)
{
	return (charged(l4_factory_create(L4_BASE_FACTORY_CAP, L4_PROTO_SEMAPHORE, (l4_cap_idx_t)cap), CREATE_REFUSED,
	    "semaphore create"));
}

int
erx_fiasco_charge_gate(uint64_t cap, uint64_t thread, uint64_t label)
{
	return (charged(l4_factory_create_gate(L4_BASE_FACTORY_CAP, (l4_cap_idx_t)cap, (l4_cap_idx_t)thread,
	    (l4_umword_t)label), CREATE_REFUSED, "gate create"));
}

int
erx_fiasco_charge_irq(uint64_t cap)
{
	return (charged(l4_factory_create_irq(L4_BASE_FACTORY_CAP, (l4_cap_idx_t)cap), CREATE_REFUSED, "IRQ create"));
}

int
erx_fiasco_charge_ku_mem(uint64_t task, l4_fpage_t area)
{
	return (charged(l4_task_add_ku_mem((l4_cap_idx_t)task, &area), CREATE_REFUSED, "kernel-user area add"));
}

#ifdef ERX_FIASCO_TEST_HOOKS
void
erx_fiasco_charge_test_place(uint64_t from, uint64_t to)
{
	(void)l4_task_map(L4_BASE_TASK_CAP, L4_BASE_TASK_CAP, l4_obj_fpage((l4_cap_idx_t)from, 0, L4_CAP_FPAGE_RO),
	    l4_map_obj_control((l4_cap_idx_t)to, L4_MAP_ITEM_MAP));
}

int64_t
erx_fiasco_charge_test_ku_mem(l4_fpage_t area)
{
	return (l4_error(l4_task_add_ku_mem(L4_BASE_TASK_CAP, &area)));
}
#endif

/* The one placement, which only the kinds above reach. */
static int
place(uint32_t task, uint64_t cap, unsigned rights, uint64_t slot)
{
	return (charged(l4_task_map((l4_cap_idx_t)erx_fiasco_task_cap(task), L4_BASE_TASK_CAP,
	    l4_obj_fpage((l4_cap_idx_t)cap, 0, rights), l4_map_obj_control((l4_cap_idx_t)slot, L4_MAP_ITEM_MAP)),
	    MAP_REFUSED, "placement"));
}

/*
 * The slot in window of task's entry numbered number (a handle's number), by the task's
 * kind: the service's one way to a holder's window slot, so it names no slot past the
 * task's window (root_layout.h). A number of 0 names no entry, and so no slot.
 */
static uint64_t
window_slot(uint32_t task, erx_fiasco_window_t window, uint32_t number)
{
	if (number == 0)
		return (L4_INVALID_CAP);
	return (erx_fiasco_window_slot_cap(erx_fiasco_task_kind(task), window, number - 1));
}

/* Fiasco's answer to a charged step named step: refusal is the quota's own. */
static int
charged(l4_msgtag_t tag, l4_ret_t refusal, const char *step)
{
	const l4_ret_t status = l4_error(tag);

	switch (erx_fiasco_charge_verdict(status, refusal)) {
	case ERX_FIASCO_CHARGE_TAKEN:
		return (ERX_OK);
	case ERX_FIASCO_CHARGE_REFUSED:
		return (ERX_ENOMEM);
	case ERX_FIASCO_CHARGE_UNHELD:
	case ERX_FIASCO_CHARGE_DEFECT:
		break;
	}
	charge_defect(step, status);
}

/*
 * Ends the machine on a status of a charged step other than its quota's refusal, a
 * defect of the root's, with a line naming the step and Fiasco's status, which is
 * negative there.
 */
static _Noreturn void
charge_defect(const char *step, l4_ret_t status)
{
	char line[96];
	char digits[20];
	size_t used = 0, count = 0;
	uint64_t magnitude = -(uint64_t)status;

	do
		digits[count++] = (char)('0' + magnitude % 10);
	while ((magnitude /= 10) != 0);
	line_add(line, &used, sizeof(line), "erx: charge: the step ");
	line_add(line, &used, sizeof(line), step);
	line_add(line, &used, sizeof(line), " answered -");
	while (count > 0 && used < sizeof(line) - 1)
		line[used++] = digits[--count];
	line_add(line, &used, sizeof(line), ", not its quota's refusal\n");
	line[used] = '\0';
	erx_fiasco_end_refused(line);
}

/* text after the used bytes of line, cut to leave room for the NUL. */
static void
line_add(char *line, size_t *used, size_t size, const char *text)
{
	while (*text != '\0' && *used < size - 1)
		line[(*used)++] = *text++;
}

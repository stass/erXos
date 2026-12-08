/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

#ifndef TEST_GUEST_NATIVE_DOMAIN_SLOT_PROBE_H
#define TEST_GUEST_NATIVE_DOMAIN_SLOT_PROBE_H

/*
 * The "no task capability" case's probe (docs/design-fiasco.md, "The release's
 * cases"): whether a capability slot holds a thread, a task, a factory or a
 * scheduler. Each kind is asked by its own protocol with a request its object
 * refuses before doing anything, and the slot holds the kind only when the answer
 * is exactly that object's refusal:
 *
 * - a thread's call with no opcode word: -L4_EMSGTOOSHORT
 *   (thread_object.cpp, Thread_object::invoke);
 * - a task's capability query with one word, where it wants two or three:
 *   -L4_EINVAL (task.cpp, Task::sys_cap_info);
 * - a factory's call with no receive buffer: the IPC error SLOT_RECEIVE_OVERFLOW,
 *   before anything is made (factory.cpp, Factory::kinvoke);
 * - a scheduler's call with an opcode it does not have: -L4_ENOSYS
 *   (scheduler.cpp, Scheduler::kinvoke).
 *
 * A thread takes a call of any other protocol as IPC to itself, so its probe goes
 * first. A semaphore or IRQ object answers -L4_EINVAL to a message of another
 * protocol with no words and -L4_EBADPROTO to one with a word (irq.cpp,
 * Irq::get_irq_opcode), so only the thread's probe is wordless, and its answer is
 * not -L4_EINVAL. An empty slot is an IPC error of its own, and a gate's message
 * goes to its thread, whose answer (the root's refusal) carries a label of zero,
 * or times out. Nothing waits: both phases have a zero timeout. The root's own base
 * capabilities check the probe (guest.c, case_slots), and the slots a domain is
 * meant to hold, its gate, semaphores and IRQ objects, check that it finds nothing
 * there, since any slot it finds fails the domain's case.
 */

#include <stdbool.h>
#include <stdint.h>

#include <l4/sys/consts.h>
#include <l4/sys/err.h>
#include <l4/sys/ipc.h>
#include <l4/sys/types.h>
#include <l4/sys/utcb.h>

/* Fiasco's L4_error::Overflow (8) in the receive phase (1) (abi/l4_error.cpp). */
#define SLOT_RECEIVE_OVERFLOW	9
/* Task::Op::Cap_info (task.cpp). */
#define SLOT_TASK_CAP_INFO	2
/* An opcode past Scheduler::Op's last (scheduler.cpp). */
#define SLOT_SCHEDULER_NO_OP	0xff

typedef enum {
	SLOT_NONE = 0,
	SLOT_THREAD,
	SLOT_TASK,
	SLOT_FACTORY,
	SLOT_SCHEDULER,
	SLOT_KINDS_END
} slot_kind_t;

/* Each kind's request, and the answer only its object gives: a label, or an IPC error. */
static const struct {
	long		protocol;
	unsigned	words;
	l4_umword_t	opcode;
	long		label;
	l4_umword_t	ipc_error;
} slot_probes[SLOT_KINDS_END] = {
	[SLOT_THREAD] = { .protocol = L4_PROTO_THREAD, .words = 0, .label = -L4_EMSGTOOSHORT },
	[SLOT_TASK] = { .protocol = L4_PROTO_TASK, .words = 1, .opcode = SLOT_TASK_CAP_INFO, .label = -L4_EINVAL },
	[SLOT_FACTORY] = { .protocol = L4_PROTO_FACTORY, .words = 1, .ipc_error = SLOT_RECEIVE_OVERFLOW },
	[SLOT_SCHEDULER] = { .protocol = L4_PROTO_SCHEDULER, .words = 1, .opcode = SLOT_SCHEDULER_NO_OP,
	    .label = -L4_ENOSYS },
};

/* Whether slot cap holds an object of kind. */
static inline bool
slot_holds(l4_cap_idx_t cap, slot_kind_t kind)
{
	l4_utcb_t *const utcb = l4_utcb();
	l4_msgtag_t answer;
	l4_umword_t error;

	l4_utcb_mr_u(utcb)->mr[0] = slot_probes[kind].opcode;
	l4_utcb_br_u(utcb)->bdr = 0;
	l4_utcb_br_u(utcb)->br[0] = 0;
	answer = l4_ipc_call(cap, utcb, l4_msgtag(slot_probes[kind].protocol, slot_probes[kind].words, 0, 0),
	    L4_IPC_BOTH_TIMEOUT_0);
	error = l4_ipc_error(answer, utcb);
	return (error == slot_probes[kind].ipc_error && (error != 0 || l4_msgtag_label(answer) == slot_probes[kind].label));
}

/* The first kind slot cap holds, or SLOT_NONE. */
static inline slot_kind_t
slot_kind(l4_cap_idx_t cap)
{
	for (slot_kind_t kind = SLOT_THREAD; kind < SLOT_KINDS_END; kind++)
		if (slot_holds(cap, kind))
			return (kind);
	return (SLOT_NONE);
}

#endif /* TEST_GUEST_NATIVE_DOMAIN_SLOT_PROBE_H */

/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * Fault gates on the service: each space's gate part, the bodies of erx_gate_create,
 * erx_gate_bind, erx_ipc_wait's request and erx_ipc_call's refusal, and the posting of
 * faults and exits.
 * See fault_gate.h.
 */

#include <stdatomic.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include <l4/sys/irq.h>
#include <l4/sys/rcv_endpoint.h>

#include "erx/abi.h"
#include "liberx/backend/core/gate.h"
#include "liberx/backend/core/grow_table.h"
#include "liberx/backend/core/handles.h"
#include "liberx/backend/core/slot_pool.h"
#include "liberx/backend/fiasco/band.h"
#include "liberx/backend/fiasco/charge.h"
#include "liberx/backend/fiasco/fault_gate.h"
#include "liberx/backend/fiasco/fault_gate_impl.h"
#include "liberx/backend/fiasco/generated/wire.h"
#include "liberx/backend/fiasco/object.h"
#include "liberx/backend/fiasco/object_impl.h"
#include "liberx/backend/fiasco/root_layout.h"
#include "liberx/backend/fiasco/service_task_impl.h"
#include "liberx/backend/fiasco/thread.h"
#include "liberx/backend/fiasco/vm.h"
#include "liberx/backend/fiasco/vm_records_impl.h"

/*
 * A space's fault gate: none, as the launcher makes them; gone, once the gate its
 * creator named has ended; else the gate record's index plus one.
 */
#define GATE_NONE	UINT32_C(0)
#define GATE_GONE	UINT32_MAX
/* A fault record's thread: Fiasco's fault message names only the task. */
#define GATE_THREAD_UNKNOWN	UINT64_MAX

/* A space's gate part. */
typedef struct gate_space {
	uint32_t		 fault_gate;	/* GATE_NONE, GATE_GONE or a record's index plus one */
	uint64_t		 label;		/* its creator's, as given */
	uint64_t		 dropped;	/* records its gone gate, or no free entry, could not take */
	erx_backend_gate_entry_t exit;
	erx_backend_grow_table_t faults;	/* erx_backend_gate_entry_t, one per thread index used */
} gate_space_t;

/*
 * A gate's message part (docs/design-fiasco.md, "Message gates"): its Fiasco IPC gate, which
 * its first pass makes, bound to the gate's thread with its bind's label as the message word.
 * A gate with one is a message gate: no space names it as its fault gate, and it stays bound.
 */
typedef struct gate_message {
	bool		 made;		/* the IPC gate is made, at ipc's first slot */
	erx_fiasco_gate_pair_t ipc;
	uint64_t	 label;		/* the last bind's, below ERX_FIASCO_GATE_LABEL_END */
} gate_message_t;

static gate_space_t	*gate_space(uint32_t);
static gate_message_t	*gate_message(uint32_t);
static int	gate_make(uint32_t);
static uint64_t	gate_thread_id(uint32_t, uint32_t);
static void	gate_trigger(const erx_backend_gate_t *);
static uint64_t	gate_notice_cap(uint32_t);
static erx_backend_gate_t *gate_of(const gate_space_t *);
static int	gate_fill(uint32_t, const void *);

static erx_backend_gates_t gates;

/*
 * Only the test suites' images, built with ERX_FIASCO_TEST_HOOKS, have this hook: while it
 * is set, a take that finds nothing triggers again the notice of a gate bound to the caller,
 * so one is always queued at the thread (docs/design-fiasco.md, "Verification", "Empty
 * notices").
 */
#ifdef ERX_FIASCO_TEST_HOOKS
_Atomic bool erx_fiasco_test_notice_on_empty;
static const erx_backend_gate_t *gate_bound_to(uint64_t);
#define GATE_EMPTY_TAKE_NOTICE(thread) \
	(atomic_load_explicit(&erx_fiasco_test_notice_on_empty, memory_order_relaxed) ? gate_bound_to(thread) : NULL)
#else
#define GATE_EMPTY_TAKE_NOTICE(thread) NULL
#endif
/* Each space's gate part, by its task's index. */
static erx_backend_grow_table_t gate_spaces;
/* Each gate's notice, by the gate's index: the pool pair whose first slot holds its IRQ object. */
static erx_backend_grow_table_t gate_notices;
/* Each gate's message part, by the gate's index. */
static erx_backend_grow_table_t gate_messages;

const char *
erx_fiasco_gate_init(void)
{
	erx_backend_gates_init(&gates, &erx_fiasco_vm_records);
	erx_backend_grow_table_init(&gate_spaces, sizeof(gate_space_t), &erx_fiasco_vm_records);
	erx_backend_grow_table_init(&gate_notices, sizeof(erx_slot_pair_t), &erx_fiasco_vm_records);
	erx_backend_grow_table_init(&gate_messages, sizeof(gate_message_t), &erx_fiasco_vm_records);
	if (erx_fiasco_gate_space_open(ERX_FIASCO_TASK_ROOT, GATE_NONE, 0) != ERX_OK)
		return ("gates: the pool cannot hold the root's space");
	return (NULL);
}

int
erx_fiasco_gate_named(const erx_fiasco_arg_gate_t *fault, uint32_t *gate)
{
	const uint32_t *const record = erx_fiasco_arg_gate_record(fault);

	if (record == NULL) {
		*gate = GATE_NONE;
		return (ERX_OK);
	}
	if (*record >= GATE_GONE - 1)
		return (ERX_ETYPE);
	if (gate_message(*record)->made)
		return (ERX_ENOTSUP);
	*gate = *record + 1;
	return (ERX_OK);
}

/* A row reused after a deletion is empty: the deletion withdrew its exit and the task's end freed its faults. */
int
erx_fiasco_gate_space_open(uint32_t task, uint32_t gate, uint64_t label)
{
	gate_space_t *space;

	if (task == UINT32_MAX || erx_backend_grow_table_room(&gate_spaces, task + 1) != ERX_OK)
		return (ERX_ENOMEM);
	space = gate_space(task);
	*space = (gate_space_t){ .fault_gate = gate, .label = label };
	erx_backend_grow_table_init(&space->faults, sizeof(erx_backend_gate_entry_t), &erx_fiasco_vm_records);
	return (ERX_OK);
}

int
erx_fiasco_gate_thread_room(uint32_t task, uint32_t index)
{
	return (erx_backend_grow_table_room(&gate_space(task)->faults, index + 1));
}

/* Its gates' notices are detached, which drops their references to the thread's kernel object. */
void
erx_fiasco_gate_thread_gone(uint32_t task, uint32_t index)
{
	const uint64_t id = gate_thread_id(task, index);
	const uint32_t capacity = erx_backend_grow_table_capacity(&gates.table);

	for (uint32_t gate = 0; gate < capacity; gate++) {
		const erx_backend_gate_t *const bound = erx_backend_gate_at(&gates, gate);

		if (bound != NULL && bound->thread == id)
			(void)l4_irq_detach((l4_cap_idx_t)gate_notice_cap(gate));
	}
	erx_backend_gate_thread_gone(&gates, id);
}

void
erx_fiasco_gate_task_gone(uint32_t task)
{
	for (uint32_t index = 0; index < ERX_FIASCO_TASK_THREADS; index++)
		erx_fiasco_gate_thread_gone(task, index);
}

/*
 * The exit record names the stopper's space, and no thread: a request's caller index
 * is the stopping task's own word, which the service cannot trust.
 */
void
erx_fiasco_gate_exit(uint32_t task, uint32_t stopper, int64_t status)
{
	gate_space_t *const space = gate_space(task);
	erx_backend_gate_t *const gate = gate_of(space);
	const erx_fault_t record = { .kind = ERX_FAULT_EXIT, .thread = GATE_THREAD_UNKNOWN, .space = stopper,
	    .status = status };

	if (space->fault_gate == GATE_NONE)
		return;
	if (gate == NULL) {
		space->dropped++;
		return;
	}
	gate_trigger(erx_backend_gate_post(&gates, gate, &space->exit, &record, space->label));
}

void
erx_fiasco_gate_space_close(uint32_t task)
{
	gate_space_t *const space = gate_space(task);
	const uint32_t faults = erx_backend_grow_table_capacity(&space->faults);

	erx_backend_gate_withdraw(&space->exit);
	for (uint32_t entry = 0; entry < faults; entry++)
		erx_backend_gate_withdraw(erx_backend_grow_table_at(&space->faults, entry));
	erx_backend_grow_table_clear(&space->faults);
}

/*
 * The entry is any unqueued one of the space's pool, since the message does not say
 * which thread faulted. A fault blocks its thread until the space stops, and a blocked
 * thread is never reaped unless its own task asks, so the queued faults never
 * outnumber the thread indices the pool was grown for. A task that reaps a faulted
 * thread and faults again at the same index can run the pool out, and its later
 * records are dropped: harm only to itself.
 */
bool
erx_fiasco_gate_fault(uint32_t task, const erx_fault_t *fault)
{
	gate_space_t *const space = gate_space(task);
	erx_backend_gate_t *const gate = gate_of(space);
	const uint32_t faults = erx_backend_grow_table_capacity(&space->faults);
	const erx_fault_t record = { .kind = (erx_fault_kind_t)fault->kind, .cause = fault->cause, .addr = fault->addr,
	    .pc = fault->pc, .thread = GATE_THREAD_UNKNOWN, .space = task };
	erx_backend_gate_entry_t *entry = NULL;

	if (space->fault_gate == GATE_NONE)
		return (false);
	for (uint32_t index = 0; index < faults && entry == NULL; index++) {
		erx_backend_gate_entry_t *const candidate = erx_backend_grow_table_at(&space->faults, index);

		if (candidate->gate == NULL)
			entry = candidate;
	}
	if (gate == NULL || entry == NULL)
		space->dropped++;
	else
		gate_trigger(erx_backend_gate_post(&gates, gate, entry, &record, space->label));
	return (true);
}

void
erx_fiasco_gate_free(uint32_t index)
{
	const uint32_t spaces = erx_backend_grow_table_capacity(&gate_spaces);
	erx_slot_pair_t *const notice = erx_backend_grow_table_at(&gate_notices, index);
	const uint64_t cap = gate_notice_cap(index);

	erx_backend_gate_close(&gates, index);
	if (gate_message(index)->made) {
		gate_message_t *const message = gate_message(index);
		const uint64_t ipc = erx_fiasco_task_pool_pair_cap(message->ipc.pair);

		/* Fiasco's delete of the IPC gate empties every holder's slot of it before the destroy answers. */
		erx_fiasco_caps_delete(&ipc, 1);
		erx_fiasco_task_pool_pair_free(&message->ipc.pair);
		message->made = false;
	}
	/* Fiasco's delete of the object detaches it and withdraws a notice still queued at its thread. */
	erx_fiasco_caps_delete(&cap, 1);
	erx_fiasco_task_pool_pair_free(notice);
	for (uint32_t task = 0; task < spaces; task++) {
		gate_space_t *const space = gate_space(task);

		if (space->fault_gate == index + 1)
			space->fault_gate = GATE_GONE;
	}
}

int
erx_fiasco_gate_create_body(const erx_fiasco_caller_t *caller, const erx_fiasco_arg_budget_t *budget, uint64_t *gate)
{
	return (erx_fiasco_object_create(caller, ERX_KIND_NEW_GATE, budget, gate_fill, NULL, gate));
}

/*
 * thread is no object, ERX_CAP_NULL, which unbinds; or one of the caller's own threads.
 * An entry the root or a creator holds of another task's thread is ERX_ENOTSUP, as on
 * Fiasco a gate's thread is always its binder's.
 */
int
erx_fiasco_gate_bind_body(const erx_fiasco_caller_t *caller, const erx_fiasco_arg_gate_t *gate,
    const erx_fiasco_arg_thread_t *thread, uint64_t label)
{
	erx_backend_gate_t *const bound = erx_backend_gate_at(&gates, *erx_fiasco_arg_gate_record(gate));
	gate_message_t *const message = gate_message(bound->index);
	const l4_cap_idx_t notice = (l4_cap_idx_t)gate_notice_cap(bound->index);
	uint64_t id = ERX_BACKEND_GATE_NO_THREAD;
	uint32_t index;

	_Static_assert(ERX_GATE_LABEL_END <= ERX_FIASCO_GATE_LABEL_END, "every label the ABI promises fits a Fiasco gate");
	if (label >= ERX_FIASCO_GATE_LABEL_END)
		return (ERX_EINVAL);
	if (erx_fiasco_arg_absent(thread)) {
		/* A message gate always has a receiver. */
		if (message->made)
			return (ERX_ENOTSUP);
		(void)l4_irq_detach(notice);
	} else {
		const int status = erx_fiasco_arg_thread_own(caller, thread, &index);

		if (status != ERX_OK)
			return (status);
		if (message->made && l4_error(l4_rcv_ep_bind_thread((l4_cap_idx_t)erx_fiasco_task_pool_pair_cap(message->ipc.pair),
		    (l4_cap_idx_t)erx_fiasco_task_thread_cap(caller->task, index), ERX_BACKEND_GATE_MESSAGE_WORD(label))) < 0)
			return (ERX_EINVAL);
		if (l4_error(l4_rcv_ep_bind_thread(notice, (l4_cap_idx_t)erx_fiasco_task_thread_cap(caller->task, index),
		    ERX_FIASCO_NOTICE_LABEL)) < 0)
			return (ERX_EINVAL);
		id = gate_thread_id(caller->task, index);
	}
	message->label = label;
	gate_trigger(erx_backend_gate_bind(bound, id));
	return (ERX_OK);
}

/*
 * Whether task may pass gate index into a space it created (docs/design-fiasco.md, "Message
 * gates"): a gate passes only bound, so a message gate always has a receiver; never once a
 * space names it as its fault gate; and never from a task of a band whose threads can run
 * above the base, so no caller gains a level by calling.
 */
int
erx_fiasco_gate_passes(uint32_t task, uint32_t index)
{
	const erx_fiasco_band_levels_t levels = erx_fiasco_band_levels(erx_fiasco_task(task)->bands.band);
	const uint32_t spaces = erx_backend_grow_table_capacity(&gate_spaces);

	if (erx_backend_gate_at(&gates, index)->thread == ERX_BACKEND_GATE_NO_THREAD || levels.ceiling != levels.base)
		return (ERX_ENOTSUP);
	for (uint32_t space = 0; space < spaces; space++)
		if (gate_space(space)->fault_gate == index + 1)
			return (ERX_ENOTSUP);
	return (gate_make(index));
}

/*
 * Why Fiasco refused a call through an admitted handle of gate, which the stub asks only
 * then (docs/design-fiasco.md, "Message gates", "The call"). A message gate is unbound
 * only by its thread's end, after which its Fiasco gate refuses every call: ERX_EDEAD,
 * through any handle. Any other gate has no message gate in the caller's slot (a fault
 * gate, a gate before its pass, a creator's own handle): ERX_ENOTSUP. The answer is the
 * gate's state when asked, so a gate bound again after the refusal answers ERX_ENOTSUP.
 */
int
erx_fiasco_gate_call_body(const erx_fiasco_arg_gate_t *gate)
{
	const uint32_t index = *erx_fiasco_arg_gate_record(gate);
	const bool message_gate = gate_message(index)->made;

	if (message_gate && erx_backend_gate_at(&gates, index)->thread == ERX_BACKEND_GATE_NO_THREAD)
		return (ERX_EDEAD);
	return (ERX_ENOTSUP);
}

/*
 * The IPC gate of gate index, made at its first pass, which only erx_fiasco_gate_passes
 * reaches once the gate is bound, on the bound thread with the last bind's label. A gate
 * with an IPC gate is a message gate from then on.
 */
static int
gate_make(uint32_t index)
{
	gate_message_t *const message = gate_message(index);
	const uint64_t thread = erx_backend_gate_at(&gates, index)->thread - 1;

	if (!message->made) {
		if (!erx_fiasco_task_pool_pair_take(&message->ipc.pair))
			return (ERX_ENOMEM);
		if (erx_fiasco_charge_gate(erx_fiasco_task_pool_pair_cap(message->ipc.pair),
		    erx_fiasco_task_thread_cap((uint32_t)(thread / ERX_FIASCO_TASK_THREADS),
		    (uint32_t)(thread % ERX_FIASCO_TASK_THREADS)), ERX_BACKEND_GATE_MESSAGE_WORD(message->label)) != ERX_OK) {
			erx_fiasco_task_pool_pair_free(&message->ipc.pair);
			return (ERX_ENOMEM);
		}
		message->made = true;
	}
	return (ERX_OK);
}

/*
 * The one placement of a gate's capability in a holder: its IPC gate, at the gate slot of
 * the holder's entry when the entry's rights hold CALL. Only a pass makes the IPC gate
 * (gate_make), so the creator's own entries of a gate never passed hold nothing. An entry
 * past the holder's gate window, as every entry of the root's is (root_layout.h), is
 * ERX_ENOTSUP.
 */
int
erx_fiasco_gate_place(uint32_t task, uint32_t index, uint64_t handle, uint32_t rights)
{
	gate_message_t *const message = gate_message(index);

	if ((rights & ERX_HR_CALL) == 0 || !message->made)
		return (ERX_OK);
	return (erx_fiasco_charge_place_gate(task, message->ipc, ERX_BACKEND_HANDLE_NUMBER(handle)));
}

int
erx_fiasco_gate_take_body(const erx_fiasco_caller_t *caller, uint64_t *taken, uint64_t *label)
{
	const uint32_t task = caller->task;
	erx_fiasco_thread_record_t *const thread = erx_fiasco_task_record(task, caller->thread);
	uint64_t words[sizeof(erx_fault_t) / sizeof(uint64_t)];
	erx_backend_gate_t *again;
	erx_fault_t record;

	_Static_assert(sizeof(words) <= sizeof(thread->utcb.mr), "a record fits the message registers");
	if (thread == NULL || erx_fiasco_task(task)->threads[caller->thread] == ERX_FIASCO_TASK_THREAD_ABSENT)
		return (ERX_EINVAL);
	*taken = erx_backend_gate_take(&gates, gate_thread_id(task, caller->thread), &record, label, &again);
	gate_trigger(again);
	if (*taken != 0) {
		__builtin_memcpy(words, &record, sizeof(words));
		for (size_t word = 0; word < sizeof(words) / sizeof(words[0]); word++)
			atomic_store_explicit(&thread->utcb.mr[word], words[word], memory_order_relaxed);
	} else {
		gate_trigger(GATE_EMPTY_TAKE_NOTICE(gate_thread_id(task, caller->thread)));
	}
	return (ERX_OK);
}

static gate_space_t *
gate_space(uint32_t task)
{
	return (erx_backend_grow_table_at(&gate_spaces, task));
}

static gate_message_t *
gate_message(uint32_t index)
{
	return (erx_backend_grow_table_at(&gate_messages, index));
}

/* A thread's id in the core: never ERX_BACKEND_GATE_NO_THREAD, and below 2^32 for every task the table can hold. */
static uint64_t
gate_thread_id(uint32_t task, uint32_t index)
{
	return ((uint64_t)task * ERX_FIASCO_TASK_THREADS + index + 1);
}

/* A step of the core named this gate's notice: l4_irq_trigger, which never waits. */
static void
gate_trigger(const erx_backend_gate_t *gate)
{
	if (gate != NULL)
		(void)l4_irq_trigger((l4_cap_idx_t)gate_notice_cap(gate->index));
}

#ifdef ERX_FIASCO_TEST_HOOKS
/* The first gate bound to thread, or NULL. */
static const erx_backend_gate_t *
gate_bound_to(uint64_t thread)
{
	const uint32_t capacity = erx_backend_grow_table_capacity(&gates.table);

	for (uint32_t index = 0; index < capacity; index++) {
		const erx_backend_gate_t *const gate = erx_backend_gate_at(&gates, index);

		if (gate != NULL && gate->thread == thread)
			return (gate);
	}
	return (NULL);
}
#endif

static uint64_t
gate_notice_cap(uint32_t index)
{
	return (erx_fiasco_task_pool_pair_cap(*(const erx_slot_pair_t *)erx_backend_grow_table_at(&gate_notices, index)));
}

static erx_backend_gate_t *
gate_of(const gate_space_t *space)
{
	if (space->fault_gate == GATE_NONE || space->fault_gate == GATE_GONE)
		return (NULL);
	return (erx_backend_gate_at(&gates, space->fault_gate - 1));
}

/*
 * The gate and its notice, or neither: the notice is part of the gate, made from the
 * root's factory into a pool slot no handle names, so only the service binds, triggers
 * or detaches it.
 */
static int
gate_fill(uint32_t index, const void *request)
{
	erx_slot_pair_t *notice;

	(void)request;
	if (erx_backend_grow_table_room(&gate_notices, index + 1) != ERX_OK ||
	    erx_backend_grow_table_room(&gate_messages, index + 1) != ERX_OK)
		return (ERX_ENOMEM);
	*gate_message(index) = (gate_message_t){ .made = false };
	notice = erx_backend_grow_table_at(&gate_notices, index);
	if (!erx_fiasco_task_pool_pair_take(notice))
		return (ERX_ENOMEM);
	if (erx_fiasco_charge_irq(erx_fiasco_task_pool_pair_cap(*notice)) != ERX_OK) {
		erx_fiasco_task_pool_pair_free(notice);
		return (ERX_ENOMEM);
	}
	if (erx_backend_gate_open(&gates, index) != ERX_OK) {
		const uint64_t cap = erx_fiasco_task_pool_pair_cap(*notice);

		erx_fiasco_caps_delete(&cap, 1);
		erx_fiasco_task_pool_pair_free(notice);
		return (ERX_ENOMEM);
	}
	return (ERX_OK);
}

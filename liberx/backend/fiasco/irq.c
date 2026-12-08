/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The IRQ calls' bodies, on the service, which alone touches this table
 * (docs/design-fiasco.md, "Interrupts and readiness"). An IRQ object is an object
 * record of type IRQ, any task's to make as a doorbell and the root's alone as a line or an MSI,
 * and any holder's to bind; its kernel object sits in one of the root's slots, kept here
 * with its bind. A holder triggers and acks it itself, on the capability erx_fiasco_irq_place
 * put at its entry's IRQ slot, with no request (docs/design-fiasco.md, "Handles"). The root binds
 * into any group it holds, as the domain library binds a domain's bell, and the root's own
 * drivers their lines; another holder binds only within the group it is the home of or
 * a group it created (irq_group_allowed).
 *
 * A bind gives the object a free entry of its group, one of the 64 the group's home
 * task has labels for, stores the caller's label on the home's label page through the
 * window, and only then binds the object to the home's dispatcher with the entry as
 * Fiasco's label, so a delivery never reaches an entry before its label. Until the
 * group has a home with a dispatcher the bind waits, and group.c makes it once both
 * exist; a software fire before then arrives at the bind, as Fiasco keeps it for a
 * detached object. A bind goes with its group, whose end detaches the object.
 *
 * A bind to a thread of the caller's own task takes its entry from the same 64, which the
 * task's objects share whether bound into its home group or to one of its threads, and is
 * made at once, the thread being Fiasco's receiver (docs/design-fiasco.md, "Urgency", "A
 * bind to a thread"). It goes at the thread's reaping and at its task's stop. A homeless
 * group's binds pick their entries among the group's own, so the bind a home's arrival
 * makes takes another entry where one of the home's thread binds holds its own. A bound
 * line stays masked until the holder's first ack after the bind (docs/design-kernel.md,
 * "IRQ objects"), and from each delivery until its ack, which is Fiasco's own behaviour
 * for a level interrupt. The ack is the holder's own unmask, so one made while the bind
 * waits reaches an object with no receiver and opens nothing the make keeps.
 *
 * An MSI object is a line of the manifest's MSI frame, the lowest that no object holds
 * (msi_lines.c), set edge-triggered and bound as a line is; its create answers the
 * frame's doorbell and the line's interrupt id (docs/design-pcie.md, "The MSI frame on
 * Fiasco").
 */

#include <stdatomic.h>
#include <stdbool.h>
#include <stdint.h>

#include <l4/sys/consts.h>
#include <l4/sys/factory.h>
#include <l4/sys/icu.h>
#include <l4/sys/irq.h>
#include <l4/sys/rcv_endpoint.h>
#include <l4/sys/task.h>

#include "liberx/backend/core/gate.h"
#include "liberx/backend/core/handles.h"
#include "liberx/backend/core/park_table.h"
#include "liberx/backend/core/vm_table.h"
#include "liberx/backend/fiasco/charge.h"
#include "liberx/backend/fiasco/group.h"
#include "liberx/backend/fiasco/group_impl.h"
#include "liberx/backend/fiasco/msi_lines.h"
#include "liberx/backend/fiasco/object.h"
#include "liberx/backend/fiasco/object_impl.h"
#include "liberx/backend/fiasco/root_layout.h"
#include "liberx/backend/fiasco/service.h"
#include "liberx/backend/fiasco/service_task_impl.h"
#include "liberx/backend/fiasco/service_wire.h"
#include "liberx/backend/fiasco/thread.h"
#include "liberx/backend/fiasco/vm.h"
#include "liberx/backend/fiasco/vm_impl.h"

/* An index that names no group or task, for irq_entries_used. */
#define IRQ_NONE	UINT32_MAX
/*
 * The MSI frame's doorbell, the register a function writes the line's interrupt id to,
 * at this offset from the frame's base (docs/design-platforms.md, "MSI frames").
 */
#define IRQ_MSI_DOORBELL	UINT64_C(0x40)

/* Where a bound object's deliveries go. */
typedef enum irq_to {
	IRQ_TO_NONE = 0,	/* unbound */
	IRQ_TO_GROUP,		/* a group's: its home's dispatcher, once the group has a home with one */
	IRQ_TO_THREAD		/* one worker thread's, of the task that bound it, made at once */
} irq_to_t;

/* An object's receiver: the tag says which of the fields it names. */
typedef struct irq_bind {
	irq_to_t	to;
	union {
		uint32_t	group;		/* IRQ_TO_GROUP: the group record's index */
		struct {
			uint32_t task;		/* IRQ_TO_THREAD: the thread's task */
			uint32_t index;		/* and its index there */
		} thread;
	};
} irq_bind_t;

/* One kernel object, what it fires from, and its bind. */
typedef struct irq_object {
	uint32_t	record;	/* the object record's index plus one, 0 for a free slot */
	uint32_t	kind;	/* ERX_IRQ_SOFT, ERX_IRQ_LINE or ERX_IRQ_MSI */
	uint32_t	line;	/* a line's or an MSI's interrupt id, 0 for a software object */
	irq_bind_t	bind;
	uint32_t	entry;	/* its entry of the label page, while bound */
	bool		made;	/* bound to its receiver, not waiting for a group's home */
	uint64_t	generation;	/* a made thread bind's (erx_backend_gate_label_store), else 0 */
	uint64_t	label;	/* the caller's, which the home's label page holds once made */
} irq_object_t;

static irq_object_t irq_objects[ERX_FIASCO_IRQS_MAX];

static void	irq_unbind(irq_object_t *);

/* What a create's fill reads, and the reply an MSI's message goes to. */
typedef struct irq_make {
	const erx_fiasco_irq_create_view_t *request;
	erx_fiasco_reply_t *reply;
} irq_make_t;
/* The manifest's MSI frame: its lines and its doorbell, no lines until the root sets it. */
static erx_fiasco_msi_range_t irq_msi_range;
static uint64_t irq_msi_doorbell;

static l4_cap_idx_t
irq_cap(const irq_object_t *object)
{
	return ((l4_cap_idx_t)erx_fiasco_irq_object_cap((uint32_t)(object - irq_objects)));
}

/* The slot an IRQ record's object is in: every live IRQ record has one. */
static irq_object_t *
irq_of(uint32_t record)
{
	for (uint32_t slot = 0; slot < ERX_FIASCO_IRQS_MAX; slot++)
		if (irq_objects[slot].record == record + 1)
			return (&irq_objects[slot]);
	return (NULL);
}

/* The object an admitted argument names: a live IRQ record holds one from its fill to its free. */
static irq_object_t *
irq_admitted(const erx_fiasco_arg_irq_t *irq)
{
	return (irq_of(*erx_fiasco_arg_irq_record(irq)));
}

/* The home task's label page, through the window; NULL when the task has given it up. */
static _Atomic uint64_t *
irq_label_page(uint32_t home)
{
	const uintptr_t window = erx_fiasco_vm_task_window(home, (uint64_t)(uintptr_t)erx_fiasco_labels());

	_Static_assert(ERX_BACKEND_GATE_PAGE_WORDS * sizeof(uint64_t) <= ERX_PAGE_SIZE, "a label page is one page");
	return (window == 0 ? NULL : (_Atomic uint64_t *)window);
}

/*
 * Stores the object's label and generation as its entry's on the home task's label page,
 * and the word Fiasco's label carries for it in *word; ERX_EINVAL when the task has given
 * up the page.
 */
static int
irq_label_store(uint32_t home, const irq_object_t *object, uint64_t *word)
{
	_Atomic uint64_t *const page = irq_label_page(home);

	if (page == NULL)
		return (ERX_EINVAL);
	*word = erx_backend_gate_label_store(page, object->entry, object->generation, object->label);
	return (ERX_OK);
}

/* The group a task's row names as its home, or IRQ_NONE. */
static uint32_t
irq_home_group(const erx_fiasco_task_t *row)
{
	return (row->group == 0 ? IRQ_NONE : row->group - 1);
}

static bool
irq_bound(const irq_object_t *object)
{
	return (object->bind.to != IRQ_TO_NONE);
}

static bool
irq_to_group(const irq_object_t *object, uint32_t group)
{
	return (object->bind.to == IRQ_TO_GROUP && object->bind.group == group);
}

static bool
irq_to_task(const irq_object_t *object, uint32_t task)
{
	return (object->bind.to == IRQ_TO_THREAD && object->bind.thread.task == task);
}

static bool
irq_to_thread(const irq_object_t *object, uint32_t task, uint32_t index)
{
	return (irq_to_task(object, task) && object->bind.thread.index == index);
}

/* Whether two binds name the same receiver. */
static bool
irq_same(const irq_bind_t *a, const irq_bind_t *b)
{
	switch (a->to) {
	case IRQ_TO_GROUP:
		return (b->to == IRQ_TO_GROUP && a->group == b->group);
	case IRQ_TO_THREAD:
		return (b->to == IRQ_TO_THREAD && a->thread.task == b->thread.task && a->thread.index == b->thread.index);
	default:
		return (b->to == IRQ_TO_NONE);
	}
}

/*
 * The entries of a label page that objects other than except hold: those bound into
 * group and those bound to a thread of task, either IRQ_NONE for none.
 */
static uint64_t
irq_entries_used(uint32_t group, uint32_t task, const irq_object_t *except)
{
	uint64_t used = 0;

	_Static_assert(ERX_BACKEND_PARK_OBJECTS_MAX == 64, "a label page's entries fill one word");
	for (const irq_object_t *object = irq_objects; object < irq_objects + ERX_FIASCO_IRQS_MAX; object++)
		if (object != except && ((group != IRQ_NONE && irq_to_group(object, group)) ||
		    (task != IRQ_NONE && irq_to_task(object, task))))
			used |= UINT64_C(1) << object->entry;
	return (used);
}

/* The lowest entry used leaves free, or ERX_BACKEND_PARK_OBJECTS_MAX when it leaves none. */
static uint32_t
irq_free_entry(uint64_t used)
{
	return (used == UINT64_MAX ? ERX_BACKEND_PARK_OBJECTS_MAX : (uint32_t)__builtin_ctzll(~used));
}

/*
 * The task whose label page holds a bound object's entry, and the thread of it Fiasco
 * delivers to: a thread bind's own, or the dispatcher of a group's home; false while a
 * group has no home with a dispatcher, and for an unbound object.
 */
static bool
irq_receiver(const irq_object_t *object, uint32_t *home, uint32_t *thread)
{
	switch (object->bind.to) {
	case IRQ_TO_THREAD:
		*home = object->bind.thread.task;
		*thread = object->bind.thread.index;
		return (true);
	case IRQ_TO_GROUP:
		if (!erx_fiasco_task_group_home(object->bind.group, home) || erx_fiasco_task(*home)->dispatcher == 0)
			return (false);
		*thread = erx_fiasco_task(*home)->dispatcher - 1;
		return (true);
	default:
		return (false);
	}
}

/*
 * Tries to make a waiting bind: once it has a receiver, stores the label and binds the
 * object to the receiver, setting made; a line stays masked until the holder's ack. A
 * group's bind is generation 0, its word the entry alone, which the dispatcher posts; a
 * thread's takes its task's next generation, whose word Fiasco's label carries, so the
 * thread's receive tells this bind's deliveries from an earlier bind's of the same entry
 * (erx_backend_gate_delivery). The count is the task's, so a delivery shows nothing of
 * another task's binds. Before then the bind keeps waiting, made stays false, and the
 * result is ERX_OK; a refusal of the label page or of the kernel's bind is ERX_EINVAL.
 */
static int
irq_try_make(irq_object_t *object)
{
	uint32_t home, thread;
	uint64_t word;

	if (!irq_receiver(object, &home, &thread))
		return (ERX_OK);
	object->generation = 0;
	if (object->bind.to == IRQ_TO_THREAD) {
		erx_fiasco_task_t *const row = erx_fiasco_task(home);

		/* At one bind a microsecond a task's generations last over four thousand years. */
		if (row->thread_binds + 1 >= ERX_BACKEND_GATE_GENERATION_END)
			return (ERX_EINVAL);
		object->generation = ++row->thread_binds;
	}
	if (irq_label_store(home, object, &word) != ERX_OK)
		return (ERX_EINVAL);
	if (l4_error(l4_rcv_ep_bind_thread(irq_cap(object), (l4_cap_idx_t)erx_fiasco_task_thread_cap(home, thread), word)) < 0)
		return (ERX_EINVAL);
	object->made = true;
	return (ERX_OK);
}

/*
 * At a homeless group's join: moves an object of the group to an entry of its new home's
 * label page that no other object of the home holds, where one of the home's thread binds
 * holds its own, so every entry of a homed task is one object's from the join on, dispatcher
 * or none. The join's admission left the home room for every object (erx_fiasco_group_admit).
 */
static void
irq_entry_settle(irq_object_t *object, uint32_t group, uint32_t home)
{
	const uint64_t used = irq_entries_used(group, home, object);

	if ((used & (UINT64_C(1) << object->entry)) != 0)
		object->entry = irq_free_entry(used);
}

/*
 * Binds an unbound object to the receiver to names under label, at the lowest entry used
 * leaves free, and makes the bind if it can; a failed make leaves the object unbound.
 */
static int
irq_bind_new(irq_object_t *object, irq_bind_t to, uint64_t label, uint64_t used)
{
	const uint32_t entry = irq_free_entry(used);
	int status;

	if (entry == ERX_BACKEND_PARK_OBJECTS_MAX)
		return (ERX_ELIMIT);
	/* A new bind starts unacknowledged: an unbind left the line masked, as a create did. */
	object->bind = to;
	object->entry = entry;
	object->label = label;
	status = irq_try_make(object);
	if (status != ERX_OK)
		irq_unbind(object);
	return (status);
}

/* A move to the receiver it has: only the label a later delivery reports changes. */
static int
irq_relabel(irq_object_t *object, uint64_t label)
{
	const uint64_t was = object->label;
	uint32_t home, thread;
	uint64_t word;

	object->label = label;
	if (object->made && irq_receiver(object, &home, &thread) && irq_label_store(home, object, &word) != ERX_OK) {
		object->label = was;
		return (ERX_EINVAL);
	}
	return (ERX_OK);
}

/*
 * The bind goes: Fiasco masks a line it detaches, and owes a software object's later
 * fire to the next bind. The entry's label is cleared first, generation 0 with label 0,
 * so a group's delivery still listed under it reports 0, which names no sink, and a
 * thread's receive of a word already taken reads another generation and is nothing.
 */
static void
irq_unbind(irq_object_t *object)
{
	uint32_t home, thread;
	uint64_t word;

	if (object->made) {
		object->generation = 0;
		object->label = 0;
		if (irq_receiver(object, &home, &thread))
			(void)irq_label_store(home, object, &word);
		(void)l4_irq_detach(irq_cap(object));
	}
	object->bind = (irq_bind_t){ .to = IRQ_TO_NONE };
	object->made = false;
}

/*
 * Whether a line or an MSI object holds the interrupt: the object table is the one
 * record of it, and a wired line inside the frame's range is never taken for an MSI.
 */
static bool
irq_msi_held(uint32_t line, const void *context)
{
	(void)context;
	for (const irq_object_t *object = irq_objects; object < irq_objects + ERX_FIASCO_IRQS_MAX; object++)
		if (object->record != 0 && object->kind != ERX_IRQ_SOFT && object->line == line)
			return (true);
	return (false);
}

/* The interrupt id an object of the request's kind fires from: a line's selector, or the frame's lowest free line. */
static int
irq_line_choose(const erx_fiasco_irq_create_view_t *request, uint32_t *line)
{
	switch (request->kind) {
	case ERX_IRQ_LINE:
		*line = (uint32_t)request->selector;
		return (ERX_OK);
	case ERX_IRQ_MSI:
		return (erx_fiasco_msi_line_take(irq_msi_range, irq_msi_held, NULL, line));
	default:
		*line = 0;
		return (ERX_OK);
	}
}

/*
 * Attaches the slot's kernel object to its interrupt, false when the kernel will not:
 * a frame's line is set edge-triggered first, as every frame line is
 * (docs/design-platforms.md, "MSI frames").
 */
static bool
irq_attach(const irq_object_t *slot, uint32_t kind, uint32_t line)
{
	if (kind == ERX_IRQ_MSI && l4_error(l4_icu_set_mode(L4_BASE_ICU_CAP, line, L4_IRQ_F_POS_EDGE)) < 0)
		return (false);
	return (l4_error(l4_icu_bind(L4_BASE_ICU_CAP, line, irq_cap(slot))) >= 0);
}

/*
 * The record's object, in the lowest free slot: a line's or an MSI's is attached to its
 * interrupt here, and an MSI's message goes to the create's reply.
 */
static int
irq_fill(uint32_t record, const void *argument)
{
	const irq_make_t *const make = argument;
	const erx_fiasco_irq_create_view_t *const request = make->request;
	const uint32_t kind = (uint32_t)request->kind;
	irq_object_t *object = irq_objects;
	uint32_t line;
	int status;

	while (object < irq_objects + ERX_FIASCO_IRQS_MAX && object->record != 0)
		object++;
	if (object == irq_objects + ERX_FIASCO_IRQS_MAX)
		return (ERX_ENOMEM);
	status = irq_line_choose(request, &line);
	if (status != ERX_OK)
		return (status);
	if (erx_fiasco_charge_irq(irq_cap(object)) != ERX_OK)
		return (ERX_ENOMEM);
	if (kind != ERX_IRQ_SOFT && !irq_attach(object, kind, line)) {
		(void)l4_task_delete_obj(L4_BASE_TASK_CAP, irq_cap(object));
		return (ERX_EBUSY);
	}
	*object = (irq_object_t){ .record = record + 1, .kind = kind, .line = line };
	if (kind == ERX_IRQ_MSI) {
		make->reply->second = irq_msi_doorbell;
		make->reply->third = line;
	}
	return (ERX_OK);
}

bool
erx_fiasco_irq_msi_frame(const erx_mf_msi_frame_t *frame)
{
	uint64_t doorbell;

	/* The reader bounds first and count each; a frame's lines and its doorbell are checked whole here. */
	if (frame->count != 0 && (frame->base == 0 || frame->first + frame->count > ERX_MSI_FRAME_LINES_MAX ||
	    __builtin_add_overflow(frame->base, IRQ_MSI_DOORBELL, &doorbell)))
		return (false);
	irq_msi_range = (erx_fiasco_msi_range_t){ .first = frame->first, .count = frame->count };
	irq_msi_doorbell = frame->count != 0 ? doorbell : 0;
	return (true);
}

int
erx_fiasco_irq_create_body(const erx_fiasco_caller_t *caller, const erx_fiasco_irq_create_view_t *request,
    const erx_fiasco_arg_budget_t *budget, erx_fiasco_reply_t *reply)
{
	static const erx_create_kind_t kinds[] = {
		[ERX_IRQ_SOFT] = ERX_KIND_SOFTWARE_IRQ,
		[ERX_IRQ_LINE] = ERX_KIND_LINE_IRQ,
		[ERX_IRQ_MSI] = ERX_KIND_MSI_IRQ,
	};
	const irq_make_t make = { .request = request, .reply = reply };

	if (request->kind >= sizeof(kinds) / sizeof(kinds[0]))
		return (ERX_EINVAL);
	/* A line and an MSI are the root's alone. */
	if (!erx_fiasco_caller_root(caller) && request->kind != ERX_IRQ_SOFT)
		return (ERX_ENOTSUP);
	/* A line names its interrupt; an MSI's is the frame's to choose, so it names none. */
	if (request->selector > UINT32_MAX || (request->kind == ERX_IRQ_MSI && request->selector != 0))
		return (ERX_EINVAL);
	return (erx_fiasco_object_create(caller, kinds[request->kind], budget, irq_fill, &make, &reply->first));
}

/*
 * Whether the task may bind into the group record, or move or unbind an object bound
 * there: the root in any group it holds; any other task in the group it is the home of
 * (docs/design-fiasco.md, "Device records"), so a holder's driver binds the line it was
 * given to its own group and reaches no other domain's; and in a group it created, so a
 * session binds a program's doorbell into the program's group, whose home is the
 * program (docs/design-programs.md, "The channel"). A group's home is its creator or a
 * space below it, since group handles pass only down and a thread is created only in
 * its caller's own space or one the caller created. A task's row names the one group
 * it is the home of (group.c), the group's record its creator, and both are live.
 */
static bool
irq_group_allowed(uint32_t task, uint32_t group)
{
	return (task == ERX_FIASCO_TASK_ROOT || erx_fiasco_task(task)->group == group + 1 ||
	    erx_fiasco_object_at(group)->creator == task);
}

/*
 * Whether the task may move or unbind a bound object: one bound into a group, as it may
 * bind there; one bound to a thread, the root or the thread's own task.
 */
static bool
irq_receiver_allowed(uint32_t task, const irq_object_t *object)
{
	switch (object->bind.to) {
	case IRQ_TO_THREAD:
		return (task == ERX_FIASCO_TASK_ROOT || object->bind.thread.task == task);
	case IRQ_TO_GROUP:
		return (irq_group_allowed(task, object->bind.group));
	default:
		return (true);
	}
}

/*
 * The target is a group, ERX_CAP_SELF's home group among them as admission resolved it,
 * or a worker thread of the caller's own task other than its dispatcher, whose create
 * the task row recorded (an executor's wait is its group's ready list, and the
 * dispatcher's deliveries are its group's readiness, so neither is a receiver). A bound
 * object moves only to the receiver it has, which changes its label; any other target
 * is ERX_ENOTSUP until it is unbound.
 */
int
erx_fiasco_irq_bind_body(const erx_fiasco_caller_t *caller, const erx_fiasco_arg_irq_t *irq,
    const erx_fiasco_arg_object_t *target, uint64_t label)
{
	irq_object_t *const object = irq_admitted(irq);
	const uint32_t task = caller->task;
	const erx_fiasco_task_t *const row = erx_fiasco_task(task);
	irq_bind_t to;
	uint32_t thread, home;
	int status;

	if (irq_bound(object) && !irq_receiver_allowed(task, object))
		return (ERX_ETYPE);
	if (erx_fiasco_arg_object_type(target) == ERX_K_THREAD) {
		status = erx_fiasco_arg_object_thread_own(caller, target, &thread);
		if (status != ERX_OK)
			return (status);
		if (row->dispatcher == thread + 1 || erx_fiasco_task_thread_executor(row, thread))
			return (ERX_ETYPE);
		to = (irq_bind_t){ .to = IRQ_TO_THREAD, .thread = { .task = task, .index = thread } };
		if (irq_bound(object))
			return (irq_same(&object->bind, &to) ? irq_relabel(object, label) : ERX_ENOTSUP);
		return (irq_bind_new(object, to, label, irq_entries_used(irq_home_group(row), task, NULL)));
	}
	to = (irq_bind_t){ .to = IRQ_TO_GROUP, .group = erx_fiasco_group_named(task, erx_fiasco_arg_object_record(target)) };
	if (!irq_group_allowed(task, to.group))
		return (ERX_ETYPE);
	if (irq_bound(object))
		return (irq_same(&object->bind, &to) ? irq_relabel(object, label) : ERX_ENOTSUP);
	return (irq_bind_new(object, to, label,
	    irq_entries_used(to.group, erx_fiasco_task_group_home(to.group, &home) ? home : IRQ_NONE, NULL)));
}

int
erx_fiasco_irq_unbind_body(const erx_fiasco_caller_t *caller, const erx_fiasco_arg_irq_t *irq)
{
	irq_object_t *const object = irq_admitted(irq);

	if (irq_bound(object) && !irq_receiver_allowed(caller->task, object))
		return (ERX_ETYPE);
	irq_unbind(object);
	return (ERX_OK);
}

int
erx_fiasco_irq_place(uint32_t task, uint32_t record, uint64_t handle, uint32_t rights)
{
	const uint32_t index = ERX_BACKEND_HANDLE_NUMBER(handle) - 1;
	const irq_object_t *const object = irq_of(record);

	if ((rights & (ERX_HR_TRIGGER | ERX_HR_ACK)) == 0)
		return (ERX_OK);
	/* Every live IRQ record has its object, so a record with none is the root's defect. */
	if (object == NULL)
		erx_fiasco_end_refused("erx: service: an IRQ record with no object\n");
	return (erx_fiasco_charge_place_irq(task, (uint32_t)(object - irq_objects), index));
}

void
erx_fiasco_irq_unplace(uint32_t task, uint32_t entry)
{
	const uint32_t index = entry - 1;

	(void)l4_task_unmap(erx_fiasco_task_cap(task), l4_obj_fpage(erx_fiasco_irq_slot_cap(index), 0, L4_CAP_FPAGE_RWSD),
	    L4_FP_ALL_SPACES);
}

void
erx_fiasco_irq_free(uint32_t record)
{
	irq_object_t *const object = irq_of(record);

	irq_unbind(object);
	(void)l4_task_delete_obj(L4_BASE_TASK_CAP, irq_cap(object));
	*object = (irq_object_t){ 0 };
}

bool
erx_fiasco_irq_group_fits(uint32_t record, uint32_t task)
{
	return ((uint32_t)__builtin_popcountll(irq_entries_used(record, IRQ_NONE, NULL)) +
	    (uint32_t)__builtin_popcountll(irq_entries_used(IRQ_NONE, task, NULL)) <= ERX_BACKEND_PARK_OBJECTS_MAX);
}

/*
 * A bind the kernel refuses here has no caller to tell, so it goes, leaving the object
 * unbound. Its entry settled while the group has a home, so the make needs no entry.
 */
void
erx_fiasco_irq_group_ready(uint32_t record)
{
	uint32_t home;
	const bool homed = erx_fiasco_task_group_home(record, &home);

	for (irq_object_t *object = irq_objects; object < irq_objects + ERX_FIASCO_IRQS_MAX; object++) {
		if (!irq_to_group(object, record) || object->made)
			continue;
		if (homed)
			irq_entry_settle(object, record, home);
		if (irq_try_make(object) != ERX_OK)
			irq_unbind(object);
	}
}

void
erx_fiasco_irq_group_end(uint32_t record)
{
	for (irq_object_t *object = irq_objects; object < irq_objects + ERX_FIASCO_IRQS_MAX; object++)
		if (irq_to_group(object, record))
			irq_unbind(object);
}

void
erx_fiasco_irq_thread_gone(uint32_t task, uint32_t index)
{
	for (irq_object_t *object = irq_objects; object < irq_objects + ERX_FIASCO_IRQS_MAX; object++)
		if (irq_to_thread(object, task, index))
			irq_unbind(object);
}

bool
erx_fiasco_irq_thread_bound(uint32_t task, uint32_t index)
{
	for (const irq_object_t *object = irq_objects; object < irq_objects + ERX_FIASCO_IRQS_MAX; object++)
		if (irq_to_thread(object, task, index))
			return (true);
	return (false);
}

void
erx_fiasco_irq_task_gone(uint32_t task)
{
	for (irq_object_t *object = irq_objects; object < irq_objects + ERX_FIASCO_IRQS_MAX; object++)
		if (irq_to_task(object, task))
			irq_unbind(object);
}

#ifdef ERX_FIASCO_TEST_HOOKS
static bool
irq_slot_empty(l4_cap_idx_t slot)
{
	return (l4_msgtag_label(l4_task_cap_valid(L4_BASE_TASK_CAP, slot)) == 0);
}

static void
irq_probe_place(l4_cap_idx_t from, l4_cap_idx_t to)
{
	erx_fiasco_charge_test_place(from, to);
}

/*
 * The boot probe of docs/design-fiasco.md, "Handles": in the root's own space, a capability
 * placed at slot 65,535, the last slot of the last window erx_space_create admits, holds,
 * one at 65,536 is refused, and the slot before them stays empty; a selector 2^39 above
 * that empty slot does not reach it either. The root's slot 65,535 is at the end of its
 * slot pool, which hands out pairs lowest first and which a test machine never fills.
 * The capability is the one placed for the root's handle irq; the result is NULL, or the
 * failure line.
 */
const char *
erx_fiasco_test_object_space_probe(uint64_t irq)
{
	const l4_cap_idx_t placed = (l4_cap_idx_t)erx_fiasco_irq_slot_cap(ERX_BACKEND_HANDLE_NUMBER(irq) - 1);
	const l4_cap_idx_t last = (l4_cap_idx_t)(ERX_FIASCO_OBJ_SPACE_SLOTS - 1) << L4_CAP_SHIFT;
	const l4_cap_idx_t before = last - L4_CAP_OFFSET, past = last + L4_CAP_OFFSET;
	const l4_cap_idx_t alias = before + ((l4_cap_idx_t)1 << (39 + L4_CAP_SHIFT));
	const char *reason = NULL;

	_Static_assert(ERX_FIASCO_IRQ_SLOT_BASE + ERX_FIASCO_CAP_LIMIT_MAX - 2 == ERX_FIASCO_OBJ_SPACE_SLOTS - 1,
	    "the last window's last slot is the object space's");
	if (irq_slot_empty(placed) || !irq_slot_empty(before) || !irq_slot_empty(last))
		return ("erx: irq: the probe's slots are not as the layout says FAILED\n");
	irq_probe_place(placed, last);
	if (irq_slot_empty(last) || l4_msgtag_label(l4_task_cap_equal(L4_BASE_TASK_CAP, placed, last)) != 1)
		reason = "erx: irq: no capability at the object space's last slot FAILED\n";
	irq_probe_place(placed, past);
	if (reason == NULL && !irq_slot_empty(past))
		reason = "erx: irq: a capability past the object space's last slot FAILED\n";
	irq_probe_place(placed, alias);
	if (reason == NULL && (!irq_slot_empty(before) || irq_slot_empty(last)))
		reason = "erx: irq: a selector 2^39 above a slot reached it FAILED\n";
	(void)l4_task_unmap(L4_BASE_TASK_CAP, l4_obj_fpage(last, 0, L4_CAP_FPAGE_RWSD), L4_FP_ALL_SPACES);
	if (reason == NULL && !irq_slot_empty(last))
		reason = "erx: irq: the probe's capability stayed FAILED\n";
	return (reason);
}
#endif

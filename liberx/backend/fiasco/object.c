/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The effects around handles.c: which table is a task's, and what ending an object
 * of each type gives back. Every decision about records, generations and entries is
 * the core's.
 *
 * Each task's range table keeps its mapping records (vm.c); a record here counts them,
 * so an object with no handle lives while a mapping does. An object that goes while
 * mapped, by its creator's destroy or its creator's end, is revoked first: every
 * mapping of it, in every task, goes at once.
 *
 * No budget or space ends inside a task's end. The close of a task's handle table
 * ends nothing: it marks the records it frees and those the task created, and the
 * service ends the marked records once the request, fault or teardown piece that
 * ended the task is over, before it answers or receives (erx_fiasco_object_drain).
 * The task's end still ends memory whose last mapping it drops and its home group,
 * neither of which stops a task. A
 * task can hold the last handle of a budget, its own space's included, and a budget's
 * end stops and deletes the spaces below it: inside the task's end it would reach the
 * task's own space while its row is live, and spaces on a stop walk's path. After it,
 * every space it reaches is either live, with no end under way, or ended with its row
 * reset.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "erx/abi.h"
#include "liberx/backend/fiasco/budget_impl.h"
#include "liberx/backend/fiasco/charge.h"
#include "liberx/backend/fiasco/fault_gate.h"
#include "liberx/backend/fiasco/fault_gate_impl.h"
#include "liberx/backend/fiasco/generated/wire_impl.h"
#include "liberx/backend/fiasco/group.h"
#include "liberx/backend/fiasco/group_impl.h"
#include "liberx/backend/fiasco/object.h"
#include "liberx/backend/fiasco/object_impl.h"
#ifdef ERX_FIASCO_TEST_HOOKS
#include "liberx/backend/fiasco/service.h"
#endif
#include "liberx/backend/fiasco/root_layout.h"
#include "liberx/backend/fiasco/service_task_impl.h"
#include "liberx/backend/fiasco/thread.h"
#include "liberx/backend/fiasco/vm.h"
#include "liberx/backend/fiasco/vm_impl.h"
#include "liberx/backend/fiasco/vm_records_impl.h"

static int	object_admitted_close(uint32_t, const erx_backend_admitted_t *, bool *, uint32_t *);
static int	object_entry_close(uint32_t, uint64_t, bool *, uint32_t *);
static int	object_close(uint32_t, const erx_backend_admitted_t *);
static void	object_entry_unplace(uint32_t, uint32_t, uint32_t);
static int	object_entry_place(uint32_t, uint32_t, uint64_t, uint32_t);
static erx_backend_handles_t *object_handles_of(uint32_t);
static int	object_facts(uint32_t, erx_backend_admit_facts_t *, uint64_t *);
static int	object_make(uint32_t, erx_ktype_t, uint64_t, uint32_t, erx_fiasco_object_fill_t, const void *, uint64_t *,
	    uint32_t *);
static int	object_pass_item(const erx_fiasco_caller_t *, uint32_t, erx_msg_item_t *);
static int	object_pass_type(erx_ktype_t);
static int	object_thread_own(const erx_fiasco_caller_t *, const erx_backend_admitted_t *, uint32_t *);
static bool	object_space_own(const erx_fiasco_arg_space_t *);
static void	object_later(uint32_t);
static void	object_release(uint32_t);
static void	object_unheld(uint32_t);

/* Every object record, by index. */
static erx_backend_grow_table_t object_records;
/* Each task's handle table, by the task's index. */
static erx_backend_grow_table_t object_tables;
/* Whether a record may be marked to end, so the drain has work. */
static bool object_marked;
/* Whether an object with holders went, so the drain has entries to free. */
static bool object_reap;

const char *
erx_fiasco_object_init(void)
{
	erx_backend_objects_init(&object_records, &erx_fiasco_vm_records);
	erx_backend_grow_table_init(&object_tables, sizeof(erx_backend_handles_t), &erx_fiasco_vm_records);
	/* The first page now, so a task's first create takes no table page a page count would miss. */
	if (erx_backend_grow_table_room(&object_records, 1) != ERX_OK)
		return ("objects: the pool cannot hold the object records");
	/*
	 * The root's table is bounded by what its layout leaves of the object space, so its
	 * window of IRQ slots ends before its other slots; its first page now too, for the same
	 * reason as the records'.
	 */
	if (erx_fiasco_object_task_open(ERX_FIASCO_TASK_ROOT, ERX_FIASCO_ROOT_HANDLES) != ERX_OK ||
	    erx_backend_grow_table_room(&object_handles_of(ERX_FIASCO_TASK_ROOT)->entries, 1) != ERX_OK)
		return ("objects: the pool cannot hold the root's handle table");
	return (NULL);
}

int
erx_fiasco_object_task_open(uint32_t task, uint32_t cap_limit)
{
	if (task == UINT32_MAX || erx_backend_grow_table_room(&object_tables, task + 1) != ERX_OK)
		return (ERX_ENOMEM);
	erx_backend_handles_init(object_handles_of(task), cap_limit, &erx_fiasco_vm_records);
	return (ERX_OK);
}

void
erx_fiasco_object_task_close(uint32_t task)
{
	erx_backend_handles_t *const handles = object_handles_of(task);
	uint32_t index;

	erx_backend_handles_close_all(&object_records, handles, object_later);
	erx_backend_handles_clear(handles);
	for (index = 0; index < erx_backend_grow_table_capacity(&object_records); index++) {
		const erx_backend_object_t *const record = erx_backend_object_at(&object_records, index);

		if (erx_backend_object_live(record) && record->creator == task)
			object_later(index);
	}
}

/*
 * Ends every marked record. An end here can stop and delete spaces, whose tasks' ends
 * mark more records, so the drain sweeps again until a sweep starts from no mark; each
 * task ends once, so the sweeps are bounded. A sweep's own end may take a marked record
 * first, and a freed record carries no mark. A group still marked when its home has
 * threads goes with that home, as at a last close (object_unheld). Then every entry
 * naming an object that went is freed, in every table; a freed entry takes no holder off
 * any record, so the reap ends nothing and runs once.
 */
void
erx_fiasco_object_drain(void)
{
	while (object_marked) {
		object_marked = false;
		for (uint32_t index = 0; index < erx_backend_grow_table_capacity(&object_records); index++) {
			erx_backend_object_t *const record = erx_backend_object_at(&object_records, index);

			if (!erx_backend_object_live(record) || record->ending == 0)
				continue;
			record->ending = 0;
			object_unheld(index);
		}
	}
	if (!object_reap)
		return;
	object_reap = false;
	for (uint32_t task = 0; task < erx_backend_grow_table_capacity(&object_tables); task++)
		erx_backend_handles_reap(&object_records, object_handles_of(task));
}

int
erx_fiasco_object_create(const erx_fiasco_caller_t *caller, erx_create_kind_t kind, const erx_fiasco_arg_budget_t *budget,
    erx_fiasco_object_fill_t fill, const void *request, uint64_t *handle)
{
	uint32_t record;

	return (object_make(caller->task, erx_kind_ktype(kind), erx_fiasco_arg_budget_charged(budget),
	    erx_kind_default_mask(kind), fill, request, handle, &record));
}

int
erx_fiasco_object_carve(const erx_fiasco_caller_t *caller, erx_create_kind_t kind, const erx_fiasco_arg_budget_t *budget,
    uint32_t parent_rights, erx_fiasco_object_fill_t fill, const void *request, uint64_t *handle)
{
	uint32_t record;

	return (object_make(caller->task, erx_kind_ktype(kind), erx_fiasco_arg_budget_charged(budget),
	    erx_kind_default_mask(kind) & (parent_rights | ERX_HR_DESTROY), fill, request, handle, &record));
}

int
erx_fiasco_object_root_make(erx_create_kind_t kind, erx_fiasco_object_fill_t fill, const void *request,
    uint64_t *handle, uint32_t *record)
{
	return (object_make(ERX_FIASCO_TASK_ROOT, erx_kind_ktype(kind), ERX_BACKEND_BUDGET_ROOT, erx_kind_default_mask(kind),
	    fill, request, handle, record));
}

uint64_t
erx_fiasco_arg_budget_charged(const erx_fiasco_arg_budget_t *budget)
{
	return (budget->admitted.named == ERX_BACKEND_NAMED_ROOT_BUDGET ? ERX_BACKEND_BUDGET_ROOT : budget->admitted.index);
}

int
erx_fiasco_arg_thread_own(const erx_fiasco_caller_t *caller, const erx_fiasco_arg_thread_t *thread, uint32_t *index)
{
	return (object_thread_own(caller, &thread->admitted, index));
}

int
erx_fiasco_arg_object_thread_own(const erx_fiasco_caller_t *caller, const erx_fiasco_arg_object_t *object,
    uint32_t *index)
{
	return (object_thread_own(caller, &object->admitted, index));
}

static int
object_thread_own(const erx_fiasco_caller_t *caller, const erx_backend_admitted_t *admitted, uint32_t *index)
{
	switch (admitted->named) {
	case ERX_BACKEND_NAMED_CALLING_THREAD:
		/* The decoder bounds the caller's thread word, but only the task's row says a thread is there. */
		*index = caller->thread;
		return (erx_fiasco_task(caller->task)->threads[*index] != ERX_FIASCO_TASK_THREAD_ABSENT ? ERX_OK : ERX_EINVAL);
	case ERX_BACKEND_NAMED_OWN_THREAD:
		/* Admission found the index's thread live. */
		*index = admitted->index;
		return (ERX_OK);
	case ERX_BACKEND_NAMED_RECORD:
		/* A thread's entry names the first thread of a space its holder created, never the holder's own. */
		return (ERX_ENOTSUP);
	default:
		return (ERX_EINVAL);
	}
}

const erx_backend_object_t *
erx_fiasco_object_at(uint32_t index)
{
	return (erx_backend_object_at(&object_records, index));
}

uint32_t
erx_fiasco_object_capacity(void)
{
	return (erx_backend_grow_table_capacity(&object_records));
}

uint32_t
erx_fiasco_object_handles_used_root(void)
{
	return (erx_backend_handles_used(object_handles_of(ERX_FIASCO_TASK_ROOT)));
}

uint32_t
erx_fiasco_object_handles_used_all(void)
{
	uint32_t used = 0;

	for (uint32_t task = 0; task < erx_backend_grow_table_capacity(&object_tables); task++)
		used += erx_backend_handles_used(object_handles_of(task));
	return (used);
}

int
erx_fiasco_object_admit(const erx_fiasco_caller_t *caller, const erx_backend_admit_plan_t *plan, const uint64_t *words,
    erx_backend_admitted_t *admitted)
{
	uint64_t live[ERX_FIASCO_TASK_THREAD_MAP_WORDS];
	erx_backend_admit_facts_t facts;
	const int status = object_facts(caller->task, &facts, live);

	if (status != ERX_OK)
		return (status);
	return (erx_backend_handles_admit(&object_records, object_handles_of(caller->task), &facts, plan, words, admitted));
}

uint32_t
erx_fiasco_admitted_rights(const erx_backend_admitted_t *argument)
{
	return (argument->rights);
}

bool
erx_fiasco_admitted_absent(const erx_backend_admitted_t *argument)
{
	return (argument->named == ERX_BACKEND_NAMED_NOTHING);
}

erx_ktype_t
erx_fiasco_admitted_type(const erx_backend_admitted_t *argument)
{
	return (argument->type);
}

int
erx_fiasco_object_root_close(uint64_t handle)
{
	uint32_t index;
	bool freed;
	const int status = object_entry_close(ERX_FIASCO_TASK_ROOT, handle, &freed, &index);

	if (status == ERX_OK && freed)
		object_unheld(index);
	return (status);
}

bool
erx_fiasco_caller_root(const erx_fiasco_caller_t *caller)
{
	return (caller->task == ERX_FIASCO_TASK_ROOT);
}

void
erx_fiasco_object_mapped(uint32_t index)
{
	erx_backend_object_t *const record = erx_backend_object_at(&object_records, index);

	record->mappings++;
}

void
erx_fiasco_object_keep(uint32_t index)
{
	erx_backend_object_at(&object_records, index)->kept = 1;
}

void
erx_fiasco_object_unmapped(uint32_t index)
{
	erx_backend_object_t *const record = erx_backend_object_at(&object_records, index);

	record->mappings--;
	if (erx_backend_object_unreferenced(record))
		erx_fiasco_object_end(index);
}

/* A copy, in the caller's own table, of the entry cap was admitted from, holding its rights that mask keeps. */
int
erx_fiasco_cap_dup_body(const erx_fiasco_caller_t *caller, const erx_fiasco_arg_object_t *cap, uint32_t mask,
    uint64_t *copy)
{
	uint32_t rights;
	const int status = erx_backend_handle_copy(&object_records, &cap->admitted, object_handles_of(caller->task), mask,
	    copy, &rights);

	return (status == ERX_OK ? object_entry_place(caller->task, cap->admitted.index, *copy, rights) : status);
}

int
erx_fiasco_cap_close_body(const erx_fiasco_caller_t *caller, const erx_fiasco_arg_object_t *cap)
{
	return (object_close(caller->task, &cap->admitted));
}

int
erx_fiasco_object_space_close(const erx_fiasco_caller_t *caller, const erx_fiasco_arg_space_t *space)
{
	return (object_close(caller->task, &space->admitted));
}

/*
 * The admitted object's end, from its creator's task alone: no pass conveys DESTROY, and
 * a duplicate is the holder's own, so the check stands for a right this backend does not
 * pass. A record the root keeps never ends by a destroy.
 */
int
erx_fiasco_object_destroy_body(const erx_fiasco_caller_t *caller, const erx_fiasco_arg_object_t *object)
{
	const uint32_t index = object->admitted.index;
	const erx_backend_object_t *record;

	if (object->admitted.named != ERX_BACKEND_NAMED_RECORD || object->admitted.entry == 0)
		return (ERX_ESTALE);
	record = erx_backend_object_at(&object_records, index);
	if (record->creator != caller->task || record->kept != 0)
		return (ERX_ERIGHTS);
	/* A group never goes before its threads, which end only by their own exit or with their task. */
	if (record->type == ERX_K_GROUP && erx_fiasco_group_home_has_threads(index))
		return (ERX_ENOTSUP);
	/* A started thread ends only by its own exit or with its task. */
	if (record->type == ERX_K_THREAD && erx_fiasco_task_first_started(index))
		return (ERX_ENOTSUP);
	erx_fiasco_object_end(index);
	return (ERX_OK);
}

static void
object_later(uint32_t index)
{
	erx_backend_object_at(&object_records, index)->ending = 1;
	object_marked = true;
}

/*
 * A record whose last handle went, that has no mapping and is not kept ends, but for a
 * group whose home has threads: its home holds it, and it goes with that home
 * (service_task.c), so a group never goes before its threads.
 */
static void
object_unheld(uint32_t index)
{
	if (erx_backend_object_at(&object_records, index)->type == ERX_K_GROUP &&
	    erx_fiasco_group_home_has_threads(index))
		return;
	erx_fiasco_object_end(index);
}

/*
 * The creator's case, from any task: from is the caller's own space, and to a space the
 * caller created, since no space handle passes. The items are copied out of the caller's
 * public UTCB once, since its task can write them while the service reads, and each is
 * checked and passed from that copy before its result is written back.
 */
int
erx_fiasco_cap_pass_body(const erx_fiasco_caller_t *caller, const erx_fiasco_cap_pass_view_t *request,
    const erx_fiasco_arg_space_t *from, const erx_fiasco_arg_space_t *to)
{
	erx_fiasco_thread_record_t *const thread = erx_fiasco_task_record(caller->task, caller->thread);
	erx_msg_item_t items[ERX_MSG_CAPS];
	uint32_t target;
	int status;

	if (!object_space_own(from) || object_space_own(to))
		return (ERX_ENOTSUP);
	if (thread == NULL || request->count > ERX_MSG_CAPS)
		return (ERX_EINVAL);
	status = erx_fiasco_task_space_live(caller, to, &target);
	if (status != ERX_OK)
		return (status);
	for (size_t at = 0; at < request->count; at++) {
		(void)erx_utcb_mr_load(&thread->utcb, 2 * at, &items[at].desc);
		(void)erx_utcb_mr_load(&thread->utcb, 2 * at + 1, &items[at].cap.raw);
	}
	for (size_t at = 0; at < request->count; at++) {
		status = object_pass_item(caller, target, &items[at]);
		if (status != ERX_OK)
			return (status);
		(void)erx_utcb_mr_store(&thread->utcb, 2 * at, items[at].desc);
		(void)erx_utcb_mr_store(&thread->utcb, 2 * at + 1, items[at].cap.raw);
	}
	return (ERX_OK);
}

/*
 * What admission knows of task beside its handle table, from its row: its space's
 * record, the budget that space is charged to, its home group, and its live threads
 * in live. The root alone has no space record, so it alone is charged to the root's
 * own budget; a live task always has one, and ERX_EINVAL stands for none, so no task
 * is ever taken for the root.
 */
static int
object_facts(uint32_t task, erx_backend_admit_facts_t *facts, uint64_t *live)
{
	const erx_fiasco_task_t *const row = erx_fiasco_task(task);
	const uint32_t space = row->tree.space;
	uint64_t budget = ERX_BACKEND_BUDGET_ROOT;

	if ((task == ERX_FIASCO_TASK_ROOT) != (space == 0))
		return (ERX_EINVAL);
	if (space != 0)
		budget = erx_backend_object_at(&object_records, space - 1)->budget;
	erx_fiasco_task_thread_map(task, live);
	*facts = (erx_backend_admit_facts_t){
		.space = space,
		.budget = budget == ERX_BACKEND_BUDGET_ROOT ? 0 : (uint32_t)budget + 1,
		.group = row->group,
		.threads = ERX_FIASCO_TASK_THREADS,
		.thread_base = ERX_FIASCO_THREAD_HANDLE_BASE,
		.threads_live = live,
	};
	return (ERX_OK);
}

/*
 * One item, one of the caller's handles with its descriptor, passed into to's table and
 * rewritten as its result: a copy adds an entry naming the same record, and a move
 * then closes the caller's entry. The handle is admitted as an argument of any type with
 * no right, so a reserved value is no object here, and its type must pass. The new entry
 * records the rights the item reports: those of the caller's entry that the mask keeps,
 * less DESTROY, since only an object's creator destroys it. A sent item that names the
 * type its handle must have is a checked pass, which nothing here offers.
 */
static int
object_pass_item(const erx_fiasco_caller_t *caller, uint32_t to, erx_msg_item_t *item)
{
	static const erx_backend_admit_alternative_t any = { .type = ERX_BACKEND_TYPE_ANY, .rights = 0 };
	static const erx_backend_admit_field_t handle = { .word = 0, .null = false, .count = 1, .alternatives = &any };
	static const erx_backend_admit_plan_t plan = { .caller = ERX_BACKEND_CALLER_ANY, .count = 1, .fields = &handle };
	const uint32_t from = caller->task;
	erx_backend_admitted_t admitted;
	const uint32_t mask = (uint32_t)erx_msg_item_desc_rights_get(item->desc);
	const uint64_t move = erx_msg_item_desc_move_get(item->desc);
	uint64_t sent = 0, value = ERX_CAP_NULL;
	uint32_t closed, rights;
	erx_ktype_t type = 0;
	bool freed;
	int status;

	(void)erx_msg_item_desc_rights_set(&sent, mask);
	(void)erx_msg_item_desc_move_set(&sent, move);
	(void)erx_msg_item_desc_type_set(&sent, erx_msg_item_desc_type_get(item->desc));
	if (sent != item->desc)
		return (ERX_EINVAL);
	if (erx_msg_item_desc_type_get(item->desc) != 0)
		return (ERX_ENOTSUP);
	status = erx_fiasco_object_admit(caller, &plan, &item->cap.raw, &admitted);
	if (status == ERX_OK) {
		type = admitted.type;
		status = object_pass_type(type);
	}
	if (status == ERX_OK && type == ERX_K_GATE)
		status = erx_fiasco_gate_passes(from, admitted.index);
	/* The type is checked before anything is added, and the copy is of the entry admitted. */
	if (status == ERX_OK)
		status = erx_backend_handle_copy(&object_records, &admitted, object_handles_of(to),
		    type == ERX_K_GATE ? mask & ERX_HR_CALL : mask & ~ERX_HR_DESTROY,
		    &value, &rights);
	if (status == ERX_OK)
		status = object_entry_place(to, admitted.index, value, rights);
	if (status != ERX_OK)
		return (status);
	/*
	 * A move's close cannot fail and never frees the record: the admission above took this
	 * entry, one service thread runs every request, and to's new entry names the record.
	 */
	if (move != 0)
		(void)object_admitted_close(from, &admitted, &freed, &closed);
	item->desc = 0;
	(void)erx_msg_item_desc_type_set(&item->desc, type);
	(void)erx_msg_item_desc_rights_set(&item->desc, rights);
	item->cap.raw = value;
	return (ERX_OK);
}

/*
 * Whether a handle of this type passes: a memory object, an IRQ object, which its
 * holder triggers and acks, a budget and a group, for the domain library's install, and a
 * gate, at CALL alone, which is a message gate from then on (docs/design-fiasco.md,
 * "Message gates").
 * A task that holds a budget's last handle ends it after its own end, by the drain. A
 * space's or a thread's handle never passes, so that handles flow down from an
 * object's creator, and a thread entry names a thread only for the creator of its space.
 * The types that pass are an allow-list, so a new one is refused until it is placed here.
 */
static int
object_pass_type(erx_ktype_t type)
{
	switch (type) {
	case ERX_K_MEMORY:
	case ERX_K_BUDGET:
	case ERX_K_GROUP:
	case ERX_K_IRQ:
	case ERX_K_GATE:
		return (ERX_OK);
	default:
		return (ERX_ENOTSUP);
	}
}

/*
 * Whether an admitted space is the caller's own, which only ERX_CAP_SELF names, so the
 * argument names no entry's record: no task holds an entry naming its own space, since
 * only a space's creator holds one and no space handle passes, and the root's own space
 * has no record (service_task.c reads a space argument the same way).
 */
static bool
object_space_own(const erx_fiasco_arg_space_t *space)
{
	return (erx_fiasco_arg_space_record(space) == NULL);
}

/*
 * Every create's one path: takes a record charged to charged (a budget record's index or
 * ERX_BACKEND_BUDGET_ROOT), fills it, and gives task an entry of rights to it.
 */
static int
object_make(uint32_t task, erx_ktype_t type, uint64_t charged, uint32_t rights, erx_fiasco_object_fill_t fill,
    const void *request, uint64_t *handle, uint32_t *record)
{
	uint32_t index;
	int status = erx_backend_object_take(&object_records, type, task, charged, &index);

	if (status != ERX_OK)
		return (status);
	status = fill(index, request);
	if (status == ERX_OK) {
		status = erx_backend_handle_add(&object_records, object_handles_of(task), index, rights, handle);
		if (status == ERX_OK)
			status = object_entry_place(task, index, *handle, rights);
		if (status != ERX_OK)
			object_release(index);
	}
	/* No entry the caller saw ever named the record, so it goes back at the generation it had. */
	if (status != ERX_OK)
		erx_backend_object_unmake(&object_records, index);
	else
		*record = index;
	return (status);
}


/*
 * Every entry a call adds ends here: an IRQ entry in irq.c's one placement, a gate's in
 * fault_gate.c's, and no other type has a capability in its holder. A placement that fails takes the new entry back,
 * which leaves its record's holders as they were.
 */
static int
object_entry_place(uint32_t task, uint32_t index, uint64_t handle, uint32_t rights)
{
	uint32_t closed;
	bool freed;
	int status;

	switch (erx_backend_object_at(&object_records, index)->type) {
	case ERX_K_IRQ:
		status = erx_fiasco_irq_place(task, index, handle, rights);
		break;
	case ERX_K_GATE:
		status = erx_fiasco_gate_place(task, index, handle, rights);
		break;
	default:
		return (ERX_OK);
	}
	if (status != ERX_OK)
		(void)object_entry_close(task, handle, &freed, &closed);
	return (status);
}

/*
 * Every entry a call frees goes through one of these two, which differ only in how they
 * reach it: a request's close and a move's close free the entry admission took, and the
 * root's own close of a value and a failed placement's undo the entry a value names, by
 * the entry step alone. Each is the core's close, then, for an entry of a live IRQ
 * record, the empty of its IRQ slot. The slot of an entry whose IRQ object went is empty
 * already, since the destroy deleted the object. *freed and *index are the core's.
 */
static int
object_admitted_close(uint32_t task, const erx_backend_admitted_t *argument, bool *freed, uint32_t *index)
{
	uint32_t record = UINT32_MAX;
	const int status = erx_backend_handle_close_admitted(&object_records, object_handles_of(task), argument, freed,
	    &record);

	if (status == ERX_OK)
		object_entry_unplace(task, argument->entry, record);
	*index = record;
	return (status);
}

static int
object_entry_close(uint32_t task, uint64_t handle, bool *freed, uint32_t *index)
{
	uint32_t record = UINT32_MAX;
	const int status = erx_backend_handle_close(&object_records, object_handles_of(task), handle, freed, &record);

	if (status == ERX_OK)
		object_entry_unplace(task, ERX_BACKEND_HANDLE_NUMBER(handle), record);
	*index = record;
	return (status);
}

/* A request's close of the entry admission took, and the end of what it was the last holder of. */
static int
object_close(uint32_t task, const erx_backend_admitted_t *argument)
{
	uint32_t index;
	bool freed;
	const int status = object_admitted_close(task, argument, &freed, &index);

	if (status == ERX_OK && freed)
		object_unheld(index);
	return (status);
}

/*
 * The slot of task's entry numbered entry emptied, when record, the live one it named or
 * UINT32_MAX, is an IRQ object or a gate, the two types a holder's slot holds, each in
 * its own window.
 */
static void
object_entry_unplace(uint32_t task, uint32_t entry, uint32_t record)
{
	const erx_ktype_t type = record != UINT32_MAX ? erx_backend_object_at(&object_records, record)->type : 0;

	if (type == ERX_K_IRQ)
		erx_fiasco_charge_unplace_irq(task, entry);
	if (type == ERX_K_GATE)
		erx_fiasco_charge_unplace_gate(task, entry);
}

static erx_backend_handles_t *
object_handles_of(uint32_t task)
{
	return (erx_backend_grow_table_at(&object_tables, task));
}

/* Gives back what a live record's object holds: the types this backend makes; no other holds anything here. */
static void
object_release(uint32_t index)
{
	switch (erx_backend_object_at(&object_records, index)->type) {
	case ERX_K_MEMORY:
		erx_fiasco_vm_object_free(index);
		break;
	case ERX_K_GATE:
		erx_fiasco_gate_free(index);
		break;
	case ERX_K_GROUP:
		erx_fiasco_group_free(index);
		break;
	case ERX_K_SPACE:
		erx_fiasco_task_space_release(index);
		break;
	case ERX_K_BUDGET:
		erx_fiasco_budget_end(index);
		break;
	case ERX_K_IRQ:
		erx_fiasco_irq_free(index);
		break;
	case ERX_K_THREAD:
		erx_fiasco_task_first_release(index);
		break;
	default:
		break;
	}
}

void
erx_fiasco_object_end(uint32_t index)
{
	erx_backend_object_t *const record = erx_backend_object_at(&object_records, index);

	if (record->mappings != 0) {
		erx_fiasco_vm_object_revoke(index);
		record->mappings = 0;
	}
	object_release(index);
	if (erx_backend_object_free(&object_records, index))
		object_reap = true;
}

#ifdef ERX_FIASCO_TEST_HOOKS
/*
 * Admits space from the root as a space argument that needs no right, then reads the
 * refused count of the task it names: the root's for ERX_CAP_SELF.
 */
uint64_t
erx_fiasco_test_refused(uint64_t space)
{
	static const erx_backend_admit_alternative_t spaces[] = { { .type = ERX_K_SPACE } };
	static const erx_backend_admit_field_t field = { .word = 0, .count = 1, .alternatives = spaces };
	static const erx_backend_admit_plan_t plan = { .caller = ERX_BACKEND_CALLER_ROOT, .count = 1, .fields = &field };
	const erx_fiasco_caller_t root = { .task = ERX_FIASCO_TASK_ROOT };
	erx_fiasco_arg_space_t argument;
	uint32_t task;

	if (erx_fiasco_object_admit(&root, &plan, &space, &argument.admitted) != ERX_OK)
		return (UINT64_MAX);
	/* Only the task it names: the count is read whether or not the task still runs. */
	(void)erx_fiasco_task_space_live(&root, &argument, &task);
	return (atomic_load_explicit(&erx_fiasco_task(task)->refused, memory_order_relaxed));
}

void
erx_fiasco_test_object_age(void)
{
	for (uint32_t index = 0; index < erx_backend_grow_table_capacity(&object_records); index++) {
		erx_backend_object_t *const record = erx_backend_object_at(&object_records, index);

		if (record->type == ERX_BACKEND_OBJECT_FREE) {
			record->generation = UINT32_MAX;
			return;
		}
	}
}
#endif

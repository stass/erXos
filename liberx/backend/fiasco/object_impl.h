/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

#ifndef ERX_FIASCO_OBJECT_IMPL_H
#define ERX_FIASCO_OBJECT_IMPL_H

#include <stdint.h>

#include "erx/cdefs.h"
#include "liberx/backend/core/handles.h"
#include "liberx/backend/fiasco/generated/wire.h"
#include "liberx/backend/fiasco/generated/wire_admitted.h"
#include "liberx/backend/fiasco/object.h"

/*
 * What object.c gives only the modules that own records (docs/design-fiasco.md, "What a
 * body can reach"): the operations that take a record's index, for records no request
 * names (the fill a create's one path calls, the drain's ends, a budget's sweeps, a
 * task's teardown, the counts of a mapping and the keep of a record the root made), and
 * the caller's task and thread; and, through wire_admitted.h's
 * erx_fiasco_arg_*_record, the record an admitted argument names, for the effects a
 * body calls with it. Only the owners may include it: object.c, budget.c, fault_gate.c,
 * group.c, irq.c, service.c, service_task.c, slice.c, time_page.c and vm.c; a body reaches a record only through an admitted argument.
 */

/*
 * The task that made a request, which the decoder took from the gate's label, and the
 * thread of it that called. Only the dispatch makes one.
 */
struct erx_fiasco_caller {
	uint32_t	task;
	uint32_t	thread;
};

/* An empty handle table of cap_limit entries for a task about to be made. ERX_ENOMEM when the pool cannot hold it. */
int	erx_fiasco_object_task_open(uint32_t task, uint32_t cap_limit) ERX_WARN_UNUSED_RESULT;

/*
 * A task's end, once its space is gone: closes every handle it held, and marks the
 * objects whose last handle that was and every object it created, wherever handles to
 * them remain, for erx_fiasco_object_drain to end, which frees every entry naming them.
 */
void	erx_fiasco_object_task_close(uint32_t task);

/*
 * Makes what an object of a type holds, for the record at index, from a create's
 * request; on failure it holds nothing.
 */
typedef int	(*erx_fiasco_object_fill_t)(uint32_t index, const void *request);

/*
 * The root's close of the entry admission took for a space argument whose space an effect
 * has deleted, as task_join's of the space it joined: that deletion ended the space's
 * record, and the entry step alone frees the entry the argument names.
 */
int	erx_fiasco_object_space_close(const erx_fiasco_caller_t *caller, const erx_fiasco_arg_space_t *space)
	    ERX_WARN_UNUSED_RESULT;

/*
 * The root's own close of a value in its own table, of a handle its own effect was just
 * given, as an image entry's slice's once the record is kept: the entry step alone
 * (docs/design-fiasco.md, "What a body can reach").
 */
int	erx_fiasco_object_root_close(uint64_t handle) ERX_WARN_UNUSED_RESULT;

/*
 * Every create's one path for an owner's effect (docs/design-fiasco.md, "Rights"): charges
 * a record to the budget the caller's admitted budget argument names, takes it, fills it,
 * and gives the caller's task an entry of the creation kind's default rights, its handle
 * in *handle. erx_fiasco_object_carve is a carve's form: the entry holds the kind's default set
 * intersected with parent_rights, the rights of the admitted parent argument and never
 * another value, and DESTROY, so no right is regained by carving. A full record table,
 * or a full handle table (ERX_ELIMIT) or one that cannot grow (ERX_ENOMEM), or the
 * fill's own refusal leaves nothing of the object and the record at the generation it
 * had.
 */
int	erx_fiasco_object_create(const erx_fiasco_caller_t *caller, erx_create_kind_t kind,
	    const erx_fiasco_arg_budget_t *budget, erx_fiasco_object_fill_t fill, const void *request, uint64_t *handle)
	    ERX_WARN_UNUSED_RESULT;
int	erx_fiasco_object_carve(const erx_fiasco_caller_t *caller, erx_create_kind_t kind,
	    const erx_fiasco_arg_budget_t *budget, uint32_t parent_rights, erx_fiasco_object_fill_t fill, const void *request,
	    uint64_t *handle) ERX_WARN_UNUSED_RESULT;
/*
 * The root's own create, charged to the root's budget, of an object no request names a
 * budget for: the time page, and an image or program entry's slice (erx_fiasco_slice_image), with the
 * record's index in *record for the root's own use of what it made.
 */
int	erx_fiasco_object_root_make(erx_create_kind_t kind, erx_fiasco_object_fill_t fill, const void *request,
	    uint64_t *handle, uint32_t *record) ERX_WARN_UNUSED_RESULT;

/*
 * What an owner's effect reads of an admitted argument: the budget a budget argument
 * names, a record's index or ERX_BACKEND_BUDGET_ROOT; and the index of the caller's own thread a thread argument names, which is the calling
 * thread or an own-thread value's, ERX_EINVAL when no thread is there or for a thread
 * argument that is no object; a thread's entry, which names the first thread of a space
 * the caller created, is ERX_ENOTSUP. The record any other argument names is
 * wire_admitted.h's erx_fiasco_arg_<type>_record, NULL where it names none.
 */
uint64_t	erx_fiasco_arg_budget_charged(const erx_fiasco_arg_budget_t *budget);
int	erx_fiasco_arg_thread_own(const erx_fiasco_caller_t *caller, const erx_fiasco_arg_thread_t *thread,
	    uint32_t *index) ERX_WARN_UNUSED_RESULT;
/* The same for an argument of several types that admission found to be a thread. */
int	erx_fiasco_arg_object_thread_own(const erx_fiasco_caller_t *caller, const erx_fiasco_arg_object_t *object,
	    uint32_t *index) ERX_WARN_UNUSED_RESULT;

/* The record at index, or NULL past the table; and one past the last index, for budget.c's sweeps. */
const erx_backend_object_t	*erx_fiasco_object_at(uint32_t index);
uint32_t	erx_fiasco_object_capacity(void);

/*
 * An object's end: its mappings go from every space, what it holds goes, then its
 * record, leaving every entry naming it stale for erx_fiasco_object_drain to free.
 */
void	erx_fiasco_object_end(uint32_t index);

/* Counts a map of the object at index, which keeps it while it has no handle. */
void	erx_fiasco_object_mapped(uint32_t index);
/*
 * Keeps the record at index until the machine ends: its mark stands for a reference
 * that nothing removes, so no close or unmap ends it, and every destroy of it is
 * ERX_ERIGHTS.
 */
void	erx_fiasco_object_keep(uint32_t index);
/*
 * Counts a mapping of it gone; the object goes once it has neither a handle nor a
 * mapping and is not kept.
 */
void	erx_fiasco_object_unmapped(uint32_t index);

#endif /* ERX_FIASCO_OBJECT_IMPL_H */

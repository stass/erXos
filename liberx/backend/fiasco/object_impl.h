/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

#ifndef ERX_FIASCO_OBJECT_IMPL_H
#define ERX_FIASCO_OBJECT_IMPL_H

#include <stdint.h>

#include "liberx/backend/core/handles.h"
#include "liberx/backend/fiasco/generated/wire.h"
#include "liberx/backend/fiasco/object.h"

/*
 * What object.c gives only the modules that own records (docs/design-fiasco.md, "What a
 * body can reach"): the operations that take a record's index, for records no request
 * names (the fill a create's one path calls, the drain's ends, a budget's sweeps, a
 * task's teardown, the counts of a mapping and the keep of a record the root made), and
 * the caller's task and thread. Only the owners may include it: object.c, budget.c,
 * fault_gate.c, irq.c, service.c, service_task.c, slice.c, time_page.c and vm.c; a body
 * reaches a record only through an admitted argument.
 */

/*
 * The task that made a request, which the decoder took from the gate's label, and the
 * thread of it that called. Only the dispatch makes one.
 */
struct erx_fiasco_caller {
	uint32_t	task;
	uint32_t	thread;
};

/*
 * The record an admitted memory argument names, which the owner's effect acts on. Only a
 * present argument names one: a body whose row admits ERX_CAP_NULL tells absence first
 * (erx_fiasco_arg_absent), and an absent argument's record is no object of the request.
 */
uint32_t	erx_fiasco_arg_memory_record(const erx_fiasco_arg_memory_t *memory);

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

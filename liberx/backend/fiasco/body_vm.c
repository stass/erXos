/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The range calls on a space, and the map of a memory object into one.
 * Each body runs once the dispatch has checked its caller and admitted its arguments
 * (docs/design-fiasco.md, "Admission").
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "erx/abi.h"
#include "liberx/backend/fiasco/generated/wire.h"
#include "liberx/backend/fiasco/object.h"
#include "liberx/backend/fiasco/service_task.h"
#include "liberx/backend/fiasco/vm.h"

int
erx_fiasco_body_vm_reserve(const erx_fiasco_caller_t *caller,
    const erx_fiasco_vm_flagged_request_t *request, const erx_fiasco_arg_space_t *space,
    erx_fiasco_reply_t *reply)
{
	const uint32_t task = erx_fiasco_caller_task(caller);

	(void)space;
	if (request->flags > UINT32_MAX)
		return (ERX_EINVAL);
	return (erx_fiasco_vm_range_body(task, erx_fiasco_arg_raw(request->space),
	    ERX_BACKEND_VM_RESERVE, request->addr, request->size, (uint32_t)request->flags,
	    &reply->first));
}

int
erx_fiasco_body_vm_commit(const erx_fiasco_caller_t *caller,
    const erx_fiasco_vm_range_request_t *request, const erx_fiasco_arg_space_t *space,
    erx_fiasco_reply_t *reply)
{
	const uint32_t task = erx_fiasco_caller_task(caller);

	(void)space;
	(void)reply;
	return (erx_fiasco_vm_range_body(task, erx_fiasco_arg_raw(request->space),
	    ERX_BACKEND_VM_COMMIT, request->addr, request->size, 0, NULL));
}

int
erx_fiasco_body_vm_decommit(const erx_fiasco_caller_t *caller,
    const erx_fiasco_vm_range_request_t *request, const erx_fiasco_arg_space_t *space,
    erx_fiasco_reply_t *reply)
{
	const uint32_t task = erx_fiasco_caller_task(caller);

	(void)space;
	(void)reply;
	return (erx_fiasco_vm_range_body(task, erx_fiasco_arg_raw(request->space),
	    ERX_BACKEND_VM_DECOMMIT, request->addr, request->size, 0, NULL));
}

int
erx_fiasco_body_vm_release(const erx_fiasco_caller_t *caller,
    const erx_fiasco_vm_range_request_t *request, const erx_fiasco_arg_space_t *space,
    erx_fiasco_reply_t *reply)
{
	const uint32_t task = erx_fiasco_caller_task(caller);

	(void)space;
	(void)reply;
	return (erx_fiasco_vm_range_body(task, erx_fiasco_arg_raw(request->space),
	    ERX_BACKEND_VM_RELEASE, request->addr, request->size, 0, NULL));
}

int
erx_fiasco_body_space_protect(const erx_fiasco_caller_t *caller,
    const erx_fiasco_vm_flagged_request_t *request, const erx_fiasco_arg_space_t *space,
    erx_fiasco_reply_t *reply)
{
	const uint32_t task = erx_fiasco_caller_task(caller);

	(void)space;
	(void)reply;
	if (request->flags > UINT32_MAX)
		return (ERX_EINVAL);
	return (erx_fiasco_vm_range_body(task, erx_fiasco_arg_raw(request->space),
	    ERX_BACKEND_VM_PROTECT, request->addr, request->size, (uint32_t)request->flags, NULL));
}

int
erx_fiasco_body_vm_map(const erx_fiasco_caller_t *caller,
    const erx_fiasco_vm_map_request_t *request, const erx_fiasco_arg_space_t *space,
    const erx_fiasco_arg_memory_t *mem, erx_fiasco_reply_t *reply)
{
	const uint32_t task = erx_fiasco_caller_task(caller);

	(void)space;
	(void)mem;
	(void)reply;
	return (erx_fiasco_task_vm_map_body(task, request));
}

/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The memory object calls.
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
#include "liberx/backend/fiasco/slice.h"

int
erx_fiasco_body_mem_create(const erx_fiasco_caller_t *caller,
    const erx_fiasco_mem_create_request_t *request, const erx_fiasco_arg_budget_t *budget,
    erx_fiasco_reply_t *reply)
{
	const uint32_t task = erx_fiasco_caller_task(caller);

	(void)budget;
	return (erx_fiasco_task_mem_create_body(task, request, &reply->first));
}

int
erx_fiasco_body_mem_create_paged(const erx_fiasco_caller_t *caller,
    const erx_fiasco_mem_create_request_t *request, const erx_fiasco_arg_budget_t *budget,
    erx_fiasco_reply_t *reply)
{
	const uint32_t task = erx_fiasco_caller_task(caller);

	(void)budget;
	return (erx_fiasco_task_mem_paged_body(task, request, &reply->first));
}

int
erx_fiasco_body_mem_create_physical(const erx_fiasco_caller_t *caller,
    const erx_fiasco_mem_physical_request_t *request, const erx_fiasco_arg_budget_t *budget,
    erx_fiasco_reply_t *reply)
{
	const uint32_t task = erx_fiasco_caller_task(caller);

	(void)budget;
	return (erx_fiasco_task_mem_physical_body(task, request, &reply->first));
}

int
erx_fiasco_body_mem_create_contiguous(const erx_fiasco_caller_t *caller,
    const erx_fiasco_mem_contiguous_request_t *request, const erx_fiasco_arg_budget_t *budget,
    erx_fiasco_reply_t *reply)
{
	const uint32_t task = erx_fiasco_caller_task(caller);

	(void)budget;
	return (erx_fiasco_task_mem_contiguous_body(task, request, &reply->first));
}

int
erx_fiasco_body_mem_dma_addr(const erx_fiasco_caller_t *caller,
    const erx_fiasco_mem_dma_request_t *request, const erx_fiasco_arg_memory_t *mem,
    erx_fiasco_reply_t *reply)
{
	const uint32_t task = erx_fiasco_caller_task(caller);

	(void)mem;
	return (erx_fiasco_task_mem_dma_body(task, erx_fiasco_arg_raw(request->mem),
	    request->offset, &reply->first));
}

int
erx_fiasco_body_mem_child(const erx_fiasco_caller_t *caller,
    const erx_fiasco_mem_child_request_t *request, const erx_fiasco_arg_memory_t *parent,
    const erx_fiasco_arg_budget_t *budget, erx_fiasco_reply_t *reply)
{
	const uint32_t task = erx_fiasco_caller_task(caller);

	(void)parent;
	(void)budget;
	return (erx_fiasco_task_mem_child_body(task, request, &reply->first));
}

int
erx_fiasco_body_mem_seal(const erx_fiasco_caller_t *caller, const erx_fiasco_cap_request_t *request,
    const erx_fiasco_arg_memory_t *cap, erx_fiasco_reply_t *reply)
{
	const uint32_t task = erx_fiasco_caller_task(caller);

	(void)cap;
	(void)reply;
	return (erx_fiasco_task_mem_seal_body(task, erx_fiasco_arg_raw(request->cap)));
}

int
erx_fiasco_body_mem_copy(const erx_fiasco_caller_t *caller,
    const erx_fiasco_mem_copy_request_t *request, const erx_fiasco_arg_memory_t *dst,
    const erx_fiasco_arg_memory_t *src, erx_fiasco_reply_t *reply)
{
	const uint32_t task = erx_fiasco_caller_task(caller);

	(void)dst;
	(void)src;
	return (erx_fiasco_mem_copy_body(task, request, &reply->first));
}

int
erx_fiasco_body_mem_supply(const erx_fiasco_caller_t *caller,
    const erx_fiasco_mem_copy_request_t *request, const erx_fiasco_arg_memory_t *dst,
    const erx_fiasco_arg_memory_t *src, erx_fiasco_reply_t *reply)
{
	const uint32_t task = erx_fiasco_caller_task(caller);

	(void)dst;
	(void)src;
	return (erx_fiasco_mem_supply_body(task, request, &reply->first));
}

/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The space calls: the three creates, a stop and the root's join.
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

int
erx_fiasco_body_space_create(const erx_fiasco_caller_t *caller,
    const erx_fiasco_space_create_request_t *request, const erx_fiasco_arg_budget_t *budget,
    const erx_fiasco_arg_space_t *parent, const erx_fiasco_arg_gate_t *fault,
    erx_fiasco_reply_t *reply)
{
	const uint32_t task = erx_fiasco_caller_task(caller);

	(void)budget;
	(void)parent;
	(void)fault;
	return (erx_fiasco_task_create_body(task, request, false, &reply->first));
}

int
erx_fiasco_body_test_space_create(const erx_fiasco_caller_t *caller,
    const erx_fiasco_space_create_request_t *request, const erx_fiasco_arg_budget_t *budget,
    const erx_fiasco_arg_space_t *parent, const erx_fiasco_arg_gate_t *fault,
    erx_fiasco_reply_t *reply)
{
	const uint32_t task = erx_fiasco_caller_task(caller);

	(void)budget;
	(void)parent;
	(void)fault;
	return (erx_fiasco_task_create_body(task, request, true, &reply->first));
}

int
erx_fiasco_body_domain_space_create(const erx_fiasco_caller_t *caller,
    const erx_fiasco_domain_space_create_request_t *request,
    const erx_fiasco_arg_budget_t *space_budget, const erx_fiasco_arg_space_t *space_parent,
    const erx_fiasco_arg_gate_t *space_fault, erx_fiasco_reply_t *reply)
{
	const uint32_t task = erx_fiasco_caller_task(caller);

	(void)space_budget;
	(void)space_parent;
	(void)space_fault;
	return (erx_fiasco_task_create_domain_body(task, request, &reply->first));
}

int
erx_fiasco_body_space_stop(const erx_fiasco_caller_t *caller,
    const erx_fiasco_space_stop_request_t *request, const erx_fiasco_arg_space_t *space,
    erx_fiasco_reply_t *reply)
{
	const uint32_t task = erx_fiasco_caller_task(caller);

	(void)space;
	(void)reply;
	return (erx_fiasco_task_stop_body(task, erx_fiasco_arg_raw(request->space),
	    request->status));
}

int
erx_fiasco_body_task_join(const erx_fiasco_caller_t *caller,
    const erx_fiasco_task_join_request_t *request, const erx_fiasco_arg_space_t *task,
    erx_fiasco_reply_t *reply)
{
	(void)task;
	return (erx_fiasco_task_join_body(erx_fiasco_caller_task(caller),
	    erx_fiasco_arg_raw(request->task), (int64_t *)(void *)&reply->first, &reply->second));
}

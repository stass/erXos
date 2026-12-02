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
	return (erx_fiasco_task_create_body(caller, request, budget, parent, fault, &reply->first));
}

int
erx_fiasco_body_test_space_create(const erx_fiasco_caller_t *caller,
    const erx_fiasco_space_create_request_t *request, const erx_fiasco_arg_budget_t *budget,
    const erx_fiasco_arg_space_t *parent, const erx_fiasco_arg_gate_t *fault,
    erx_fiasco_reply_t *reply)
{
	return (erx_fiasco_task_create_test_body(caller, request, budget, parent, fault, &reply->first));
}

int
erx_fiasco_body_domain_space_create(const erx_fiasco_caller_t *caller,
    const erx_fiasco_domain_space_create_request_t *request,
    const erx_fiasco_arg_budget_t *space_budget, const erx_fiasco_arg_space_t *space_parent,
    const erx_fiasco_arg_gate_t *space_fault, erx_fiasco_reply_t *reply)
{
	return (erx_fiasco_task_create_domain_body(caller, request, space_budget, space_parent, space_fault,
	    &reply->first));
}

int
erx_fiasco_body_space_stop(const erx_fiasco_caller_t *caller,
    const erx_fiasco_space_stop_request_t *request, const erx_fiasco_arg_space_t *space,
    erx_fiasco_reply_t *reply)
{
	(void)reply;
	return (erx_fiasco_task_stop_body(caller, space, request->status));
}

int
erx_fiasco_body_task_join(const erx_fiasco_caller_t *caller,
    const erx_fiasco_task_join_request_t *request, const erx_fiasco_arg_space_t *task,
    erx_fiasco_reply_t *reply)
{
	return (erx_fiasco_task_join_body(caller, request, task, (int64_t *)(void *)&reply->first, &reply->second));
}

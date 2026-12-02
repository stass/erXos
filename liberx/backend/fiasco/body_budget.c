/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The budget calls.
 * Each body runs once the dispatch has checked its caller and admitted its arguments
 * (docs/design-fiasco.md, "Admission").
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "erx/abi.h"
#include "liberx/backend/fiasco/budget.h"
#include "liberx/backend/fiasco/generated/wire.h"
#include "liberx/backend/fiasco/object.h"

int
erx_fiasco_body_budget_create(const erx_fiasco_caller_t *caller,
    const erx_fiasco_budget_create_request_t *request, const erx_fiasco_arg_budget_t *parent,
    erx_fiasco_reply_t *reply)
{
	const uint32_t task = erx_fiasco_caller_task(caller);

	(void)parent;
	return (erx_fiasco_budget_create_body(task, erx_fiasco_arg_raw(request->parent),
	    request->kind, request->guarantee, request->cap, &reply->first));
}

int
erx_fiasco_body_budget_resize(const erx_fiasco_caller_t *caller,
    const erx_fiasco_budget_resize_request_t *request, const erx_fiasco_arg_budget_t *budget,
    erx_fiasco_reply_t *reply)
{
	const uint32_t task = erx_fiasco_caller_task(caller);

	(void)budget;
	(void)reply;
	return (erx_fiasco_budget_resize_body(task, erx_fiasco_arg_raw(request->budget),
	    request->guarantee, request->cap));
}

/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The gate calls.
 * Each body runs once the dispatch has checked its caller and admitted its arguments
 * (docs/design-fiasco.md, "Admission").
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "erx/abi.h"
#include "liberx/backend/fiasco/fault_gate.h"
#include "liberx/backend/fiasco/generated/wire.h"
#include "liberx/backend/fiasco/object.h"

int
erx_fiasco_body_gate_create(const erx_fiasco_caller_t *caller,
    const erx_fiasco_gate_create_request_t *request, const erx_fiasco_arg_budget_t *budget,
    erx_fiasco_reply_t *reply)
{
	const uint32_t task = erx_fiasco_caller_task(caller);

	(void)budget;
	return (erx_fiasco_gate_create_body(task, erx_fiasco_arg_raw(request->budget),
	    &reply->first));
}

int
erx_fiasco_body_gate_bind(const erx_fiasco_caller_t *caller,
    const erx_fiasco_gate_bind_request_t *request, const erx_fiasco_arg_gate_t *gate,
    const erx_fiasco_arg_thread_t *thread, erx_fiasco_reply_t *reply)
{
	const uint32_t task = erx_fiasco_caller_task(caller);
	const uint32_t calling = erx_fiasco_caller_thread(caller);

	(void)gate;
	(void)thread;
	(void)reply;
	return (erx_fiasco_gate_bind_body(task, calling, erx_fiasco_arg_raw(request->gate),
	    erx_fiasco_arg_raw(request->thread)));
}

int
erx_fiasco_body_gate_wait(const erx_fiasco_caller_t *caller,
    const erx_fiasco_gate_wait_request_t *request, erx_fiasco_reply_t *reply)
{
	const uint32_t task = erx_fiasco_caller_task(caller);
	const uint32_t calling = erx_fiasco_caller_thread(caller);

	(void)request;
	return (erx_fiasco_gate_wait_body(task, calling, &reply->first, &reply->second));
}

int
erx_fiasco_body_gate_cancel(const erx_fiasco_caller_t *caller,
    const erx_fiasco_gate_wait_request_t *request, erx_fiasco_reply_t *reply)
{
	const uint32_t task = erx_fiasco_caller_task(caller);
	const uint32_t calling = erx_fiasco_caller_thread(caller);

	(void)request;
	return (erx_fiasco_gate_cancel_body(task, calling, &reply->first));
}

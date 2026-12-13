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
    const erx_fiasco_gate_create_view_t *request, const erx_fiasco_arg_budget_t *budget,
    erx_fiasco_reply_t *reply)
{
	(void)request;
	return (erx_fiasco_gate_create_body(caller, budget, &reply->first));
}

int
erx_fiasco_body_gate_bind(const erx_fiasco_caller_t *caller,
    const erx_fiasco_gate_bind_view_t *request, const erx_fiasco_arg_gate_t *gate,
    const erx_fiasco_arg_thread_t *thread, erx_fiasco_reply_t *reply)
{
	(void)reply;
	return (erx_fiasco_gate_bind_body(caller, gate, thread, request->label));
}

int
erx_fiasco_body_gate_take(const erx_fiasco_caller_t *caller,
    const erx_fiasco_gate_take_view_t *request, erx_fiasco_reply_t *reply)
{
	(void)request;
	return (erx_fiasco_gate_take_body(caller, &reply->first, &reply->second));
}

int
erx_fiasco_body_gate_call(const erx_fiasco_caller_t *caller,
    const erx_fiasco_gate_call_view_t *request, const erx_fiasco_arg_gate_t *gate,
    erx_fiasco_reply_t *reply)
{
	(void)caller;
	(void)request;
	(void)reply;
	return (erx_fiasco_gate_call_body(gate));
}

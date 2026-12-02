/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The IRQ object calls.
 * Each body runs once the dispatch has checked its caller and admitted its arguments
 * (docs/design-fiasco.md, "Admission").
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "erx/abi.h"
#include "liberx/backend/fiasco/generated/wire.h"
#include "liberx/backend/fiasco/group.h"
#include "liberx/backend/fiasco/object.h"

int
erx_fiasco_body_irq_create(const erx_fiasco_caller_t *caller,
    const erx_fiasco_irq_create_request_t *request, const erx_fiasco_arg_budget_t *budget,
    erx_fiasco_reply_t *reply)
{
	const uint32_t task = erx_fiasco_caller_task(caller);

	(void)budget;
	return (erx_fiasco_irq_create_body(task, request, reply));
}

int
erx_fiasco_body_irq_bind(const erx_fiasco_caller_t *caller,
    const erx_fiasco_irq_bind_request_t *request, const erx_fiasco_arg_irq_t *irq,
    const erx_fiasco_arg_object_t *target, erx_fiasco_reply_t *reply)
{
	const uint32_t task = erx_fiasco_caller_task(caller);

	(void)irq;
	(void)target;
	(void)reply;
	return (erx_fiasco_irq_bind_body(task, request));
}

int
erx_fiasco_body_irq_unbind(const erx_fiasco_caller_t *caller,
    const erx_fiasco_irq_request_t *request, const erx_fiasco_arg_irq_t *irq,
    erx_fiasco_reply_t *reply)
{
	const uint32_t task = erx_fiasco_caller_task(caller);

	(void)irq;
	(void)reply;
	return (erx_fiasco_irq_unbind_body(task, erx_fiasco_arg_raw(request->irq)));
}

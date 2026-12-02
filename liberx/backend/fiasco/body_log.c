/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The log and console calls, debug_log, task_write, log_read and log_take, and machine_end.
 * Each body runs once the dispatch has checked its caller and admitted its arguments
 * (docs/design-fiasco.md, "Admission").
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "erx/abi.h"
#include "liberx/backend/fiasco/generated/wire.h"
#include "liberx/backend/fiasco/object.h"
#include "liberx/backend/fiasco/service.h"

int
erx_fiasco_body_debug_log(const erx_fiasco_caller_t *caller,
    const erx_fiasco_debug_log_request_t *request, erx_fiasco_reply_t *reply)
{
	const uint32_t task = erx_fiasco_caller_task(caller);

	(void)reply;
	return (erx_fiasco_debug_log_body(task, request));
}

int
erx_fiasco_body_task_write(const erx_fiasco_caller_t *caller,
    const erx_fiasco_task_write_request_t *request, erx_fiasco_reply_t *reply)
{
	const uint32_t task = erx_fiasco_caller_task(caller);

	(void)reply;
	return (erx_fiasco_task_write_body(task, request));
}

int
erx_fiasco_body_log_read(const erx_fiasco_caller_t *caller,
    const erx_fiasco_log_read_request_t *request, erx_fiasco_reply_t *reply)
{
	(void)caller;
	return (erx_fiasco_log_read_body(request, reply));
}

int
erx_fiasco_body_log_take(const erx_fiasco_caller_t *caller,
    const erx_fiasco_log_take_request_t *request, erx_fiasco_reply_t *reply)
{
	(void)caller;
	return (erx_fiasco_log_take_body(request, reply));
}

int
erx_fiasco_body_machine_end(const erx_fiasco_caller_t *caller,
    const erx_fiasco_machine_end_request_t *request, erx_fiasco_reply_t *reply)
{
	(void)caller;
	(void)reply;
	if (request->how != ERX_END_OFF && request->how != ERX_END_RESET)
		return (ERX_EINVAL);
	erx_fiasco_end(request->how == ERX_END_OFF ? ERX_FIASCO_END_ASKED_OFF :
	    ERX_FIASCO_END_ASKED_RESET, NULL);
}

/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The thread calls.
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
erx_fiasco_body_thread_create(const erx_fiasco_caller_t *caller,
    const erx_fiasco_thread_create_request_t *request, const erx_fiasco_arg_budget_t *budget,
    const erx_fiasco_arg_space_t *space, const erx_fiasco_arg_group_t *group,
    erx_fiasco_reply_t *reply)
{
	const uint32_t task = erx_fiasco_caller_task(caller);

	(void)budget;
	(void)space;
	(void)group;
	return (erx_fiasco_thread_create_body(task, request, reply));
}

int
erx_fiasco_body_thread_start(const erx_fiasco_caller_t *caller,
    const erx_fiasco_thread_start_request_t *request, const erx_fiasco_arg_thread_t *thread,
    erx_fiasco_reply_t *reply)
{
	const uint32_t task = erx_fiasco_caller_task(caller);

	(void)thread;
	(void)reply;
	return (erx_fiasco_thread_start_body(task, request));
}

int
erx_fiasco_body_thread_set_affinity(const erx_fiasco_caller_t *caller,
    const erx_fiasco_thread_set_affinity_request_t *request, const erx_fiasco_arg_thread_t *thread,
    erx_fiasco_reply_t *reply)
{
	const uint32_t task = erx_fiasco_caller_task(caller);

	(void)thread;
	(void)reply;
	return (erx_fiasco_thread_set_affinity_body(task, erx_fiasco_arg_raw(request->thread),
	    request->mask));
}

int
erx_fiasco_body_thread_reap(const erx_fiasco_caller_t *caller,
    const erx_fiasco_thread_reap_request_t *request, const erx_fiasco_arg_thread_t *thread,
    erx_fiasco_reply_t *reply)
{
	const uint32_t task = erx_fiasco_caller_task(caller);

	(void)thread;
	(void)reply;
	return (erx_fiasco_thread_reap_body(task, erx_fiasco_arg_raw(request->thread)));
}

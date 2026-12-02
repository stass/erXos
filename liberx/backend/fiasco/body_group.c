/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The group calls.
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
erx_fiasco_body_group_create(const erx_fiasco_caller_t *caller,
    const erx_fiasco_group_create_request_t *request, const erx_fiasco_arg_budget_t *budget,
    erx_fiasco_reply_t *reply)
{
	const uint32_t task = erx_fiasco_caller_task(caller);

	(void)budget;
	return (erx_fiasco_group_create_body(task, erx_fiasco_arg_raw(request->budget),
	    &reply->first));
}

int
erx_fiasco_body_group_configure(const erx_fiasco_caller_t *caller,
    const erx_fiasco_group_configure_request_t *request, const erx_fiasco_arg_group_t *group,
    erx_fiasco_reply_t *reply)
{
	(void)caller;
	(void)group;
	(void)reply;
	/*
	 * The admitted group is one the caller holds with CONFIGURE; the grant is checked and
	 * not kept, since nothing in the Fiasco backend reads a CPU set of a group the root
	 * did not take as its own (docs/design-fiasco.md, "The call table").
	 */
	return (request->cpuset == 0 ? ERX_EINVAL : ERX_OK);
}

int
erx_fiasco_body_dispatcher_set(const erx_fiasco_caller_t *caller,
    const erx_fiasco_dispatcher_request_t *request, const erx_fiasco_arg_thread_t *thread,
    erx_fiasco_reply_t *reply)
{
	const uint32_t task = erx_fiasco_caller_task(caller);

	(void)thread;
	(void)reply;
	return (erx_fiasco_dispatcher_set_body(task, erx_fiasco_arg_raw(request->thread)));
}

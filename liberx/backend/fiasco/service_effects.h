/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

#ifndef ERX_FIASCO_SERVICE_EFFECTS_H
#define ERX_FIASCO_SERVICE_EFFECTS_H

#include <stdint.h>

#include "erx/cdefs.h"
#include "liberx/backend/fiasco/generated/wire.h"

/*
 * The bodies service.c holds, which the body files call for their callers' tasks: the
 * debug log's line and a test task's write, the log's read and take into the root's own
 * window, the object report, and the thread calls (docs/design-fiasco.md, "Thread
 * creation"). The body files include this header, never service.h, whose task-side
 * calls take raw handles that in the root name the root's own table.
 */
int	erx_fiasco_debug_log_body(const erx_fiasco_caller_t *caller, const erx_fiasco_debug_log_view_t *request);
int	erx_fiasco_task_write_body(const erx_fiasco_caller_t *caller, const erx_fiasco_task_write_view_t *request);
int	erx_fiasco_log_read_body(const erx_fiasco_log_read_view_t *request, erx_fiasco_reply_t *reply);
int	erx_fiasco_log_take_body(const erx_fiasco_log_take_view_t *request, erx_fiasco_reply_t *reply);
int	erx_fiasco_object_info_body(const erx_fiasco_caller_t *caller, const erx_fiasco_object_info_view_t *request,
	    const erx_fiasco_arg_space_t *object);
int	erx_fiasco_thread_create_body(const erx_fiasco_caller_t *caller, const erx_fiasco_thread_create_view_t *request,
	    const erx_fiasco_arg_budget_t *budget, const erx_fiasco_arg_space_t *space, const erx_fiasco_arg_group_t *group_arg,
	    erx_fiasco_reply_t *reply);
int	erx_fiasco_thread_start_body(const erx_fiasco_caller_t *caller, const erx_fiasco_thread_start_view_t *request,
	    const erx_fiasco_arg_thread_t *thread);
int	erx_fiasco_thread_set_affinity_body(const erx_fiasco_caller_t *caller, const erx_fiasco_arg_thread_t *thread,
	    uint64_t mask);
int	erx_fiasco_thread_reap_body(const erx_fiasco_caller_t *caller, const erx_fiasco_arg_thread_t *thread);

#endif /* ERX_FIASCO_SERVICE_EFFECTS_H */

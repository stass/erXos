/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The time page's call.
 * Each body runs once the dispatch has checked its caller and admitted its arguments
 * (docs/design-fiasco.md, "Admission").
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "erx/abi.h"
#include "liberx/backend/fiasco/generated/wire.h"
#include "liberx/backend/fiasco/object.h"
#include "liberx/backend/fiasco/time.h"

int
erx_fiasco_body_time_set_offset(const erx_fiasco_caller_t *caller,
    const erx_fiasco_time_set_offset_request_t *request, const erx_fiasco_arg_memory_t *time_page,
    erx_fiasco_reply_t *reply)
{
	const uint32_t task = erx_fiasco_caller_task(caller);

	(void)time_page;
	(void)reply;
	return (erx_fiasco_time_set_offset_body(task, erx_fiasco_arg_raw(request->time_page),
	    request->offset_ns));
}

/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The image calls: a map of the archive or a slice, a slice, and a release's entry.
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
#include "liberx/backend/fiasco/slice.h"

int
erx_fiasco_body_image_map(const erx_fiasco_caller_t *caller,
    const erx_fiasco_image_map_request_t *request, const erx_fiasco_arg_space_t *space,
    const erx_fiasco_arg_memory_t *image, erx_fiasco_reply_t *reply)
{
	const uint32_t task = erx_fiasco_caller_task(caller);

	(void)space;
	(void)image;
	return (erx_fiasco_task_image_map_body(task, erx_fiasco_arg_raw(request->space),
	    erx_fiasco_arg_raw(request->image), request->entry, &reply->first));
}

int
erx_fiasco_body_image_slice(const erx_fiasco_caller_t *caller,
    const erx_fiasco_image_slice_request_t *request, const erx_fiasco_arg_budget_t *budget,
    const erx_fiasco_arg_memory_t *image, erx_fiasco_reply_t *reply)
{
	const uint32_t task = erx_fiasco_caller_task(caller);

	(void)budget;
	(void)image;
	return (erx_fiasco_slice_create_body(task, request, &reply->first));
}

int
erx_fiasco_body_release_entry(const erx_fiasco_caller_t *caller,
    const erx_fiasco_release_entry_request_t *request, const erx_fiasco_arg_memory_t *release,
    erx_fiasco_reply_t *reply)
{
	const uint32_t task = erx_fiasco_caller_task(caller);

	(void)release;
	return (erx_fiasco_release_entry_body(task, request, reply));
}

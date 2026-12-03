/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The handle calls: a duplicate, a close, a destroy, a pass, and the object report.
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

/* A mask is a set of rights, ERX_HR_*, which fills 32 bits; a word with more set is malformed. */
int
erx_fiasco_body_cap_dup(const erx_fiasco_caller_t *caller, const erx_fiasco_cap_dup_request_t *request,
    const erx_fiasco_arg_object_t *cap, erx_fiasco_reply_t *reply)
{
	if (request->mask > UINT32_MAX)
		return (ERX_EINVAL);
	return (erx_fiasco_cap_dup_body(caller, cap, (uint32_t)request->mask, &reply->first));
}

int
erx_fiasco_body_cap_close(const erx_fiasco_caller_t *caller,
    const erx_fiasco_cap_request_t *request, const erx_fiasco_arg_object_t *cap,
    erx_fiasco_reply_t *reply)
{
	(void)request;
	(void)reply;
	return (erx_fiasco_cap_close_body(caller, cap));
}

int
erx_fiasco_body_object_destroy(const erx_fiasco_caller_t *caller,
    const erx_fiasco_cap_request_t *request, const erx_fiasco_arg_object_t *cap,
    erx_fiasco_reply_t *reply)
{
	(void)request;
	(void)reply;
	return (erx_fiasco_object_destroy_body(caller, cap));
}

int
erx_fiasco_body_cap_pass(const erx_fiasco_caller_t *caller,
    const erx_fiasco_cap_pass_request_t *request, const erx_fiasco_arg_space_t *from,
    const erx_fiasco_arg_space_t *to, erx_fiasco_reply_t *reply)
{
	(void)reply;
	return (erx_fiasco_cap_pass_body(caller, request, from, to));
}

int
erx_fiasco_body_object_info(const erx_fiasco_caller_t *caller,
    const erx_fiasco_object_info_request_t *request, const erx_fiasco_arg_space_t *object,
    erx_fiasco_reply_t *reply)
{
	(void)reply;
	return (erx_fiasco_object_info_body(caller, request, object));
}

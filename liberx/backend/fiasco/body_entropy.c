/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The entropy calls.
 * Each body runs once the dispatch has checked its caller and admitted its arguments
 * (docs/design-fiasco.md, "Admission").
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "erx/abi.h"
#include "liberx/backend/fiasco/entropy.h"
#include "liberx/backend/fiasco/generated/wire.h"
#include "liberx/backend/fiasco/object.h"

int
erx_fiasco_body_entropy_read(const erx_fiasco_caller_t *caller,
    const erx_fiasco_entropy_read_request_t *request, erx_fiasco_reply_t *reply)
{
	(void)caller;
	(void)request;
	return (erx_fiasco_entropy_read_body(&reply->first, &reply->second));
}

int
erx_fiasco_body_entropy_add(const erx_fiasco_caller_t *caller,
    const erx_fiasco_entropy_add_request_t *request, erx_fiasco_reply_t *reply)
{
	(void)caller;
	(void)reply;
	return (erx_fiasco_entropy_add_body(request));
}

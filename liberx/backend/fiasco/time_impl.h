/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

#ifndef ERX_FIASCO_TIME_IMPL_H
#define ERX_FIASCO_TIME_IMPL_H

#include <stdint.h>

#include "erx/cdefs.h"

/*
 * The time page's operation on a task's index, for the task create's fill, which maps
 * it into the task it has just made; never included by a body file (docs/design-fiasco.md,
 * "What a body can reach").
 */

/* On the service: maps the page read-only at its address in a new task, which reserved it. */
int	erx_fiasco_time_page_map(uint32_t task) ERX_WARN_UNUSED_RESULT;

#endif /* ERX_FIASCO_TIME_IMPL_H */

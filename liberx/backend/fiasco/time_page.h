/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

#ifndef ERX_FIASCO_TIME_PAGE_H
#define ERX_FIASCO_TIME_PAGE_H

#include <stdint.h>

#include "liberx/backend/fiasco/generated/wire.h"

/*
 * The time page's request effect (time_page.c), for body_time.c, which reaches it without
 * time.h and the thread table's declarations that header brings.
 */
/* erx_time_set_offset's body, on the service (runtime_entry.h), for the admitted page. */
int	erx_fiasco_time_set_offset_body(const erx_fiasco_arg_memory_t *time_page_arg, uint64_t offset_ns);

#endif /* ERX_FIASCO_TIME_PAGE_H */

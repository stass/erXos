/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The boot page a host harness or a native test root gives the NIF it links
 * (erx_device.c, erx_pipe_nif.c), which read only its budget, the domain's own. It
 * defines the function, so one source file of each such program includes it.
 */

#ifndef ERX_TEST_BOOT_INFO_STUB_H
#define ERX_TEST_BOOT_INFO_STUB_H

#include "erx/abi.h"
#include "liberx/backend/runtime_entry.h"

const erx_boot_info_t *
erx_boot_info(void)
{
	static const erx_boot_info_t page = { .budget = { .raw = ERX_CAP_SELF } };

	return (&page);
}

#endif

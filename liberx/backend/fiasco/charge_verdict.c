/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

#include "liberx/backend/fiasco/charge_verdict.h"

erx_fiasco_charge_verdict_t
erx_fiasco_charge_verdict(int64_t status, int64_t refusal)
{
	if (status >= 0)
		return (ERX_FIASCO_CHARGE_TAKEN);
	return (status == refusal ? ERX_FIASCO_CHARGE_REFUSED : ERX_FIASCO_CHARGE_DEFECT);
}

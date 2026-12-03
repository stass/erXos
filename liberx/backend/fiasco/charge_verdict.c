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

erx_fiasco_charge_verdict_t
erx_fiasco_charge_iomem_verdict(int64_t library, uint64_t error)
{
	if (library == 0)
		return (ERX_FIASCO_CHARGE_TAKEN);
	if (library == ERX_FIASCO_SIGMA0_UNHELD)
		return (ERX_FIASCO_CHARGE_UNHELD);
	return (library == ERX_FIASCO_SIGMA0_IPC_FAILED && error == ERX_FIASCO_IPC_RECEIVE_MAP_FAILED ?
	    ERX_FIASCO_CHARGE_REFUSED : ERX_FIASCO_CHARGE_DEFECT);
}

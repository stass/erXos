/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

#ifndef ERX_FIASCO_CHARGE_VERDICT_H
#define ERX_FIASCO_CHARGE_VERDICT_H

#include <stdint.h>

/*
 * What Fiasco's answer to a step that charges a quota means. Only the one status
 * Fiasco gives when the quota has no memory for the step is a refusal the caller
 * undoes and answers ERX_ENOMEM; any other error is the root's defect (a stale
 * capability, a missing right, a malformed flexpage), which ends the machine.
 */
typedef enum erx_fiasco_charge_verdict {
	ERX_FIASCO_CHARGE_TAKEN,
	ERX_FIASCO_CHARGE_REFUSED,
	ERX_FIASCO_CHARGE_DEFECT
} erx_fiasco_charge_verdict_t;

/* status is l4_error's answer, refusal the status that means no memory for this step. */
erx_fiasco_charge_verdict_t erx_fiasco_charge_verdict(int64_t status, int64_t refusal);

#endif /* ERX_FIASCO_CHARGE_VERDICT_H */

/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

#ifndef ERX_NATIVE_IRQ_RAW_IRQ_H
#define ERX_NATIVE_IRQ_RAW_IRQ_H

/*
 * The interrupt suite's one raw Fiasco call. A liberx bind or unbind is a request to the
 * root, which admission refuses on the entry's rights, so no liberx call shows the right
 * the root placed the holder's capability with: the holder asks Fiasco itself to detach
 * the object at the slot, which Fiasco allows only a capability holding its special right
 * (docs/design-fiasco.md, "The release's cases", trigger-only doorbell).
 */

#include <stdbool.h>
#include <stdint.h>

#include <l4/sys/err.h>
#include <l4/sys/irq.h>

/* True when Fiasco refuses the detach of the object at slot for want of the special right. */
static inline bool
raw_detach_refused(uint64_t slot)
{
	return (l4_error(l4_irq_detach((l4_cap_idx_t)slot)) == -L4_EPERM);
}

#endif /* ERX_NATIVE_IRQ_RAW_IRQ_H */

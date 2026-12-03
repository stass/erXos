/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

#ifndef ERX_FIASCO_VM_DEVICE_IMPL_H
#define ERX_FIASCO_VM_DEVICE_IMPL_H

#include <stdint.h>

#include "erx/cdefs.h"

/*
 * The root's own device pages (vm.c), for the device shims the root runs itself
 * (bcm2711_pins.c, pm_wdt.c, rng200.c, vc_mbox.c) and nothing else: any physical page
 * can be mapped this way, so no body or other module includes this header (the
 * chokepoint fiasco-private-headers).
 */

/*
 * Maps the device page at physical address page, page-aligned, into the root for
 * the root's own use and gives its address in *window. The mapping lasts the root's
 * life. Past the root's own pages of the device window is ERX_ENOMEM, and so is the root's
 * quota refusing sigma0's map; sigma0's refusal is ERX_ERANGE; either maps nothing. It works
 * before erx_fiasco_vm_init.
 */
int	erx_fiasco_vm_device_page(uint64_t page, uintptr_t *window) ERX_WARN_UNUSED_RESULT;

#endif /* ERX_FIASCO_VM_DEVICE_IMPL_H */

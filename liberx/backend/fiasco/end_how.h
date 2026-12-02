/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

#ifndef ERX_FIASCO_END_HOW_H
#define ERX_FIASCO_END_HOW_H

#include <stdint.h>

/*
 * How each end of the machine ends it (docs/design-fiasco.md, "The end path"):
 * a pure function of why it ends and of the boot value, so the host tests it. A requested
 * power-off and a release's refusal of a short seed, which every boot of that slot would
 * repeat, turn the machine off; every other end resets it. On a trial boot no end nobody
 * ordered turns the machine off, the refusal of a short seed included, so that an
 * update's trial boot that fails falls back to its other slot.
 */

typedef enum erx_fiasco_end_cause {
	ERX_FIASCO_END_ASKED_OFF = 1,	/* erx_machine_end with ERX_END_OFF, or a test root's own power-off */
	ERX_FIASCO_END_ASKED_RESET,	/* erx_machine_end with ERX_END_RESET */
	ERX_FIASCO_END_STOP,		/* the root stopped itself, as ERTS's halt does */
	ERX_FIASCO_END_FAULT,		/* the root faulted */
	ERX_FIASCO_END_PET,		/* the watchdog's pet was missed */
	ERX_FIASCO_END_REFUSED,		/* the boot, the kernel or the service refused a step the root needs */
	ERX_FIASCO_END_UNSEEDED		/* a release's root refused a boot whose seed is short (entropy.c); the last cause */
} erx_fiasco_end_cause_t;

/* ERX_END_OFF or ERX_END_RESET, for cause on a boot of boot_value (ERX_BOOT_VALUE_*). */
uint32_t	erx_fiasco_end_how(erx_fiasco_end_cause_t cause, uint32_t boot_value);

#endif /* ERX_FIASCO_END_HOW_H */

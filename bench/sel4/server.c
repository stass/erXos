/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 *
 * The passive server of seL4 Microkit's guest (docs/design-bench.md,
 * "seL4 Microkit's guest"): it answers each protected procedure call with
 * the label and length it was called with, and does nothing else.
 */
#include <microkit.h>

void
init(void)
{
}

void
notified(microkit_channel ch)
{
	(void)ch;
}

microkit_msginfo
protected(microkit_channel ch, microkit_msginfo msginfo)
{
	(void)ch;
	return (microkit_msginfo_new(microkit_msginfo_get_label(msginfo),
	    (seL4_Uint16)microkit_msginfo_get_count(msginfo)));
}

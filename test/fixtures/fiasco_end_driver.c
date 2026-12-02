/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * How each end of the machine ends it, on the host (docs/design-fiasco.md, "The end
 * path"): only a requested power-off turns it off, and every end nobody ordered resets
 * it, so that an update's trial boot falls back.
 */

#include <stddef.h>
#include <stdint.h>
#include <stdio.h>

#include "erx/abi.h"
#include "liberx/backend/fiasco/end_how.h"

static const struct {
	const char		*name;
	erx_fiasco_end_cause_t	 cause;
	uint32_t		 boot_value;
	uint32_t		 how;
} cases[] = {
	{ "a requested power-off", ERX_FIASCO_END_ASKED_OFF, ERX_BOOT_VALUE_NORMAL, ERX_END_OFF },
	{ "a requested reset", ERX_FIASCO_END_ASKED_RESET, ERX_BOOT_VALUE_NORMAL, ERX_END_RESET },
	{ "the root's stop", ERX_FIASCO_END_STOP, ERX_BOOT_VALUE_NORMAL, ERX_END_RESET },
	{ "a root fault", ERX_FIASCO_END_FAULT, ERX_BOOT_VALUE_NORMAL, ERX_END_RESET },
	{ "a missed pet", ERX_FIASCO_END_PET, ERX_BOOT_VALUE_NORMAL, ERX_END_RESET },
	{ "a refusal", ERX_FIASCO_END_REFUSED, ERX_BOOT_VALUE_NORMAL, ERX_END_RESET },
	{ "a release's short seed", ERX_FIASCO_END_UNSEEDED, ERX_BOOT_VALUE_NORMAL, ERX_END_OFF },
	{ "a release's short seed on a boot of unknown value", ERX_FIASCO_END_UNSEEDED, ERX_BOOT_VALUE_UNKNOWN, ERX_END_OFF },
	{ "a release's short seed on a trial boot", ERX_FIASCO_END_UNSEEDED, ERX_BOOT_VALUE_TRIAL, ERX_END_RESET },
	{ "a requested power-off on a trial boot", ERX_FIASCO_END_ASKED_OFF, ERX_BOOT_VALUE_TRIAL, ERX_END_OFF },
};

static const char *
how_name(uint32_t how)
{
	return (how == ERX_END_OFF ? "off" : how == ERX_END_RESET ? "reset" : "neither");
}

int
main(void)
{
	int failed = 0;

	for (size_t i = 0; i < sizeof(cases) / sizeof(cases[0]); i++) {
		const uint32_t how = erx_fiasco_end_how(cases[i].cause, cases[i].boot_value);

		if (how != cases[i].how) {
			printf("%s ends %s, not %s\n", cases[i].name, how_name(how), how_name(cases[i].how));
			failed = 1;
		}
	}
	/*
	 * The invariant over every cause: on a trial boot no end nobody ordered turns the
	 * machine off. ERX_FIASCO_END_UNSEEDED is the enum's last cause.
	 */
	for (int cause = ERX_FIASCO_END_ASKED_OFF + 1; cause <= ERX_FIASCO_END_UNSEEDED; cause++) {
		if (erx_fiasco_end_how((erx_fiasco_end_cause_t)cause, ERX_BOOT_VALUE_TRIAL) != ERX_END_RESET) {
			printf("cause %d on a trial boot ends off\n", cause);
			failed = 1;
		}
	}
	if (failed == 0)
		printf("end: %zu cases\n", sizeof(cases) / sizeof(cases[0]));
	return (failed);
}

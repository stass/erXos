/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The FP state case's expected values and comparisons (docs/design-fiasco.md, "Verification",
 * FP state). Like the rest of the task program this is built with -mgeneral-regs-only, so it
 * touches no FP register itself; fp.S moves the values in and out.
 */

#include <stddef.h>

#include "test/guest/native_task/fp.h"

_Static_assert(offsetof(fp_regs_t, fpcr) == FP_REGS_OFF_FPCR, "fp.S finds FPCR at FP_REGS_OFF_FPCR");
_Static_assert(offsetof(fp_regs_t, fpsr) == FP_REGS_OFF_FPSR, "fp.S finds FPSR at FP_REGS_OFF_FPSR");

/*
 * FPCR's rounding mode (bits 23:22) and FZ (bit 24), and FPSR's cumulative flags (bits 4:0), which
 * every implementation lets user mode write. Each pattern sets a different non-zero value in
 * each, so a thread that reads the other's sees it. QC (bit 27) is set in both: only the fresh
 * thread's zero check reads it.
 */
#define FPCR_PATTERN_SHIFT	22
#define FPSR_QC			(UINT64_C(1) << 27)

/* The values fp_fill(pattern) loads: each pattern its own vector bytes, rounding mode and flags. */
static void
fp_expected(uint8_t pattern, fp_regs_t *regs)
{
	for (uint32_t reg = 0; reg < 32; reg++)
		for (uint32_t byte = 0; byte < 16; byte++)
			regs->v[reg][byte] = (uint8_t)(pattern + reg);
	regs->fpcr = (uint64_t)(pattern % 7u + 1u) << FPCR_PATTERN_SHIFT;
	regs->fpsr = ((uint64_t)(pattern >> 4) & 0x1f) | FPSR_QC;
}

static bool
fp_equal(const fp_regs_t *a, const fp_regs_t *b)
{
	if (a->fpcr != b->fpcr || a->fpsr != b->fpsr)
		return (false);
	for (uint32_t reg = 0; reg < 32; reg++)
		for (uint32_t byte = 0; byte < 16; byte++)
			if (a->v[reg][byte] != b->v[reg][byte])
				return (false);
	return (true);
}

void
fp_fill(uint8_t pattern)
{
	fp_regs_t regs;

	fp_expected(pattern, &regs);
	fp_load(&regs);
}

bool
fp_holds(uint8_t pattern)
{
	fp_regs_t seen, expected;

	fp_store(&seen);
	fp_expected(pattern, &expected);
	return (fp_equal(&seen, &expected));
}

bool
fp_zero(void)
{
	static const fp_regs_t zero;
	fp_regs_t seen;

	fp_store(&seen);
	return (fp_equal(&seen, &zero));
}

/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The layout of sae_probe_area, the words sae_probe.S and sae_driver.c share,
 * as indices of 64-bit words; included by both.
 *
 *   PROBE_TARGET     the function sae_probe calls, set by the driver;
 *   PROBE_RETURN     sae_probe's own return address while the call runs;
 *   PROBE_SAVED      the caller's register sae_probe holds the area in;
 *   PROBE_REGISTERS  what the call left in every register a callee may
 *                    leave changed, but the one its result returns in,
 *                    stored at once on return, zero-padded;
 *   PROBE_STACK      the PROBE_STACK_BYTES below the stack pointer the call
 *                    was made with, copied after the registers; sae_probe
 *                    zeroes them before the call, so what they hold the
 *                    call left there.
 */

#ifndef SAE_PROBE_H
#define SAE_PROBE_H

#define PROBE_TARGET		0
#define PROBE_RETURN		1
#define PROBE_SAVED		2
#define PROBE_REGISTERS		3
#define PROBE_REGISTER_WORDS	96
#define PROBE_STACK		(PROBE_REGISTERS + PROBE_REGISTER_WORDS)
#define PROBE_STACK_BYTES	16384
#define PROBE_WORDS		(PROBE_STACK + PROBE_STACK_BYTES / 8)

#endif

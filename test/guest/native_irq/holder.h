/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

#ifndef ERX_NATIVE_IRQ_HOLDER_H
#define ERX_NATIVE_IRQ_HOLDER_H

#include <stdint.h>

/*
 * What the interrupt suite's root and its holder task (program.c) agree on. The root
 * passes the holder seven handles, and their values in the holder's table travel in its
 * arguments, HOLDER_HANDLE_BITS each, HOLDER_HANDLES_PER_ARG to an argument, in the order
 * of these indices.
 */
#define HOLDER_LINE	0u	/* the UART receive line's IRQ object */
#define HOLDER_WINDOW	1u	/* a physical object over the UART's registers */
#define HOLDER_RUN	2u	/* a contiguous run, its first word the DMA address the root got for it */
#define HOLDER_ROOT_GROUP	3u	/* the root's own group, which the holder does not home, with SIGNAL and DUP */
#define HOLDER_ROOT_SOFT	4u	/* a software object the root bound to its own group */
#define HOLDER_INSPECT	5u	/* a software object passed with neither ERX_HR_TRIGGER nor ERX_HR_ACK */
#define HOLDER_LINE_UNBOUND	6u	/* a second device line's IRQ object, the RTC's, passed without ERX_HR_BIND */
#define HOLDER_HANDLES	7u
#define HOLDER_HANDLE_BITS	10u
#define HOLDER_HANDLE_MASK	((UINT64_C(1) << HOLDER_HANDLE_BITS) - 1)
#define HOLDER_HANDLES_PER_ARG	6u
#define HOLDER_ARGS	((HOLDER_HANDLES + HOLDER_HANDLES_PER_ARG - 1) / HOLDER_HANDLES_PER_ARG)
_Static_assert(HOLDER_HANDLES_PER_ARG * HOLDER_HANDLE_BITS <= 64, "an argument holds its handles");

/* The argument handle index travels in. */
static inline uint32_t
holder_arg(uint32_t index)
{
	return (index / HOLDER_HANDLES_PER_ARG);
}

/* The bit handle index starts at in its argument. */
static inline uint32_t
holder_shift(uint32_t index)
{
	return ((index % HOLDER_HANDLES_PER_ARG) * HOLDER_HANDLE_BITS);
}

/*
 * The doorbell flood's ringer (guest.c, case_doorbell_flood): an argument with HOLDER_FLOOD
 * set holds no device's handles but the root's doorbell, at HOLDER_ROOT_SOFT's place, and
 * at HOLDER_FLOOD_CPUS_SHIFT a mask of the CPUs the task rings from besides its first
 * thread's. Every ringer rings until the root stops the task.
 */
#define HOLDER_FLOOD		(UINT64_C(1) << 63)
#define HOLDER_FLOOD_CPUS_SHIFT	(HOLDER_HANDLES_PER_ARG * HOLDER_HANDLE_BITS)
#define HOLDER_FLOOD_CPUS_BITS	3u
_Static_assert(HOLDER_FLOOD_CPUS_SHIFT + HOLDER_FLOOD_CPUS_BITS <= 63, "the CPUs fit below the flag");
_Static_assert(HOLDER_ROOT_SOFT < HOLDER_HANDLES_PER_ARG, "the flood's doorbell is in the first argument, below the CPUs");

#define HOLDER_RUN_BYTES	UINT64_C(8192)

/* The first bind's label, and the one a second bind moves the object to. */
#define HOLDER_LABEL_FIRST	UINT64_C(0x55e4)
#define HOLDER_LABEL	UINT64_C(0x55f5)

/* What the holder says once its line is bound, and the harness then types a character. */
#define HOLDER_PROMPT	"erx: irq: the holder waits for a character\n"

#endif /* ERX_NATIVE_IRQ_HOLDER_H */

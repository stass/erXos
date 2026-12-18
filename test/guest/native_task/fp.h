/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

#ifndef ERX_NATIVE_TASK_FP_H
#define ERX_NATIVE_TASK_FP_H

/* Where fp.S finds FPCR and FPSR in an fp_regs_t; fp.c checks them against the structure. */
#define FP_REGS_OFF_FPCR	512
#define FP_REGS_OFF_FPSR	520

#ifndef __ASSEMBLER__

#include <stdbool.h>
#include <stdint.h>

/* The FP state a thread's user mode sees: v0 to v31, then FPCR and FPSR. */
typedef struct {
	uint8_t		v[32][16];
	uint64_t	fpcr;
	uint64_t	fpsr;
} __attribute__((aligned(16))) fp_regs_t;

/* fp.S: the only code of the task program that touches the FP registers. */
void	fp_load(const fp_regs_t *);
void	fp_store(fp_regs_t *);

/* Loads the registers fp_holds(pattern) expects: register n holds pattern + n in every byte. */
void	fp_fill(uint8_t pattern);
/* Whether the registers hold fp_fill(pattern)'s values; reading them changes none. */
bool	fp_holds(uint8_t pattern);
/* Whether every register, FPCR and FPSR included, reads as zero, as a fresh thread's do. */
bool	fp_zero(void);

#endif /* __ASSEMBLER__ */

#endif /* ERX_NATIVE_TASK_FP_H */

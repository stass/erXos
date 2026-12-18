/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The FP state case's register work (docs/design-fiasco.md, "Verification", FP state): the
 * one code of the task program that touches the FP and vector registers. Everything else the
 * program runs is built with -mgeneral-regs-only, so between a load here and a store here
 * nothing in the task writes these registers; only the kernel's switches can.
 *
 * Both take a pointer to an fp_regs_t (fp.h): v0 to v31 at 0, 16 bytes each, then FPCR at
 * FP_REGS_OFF_FPCR and FPSR at FP_REGS_OFF_FPSR. The extensions are named here because the
 * build's -mgeneral-regs-only reaches the assembler too.
 */

#include "test/guest/native_task/fp.h"

	.arch_extension	fp
	.arch_extension	simd

	.text

/* fp_load(const fp_regs_t *): loads v0 to v31, FPCR and FPSR from the record. */
	.global	fp_load
	.type	fp_load, %function
fp_load:
	ldr	x1, [x0, #FP_REGS_OFF_FPCR]
	msr	fpcr, x1
	ldr	x1, [x0, #FP_REGS_OFF_FPSR]
	msr	fpsr, x1
	ld1	{v0.16b, v1.16b, v2.16b, v3.16b}, [x0], #64
	ld1	{v4.16b, v5.16b, v6.16b, v7.16b}, [x0], #64
	ld1	{v8.16b, v9.16b, v10.16b, v11.16b}, [x0], #64
	ld1	{v12.16b, v13.16b, v14.16b, v15.16b}, [x0], #64
	ld1	{v16.16b, v17.16b, v18.16b, v19.16b}, [x0], #64
	ld1	{v20.16b, v21.16b, v22.16b, v23.16b}, [x0], #64
	ld1	{v24.16b, v25.16b, v26.16b, v27.16b}, [x0], #64
	ld1	{v28.16b, v29.16b, v30.16b, v31.16b}, [x0], #64
	ret
	.size	fp_load, . - fp_load

/* fp_store(fp_regs_t *): stores v0 to v31, FPCR and FPSR into the record. */
	.global	fp_store
	.type	fp_store, %function
fp_store:
	mrs	x1, fpcr
	str	x1, [x0, #FP_REGS_OFF_FPCR]
	mrs	x1, fpsr
	str	x1, [x0, #FP_REGS_OFF_FPSR]
	st1	{v0.16b, v1.16b, v2.16b, v3.16b}, [x0], #64
	st1	{v4.16b, v5.16b, v6.16b, v7.16b}, [x0], #64
	st1	{v8.16b, v9.16b, v10.16b, v11.16b}, [x0], #64
	st1	{v12.16b, v13.16b, v14.16b, v15.16b}, [x0], #64
	st1	{v16.16b, v17.16b, v18.16b, v19.16b}, [x0], #64
	st1	{v20.16b, v21.16b, v22.16b, v23.16b}, [x0], #64
	st1	{v24.16b, v25.16b, v26.16b, v27.16b}, [x0], #64
	st1	{v28.16b, v29.16b, v30.16b, v31.16b}, [x0], #64
	ret
	.size	fp_store, . - fp_store

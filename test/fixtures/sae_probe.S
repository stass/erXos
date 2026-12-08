/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * sae_probe: called with the arguments of the function in
 * sae_probe_area[PROBE_TARGET], it calls that function with them unchanged
 * and returns its result, recording what the call left behind before any
 * other code runs (sae_probe.h). test/host/crypto_sae_test.rb reads the
 * record to find a secret an SAE step left in a register or on the stack.
 *
 * The stack pointer is the caller's at the call, so arguments passed on the
 * stack reach the target where it looks for them, and the stack recorded is
 * what the target used. The probe keeps its own state in the area, not on the
 * stack: its return address, and the one callee-saved register it holds the
 * area's address in across the call. One call at a time.
 *
 * C cannot read registers, so this is assembly, one block per host
 * architecture the test runs on.
 */

#include "sae_probe.h"

#if defined(__APPLE__)
#define SYM(name)	_##name
#else
#define SYM(name)	name
#endif

	.text
	.globl	SYM(sae_probe)
	.p2align 4
SYM(sae_probe):

#if defined(__aarch64__)

#if defined(__APPLE__)
	adrp	x16, SYM(sae_probe_area)@PAGE
	add	x16, x16, SYM(sae_probe_area)@PAGEOFF
/* Apple's ABI reserves x18 for the platform: never the target's to leave changed. */
#define X18	xzr
#else
	adrp	x16, SYM(sae_probe_area)
	add	x16, x16, :lo12:SYM(sae_probe_area)
#define X18	x18
#endif
	str	x30, [x16, #8 * PROBE_RETURN]
	str	x19, [x16, #8 * PROBE_SAVED]
	mov	x19, x16
	sub	x9, sp, #PROBE_STACK_BYTES
	mov	x10, sp
1:	stp	xzr, xzr, [x9], #16
	cmp	x9, x10
	b.lo	1b
	mov	x9, xzr
	mov	x10, xzr
	ldr	x16, [x19, #8 * PROBE_TARGET]
	blr	x16

	/* x1-x18, then v0-v7 and v16-v31 whole, then v8-v15's upper halves: their lower halves are callee-saved. */
	stp	x1, x2, [x19, #8 * (PROBE_REGISTERS + 0)]
	stp	x3, x4, [x19, #8 * (PROBE_REGISTERS + 2)]
	stp	x5, x6, [x19, #8 * (PROBE_REGISTERS + 4)]
	stp	x7, x8, [x19, #8 * (PROBE_REGISTERS + 6)]
	stp	x9, x10, [x19, #8 * (PROBE_REGISTERS + 8)]
	stp	x11, x12, [x19, #8 * (PROBE_REGISTERS + 10)]
	stp	x13, x14, [x19, #8 * (PROBE_REGISTERS + 12)]
	stp	x15, x16, [x19, #8 * (PROBE_REGISTERS + 14)]
	stp	x17, X18, [x19, #8 * (PROBE_REGISTERS + 16)]
	add	x9, x19, #8 * (PROBE_REGISTERS + 18)
	st1	{v0.16b, v1.16b, v2.16b, v3.16b}, [x9], #64
	st1	{v4.16b, v5.16b, v6.16b, v7.16b}, [x9], #64
	st1	{v16.16b, v17.16b, v18.16b, v19.16b}, [x9], #64
	st1	{v20.16b, v21.16b, v22.16b, v23.16b}, [x9], #64
	st1	{v24.16b, v25.16b, v26.16b, v27.16b}, [x9], #64
	st1	{v28.16b, v29.16b, v30.16b, v31.16b}, [x9], #64
	st1	{v8.d}[1], [x9], #8
	st1	{v9.d}[1], [x9], #8
	st1	{v10.d}[1], [x9], #8
	st1	{v11.d}[1], [x9], #8
	st1	{v12.d}[1], [x9], #8
	st1	{v13.d}[1], [x9], #8
	st1	{v14.d}[1], [x9], #8
	st1	{v15.d}[1], [x9], #8

	sub	x10, sp, #PROBE_STACK_BYTES
	add	x11, x19, #8 * PROBE_STACK
	mov	x12, sp
2:	ldp	x13, x14, [x10], #16
	stp	x13, x14, [x11], #16
	cmp	x10, x12
	b.lo	2b

	ldr	x30, [x19, #8 * PROBE_RETURN]
	mov	x9, x19
	ldr	x19, [x9, #8 * PROBE_SAVED]
	ret

#elif defined(__x86_64__)

	/*
	 * The return address leaves the stack for the call, so the target finds
	 * its stack arguments where the caller put them.
	 */
	leaq	SYM(sae_probe_area)(%rip), %r11
	popq	%r10
	movq	%r10, 8 * PROBE_RETURN(%r11)
	movq	%rbx, 8 * PROBE_SAVED(%r11)
	movq	%r11, %rbx
	leaq	-PROBE_STACK_BYTES(%rsp), %r10
1:	movq	$0, (%r10)
	addq	$8, %r10
	cmpq	%rsp, %r10
	jb	1b
	xorl	%r10d, %r10d
	movq	8 * PROBE_TARGET(%rbx), %r11
	callq	*%r11

	/* rcx, rdx, rsi, rdi, r8-r11, then xmm0-xmm15: every one is caller-saved. */
	movq	%rcx, 8 * (PROBE_REGISTERS + 0)(%rbx)
	movq	%rdx, 8 * (PROBE_REGISTERS + 1)(%rbx)
	movq	%rsi, 8 * (PROBE_REGISTERS + 2)(%rbx)
	movq	%rdi, 8 * (PROBE_REGISTERS + 3)(%rbx)
	movq	%r8, 8 * (PROBE_REGISTERS + 4)(%rbx)
	movq	%r9, 8 * (PROBE_REGISTERS + 5)(%rbx)
	movq	%r10, 8 * (PROBE_REGISTERS + 6)(%rbx)
	movq	%r11, 8 * (PROBE_REGISTERS + 7)(%rbx)
	movdqu	%xmm0, 8 * (PROBE_REGISTERS + 8)(%rbx)
	movdqu	%xmm1, 8 * (PROBE_REGISTERS + 10)(%rbx)
	movdqu	%xmm2, 8 * (PROBE_REGISTERS + 12)(%rbx)
	movdqu	%xmm3, 8 * (PROBE_REGISTERS + 14)(%rbx)
	movdqu	%xmm4, 8 * (PROBE_REGISTERS + 16)(%rbx)
	movdqu	%xmm5, 8 * (PROBE_REGISTERS + 18)(%rbx)
	movdqu	%xmm6, 8 * (PROBE_REGISTERS + 20)(%rbx)
	movdqu	%xmm7, 8 * (PROBE_REGISTERS + 22)(%rbx)
	movdqu	%xmm8, 8 * (PROBE_REGISTERS + 24)(%rbx)
	movdqu	%xmm9, 8 * (PROBE_REGISTERS + 26)(%rbx)
	movdqu	%xmm10, 8 * (PROBE_REGISTERS + 28)(%rbx)
	movdqu	%xmm11, 8 * (PROBE_REGISTERS + 30)(%rbx)
	movdqu	%xmm12, 8 * (PROBE_REGISTERS + 32)(%rbx)
	movdqu	%xmm13, 8 * (PROBE_REGISTERS + 34)(%rbx)
	movdqu	%xmm14, 8 * (PROBE_REGISTERS + 36)(%rbx)
	movdqu	%xmm15, 8 * (PROBE_REGISTERS + 38)(%rbx)

	leaq	-PROBE_STACK_BYTES(%rsp), %rsi
	leaq	8 * PROBE_STACK(%rbx), %rdi
	movl	$PROBE_STACK_BYTES / 8, %ecx
	rep movsq

	movq	8 * PROBE_RETURN(%rbx), %r10
	movq	8 * PROBE_SAVED(%rbx), %rbx
	pushq	%r10
	ret

#else
#error "sae_probe.S records registers on aarch64 and x86_64 only"
#endif

#if defined(__ELF__)
	.section .note.GNU-stack, "", %progbits
#endif

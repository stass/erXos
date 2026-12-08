/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 *
 * The timing client of seL4 Microkit's guest (docs/design-bench.md, "seL4
 * Microkit's guest"). It times two loops in CPU cycles on PMCCNTR_EL0, which
 * the SDK's benchmark kernel lets user mode read and enable, and writes one
 * line per loop straight to the PL011 it maps, since that kernel prints
 * nothing:
 *
 *	sel4bench: yield CALLS calls TOTAL cycles
 *	sel4bench: ppcall CALLS calls TOTAL cycles
 *	sel4bench: done
 *
 * yield is seL4_Yield with no other thread at the client's priority, the
 * stand-in for a null system call, which seL4 does not have. ppcall is a
 * round trip of microkit_ppcall with an empty message to the passive server
 * in its own address space (seL4's Call answered by ReplyRecv). Each loop
 * runs WARMUP calls untimed first.
 */
#include <stdint.h>

#include <microkit.h>

#define	SERVER_CHANNEL	0
#define	CALLS		10000
#define	WARMUP		1000

/* PL011 registers, from Arm's PL011 TRM (DDI 0183): data and flags. */
#define	UART_DR		0x00
#define	UART_FR		0x18
#define	UART_FR_TXFF	(1u << 5)

/* Set by the Microkit tool from the system file's setvar_vaddr. */
uintptr_t uart_base;

static void
put_char(char c)
{
	volatile uint32_t *dr = (volatile uint32_t *)(uart_base + UART_DR);
	volatile uint32_t *fr = (volatile uint32_t *)(uart_base + UART_FR);

	while ((*fr & UART_FR_TXFF) != 0)
		;
	*dr = (uint32_t)(unsigned char)c;
}

static void
put_string(const char *s)
{
	for (; *s != '\0'; s++) {
		if (*s == '\n')
			put_char('\r');
		put_char(*s);
	}
}

static void
put_unsigned(uint64_t v)
{
	char digits[20];
	int n = 0;

	do {
		digits[n++] = (char)('0' + v % 10);
		v /= 10;
	} while (v != 0);
	while (n > 0)
		put_char(digits[--n]);
}

static inline uint64_t
cycles(void)
{
	uint64_t v;

	__asm__ volatile("isb; mrs %0, pmccntr_el0" : "=r"(v));
	return (v);
}

/*
 * Enables the cycle counter: PMCCFILTR_EL0.NSH (bit 27), so it counts at the
 * hypervisor's level, where this kernel runs, as Fiasco's perf_cnt-arm-64.cpp
 * sets it; then PMCR_EL0.E and PMCNTENSET_EL0.C (bit 31).
 */
static void
cycles_start(void)
{
	uint64_t pmcr;

	__asm__ volatile("msr pmccfiltr_el0, %0" : : "r"(1ull << 27));
	__asm__ volatile("mrs %0, pmcr_el0" : "=r"(pmcr));
	__asm__ volatile("msr pmcr_el0, %0" : : "r"(pmcr | 1u));
	__asm__ volatile("msr pmcntenset_el0, %0" : : "r"(1ull << 31));
	__asm__ volatile("isb");
}

static void
report(const char *row, uint64_t total)
{
	put_string("sel4bench: ");
	put_string(row);
	put_string(" ");
	put_unsigned(CALLS);
	put_string(" calls ");
	put_unsigned(total);
	put_string(" cycles\n");
}

static void
yield_loop(int calls)
{
	for (int i = 0; i < calls; i++)
		seL4_Yield();
}

static void
ppcall_loop(int calls)
{
	for (int i = 0; i < calls; i++)
		(void)microkit_ppcall(SERVER_CHANNEL, microkit_msginfo_new(0, 0));
}

static void
timed(const char *row, void (*loop)(int))
{
	uint64_t start;

	loop(WARMUP);
	start = cycles();
	loop(CALLS);
	report(row, cycles() - start);
}

void
init(void)
{
	cycles_start();
	timed("yield", yield_loop);
	timed("ppcall", ppcall_loop);
	put_string("sel4bench: done\n");
}

void
notified(microkit_channel ch)
{
	(void)ch;
}

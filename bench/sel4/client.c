/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 *
 * The timing client of seL4 Microkit's guest (docs/design-bench.md, "seL4
 * Microkit's guest"). It times two loops in CPU cycles on PMCCNTR_EL0, which
 * the SDK's benchmark kernel lets user mode read and enable, and writes one
 * line per loop straight to the console UART its system file maps, since
 * that kernel prints nothing: QEMU virt's PL011 or the Raspberry Pi 4's mini
 * UART:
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
 *
 * The SDK's kernel has no reboot of its own, so on the Raspberry Pi 4, whose
 * system file maps the power-management watchdog, the client arms it as it
 * starts, with a deadline well past the run, so a client that faults or
 * hangs still resets the board; once the done line is out it rearms it to
 * reset at once, and the board boots its way back.
 * Registers are reached only through the accessors the build generates from
 * hw/svd (pl011, mini_uart and pm_wdt).
 */
#include <stdbool.h>
#include <stdint.h>

#include <microkit.h>

#include "erx/hw/mini_uart.h"
#include "erx/hw/pl011.h"
#include "erx/hw/pm_wdt.h"

#define	SERVER_CHANNEL	0
#define	CALLS		10000
#define	WARMUP		1000

/*
 * The mini UART's registers start 0x40 into the page its system file maps:
 * config/platforms/raspi4b.json places the console, /soc/serial@7e215040, at
 * 0xfe215040.
 */
#define	MINI_UART_OFFSET	0x40
/*
 * The watchdog's counts before it resets the board, in its units of 1/65536 s
 * (hw/svd/pm_wdt), whose 20-bit field holds at most about 16 s: 10 s for the
 * run, whose 22,000 calls and three lines take well under a second, and about
 * 150 us once the done line is out.
 */
#define	RUN_TICKS		(10 * 65536)
#define	RESET_TICKS		10

/*
 * Set by the Microkit tool from the system file's setvar_vaddr; a region the
 * board's system file does not map leaves its variable 0.
 */
uintptr_t pl011_base;
uintptr_t mini_uart_base;
uintptr_t pm_base;

static erx_mmio_t
device(uintptr_t base, size_t offset, size_t length)
{
	return ((erx_mmio_t){ .base = (volatile uint8_t *)(base + offset),
	    .length = length });
}

static void
put_char(char c)
{
	uint32_t word;

	if (pl011_base != 0) {
		erx_mmio_t uart = device(pl011_base, 0, ERX_PL011_BLOCK_SIZE);

		while (erx_pl011_fr_read(uart, &word) &&
		    erx_pl011_fr_txff_get(word) != 0)
			;
		(void)erx_pl011_dr_write(uart, (uint32_t)(unsigned char)c);
	} else if (mini_uart_base != 0) {
		erx_mmio_t uart = device(mini_uart_base, MINI_UART_OFFSET,
		    ERX_MINI_UART_BLOCK_SIZE);

		while (erx_mini_uart_lsr_read(uart, &word) &&
		    erx_mini_uart_lsr_tx_empty_get(word) == 0)
			;
		(void)erx_mini_uart_io_write(uart, (uint32_t)(unsigned char)c);
	}
}

/*
 * Arms the watchdog to reset the board fully after ticks, as hw/svd/pm_wdt
 * states it: WDOG's time, then RSTC with its other bits written back as read;
 * arming it again restarts the count. Returns whether it armed. A board whose
 * system file maps no watchdog (QEMU virt, where QEMU's -no-reboot or the
 * run's deadline ends the run) arms nothing.
 */
static bool
arm_watchdog(uint32_t ticks)
{
	erx_mmio_t pm = device(pm_base, 0, ERX_PM_WDT_BLOCK_SIZE);
	uint32_t word, rstc;

	return (pm_base != 0 &&
	    erx_pm_wdt_wdog_time_set(0, ticks, &word) &&
	    erx_pm_wdt_wdog_passwd_set(word, ERX_PM_WDT_WDOG_PASSWD_KEY, &word) &&
	    erx_pm_wdt_wdog_write(pm, word) &&
	    erx_pm_wdt_rstc_read(pm, &rstc) &&
	    erx_pm_wdt_rstc_wrcfg_set(rstc, ERX_PM_WDT_RSTC_WRCFG_FULL_RESET,
	    &rstc) &&
	    erx_pm_wdt_rstc_passwd_set(rstc, ERX_PM_WDT_RSTC_PASSWD_KEY, &rstc) &&
	    erx_pm_wdt_rstc_write(pm, rstc));
}

/*
 * Waits for the mini UART to send its last byte, then rearms the watchdog to
 * reset the board at once and waits for the reset.
 */
static void
reset_board(void)
{
	uint32_t word;

	if (mini_uart_base != 0) {
		erx_mmio_t uart = device(mini_uart_base, MINI_UART_OFFSET,
		    ERX_MINI_UART_BLOCK_SIZE);

		while (erx_mini_uart_lsr_read(uart, &word) &&
		    erx_mini_uart_lsr_tx_idle_get(word) == 0)
			;
	}
	if (!arm_watchdog(RESET_TICKS))
		return;
	for (;;)
		__asm__ volatile("wfi");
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
	(void)arm_watchdog(RUN_TICKS);
	cycles_start();
	timed("yield", yield_loop);
	timed("ppcall", ppcall_loop);
	put_string("sel4bench: done\n");
	reset_board();
}

void
notified(microkit_channel ch)
{
	(void)ch;
}

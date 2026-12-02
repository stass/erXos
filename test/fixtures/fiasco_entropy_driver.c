/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The root's seed at boot (docs/design-fiasco.md, "The call table"; docs/design-platforms.md,
 * "Entropy sources"), for test/host/fiasco_entropy_test.rb: liberx/backend/fiasco/entropy.c
 * over its cores, with stand-ins for the console, the counter and the end path. One
 * request a line:
 *
 *   wanted R K       whether the root reads the board with /chosen seeds of R and K bytes
 *   rule KIND        the rule (erx_entropy_rule) of a development or a release image's
 *                    handoff, or none, a rule nobody set
 *   init R K BOARD   seeds the generator from /chosen seeds of R and K bytes and what the
 *                    board gave: none, read, timed_out or unreadable, or repeated, a
 *                    read whose eight words are one stuck generator's
 *   init null        seeds it as a test root does, from no seeds at all
 *
 * A console line answers as "console TEXT", the machine's end as "seeds erased" or "seeds
 * kept", whether the seeds record holds only zeros then, and "end off" or "end reset",
 * which ends the driver, and an init that returns as "goes on".
 */

#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "erx/abi.h"
#include "liberx/backend/fiasco/console.h"
#include "liberx/backend/fiasco/log.h"
#include "liberx/backend/fiasco/service.h"

static const char *const boards[] = { "none", "read", "timed_out", "unreadable", "repeated" };
static erx_fiasco_seeds_t driver_seeds;

uint64_t
erx_fiasco_counter(void)
{
	return (UINT64_C(0x0123456789abcdef));
}

void
erx_fiasco_console_write(const char *bytes, size_t length)
{
	if (length > 0 && bytes[length - 1] == '\n')
		length--;
	printf("console %.*s\n", (int)length, bytes);
}

_Noreturn void
erx_fiasco_end(erx_fiasco_end_cause_t cause, const erx_fault_t *fault)
{
	const uint8_t *byte = (const uint8_t *)&driver_seeds;
	size_t at = 0;

	(void)fault;
	while (at < sizeof(driver_seeds) && byte[at] == 0)
		at++;
	puts(at == sizeof(driver_seeds) ? "seeds erased" : "seeds kept");
	/* A committed boot's end; how a trial boot ends is the end path's (fiasco_end_test.rb). */
	printf("end %s\n", erx_fiasco_end_how(cause, ERX_BOOT_VALUE_NORMAL) == ERX_END_OFF ? "off" : "reset");
	exit(0);
}

static int
board_of(const char *name)
{
	for (size_t board = 0; board < sizeof(boards) / sizeof(boards[0]); board++)
		if (strcmp(name, boards[board]) == 0)
			return ((int)board);
	return (-1);
}

/* Seeds of rng and kaslr bytes, each byte non-zero, as the tree's reader gives them. */
static bool
chosen_set(erx_dt_seeds_t *chosen, unsigned long long rng, unsigned long long kaslr)
{
	if (rng > ERX_DT_SEED_MAX || kaslr > ERX_DT_SEED_MAX)
		return (false);
	chosen->length[ERX_DT_SEED_RNG] = (size_t)rng;
	chosen->length[ERX_DT_SEED_KASLR] = (size_t)kaslr;
	memset(chosen->bytes, 0xa5, sizeof(chosen->bytes));
	return (true);
}

int
main(void)
{
	char request[256], word[16];
	unsigned long long rng, kaslr;
	erx_entropy_rule_t rule = 0;
	erx_dt_seeds_t chosen;
	int board;

	while (fgets(request, sizeof(request), stdin) != NULL) {
		if (sscanf(request, "wanted %llu %llu", &rng, &kaslr) == 2 && chosen_set(&chosen, rng, kaslr)) {
			printf("wanted %s\n", erx_entropy_board_wanted(&chosen) ? "yes" : "no");
		} else if (strcmp(request, "rule development\n") == 0) {
			rule = erx_entropy_rule(&(erx_boot_handoff_view_t){ .development = true });
		} else if (strcmp(request, "rule release\n") == 0) {
			rule = erx_entropy_rule(&(erx_boot_handoff_view_t){ .development = false });
		} else if (strcmp(request, "rule none\n") == 0) {
			rule = 0;
		} else if (strcmp(request, "init null\n") == 0) {
			erx_fiasco_entropy_init(NULL, rule);
			puts("goes on");
		} else if (sscanf(request, "init %llu %llu %15s", &rng, &kaslr, word) == 3 &&
		    (board = board_of(word)) >= 0 && chosen_set(&driver_seeds.chosen, rng, kaslr)) {
			/* The board's words: distinct as a working generator's, or all one word. */
			driver_seeds.board = board == ERX_BOARD_REPEATED ? ERX_BOARD_READ : (erx_board_seed_t)board;
			driver_seeds.board_read.words = ERX_RNG200_WORDS;
			for (uint32_t at = 0; at < ERX_RNG200_WORDS; at++)
				driver_seeds.board_read.data[at] = board == ERX_BOARD_REPEATED ? 0x5a5a5a5au : 0x5a5a5a5au + at;
			erx_fiasco_entropy_init(&driver_seeds, rule);
			puts("goes on");
		} else {
			return (2);
		}
	}
	return (0);
}

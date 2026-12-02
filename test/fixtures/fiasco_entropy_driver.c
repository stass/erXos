/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The root's seed at boot (docs/design-fiasco.md, "The call table"; docs/design-platforms.md,
 * "Entropy sources"), for test/host/fiasco_entropy_test.rb: liberx/backend/fiasco/entropy.c
 * over its cores, the image's kind from liberx/backend/fiasco/root_handoff.c, and stand-ins
 * for the handoff's reader, the console, the counter and the end path. One request a line:
 *
 *   wanted R K       whether the root reads the board with /chosen seeds of R and K bytes
 *   handoff KIND     reads the handoff of a development or a release image
 *   init R K BOARD   seeds the generator from /chosen seeds of R and K bytes and what the
 *                    board gave: none, read, timed_out or unreadable
 *   init null        seeds it as a test root does, from no seeds at all
 *
 * A console line answers as "console TEXT", the machine's end as "end off" or "end reset",
 * which ends the driver, and an init that returns as "goes on".
 */

#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "erx/abi.h"
#include "erx/core/boot_handoff.h"
#include "liberx/backend/fiasco/console.h"
#include "liberx/backend/fiasco/end_record.h"
#include "liberx/backend/fiasco/log.h"
#include "liberx/backend/fiasco/root_handoff.h"
#include "liberx/backend/fiasco/service.h"
#include "liberx/backend/fiasco/trace.h"

static const char *const boards[] = { "none", "read", "timed_out", "unreadable" };
static bool driver_development;
static erx_fiasco_seeds_t driver_seeds;

/* The handoff of an image of the kind the last handoff request named. */
const char *
erx_boot_handoff_accept(const uint8_t *record, size_t length, erx_boot_handoff_view_t *handoff)
{
	(void)record, (void)length;
	*handoff = (erx_boot_handoff_view_t){ .development = driver_development, .bootargs = "", .bootargs_len = 0 };
	return (NULL);
}

void
erx_fiasco_end_boot(bool development)
{
	(void)development;
}

void
erx_fiasco_trace_boot(bool on)
{
	(void)on;
}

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
	(void)fault;
	printf("end %s\n", erx_fiasco_end_how(cause) == ERX_END_OFF ? "off" : "reset");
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
	erx_boot_handoff_view_t handoff;
	erx_dt_seeds_t chosen;
	int board;

	while (fgets(request, sizeof(request), stdin) != NULL) {
		if (sscanf(request, "wanted %llu %llu", &rng, &kaslr) == 2 && chosen_set(&chosen, rng, kaslr)) {
			printf("wanted %s\n", erx_entropy_board_wanted(&chosen) ? "yes" : "no");
		} else if (sscanf(request, "handoff %15s", word) == 1 &&
		    (strcmp(word, "development") == 0 || strcmp(word, "release") == 0)) {
			driver_development = strcmp(word, "development") == 0;
			if (erx_fiasco_root_handoff(&handoff) != NULL)
				return (3);
		} else if (strcmp(request, "init null\n") == 0) {
			erx_fiasco_entropy_init(NULL);
			puts("goes on");
		} else if (sscanf(request, "init %llu %llu %15s", &rng, &kaslr, word) == 3 &&
		    (board = board_of(word)) >= 0 && chosen_set(&driver_seeds.chosen, rng, kaslr)) {
			driver_seeds.board = (erx_board_seed_t)board;
			driver_seeds.board_read.words = ERX_RNG200_WORDS;
			memset(driver_seeds.board_read.data, 0x5a, sizeof(driver_seeds.board_read.data));
			erx_fiasco_entropy_init(&driver_seeds);
			puts("goes on");
		} else {
			return (2);
		}
	}
	return (0);
}

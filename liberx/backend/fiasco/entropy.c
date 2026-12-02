/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "erx/abi.h"
#include "erx/core/rng.h"
#include "erx/core/rng_seed.h"
#include "erx/explicit_bzero.h"
#include "liberx/backend/core/entropy_line.h"
#include "liberx/backend/fiasco/console.h"
#include "liberx/backend/fiasco/entropy.h"
#include "liberx/backend/fiasco/log.h"
#include "liberx/backend/fiasco/service.h"

/*
 * The generator starts from the counter and from the seeds the firmware's device tree
 * carries in /chosen (erx_rng_seed), and, when those are short, from what the board's
 * random generator gave (erx_fiasco_rng200_read). The console line names what went in
 * (erx_entropy_line), and under any rule but ERX_ENTROPY_GOES_ON the root ends a boot
 * in which too little did (erx_entropy_short), before any domain starts.
 */
static erx_rng_t generator;

void
erx_fiasco_entropy_init(erx_fiasco_seeds_t *seeds, erx_entropy_rule_t rule)
{
	static const char refused[] = ERX_ENTROPY_REFUSED_LINE;
	const erx_rng_seeded_t seeded = erx_rng_seed(&generator, erx_fiasco_counter(), seeds == NULL ? NULL : &seeds->chosen);
	erx_board_seed_t board = seeds == NULL ? ERX_BOARD_NONE : seeds->board;
	char line[ERX_ENTROPY_LINE_MAX];

	if (board == ERX_BOARD_READ && erx_rng200_repeated(&seeds->board_read))
		board = ERX_BOARD_REPEATED;
	else if (board == ERX_BOARD_READ &&
	    !erx_rng_seed_add(&generator, seeds->board_read.data, sizeof(seeds->board_read.data)))
		board = ERX_BOARD_UNREADABLE;
	erx_fiasco_console_write(line, erx_entropy_line(line, &seeded, board));
	if (rule != ERX_ENTROPY_GOES_ON && erx_entropy_short(&seeded, board)) {
		erx_fiasco_console_write(refused, sizeof(refused) - 1);
		/* The end does not return, so the caller's erasure never runs: erase here. */
		if (seeds != NULL)
			erx_explicit_bzero(seeds, sizeof(*seeds));
		erx_explicit_bzero(&generator, sizeof(generator));
		erx_fiasco_end(ERX_FIASCO_END_UNSEEDED, NULL);
	}
}

int
erx_fiasco_entropy_read_body(uint64_t *first, uint64_t *second)
{
	uint64_t words[2];

	if (!erx_rng_read(&generator, (uint8_t *)words, sizeof(words)))
		return (ERX_ENOTSUP);
	*first = words[0];
	*second = words[1];
	return (ERX_OK);
}

int
erx_fiasco_entropy_add_body(const erx_fiasco_entropy_add_request_t *request)
{
	const uint64_t words[] = { request->word0, request->word1, request->word2, request->word3 };
	erx_rng_digest_t digest;

	if (request->len > sizeof(words))
		return (ERX_EINVAL);
	if (!erx_rng_digest(&digest, words, (size_t)request->len) || !erx_rng_mix(&generator, &digest))
		return (ERX_ENOTSUP);
	return (ERX_OK);
}

/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "erx/abi.h"
#include "erx/core/dt.h"
#include "erx/core/rng200.h"
#include "erx/core/rng_seed.h"
#include "liberx/backend/core/entropy_line.h"

/*
 * Neither accelerator has the random-number instruction, so a boot that mixed no seed
 * starts from the counter alone, and anyone who can guess its timing can guess every
 * byte: that line says so, and why when the board's generator failed. The other lines
 * name each source that went in and its length. None judges a source, so the machine
 * page's entropy quality stays unreported; a release counts only the bytes.
 */
#define LINE_COUNTER	"erx: entropy: quality: low, from the counter alone"
#define LINE_FROM	"erx: entropy: from "
#define LINE_BOARD	"the RNG200"
#define LINE_LAST	" bytes) and the counter\n"

_Static_assert(ERX_RNG200_WAIT_NS == UINT64_C(100000000), "the timed-out line says 100 ms");
_Static_assert(ERX_DT_SEED_MAX <= 9999 && ERX_RNG200_SEED_BYTES <= 9999, "a length is at most four digits");

static size_t	line_append(char *, size_t, const char *);
static size_t	line_append_decimal(char *, size_t, size_t);
static size_t	line_counter(char *, erx_board_seed_t);
static size_t	line_source(char *, size_t, const char *, size_t, size_t);
static size_t	seed_bytes(const size_t length[ERX_DT_SEEDS]);

size_t
erx_entropy_line(char line[ERX_ENTROPY_LINE_MAX], const erx_rng_seeded_t *seeded,
    erx_board_seed_t board)
{
	static const char *const names[ERX_DT_SEEDS] = ERX_DT_SEED_NAMES;
	/* The sources the line has still to name. */
	size_t used, left = board == ERX_BOARD_READ ? 1 : 0;

	for (size_t seed = 0; seed < ERX_DT_SEEDS; seed++)
		left += seeded->length[seed] != 0;
	if (left == 0)
		return (line_counter(line, board));
	used = line_append(line, 0, LINE_FROM);
	for (size_t seed = 0; seed < ERX_DT_SEEDS; seed++) {
		if (seeded->length[seed] == 0)
			continue;
		left--;
		used = line_append(line, used, "/chosen/");
		used = line_source(line, used, names[seed], seeded->length[seed], left);
	}
	if (board == ERX_BOARD_READ)
		used = line_source(line, used, LINE_BOARD, ERX_RNG200_SEED_BYTES, 0);
	return (used);
}

bool
erx_entropy_board_wanted(const erx_dt_seeds_t *chosen)
{
	return (seed_bytes(chosen->length) < ERX_ENTROPY_SEED_MIN);
}

bool
erx_entropy_short(const erx_rng_seeded_t *seeded, erx_board_seed_t board)
{
	const size_t board_bytes = board == ERX_BOARD_READ ? ERX_RNG200_SEED_BYTES : 0;

	return (seed_bytes(seeded->length) + board_bytes < ERX_ENTROPY_SEED_MIN);
}

erx_entropy_rule_t
erx_entropy_rule(bool development, uint32_t boot_value)
{
	if (development)
		return (ERX_ENTROPY_GOES_ON);
	return (boot_value == ERX_BOOT_VALUE_TRIAL ? ERX_ENTROPY_REFUSED_RESET : ERX_ENTROPY_REFUSED_OFF);
}

/* The bytes of the seeds together; each is at most ERX_DT_SEED_MAX, so the sum cannot wrap. */
static size_t
seed_bytes(const size_t length[ERX_DT_SEEDS])
{
	size_t bytes = 0;

	for (size_t seed = 0; seed < ERX_DT_SEEDS; seed++)
		bytes += length[seed];
	return (bytes);
}

/* One source's name and length, then the next source's separator, or with none left the line's end. */
static size_t
line_source(char *line, size_t used, const char *name, size_t bytes, size_t left)
{
	used = line_append(line, used, name);
	used = line_append(line, used, " (");
	used = line_append_decimal(line, used, bytes);
	return (line_append(line, used, left == 0 ? LINE_LAST : " bytes), "));
}

/* The line of a boot in which nothing but the counter went in, and why the board gave nothing. */
static size_t
line_counter(char *line, erx_board_seed_t board)
{
	switch (board) {
	case ERX_BOARD_TIMED_OUT:
		return (line_append(line, 0, LINE_COUNTER ", since " LINE_BOARD " gave too few words within 100 ms\n"));
	case ERX_BOARD_UNREADABLE:
		return (line_append(line, 0, LINE_COUNTER ", since " LINE_BOARD " could not be read\n"));
	case ERX_BOARD_REPEATED:
		return (line_append(line, 0, LINE_COUNTER ", since " LINE_BOARD "'s words repeated\n"));
	case ERX_BOARD_NONE:
	case ERX_BOARD_READ:	/* its words went in, so the line names them instead */
		break;
	}
	return (line_append(line, 0, LINE_COUNTER "\n"));
}

/* Appends text to the line's used bytes, as much as fits, and returns the bytes used. */
static size_t
line_append(char *line, size_t used, const char *text)
{
	while (*text != '\0' && used < ERX_ENTROPY_LINE_MAX)
		line[used++] = *text++;
	return (used);
}

static size_t
line_append_decimal(char *line, size_t used, size_t value)
{
	char digits[4];
	size_t count = 0;

	do {
		digits[count++] = (char)('0' + value % 10);
		value /= 10;
	} while (value != 0 && count < sizeof(digits));
	while (count > 0 && used < ERX_ENTROPY_LINE_MAX)
		line[used++] = digits[--count];
	return (used);
}

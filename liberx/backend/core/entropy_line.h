/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

#ifndef ERX_BACKEND_ENTROPY_LINE_H
#define ERX_BACKEND_ENTROPY_LINE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "erx/core/dt.h"
#include "erx/core/rng_seed.h"

/*
 * The root's decisions on its generator's seed and its banner line of what went in
 * (docs/design-fiasco.md, "The call table" and "The Raspberry Pi 4";
 * docs/design-platforms.md, "Entropy sources"): pure functions of what went in, so the
 * host tests judge every case. The line names each source and its length, never its bytes.
 */

/*
 * The bytes from sources other than the counter that a release runs on at the least,
 * and that /chosen's seeds must hold together for the root to leave the board's
 * generator unread.
 */
#define ERX_ENTROPY_SEED_MIN	32

/* What a release's root prints after the entropy line as it refuses a short seed. */
#define ERX_ENTROPY_REFUSED_LINE	"erx: entropy: refused: a release does not run without a seed\n"

/* What the board's random generator gave (erx_entropy_board_wanted). */
typedef enum erx_board_seed {
	/*
	 * Not read: /chosen's seeds held enough, the manifest gives the system domain no
	 * generator, or the tree has no enabled generator at its row's path.
	 */
	ERX_BOARD_NONE,
	/* Its ERX_RNG200_SEED_BYTES went in. */
	ERX_BOARD_READ,
	/* It gave fewer words than that within its wait. */
	ERX_BOARD_TIMED_OUT,
	/*
	 * Its node names a malformed window or one other than its row's
	 * (erx_dt_registers), it is stopped with CTRL bits the root cannot write back, or
	 * its bytes could not be mixed.
	 */
	ERX_BOARD_UNREADABLE,
	/*
	 * Its words came in, but one equals the word before it (erx_rng200_repeated), so the
	 * root mixed none in (erx_fiasco_entropy_init).
	 */
	ERX_BOARD_REPEATED
} erx_board_seed_t;

/* The longest line, its newline included. */
#define ERX_ENTROPY_LINE_MAX	160

/*
 * Writes the line for the seeds seeded mixed and the board's words when board is
 * ERX_BOARD_READ, or, when nothing went in, for why the board gave nothing;
 * newline-terminated, not NUL-terminated. Returns its bytes.
 */
size_t	erx_entropy_line(char line[ERX_ENTROPY_LINE_MAX], const erx_rng_seeded_t *seeded,
	    erx_board_seed_t board);
/* Whether the root reads the board's generator: chosen's seeds hold fewer than ERX_ENTROPY_SEED_MIN bytes together. */
bool	erx_entropy_board_wanted(const erx_dt_seeds_t *chosen);
/*
 * Whether the seed is short: the seeds seeded mixed and the board's words when board
 * is ERX_BOARD_READ, the bytes the line names, are fewer than ERX_ENTROPY_SEED_MIN.
 */
bool	erx_entropy_short(const erx_rng_seeded_t *seeded, erx_board_seed_t board);

/*
 * What a short seed does to the boot, from the image's handoff (erx_entropy_rule). No
 * rule is zero, so a rule nobody set refuses as a release's does.
 */
typedef enum erx_entropy_rule {
	/* A release image's boot that is not a trial: a short seed ends it off. */
	ERX_ENTROPY_REFUSED_OFF = 1,
	/*
	 * A release image's trial boot: a short seed ends it by reset, as every other
	 * refused boot ends, so that the committed slot boots.
	 */
	ERX_ENTROPY_REFUSED_RESET,
	/* A development image: any seed goes on. */
	ERX_ENTROPY_GOES_ON
} erx_entropy_rule_t;

/*
 * The rule of an image whose handoff says whether it is a development build and gives
 * the boot value bootstrap derived (ERX_BOOT_VALUE_*); a value other than a trial's,
 * unknown included, ends a release off.
 */
erx_entropy_rule_t	erx_entropy_rule(bool development, uint32_t boot_value);

#endif /* ERX_BACKEND_ENTROPY_LINE_H */

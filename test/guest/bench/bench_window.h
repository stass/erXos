/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * A sustained cell's window accounting (docs/design-bench.md, "A sustained cell"): what a
 * recording spinner keeps of one window from its gaps, the ticks between two of its reads
 * of the counter. A pure function of the gaps and the plan, built for the host and tested
 * there by test/host/bench_periodic_test.rb.
 */

#ifndef ERX_BENCH_WINDOW_H
#define ERX_BENCH_WINDOW_H

#include <stdbool.h>
#include <stdint.h>

typedef struct {
	uint64_t iterations;	/* passes of the spinner's loop */
	uint64_t longest;	/* its longest gap, in ticks */
	uint64_t lost;		/* its lost turns: gaps longer than half the configured slice */
	uint64_t waited;	/* the ticks its lost turns took */
} erx_bench_window_t;

/* Half of a slice of slice_us microseconds, in ticks of a counter at hz: a longer gap is a lost turn. */
uint64_t	erx_bench_window_lost_after(uint64_t hz, uint64_t slice_us);
/*
 * Adds the gap from read last to read now to the window [start, end) whose end now has not
 * yet passed, or the first read past it. The read is a pass of the window when it fell in
 * the window or its gap began there: a gap from before the window to past its end is no pass.
 */
void	erx_bench_window_read(erx_bench_window_t *window, uint64_t start, uint64_t end, uint64_t last,
    uint64_t now, uint64_t lost_after);
/* A window no read fell in: one gap of its whole length, length ticks, with no pass. */
erx_bench_window_t	erx_bench_window_empty(uint64_t length, uint64_t lost_after);

/*
 * A rate cell's plan (docs/design-bench.md, "The construction: a rate cell"): its first window begins at
 * first, the warm-up's end, and windows windows of length ticks each follow, so window k
 * is the same span of the counter for every copy.
 */
typedef struct {
	uint64_t first;
	uint64_t length;
	uint32_t windows;
} erx_bench_rate_plan_t;

/*
 * Counts a pass whose last read of the counter was now in counts, one per window: in the
 * window that read falls in, so a pass that crosses a window's end counts once, in the
 * window where it ended, and a pass ending in the warm-up counts nowhere. False at the
 * first read past the plan's end, which counts nothing and ends the copy's passes.
 */
bool	erx_bench_rate_pass(const erx_bench_rate_plan_t *plan, uint64_t *counts, uint64_t now);

#endif /* ERX_BENCH_WINDOW_H */

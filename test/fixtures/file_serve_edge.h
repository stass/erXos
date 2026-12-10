/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

#ifndef FILE_SERVE_EDGE_H
#define FILE_SERVE_EDGE_H

/*
 * The edge of the serving core shared by its fuzz targets
 * (tools/fuzz/file_serve_fuzz.c, an owner's tables, and
 * tools/fuzz/file_serving_core_fuzz.c, the serving core's step): a client
 * domain's record lane on memory the harness owns, the edge of reply/2, the
 * ledger of the words an owner handed in, the port's input task, and the end
 * of a run.  A broken rule aborts, which is how a fuzz target fails.
 */

#include <stdbool.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#include <erx/file_core.h>
#include <erx/file_lane.h>

#include "erx_file_core_impl.h"

#define	EDGE_POS	ERX_FILE_LANE_POSITIONS
#define	EDGE_SLOT	ERX_PROG_DATA_SLOT_BYTES
#define	EDGE_CELLS_BYTES ((size_t)EDGE_POS * sizeof(erx_file_cell_t))
#define	EDGE_SLOTS_BYTES ((size_t)EDGE_POS * EDGE_SLOT)

/* aligned_alloc takes a multiple of its alignment, and rounding up would leave slack ASan does not watch. */
_Static_assert(EDGE_CELLS_BYTES % 4096 == 0 && EDGE_SLOTS_BYTES % 4096 == 0, "an end's areas are whole pages");

#define	EDGE_REQUIRE(cond) do { if (!(cond)) abort(); } while (0)

/*
 * A client domain's lane: each end's cells and slots (index 0 the client's,
 * 1 the server's), the client's end, the label the core gave the server's
 * end, the domain, the label of the lane while its end is not yet taken by
 * the runtime, and each entry's record as sent, with the record's checked
 * copy, which its reply is read against.
 *
 * Each end's cells and each end's slots are an allocation of their own,
 * page-aligned as a mapping is, made at the lane's first edge_lane_up and kept
 * for the process (lanes are static), so that a step reading or writing past one end's area
 * is a heap overflow AddressSanitizer reports rather than a touch of the
 * other end's.
 */
typedef struct edge_lane {
	erx_file_cell_t			*cells[2];
	uint8_t				*slots[2];
	_Alignas(16) uint8_t		cmem[4096], smem[4096];
	erx_file_lane_client_t		*client;
	uint64_t			label, domain, ending;
	erx_file_record_t		rec[EDGE_POS];
	uint8_t				rcopy[EDGE_POS][ERX_FILE_COPY_MAX];
} edge_lane_t;

/*
 * Lane l made again for domain and taken up by core: false when every lane
 * index is live or ended, or a label retired, the harness's limit and not the
 * core's fault.
 */
static inline bool
edge_lane_up(erx_file_core_t *core, edge_lane_t *l, uint64_t domain)
{
	erx_file_area_t c, s;

	for (int end = 0; end < 2; end++) {
		if (l->cells[end] == NULL) {
			l->cells[end] = aligned_alloc(4096, EDGE_CELLS_BYTES);
			l->slots[end] = aligned_alloc(4096, EDGE_SLOTS_BYTES);
			EDGE_REQUIRE(l->cells[end] != NULL && l->slots[end] != NULL);
		}
		memset(l->cells[end], 0, EDGE_CELLS_BYTES);
	}
	c = (erx_file_area_t){ .cells = l->cells[0], .slots = l->slots[0], .nslots = EDGE_POS };
	s = (erx_file_area_t){ .cells = l->cells[1], .slots = l->slots[1], .nslots = EDGE_POS };
	l->domain = domain;
	l->client = erx_file_lane_client_init(l->cmem, &c, &s);
	EDGE_REQUIRE(l->client != NULL);
	return (erx_file_lane_up(core, erx_file_lane_server_init(l->smem, &s, &c), domain, &l->label));
}

/* Every page of a spare list back to the domain, each wholly zero: how many. */
static inline uint32_t
edge_spare_back(erx_file_spare_t spare)
{
	static const uint8_t zero[ERX_FILE_RESERVE_PAGE];
	uint32_t n = 0;
	void *page;

	for (; (page = erx_file_reserve_next(&spare)) != NULL; n++) {
		EDGE_REQUIRE(memcmp(page, zero, sizeof(zero)) == 0);
		free(page);
	}
	return (n);
}

/* n pages from the domain into the core's reserve, as the edge gives them after a short answer. */
static inline void
edge_reserve_give(erx_file_core_t *core, uint32_t n)
{
	for (uint32_t k = 0; k < n; k++) {
		void *page = aligned_alloc(ERX_FILE_RESERVE_PAGE, ERX_FILE_RESERVE_PAGE);

		EDGE_REQUIRE(page != NULL);
		erx_file_give(core, page);
	}
}

/*
 * The edge of reply/2 for owner, whose share is share bytes: the step with
 * offer of, and after a short answer, which answered every place none and
 * asked at most a share's worth of cells' pages, the pages it lacks and the
 * same step again, which is never short.  slot holds the reply's tail, its
 * first slot_len bytes.  answered(of, short_step, ok) reads each place of the
 * offer the step answered, once for the short step and once for the last,
 * ok saying whether that step took the reply.
 */
static inline erx_file_effects_t
edge_reply(erx_file_core_t *core, uint32_t owner, uint64_t share, const erx_file_carry_t *c, const void *h, size_t len,
    const void *slot, size_t slot_len, erx_file_given_t *word, erx_file_offer_t *of, erx_file_reply_t *out,
    void (*answered)(const erx_file_offer_t *, bool, bool))
{
	static uint8_t copy[ERX_FILE_COPY_MAX];
	erx_file_effects_t done;

	done = erx_file_serve_reply(core, owner, c->tag, c->op, h, len, slot, slot_len, word, of, out, copy);
	if (done.lack != 0) {
		EDGE_REQUIRE(!done.ok && done.lack <= (share / ERX_FILE_FILL_CELL + 9) / 10);
		EDGE_REQUIRE(word == NULL || word->back.kind == ERX_FILE_BACK_NONE);
		answered(of, true, false);
		edge_reserve_give(core, done.lack);
		done = erx_file_serve_reply(core, owner, c->tag, c->op, h, len, slot, slot_len, word, of, out, copy);
		EDGE_REQUIRE(done.lack == 0);
	}
	(void)edge_spare_back(done.spare);
	answered(of, false, done.ok);
	return (done);
}

/*
 * The words an owner handed in, numbered from 1: each is held by a row of the
 * core until it comes back, exactly once.  A target keeps what each word
 * stands for in its own table, indexed by the same number.
 */
#define	EDGE_WORDS	8192

typedef enum edge_word_state {
	EDGE_WORD_UNUSED,
	EDGE_WORD_HELD,
	EDGE_WORD_BACK
} edge_word_state_t;

typedef struct edge_ledger {
	uint64_t		n;		/* the last word handed in */
	edge_word_state_t	state[EDGE_WORDS];
} edge_ledger_t;

static inline void
edge_ledger_start(edge_ledger_t *l)
{
	memset(l, 0, sizeof(*l));
}

static inline uint64_t
edge_words_left(const edge_ledger_t *l)
{
	return (EDGE_WORDS - 1 - l->n);
}

static inline uint64_t
edge_word_new(edge_ledger_t *l)
{
	EDGE_REQUIRE(edge_words_left(l) > 0);
	l->state[++l->n] = EDGE_WORD_HELD;
	return (l->n);
}

static inline bool
edge_word_held(const edge_ledger_t *l, uint64_t w)
{
	return (w > 0 && w <= l->n && l->state[w] == EDGE_WORD_HELD);
}

/* Word w comes back: it must be held, so no word comes back twice. */
static inline void
edge_word_back(edge_ledger_t *l, uint64_t w)
{
	EDGE_REQUIRE(edge_word_held(l, w));
	l->state[w] = EDGE_WORD_BACK;
}

/* Lane l goes down: its end is the runtime's to take (edge_drain). */
static inline bool
edge_lane_down(erx_file_core_t *core, edge_lane_t *l)
{
	erx_file_effects_t fx = erx_file_lane_down(core, l->label);

	EDGE_REQUIRE(fx.ok);
	l->ending = l->label;
	return (fx.port);
}

/*
 * The port's input task, run only at a trigger: whatever a step queued it
 * triggered, so nothing is left queued.  A lane's end names a lane that went
 * down, for no owner, and only then may the harness reuse its memory; every
 * other message goes to carried.
 */
static inline void
edge_drain(erx_file_core_t *core, bool *triggered, edge_lane_t *lanes,
    uint32_t nlanes, void (*carried)(const erx_file_carry_t *))
{
	static erx_file_message_t m;

	while (*triggered && erx_file_next(core, &m)) {
		uint32_t i = 0;

		if (m.carry.end != ERX_FILE_END_CALLER) {
			carried(&m.carry);
			continue;
		}
		while (i < nlanes && (lanes[i].ending == 0 ||
		    lanes[i].ending != m.carry.caller))
			i++;
		EDGE_REQUIRE(i < nlanes && m.carry.nwords == 0 &&
		    m.carry.owner == ERX_FILE_OWNER_NONE);
		lanes[i].ending = 0;
	}
	*triggered = false;
	EDGE_REQUIRE(core->queue_head == QUEUE_NONE);
}

/*
 * Every live node row's values let go, in one step that leaves by the core's
 * one exit: whether to trigger the port.
 */
static inline bool
edge_rows_empty(erx_file_core_t *core)
{
	for (uint32_t n = 0; n < core->node_fresh; n++)
		if (core->node[n].row.state == ROW_LIVE)
			erx_file_node_empty(core, (node_name_t){ n,
			    core->node[n].row.generation });
	return (erx_file_leave(core, (done_t){ .ok = true }).port);
}

/* Whether the core holds no grant or node row and queues nothing. */
static inline bool
edge_holds_nothing(const erx_file_core_t *core)
{
	for (uint32_t g = 0; g < core->grants; g++)
		if (core->grant[g].row.state != ROW_FREE || core->grant[g].used != 0)
			return (false);
	for (uint32_t n = 0; n < core->node_fresh; n++)
		if (core->node[n].row.state != ROW_FREE && core->node[n].row.state != ROW_RETIRED)
			return (false);
	return (core->queue_head == ROW_NONE);
}

/*
 * The end of a run, once everything has ended: every word came back once,
 * the core holds nothing, and the reserve's pages go back to the domain with
 * the core's memory.
 */
static inline void
edge_end(erx_file_core_t *core, const edge_ledger_t *l, void *mem)
{
	for (uint64_t w = 1; w <= l->n; w++)
		EDGE_REQUIRE(l->state[w] == EDGE_WORD_BACK);
	EDGE_REQUIRE(edge_holds_nothing(core));
	(void)edge_spare_back(erx_file_reserve_end(&core->reserve));
	free(mem);
}

#endif /* !FILE_SERVE_EDGE_H */

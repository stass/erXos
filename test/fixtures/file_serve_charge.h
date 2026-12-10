/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

#ifndef FILE_SERVE_CHARGE_H
#define FILE_SERVE_CHARGE_H

/*
 * An owner's charge counted again from what it holds, for the serving core's
 * host driver (test/fixtures/file_serve_driver.c) and its fuzz target
 * (tools/fuzz/file_serve_fuzz.c): each of its node rows not yet freed, a
 * cell and its price; each name a cell; each page, filled or dropped and its
 * word not yet taken, a cell and its bytes (docs/design-file-requests.md,
 * "The owner's share").
 */

#include <stdint.h>

#include <erx/file_core.h>

#include "erx_file_core_impl.h"

static inline uint64_t
tree_count(const erx_avl_t *root)
{
	uint64_t n = 0;

	for (const erx_avl_t *at = erx_avl_first(root); at != NULL; at = erx_avl_next(at))
		n++;
	return (n);
}

static inline uint64_t
owner_recount(const erx_file_core_t *c, const owner_t *o)
{
	const uint64_t page = ERX_FILE_FILL_CELL + ERX_FILE_FILL_PAGE;
	uint64_t sum = 0;

	for (uint32_t n = 0; n < c->node_fresh; n++) {
		const node_row_t *nr = &c->node[n];

		if (nr->owner != o->id || nr->row.state == ROW_FREE || nr->row.state == ROW_RETIRED)
			continue;
		sum += ERX_FILE_FILL_CELL + o->price + tree_count(nr->names) * ERX_FILE_FILL_CELL +
		    tree_count(nr->pages) * page;
	}
	for (const page_record_t *p = o->drop_head; p != NULL; p = p->next)
		sum += page;
	return (sum);
}

/* What of o's charge is leaving, counted again: its rows not free and no longer live, and its dropped pages. */
static inline uint64_t
owner_leaving_recount(const erx_file_core_t *c, const owner_t *o)
{
	uint64_t sum = 0;

	for (uint32_t n = 0; n < c->node_fresh; n++) {
		const node_row_t *nr = &c->node[n];

		if (nr->owner == o->id && nr->row.state != ROW_FREE && nr->row.state != ROW_RETIRED &&
		    nr->row.state != ROW_LIVE)
			sum += ERX_FILE_FILL_CELL + o->price;
	}
	for (const page_record_t *p = o->drop_head; p != NULL; p = p->next)
		sum += ERX_FILE_FILL_CELL + ERX_FILE_FILL_PAGE;
	return (sum);
}

/* Whether o's charge and what of it is leaving are their recounts, and the charge is within its share. */
static inline bool
owner_charge_holds(const erx_file_core_t *c, const owner_t *o)
{
	return (o->charged == owner_recount(c, o) && o->leaving == owner_leaving_recount(c, o) &&
	    o->charged <= o->share);
}

#endif /* !FILE_SERVE_CHARGE_H */

/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The file core's reserve and its cell sets (include/erx/file_reserve.h).
 * Every list here, of free pages, cut pages and free cells, is linked
 * through the first word of what it holds, so the module needs no memory
 * of its own.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <strings.h>

#include "erx/file_reserve.h"

static void
push(void **list, void *item)
{
	*(void **)item = *list;
	*list = item;
}

static void *
pop(void **list)
{
	void *item = *list;

	*list = *(void **)item;
	return item;
}

void
erx_file_reserve_init(erx_file_reserve_t *r, uint64_t keep)
{
	*r = (erx_file_reserve_t){ .keep = keep };
}

bool
erx_file_reserve_covers(const erx_file_reserve_t *r, uint64_t pages, uint32_t *lack)
{
	if (pages <= r->count)
		return true;
	*lack = pages - r->count > UINT32_MAX ? UINT32_MAX :
	    (uint32_t)(pages - r->count);
	return false;
}

void *
erx_file_reserve_take(erx_file_reserve_t *r)
{
	r->count--;
	return pop(&r->pages);
}

void
erx_file_reserve_give(erx_file_reserve_t *r, void *page)
{
	push(&r->pages, page);
	r->count++;
}

void *
erx_file_reserve_spare(erx_file_reserve_t *r)
{
	void *spare = NULL, *page;

	while (r->count > r->keep) {
		/* A page leaves with nothing of what it held. */
		page = erx_file_reserve_take(r);
		bzero(page, ERX_FILE_RESERVE_PAGE);
		push(&spare, page);
	}
	return spare;
}

void *
erx_file_reserve_next(void **spare)
{
	void *page;

	if (*spare == NULL)
		return NULL;
	page = pop(spare);
	*(void **)page = NULL;
	return page;
}

void
erx_cells_init(erx_cells_t *c, size_t size)
{
	*c = (erx_cells_t){ .size = (uint32_t)size,
	    .per_page = (uint32_t)ERX_CELLS_PER_PAGE(size) };
}

uint64_t
erx_cells_pages(const erx_cells_t *c, uint64_t n)
{
	return n <= c->nfree ? 0 : (n - c->nfree + c->per_page - 1) / c->per_page;
}

void *
erx_cells_take(erx_cells_t *c, erx_file_reserve_t *r)
{
	uint8_t *page;
	uint32_t i;

	if (c->nfree == 0) {
		page = erx_file_reserve_take(r);
		push(&c->pages, page);
		for (i = 0; i < c->per_page; i++)
			push(&c->free, page + ERX_CELLS_HEAD + (size_t)i * c->size);
		c->nfree = c->per_page;
	}
	c->nfree--;
	return pop(&c->free);
}

void
erx_cells_free(erx_cells_t *c, void *cell)
{
	push(&c->free, cell);
	c->nfree++;
}

void
erx_cells_end(erx_cells_t *c, erx_file_reserve_t *r)
{
	while (c->pages != NULL)
		erx_file_reserve_give(r, pop(&c->pages));
	erx_cells_init(c, c->size);
}

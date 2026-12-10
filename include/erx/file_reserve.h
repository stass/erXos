/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

#ifndef ERX_FILE_RESERVE_H
#define ERX_FILE_RESERVE_H

/*
 * The file core's pages and the cells cut from them (liberx/erx_file_reserve.c;
 * docs/design-file-requests.md, "The file core", "Pages, cells and ordered
 * lookups are one module each").
 *
 * A reserve is free pages, linked through their first word, their count
 * and the keep, the most pages it holds once a step is done.  A step first
 * asks erx_file_reserve_covers whether the reserve holds every page it will
 * take, answers short with what it lacks if not, and only then takes; so
 * erx_file_reserve_take finds the reserve empty only through a fault of
 * its caller's count, and then answers NULL.  Freed pages go back with
 * erx_file_reserve_give, and erx_file_reserve_spare takes out every page
 * past the keep, zeroed, as a spare list for the caller to hand back to the
 * domain; erx_file_reserve_end takes out every page.  A spare list's pages
 * are an incomplete type: the list is read only by erx_file_reserve_next,
 * which clears each page's link word, so a page leaves wholly zero.
 *
 * A cell set is a holder's cells of one size: its free cells, the pages
 * it cut and how many cells fit a page.  It cuts a reserve page into cells
 * when it has no free one, keeps every page it cut until its holder ends
 * it, and then gives them all back to the reserve.
 *
 * The core owns its one reserve; each holder (/tmp's tree, each owner the
 * core serves) owns its cell sets and counts its own charges.  The module
 * counts none, makes no kernel call and reads no global state.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

/* The size of a page the reserve holds; a page is aligned to its size. */
#define ERX_FILE_RESERVE_PAGE	4096u
/* A page cut into cells starts with the link to the set's next cut page. */
#define ERX_CELLS_HEAD		16u
/* How many cells of size bytes fit one page. */
#define ERX_CELLS_PER_PAGE(size)	((ERX_FILE_RESERVE_PAGE - ERX_CELLS_HEAD) / (size))

typedef struct erx_file_reserve {
	void		*pages;		/* free pages, linked through their first word */
	uint64_t	 count;
	uint64_t	 keep;
} erx_file_reserve_t;

/*
 * Pages taken out of a reserve, linked through their first word; its pages
 * are an incomplete type, so only erx_file_reserve_next reads the list.
 */
typedef struct erx_file_spare {
	struct erx_file_spare_page	*first;
} erx_file_spare_t;

typedef struct erx_cells {
	void		*free;		/* free cells, linked through their first word */
	void		*pages;		/* the pages cut, linked the same way */
	uint64_t	 nfree;
	uint32_t	 size, per_page;
} erx_cells_t;

/* An empty reserve that keeps up to keep pages. */
void		 erx_file_reserve_init(erx_file_reserve_t *, uint64_t keep);

/*
 * Whether the reserve holds pages pages; if not, *lack is how many it
 * lacks, at most UINT32_MAX.
 */
bool		 erx_file_reserve_covers(const erx_file_reserve_t *, uint64_t pages,
		    uint32_t *lack);

/*
 * A page the step's erx_file_reserve_covers made sure of; NULL, with the
 * reserve unchanged, when it is empty, which only a wrong count reaches.
 */
void		*erx_file_reserve_take(erx_file_reserve_t *);

/* One page of ERX_FILE_RESERVE_PAGE bytes into the reserve. */
void		 erx_file_reserve_give(erx_file_reserve_t *, void *page);

/* Every page past the keep, out of the reserve and zeroed; an empty list when there is none. */
erx_file_spare_t	 erx_file_reserve_spare(erx_file_reserve_t *);

/* Every page of the reserve, zeroed, at its holder's end; the reserve keeps none from then. */
erx_file_spare_t	 erx_file_reserve_end(erx_file_reserve_t *);

/* The next page of a spare list, wholly zero, link word included; NULL
 * at the list's end. */
void		*erx_file_reserve_next(erx_file_spare_t *);

/* An empty cell set of cells of size bytes; false, with nothing written,
 * unless size is a multiple of 16 from 16 that fits a page after its head. */
bool		 erx_cells_init(erx_cells_t *, size_t size);

/* The reserve pages the set must cut to hand out n more cells. */
uint64_t	 erx_cells_pages(const erx_cells_t *, uint64_t n);

/* A free cell, cutting a page of r into cells when the set has none;
 * the step's count made sure r holds it, and NULL when r is empty. */
void		*erx_cells_take(erx_cells_t *, erx_file_reserve_t *r);

/* A cell back among the set's free ones, for whatever is made next. */
void		 erx_cells_free(erx_cells_t *, void *cell);

/* Every page the set cut back to r; the set is empty again, of the same
 * size. */
void		 erx_cells_end(erx_cells_t *, erx_file_reserve_t *r);

#endif /* ERX_FILE_RESERVE_H */

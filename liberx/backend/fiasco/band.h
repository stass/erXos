/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

#ifndef ERX_FIASCO_BAND_H
#define ERX_FIASCO_BAND_H

#include <stdint.h>

#include "erx/abi.h"
#include "erx/core/seat.h"
#include "liberx/backend/fiasco/generated/wire.h"

/*
 * The bands of the Fiasco backend (docs/design-fiasco.md, "Bands"). A band is an erx_band_t:
 * one of the ABI's three, the bands a domain may run at, or one of the root task's own two,
 * which no manifest names and which only the backend's own code writes. A band is a range of
 * levels, a base and a ceiling, each a Fiasco priority; every thread of a task starts at its
 * band's base. erx_fiasco_band_levels is the one table of the levels and the bands, which
 * every thread start reads, the root service's and the watchdog's included, and no priority
 * leaves the backend. Band 0 is no band: a zeroed row's, with no level.
 */
#define ERX_FIASCO_BAND_NONE		UINT32_C(0)
#define ERX_FIASCO_BAND_ROOT		UINT32_C(4)	/* the root service and the system domain's threads */
#define ERX_FIASCO_BAND_WATCHDOG	UINT32_C(5)	/* the root's watchdog, which takes no lock */

/* A band's two levels, Fiasco priorities: where its threads start and the most they run at. */
typedef struct erx_fiasco_band_levels {
	uint32_t	base;
	uint32_t	ceiling;
} erx_fiasco_band_levels_t;

/*
 * What every task row keeps of its bands: its domain row, the task its domain's
 * domain_space_create made, or the root's own row, and its own threads' band.
 */
typedef struct erx_fiasco_task_band {
	uint32_t	domain;		/* its domain row's task index */
	erx_band_t	band;		/* its threads' */
} erx_fiasco_task_band_t;

/*
 * What only a domain row holds: the band of every space made below the domain, its grant's
 * slice, which is the quantum of every thread of every task that names the row, and its
 * effective grant's run, whose cpuset is the domain's CPU set. A sub-space's row holds none,
 * and a task's is read only through its row's domain (erx_fiasco_task_domain), so no thread
 * takes a set, a seat or a quantum from a row that is not its domain's.
 */
typedef struct erx_fiasco_domain_band {
	erx_band_t	space_band;	/* its sub-spaces' */
	uint32_t	slice_us;	/* in ERX_SLICE_MIN_US..ERX_SLICE_MAX_US */
	erx_seat_run_t	run;		/* where its threads sit (erx/core/seat.h) */
} erx_fiasco_domain_band_t;

/* The levels of a band a row holds: an erx_band_t member or one of the root's own. */
erx_fiasco_band_levels_t	erx_fiasco_band_levels(erx_band_t band);

/*
 * The domain row a domain_space_create request asks for, checked before anything is made:
 * the request's band, and its sub-space band, slice and run, the run from its CPU set,
 * capacity_first and rate. A band outside erx_band_t's members, a slice outside
 * ERX_SLICE_MIN_US..ERX_SLICE_MAX_US, or an empty CPU set is ERX_EINVAL, and *row and
 * *domain are left as they were. A domain row names itself, so its domain, the new task's
 * index, is written by the fill that picks the index.
 */
int	erx_fiasco_band_domain(const erx_fiasco_domain_space_create_view_t *request, erx_fiasco_task_band_t *row,
	    erx_fiasco_domain_band_t *domain);

/*
 * The bands of any other space, made by a task whose domain row, at task index
 * creator_domain, holds `domain`: it names that domain row and runs at the row's sub-space
 * band, never at its creator's own band.
 */
erx_fiasco_task_band_t	erx_fiasco_band_inherit(const erx_fiasco_domain_band_t *domain, uint32_t creator_domain);

#endif /* ERX_FIASCO_BAND_H */

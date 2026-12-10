/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

#ifndef ERX_FILE_CORE_IMPL_H
#define ERX_FILE_CORE_IMPL_H

/*
 * The file core's records, for liberx/erx_file_core.c and its host test
 * driver alone, which compares a core's state before and after a step.
 * Every value lies in the core's one block, so a byte copy of the block is
 * a snapshot of the core.
 */

#include <erx/file_core.h>

/*
 * A request slot's state (docs/design-file-requests.md, "A request slot's
 * states"): number is the sequence number of its last record.
 */
typedef enum slot_state {
	SLOT_NONE,	/* no record yet: number is 0 */
	SLOT_WAITING,	/* the record number is in flight at entry */
	SLOT_KEPT	/* answered: the gate's reply to number is kept in head */
} slot_state_t;

typedef struct slot {
	uint32_t	number;
	uint8_t		state;
	uint16_t	size;
	uint32_t	entry;
	uint64_t	head[ERX_FILE_REPLY_HEAD_MAX / 8];
} slot_t;

typedef enum image_state {
	IMAGE_FREE,	/* the index may be given out */
	IMAGE_LIVE,	/* the label's generation names an image */
	IMAGE_ENDED,	/* its image ended; detached records still name the index */
	IMAGE_RETIRED	/* its generation reached the label's end */
} image_state_t;

typedef struct image {
	uint64_t	generation;
	uint8_t		state;
	uint32_t	detached;
	erx_file_area_t	area;
	slot_t		slot[ERX_PROG_DATA_SLOTS_MAX];
} image_t;

/*
 * A record in flight (docs/design-file-requests.md, "Waiting"): its owner,
 * its destination, an image's request slot and the record's number, which it
 * loses at the image's end, and the record as decoded, kept with its spans
 * and without its copies, to hold the owner's reply to.  A free entry is on
 * the free list through next.
 */
typedef struct flight {
	uint64_t		generation;
	bool			live;
	bool			attached;
	uint32_t		owner;
	uint32_t		image;
	uint8_t			slot;
	uint32_t		next;
	erx_file_record_t	record;
} flight_t;

#define	FLIGHT_NONE	UINT32_MAX

struct erx_file_core {
	uint32_t	images;
	uint32_t	flights;
	uint64_t	generation_end;
	uint64_t	dropped;
	uint32_t	free_flight;
	image_t		*image;
	flight_t	*flight;
};

#endif /* !ERX_FILE_CORE_IMPL_H */

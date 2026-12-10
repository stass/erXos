/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

#ifndef ERX_FILE_LANE_IMPL_H
#define ERX_FILE_LANE_IMPL_H

/*
 * A record lane's two ends, for liberx/erx_file_lane.c and its host test
 * driver alone, which explores every state of a position.  Each position is
 * a small state machine (docs/design-file-requests.md, "A generation never
 * wraps"): the client's entry is free, sent, cancelled or retired, and the
 * serving core's position idle or taken; replied is idle again at the
 * generation it answered.
 */

#include <erx/file_lane.h>

typedef enum entry_state {
	ENTRY_FREE,		/* generation is the last record's, whose reply was taken */
	ENTRY_SENT,		/* the record of generation is in flight */
	ENTRY_CANCELLED,	/* ... and its cancel is written */
	ENTRY_RETIRED		/* generation is the last: never sent on again */
} entry_state_t;

typedef struct entry {
	uint64_t	generation;
	entry_state_t	state;
} entry_t;

typedef enum taken_state {
	TAKEN_IDLE,		/* generation is the last record taken, and answered */
	TAKEN_HELD,		/* the record of generation is taken and not yet answered */
	TAKEN_HELD_CANCELLED	/* ... and its cancel was handed on */
} taken_state_t;

typedef struct taken {
	uint64_t	generation;
	taken_state_t	state;
} taken_t;

/* The lanes an end writes and reads. */
typedef struct lanes {
	erx_file_area_t	out;
	erx_file_area_t	in;
} lanes_t;

struct erx_file_lane_client {
	lanes_t		lanes;
	uint64_t	dropped;
	entry_t		entry[ERX_FILE_LANE_POSITIONS];
};

struct erx_file_lane_server {
	lanes_t		lanes;
	taken_t		position[ERX_FILE_LANE_POSITIONS];
};

#endif /* !ERX_FILE_LANE_IMPL_H */

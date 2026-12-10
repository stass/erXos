/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

#ifndef ERX_FILE_CORE_IMPL_H
#define ERX_FILE_CORE_IMPL_H

/*
 * The file core's records, for liberx/erx_file_core.c, liberx/erx_file_serve.c and their host test
 * driver alone, which compares a core's state before and after a step.
 * Every value lies in the core's one block, so a byte copy of the block is
 * a snapshot of the core.
 */

#include <erx/file_core.h>
#include <erx/file_lane.h>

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
typedef enum flight_kind {
	FLIGHT_IMAGE,	/* a program's record: its destination is an image's request slot */
	FLIGHT_LANE,	/* a client domain's record: its destination is a lane position */
	FLIGHT_END	/* an end record the core sends of its own, naming the row it ends */
} flight_kind_t;

/*
 * A record in flight (docs/design-file-requests.md, "Waiting"): its owner,
 * its destination, which it loses at its caller's end, and the record as
 * decoded, kept with its spans and without its copies, to hold the owner's
 * reply to.  A program's record names an image's request slot; a client
 * domain's names a lane, its position and the lane's tag, its grant row
 * and the open row it makes, closes or acts on; an end record names the
 * grant row, or the lane and open row, it ends.  An open row is named with
 * its generation, since one a record acts on may end by another path.  A free entry is on the free
 * list through next; an end record not yet handed on is on the queue
 * through next.
 */
typedef struct flight {
	uint64_t		generation;
	bool			live;
	bool			attached;
	bool			queued;
	uint8_t			kind;
	uint32_t		owner;
	uint32_t		image;
	uint8_t			slot;
	uint32_t		next;
	uint32_t		lane;
	erx_file_tag_t		lane_tag;
	uint32_t		grant;
	uint32_t		open;
	uint32_t		open_generation;
	erx_file_record_t	record;
} flight_t;

#define	FLIGHT_NONE	UINT32_MAX
/* No row: a record that names no open row, or a grant row of none. */
#define	ROW_NONE	UINT32_MAX

/* An owner of the runtime: its row lives from erx_file_owner_start to erx_file_owner_end. */
typedef struct owner {
	bool		live;
	uint32_t	id;
} owner_t;

typedef enum row_state {
	ROW_FREE,	/* no row: the index may be given out */
	ROW_MAKING,	/* an open's row taken for a record with its owner, counted against its grant */
	ROW_LIVE,	/* records find it */
	ROW_ENDING,	/* no record finds it; its word comes back by its end record */
	ROW_RETIRED	/* an open row whose last open had the last generation: never given out again */
} row_state_t;

/*
 * A grant row (docs/design-file-requests.md, "Grants and opens are rows of
 * the core"): its number from the core's counter, its owner, its client
 * domain, its rights and root, the owner's word, and its count of open
 * rows, MAKING, LIVE and ENDING, which its end waits on; sent once its end
 * record is queued.
 */
typedef struct grant {
	uint8_t		state;
	uint8_t		rights;
	uint32_t	owner;
	bool		sent;
	uint32_t	count;
	uint64_t	number;
	uint64_t	domain;
	uint64_t	root;
	uint64_t	word;
} grant_t;

/*
 * An owner open, a row of its client domain's open table: its number is
 * the row's index in the low 32 bits and generation in the high 32.  What
 * the owner's answer made it: its qid, its access and append, whether an
 * open with no access was walked to by a name, and the owner's word.  A
 * free row is on its table's free list through next.
 */
typedef struct open_row {
	uint32_t	generation;
	uint8_t		state;
	uint8_t		access;
	bool		append;
	bool		walked;
	uint32_t	grant;
	uint32_t	next;
	erx_file_qid_t	qid;
	uint64_t	word;
} open_row_t;

typedef enum lane_state {
	LANE_FREE,	/* the index may be given out */
	LANE_LIVE,	/* the label's generation names a client domain's lane */
	LANE_ENDED,	/* its lane ended; detached records, or rows of its open table, remain */
	LANE_RETIRED	/* its generation reached the label's end */
} lane_state_t;

/*
 * A client domain's record lane, a caller of the core: its label's
 * generation, its peer domain, its server end, the entry each of its
 * positions' records took, and its open table, opens rows from row, of
 * which used are not free, the free ones listed from free and fresh never
 * given out.
 */
typedef struct lane {
	uint64_t		generation;
	uint8_t			state;
	uint64_t		domain;
	erx_file_lane_server_t	*end;
	uint32_t		detached;
	uint32_t		entry[ERX_FILE_LANE_POSITIONS];
	uint32_t		used;
	uint32_t		free;
	uint32_t		fresh;
	open_row_t		*row;
} lane_t;

struct erx_file_core {
	uint32_t	images;
	uint32_t	flights;
	uint64_t	generation_end;
	uint64_t	dropped;
	uint32_t	free_flight;
	uint32_t	queue_head;
	uint32_t	queue_tail;
	uint32_t	lanes;
	uint32_t	owners;
	uint32_t	grants;
	uint32_t	opens;
	uint32_t	owner_next;
	uint64_t	grant_next;
	image_t		*image;
	flight_t	*flight;
	lane_t		*lane;
	owner_t		*owner;
	grant_t		*grant;
	open_row_t	*open;
};

/* The entries among the records in flight, shared by the session's steps and the serving core's (erx_file_core.c). */
flight_t	*flight_take(erx_file_core_t *, flight_kind_t);
flight_t	*flight_named(erx_file_core_t *, uint32_t owner, erx_file_tag_t, uint16_t op, flight_kind_t);
void		 flight_finish(erx_file_core_t *, uint32_t entry);

#endif /* !ERX_FILE_CORE_IMPL_H */


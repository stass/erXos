/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

#ifndef ERX_FILE_CORE_IMPL_H
#define ERX_FILE_CORE_IMPL_H

/*
 * The file core's records, for liberx/erx_file_core.c, liberx/erx_file_serve.c and their host test
 * driver alone, which compares a core's state before and after a step.
 * Every value lies in the core's one block but each lane's server end,
 * which its caller holds.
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

/*
 * A caller of the core (docs/design-file-requests.md, "An image's
 * incarnation" and "A client domain's lane is a caller of the core"): an
 * entry of the one caller table, whose first entries are images and the rest
 * client domains' record lanes, so a label, an entry's index and generation,
 * names one caller of one kind.  detached counts its records in flight that
 * lost their destination at its end.
 */
typedef enum caller_state {
	CALLER_FREE,	/* the index may be given out */
	CALLER_LIVE,	/* the label's generation names the caller */
	CALLER_ENDED,	/* it ended; detached records still name the index */
	CALLER_RETIRED	/* its generation reached the label's end */
} caller_state_t;

typedef struct caller {
	uint64_t	generation;
	uint8_t		state;
	uint32_t	detached;
} caller_t;

typedef struct image {
	caller_t	caller;
	erx_file_area_t	area;
	slot_t		slot[ERX_PROG_DATA_SLOTS_MAX];
} image_t;

typedef enum flight_kind {
	FLIGHT_IMAGE,	/* a program's record: its destination is an image's request slot */
	FLIGHT_LANE	/* a client domain's record: its destination is a lane position */
} flight_kind_t;

/*
 * A record in flight (docs/design-file-requests.md, "Waiting"): its owner,
 * its destination, which it loses at its caller's end, and the record as
 * decoded, kept with its spans and without its copies, to hold the owner's
 * reply to.  A program's record names an image's request slot; a client
 * domain's names a lane, its position and the lane's tag, its grant row and
 * the open row of that grant's table it makes, closes or acts on, with the
 * row's generation, since one a record acts on may end by another path.  A
 * free entry is on the free list through next.  End records are not
 * entries: each is its row ("What the tables cost").
 */
typedef struct flight {
	uint64_t		generation;
	bool			live;
	bool			attached;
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
	ROW_MAKING,	/* an open's row taken for a record with its owner */
	ROW_LIVE,	/* records find it */
	ROW_ENDING,	/* no record finds it; its end record is queued, or with its owner */
	ROW_CLOSING,	/* an open whose client's close, its end record, is with its owner */
	ROW_ORPHAN,	/* its owner ended: a grant's number finds nothing, an open answers EIO but to a close */
	ROW_DEAD,	/* an open nothing finds, kept until its word, queued free, is taken */
	ROW_RETIRED	/* an open row whose last open had the last generation: never given out again */
} row_state_t;

/*
 * What a grant row and an open row share (docs/design-file-requests.md, "A
 * word comes back once"): the owner's word while holds says it has not come
 * back, a generation that names the row in a number and an end record's tag
 * and never starts again, its state, and one link, which holds an open row
 * in its table's free rows or either row in the queue of end records, where
 * kind says how its word comes back.  An end record's tag names a row by
 * its id: a grant row's index, or past the grant rows an open row's place
 * among the tables in their order.
 */
typedef struct row {
	uint64_t	word;
	uint32_t	generation;
	uint32_t	next;
	uint8_t		state;
	bool		holds;
	bool		queued;
	uint8_t		kind;
} row_t;

/*
 * A grant row (docs/design-file-requests.md, "Grants and opens are rows of
 * the core"): its number from the core's counter, its owner, the label of
 * the lane it was made on, its rights and root, and its open table: used
 * rows in use, rows from fresh on never written, and its free rows listed
 * from free_head, the longest free first.  The table outlives the grant, so
 * the grant made next on the row numbers its opens on from its rows'
 * generations.
 */
typedef struct grant {
	row_t		row;
	uint8_t		rights;
	uint32_t	owner;
	uint64_t	number;
	uint64_t	lane;
	uint64_t	root;
	uint32_t	used;
	uint32_t	fresh;
	uint32_t	free_head;
	uint32_t	free_tail;
} grant_t;

/*
 * An owner open, a row of its grant's open table: its number is the grant
 * row's index times ERX_FILE_GRANT_OPENS plus its place in the low 32 bits
 * and its generation in the high 32.  What the owner's answer made it: its
 * qid, its access and append, and whether an open with no access was walked
 * to by a name.
 */
typedef struct open_row {
	row_t		row;
	erx_file_qid_t	qid;
	uint8_t		access;
	bool		append;
	bool		walked;
} open_row_t;

/* The figure "What the tables cost" states: 85 rows a page, 192 KiB a table. */
_Static_assert(sizeof(open_row_t) == 48, "an open row is 48 bytes");

/*
 * A client domain's record lane, a caller of the core: its peer domain, its
 * server end, and the entry each of its positions' records took.
 */
typedef struct lane {
	caller_t		caller;
	uint64_t		domain;
	erx_file_lane_server_t	*end;
	uint32_t		entry[ERX_FILE_LANE_POSITIONS];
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
	uint32_t	owner_next;
	uint64_t	grant_next;
	image_t		*image;
	flight_t	*flight;
	lane_t		*lane;
	owner_t		*owner;
	grant_t		*grant;
	open_row_t	*open;
};

/* The caller table (erx_file_core.c): an index's caller, its label, the live caller a label names, and giving one out. */
#define	CALLER_NONE	UINT32_MAX
caller_t	*caller_at(erx_file_core_t *, uint32_t index);
uint64_t	 caller_label(erx_file_core_t *, uint32_t index);
uint32_t	 caller_live(erx_file_core_t *, uint64_t label);
bool		 caller_give(erx_file_core_t *, uint32_t index, uint64_t *label);

/* The entries among the records in flight, shared by the session's steps and the serving core's (erx_file_core.c). */
flight_t	*flight_take(erx_file_core_t *, flight_kind_t);
flight_t	*flight_named(erx_file_core_t *, uint32_t owner, erx_file_tag_t, uint16_t op, flight_kind_t);
void		 flight_finish(erx_file_core_t *, uint32_t entry);

#endif /* !ERX_FILE_CORE_IMPL_H */


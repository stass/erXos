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

#include <stdalign.h>
#include <stddef.h>

#include <erx/file_core.h>
#include <erx/file_lane.h>
#include <erx/resolve.h>
#include <erx/tmp_tree.h>

#include "erx_avl.h"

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
 * lost their destination at its end, and its end while queued, which next
 * links on the hand-on queue: the index is given out again only once both
 * are gone (docs/design-file-requests.md, "A caller's area outlives its
 * queued records because its end is queued behind them").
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
	uint32_t	next;
} caller_t;

typedef struct image {
	caller_t	caller;
	uint32_t	owner;
	erx_file_ns_t	*ns;
	uint32_t	uid;
	uint32_t	gid;
	uint32_t	opens;		/* its rows of the image open table, a program's at most the core's image_opens */
	uint32_t	cwd_len;
	char		cwd[ERX_PATH_MAX];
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
 * row's generation, since one a record acts on may end by another path.
 * place is its request slot's or lane position's, whose room holds the
 * record's checked copies and whose cancel cells its cancel; record keeps
 * its head and spans, its copies left in the room; queued says it waits on the
 * hand-on queue, linked through next, where no answer reaches it; cancelled
 * that its cancel was queued, which happens once.  A record that went to
 * another domain over a record lane names its server and the entry it is on,
 * position, which is POSITION_NONE while it waits in the core for one of its
 * pool, linked through next in that pool's wait list; every other record
 * names SERVER_NONE.  A free entry is on the free list through next.  End records are not entries: each is its row
 * ("What the tables cost").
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
	uint32_t		place;
	bool			queued;
	bool			cancelled;
	uint32_t		lane;
	erx_file_tag_t		lane_tag;
	uint32_t		grant;
	uint32_t		open;
	uint32_t		open_generation;
	uint32_t		server;
	uint32_t		position;
	/*
	 * For each place that is a core open, the node row it rests on until the
	 * record is answered, whose row's open is the place's word; ROW_NONE
	 * otherwise.
	 */
	uint32_t		node[ERX_FILE_PLACES_MAX];
	uint32_t		node_generation[ERX_FILE_PLACES_MAX];
	erx_file_record_t	record;
} flight_t;

#define	FLIGHT_NONE	UINT32_MAX
#define	SERVER_NONE	UINT32_MAX
#define	POSITION_NONE	UINT32_MAX
/* No row: a record that names no open row, or a grant row of none. */
#define	ROW_NONE	UINT32_MAX

struct page_record;

/*
 * An owner of the runtime: its row lives from erx_file_owner_start to
 * erx_file_owner_end, and its slot is not given out again until its list
 * of dropped pages is empty.  Its live node rows are linked by use, the
 * least recently used at use_head, and its live and closing ones are in
 * rows, its tree by qid path.  share is the bytes its fills may take,
 * price what it keeps for each row's open, and charged what its rows and
 * cells take of the share now (docs/design-file-requests.md, "The owner's
 * share"), leaving the part of it already on its way out, dropped pages
 * and rows that are no longer live (closing, or ending until nothing rests
 * on them), which the share's eviction does not count as room it can make;
 * cells is its one set of ERX_FILE_FILL_CELL cells, cut from the core's
 * reserve.  Its filled pages are linked by use from pages_head;
 * its dropped pages from drop_head, through the same link, and next is
 * its link in the hand-on queue while that list holds a page.  names is
 * whether its tree fills a directory's names, from its shape.
 */
typedef struct owner {
	bool		live;
	uint32_t	id;
	uint32_t	use_head;
	uint32_t	use_tail;
	uint32_t	next;
	uint64_t	share;
	uint64_t	price;
	uint64_t	charged;
	uint64_t	leaving;
	bool		names;
	erx_cells_t	cells;
	erx_avl_t	*rows;
	struct page_record *pages_head, *pages_tail;
	struct page_record *drop_head, *drop_tail;
} owner_t;

/*
 * A page record (docs/design-file-requests.md, "Where filled values live"),
 * a cell of its owner's set: its index in its file, the address of its
 * bytes, its word, its node row's name, its link in that row's tree of pages
 * by index, and its two links in its owner's list of pages by use, whose
 * next link also holds it in its owner's list of dropped pages.
 */
typedef struct page_record {
	erx_avl_t		 link;
	struct page_record	*prev, *next;
	uint64_t		 index;
	const uint8_t		*bytes;
	uint64_t		 word;
	uint32_t		 node;
	uint32_t		 generation;
} page_record_t;

/* A name of a complete directory, a cell: its link in its row's tree by erx_name_cmp, its node's qid path and type. */
typedef struct name_cell {
	erx_avl_t	link;
	uint64_t	path;
	uint8_t		type;
	uint8_t		len;
	uint8_t		bytes[ERX_FILE_FILL_NAME_MAX];
} name_cell_t;

_Static_assert(sizeof(page_record_t) <= ERX_FILE_FILL_CELL && sizeof(name_cell_t) <= ERX_FILE_FILL_CELL,
    "a page record and a name are each a cell");

/*
 * A grant row's, an open row's or a node row's state
 * (docs/design-file-requests.md, "Every row ends once, and its word comes
 * back once").  The state says
 * alone whether the row holds the owner's word and whether it is on the
 * hand-on queue (erx_file_row_holds, erx_file_row_queued), and
 * erx_file_row_next is the one place it changes once the row is made.
 */
typedef enum row_state {
	ROW_FREE,	/* no row: the index may be given out */
	ROW_MAKING,	/* an open's row taken for a record with its owner; no word yet */
	ROW_LIVE,	/* records find it; it holds its word */
	ROW_ENDING,	/* no record finds it; it holds its word until nothing rests on it: a grant's opens, a node row's core opens and records */
	ROW_QUEUED,	/* no record finds it; its end record, with its word, is queued */
	ROW_SENT,	/* its end record, with its word, is with its owner: a node row's closing */
	ROW_CLOSING,	/* an open whose client's close is queued; it holds its word, which leaves with the close */
	ROW_CLOSE_SENT,	/* an open whose client's close, with its word, is with its owner */
	ROW_DEAD_QUEUED,	/* its owner ended: its word is queued free */
	ROW_DEAD,	/* a grant whose owner ended, holding no word until its table has no row in use */
	ROW_RETIRED,	/* a row whose last generation ended: never given out again */
	ROW_STATES
} row_state_t;

/* What happens to a row once it is made: each is an event of erx_file_row_next. */
typedef enum row_event {
	ROW_MADE,	/* an open's owner answered it ok while its grant and lane live */
	ROW_MADE_LATE,	/* an open's owner answered it ok after its grant or its lane ended */
	ROW_UNMADE,	/* an open's owner answered it failed: no word */
	ROW_END,	/* revoke/2, its lane's end, a successful remove, a node row's values emptied or its close by the share */
	ROW_CLOSE,	/* an open's client's close carries its word to its owner */
	ROW_CLOSED,	/* its owner answered the client's close */
	ROW_EMPTY,	/* nothing rests on it any more: a grant's table has no row in use, a node row no core open or record */
	ROW_TAKEN,	/* erx_file_next took its word off the queue, or its client's close */
	ROW_ANSWERED,	/* its owner answered its end record */
	ROW_OWNER_END,	/* its owner ended: what it holds is answered EIO or queued free */
	ROW_RELEASE,	/* release/1 let an idle node row go in its own step, its word in the call's answer */
	ROW_EVENTS
} row_event_t;

/* What the caller does after a step: nothing, queue the row behind everything queued, or free its index. */
typedef enum row_act {
	ROW_STAY,
	ROW_QUEUE,
	ROW_GO
} row_act_t;

typedef struct row_next {
	uint8_t		state;
	uint8_t		act;
} row_next_t;

/*
 * The three kinds of row that carry an owner's word, and a core open, an
 * open row that carries none, whose steps the row state machine takes apart.
 */
typedef enum row_kind {
	ROW_GRANT,
	ROW_OPEN,
	ROW_NODE,
	ROW_CORE_OPEN,
	ROW_KINDS
} row_kind_t;

/* The row state machine, a pure function (erx_file_serve.c): an event with no effect in a state leaves it, with ROW_STAY. */
row_next_t	erx_file_row_next(row_kind_t, row_state_t, row_event_t);
bool		erx_file_row_holds(row_state_t);
bool		erx_file_row_queued(row_state_t);

/*
 * What a grant row, an open row and a node row share (docs/design-file-requests.md,
 * "A word comes back once, with what to do with it"): the owner's word while its state holds one, a
 * generation that names the row in a number and an end record's tag and
 * never starts again, its state, and one link, which holds an open row or a
 * node row in its table's free rows, or any row in the hand-on queue.  An
 * end record's tag names a row by its id past the records in flight, the
 * ids of the hand-on queue: a grant row's index, past the grant rows an open
 * row's place among the tables in their order, and past those a node row's
 * index.
 */
typedef struct row {
	uint64_t	word;
	uint32_t	generation;
	uint32_t	next;
	uint8_t		state;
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
 * to by a name.  A core open, which the core made itself of a live node row,
 * has no handle at the owner: its word names that row, its index in the low
 * 32 bits and its generation in the high 32, and is the core's, never the
 * owner's.
 */
typedef struct open_row {
	row_t		row;
	erx_file_qid_t	qid;
	uint8_t		access;
	bool		append;
	bool		walked;
	bool		core;
} open_row_t;

/* The figure "What the tables cost" states: 85 rows a page, 192 KiB a table. */
_Static_assert(sizeof(open_row_t) == 48, "an open row is 48 bytes");

/*
 * A node row (docs/design-file-requests.md, "The serving core", "Where filled
 * values live"): a row of the core's node table, whose word is its row's
 * open; its owner and its node's qid path; what rests on it, its core opens
 * and the records on its row's open that are with the owner; its links in
 * its owner's list of live rows by use and in its owner's tree by path; and
 * its values: whether it holds attributes, its row's open's access, the
 * access its last fill named, the attributes, whether its names are complete, and the roots of its trees of
 * names and of pages.  A row holds names and pages only under attributes,
 * and values only while it is live.
 */
typedef struct node_row {
	row_t		row;
	uint32_t	owner;
	uint64_t	path;
	uint32_t	cores;
	uint32_t	with;
	uint32_t	use_prev;
	uint32_t	use_next;
	erx_avl_t	by_path;
	bool		filled;
	bool		complete;
	uint8_t		access;
	uint8_t		named;
	erx_file_attr_t	attr;
	erx_avl_t	*names;
	erx_avl_t	*pages;
} node_row_t;

/* The figure "Where filled values live" states: a row is at most 384 bytes. */
_Static_assert(sizeof(node_row_t) <= ERX_FILE_FILL_CELL, "a node row is at most a cell's bytes");

/* What rests on a node row: a core open on it, or a record on its row's open that is with the owner. */
typedef enum node_rest {
	NODE_CORE_OPEN,
	NODE_RECORD
} node_rest_t;

/*
 * A node row's name (docs/design-file-requests.md, "Where filled values
 * live"): its index and generation, as a fill, a core open and a page
 * record keep it.  A name whose row has gone, by release/1 or its owner's
 * end in another step, finds nothing, never the row given out next.
 */
typedef struct node_name {
	uint32_t	index;
	uint32_t	generation;
} node_name_t;

/*
 * The node table's calls for the fills and the core opens, each reaching
 * its row through the one lookup of a name: a row made for owner's node
 * path, its row's open's word, index ROW_NONE when no row is free; its use;
 * what rests on it taken and let go; its values emptied, which closes it
 * once nothing rests on it; and the share's close of the least recently
 * used idle row of owner, the row release/1 would let go, false when it has
 * none.  A name that finds no row changes nothing.  Each queues only
 * through the hand-on queue.
 */
node_name_t	erx_file_node_make(erx_file_core_t *, uint32_t owner, uint64_t path, uint64_t word);
void		erx_file_node_touch(erx_file_core_t *, node_name_t);
void		erx_file_node_hold(erx_file_core_t *, node_name_t, node_rest_t);
void		erx_file_node_let(erx_file_core_t *, node_name_t, node_rest_t);
void		erx_file_node_empty(erx_file_core_t *, node_name_t);
bool		erx_file_node_close_idle(erx_file_core_t *, uint32_t owner);

/*
 * A description (docs/design-file-requests.md, "Descriptions"), the one row
 * of an open file's state for its images: its file, a node of /tmp's tree,
 * held by the tree's open record under handle, a file or a directory of the
 * release, by its index in the runtime's table and its inode (a directory's
 * index the first entry at or below it and length its names' bytes), or an owner open, which
 * the owner that made it numbers, by that owner and the owner's own number,
 * never by a row of any grant's table of this core; its offset; its access
 * mode (enum erx_tmp_access); its authority, the rights of the namespace
 * entry its open resolved through, narrowed, fixed at the open and apart
 * from the access mode; dev, the number that entry gives the file's tree;
 * and shares, the image opens that name it.  A directory a program opened
 * through its gate holds its place, the absolute names its path reached,
 * place_len bytes in the chain of the core's place cells at place, NULL
 * for every other description: a path from it resolves from those names
 * over the table of the image that names it, whatever became of the
 * directory since, as a working directory does ("Descriptions").  It
 * keeps no attribute of its file.  A free one is on the free list through next; an owner open's
 * whose last share went is on the hand-on queue through next, with no
 * share, until its close is handed to its owner.
 */
typedef enum description_kind {
	DESCRIPTION_FREE,
	DESCRIPTION_TMP,
	DESCRIPTION_RELEASE,
	DESCRIPTION_OWNER
} description_kind_t;

typedef struct description {
	uint8_t		kind;
	uint8_t		access;
	uint8_t		authority;
	uint8_t		program;	/* made by a program's request, so counted in program_descriptions */
	uint32_t	shares;
	uint32_t	next;
	uint16_t	place_len;
	struct place_cell *place;
	uint64_t	offset;
	uint64_t	dev;
	union {
		struct { erx_tmp_handle_t handle; uint64_t ino; } tmp;
		struct { uint32_t file; uint32_t inode; uint16_t length; bool directory; } release;
		struct { uint32_t owner; uint64_t number; } owner;
	} file;
} description_t;

_Static_assert(ERX_PATH_MAX <= UINT16_MAX, "a place's length fits place_len");

/*
 * A cell of a directory description's place: the next PLACE_CELL_TEXT
 * bytes of its text and the cell after it.  The cells come from the core's
 * place set, cut from its reserve's pages as directories are opened, so a
 * session holds memory for the places its programs hold at once, each at
 * its own length, not a row of ERX_PATH_MAX for every description
 * (docs/design-file-requests.md, "What the tables cost").
 */
#define	PLACE_CELL_BYTES	128u
#define	PLACE_CELL_TEXT		(PLACE_CELL_BYTES - sizeof(struct place_cell *))

typedef struct place_cell {
	struct place_cell *next;
	char		text[PLACE_CELL_TEXT];
} place_cell_t;

_Static_assert(sizeof(place_cell_t) == PLACE_CELL_BYTES, "a place cell is one cell of the place set");

/*
 * An image's open, a row of the core's image open table
 * (docs/design-file-requests.md, "The file core", an image's open table):
 * the label of the image whose open it is and the description it names.
 * Its number is its generation in the high 32 bits and its index in the
 * low, as an owner open's is, so a closed number names no later open.  A
 * free row is on the free list through next, the longest free first; a row
 * whose generation reached its last is retired.
 */
typedef struct image_open {
	uint64_t	label;
	uint32_t	generation;
	uint32_t	description;
	uint32_t	next;
} image_open_t;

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

/*
 * A server: another domain's serving core, which this core reaches over a
 * pair of record lanes (docs/design-file-requests.md, "Record lanes" and
 * "Admission"), its client end end, which its caller holds.  The entries
 * of the end are the domain's two pools at that domain, work entries below
 * ERX_FILE_RECORDS and wait entries above, and flight names the record in
 * flight on each, FLIGHT_NONE on a free entry; a record past its pool waits
 * in the pool's wait list, in the order it came, linked through its
 * entry's next.
 */
typedef enum pool {
	POOL_WORK,
	POOL_WAIT,
	POOLS
} pool_t;

typedef struct server {
	bool			live;
	uint64_t		domain;
	erx_file_lane_client_t	*end;
	uint32_t		flight[ERX_FILE_LANE_POSITIONS];
	uint32_t		wait_head[POOLS];
	uint32_t		wait_tail[POOLS];
} server_t;

/*
 * A cancel cell (docs/design-file-requests.md, "A cancel goes behind its
 * record"): the tag of the record whose cancel it holds on the hand-on
 * queue, linked through next.  Two belong to each request slot and lane
 * position; a cell is free while its generation is 0, which no record's is.
 */
typedef struct cancel_cell {
	uint32_t	next;
	uint32_t	entry;
	uint64_t	generation;
} cancel_cell_t;

_Static_assert(sizeof(cancel_cell_t) == 16, "a cancel cell is 16 bytes");

#define	CELLS_A_PLACE	2

/*
 * The core's one hand-on queue links entries by queue id
 * (docs/design-file-requests.md, "What the tables cost"): the tags' space,
 * a record's entry among the records in flight and past those a row, which
 * its end record's tag names; then the cancel cells; then the callers, whose
 * link carries a caller's end; then the descriptions, whose link carries the
 * close of a description's owner open; then the owners, whose link carries a
 * list of dropped pages.  Each kind's count is written once, in
 * erx_file_queue_lay, which lays out where each kind's ids begin; every
 * other function over the kinds switches over all of them.
 */
#define	QUEUE_NONE	UINT32_MAX

typedef enum queue_kind {
	QUEUE_RECORD,
	QUEUE_ROW,
	QUEUE_CELL,
	QUEUE_CALLER,
	QUEUE_DESCRIPTION,
	QUEUE_OWNER
} queue_kind_t;

#define	QUEUE_KINDS	(QUEUE_OWNER + 1)

typedef struct queue_item {
	queue_kind_t	kind;
	uint32_t	index;
} queue_item_t;

struct erx_file_core {
	/* The core's arrays follow it in one block (erx_file_core_init), so its size is a multiple of the strictest alignment. */
	alignas(max_align_t) uint32_t images;
	uint32_t	flights;
	uint64_t	generation_end;
	uint64_t	dropped;
	uint32_t	free_flight;
	uint32_t	queue_head;
	uint32_t	queue_tail;
	uint32_t	queue_from[QUEUE_KINDS];	/* where each kind's queue ids begin (erx_file_queue_lay) */
	bool		told;
	uint32_t	lanes;
	uint32_t	servers;
	uint64_t	bells;		/* the servers whose lanes the step wrote, one bit each */
	uint32_t	owners;
	uint32_t	grants;
	uint32_t	nodes;
	uint32_t	node_fresh;
	uint32_t	node_free;
	uint32_t	owner_next;
	uint64_t	counter;		/* the core's one counter: grant numbers and /tmp's stamps */
	uint32_t	opens;
	uint32_t	image_opens;
	uint32_t	erlang_reserve;	/* the rows past opens less it are the session Erlang's alone */
	uint32_t	program_opens;	/* the rows programs' images hold, at most opens less erlang_reserve */
	uint32_t	program_descriptions;	/* the descriptions programs' requests made, at most opens less erlang_reserve */
	uint32_t	open_free_head;
	uint32_t	open_free_tail;
	uint32_t	open_fresh;
	uint32_t	description_fresh;
	uint32_t	description_free;
	image_t		*image;
	flight_t	*flight;
	lane_t		*lane;
	server_t	*server;
	owner_t		*owner;
	grant_t		*grant;
	open_row_t	*open;
	node_row_t	*node;
	cancel_cell_t	*cell;
	erx_file_room_t	*room;
	image_open_t	*image_open;
	description_t	*description;
	erx_tmp_tree_t	*tmp;
	/* The runtime's release (erx_file_core_release), NULL in a core given none; and a short step's file to check, plus one. */
	const struct erx_release_fs *release;
	const uint8_t	*release_base;
	uint32_t	check;
	/* A program's path resolved in the step, under the core's lock, and its names on /tmp's tree (erx_file_desc.c). */
	erx_resolve_t	resolve;
	char		names[2 * ERX_PATH_MAX];
	erx_file_reserve_t reserve;
	/* Directory descriptions' places, and one gathered whole for a resolution from it (erx_file_desc.c). */
	erx_cells_t	places;
	char		place_text[ERX_PATH_MAX];
	/* A reply the core answers itself: its tail's bytes, and the decoder's copies of them. */
	_Alignas(16) uint8_t answer[ERX_PROG_DATA_SLOT_BYTES];
	uint8_t		answer_copy[ERX_FILE_COPY_MAX];
};

/* The caller table (erx_file_core.c): an index's caller, its label, the live caller a label names, and giving one out. */
#define	CALLER_NONE	UINT32_MAX
caller_t	*erx_file_caller_at(erx_file_core_t *, uint32_t index);
uint64_t	 erx_file_caller_label(erx_file_core_t *, uint32_t index);
uint32_t	 erx_file_caller_live(erx_file_core_t *, uint64_t label);
bool		 erx_file_caller_give(erx_file_core_t *, uint32_t index, uint64_t *label);
void		 erx_file_caller_let(erx_file_core_t *, uint32_t index);

/*
 * A request slot's or lane position's place, which names its room and its
 * cancel cells: image i's slot s is i * ERX_PROG_DATA_SLOTS_MAX + s, and
 * lane l's position p follows every image's slots at l *
 * ERX_FILE_LANE_POSITIONS + p.
 */
uint32_t	erx_file_image_place(const erx_file_core_t *, uint32_t image, uint32_t slot);
uint32_t	erx_file_lane_place(const erx_file_core_t *, uint32_t lane, uint32_t position);

/*
 * What a step did, which it hands the one exit, erx_file_leave: it has no
 * port or spare pages, so no step can set or forget the trigger or keep
 * pages past the keep, which the exit derives from the queue and the
 * reserve.  lack and check are nonzero only for a short answer; let_go is a namespace
 * table whose last hold the step let go.
 */
typedef struct done {
	bool		ok;
	uint64_t	ring;
	uint32_t	lack;
	uint32_t	check;
	erx_file_ns_t	*let_go;
} done_t;

/*
 * The hand-on queue (erx_file_serve.c): the one exit of every step; the
 * queue id's layout, laid at init, its encoder and decoder, and the link
 * of the entry an id names; the one function that links an entry,
 * of a kind and index, behind everything queued; the queuing of a cancel of
 * the record in flight at entry behind it, once, through a free cancel cell
 * of its place; and a caller's end, at index of the caller table, queued
 * behind whatever its end's step queued, its cancels among them, and
 * counted with its detached records.
 */
erx_file_effects_t	erx_file_leave(erx_file_core_t *, done_t);
/* Adds label to ring, *nring labels long, unless it is there already. */
void			erx_file_ring_once(uint64_t *ring, uint32_t *nring, uint64_t label);
uint32_t		erx_file_queue_id(const erx_file_core_t *, queue_kind_t, uint32_t index);
queue_item_t		erx_file_queue_item(const erx_file_core_t *, uint32_t id);
void			erx_file_queue_lay(erx_file_core_t *);
uint32_t		*erx_file_queue_link(erx_file_core_t *, uint32_t id);
void			erx_file_handon(erx_file_core_t *, queue_kind_t, uint32_t index);
void			erx_file_cancel_queue(erx_file_core_t *, uint32_t entry);
void			erx_file_caller_end(erx_file_core_t *, uint32_t index);

/*
 * Whether owner may be handed a record: the session's, which never ends, or
 * one whose row is live (erx_file_serve.c).
 */
bool	erx_file_owner_live(const erx_file_core_t *, uint32_t owner);

/*
 * Answers the attached record in flight at entry, a program's, with status
 * alone, published into its slot's cell as a reply is, and frees the entry:
 * the label of the image whose doorbell to ring (erx_file_core.c).
 */
uint64_t	erx_file_image_status(erx_file_core_t *, uint32_t entry, int32_t status);
/* The same with reply out, decoded against slot, the bytes its tail lies in. */
uint64_t	erx_file_image_reply(erx_file_core_t *, uint32_t entry, const erx_file_reply_t *out, const void *slot);

/*
 * A program's record for another domain (erx_file_client.c): the step's
 * route for record number of slot of the image with label, r of the
 * owner's form, whose copies are in the slot's room and its other bytes in
 * the image's data slot, to server.  It takes an entry of the work pool,
 * or waits in the core for one.  ok false, with nothing changed, when label
 * names no live image, slot is out of its area or holds a record in flight,
 * server is not live, or r is not of the owner's form or has a tail past a
 * slot.
 */
erx_file_effects_t	erx_file_server_run(erx_file_core_t *, uint64_t label, uint8_t slot, uint32_t number,
			    uint32_t server, const erx_file_record_t *r);
/*
 * The record in flight at entry, which went to a server, no longer wanted.
 * erx_file_server_cancel is a program's cancel, which acts on a record on
 * a wait entry alone.  erx_file_server_end is its caller's end: a record on
 * any entry gets its cancel and keeps the entry until its reply, false; one
 * still waiting in the core goes, never sent, its entry freed, true.
 */
void		erx_file_server_cancel(erx_file_core_t *, uint32_t entry);
bool		erx_file_server_end(erx_file_core_t *, uint32_t entry);

/* The entries among the records in flight, shared by the session's steps and the serving core's (erx_file_core.c). */
flight_t	*erx_file_flight_take(erx_file_core_t *, flight_kind_t, uint32_t place);
flight_t	*erx_file_flight_named(erx_file_core_t *, uint32_t owner, erx_file_tag_t, uint16_t op, flight_kind_t);
void		 erx_file_flight_finish(erx_file_core_t *, uint32_t entry);

/*
 * An image's opens end at its end (erx_file_desc.c); and the hand-on of a
 * description whose close is queued, at index of the description table:
 * true with its close in m for its owner, false when its owner has ended,
 * so no close goes to an owner that is gone.  Either way the row is free.
 */
void		erx_file_image_opens_end(erx_file_core_t *, uint64_t label);
/* The live image label names, or NULL. */
image_t		*erx_file_live_image(erx_file_core_t *, uint64_t label);
/* Makes place, plain names within ERX_PATH_MAX, the image's working directory: its one writer. */
void		erx_file_cwd_keep(image_t *, erx_ns_names_t place);
bool		erx_file_desc_handed(erx_file_core_t *, uint32_t index, erx_file_message_t *m);

/*
 * The gate's answer, in the step at now, to a program's record
 * (erx_file_desc.c): a stat, an open and a chdir by path, resolved over
 * the image's table, answered when they land wholly on entries of the
 * core's trees, /tmp's and the release's, and ERX_FILE_STATUS_RESEND, bare, otherwise; and an fstat,
 * a read, a write, an lseek and a close of an open of the image's table,
 * the bytes in slot, the record's data slot
 * (docs/design-file-requests.md, "The handler's places").  False, with a
 * untouched, when the record goes on to its owner, with *lack 0, or when
 * the tree lacks *lack pages, or an open meets a release file not yet
 * checked, c->check its index plus one, with nothing changed, for the step
 * to run again once its runtime has given them or checked the file.
 */
bool		erx_file_desc_answer(erx_file_core_t *, uint32_t image, const erx_file_record_t *, uint8_t *slot,
		    int64_t now, erx_file_answer_t *a, uint32_t *lack);

/*
 * The image's namespace table held for a resolution, which keeps it alive
 * past a replace or the image's end, or NULL when label names no live
 * image; and a hold let go: the table, when that was its last, for the
 * step to hand back as let_go, else NULL (erx_file_core.c).
 */
erx_file_ns_t	*erx_file_ns_hold(erx_file_core_t *, uint64_t label);
erx_file_ns_t	*erx_file_ns_let(erx_file_ns_t *);

#endif /* !ERX_FILE_CORE_IMPL_H */


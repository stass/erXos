/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

#ifndef ERX_FILE_CORE_H
#define ERX_FILE_CORE_H

/*
 * The session's file core (docs/design-file-requests.md, "The file core",
 * "The file gate and the file thread" and "Waiting"): the image table with
 * each image's incarnation and request slots, the records in flight, and the
 * publishing of an owner's reply into a program's reply cell.
 *
 * The core is pure: it makes no kernel call, reads no global state, never
 * waits and allocates nothing; its memory is the block its caller hands
 * erx_file_core_init.  Its caller holds the one lock around every call and,
 * after letting go of it, does what the call returned: answers the gate,
 * carries a record or a cancel to its owner, or rings an image's doorbell.
 *
 * What a program can write, the message's words and its data area's slots
 * and cells, is untrusted: the core reads the call word once, decodes a
 * record with erx_file_record_decode, which copies each field it interprets
 * once and no other byte of the slot, and never reads a cell.  What an owner hands back is untrusted too:
 * a reply is taken only for the record in flight its tag names, from the
 * owner that record went to and for that operation, and only as
 * erx_file_reply_decode holds it to that record.
 *
* Every record a program sends goes to its session's Erlang, the owner
* ERX_FILE_OWNER_SESSION; the core answers none from a tree of its own.
*
* At a server the core also serves its runtime's owners
* (docs/design-file-requests.md, "The serving core"): each client domain's
* record lane is a caller, as an image is; the owners write grant rows into
* the core and take them back; the core numbers each client domain's opens
* and makes the checks of "What the core compares" before a record reaches
* an owner.  Each grant, open and node row keeps an owner word the core never
* reads, handed to the owner with each record that reaches the row and
* handed back once, at the row's end: by an end record, a close the core
* queues of its own, or in the answer of erx_file_serve_reply or
* erx_file_release.  Whatever a step gives its runtime goes through the
* core's one hand-on queue, and the step that queues answers port: its
* caller triggers the core's port after letting go of the lock, and the
* port's input task takes the queue by erx_file_next, in order, until it is
* empty.
*/

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include <erx/abi.h>
#include <erx/file_record.h>

typedef struct erx_file_core erx_file_core_t;
/* A lane's serving end (include/erx/file_lane.h). */
typedef struct erx_file_lane_server erx_file_lane_server_t;

/* The owner every record goes to: the session's own Erlang. */
#define ERX_FILE_OWNER_SESSION	0u
/* The most images a core holds: an image's index is the label's low 16 bits. */
#define ERX_FILE_IMAGES_MAX	65536u

/*
 * An image's data area as its session maps it: its page of reply cells,
 * one cell for each request slot, and its nslots data slots of
 * ERX_PROG_DATA_SLOT_BYTES each, 8-byte aligned, since the record decoder
 * reads a slot in whole words (erx_shm_copy).  Request slot i is data slot i
 * and reply cell i.
 */
typedef struct erx_file_area {
	erx_file_cell_t	*cells;
	uint8_t		*slots;
	uint32_t	 nslots;
} erx_file_area_t;

/* A record in flight: its entry and the generation the entry had when the record took it. */
typedef struct erx_file_tag {
	uint32_t	entry;
	uint64_t	generation;
} erx_file_tag_t;

/* What the core's caller does after a step, outside the lock. */
typedef enum erx_file_then {
	ERX_FILE_THEN_ANSWER,	/* answer the gate with head, and nothing else */
	ERX_FILE_THEN_CARRY,	/* also carry the decoded record to owner with tag */
	ERX_FILE_THEN_CANCEL	/* also send owner a cancel naming tag, which it ignores but for a waiting lock */
} erx_file_then_t;

/* A step's answer: the gate's reply head, and what else its caller does. */
typedef struct erx_file_answer {
	uint64_t	head[ERX_FILE_REPLY_HEAD_MAX / 8];
	uint16_t	size;
	erx_file_then_t	then;
	uint32_t	owner;
	erx_file_tag_t	tag;
} erx_file_answer_t;

/*
 * A core's tables: images programs' images and lanes client domains'
 * record lanes, the entries of one caller table whose labels are below
 * label_end; owners owner rows; grants grant rows of every owner, each
 * with its own table of ERX_FILE_GRANT_OPENS open rows; and nodes the rows of
 * the node table, which every owner's fills share.  A session's core has no
 * lanes, owners, grants or nodes, and a server's with no programs no images.
 */
typedef struct erx_file_shape {
	uint32_t	images;
	uint32_t	lanes;
	uint32_t	owners;
	uint32_t	grants;
	uint32_t	nodes;
	uint64_t	label_end;
} erx_file_shape_t;

/* A grant's rights (F5): read-only, read-write, or read and run. */
typedef enum erx_file_rights {
	ERX_FILE_RO = 1,
	ERX_FILE_RW,
	ERX_FILE_RX
} erx_file_rights_t;

/* The most opens a grant has at once ([Trees], design-files.md "Bounds"). */
#define ERX_FILE_GRANT_OPENS	4096u

/*
 * The most grant rows a core is laid out with: an open's number holds the
 * grant row's index times 4,096, and an end record's tag names every grant
 * and open row past the records in flight in its 32-bit entry.
 */
#define ERX_FILE_GRANT_ROWS_MAX	(1u << 16)

/*
 * The most node rows a core is laid out with (docs/design-file-requests.md,
 * "Where filled values live"), a server's node table: an end record's tag
 * names each past the open rows.
 */
#define ERX_FILE_NODE_ROWS_MAX	(1u << 20)

/*
 * A word the core hands back, with its kind, which only the core knows
 * (docs/design-file-requests.md, "A word comes back once"): clunk, which
 * the edge copies into what it hands the owner and then frees, for the
 * owner to let go of what it names; or free, which the edge frees at once
 * and the owner never sees.  NONE says no word comes back.
 */
typedef enum erx_file_back_kind {
	ERX_FILE_BACK_NONE,
	ERX_FILE_BACK_CLUNK,
	ERX_FILE_BACK_FREE
} erx_file_back_kind_t;

typedef struct erx_file_back {
	uint8_t		kind;	/* an erx_file_back_kind_t */
	uint64_t	word;
} erx_file_back_t;

/* What an end record ends. */
typedef enum erx_file_end {
	ERX_FILE_END_NONE,	/* a client's record, not an end record */
	ERX_FILE_END_OPEN,	/* an owner open: a close of its own, or the client's close */
	ERX_FILE_END_GRANT,	/* a grant, once its last open has ended */
	ERX_FILE_END_NODE	/* a node row: the close of its row's open, once nothing rests on the row */
} erx_file_end_t;

/*
 * A record handed to an owner from a lane, or an end record: tag, which the
 * owner hands back with its answer, op, the record's operation, the record
 * as decoded for a client's record and NULL for an end record, and the
 * owner words of the places it reached, its grant's first and then each
 * open's.  An end record of an open carries its grant's word and the
 * open's, of a grant the grant's, of a node row its row's open's.  back is
 * the word the step hands back:
 * an end record's row's and a client's close's open's, as clunk; or, from
 * erx_file_next alone, an ended owner's word, as free.
 */
typedef struct erx_file_carry {
	uint32_t			owner;
	erx_file_tag_t			tag;
	uint16_t			op;
	uint8_t				end;
	const erx_file_record_t		*record;
	uint32_t			nwords;
	uint64_t			word[1 + ERX_FILE_PLACES_MAX];
	erx_file_back_t			back;
} erx_file_carry_t;

/* What a lane step found: nothing to hand on, a record to carry, or the cancel of one carried. */
typedef enum erx_file_lane_then {
	ERX_FILE_LANE_THEN_NOTHING,
	ERX_FILE_LANE_THEN_CARRY,
	ERX_FILE_LANE_THEN_CANCEL
} erx_file_lane_then_t;

/*
 * What erx_file_serve_reply or erx_file_release did besides: the lane whose
 * bell to ring, 0 for none, the word it hands back, and whether it queued, so
 * its caller triggers the core's port.
 */
typedef struct erx_file_served {
	uint64_t	ring;
	erx_file_back_t	back;
	bool		port;
} erx_file_served_t;

/* The bytes of a core of that shape, which erx_file_core_init lays out. */
size_t	erx_file_core_size(const erx_file_shape_t *);

/*
 * Lays a core of shape out in mem, erx_file_core_size(shape) bytes aligned
 * for any type.  An image's incarnation, its gate's label,
 * is its generation shifted past its 16-bit index, and every label is below
 * label_end: an index whose next generation would reach label_end >> 16 is
 * retired and never given out again; a lane's label likewise, from the same
 * table.  Past its head mem is zero-filled, as fresh anonymous memory is; init writes
 * the block but the open rows, which are written only as each table's
 * opens reach them, so a row never written reads as free.  NULL when images and lanes together are
 * past ERX_FILE_IMAGES_MAX, the core has no caller, it has lanes but no
 * owner or grant row, grants is past ERX_FILE_GRANT_ROWS_MAX, nodes past
 * ERX_FILE_NODE_ROWS_MAX or a session's core has nodes, or label_end
 * leaves no generation.
 */
erx_file_core_t	*erx_file_core_init(void *mem, const erx_file_shape_t *);

/*
 * Gives an image an entry with its data area, area->nslots 1 to
 * ERX_PROG_DATA_SLOTS_MAX and its slots 8-byte aligned, and writes its
 * label.  An index is given out
 * again only once every record in flight from its last image is finished,
 * so a slot's record always finds an entry.  False when no index is free,
 * or the area is not of that shape.
 */
bool	erx_file_image_start(erx_file_core_t *, const erx_file_area_t *, uint64_t *label);

/*
 * Ends the image with label: its records in flight lose their destination,
 * and their replies, when they come, are finished with nothing written.
 * After it returns the core writes nothing into the image's area.  False
 * when label names no live image.
 */
bool	erx_file_image_end(erx_file_core_t *, uint64_t label);

/*
 * Steps a program's message, msg_len bytes received through the gate with
 * label: its call word, then its record's head, whose tail lies in the
 * request slot's data slot.  r and copy, ERX_FILE_COPY_MAX bytes, are the
 * caller's room for the decoded record, which a carry hands on.  A step
 * that answers wait changes only the slot and the record's entry; a step
 * that answers anything else changes nothing.
 */
void	erx_file_step(erx_file_core_t *, uint64_t label, const void *msg, size_t msg_len, erx_file_record_t *r,
	    uint8_t *copy, erx_file_answer_t *a);

/*
 * Takes owner's reply to the record in flight tag names, of operation op:
 * its head, head_len bytes, and the slot of slot_len bytes its tail lies
 * in, 8-byte aligned and read in whole words as the record decoder reads a
 * slot (erx_file_record_decode); out and copy, ERX_FILE_COPY_MAX bytes, are the caller's room for it.
 * A reply to an attached record is held to it and to its data slot and
 * published into its image's slot and cell, and *ring is the label of the
 * image whose doorbell to ring; a detached record's reply is not read, the
 * record is finished with nothing written, and *ring is 0.  False drops the
 * reply, counted, and changes nothing else: no live entry of that
 * generation, another owner or operation, a slot not 8-byte aligned, or a
 * reply its record refuses,
 * which leaves the record waiting for a reply it takes.
 */
bool	erx_file_reply(erx_file_core_t *, uint32_t owner, erx_file_tag_t tag, uint16_t op, const void *head,
	    size_t head_len, const void *slot, size_t slot_len, erx_file_reply_t *out, uint8_t *copy, uint64_t *ring);

/*
 * Gives a client domain's record lane, whose server end is end and whose
 * peer is domain, a caller's entry, and writes its label.  False when no
 * index is free, or domain already has a live lane: two domains have one
 * connection.
 */
bool	erx_file_lane_up(erx_file_core_t *, erx_file_lane_server_t *end, uint64_t domain, uint64_t *label);

/*
 * Ends the lane with label (connection_down): its records in flight lose
 * their destination, every grant row made on it becomes ending, as at
 * erx_file_revoke, queuing end records, and the opens an ended owner left on
 * it go.  After it returns the core writes nothing into the lane.  *port
 * says whether it queued.  False when label names no live lane.
 */
bool	erx_file_lane_down(erx_file_core_t *, uint64_t label, bool *port);

/*
 * Looks at position of the lane with label and steps what it finds: a record
 * that fails a check of "What the core compares" is answered its errno on
 * the lane at once; one that passes takes an entry among the records in
 * flight and is carried, into out, with r, which points into bytes and copy
 * (erx_file_lane_take), which the caller keeps until the record is
 * answered; the cancel of a record carried is handed on as a cancel of its
 * tag.
 */
erx_file_lane_then_t	erx_file_lane_step(erx_file_core_t *, uint64_t label, uint32_t position, uint8_t *bytes,
    uint8_t *copy, erx_file_record_t *r, erx_file_carry_t *out);

/* Gives an owner a row and writes its number, never 0, the session's, nor one given before.  False when none is free. */
bool	erx_file_owner_start(erx_file_core_t *, uint32_t *owner);

/*
 * Ends owner (docs/design-file-requests.md, "An owner's end"): its records
 * in flight from lanes are answered EIO, its end records still queued are
 * dropped, and every grant and open row of it ends in this step: the word of
 * each that still holds one is queued free, for erx_file_next to hand back,
 * and each row goes once its word is taken, a grant once its table is empty
 * too.  Its grants' numbers name nothing from then (EACCES) and its opens'
 * numbers no open (EIO, a close ok).  ring, with room for a label of each
 * lane of the core's shape, gets the label of each lane it wrote an EIO
 * into, once, *nring of them, whose bells the caller rings, and *port says
 * whether it queued.  False when owner names no live owner, with nothing
 * changed.
 */
bool	erx_file_owner_end(erx_file_core_t *, uint32_t owner, uint64_t *ring, uint32_t *nring, bool *port);

/*
 * erx_file:grant/5: makes a grant row of owner on the live lane of client
 * domain, with rights, its root's qid path root and word, and writes its
 * number, drawn from the core's counter.  0; ENOTCONN when domain has no
 * live lane; ENFILE when every grant row is taken; EINVAL when owner is not
 * live or rights is none of the three.  Nothing is made but at 0.
 */
int	erx_file_grant(erx_file_core_t *, uint32_t owner, uint64_t domain, erx_file_rights_t rights, uint64_t root,
    uint64_t word, uint64_t *number);

/*
 * erx_file:revoke/2: makes owner's grant number ending, queuing an end
 * record for each of its live owner opens, and its own once it has no open.
 * 0, or EACCES when number names no live grant of owner.  *port says
 * whether it queued.
 */
int	erx_file_revoke(erx_file_core_t *, uint32_t owner, uint64_t number, bool *port);

/*
 * erx_file:release/1 (docs/design-file-requests.md, "Idle rows give way to a
 * client's hold"): lets owner's least recently used idle node row go in this
 * step, one with no core open and no record on its row's open with the
 * owner, with no closing: done->back is its row's open's word, clunk, which
 * the owner clunks before it calls its core again.  False, with done->back
 * none, when owner has no idle row or is not live.
 */
bool	erx_file_release(erx_file_core_t *, uint32_t owner, erx_file_served_t *done);

/*
 * The port's input task: takes the next queued, oldest first, into out: an end record, its row's
 * word in out->back as clunk; or an ended owner's word alone, out->back
 * free and out->nwords 0, which the edge frees and hands no owner.  False
 * when nothing is queued.
 */
bool	erx_file_next(erx_file_core_t *, erx_file_carry_t *out);

/*
 * erx_file:reply/2 for a record carried from a lane or an end record: owner's
 * answer to tag, of operation op.  word is the word of the owner open the
 * answer makes, or of the open a rename_open moved, and NULL for an answer
 * that makes neither.  A client's record's reply is held to it as
 * erx_file_reply's is, and published on its lane with the number the core
 * gave an open it made; an end record's answer is not read and ends its
 * row.  An open answered after its grant or its lane ended is made ending:
 * its client is answered EIO and its word comes back by its end record.
 * done says which lane to ring and the word handed back, free: a
 * rename_open's old word while its open lives, or its new one after.  False
 * drops the reply, counted, as erx_file_reply does, when the answer and word
 * disagree on whether an open was made; an ok open with no qid breaks the
 * reply's form, which erx_file_reply_decode refuses.  A dropped reply takes
 * nothing: its word stays the edge's to let go of.
 */
bool	erx_file_serve_reply(erx_file_core_t *, uint32_t owner, erx_file_tag_t tag, uint16_t op, const void *head,
    size_t head_len, const void *slot, size_t slot_len, const uint64_t *word, erx_file_reply_t *out, uint8_t *copy,
    erx_file_served_t *done);

/* The replies erx_file_reply and erx_file_serve_reply dropped. */
uint64_t	erx_file_dropped(const erx_file_core_t *);

#endif /* !ERX_FILE_CORE_H */

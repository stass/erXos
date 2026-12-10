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
* queues of its own, or in the effects of erx_file_serve_reply or
* erx_file_release.
*
* Whatever a step gives its runtime, a program's or a lane's record, a
* cancel of one, an end record or a word, goes through the core's one
* hand-on queue, and the port's input task takes it by erx_file_next, in
* order, until it is empty.  A record waits there with the fields the
* decoder checked in its request slot's or lane position's room, and the
* bytes nothing checks in its caller's slot, which erx_file_next copies once
* into the message; a caller's end is queued behind its records, so the
* runtime lets the caller's memory go only after every one is taken.  Every
* step returns its effects (docs/design-file-requests.md, "A step's effects
* are its return value"), which its caller acts on after letting go of the
* lock; their port follows from the queue: it is set once each time the
* queue fills from empty.
*/

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include <erx/abi.h>
#include <erx/cdefs.h>
#include <erx/file_record.h>

typedef struct erx_file_core erx_file_core_t;
/* A lane's serving end (include/erx/file_lane.h). */
typedef struct erx_file_lane_server erx_file_lane_server_t;

/* The owner every record goes to: the session's own Erlang. */
#define ERX_FILE_OWNER_SESSION	0u
/* The owner of a caller's end, which goes to the runtime and names no owner. */
#define ERX_FILE_OWNER_NONE	UINT32_MAX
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

/* A step's answer to the gate: the reply head of size bytes. */
typedef struct erx_file_answer {
	uint64_t	head[ERX_FILE_REPLY_HEAD_MAX / 8];
	uint16_t	size;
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
	ERX_FILE_END_NODE,	/* a node row: the close of its row's open, once nothing rests on the row */
	ERX_FILE_END_CALLER	/* a caller's end, for the runtime and no owner: it lets the caller's memory go */
} erx_file_end_t;

/*
 * What erx_file_next hands on to an owner: tag, which the owner hands back
 * with its answer, op, the record's operation, ERX_FILE_OP_CANCEL for a
 * cancel of the record tag names, which has no answer, the record as
 * decoded for a program's or a client's record and NULL otherwise, and the
 * owner words of the places a client's record reached, its grant's first
 * and then each open's.  An end record of an open carries its grant's word
 * and the open's, of a grant the grant's, of a node row its row's open's.
 * back is the word handed back: an end record's row's and a client's
 * close's open's, as clunk; or an ended owner's word, as free.  A caller's
 * end names its caller's label in caller, and nothing else: the port driver
 * unmaps that image's data area, or the runtime lets that lane go, only then.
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
	uint64_t			caller;
} erx_file_carry_t;

/*
 * A request slot's or lane position's room (docs/design-file-requests.md, "A
 * record keeps what was checked; its bytes stay in its slot"): the fields
 * the decoder copied and checked of the record in flight there, whose head
 * and spans its entry among the records in flight keeps.
 */
typedef struct erx_file_room {
	uint8_t			copy[ERX_FILE_RECORD_COPY_MAX];
} erx_file_room_t;

/*
 * The input task's message, which erx_file_next writes: what it hands on,
 * and for a record, which carry.record points to, the record with its copies
 * in copy and the bytes of the fields nothing checks, a write's, at their
 * places in bytes, copied once from its caller's slot.  The rest of bytes is
 * zero: extent is how far bytes was written, and a message starts zero-filled.
 */
typedef struct erx_file_message {
	erx_file_carry_t	carry;
	erx_file_record_t	record;
	uint8_t			copy[ERX_FILE_RECORD_COPY_MAX];
	uint8_t			bytes[ERX_PROG_DATA_SLOT_BYTES];
	uint32_t		extent;
} erx_file_message_t;

/*
 * A step's effects, which its caller does after letting go of the lock: ok,
 * whether the call did what it names, as each call says; port, trigger the
 * core's port, set only by the one exit every step leaves through, when the
 * queue holds something and the port has not been told of it since
 * erx_file_next last found it empty; ring, the label of the image or lane
 * whose doorbell to ring, 0 for none; and back, a word handed back, as
 * erx_file_serve_reply and erx_file_release say.
 */
typedef struct erx_file_effects {
	bool		ok;
	bool		port;
	uint64_t	ring;
	erx_file_back_t	back;
} erx_file_effects_t;

#define	ERX_FILE_EFFECTS	ERX_WARN_UNUSED_RESULT erx_file_effects_t

/* The bytes of a core of that shape, which erx_file_core_init lays out. */
size_t	erx_file_core_size(const erx_file_shape_t *);

/*
 * Lays a core of shape out in mem, erx_file_core_size(shape) bytes aligned
 * for any type.  An image's incarnation, its gate's label,
 * is its generation shifted past its 16-bit index, and every label is below
 * label_end: an index whose next generation would reach label_end >> 16 is
 * retired and never given out again; a lane's label likewise, from the same
 * table.  Past its head mem is zero-filled, as fresh anonymous memory is; init writes
 * the block but the open rows, the node rows and the rooms, which are written only as
 * they are reached, so a row never written reads as free.  NULL when images and lanes together are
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
 * and their replies, when they come, are finished with nothing written; each
 * that has no cancel yet gets one, queued behind it, and the image's end is
 * queued behind them all.  After it returns the core writes nothing into the
 * image's area, and reads from it only the bytes of its records still
 * queued, until erx_file_next hands on its end.  ok false when label names
 * no live image.
 */
ERX_FILE_EFFECTS	erx_file_image_end(erx_file_core_t *, uint64_t label);

/*
 * Steps a program's message, msg_len bytes received through the gate with
 * label, answering the gate in a: its call word, then its record's head,
 * whose tail lies in the request slot's data slot.  A record that runs is
 * decoded, its checked copies into its slot's room, and queued for its owner, answered wait; a
 * cancel of a record waiting is queued behind it, answered 0.  A step that
 * answers wait changes only the slot, its room and the record's entry; a
 * step that answers anything else changes nothing but a cancel's queuing.
 */
ERX_FILE_EFFECTS	erx_file_step(erx_file_core_t *, uint64_t label, const void *msg, size_t msg_len,
    erx_file_answer_t *a);

/*
 * Takes owner's reply to the record in flight tag names, of operation op,
 * once erx_file_next has handed it on: its head, head_len bytes, and the
 * slot of slot_len bytes its tail lies in, 8-byte aligned and read in whole
 * words as the record decoder reads a slot (erx_file_record_decode); out
 * and copy, ERX_FILE_COPY_MAX bytes, are the caller's room for it.  A reply
 * to an attached record is held to it and to its data slot and published
 * into its image's slot and cell, and ring is the label of the image whose
 * doorbell to ring; a detached record's reply is not read, the record is
 * finished with nothing written, and ring is 0.  ok false drops the reply,
 * counted, and changes nothing else: no live entry of that generation
 * handed on, another owner or operation, a slot not 8-byte aligned, or a
 * reply its record refuses, which leaves the record waiting for a reply it
 * takes.
 */
ERX_FILE_EFFECTS	erx_file_reply(erx_file_core_t *, uint32_t owner, erx_file_tag_t tag, uint16_t op,
    const void *head, size_t head_len, const void *slot, size_t slot_len, erx_file_reply_t *out, uint8_t *copy);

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
 * it go; each record in flight with no cancel yet gets one, and the lane's
 * end is queued behind them all.  After it returns the core writes nothing
 * into the lane, and reads from it only the bytes of its records still
 * queued, until erx_file_next hands on its end, at which the runtime lets
 * the lane go.  ok false when label names no live lane.
 */
ERX_FILE_EFFECTS	erx_file_lane_down(erx_file_core_t *, uint64_t label);

/*
 * Looks at position of the lane with label and steps what it finds: a record
 * that fails a check of "What the core compares" is answered its errno on
 * the lane at once, ring the lane's label; one that passes takes an entry
 * among the records in flight, its checked copies in the position's room,
 * into which erx_file_lane_take copied them, and is queued for its owner; the cancel of
 * a record queued or handed on is queued behind it, as is a record's that
 * came with its record.  ok says whether it queued a record or a cancel.
 */
ERX_FILE_EFFECTS	erx_file_lane_step(erx_file_core_t *, uint64_t label, uint32_t position);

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
 * into, once, *nring of them, whose bells the caller rings.  ok false when
 * owner names no live owner, with nothing changed.
 */
ERX_FILE_EFFECTS	erx_file_owner_end(erx_file_core_t *, uint32_t owner, uint64_t *ring, uint32_t *nring);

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
 * ok false, EACCES, when number names no live grant of owner.
 */
ERX_FILE_EFFECTS	erx_file_revoke(erx_file_core_t *, uint32_t owner, uint64_t number);

/*
 * erx_file:release/1 (docs/design-file-requests.md, "Idle rows give way to a
 * client's hold"): lets owner's least recently used idle node row go in this
 * step, one with no core open and no record on its row's open with the
 * owner, with no closing: back is its row's open's word, clunk, which the
 * owner clunks before it calls its core again.  ok false, with back none,
 * when owner has no idle row or is not live.
 */
ERX_FILE_EFFECTS	erx_file_release(erx_file_core_t *, uint32_t owner);

/*
 * The port's input task: writes the next queued, oldest first, into m,
 * under the core's lock: a record, m->carry.record pointing at m->record,
 * its copies from its room and its unchecked bytes copied once from its
 * caller's slot; a cancel; an end record, its row's word in back as clunk;
 * an ended owner's word alone, back free and nwords 0, which the edge frees
 * and hands no owner; or a caller's end, which the edge hands its runtime.
 * m starts zero-filled and is written only here.  A cancel whose record was answered meanwhile is
 * freed and passed over.  False when nothing is queued, which clears the
 * port's told mark, so the next step that queues triggers it again.
 */
bool	erx_file_next(erx_file_core_t *, erx_file_message_t *m);

/*
 * erx_file:reply/2 for a record carried from a lane or an end record: owner's
 * answer to tag, of operation op.  word is the word of the owner open the
 * answer makes, or of the open a rename_open moved, and NULL for an answer
 * that makes neither.  A client's record's reply is held to it as
 * erx_file_reply's is, and published on its lane with the number the core
 * gave an open it made; an end record's answer is not read and ends its
 * row.  An open answered after its grant or its lane ended is made ending:
 * its client is answered EIO and its word comes back by its end record.
 * ring is the lane to ring and back the word handed back, free: a
 * rename_open's old word while its open lives, or its new one after.  ok
 * false drops the reply, counted, as erx_file_reply does, when the answer
 * and word disagree on whether an open was made; an ok open with no qid
 * breaks the reply's form, which erx_file_reply_decode refuses.  A dropped
 * reply takes nothing: its word stays the edge's to let go of.
 */
ERX_FILE_EFFECTS	erx_file_serve_reply(erx_file_core_t *, uint32_t owner, erx_file_tag_t tag, uint16_t op,
    const void *head, size_t head_len, const void *slot, size_t slot_len, const uint64_t *word,
    erx_file_reply_t *out, uint8_t *copy);

/* The replies erx_file_reply and erx_file_serve_reply dropped. */
uint64_t	erx_file_dropped(const erx_file_core_t *);

#endif /* !ERX_FILE_CORE_H */

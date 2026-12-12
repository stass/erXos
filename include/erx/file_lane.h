/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

#ifndef ERX_FILE_LANE_H
#define ERX_FILE_LANE_H

/*
 * A pair of record lanes between a client's file core and a serving core
 * (docs/design-file-requests.md, "Crossings", "Record lanes" to "A
 * generation never wraps", and "Admission"; docs/design-domains.md,
 * "Record lanes").  The client's core writes records into its lane and
 * reads replies from the server's; the serving core reads records from the
 * client's lane and writes replies into its own.
 *
 * A lane is an erx_file_area_t of ERX_FILE_LANE_POSITIONS positions and as
 * many slots: a position is a reply cell, its head and then its sequence
 * word, and position i with slot i carries the record on entry i, or its
 * reply.  Entries 0 to ERX_FILE_RECORDS - 1 are the work pool and the rest
 * the wait pool.  The word is the entry's generation times two, plus one
 * once its record is cancelled; its writer stores it last, with release
 * order, and a reader loads it once, with acquire order, before it copies
 * anything it publishes.  A lane's tag is its position and generation.
 *
 * Each end is pure: it makes no kernel call, never waits and allocates
 * nothing; its memory is the block its caller hands it, and its caller
 * holds the one lock around every call and rings the peer's bell after a
 * call that wrote.  Everything of the peer's lane is untrusted: the one
 * lane reader loads each word once for each decision, copies a position's
 * head once into private memory with relaxed atomic loads (erx_shm_copy),
 * and decodes it with erx_file_record's decoder, whose tail pass reads the
 * position's slot in place: it copies each field it interprets once, the
 * same way, into the caller's copy buffer and checks the copy, and copies no
 * other byte.  A field it does not interpret, a write's bytes or a read's
 * data, its caller copies once from the slot to where it goes, with
 * erx_file_tail_write.  A peer that rewrites its lane meanwhile changes
 * only what is copied.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include <erx/abi.h>
#include <erx/file_core.h>
#include <erx/file_record.h>

/*
 * A lane's memory object, which the system domain makes with the connection
 * (docs/design-domains.md, "Record lanes"), is generated into
 * erx/file_record.h from its one derivation (RecordLayout.lane in
 * tools/lib/erx/abi_record_layout.rb), which the manifest's outer budgets
 * take too: ERX_FILE_LANE_POSITIONS positions, one for each work entry and
 * one for each wait entry, whose cells fill its first ERX_FILE_LANE_CELLS_BYTES,
 * and their slots following at that page boundary, ERX_FILE_LANE_BYTES in all.
 */
/* An entry's last generation: once its record's reply is taken, the entry retires. */
#define ERX_FILE_LANE_GENERATION_LAST	(UINT64_MAX >> 1)

/* The client's end: it sends records on its entries and takes their replies. */
typedef struct erx_file_lane_client erx_file_lane_client_t;
/* The serving core's end: it takes records at positions and answers them. */
typedef struct erx_file_lane_server erx_file_lane_server_t;

/* What the client's look at an entry found. */
typedef enum erx_file_lane_reply {
	ERX_FILE_LANE_NO_REPLY,		/* no reply to the entry's record: nothing changed */
	ERX_FILE_LANE_REPLIED		/* the reply is decoded; the entry is free, or retired */
} erx_file_lane_reply_t;

/* What the serving core's look at a position found. */
typedef enum erx_file_lane_take {
	ERX_FILE_LANE_NOTHING,		/* nothing to act on: nothing changed */
	ERX_FILE_LANE_RECORD,		/* a record, decoded and taken: the position is held */
	ERX_FILE_LANE_RECORD_CANCELLED,	/* a record and its cancel, taken together */
	ERX_FILE_LANE_CANCEL,		/* the cancel of the record held, once */
	ERX_FILE_LANE_REFUSED		/* a record the decoder refused, answered EINVAL at once */
} erx_file_lane_take_t;

/* The bytes of an end, which its init lays out. */
size_t	erx_file_lane_client_size(void);
size_t	erx_file_lane_server_size(void);

/*
 * Lays an end out in mem, its size's bytes aligned for any type, over out,
 * the lane it writes, and in, the lane it reads.  Each has
 * ERX_FILE_LANE_POSITIONS positions and slots, its slots ERX_PROG_DATA_SLOT_BYTES
 * each, 8-byte aligned, and every word of both lanes is 0, so every entry
 * starts at generation 0.  NULL when a lane is not of that shape.
 */
erx_file_lane_client_t	*erx_file_lane_client_init(void *mem, const erx_file_area_t *out, const erx_file_area_t *in);
erx_file_lane_server_t	*erx_file_lane_server_init(void *mem, const erx_file_area_t *out, const erx_file_area_t *in);

/* True when entry may carry a record: no record is on it and it is not retired. */
bool	erx_file_lane_free(const erx_file_lane_client_t *, uint32_t entry);

/*
 * Sends r, a record of the owner's form, on a free entry: its tail into
 * slot entry, from its copies and from slot, the slot r was decoded from;
 * its head into position entry; then the word of the entry's next
 * generation.  False, with nothing written, when the entry is not free or r
 * is not of the owner's form.
 */
bool	erx_file_lane_send(erx_file_lane_client_t *, uint32_t entry, const erx_file_record_t *r, const void *slot);

/*
 * Cancels the record on entry: writes the odd word and nothing else.  False
 * when there is none.  Its core decides which records it cancels: one on a
 * wait entry, or any at its caller's end.
 */
bool	erx_file_lane_cancel(erx_file_lane_client_t *, uint32_t entry);

/*
 * Looks at the server's word for entry, whose record in flight is r, and
 * takes the reply written for that record's generation alone: decodes it
 * against r into out, with copy, ERX_FILE_COPY_MAX bytes, the decoder's,
 * sets slot to the server's slot its tail lies in, and frees the entry, or
 * retires it at the last generation.  The tail's fields not copied stay in
 * that slot until the client sends on the entry again.
 * Any other word, and a reply r refuses, is dropped and counted, and the
 * record stays in flight; so is held on a wait entry, where it never
 * answers.  copy is not r's own copy, whose fields the reply is held to.
 */
erx_file_lane_reply_t	erx_file_lane_reply(erx_file_lane_client_t *, uint32_t entry, const erx_file_record_t *r,
    const void **slot, uint8_t *copy, erx_file_reply_t *out);

/* The words erx_file_lane_reply dropped. */
uint64_t	erx_file_lane_dropped(const erx_file_lane_client_t *);

/*
 * Looks at the client's word for position.  Idle there, at a generation
 * above the last it took, it copies the record's head and the fields the
 * decoder checks, into copy, ERX_FILE_RECORD_COPY_MAX bytes, decodes it in
 * the owner's form into r against the position's payload slot, where the
 * bytes nothing checks stay (erx_file_lane_slot), and holds the
 * position, or answers a record the decoder refuses EINVAL at once; a
 * cancel record is refused, since a cancel on a lane is its record's odd
 * word.  Holding a record, it acts on its cancel's word alone, once.  tag
 * is the record's, its position and generation, for a record, a refusal
 * and a cancel.  r's tail points into copy, which its caller keeps until
 * it answers the record.
 */
erx_file_lane_take_t	erx_file_lane_take(erx_file_lane_server_t *, uint32_t position, uint8_t *copy,
    erx_file_record_t *r, erx_file_tag_t *tag);

/*
 * The payload slot of position, ERX_PROG_DATA_SLOT_BYTES, which the client
 * writes: a record's bytes nothing checks are copied from it once, through
 * erx_shm_copy, while the record is held.
 */
const uint8_t	*erx_file_lane_slot(const erx_file_lane_server_t *, uint32_t position);

/*
 * Answers the record tag names, held at its position at its generation, with reply, as erx_file_reply_decode
 * gives it: its tail into slot position, from its copies and from slot, the
 * slot it was decoded from; its head into position; then the record's word.
 * The position is idle again.  False, with nothing written, when the
 * position holds no record of that generation: a late reply to a record
 * answered before never answers a later one.
 */
bool	erx_file_lane_answer(erx_file_lane_server_t *, erx_file_tag_t tag, const erx_file_reply_t *reply,
    const void *slot);

#endif /* !ERX_FILE_LANE_H */

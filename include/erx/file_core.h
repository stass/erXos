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
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include <erx/abi.h>
#include <erx/file_record.h>

typedef struct erx_file_core erx_file_core_t;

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

/* The bytes of a core of images images, which erx_file_core_init lays out. */
size_t	erx_file_core_size(uint32_t images);

/*
 * Lays a core of images images out in mem, erx_file_core_size(images)
 * bytes aligned for any type.  An image's incarnation, its gate's label,
 * is its generation shifted past its 16-bit index, and every label is below
 * label_end: an index whose next generation would reach label_end >> 16 is
 * retired and never given out again.  NULL
 * when images is 0 or past ERX_FILE_IMAGES_MAX, or label_end leaves no
 * generation.
 */
erx_file_core_t	*erx_file_core_init(void *mem, uint32_t images, uint64_t label_end);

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

/* The replies erx_file_reply dropped. */
uint64_t	erx_file_dropped(const erx_file_core_t *);

#endif /* !ERX_FILE_CORE_H */

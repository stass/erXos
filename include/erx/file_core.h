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
* The core holds its images' descriptions and /tmp's tree, whose pages come
* from its one reserve (docs/design-file-requests.md, "Descriptions" and
* "Trees"): an image's open names a description, which names a node of the
* tree or an owner open, a row of a grant's open table.  Until the resolver
* places a record's path for the step, every record a program sends goes to
* its session's Erlang, the owner ERX_FILE_OWNER_SESSION.
*
* At a server the core also serves its runtime's owners
* (docs/design-file-requests.md, "The serving core"): each client domain's
* record lane is a caller, as an image is; the owners write grant rows into
* the core and take them back; the core numbers each client domain's opens
* and makes the checks of "What the core compares" before a record reaches
* an owner.  Each grant, open and node row keeps an owner word the core never
* reads, handed to the owner with each record that reaches the row and
* handed back once, at the row's end: by an end record, a close the core
* queues of its own, in a place erx_file_serve_reply answers, or by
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
#include <erx/file_reserve.h>
#include <erx/resolve.h>
#include <erx/tmp_tree.h>

typedef struct erx_file_core erx_file_core_t;
/* A lane's serving end (include/erx/file_lane.h). */
typedef struct erx_file_lane_server erx_file_lane_server_t;
typedef struct erx_file_lane_client erx_file_lane_client_t;

/* The owner every record goes to: the session's own Erlang. */
#define ERX_FILE_OWNER_SESSION	0u
/* The owner of a caller's end, which goes to the runtime and names no owner. */
#define ERX_FILE_OWNER_NONE	UINT32_MAX
/* The most images a core holds: an image's index is the label's low 16 bits. */
#define ERX_FILE_IMAGES_MAX	65536u

/*
 * A program's data area (abi/protocols/prog.txt), the one statement of its
 * layout, which the session's port driver, the file thread and liberx's
 * program layer all read: its reply cells, a cell for each slot an area may
 * have, in whole pages, ERX_PROG_DATA_CELLS_BYTES, then its slots of
 * ERX_PROG_DATA_SLOT_BYTES each, 8-byte aligned, since the record decoder
 * reads a slot in whole words (erx_shm_copy).  Request slot i is data slot i
 * and reply cell i.
 */
#define	ERX_PROG_DATA_CELLS_BYTES						\
	((ERX_PROG_DATA_SLOTS_MAX * ERX_FILE_CELL_BYTES + ERX_PAGE_SIZE - 1) /	\
	    ERX_PAGE_SIZE * ERX_PAGE_SIZE)

/* Where data slot slot starts in its area: slot is below ERX_PROG_DATA_SLOTS_MAX. */
static inline uint64_t
erx_file_area_slot_offset(uint64_t slot)
{
	return (ERX_PROG_DATA_CELLS_BYTES + slot * ERX_PROG_DATA_SLOT_BYTES);
}

/* The bytes of an area of nslots slots, 1 to ERX_PROG_DATA_SLOTS_MAX. */
static inline uint64_t
erx_file_area_bytes(uint64_t nslots)
{
	return (erx_file_area_slot_offset(nslots));
}

/* An image's data area as its session maps it, laid out as above. */
typedef struct erx_file_area {
	erx_file_cell_t	*cells;
	uint8_t		*slots;
	uint32_t	 nslots;
} erx_file_area_t;

/*
 * A namespace table as the core holds it (docs/design-file-requests.md,
 * "One resolver"): an immutable value its maker lays out and checks, as the
 * resolver trusts it, and hands in with holds 0.  holds is the core's
 * alone, written only under its lock: the images whose table it is and the
 * resolutions in flight over it.  The value stays the maker's to free
 * while the core holds it not at all: before a start or a replace takes it,
 * after one refuses it, and once a step's effects hand it back as let_go.
 */
typedef struct erx_file_ns {
	erx_ns_table_t			 table;
	const struct erx_file_provider	*providers;	/* one for each of table's entries */
	uint32_t			 holds;
} erx_file_ns_t;

/*
 * What an image starts with (docs/design-file-requests.md, "One resolver"):
 * its namespace table, never NULL, so no live image is without one; its
 * working directory, a place as the table's writer checks one, copied in;
 * and its user and group.
 */
typedef struct erx_file_start {
	erx_file_ns_t	*ns;
	erx_ns_names_t	 cwd;
	uint32_t	 uid;
	uint32_t	 gid;
} erx_file_start_t;

/*
 * The area of nslots slots its session mapped at base, bytes long, in *area:
 * ERX_OK; ERX_EINVAL, with *area untouched, for nslots outside 1 to
 * ERX_PROG_DATA_SLOTS_MAX or bytes other than erx_file_area_bytes(nslots).
 */
int	erx_file_area_of(void *base, uint64_t bytes, uint32_t nslots, erx_file_area_t *area);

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
 * the node table, which every owner's fills share; and opens the rows of the
 * image open table, which every image's opens share, and as many
 * descriptions.  A program's image, one whose owner is not
 * ERX_FILE_OWNER_SESSION, holds at most image_opens of them, never 0 where
 * opens is not, and the programs together hold at most opens less
 * erlang_reserve, the rows only the session's Erlang takes, which holds the
 * rest of the table without a limit of its own; and servers, the other
 * domains' serving cores it reaches over record lanes, at most
 * ERX_FILE_SERVERS_MAX.  A session's core has no lanes or nodes, and a
 * server's with no programs no images or opens.
 */
typedef struct erx_file_shape {
	uint32_t	images;
	uint32_t	lanes;
	uint32_t	owners;
	uint32_t	grants;
	uint32_t	nodes;
	uint32_t	opens;
	uint32_t	image_opens;
	uint32_t	erlang_reserve;
	uint64_t	label_end;
	uint32_t	servers;
} erx_file_shape_t;

/* The most servers a core is laid out with: a step's bells name each by one bit. */
#define ERX_FILE_SERVERS_MAX	64u

/* The most image opens a core is laid out with: an image open's number holds its index in its low 32 bits. */
#define ERX_FILE_IMAGE_OPENS_MAX	(UINT32_C(1) << 24)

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
 * The most owners a core is laid out with: each has a queue id past the
 * descriptions', and an owner's number is found among them by a scan.
 */
#define ERX_FILE_OWNERS_MAX	(1u << 16)

/*
 * A word the core hands back, with its kind, which only the core knows
 * (docs/design-file-requests.md, "A word comes back once, with what to do
 * with it"): clunk, which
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

/*
 * A word handed in (docs/design-file-requests.md, "A word handed in is
 * answered where it was handed in"): word, the edge's copy, and back, the
 * core's answer in that place, which the edge reads once the call returns:
 * none while the core keeps the word, or the word that leaves through this
 * place, with its kind.  Every call that takes it sets back first to none,
 * and answers it at most once more.
 */
typedef struct erx_file_given {
	uint64_t	word;
	erx_file_back_t	back;
} erx_file_given_t;

/*
 * A reply's offer in C (docs/design-file-requests.md, "A reply's offer in
 * C"), which the edge of reply/2 builds from the owner's terms outside the
 * lock and nothing but the calling thread writes: the fills its step read,
 * in the reply's order, and its change report.  The bytes it references are
 * the owner's binaries.  The core writes only the back of each given place.
 */

/* What a fill's row's open has: no access, or read. */
typedef enum erx_file_fill_access {
	ERX_FILE_FILL_NONE,
	ERX_FILE_FILL_READ
} erx_file_fill_access_t;

/* A name's and a page record's cell, and a node row's own charge against its owner's share. */
#define ERX_FILE_FILL_CELL	384u
/* A filled page's bytes, the block cache's binary. */
#define ERX_FILE_FILL_PAGE	4096u
/* The longest name of a complete directory. */
#define ERX_FILE_FILL_NAME_MAX	255u

/* A name of a complete directory: its bytes in the owner's binary, and the node it leads to. */
typedef struct erx_file_fill_name {
	const uint8_t	*bytes;
	uint32_t	 len;
	uint8_t		 type;
	uint64_t	 path;
} erx_file_fill_name_t;

/* A filled page: its index in the file, its ERX_FILE_FILL_PAGE bytes, and its word, the binary's. */
typedef struct erx_file_fill_page {
	uint64_t		 index;
	const uint8_t		*bytes;
	erx_file_given_t	 word;
} erx_file_fill_page_t;

/*
 * A fill: the node's qid path; its row's open, whose word is 0 when the
 * owner's set already holds the node; that open's access, an
 * erx_file_fill_access_t; the node's attributes, in the generated C form of
 * protocols/file.txt's attr, whose qid's path must be the fill's; whether
 * its names are complete, and if so nnames names; and npages pages.
 */
typedef struct erx_file_fill {
	uint64_t			 path;
	erx_file_given_t		 open;
	uint8_t				 access;
	erx_file_attr_t			 attr;
	bool				 complete;
	uint32_t			 nnames;
	const erx_file_fill_name_t	*names;
	uint32_t			 npages;
	erx_file_fill_page_t		*pages;
} erx_file_fill_t;

/* A change report: whole, every node of the owner's tree, or npaths qid paths. */
typedef struct erx_file_report {
	bool		 whole;
	uint32_t	 npaths;
	const uint64_t	*paths;
} erx_file_report_t;

typedef struct erx_file_offer {
	uint32_t		 nfills;
	erx_file_fill_t		*fills;
	erx_file_report_t	 report;
} erx_file_offer_t;

/* What an end record ends. */
typedef enum erx_file_end {
	ERX_FILE_END_NONE,	/* a client's record, not an end record */
	ERX_FILE_END_OPEN,	/* an owner open: a close of its own, or the client's close */
	ERX_FILE_END_GRANT,	/* a grant, once its last open has ended */
	ERX_FILE_END_NODE,	/* a node row: the close of its row's open, once nothing rests on the row */
	ERX_FILE_END_CALLER,	/* a caller's end, for the runtime and no owner: it lets the caller's memory go */
	ERX_FILE_END_DESCRIPTION /* a description's last share: the close of the owner open word[0] numbers, answered by nothing */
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
 * close's open's, as clunk; or an ended owner's word, as free.  caller is
 * the label of the image or lane a record or a cancel came from, whose
 * owner a session's port hands it to.  A caller's end names its caller's
 * label in caller, and nothing else: the core's port unmaps that image's
 * data area, or the runtime lets that lane go, only then.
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
 * whose doorbell to ring, 0 for none; bells, the servers whose bells to
 * ring, bit i for server i, set by the one exit for each server whose lane
 * the step wrote; lack, nonzero when the step answered
 * short, the pages the core's reserve lacks, the step having changed nothing
 * (erx_file_give, then the same step again); check, nonzero when the step
 * answered short for want of a release file's check, the file's index plus
 * one, the step having changed nothing (the runtime checks the file and sets
 * its flag, erx_release_fs_check_passed, then runs the same step again, or
 * answers EIO for a file the check refuses); and spare, the core's pages
 * past its keep, zeroed, for the caller to give back to the domain; and let_go,
 * a namespace table whose last hold the step let go, for the caller to free,
 * NULL for none (a step lets go of at most one).  A word
 * handed back is answered in the place it was handed in, never here.
 */
typedef struct erx_file_effects {
	bool			ok;
	bool			port;
	uint64_t		ring;
	uint64_t		bells;
	uint32_t		lack;
	uint32_t		check;
	erx_file_spare_t	spare;
	erx_file_ns_t		*let_go;
} erx_file_effects_t;

/* The pages the core's reserve keeps once a step is done: what one /tmp step takes (ERX_TMP_KEEP). */
#define ERX_FILE_KEEP	18u

#define	ERX_FILE_EFFECTS	ERX_WARN_UNUSED_RESULT erx_file_effects_t

/*
 * A session runtime's core (erx_file_thread.c): its programs' images and
 * their receivers, each an owner, its own Erlang as one image more, the
 * image open table every image's opens share, and /tmp's tree on the
 * core's reserve (docs/design-file-requests.md, "Trees"). It has no lanes,
 * grants or nodes, so it takes no fill. ERX_SESSION_FILE_IMAGES, twice the
 * programs quota (abi/erx_abi.txt), is one pool that a session's live
 * programs and those that ended with records in flight share, so a start
 * past it finds no index and is refused with ENOMEM. A receiver is a process with an image,
 * or one whose end the core's port has yet to report: its row outlives its
 * last image until that report, while the image's index is free at once, so
 * a start can find an index free and every row held by a handler still
 * ending. Twice as many owners as images leave room for those.
 *
 * Only a runtime whose domain holds a sub-space group starts programs, so
 * only its core has their images and receivers; every other runtime's core
 * holds its Erlang's image alone. On Fiasco every page of the core's block
 * is memory from its allocation, not from its first write, so the
 * programs' images, each with its request slots' records in flight and
 * their rooms, would cost a runtime that starts none nearly the whole of
 * erx_file_core_size.
 */
#define ERX_FILE_SESSION_IMAGES	(ERX_SESSION_FILE_IMAGES + 1)
#define ERX_FILE_SESSION_OWNERS	(2 * ERX_SESSION_FILE_IMAGES)

/* An image's index is its label's low 16 bits, so a core holds at most ERX_FILE_IMAGES_MAX. */
_Static_assert(ERX_FILE_SESSION_IMAGES <= ERX_FILE_IMAGES_MAX, "a session's images and its Erlang's past ERX_FILE_IMAGES_MAX");
_Static_assert(ERX_FILE_SESSION_OWNERS <= ERX_FILE_OWNERS_MAX, "a session's owners past ERX_FILE_OWNERS_MAX");

static inline erx_file_shape_t
erx_file_session_shape(bool programs)
{
	return ((erx_file_shape_t){ .images = programs ? ERX_FILE_SESSION_IMAGES : 1,
	    .owners = programs ? ERX_FILE_SESSION_OWNERS : 0, .opens = ERX_SESSION_FILE_OPENS,
	    /* A program's opens past its descriptors answer EMFILE; the programs' past the reserve, ENFILE. */
	    .image_opens = ERX_PROG_FDS_MAX, .erlang_reserve = ERX_SESSION_FILE_RESERVE,
	    .label_end = ERX_GATE_LABEL_END });
}

/* The bytes of a core of that shape, which erx_file_core_init lays out. */
size_t	erx_file_core_size(const erx_file_shape_t *);

/*
 * Lays a core of shape out in mem, erx_file_core_size(shape) bytes aligned
 * for any type.  An image's incarnation, its gate's label,
 * is its generation shifted past its 16-bit index, and every label is below
 * label_end: an index whose next generation would reach label_end >> 16 is
 * retired and never given out again; a lane's label likewise, from the same
 * table.  Past its head mem is zero-filled, as fresh anonymous memory is; init writes
 * the block but the open rows, the node rows, the rooms, the image opens and the descriptions, which are written only as
 * they are reached, so a row never written reads as free.  NULL when images and lanes together are
 * past ERX_FILE_IMAGES_MAX, the core has no caller, it has lanes but no
 * owner or grant row, owners is past ERX_FILE_OWNERS_MAX, grants past
 * ERX_FILE_GRANT_ROWS_MAX, nodes past
 * ERX_FILE_NODE_ROWS_MAX or a session's core has nodes, opens is past
 * ERX_FILE_IMAGE_OPENS_MAX or the core has opens but no image, or label_end
 * leaves no generation.
 */
erx_file_core_t	*erx_file_core_init(void *mem, const erx_file_shape_t *);

/*
 * Gives a core laid out by erx_file_core_init the runtime's release: fs, its
 * table, and base, the release's first byte as mapped, which a read copies
 * from (docs/design-file-requests.md, "Fixed trees").  Called once, before
 * any step; a core that has none answers resend for every path through a
 * release entry.  A release file's bytes reach no program before its flag in
 * fs is set: a step that meets a file whose flag is clear answers short
 * with the effects' check.
 */
struct erx_release_fs;
void	erx_file_core_release(erx_file_core_t *, const struct erx_release_fs *fs, const uint8_t *base);

/*
 * Gives an image an entry with its data area, area->nslots 1 to
 * ERX_PROG_DATA_SLOTS_MAX and its slots 8-byte aligned, and writes its
 * label; its records go to owner,
 * ERX_FILE_OWNER_SESSION or a live owner's number: in a session, the process
 * its port hands them to, whose end ends them (erx_file_owner_end).  Once
 * owner has ended, a record of the image that would run is answered EIO and
 * not queued.  An index is given out
 * again only once every record in flight from its last image is finished,
 * so a slot's record always finds an entry.  False when no index is free,
 * the area is not of that shape, or owner is not live, or start's table is
 * missing or held too often, or its working directory is longer than
 * ERX_PATH_MAX; the core takes a hold of the table only when it starts the
 * image.
 */
bool	erx_file_image_start(erx_file_core_t *, const erx_file_area_t *, uint32_t owner, const erx_file_start_t *start,
    uint64_t *label);

/*
 * Replaces the image's namespace table with ns, whole (docs/design-files.md,
 * "A program's window"): the image's later resolutions run over ns, and one
 * already in flight keeps the table it holds.  The old table's hold goes;
 * the effects' let_go is the old table when that was its last.  ok false,
 * and ns not taken, when label names no live image or ns is missing or held
 * too often.
 */
ERX_FILE_EFFECTS	erx_file_ns_replace(erx_file_core_t *, uint64_t label, erx_file_ns_t *ns);

/*
 * The image's working directory, which the core alone keeps
 * (docs/design-file-requests.md, "The working directory has one keeper,
 * the core"): erx_file_cwd_set makes place, plain names, the working
 * directory every later relative path of the image resolves from, for a
 * chdir its handler resolved (the cwd control); erx_file_place_get
 * copies it, or the place a directory's open holds, plain names, to out
 * and its length to *len, for its handler to resolve a path from (the
 * place control), *error EBADF for an open the image's table does not hold
 * and ENOTDIR for one that holds no place.  ok false, nothing changed,
 * when label names no live image or place is no place within
 * ERX_PATH_MAX.
 */
ERX_FILE_EFFECTS	erx_file_cwd_set(erx_file_core_t *, uint64_t label, erx_ns_names_t place);
ERX_FILE_EFFECTS	erx_file_place_get(erx_file_core_t *, uint64_t label, uint64_t open, char out[ERX_PATH_MAX],
	    size_t *len, int *error);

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
 * step that answers anything else changes nothing but a cancel's queuing,
 * and the opens, offsets and /tmp files of the records it answers itself,
 * at now, the runtime's clock in nanoseconds.
 */
ERX_FILE_EFFECTS	erx_file_step(erx_file_core_t *, uint64_t label, const void *msg, size_t msg_len,
    int64_t now, erx_file_answer_t *a);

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
 * erx_file_reply for a reply in one piece, len bytes of bytes: its head and
 * then its tail, as the session's Erlang encodes it.  The record in flight
 * tag names says where the head ends, from the reply's status word, and its
 * tail ends the bytes, so a reply cut short anywhere, or one with bytes past
 * its tail, is refused as erx_file_reply refuses a reply it cannot hold.
 */
ERX_FILE_EFFECTS	erx_file_reply_bytes(erx_file_core_t *, uint32_t owner, erx_file_tag_t tag, uint16_t op,
    const void *bytes, size_t len, erx_file_reply_t *out, uint8_t *copy);

/*
 * Gives a client domain's record lane, whose server end is end and whose
 * peer is domain, a caller's entry, and writes its label.  False when no
 * index is free, or domain already has a live lane: two domains have one
 * connection.
 */
bool	erx_file_lane_up(erx_file_core_t *, erx_file_lane_server_t *end, uint64_t domain, uint64_t *label);

/*
 * The client's side of record lanes (docs/design-file-requests.md,
 * "Record lanes" and "Admission"): erx_file_server_up makes end, the client
 * end of the lanes to domain's serving core, a server of the core and
 * writes its index; false when every server is live or domain has one
 * already.  Its entries are the domain's two pools there, and the core
 * is the one point that keeps them: a record past its pool waits in the
 * core, in order, and is sent when a reply frees an entry; no record is
 * refused for a pool.
 *
 * erx_file_server_look, at the server's bell, takes the reply on each
 * entry in flight, held to its record, publishes it to its caller and
 * frees the entry; a record its owner answered held, which only a work
 * entry answers, waits for a wait entry and goes again on one; then it
 * sends what waits on the entries freed.  ring receives, *nring long, the
 * label of each image whose doorbell to ring, each once, at most
 * ERX_FILE_LANE_POSITIONS.  An owner's end at the server reaches the
 * client as its EIO replies; no core arms a deadline of its own.
 *
 * erx_file_server_down ends the server, at the end of its domain or of the
 * connection: every record in flight there or waiting for an entry answers
 * EIO, and after it returns the core touches the lanes no more; ring as for
 * a look, at most the core's images.  Both are ok
 * false when server is not live.
 */
bool	erx_file_server_up(erx_file_core_t *, erx_file_lane_client_t *end, uint64_t domain, uint32_t *server);
ERX_FILE_EFFECTS	erx_file_server_look(erx_file_core_t *, uint32_t server, uint64_t *ring, uint32_t *nring);
ERX_FILE_EFFECTS	erx_file_server_down(erx_file_core_t *, uint32_t server, uint64_t *ring, uint32_t *nring);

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

/*
 * An owner's shape: its share, the bytes its fills may take; price, the
 * bytes it keeps for each row's open (docs/design-file-requests.md, "The
 * owner's share"); and names, whether its tree fills a directory's names,
 * which its tree's kind fixes: a tree whose names compare otherwise than as
 * bytes, as FAT's do, fills none, and the core takes no name fill from it.
 */
typedef struct erx_file_owner_shape {
	uint64_t	share;
	uint64_t	price;
	bool		names;
} erx_file_owner_shape_t;

/*
 * Gives an owner of shape sh a row and writes its number, never 0, the
 * session's, nor one given before.  False when none is free, or the price is
 * past the share or the share past half the 64-bit range, so no fill's
 * charge wraps.
 */
bool	erx_file_owner_start(erx_file_core_t *, const erx_file_owner_shape_t *sh, uint32_t *owner);

/* One page of ERX_FILE_RESERVE_PAGE bytes, aligned to its size, into the core's reserve, after a short answer. */
void	erx_file_give(erx_file_core_t *, void *page);

/*
 * Ends owner (docs/design-file-requests.md, "An owner's end"): its records
 * in flight from lanes and live images are answered EIO, those whose lane or
 * image ended are let go, its end records still queued are
 * dropped, and every grant and open row of it ends in this step: the word of
 * each that still holds one is queued free, for erx_file_next to hand back,
 * and each row goes once its word is taken, a grant once its table is empty
 * too.  Its grants' numbers name nothing from then (EACCES) and its opens'
 * numbers no open (EIO, a close ok).  ring, with room for a label of each
 * image and lane of the core's shape, gets the label of each it wrote an EIO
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
 * owner, with no closing: *back is its row's open's word, clunk, which the
 * owner clunks before it calls its core again.  ok false, with *back none,
 * when owner has no idle row or is not live.
 */
ERX_FILE_EFFECTS	erx_file_release(erx_file_core_t *, uint32_t owner, erx_file_back_t *back);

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
 * answer to tag, of operation op, and offer, its step's fills and report.
 * word is the word of the owner open the answer makes, or of the open a
 * rename_open moved, and NULL for an answer that makes neither.
 *
 * The step first checks offer whole and counts the cells its well-formed
 * fills could take, a fill that would carry their charges past owner's share
 * left out; when the core's reserve lacks the pages those cells need, it
 * answers short, lack the pages lacking, with nothing changed and every place
 * answered none.  Then a client's record's reply is held to it as
 * erx_file_reply's is, and published on its lane with the number the core
 * gave an open it made; an end record's answer is not read and ends its
 * row.  An open answered after its grant or its lane ended is made ending:
 * its client is answered EIO and its word comes back by its end record.
 * ring is the lane to ring.  ok false drops the reply, counted, as
 * erx_file_reply does, when the answer and word disagree on whether an open
 * was made; an ok open with no qid breaks the reply's form, which
 * erx_file_reply_decode refuses.
 *
 * Every place a word was handed in is answered once: word's none while a row
 * keeps it, and free for a rename_open's old word while its open lives, its
 * new one after, and the word of a dropped reply, which no row took, so an
 * open its answer made is the owner's to close; each fill not taken answers
 * its row's open clunk, when it came with one, and each of its pages free;
 * this core installs no fill, so every fill is answered as not taken.
 */
ERX_FILE_EFFECTS	erx_file_serve_reply(erx_file_core_t *, uint32_t owner, erx_file_tag_t tag, uint16_t op,
    const void *head, size_t head_len, const void *slot, size_t slot_len, erx_file_given_t *word,
    erx_file_offer_t *offer, erx_file_reply_t *out, uint8_t *copy);

/* The replies erx_file_reply and erx_file_serve_reply dropped. */
uint64_t	erx_file_dropped(const erx_file_core_t *);

/*
 * The entry an open resolved through, as its description keeps it: its
 * rights, narrowed, the description's authority; and dev, the number it
 * gives its tree.
 */
typedef struct erx_file_entry {
	erx_file_rights_t	rights;
	uint64_t		dev;
} erx_file_entry_t;

/*
 * The core's half of a table's entry (docs/design-file-requests.md, "One
 * resolver"): what serves it, a kind of abi/erx_abi.txt's
 * file_provider_kind; and its rights, narrowed, and the dev its files
 * report, which an open's description takes as its authority.
 */
/*
 * The dev of a fixed tree's files, ERX_FILE_PROVIDER_TMP, _RELEASE or _BIN
 * (docs/design-file-requests.md, "Fixed trees"): its kind's, one for each
 * tree, above 2^32 so no owner's tree, whose number erx_file_remote takes
 * from erlang:phash2/1, below 2^27, shares it.
 */
#define ERX_FILE_TREE_DEV(kind)	((UINT64_C(1) << 32) | (uint64_t)(kind))

typedef struct erx_file_provider {
	erx_file_provider_kind_t	kind;
	erx_file_entry_t	entry;
} erx_file_provider_t;

/*
 * A table and a start in the text the session's Erlang writes them in
 * (erx_program:start/1 and erx_program:replace_table/2): decimal words and
 * texts, each followed by one space, a text being its length in bytes, a
 * space and that many bytes.  A table is its count of entries, at most
 * ERX_NS_WHOLE_MAX, and, for each, its provider kind, rights, dev, mount
 * point and root, the dev 0 for a fixed tree, whose files' dev follows
 * from its kind (ERX_FILE_TREE_DEV); a start is
 * its user, group and working directory, then its table.  Every place is
 * checked as the resolver trusts it: at most ERX_NS_NAMES_MAX plain names
 * joined by single '/', within ERX_PATH_MAX.
 *
 * erx_file_ns_room is the bytes a table read from len bytes of text can
 * need.  erx_file_ns_read lays the table out in mem, mem_len bytes of at
 * least that and aligned for a pointer, its texts copied in, with holds 0,
 * and moves *at past it; NULL, with *at unmoved, for text of any other form.
 * erx_file_start_read does the same for a start, its table in mem and its
 * working directory pointing into mem.
 */
size_t		 erx_file_ns_room(size_t len);
erx_file_ns_t	*erx_file_ns_read(const char **at, const char *end, void *mem, size_t mem_len);
bool		 erx_file_start_read(const char **at, const char *end, void *mem, size_t mem_len,
		     erx_file_start_t *start);

/*
 * What a description or /tmp step answers beside its effects: error, 0 or
 * an errno, and 0 too when the step was short of pages (the effects' lack);
 * an open's number in the image's table; a getattr's attributes; the bytes
 * a read, a write or a readlink moved, or the rows a readdir filled; a
 * write's place, at, where its bytes went, the size for an append open; or
 * carry, the record goes to owner naming its owner open owner_open.
 */
typedef struct erx_file_tmp_answer {
	int		error;
	uint64_t	open;
	erx_tmp_attr_t	attr;
	uint64_t	count;
	uint64_t	at;
	bool		carry;
	uint32_t	owner;
	uint64_t	owner_open;
	enum erx_tmp_access access;	/* a share's: the description's, which the new open keeps */
} erx_file_tmp_answer_t;

/*
 * The core's steps on descriptions and /tmp's tree (erx_file_desc.c), which
 * erx_file_step runs once the resolver has placed a record: names are names
 * in /tmp's tree from its root, as the resolver hands them, looked up with
 * no link followed; label is the image that sends the record, and an open a
 * number of the core's image open table, which names nothing for another
 * image; rights is the authority the record's path resolved through.  now
 * is the time in nanoseconds.  erx_file_desc_owner makes the description of
 * the open number owner's answer made, which no other description names; a
 * description it refuses queues that open's close, so the owner's open
 * never outlives the answer that made it unnamed, unless no description row
 * is free to carry the close.
 */
/* An open of erx_file_tmp_open that makes its file when no name leads to one, beside the tree's ERX_TMP_O_ options. */
#define	ERX_FILE_O_CREAT	0x100u
_Static_assert((ERX_FILE_O_CREAT & ERX_TMP_O_ALL) == 0, "the create option is none of the tree's");

ERX_FILE_EFFECTS	erx_file_tmp_start(erx_file_core_t *, uint64_t cap, int64_t now);
ERX_FILE_EFFECTS	erx_file_tmp_open(erx_file_core_t *, uint64_t label, erx_ns_names_t names,
			    enum erx_tmp_access access, unsigned int options, uint32_t mode, erx_file_entry_t entry,
			    int64_t now, erx_file_tmp_answer_t *);
/*
 * The handler's open of a /tmp name it resolved (docs/design-file-requests.md,
 * "The handler's places"): below, names under the root of the tree entry whose mount
 * point is point in label's own table, opened as erx_file_tmp_open opens them with that
 * entry's rights and dev, installed in label's table and counted where its other opens
 * are; EINVAL for no tree entry at point and EISDIR for a directory, which stays the
 * handler's.
 */
ERX_FILE_EFFECTS	erx_file_tmp_open_at(erx_file_core_t *, uint64_t label, erx_ns_names_t point,
			    erx_ns_names_t below, enum erx_tmp_access access, unsigned int options, uint32_t mode,
			    int64_t now, erx_file_tmp_answer_t *);
ERX_FILE_EFFECTS	erx_file_desc_owner(erx_file_core_t *, uint64_t label, uint32_t owner, uint64_t number,
			    enum erx_tmp_access access, erx_file_entry_t entry, erx_file_tmp_answer_t *);
ERX_FILE_EFFECTS	erx_file_open_share(erx_file_core_t *, uint64_t label, uint64_t open, uint64_t to_label,
			    erx_file_tmp_answer_t *);
ERX_FILE_EFFECTS	erx_file_open_close(erx_file_core_t *, uint64_t label, uint64_t open, int64_t now,
			    erx_file_tmp_answer_t *);
ERX_FILE_EFFECTS	erx_file_open_getattr(erx_file_core_t *, uint64_t label, uint64_t open, int64_t now,
			    erx_file_tmp_answer_t *);
ERX_FILE_EFFECTS	erx_file_open_setattr(erx_file_core_t *, uint64_t label, uint64_t open,
			    const erx_tmp_changes_t *, int64_t now, erx_file_tmp_answer_t *);
ERX_FILE_EFFECTS	erx_file_tmp_getattr(erx_file_core_t *, uint64_t label, erx_ns_names_t names, int64_t now,
			    erx_file_tmp_answer_t *);
ERX_FILE_EFFECTS	erx_file_tmp_unlink(erx_file_core_t *, uint64_t label, erx_ns_names_t names,
			    enum erx_tmp_unlink kind, erx_file_rights_t rights, int64_t now, erx_file_tmp_answer_t *);


/*
 * The steps below on /tmp's tree and on opens, for the runtime's own Erlang,
 * beside those the gate's records run: mkdir makes a directory, rename moves
 * a name within the tree, readlink answers a link's text, setattr changes a
 * node's attributes with no open, symlink and link make a symbolic or a hard
 * link, statfs answers the tree's cap and holdings, read and write move
 * bytes of an open at an offset, and readdir lists a directory's open from a
 * cookie.  Each takes the room it fills; a read's is min(count,
 * ERX_TMP_READ_MAX) bytes, a readlink's ERX_PATH_MAX, and a readdir copies
 * each entry's name into its row, since the tree's bytes last only until
 * the next step.  count is a read's or write's bytes, readdir's rows.
 */
typedef struct erx_file_dirent {
	uint64_t	ino;
	uint64_t	seq;	/* the cookie the next page starts after */
	uint8_t		kind;	/* an enum erx_tmp_kind */
	uint8_t		len;
	char		name[ERX_NAME_MAX];
} erx_file_dirent_t;

ERX_FILE_EFFECTS	erx_file_tmp_mkdir(erx_file_core_t *, uint64_t label, erx_ns_names_t names, uint32_t mode,
			    erx_file_rights_t rights, int64_t now, erx_file_tmp_answer_t *);
ERX_FILE_EFFECTS	erx_file_tmp_rename(erx_file_core_t *, uint64_t label, erx_ns_names_t from, erx_ns_names_t to,
			    erx_file_rights_t rights, int64_t now, erx_file_tmp_answer_t *);
ERX_FILE_EFFECTS	erx_file_tmp_readlink(erx_file_core_t *, uint64_t label, erx_ns_names_t names, char *out,
			    int64_t now, erx_file_tmp_answer_t *);
ERX_FILE_EFFECTS	erx_file_tmp_setattr(erx_file_core_t *, uint64_t label, erx_ns_names_t names,
			    const erx_tmp_changes_t *, erx_file_rights_t rights, int64_t now, erx_file_tmp_answer_t *);
ERX_FILE_EFFECTS	erx_file_tmp_symlink(erx_file_core_t *, uint64_t label, erx_ns_names_t names, erx_tmp_bytes_t text,
			    erx_file_rights_t rights, int64_t now, erx_file_tmp_answer_t *);
ERX_FILE_EFFECTS	erx_file_tmp_link(erx_file_core_t *, uint64_t label, erx_ns_names_t from, erx_ns_names_t to,
			    erx_file_rights_t rights, int64_t now, erx_file_tmp_answer_t *);
ERX_FILE_EFFECTS	erx_file_tmp_statfs(erx_file_core_t *, uint64_t label, erx_tmp_statfs_t *, int64_t now,
			    erx_file_tmp_answer_t *);
ERX_FILE_EFFECTS	erx_file_open_read(erx_file_core_t *, uint64_t label, uint64_t open, int64_t offset, void *out,
			    uint64_t count, int64_t now, erx_file_tmp_answer_t *);
ERX_FILE_EFFECTS	erx_file_open_write(erx_file_core_t *, uint64_t label, uint64_t open, int64_t offset,
			    const void *data, uint64_t count, int64_t now, erx_file_tmp_answer_t *);
ERX_FILE_EFFECTS	erx_file_open_readdir(erx_file_core_t *, uint64_t label, uint64_t open, int64_t offset,
			    erx_file_dirent_t *out, uint64_t count, int64_t now, erx_file_tmp_answer_t *);

#endif /* !ERX_FILE_CORE_H */

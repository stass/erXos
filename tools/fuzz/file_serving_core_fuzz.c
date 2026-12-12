/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * Fuzz target "the serving core's step" (docs/design-file-requests.md, the
 * fuzz targets' table): records from three client domains through their
 * lanes, getattrs, opens, reads, closes, writes and mkdirs through grants
 * rooted at three directories with either rights, with the stand-in owner's
 * answers, fills, change reports and drops of resident nodes between them.
 * The owner's tree is the oracle: eight nodes, three directories and five
 * files whose contents follow from their path and version, which the owner
 * moves, unlinks and rewrites only in an answer that reports the change, so
 * its state is the one any answer may come from.  After every step:
 *
 *   - every answer the core gives itself is the tree's for the same place:
 *     the attributes of the node a walk reaches, ENOENT for a first name a
 *     directory lacks, the bytes of a read, an open of the node walked to;
 *   - no client is answered, and no record handed on, through a grant that
 *     is not its own live grant, nor through an open that is not its own
 *     live open, and no write passes a read-only grant;
 *   - a refill not taken has let its row's old values go all the same, and
 *     nothing is answered from that row until a later fill of the node is
 *     taken;
 *   - the owner's charge is its recount and within its share;
 *   - and at the end every word the owner handed in came back exactly once
 *     and every row is free.
 *
 * The input is read front to back through one cursor: an event is its kind's
 * byte and then the bytes that kind reads, one byte for each field, and past
 * the input's end every byte reads zero.  An event that cannot run stops
 * reading where it found it cannot, and the next event starts there.
 */

#include <errno.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#include <erx/file_core.h>
#include <erx/file_lane.h>

#include "erx_file_core_impl.h"
#include "file_serve_charge.h"
#include "file_serve_edge.h"
#include "file_serve_msgs.h"

int LLVMFuzzerTestOneInput(const uint8_t *, size_t);

#define	REQUIRE		EDGE_REQUIRE
#define	POS		EDGE_POS
#define	SLOT		EDGE_SLOT
#define	DOMAINS		3
/* The owner's share: small, so fills cross it and the share evicts. */
#define	SHARE		(48u * 1024)
#define	GRANTS		64
#define	OPENS		256
#define	PENDING		1024
/*
 * The tree: node 0 the root, 1 and 2 directories, 3 to 7 files, node i at
 * qid path PATH0 + i, each name one letter from 'a'.
 */
#define	TNODES		8
#define	TDIRS		3
#define	PATH0		100u
#define	NAMES		4
#define	FILLS		3
#define	FILL_PAGES	3
#define	PRICE		64
/* Every fill of an offer fits the share, so none is refused for its size. */
_Static_assert(FILLS * (ERX_FILE_FILL_CELL + PRICE + FILL_PAGES *
    (ERX_FILE_FILL_CELL + ERX_FILE_FILL_PAGE)) <= SHARE, "an offer fits");
/* A qid on the wire: its type, version and path. */
#define	QID		13

/* The input, read a byte at a time; past its end every byte is zero. */
typedef struct cursor {
	const uint8_t	*at;
	size_t		left;
} cursor_t;

enum event {
	EVENT_GRANT,
	EVENT_REVOKE,
	EVENT_SEND,
	EVENT_ANSWER,
	EVENT_LANE,
	EVENT_DROP,
	EVENTS
};

enum send {
	SEND_GETATTR,
	SEND_OPEN,
	SEND_READ,
	SEND_CLOSE,
	SEND_WRITE,
	SEND_MKDIR,
	SENDS
};

/* What an owner's answer changes in its tree, and reports. */
enum change {
	CHANGE_NONE,
	CHANGE_REWRITE,
	CHANGE_MOVE,
	CHANGE_UNLINK,
	CHANGE_WHOLE,
	CHANGES
};

/* The drops of resident nodes an owner's edge makes. */
enum drop {
	DROP_IDLE,
	DROP_RELEASE,
	DROP_EMPTY,
	DROPS
};

/* A fill's byte: which of its first pages it carries, and two flags. */
enum fill_bits {
	FILL_PAGE_BITS = 7,
	FILL_COMPLETE = 8,	/* a directory's fill names every child */
	FILL_UNREAD = 16	/* a file's fill names no reading */
};

/* Whether the core took a fill, as its answers in the fill's places say. */
typedef enum took {
	TOOK_NO,
	TOOK_YES,
	TOOK_UNKNOWN		/* a fill with no open and no pages says nothing */
} took_t;

/* What the last fill the core took of each file named of reading. */
enum named {
	NAMED_NO,
	NAMED_READ,
	NAMED_UNKNOWN
};

/*
 * One owner node of the oracle tree: its directory and name there, or none,
 * and its contents' version and size.
 */
typedef struct tnode {
	int8_t		parent;		/* -1: no name leads to it */
	uint8_t		name;		/* 'a' + name */
	uint32_t	version;
	uint64_t	size;
} tnode_t;

/* What a word the owner handed in stands for. */
enum word_kind {
	W_GRANT,
	W_OPEN,
	W_NODE,
	W_PAGE
};

typedef struct word {
	enum word_kind	kind;
	uint8_t		node;		/* a node row's open: its tree node */
	uint64_t	grant;		/* an owner open: its grant's word */
	uint8_t		*bytes;		/* a page's bytes, live while held */
} word_t;

/* A grant as the oracle keeps it: live until revoked or its lane ends. */
typedef struct tgrant {
	bool		live;
	uint8_t		lane, root, rights;
	uint64_t	label, word, number;
} tgrant_t;

/*
 * An open a client was answered, the core's or the owner's: live until
 * closed or its grant or lane ends.
 */
typedef struct topen {
	bool		live;
	uint8_t		lane, node, access;
	uint32_t	grant;
	uint64_t	label, number;
} topen_t;

/* A record a client sent, as the oracle reads it: its one place and ask. */
typedef struct sent {
	uint16_t	op;
	uint8_t		access;
	uint8_t		kind;		/* its place's kind */
	uint8_t		nnames;
	uint8_t		names[2];
	uint64_t	number;		/* its place's number */
	uint64_t	offset;
	uint32_t	count;
} sent_t;

/* Where a record's place leads: its grant, its open, and the walk's start. */
typedef struct place_at {
	int		grant;		/* -1: not the client's own live place */
	int		open;		/* -1: the place is a grant */
	uint32_t	start;
} place_at_t;

/*
 * A record handed on to the owner, with the lane entry its reply reaches
 * while that lane lives.
 */
typedef struct pend {
	erx_file_carry_t	carry;
	sent_t			sent;
	uint32_t		lane, entry;
	uint64_t		label;
} pend_t;

/* An open the owner answers: its node, its grant, its qids' bytes. */
typedef struct opened {
	uint32_t	node, grant, qids_len;
} opened_t;

static const char *const name_of[5] = { "a", "b", "c", "d", "e" };

static erx_file_core_t *core;
static uint32_t owner;
static bool triggered;
static edge_lane_t lanes[DOMAINS];
static sent_t sents[DOMAINS][POS];
/* Whether each entry's record waits at the owner, whose answer is its one. */
static bool at_owner[DOMAINS][POS];
static enum named named[TNODES];
/* Whether each node's row was left without values by a refill not taken. */
static bool emptied[TNODES];
static tnode_t tree[TNODES];
static edge_ledger_t ledger;
static word_t words[EDGE_WORDS];
static tgrant_t grants[GRANTS];
static uint32_t ngrants;
static topen_t opens[OPENS];
static uint32_t nopens;
static pend_t pending[PENDING];
static uint32_t npending;
/* The word of each node's row open the owner handed in, or 0 once back. */
static uint64_t held[TNODES];
/* The server's slot the last reply a client read lies in, and the decoder's copy. */
static const void *reply_slot;
static uint8_t reply_copy[ERX_FILE_COPY_MAX];

static uint8_t
take(cursor_t *in)
{
	if (in->left == 0)
		return (0);
	in->left--;
	return (*in->at++);
}

static bool
is_dir(uint32_t i)
{
	return (i < TDIRS);
}

/*
 * Node i's byte at offset at, from its path, version and offset mixed, so no
 * two places in a file repeat a pattern a misplaced read could match.
 */
static uint8_t
content(uint32_t i, uint64_t at)
{
	uint64_t x = (at + 1) * UINT64_C(0x9e3779b97f4a7c15);

	x ^= (uint64_t)i << 40 | tree[i].version;
	x ^= x >> 29;
	x *= UINT64_C(0xbf58476d1ce4e5b9);
	return ((uint8_t)(x >> 56));
}

static uint64_t
word_new(word_t w)
{
	uint64_t n = edge_word_new(&ledger);

	words[n] = w;
	return (n);
}

/* A word back, once: a node row's open lets its node go from the owner. */
static void
word_back(uint64_t w)
{
	edge_word_back(&ledger, w);
	if (words[w].kind == W_NODE && held[words[w].node] == w)
		held[words[w].node] = 0;
	free(words[w].bytes);
	words[w].bytes = NULL;
}

/* The oracle's tree as the owner starts it. */
static void
tree_start(void)
{
	static const tnode_t start[TNODES] = {
		{ -1, 0, 1, 0 }, { 0, 0, 1, 0 }, { 0, 1, 1, 0 },
		{ 0, 2, 1, 5000 }, { 1, 0, 1, 100 }, { 1, 1, 1, 9000 },
		{ 2, 0, 1, 0 }, { 0, 3, 1, 4096 }
	};

	memcpy(tree, start, sizeof(tree));
}

/* The child of directory d named name, or -1. */
static int
child(uint32_t d, uint8_t name)
{
	for (uint32_t i = 1; i < TNODES; i++)
		if (tree[i].parent == (int8_t)d && tree[i].name == name)
			return ((int)i);
	return (-1);
}

/* Whether node a is d or below it: a move of d under a would make a cycle. */
static bool
below(uint32_t a, uint32_t d)
{
	for (int at = (int)a; at >= 0; at = tree[at].parent)
		if ((uint32_t)at == d)
			return (true);
	return (false);
}

/*
 * What a walk of names from node start reaches in the oracle tree: each
 * name's node, or the index of the first it lacks.
 */
typedef struct twalk {
	bool		reached;
	uint32_t	absent;		/* the first name not found */
	uint32_t	at[2];
} twalk_t;

static twalk_t
tree_walk(uint32_t start, const sent_t *s)
{
	twalk_t w = { .reached = true, .at = { start } };
	uint32_t n = start;

	for (uint32_t k = 0; k < s->nnames; k++) {
		int c = is_dir(n) ? child(n, s->names[k]) : -1;

		if (c < 0)
			return ((twalk_t){ .absent = k });
		n = (uint32_t)c;
		w.at[k] = n;
	}
	return (w);
}

/* The node a walk reached: its last name's, or its start's. */
static uint32_t
reached(const twalk_t *w, const sent_t *s)
{
	return (w->at[s->nnames == 0 ? 0 : s->nnames - 1]);
}

/* Node i's attributes, zeroed whole first so a reply compares whole. */
static void
tree_attr(uint32_t i, erx_file_attr_t *a)
{
	memset(a, 0, sizeof(*a));
	a->mode = is_dir(i) ? ERX_P9_S_IFDIR | 0755 : ERX_P9_S_IFREG | 0644;
	a->size = tree[i].size;
	a->qid.e0 = is_dir(i) ? ERX_P9_QTDIR : 0;
	a->qid.e1 = tree[i].version;
	a->qid.e2 = PATH0 + i;
}

/*
 * Where record s of lane i leads when its place is the client's own live
 * grant or open: the oracle's checks 2 and 3 of "What the core compares".
 */
static place_at_t
place_of(uint32_t i, const sent_t *s)
{
	place_at_t at = { .grant = -1, .open = -1 };

	if (s->kind == ERX_FILE_PLACE_GRANT) {
		for (uint32_t g = 0; g < ngrants; g++)
			if (grants[g].live && grants[g].number == s->number &&
			    grants[g].lane == i &&
			    grants[g].label == lanes[i].label) {
				at.grant = (int)g;
				at.start = grants[g].root;
				return (at);
			}
		return (at);
	}
	for (uint32_t k = 0; k < nopens; k++)
		if (opens[k].live && opens[k].number == s->number &&
		    opens[k].lane == i && opens[k].label == lanes[i].label) {
			at.grant = (int)opens[k].grant;
			at.open = (int)k;
			at.start = opens[k].node;
			return (at);
		}
	return (at);
}

static void
grant_opens_end(uint32_t g)
{
	for (uint32_t k = 0; k < nopens; k++)
		if (opens[k].grant == g)
			opens[k].live = false;
}

static void
lane_opens_end(uint64_t label)
{
	for (uint32_t k = 0; k < nopens; k++)
		if (opens[k].label == label)
			opens[k].live = false;
}

/* Lane i was answered an open; the oldest is overwritten when all are used. */
static void
open_add(uint32_t i, uint64_t number, uint32_t node, uint32_t g,
    uint8_t access)
{
	if (nopens == OPENS)
		nopens = 0;
	opens[nopens++] = (topen_t){ .live = true, .lane = (uint8_t)i,
	    .node = (uint8_t)node, .access = access, .grant = g,
	    .label = lanes[i].label, .number = number };
}

/* Whether an open with access lets a record of op through. */
static bool
open_allows(uint8_t access, uint16_t op)
{
	if (access == ERX_FILE_ACCESS_RDWR)
		return (true);
	if (op == ERX_FILE_OP_WRITE)
		return (access == ERX_FILE_ACCESS_WRITE);
	return (access == ERX_FILE_ACCESS_READ);
}

/*
 * What the core answers a record whose place is not the client's own: a
 * grant's EACCES or an open's EIO, but a close of an open the core does not
 * have succeeds with nothing done (check 3).
 */
static int32_t
foreign_status(const sent_t *s)
{
	if (s->kind == ERX_FILE_PLACE_GRANT)
		return (EACCES);
	if (s->op == ERX_FILE_OP_CLOSE)
		return (0);
	return (EIO);
}

/* The bytes a read of count at offset gets from a file of size. */
static uint64_t
read_length(uint64_t size, uint64_t offset, uint32_t count)
{
	if (offset >= size)
		return (0);
	return (size - offset < count ? size - offset : count);
}

/* The qid path the k-th qid of an open reply's tail names. */
static uint64_t
reply_qid_path(const erx_file_reply_t *out, uint32_t k)
{
	uint64_t path;

	REQUIRE(out->tail.nspans >= 1 && out->tail.span[0].len >= QID * (k + 1));
	memcpy(&path, (const uint8_t *)reply_slot + out->tail.span[0].at + QID * k + 5, 8);
	return (path);
}

/*
 * A getattr the core answered ok: the attributes of the node walked to,
 * whole, from a row that has values.
 */
static void
core_getattr(const twalk_t *w, const sent_t *s, const erx_file_reply_t *out)
{
	erx_file_getattr_reply_t rep;
	erx_file_attr_t want;
	size_t len = sizeof(rep.status) + sizeof(rep.zero) + sizeof(rep.attr);

	REQUIRE(w->reached && out->size >= len && !emptied[reached(w, s)]);
	tree_attr(reached(w, s), &want);
	memcpy(&rep, out->head, len);
	REQUIRE(memcmp(&rep.attr, &want, sizeof(want)) == 0);
}

/*
 * An open the core answered ok: of the node walked to, reading only within
 * what the row's last fill named, with the qids of the walk.
 */
static void
core_open(uint32_t i, const place_at_t *at, const twalk_t *w, const sent_t *s,
    const erx_file_reply_t *out)
{
	erx_file_open_reply_t rep;
	uint32_t n, nq = s->nnames == 0 ? 1 : s->nnames;

	REQUIRE(w->reached && s->access != ERX_FILE_ACCESS_WRITE &&
	    s->access != ERX_FILE_ACCESS_RDWR);
	n = reached(w, s);
	REQUIRE(!emptied[n]);
	REQUIRE(s->access == ERX_FILE_ACCESS_NONE ||
	    (!is_dir(n) && named[n] != NAMED_NO));
	for (uint32_t k = 0; k < nq; k++)
		REQUIRE(reply_qid_path(out, k) == PATH0 + w->at[k]);
	memcpy(&rep, out->head, sizeof(rep));
	open_add(i, rep.open, n, (uint32_t)at->grant, s->access);
}

/* A read the core answered ok: the file's bytes, through a readable open. */
static void
core_read(const place_at_t *at, const sent_t *s, const erx_file_reply_t *out)
{
	uint32_t n = at->start;
	uint64_t want = read_length(tree[n].size, s->offset, s->count);
	const uint8_t *got;

	REQUIRE(at->open >= 0 && open_allows(opens[at->open].access, s->op));
	REQUIRE(!is_dir(n) && !emptied[n] && out->tail.nspans >= 1 &&
	    out->tail.span[0].len == want);
	got = (const uint8_t *)reply_slot + out->tail.span[0].at;
	for (uint64_t k = 0; k < want; k++)
		REQUIRE(got[k] == content(n, s->offset + k));
}

/*
 * The core answered record s of lane i itself with out: the answer is the
 * oracle's for the same place.  Only a getattr, an open that changes
 * nothing, a read and a close are answered ok, each from the place's grant
 * or open, the client's own, and only from what the tree holds now.
 */
static void
core_answered(uint32_t i, uint32_t e, const sent_t *s,
    const erx_file_reply_t *out)
{
	place_at_t at = place_of(i, s);
	twalk_t w;

	if (at.grant < 0) {
		REQUIRE(out->status == foreign_status(s));
		return;
	}
	if (erx_file_record_writes(&lanes[i].rec[e]) &&
	    grants[at.grant].rights != ERX_FILE_RW) {
		REQUIRE(out->status == EROFS);
		return;
	}
	REQUIRE(out->status != EACCES && out->status != EIO &&
	    out->status != EROFS);
	w = tree_walk(at.start, s);
	if (out->status == ENOENT) {
		/* Only a first name a directory's complete names lack. */
		REQUIRE((s->op == ERX_FILE_OP_GETATTR ||
		    s->op == ERX_FILE_OP_OPEN) && !w.reached && w.absent == 0 &&
		    is_dir(at.start));
		return;
	}
	if (out->status != 0) {
		REQUIRE(out->status == EBADF || out->status == EINVAL ||
		    out->status == EMFILE);
		REQUIRE(out->status != EBADF || (at.open >= 0 &&
		    !open_allows(opens[at.open].access, s->op)));
		return;
	}
	switch (s->op) {
	case ERX_FILE_OP_GETATTR:
		core_getattr(&w, s, out);
		break;
	case ERX_FILE_OP_OPEN:
		core_open(i, &at, &w, s, out);
		break;
	case ERX_FILE_OP_READ:
		core_read(&at, s, out);
		break;
	case ERX_FILE_OP_CLOSE:
		opens[at.open].live = false;
		break;
	default:
		/* The core answers nothing else ok of its own. */
		REQUIRE(false);
	}
}

/* Lane i's reply on entry e, which must be there. */
static erx_file_reply_t
reply_on(uint32_t i, uint32_t e)
{
	erx_file_reply_t out;

	REQUIRE(erx_file_lane_reply(lanes[i].client, e, &lanes[i].rec[e],
	    &reply_slot, reply_copy, &out) == ERX_FILE_LANE_REPLIED);
	return (out);
}

/* The lane whose live core lane a carry's flight came through, or DOMAINS. */
static uint32_t
lane_of_flight(const flight_t *f)
{
	REQUIRE(f->lane < core->lanes);
	for (uint32_t i = 0; i < DOMAINS; i++)
		if (lanes[i].label != 0 &&
		    lanes[i].domain == core->lane[f->lane].domain)
			return (i);
	return (DOMAINS);
}

/*
 * A client's record the core hands on: only through its own live grant,
 * writes only through a read-write one, every other word an open the owner
 * made through that grant or a node row's open.
 */
static void
carried_record(const erx_file_carry_t *c, pend_t *p)
{
	const flight_t *f;
	place_at_t at;

	REQUIRE(c->tag.entry < core->flights);
	f = &core->flight[c->tag.entry];
	p->lane = lane_of_flight(f);
	REQUIRE(p->lane < DOMAINS);
	p->entry = f->lane_tag.entry;
	p->label = lanes[p->lane].label;
	REQUIRE(p->entry < POS && !at_owner[p->lane][p->entry]);
	p->sent = sents[p->lane][p->entry];
	REQUIRE(c->op == p->sent.op);
	at_owner[p->lane][p->entry] = true;
	at = place_of(p->lane, &p->sent);
	REQUIRE(at.grant >= 0 && grants[at.grant].word == c->word[0] &&
	    words[c->word[0]].kind == W_GRANT);
	REQUIRE(!erx_file_record_writes(c->record) ||
	    grants[at.grant].rights == ERX_FILE_RW);
	for (uint32_t k = 1; k < c->nwords; k++) {
		const word_t *w;

		REQUIRE(edge_word_held(&ledger, c->word[k]));
		w = &words[c->word[k]];
		REQUIRE(w->kind == W_NODE ||
		    (w->kind == W_OPEN && w->grant == c->word[0]));
	}
	/* A close the core takes lets the client's open go, whoever answers. */
	if (c->op == ERX_FILE_OP_CLOSE)
		opens[at.open].live = false;
}

/*
 * What the core hands the owner: a word handed back free; a lane's end's
 * cancel of a record the owner holds, which still waits for its answer and
 * carries no word; or a record, a client's or an end's, whose close hands
 * its word back once.
 */
static void
carried(const erx_file_carry_t *c)
{
	pend_t p = { .carry = *c, .lane = DOMAINS };

	if (c->back.kind == ERX_FILE_BACK_FREE) {
		REQUIRE(c->nwords == 0);
		word_back(c->back.word);
		return;
	}
	if (c->op == ERX_FILE_OP_CANCEL) {
		REQUIRE(c->owner == owner && c->nwords == 0 &&
		    c->back.kind == ERX_FILE_BACK_NONE &&
		    c->tag.entry < core->flights);
		return;
	}
	REQUIRE(c->owner == owner && c->nwords >= 1 &&
	    edge_word_held(&ledger, c->word[0]));
	if (c->end == ERX_FILE_END_NONE)
		carried_record(c, &p);
	if (c->back.kind == ERX_FILE_BACK_CLUNK) {
		REQUIRE(c->op == ERX_FILE_OP_CLOSE);
		word_back(c->back.word);
	}
	REQUIRE(npending < PENDING);
	pending[npending++] = p;
}

static void
drain(void)
{
	edge_drain(core, &triggered, lanes, DOMAINS, carried);
}

/*
 * A number the fuzzer picks: a grant's or an open's, of whichever lane and
 * whether live or not, or a raw one.
 */
static uint64_t
pick_grant(uint8_t b)
{
	return (b < 0xf0 && ngrants > 0 ? grants[b % ngrants].number : b);
}

static uint64_t
pick_open(uint8_t b)
{
	return (b < 0xf0 && nopens > 0 ? opens[b % nopens].number : b);
}

/*
 * The place a getattr, open or mkdir names: a grant's number or an open's,
 * with up to two names below a grant and one below an open when names is
 * set.  s keeps it as the oracle reads it.
 */
static place_t
place_take(sent_t *s, cursor_t *in, bool names)
{
	bool by_open = (take(in) & 1) != 0;
	place_t p;

	s->kind = by_open ? ERX_FILE_PLACE_OPEN : ERX_FILE_PLACE_GRANT;
	s->number = by_open ? pick_open(take(in)) : pick_grant(take(in));
	if (names)
		s->nnames = take(in) % (by_open ? 2 : 3);
	p = (place_t){ .kind = s->kind, .number = s->number };
	for (uint32_t k = 0; k < s->nnames; k++) {
		s->names[k] = take(in) % 5;
		p.names[k] = name_of[s->names[k]];
	}
	return (p);
}

/* A client's record as the input makes it, and its place as sent. */
static msg_t
record_take(sent_t *s, cursor_t *in)
{
	static const uint32_t open_flags[3] = { 0, ERX_FILE_OPEN_DIRECTORY,
	    ERX_FILE_OPEN_CREATE };
	msg_t m;

	switch (take(in) % SENDS) {
	case SEND_GETATTR:
		return (getattr_msg(place_take(s, in, true)));
	case SEND_OPEN: {
		place_t p = place_take(s, in, true);

		s->access = 1 + take(in) % 4;
		return (open_msg(p, s->access, open_flags[take(in) % 3]));
	}
	case SEND_READ:
		s->number = pick_open(take(in));
		s->offset = (uint64_t)take(in) * 61;
		s->count = (uint32_t)take(in) * 53;
		m = on_open(ERX_FILE_OP_READ, s->number);
		memcpy(m.head + OFF(read, offset), &s->offset, 8);
		memcpy(m.head + OFF(read, count), &s->count, 4);
		return (m);
	case SEND_CLOSE:
		s->number = pick_open(take(in));
		return (on_open(ERX_FILE_OP_CLOSE, s->number));
	case SEND_WRITE: {
		uint8_t fill, len;

		s->number = pick_open(take(in));
		fill = take(in);
		len = 1 + take(in) % 32;
		return (write_msg(s->number, fill, len));
	}
	default: {
		place_t p = place_take(s, in, false);

		return (mkdir_msg(p, name_of[take(in) % 5], false));
	}
	}
}

/*
 * Lane i sends a record the input makes, on its first free entry: the step
 * that takes it, and the core's own answer read back at once.
 */
static void
send(uint32_t i, cursor_t *in)
{
	static _Alignas(8) uint8_t slot[SLOT];
	edge_lane_t *l = &lanes[i];
	sent_t s = { .kind = ERX_FILE_PLACE_OPEN };
	msg_t m = record_take(&s, in);
	erx_file_reply_t out;
	uint32_t e = 0;

	s.op = msg_op(&m);
	while (e < POS && !erx_file_lane_free(l->client, e))
		e++;
	if (e == POS)
		return;
	memset(slot, 0, m.len + 1);
	memcpy(slot, m.tail, m.len);
	REQUIRE(erx_file_record_decode(ERX_FILE_OWNER, m.head,
	    erx_file_ops[s.op].size, slot, m.len, l->rcopy[e], &l->rec[e]));
	REQUIRE(erx_file_lane_send(l->client, e, &l->rec[e], slot));
	sents[i][e] = s;
	triggered |= erx_file_lane_step(core, l->label, e).port;
	/* A record the core answers is answered in its step. */
	if (erx_file_lane_reply(l->client, e, &l->rec[e], &reply_slot,
	    reply_copy, &out) == ERX_FILE_LANE_REPLIED) {
		core_answered(i, e, &s, &out);
		return;
	}
	/* One it does not is handed on to the owner within it, once. */
	drain();
	REQUIRE(at_owner[i][e]);
}

/* The offer of an answer: up to FILLS fills of the tree's nodes as they are. */
static erx_file_fill_t fills[FILLS];
static erx_file_fill_name_t fill_names[FILLS][NAMES];
static erx_file_fill_page_t fill_pages[FILLS][FILL_PAGES];
static const uint8_t name_bytes[NAMES] = { 'a', 'b', 'c', 'd' };
static uint64_t report_paths[4];

/*
 * Node i's fill f: its open a new word when the owner holds no row open for
 * the node, and as bits says, a directory's names or a file's first pages.
 */
static erx_file_fill_t
fill_of(uint32_t f, uint32_t i, uint8_t bits)
{
	erx_file_fill_t fl = { .path = PATH0 + i, .names = fill_names[f],
	    .pages = fill_pages[f] };
	uint64_t pages = (tree[i].size + ERX_FILE_FILL_PAGE - 1) /
	    ERX_FILE_FILL_PAGE;

	tree_attr(i, &fl.attr);
	if (held[i] == 0 && edge_words_left(&ledger) > 1 + FILL_PAGES)
		fl.open.word = word_new((word_t){ .kind = W_NODE,
		    .node = (uint8_t)i });
	if (is_dir(i)) {
		fl.complete = (bits & FILL_COMPLETE) != 0;
		for (uint8_t n = 0; fl.complete && n < NAMES; n++) {
			int c = child(i, n);

			if (c >= 0)
				fill_names[f][fl.nnames++] =
				    (erx_file_fill_name_t){
				    .bytes = &name_bytes[n], .len = 1,
				    .type = is_dir((uint32_t)c) ? ERX_P9_QTDIR : 0,
				    .path = PATH0 + (uint32_t)c };
		}
		return (fl);
	}
	if ((bits & FILL_UNREAD) != 0)
		fl.access = ERX_FILE_FILL_NONE;
	else
		fl.access = ERX_FILE_FILL_READ;
	for (uint32_t k = 0; k < FILL_PAGES && k < pages; k++) {
		uint8_t *bytes;

		if ((bits & FILL_PAGE_BITS & (1u << k)) == 0 ||
		    edge_words_left(&ledger) <= 1)
			continue;
		bytes = malloc(ERX_FILE_FILL_PAGE);
		REQUIRE(bytes != NULL);
		for (uint32_t x = 0; x < ERX_FILE_FILL_PAGE; x++) {
			uint64_t at = (uint64_t)k * ERX_FILE_FILL_PAGE + x;

			bytes[x] = at < tree[i].size ? content(i, at) : 0;
		}
		fill_pages[f][fl.npages++] = (erx_file_fill_page_t){
		    .index = k, .bytes = bytes, .word = { .word = word_new(
		    (word_t){ .kind = W_PAGE, .bytes = bytes }) } };
	}
	return (fl);
}

static took_t
fill_took(const erx_file_fill_t *fl)
{
	const erx_file_back_t *back;

	if (fl->open.word != 0)
		back = &fl->open.back;
	else if (fl->npages > 0)
		back = &fl->pages[0].word.back;
	else
		return (TOOK_UNKNOWN);
	return (back->kind == ERX_FILE_BACK_NONE ? TOOK_YES : TOOK_NO);
}

/* Every place of fill fl answered none: its open and pages kept. */
static void
fill_kept(const erx_file_fill_t *fl)
{
	REQUIRE(fl->open.back.kind == ERX_FILE_BACK_NONE);
	for (uint32_t k = 0; k < fl->npages; k++)
		REQUIRE(fl->pages[k].word.back.kind == ERX_FILE_BACK_NONE);
}

/* Fill fl not taken: its open answered clunk and its pages free, once. */
static void
fill_back(const erx_file_fill_t *fl)
{
	if (fl->open.word != 0) {
		REQUIRE(fl->open.back.kind == ERX_FILE_BACK_CLUNK &&
		    fl->open.back.word == fl->open.word);
		word_back(fl->open.word);
	}
	for (uint32_t k = 0; k < fl->npages; k++) {
		const erx_file_given_t *g = &fl->pages[k].word;

		REQUIRE(g->back.kind == ERX_FILE_BACK_FREE &&
		    g->back.word == g->word);
		word_back(g->word);
	}
}

/* What file i's row names of reading after a fill that says says. */
static void
named_note(uint32_t i, took_t took, enum named says)
{
	if (took == TOOK_YES)
		named[i] = says;
	else if (took == TOOK_UNKNOWN && named[i] != says)
		named[i] = NAMED_UNKNOWN;
}

/* Owner's live row of node i, or ROW_NONE. */
static uint32_t
row_of(uint32_t i)
{
	for (uint32_t n = 0; n < core->node_fresh; n++)
		if (core->node[n].owner == owner &&
		    core->node[n].path == PATH0 + i &&
		    core->node[n].row.state == ROW_LIVE)
			return (n);
	return (ROW_NONE);
}

/* Whether a fill of of after fill f is of the same node. */
static bool
filled_later(const erx_file_offer_t *of, uint32_t f)
{
	for (uint32_t k = f + 1; k < of->nfills; k++)
		if (of->fills[k].path == of->fills[f].path)
			return (true);
	return (false);
}

/*
 * The core answered every place of of: none after a short step; otherwise
 * each fill taken, its open kept as the node's row open, or not taken, its
 * open clunk and its pages free, which the ledger takes back; a reply not
 * taken offers nothing to take.  A refill not
 * taken has let its row's old values go first, so the row has none until a
 * later fill of the node is taken, in the same offer or another.
 */
static void
offer_answered(const erx_file_offer_t *of, bool short_step, bool ok)
{
	for (uint32_t f = 0; f < of->nfills; f++) {
		const erx_file_fill_t *fl = &of->fills[f];
		uint32_t i = (uint32_t)(fl->path - PATH0), n;
		took_t took = fill_took(fl);

		if (short_step) {
			fill_kept(fl);
			continue;
		}
		if (!is_dir(i))
			named_note(i, took, fl->access == ERX_FILE_FILL_READ ?
			    NAMED_READ : NAMED_NO);
		if (took != TOOK_NO) {
			fill_kept(fl);
			if (fl->open.word != 0)
				held[i] = fl->open.word;
			emptied[i] = false;
			continue;
		}
		fill_back(fl);
		if (!ok || fl->open.word != 0 || filled_later(of, f))
			continue;
		n = row_of(i);
		REQUIRE(n == ROW_NONE || !core->node[n].filled);
		emptied[i] = true;
	}
}

/*
 * The owner changes its tree as the input says, and reports every node whose
 * attributes or names the change touched: node k rewritten, moved under
 * another directory with another name, the node it displaces losing its
 * name, or unlinked; or a report of the whole tree with no change.
 */
static erx_file_report_t
tree_change(enum change kind, cursor_t *in)
{
	uint32_t k = 1 + take(in) % (TNODES - 1), np = 0;
	erx_file_report_t rp = { .paths = report_paths };
	int8_t old = tree[k].parent;

	switch (kind) {
	case CHANGE_REWRITE:
		tree[k].version++;
		if (!is_dir(k))
			tree[k].size = (uint64_t)take(in) * 48;
		report_paths[np++] = PATH0 + k;
		break;
	case CHANGE_MOVE: {
		uint32_t to = take(in) % TDIRS;
		uint8_t name = take(in) % NAMES;
		int d = child(to, name);

		if (below(to, k))
			break;
		if (d >= 0 && (uint32_t)d != k) {
			tree[d].parent = -1;
			report_paths[np++] = PATH0 + (uint32_t)d;
		}
		tree[k].parent = (int8_t)to;
		tree[k].name = name;
		report_paths[np++] = PATH0 + to;
		if (old >= 0)
			report_paths[np++] = PATH0 + (uint32_t)old;
		break;
	}
	case CHANGE_UNLINK:
		tree[k].parent = -1;
		if (old >= 0)
			report_paths[np++] = PATH0 + (uint32_t)old;
		break;
	default:
		rp.whole = true;
		break;
	}
	rp.npaths = np;
	return (rp);
}

/*
 * The owner's open of pending record p, when the tree has its walk: the node
 * it reaches and its grant, with the walk's qids written to qslot.
 */
static bool
owner_opens(const pend_t *p, uint8_t *qslot, opened_t *op)
{
	place_at_t at = place_of(p->lane, &p->sent);
	uint32_t nq = p->sent.nnames == 0 ? 1 : p->sent.nnames;
	twalk_t w;

	if (at.grant < 0)
		return (false);
	w = tree_walk(at.start, &p->sent);
	if (!w.reached)
		return (false);
	for (uint32_t k = 0; k < nq; k++) {
		uint8_t *q = qslot + QID * k;
		uint64_t path = PATH0 + w.at[k];

		q[0] = is_dir(w.at[k]) ? ERX_P9_QTDIR : 0;
		memset(q + 1, 0, 4);
		memcpy(q + 5, &path, 8);
	}
	*op = (opened_t){ .node = reached(&w, &p->sent),
	    .grant = (uint32_t)at.grant, .qids_len = QID * nq };
	return (true);
}

/*
 * The owner answers pending record i: an open the tree has walks to with a
 * new open word and the qids of its walk, when the input says ok, and every
 * other record an errno, a close ok; the answer carries the change the input
 * makes, when it makes one, and the fills it names of the tree after it.  A
 * client whose lane still lives reads the answer, and an open it is answered
 * is the oracle's.
 */
static void
answer(uint32_t i, cursor_t *in)
{
	static _Alignas(8) uint8_t h[64], qslot[64];
	pend_t p = pending[i];
	const erx_file_carry_t *c = &p.carry;
	erx_file_offer_t of = { .fills = fills }, none = { 0 };
	erx_file_given_t given = { 0 }, *word = NULL;
	erx_file_reply_t out;
	erx_file_effects_t done;
	opened_t op = { 0 };
	bool ok = (take(in) & 1) != 0;
	enum change change = take(in) % CHANGES;
	int32_t status = ENOENT;
	size_t len = 8;

	pending[i] = pending[--npending];
	memset(h, 0, sizeof(h));
	if (change != CHANGE_NONE)
		of.report = tree_change(change, in);
	if (c->op == ERX_FILE_OP_CLOSE && ok)
		status = 0;
	if (ok && c->end == ERX_FILE_END_NONE && c->op == ERX_FILE_OP_OPEN &&
	    edge_words_left(&ledger) > 1 + FILLS * 4 &&
	    owner_opens(&p, qslot, &op)) {
		status = 0;
		given.word = word_new((word_t){ .kind = W_OPEN,
		    .grant = c->word[0] });
		word = &given;
		memcpy(h + offsetof(erx_file_open_reply_t, qids),
		    &op.qids_len, 4);
		len = sizeof(erx_file_open_reply_t);
	}
	memcpy(h, &status, 4);
	of.nfills = take(in) % (FILLS + 1);
	for (uint32_t f = 0; f < of.nfills; f++) {
		uint32_t node = take(in) % TNODES;

		fills[f] = fill_of(f, node, take(in));
	}
	done = edge_reply(core, owner, SHARE, c, h, len, qslot, op.qids_len,
	    word, &of, &out, offer_answered);
	triggered |= done.port;
	if (!done.ok) {
		/*
		 * A dropped answer still took its report; the open it made
		 * is the owner's to close, and it answers ENOENT instead.
		 */
		if (word != NULL) {
			REQUIRE(given.back.kind == ERX_FILE_BACK_CLUNK &&
			    given.back.word == given.word);
			word_back(given.word);
		}
		status = ENOENT;
		memset(h, 0, sizeof(h));
		memcpy(h, &status, 4);
		done = edge_reply(core, owner, SHARE, c, h, 8, qslot, 0, NULL,
		    &none, &out, offer_answered);
		REQUIRE(done.ok);
		triggered |= done.port;
	}
	if (p.lane < DOMAINS && lanes[p.lane].label == p.label) {
		erx_file_reply_t got = reply_on(p.lane, p.entry);
		erx_file_open_reply_t rep;

		/* The owner's status, or EIO for an open past its grant. */
		REQUIRE(got.status == status ||
		    (got.status == EIO && word != NULL));
		at_owner[p.lane][p.entry] = false;
		if (got.status == 0 && c->op == ERX_FILE_OP_OPEN) {
			REQUIRE(word != NULL);
			memcpy(&rep, got.head, sizeof(rep));
			open_add(p.lane, rep.open, op.node, op.grant,
			    p.sent.access);
		}
	}
}

/*
 * A drop of resident nodes, as the owner's edge makes one: an idle row's
 * close, release/1, or a row emptied.
 */
static void
drop(cursor_t *in)
{
	erx_file_effects_t done;
	erx_file_back_t back;
	uint32_t n;

	switch (take(in) % DROPS) {
	case DROP_IDLE:
		(void)erx_file_node_close_idle(core, owner);
		break;
	case DROP_RELEASE:
		done = erx_file_release(core, owner, &back);
		if (done.ok) {
			REQUIRE(back.kind == ERX_FILE_BACK_CLUNK &&
			    edge_word_held(&ledger, back.word) &&
			    words[back.word].kind == W_NODE);
			word_back(back.word);
		}
		triggered |= done.port;
		break;
	default:
		n = row_of(take(in) % TNODES);
		if (n != ROW_NONE)
			erx_file_node_empty(core, (node_name_t){ n,
			    core->node[n].row.generation });
		break;
	}
	/* The node table's calls run within an owner's step and its exit. */
	triggered |= erx_file_leave(core, (done_t){ .ok = true }).port;
}

/*
 * Lane i goes down, its grants and opens with it, and comes up again for a
 * new domain once the runtime took its end, unless domain is 0.
 */
static void
lane_cycle(uint32_t i, uint64_t domain)
{
	if (lanes[i].label == 0)
		return;
	triggered |= edge_lane_down(core, &lanes[i]);
	for (uint32_t g = 0; g < ngrants; g++)
		if (grants[g].label == lanes[i].label)
			grants[g].live = false;
	lane_opens_end(lanes[i].label);
	memset(at_owner[i], 0, sizeof(at_owner[i]));
	drain();
	REQUIRE(lanes[i].ending == 0);
	if (domain == 0 || !edge_lane_up(core, &lanes[i], domain))
		lanes[i].label = 0;
}

static void
grant(uint32_t i, cursor_t *in)
{
	tgrant_t t = { .lane = (uint8_t)i, .label = lanes[i].label };
	int error;

	t.root = take(in) % TDIRS;
	t.rights = 1 + take(in) % 3;
	if (ngrants == GRANTS || edge_words_left(&ledger) < 2)
		return;
	t.word = word_new((word_t){ .kind = W_GRANT });
	error = erx_file_grant(core, owner, lanes[i].domain, t.rights,
	    PATH0 + t.root, t.word, &t.number);
	REQUIRE(error == 0 || error == ENFILE ||
	    (error == ENOTCONN && lanes[i].label == 0));
	if (error != 0) {
		word_back(t.word);
		return;
	}
	t.live = true;
	grants[ngrants++] = t;
}

static void
revoke(uint64_t number)
{
	for (uint32_t g = 0; g < ngrants; g++)
		if (grants[g].number == number && grants[g].live) {
			grants[g].live = false;
			grant_opens_end(g);
		}
	triggered |= erx_file_revoke(core, owner, number).port;
}

/* One event of the input, and the port's input task after it. */
static void
event(cursor_t *in, uint64_t *next_domain)
{
	uint32_t i;

	switch (take(in) % EVENTS) {
	case EVENT_GRANT:
		grant(take(in) % DOMAINS, in);
		break;
	case EVENT_REVOKE:
		revoke(pick_grant(take(in)));
		break;
	case EVENT_SEND:
		i = take(in) % DOMAINS;
		if (lanes[i].label != 0 && edge_words_left(&ledger) > 2)
			send(i, in);
		break;
	case EVENT_ANSWER:
		if (npending > 0)
			answer(take(in) % npending, in);
		break;
	case EVENT_LANE:
		lane_cycle(take(in) % DOMAINS, (*next_domain)++);
		break;
	default:
		drop(in);
		break;
	}
	drain();
}

/*
 * After every step: no answer reaches an entry whose record waits at the
 * owner but the owner's own, and the charge, through fills, reports and
 * eviction, is its recount and within the share.
 */
static void
step_checks(void)
{
	for (uint32_t k = 0; k < DOMAINS; k++)
		for (uint32_t e = 0; lanes[k].label != 0 && e < POS; e++)
			REQUIRE(!at_owner[k][e] ||
			    erx_file_lane_reply(lanes[k].client, e,
			    &lanes[k].rec[e], &reply_slot, reply_copy,
			    &(erx_file_reply_t){ 0 }) ==
			    ERX_FILE_LANE_NO_REPLY);
	for (uint32_t k = 0; k < core->owners; k++)
		if (core->owner[k].live)
			REQUIRE(owner_charge_holds(core, &core->owner[k]));
}

/* The oracle as the run starts, the owner's tree and three live lanes. */
static void
oracle_start(void)
{
	tree_start();
	edge_ledger_start(&ledger);
	ngrants = nopens = npending = 0;
	triggered = false;
	memset(held, 0, sizeof(held));
	memset(at_owner, 0, sizeof(at_owner));
	memset(sents, 0, sizeof(sents));
	memset(emptied, 0, sizeof(emptied));
	for (uint32_t i = 0; i < TNODES; i++)
		named[i] = NAMED_UNKNOWN;
}

int
LLVMFuzzerTestOneInput(const uint8_t *data, size_t size)
{
	erx_file_shape_t sh = { .lanes = DOMAINS * 2, .owners = 1,
	    .grants = 8, .nodes = 12, .label_end = UINT64_C(1) << 40 };
	erx_file_owner_shape_t os = { .share = SHARE, .price = PRICE,
	    .names = true };
	cursor_t in = { .at = data, .left = size }, quiet = { 0 };
	uint64_t next_domain = 1, ring[DOMAINS * 2];
	erx_file_effects_t fx;
	uint32_t nring;
	void *mem;

	/* Zeroed as fresh anonymous memory is: rooms are touched as used. */
	REQUIRE((mem = calloc(1, erx_file_core_size(&sh))) != NULL);
	core = erx_file_core_init(mem, &sh);
	REQUIRE(core != NULL && erx_file_owner_start(core, &os, &owner));
	oracle_start();
	for (uint32_t i = 0; i < DOMAINS; i++)
		REQUIRE(edge_lane_up(core, &lanes[i], next_domain++));
	while (in.left > 0) {
		event(&in, &next_domain);
		step_checks();
	}
	/* Every lane ends, then every row's values, then every answer. */
	for (uint32_t i = 0; i < DOMAINS; i++)
		lane_cycle(i, 0);
	triggered |= edge_rows_empty(core);
	drain();
	while (npending > 0) {
		answer(npending - 1, &quiet);
		drain();
	}
	/* The owner ends last, its cells' pages back to the reserve. */
	fx = erx_file_owner_end(core, owner, ring, &nring);
	REQUIRE(fx.ok && nring == 0);
	triggered |= fx.port;
	drain();
	edge_end(core, &ledger, mem);
	return (0);
}

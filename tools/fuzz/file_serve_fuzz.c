/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * Fuzz target "an owner's tables" (docs/design-file-requests.md, "What reads
 * untrusted input, and in which language"): the serving core's grant and open rows under sequences of records
 * from three client domains, domain 1 holding two grants on the tree with
 * different roots and rights, with grants made, taken back and made again,
 * grants asked for a domain whose lane is down, numbers sent by the wrong
 * domain, replies and refusals in any order, lanes ending between them, and
 * the owner ending and starting again.  Each four input bytes are an event.
 * A flat model of every word checks what the core hands an owner: a record's
 * grant word is a live grant of the sending domain, every open word one made
 * through that grant, a record that writes comes only through a read-write
 * grant, and every word comes back exactly once, clunk or free, none while
 * its row lives.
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
#include "file_serve_msgs.h"

int LLVMFuzzerTestOneInput(const uint8_t *, size_t);

#define	POS		ERX_FILE_LANE_POSITIONS
#define	SLOT		ERX_PROG_DATA_SLOT_BYTES
#define	DOMAINS		3
#define	WORDS		4096
/* The owner's share: small, so the fuzzer's fills cross it. */
#define	SHARE		(64u * 1024)
/* An owner's shape of share s and price p, its tree filling names. */
#define	SHAPE(s, p)	(&(erx_file_owner_shape_t){ .share = (s), .price = (p), .names = true })
#define	FILLS		3
#define	FILL_NAMES	8
#define	FILL_PAGES	8
#define	PENDING		4096

#define	REQUIRE(cond) do { if (!(cond)) abort(); } while (0)

/* What a word stands for: a grant of a domain with rights, or an open made through a grant word. */
typedef struct model {
	uint8_t		state;		/* 0 unused, 1 held by a row, 2 back */
	bool		open;
	bool		node;
	uint8_t		rights;
	uint64_t	domain;
	uint64_t	grant;		/* an open's grant word */
	uint64_t	number;		/* a grant's number, an open's number once made */
} model_t;

typedef struct lane_mem {
	_Alignas(4096) erx_file_cell_t	cells[2][POS];
	_Alignas(4096) uint8_t		slots[2][POS * SLOT];
	_Alignas(16) uint8_t		cmem[4096], smem[4096];
	erx_file_lane_client_t		*client;
	uint64_t			label, domain, ending;
	erx_file_record_t		rec[POS], srec[POS];
	uint8_t				sbytes[POS][SLOT];
} lane_mem_t;

static lane_mem_t lanes[DOMAINS];
static model_t model[WORDS];
static uint64_t nwords;
static erx_file_carry_t pending[PENDING];
static uint32_t npending;
static uint8_t copy[ERX_FILE_COPY_MAX], rcopy[ERX_FILE_COPY_MAX];
static erx_file_core_t *core;
static uint32_t owner;
/* A step's answer to trigger the port, and whether one is owed: the input task runs only at a trigger. */
static bool port, triggered;

/* The node rows the fuzzer made, by index and generation, and what it holds resting on each. */
#define	NODES		8
static struct {
	uint32_t	index, generation, rests[2];
	bool		made;
} nodes[NODES];

static uint64_t
word_new(model_t m)
{
	REQUIRE(nwords + 1 < WORDS);
	m.state = 1;
	model[++nwords] = m;
	return (nwords);
}

static void
word_back(uint64_t w)
{
	REQUIRE(w > 0 && w <= nwords && model[w].state == 1);
	model[w].state = 2;
}

static bool
lane_new(uint32_t i, uint64_t domain)
{
	lane_mem_t *l = &lanes[i];
	erx_file_area_t c = { .cells = l->cells[0], .slots = l->slots[0], .nslots = POS };
	erx_file_area_t s = { .cells = l->cells[1], .slots = l->slots[1], .nslots = POS };

	memset(l->cells, 0, sizeof(l->cells));
	l->domain = domain;
	l->client = erx_file_lane_client_init(l->cmem, &c, &s);
	REQUIRE(l->client != NULL);
	/* Every index live or ended, or a label retired: the harness's limit, not the core's fault. */
	return (erx_file_lane_up(core, erx_file_lane_server_init(l->smem, &s, &c), domain, &l->label));
}

/* What the core hands an owner holds to the model; a word handed back free reaches no owner. */
static void
carried(const lane_mem_t *l, const erx_file_carry_t *c)
{
	const model_t *g = &model[c->word[0]];

	if (c->back.kind == ERX_FILE_BACK_FREE) {
		REQUIRE(l == NULL && c->nwords == 0);
		word_back(c->back.word);
		return;
	}
	/* A cancel follows its record, which is pending or was answered meanwhile, and carries no word. */
	if (c->op == ERX_FILE_OP_CANCEL) {
		REQUIRE(c->owner == owner && c->nwords == 0 && c->back.kind == ERX_FILE_BACK_NONE &&
		    c->tag.entry < core->flights);
		return;
	}
	REQUIRE(c->owner == owner && c->nwords >= 1 && c->word[0] <= nwords && !g->open && g->state == 1);
	/* A node row's close carries its row's open alone. */
	REQUIRE(g->node == (c->end == ERX_FILE_END_NODE) && (!g->node || c->nwords == 1));
	if (c->end == ERX_FILE_END_NONE) {
		REQUIRE(g->domain == core->lane[core->flight[c->tag.entry].lane].domain);
		REQUIRE(!erx_file_record_writes(c->record) || g->rights == ERX_FILE_RW);
	}
	for (uint32_t k = 1; k < c->nwords; k++)
		REQUIRE(c->word[k] <= nwords && model[c->word[k]].open && model[c->word[k]].grant == c->word[0] &&
		    model[c->word[k]].state == 1);
	/* A close, the client's or the core's, hands back the word the owner lets go of, and nothing else does. */
	REQUIRE((c->op == ERX_FILE_OP_CLOSE) == (c->back.kind == ERX_FILE_BACK_CLUNK));
	if (c->back.kind == ERX_FILE_BACK_CLUNK) {
		REQUIRE(c->back.word == (c->end == ERX_FILE_END_OPEN || c->end == ERX_FILE_END_NONE ? c->word[1] : c->word[0]));
		word_back(c->back.word);
	}
	REQUIRE(npending < PENDING);
	pending[npending++] = *c;
}

/* A number the fuzzer picks: one some word stands for, whatever its domain or state, or a raw one. */
static uint64_t
pick(uint8_t b)
{
	return (b < 0xf0 && nwords > 0 ? model[1 + b % nwords].number : b);
}

static void
send(uint32_t i, uint8_t kind, uint8_t a, uint8_t b)
{
	static _Alignas(8) uint8_t slot[SLOT];
	lane_mem_t *l = &lanes[i];
	msg_t m;
	uint16_t op;
	uint32_t e = 0;

	switch (kind % 7) {
	case 0: m = getattr_msg(GRANT(pick(a), "f")); break;
	case 1: m = open_msg(GRANT(pick(a), b & 1 ? "f" : NULL), (uint8_t)(1 + b % 4), b & 8 ? ERX_FILE_OPEN_CREATE : 0); break;
	case 2: m = on_open(b & 1 ? ERX_FILE_OP_CLOSE : ERX_FILE_OP_READ, pick(a)); break;
	case 3: m = on_open(ERX_FILE_OP_REMOVE, pick(a)); break;
	case 4: m = rename_msg(GRANT(pick(a), NULL), "x", b & 1 ? GRANT(pick(b), NULL) : AT(pick(b), NULL), "y"); break;
	case 5: m = rename_open_msg(pick(a), AT(pick(b), NULL), "y"); break;
	default: m = mkdir_msg(AT(pick(a), NULL), "d", b & 1); break;
	}
	memcpy(&op, m.head, 2);
	/* Now and then a wait entry, its record cancelled before the core takes it or after. */
	if (b & 16)
		e = ERX_FILE_RECORDS;
	while (e < POS && !erx_file_lane_free(l->client, e))
		e++;
	if (e == POS)
		return;
	memset(slot, 0, sizeof(m.tail));
	memcpy(slot, m.tail, m.len);
	REQUIRE(erx_file_record_decode(ERX_FILE_OWNER, m.head, erx_file_ops[op].size, slot, m.len, rcopy, &l->rec[e]));
	REQUIRE(erx_file_lane_send(l->client, e, &l->rec[e], slot));
	if ((b & 48) == 48)
		(void)erx_file_lane_cancel(l->client, e);
	triggered |= erx_file_lane_step(core, l->label, e).port;
	if ((b & 48) == 16 && erx_file_lane_cancel(l->client, e))
		triggered |= erx_file_lane_step(core, l->label, e).port;
}

/*
 * The C form of an offer, as the edge of reply/2 builds it, from up to
 * 1 + 4 * FILLS bytes of b: its fills' types, accesses, names (in order, out
 * of order, repeated, empty or too long), pages (in or past their file's
 * size) and words, and a report.  Every word it carries is a new one.
 */
static erx_file_fill_t fills[FILLS];
static erx_file_fill_name_t fill_names[FILLS][FILL_NAMES];
static erx_file_fill_page_t fill_pages[FILLS][FILL_PAGES];
static uint8_t name_text[2 * FILL_NAMES + 256], page_text[ERX_FILE_FILL_PAGE];
static const uint64_t report_paths[4] = { 1, 2, 3, 4 };

static uint8_t
byte_at(const uint8_t *b, size_t n, size_t i)
{
	return (i < n ? b[i] : 0);
}

static erx_file_offer_t
offer_of(const uint8_t *b, size_t n)
{
	static const uint32_t modes[4] = { ERX_P9_S_IFREG, ERX_P9_S_IFDIR, ERX_P9_S_IFLNK, 0 };
	erx_file_offer_t of = { .fills = fills };
	uint8_t x0, x1, x2, x3;

	memset(name_text, 'a', sizeof(name_text));
	if (n == 0)
		return (of);
	of.nfills = b[0] % (FILLS + 1);
	of.report = (erx_file_report_t){ .whole = (b[0] & 4) != 0, .npaths = (b[0] >> 3) % 5, .paths = report_paths };
	for (uint32_t f = 0; f < of.nfills; f++) {
		erx_file_fill_t *fl = &fills[f];

		x0 = byte_at(b, n, 1 + 4 * f), x1 = byte_at(b, n, 2 + 4 * f), x2 = byte_at(b, n, 3 + 4 * f);
		x3 = byte_at(b, n, 4 + 4 * f);
		*fl = (erx_file_fill_t){ .path = x1, .access = (uint8_t)((x0 >> 2) % 3), .complete = (x0 & 16) != 0,
		    .nnames = x1 % (FILL_NAMES + 1), .names = fill_names[f], .pages = fill_pages[f] };
		fl->attr.mode = modes[x0 & 3];
		fl->attr.size = (uint64_t)x3 * 1024;
		/* Bit 5 of x2 names another node's path in the attributes. */
		fl->attr.qid.e2 = (x2 & 32) != 0 ? fl->path + 1 : fl->path;
		if ((x0 & 32) != 0 && nwords + 2 < WORDS)
			fl->open.word = word_new((model_t){ .node = true });
		/* Names "a", "aa", ... increase; bit 6 repeats each, bit 7 makes the last empty or too long. */
		for (uint32_t k = 0; k < fl->nnames; k++)
			fill_names[f][k] = (erx_file_fill_name_t){ .bytes = name_text,
			    .len = (x0 & 64) != 0 ? 1 + k / 2 : 1 + k, .path = 100 + k };
		if ((x0 & 128) != 0 && fl->nnames > 0)
			fill_names[f][fl->nnames - 1].len = (x3 & 1) != 0 ? 0 : 256;
		fl->npages = nwords + FILL_PAGES + 2 < WORDS ? x2 % (FILL_PAGES + 1) : 0;
		for (uint32_t k = 0; k < fl->npages; k++)
			fill_pages[f][k] = (erx_file_fill_page_t){ .index = k + (x2 >> 6), .bytes = page_text,
			    .word = { .word = word_new((model_t){ 0 }) } };
	}
	return (of);
}

/*
 * The core answered every place of of: none after a short step; otherwise
 * each fill taken, its open and pages none and held by the core until a row's
 * close or a page's drop hands them back, or not taken, its open clunk and
 * each page free, which the model takes back.
 */
static void
offer_answered(const erx_file_offer_t *of, bool short_step)
{
	for (uint32_t f = 0; f < of->nfills; f++) {
		const erx_file_fill_t *fl = &of->fills[f];
		/* A fill with an open is taken when its open stays; one without, when its pages do. */
		bool taken = short_step || (fl->open.word != 0 ? fl->open.back.kind == ERX_FILE_BACK_NONE :
		    fl->npages == 0 || fl->pages[0].word.back.kind == ERX_FILE_BACK_NONE);

		if (taken || fl->open.word == 0) {
			REQUIRE(fl->open.back.kind == ERX_FILE_BACK_NONE);
		} else {
			REQUIRE(fl->open.back.kind == ERX_FILE_BACK_CLUNK && fl->open.back.word == fl->open.word);
			word_back(fl->open.word);
		}
		for (uint32_t k = 0; k < fl->npages; k++) {
			const erx_file_given_t *g = &fl->pages[k].word;

			REQUIRE(g->back.kind == (taken ? ERX_FILE_BACK_NONE : ERX_FILE_BACK_FREE));
			if (!taken) {
				REQUIRE(g->back.word == g->word);
				word_back(g->word);
			}
		}
	}
}

/* Every page of a spare list back to the domain, each wholly zero. */
static void
spare_back(erx_file_spare_t spare)
{
	static const uint8_t zero[ERX_FILE_RESERVE_PAGE];
	void *page;

	while ((page = erx_file_reserve_next(&spare)) != NULL) {
		REQUIRE(memcmp(page, zero, sizeof(zero)) == 0);
		free(page);
	}
}

/*
 * The edge of reply/2: the step with offer of, and after a short answer, which
 * answered every place none and asked at most a share's worth of cells' pages,
 * the pages it lacks and the same step again, which is never short.
 */
static erx_file_effects_t
edge_reply(const erx_file_carry_t *c, const void *h, size_t len, size_t slot_len, erx_file_given_t *word,
    erx_file_offer_t *of, erx_file_reply_t *out)
{
	static _Alignas(8) uint8_t slot[64];
	erx_file_effects_t done = erx_file_serve_reply(core, owner, c->tag, c->op, h, len, slot, slot_len, word, of, out,
	    copy);

	if (done.lack != 0) {
		REQUIRE(!done.ok && done.lack <= (SHARE / ERX_FILE_FILL_CELL + 9) / 10);
		REQUIRE(word == NULL || word->back.kind == ERX_FILE_BACK_NONE);
		offer_answered(of, true);
		for (uint32_t k = 0; k < done.lack; k++) {
			void *page = aligned_alloc(ERX_FILE_RESERVE_PAGE, ERX_FILE_RESERVE_PAGE);

			REQUIRE(page != NULL);
			erx_file_give(core, page);
		}
		done = erx_file_serve_reply(core, owner, c->tag, c->op, h, len, slot, slot_len, word, of, out, copy);
		REQUIRE(done.lack == 0);
	}
	spare_back(done.spare);
	offer_answered(of, false);
	return (done);
}

/*
 * The owner answers pending carry i: ok, making an open with a new word where
 * it makes one, or an errno, with the offer the bytes b make.
 */
static void
answer(uint32_t i, bool ok, const uint8_t *b, size_t n)
{
	static _Alignas(8) uint8_t h[64];
	erx_file_carry_t c = pending[i];
	erx_file_reply_t out;
	erx_file_effects_t done;
	erx_file_offer_t of = offer_of(b, n), none = { 0 };
	erx_file_given_t given = { 0 };
	uint64_t w = 0;
	size_t len = 8;
	int32_t status = ok ? 0 : ENOENT;

	pending[i] = pending[--npending];
	memset(h, 0, sizeof(h));
	memcpy(h, &status, 4);
	if (ok && nwords + 1 < WORDS && c.end == ERX_FILE_END_NONE && (c.op == ERX_FILE_OP_OPEN || c.op == ERX_FILE_OP_MKDIR ||
	    c.op == ERX_FILE_OP_RENAME_OPEN)) {
		w = word_new((model_t){ .open = true, .grant = c.word[0] });
		if (c.op == ERX_FILE_OP_OPEN) {
			uint32_t bytes = 13;

			memcpy(h + offsetof(erx_file_open_reply_t, qids), &bytes, 4);
			len = sizeof(erx_file_open_reply_t);
		} else if (c.op == ERX_FILE_OP_MKDIR) {
			len = sizeof(erx_file_mkdir_reply_t);
		}
	}
	given.word = w;
	if (!(done = edge_reply(&c, h, len, 13, w != 0 ? &given : NULL, &of, &out)).ok) {
		/* A dropped reply still takes its report, which may queue rows. */
		triggered |= done.port;
		/* An answer the record refuses leaves it waiting, its word the owner's to clunk: it answers an errno instead. */
		if (w != 0) {
			REQUIRE(given.back.kind == (c.op == ERX_FILE_OP_RENAME_OPEN ? ERX_FILE_BACK_FREE : ERX_FILE_BACK_CLUNK) &&
			    given.back.word == w);
			word_back(w);
		}
		w = 0;
		status = ENOENT;
		memset(h, 0, sizeof(h));
		memcpy(h, &status, 4);
		REQUIRE((done = edge_reply(&c, h, 8, 0, NULL, &none, &out)).ok);
	} else if (w != 0 && given.back.kind != ERX_FILE_BACK_NONE) {
		REQUIRE(given.back.kind == ERX_FILE_BACK_FREE && c.op == ERX_FILE_OP_RENAME_OPEN);
		word_back(given.back.word);
	}
	triggered |= done.port;
	if (w != 0 && out.status == 0 && c.op == ERX_FILE_OP_OPEN)
		memcpy(&model[w].number, (const uint8_t *)out.head + offsetof(erx_file_open_reply_t, open), 8);
}

/*
 * A lane's end, the runtime's: it names a lane that went down, for no owner,
 * and only now may the harness reuse that lane's memory.
 */
static void
lane_gone(const erx_file_carry_t *c)
{
	uint32_t i;

	for (i = 0; i < DOMAINS && (lanes[i].ending == 0 || lanes[i].ending != c->caller); i++)
		;
	REQUIRE(i < DOMAINS && c->owner == ERX_FILE_OWNER_NONE && c->nwords == 0);
	lanes[i].ending = 0;
}

/* The port's input task, run only at a trigger: whatever a step queued it triggered, so nothing is left queued. */
static void
drain(void)
{
	static erx_file_message_t m;

	if (triggered) {
		while (erx_file_next(core, &m)) {
			if (m.carry.end == ERX_FILE_END_CALLER)
				lane_gone(&m.carry);
			else
				carried(NULL, &m.carry);
		}
	}
	triggered = false;
	REQUIRE(core->queue_head == QUEUE_NONE);
}

/*
 * A node row event: made with a new word, a core open or a record taken on
 * it or let go, its values emptied, the share's close of an idle row, or
 * release/1, whose word comes back clunk at once.
 */
static void
node_event(uint8_t a, uint8_t b)
{
	uint32_t k = a % NODES, rest = b & 1;
	erx_file_effects_t done;
	erx_file_back_t back;
	node_row_t *n = &core->node[nodes[k].index];
	bool same = nodes[k].made && n->row.generation == nodes[k].generation;

	switch ((a / NODES) % 6) {
	case 0:
		if (nodes[k].rests[0] + nodes[k].rests[1] > 0 || nwords + 1 >= WORDS)
			break;
		uint64_t w = word_new((model_t){ .node = true });
		node_name_t name = erx_file_node_make(core, owner, b, w);

		if (name.index == ROW_NONE) {
			model[w].state = 2;
			nodes[k].made = false;
			break;
		}
		nodes[k].index = name.index;
		nodes[k].generation = name.generation;
		nodes[k].made = true;
		break;
	case 1:
		if (same && n->row.state == ROW_LIVE) {
			erx_file_node_hold(core, (node_name_t){ nodes[k].index, nodes[k].generation }, (node_rest_t)rest);
			nodes[k].rests[rest]++;
		}
		break;
	case 2:
		if (nodes[k].rests[rest] > 0) {
			erx_file_node_let(core, (node_name_t){ nodes[k].index, nodes[k].generation }, (node_rest_t)rest);
			nodes[k].rests[rest]--;
		}
		break;
	case 3:
		if (same)
			erx_file_node_empty(core, (node_name_t){ nodes[k].index, nodes[k].generation });
		break;
	case 4:
		(void)erx_file_node_close_idle(core, owner);
		break;
	default:
		if ((done = erx_file_release(core, owner, &back)).ok) {
			REQUIRE(back.kind == ERX_FILE_BACK_CLUNK && model[back.word].node);
			word_back(back.word);
		}
		triggered |= done.port;
		break;
	}
	/* The node table's calls run within an owner's step, which leaves by the core's one exit. */
	triggered |= erx_file_leave(core, (done_t){ .ok = true }).port;
}

/* An owner's end rings only live lanes, each once. */
static bool
rings_once(const uint64_t *ring, uint32_t nring)
{
	for (uint32_t k = 0; k < nring; k++) {
		bool live = false;

		for (uint32_t i = 0; i < DOMAINS; i++)
			live = live || (ring[k] != 0 && lanes[i].label == ring[k]);
		for (uint32_t j = 0; j < k; j++)
			if (ring[j] == ring[k])
				return (false);
		if (!live)
			return (false);
	}
	return (true);
}

int
LLVMFuzzerTestOneInput(const uint8_t *data, size_t size)
{
	erx_file_shape_t sh = { .lanes = DOMAINS * 2, .owners = 2, .grants = 8, .nodes = 6, .label_end = UINT64_C(1) << 40 };
	uint64_t next_domain = 1, ring[DOMAINS * 2];
	erx_file_effects_t fx;
	uint32_t nring;
	void *mem;

	/* Zero-filled as fresh anonymous memory is: the rooms are touched only as records reach them. */
	if ((mem = calloc(1, erx_file_core_size(&sh))) == NULL)
		abort();
	core = erx_file_core_init(mem, &sh);
	REQUIRE(core != NULL && erx_file_owner_start(core, SHAPE(SHARE, 0), &owner));
	nwords = npending = 0;
	port = triggered = false;
	memset(nodes, 0, sizeof(nodes));
	memset(model, 0, sizeof(model));
	for (uint32_t i = 0; i < DOMAINS; i++)
		REQUIRE(lane_new(i, next_domain++));
	for (; size >= 4; data += 4, size -= 4) {
		uint32_t i = data[1] % DOMAINS;

		switch (data[0] % 7) {
		case 0: {
			if (nwords + 2 >= WORDS)
				break;
			model_t g = { .rights = (uint8_t)(1 + data[2] % 3), .domain = lanes[i].domain };
			uint64_t w = word_new(g);

			int error = erx_file_grant(core, owner, g.domain, g.rights, data[3], w, &model[w].number);

			/* A grant is made only on a live lane, so its lane's end will hand its word back. */
			REQUIRE(error == 0 || error == ENFILE || (error == ENOTCONN && lanes[i].label == 0));
			REQUIRE(lanes[i].label != 0 || error == ENOTCONN);
			if (error != 0)
				model[w].state = 2;
			break;
		}
		case 1:
			port = erx_file_revoke(core, owner, pick(data[2])).port;
			triggered |= port;
			break;
		case 2:
			if (lanes[i].label != 0 && nwords + 2 < WORDS)
				send(i, data[1] / DOMAINS, data[2], data[3]);
			break;
		case 3:
			if (npending > 0)
				answer(data[2] % npending, data[3] & 1, data + 4, size - 4);
			break;
		case 4:
			if (lanes[i].label == 0)
				break;
			REQUIRE((fx = erx_file_lane_down(core, lanes[i].label)).ok);
			lanes[i].ending = lanes[i].label;
			port = fx.port;
			triggered |= port;
			/* The lane's memory is reused only once the runtime has taken its end. */
			drain();
			REQUIRE(lanes[i].ending == 0);
			if (!lane_new(i, next_domain++))
				lanes[i].label = 0;
			break;
		case 6:
			node_event(data[2], data[3]);
			break;
		default:
			/* The owner ends: its records in flight are answered EIO, and its words come back free. */
			REQUIRE((fx = erx_file_owner_end(core, owner, ring, &nring)).ok && (port = fx.port, rings_once(ring, nring)) &&
			    erx_file_owner_start(core, SHAPE(SHARE, 0), &owner));
			triggered |= port;
			npending = 0;
			memset(nodes, 0, sizeof(nodes));
			break;
		}
		drain();
		/* After every step, refills and reports among them, the live owner's charge is its recount, within its share. */
		for (uint32_t k = 0; k < core->owners; k++)
			if (core->owner[k].live)
				REQUIRE(owner_charge_holds(core, &core->owner[k]));
	}
	/* Everything ends: every lane and node row, then every answer; every word comes back once. */
	for (uint32_t i = 0; i < DOMAINS; i++)
		if (lanes[i].label != 0) {
			REQUIRE((fx = erx_file_lane_down(core, lanes[i].label)).ok);
			lanes[i].ending = lanes[i].label;
			port = fx.port;
			triggered |= port;
		}
	for (uint32_t k = 0; k < NODES; k++)
		for (uint32_t rest = 0; rest < 2; rest++)
			for (; nodes[k].rests[rest] > 0; nodes[k].rests[rest]--)
				erx_file_node_let(core, (node_name_t){ nodes[k].index, nodes[k].generation }, (node_rest_t)rest);
	for (uint32_t n = 0; n < core->node_fresh; n++)
		if (core->node[n].row.state == ROW_LIVE)
			erx_file_node_empty(core, (node_name_t){ n, core->node[n].row.generation });
	triggered |= erx_file_leave(core, (done_t){ .ok = true }).port;
	drain();
	while (npending > 0) {
		answer(npending - 1, false, NULL, 0);
		drain();
	}
	for (uint64_t w = 1; w <= nwords; w++)
		REQUIRE(model[w].state == 2);
	/* And the core holds no row: an ended owner's opens went with their lanes. */
	for (uint32_t g = 0; g < sh.grants; g++)
		REQUIRE(core->grant[g].row.state == ROW_FREE && core->grant[g].used == 0);
	for (uint32_t n = 0; n < core->node_fresh; n++)
		REQUIRE(core->node[n].row.state == ROW_FREE || core->node[n].row.state == ROW_RETIRED);
	REQUIRE(core->queue_head == ROW_NONE);
	spare_back(erx_file_reserve_end(&core->reserve));
	free(mem);
	return (0);
}

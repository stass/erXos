/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The serving core's host driver (file_serve_driver.h): a reply's offer
 * (docs/design-file-requests.md, "A reply's offer in C"), through a stand-in
 * edge that counts the words it copies into a call and the words it frees or
 * hands the owner from the call's answers; and the records the core answers
 * itself from what the offers filled.
 */

#include <errno.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

#include "file_serve_driver.h"

uint64_t call_words, call_let_go;
uint8_t fill_page[ERX_FILE_FILL_PAGE];
/* Names "n00000" to "n02099", in erx_name_cmp order as their numbers are. */
char name_text[2100][8];
erx_file_fill_name_t fill_names[2100];
/* Whether a fill the helpers below make carries a row's open, a new word, or none, for a node the owner holds. */
bool fill_opens = true;

/* A word the edge copies into the call. */
uint64_t
call_word(void)
{
	call_words++;
	return (give());
}

/* The edge acts on one answered place by its kind alone. */
void
place_answered(const erx_file_given_t *g)
{
	switch (g->back.kind) {
	case ERX_FILE_BACK_CLUNK:
		back(g->back.word);
		call_let_go++;
		break;
	case ERX_FILE_BACK_FREE:
		freed(g->back.word);
		call_let_go++;
		break;
	default:
		break;
	}
}

/* Every place of offer and word answered none: a short step. */
void
places_unanswered(const erx_file_offer_t *of, const erx_file_given_t *word)
{
	CHECK(word == NULL || word->back.kind == ERX_FILE_BACK_NONE, "a short step answered the reply's word");
	for (uint32_t i = 0; i < of->nfills; i++) {
		CHECK(of->fills[i].open.back.kind == ERX_FILE_BACK_NONE, "a short step answered fill %u's open", i);
		for (uint32_t p = 0; p < of->fills[i].npages; p++)
			CHECK(of->fills[i].pages[p].word.back.kind == ERX_FILE_BACK_NONE, "a short step answered a page");
	}
}

/* Fill f taken: the core keeps its open and its pages, and answers each place none. */
void
fill_taken(const erx_file_fill_t *f)
{
	CHECK(f->open.back.kind == ERX_FILE_BACK_NONE, "a taken fill's open came back");
	for (uint32_t p = 0; p < f->npages; p++)
		CHECK(f->pages[p].word.back.kind == ERX_FILE_BACK_NONE, "a taken fill's page %u came back", p);
}

/* Every fill of offer from first answered not taken, once, and acted on by the edge. */
void
fills_not_taken_from(const erx_file_offer_t *of, uint32_t first)
{
	for (uint32_t i = first; i < of->nfills; i++) {
		const erx_file_fill_t *f = &of->fills[i];

		CHECK(f->open.word == 0 ? f->open.back.kind == ERX_FILE_BACK_NONE :
		    f->open.back.kind == ERX_FILE_BACK_CLUNK && f->open.back.word == f->open.word,
		    "fill %u's open not taken did not come back clunk", i);
		place_answered(&f->open);
		for (uint32_t p = 0; p < f->npages; p++) {
			CHECK(f->pages[p].word.back.kind == ERX_FILE_BACK_FREE &&
			    f->pages[p].word.back.word == f->pages[p].word.word, "fill %u's page %u did not come back free", i, p);
			place_answered(&f->pages[p].word);
		}
	}
}

void
fills_not_taken(const erx_file_offer_t *of)
{
	fills_not_taken_from(of, 0);
}

/* A directory fill of nnames names from first, its open a new word. */
erx_file_fill_t
dir_fill(uint64_t path, uint32_t first, uint32_t nnames)
{
	erx_file_fill_t f = { .path = path, .open = { .word = fill_opens ? call_word() : 0 }, .complete = true,
	    .nnames = nnames, .names = &fill_names[first] };

	f.attr.mode = ERX_P9_S_IFDIR | 0755;
	f.attr.qid.e2 = path;
	return (f);
}

/* A regular file's fill of size bytes with npages pages at indexes from first, each a new word. */
erx_file_fill_t
file_fill(uint64_t path, uint64_t size, uint64_t first, uint32_t npages)
{
	erx_file_fill_t f = { .path = path, .open = { .word = fill_opens ? call_word() : 0 }, .access = ERX_FILE_FILL_READ,
	    .npages = npages, .pages = calloc(npages + 1, sizeof(erx_file_fill_page_t)) };

	CHECK(f.pages != NULL, "no memory");
	f.attr.mode = ERX_P9_S_IFREG | 0644;
	f.attr.size = size;
	f.attr.qid.e2 = path;
	for (uint32_t p = 0; p < npages; p++)
		f.pages[p] = (erx_file_fill_page_t){ .index = first + p, .bytes = fill_page, .word = { .word = call_word() } };
	return (f);
}

void
fills_free(erx_file_offer_t *of)
{
	for (uint32_t i = 0; i < of->nfills; i++)
		free(of->fills[i].pages);
}

/* The owner answers carry c with status alone, handing word and offer. */
erx_file_effects_t
offer_reply(const erx_file_carry_t *c, int32_t status, erx_file_given_t *word, erx_file_offer_t *of)
{
	static _Alignas(8) uint8_t h[8];
	static uint8_t copy[ERX_FILE_COPY_MAX];
	erx_file_reply_t out;

	memset(h, 0, sizeof(h));
	memcpy(h, &status, 4);
	return (erx_file_serve_reply(core, c->owner, c->tag, c->op, h, sizeof(h), NULL, 0, word, of, &out, copy));
}

/* The owner answers carry c ENOENT with offer of, the edge giving the reserve what each short step lacks. */
erx_file_effects_t
offer_given(const erx_file_carry_t *c, erx_file_offer_t *of)
{
	erx_file_effects_t fx;

	while (!(fx = offer_reply(c, ENOENT, NULL, of)).ok && fx.lack != 0)
		edge_reserve_give(core, fx.lack);
	return (fx);
}

void
names_made(void)
{
	for (uint32_t i = 0; i < 2100; i++) {
		snprintf(name_text[i], sizeof(name_text[i]), "n%05u", i);
		fill_names[i] = (erx_file_fill_name_t){ .bytes = (const uint8_t *)name_text[i], .len = 6, .type = 0,
		    .path = 5000 + i };
	}
}

/* The live owner whose number is id. */
owner_t *
owner_of(uint32_t id)
{
	for (uint32_t i = 0; i < core->owners; i++)
		if (core->owner[i].live && core->owner[i].id == id)
			return (&core->owner[i]);
	CHECK(false, "no owner %u", id);
	return (NULL);
}

/* Owner o's live row of path, by its list by use. */
node_row_t *
row_of(const owner_t *o, uint64_t path)
{
	for (uint32_t n = o->use_head; n != ROW_NONE; n = core->node[n].use_next)
		if (core->node[n].path == path)
			return (&core->node[n]);
	return (NULL);
}

/* A getattr record handed to the owner of grant g, its carry in c. */
void
handed(edge_lane_t *a, uint64_t g, erx_file_carry_t *c, uint32_t *e)
{
	msg_t m = getattr_msg(GRANT(g, "f"));

	CHECK(send_record(a, &m, c, e) == 0, "a getattr did not reach the owner");
}

/*
 * Sends m from d and reads what the core did with it: true with its carry and
 * entry when it reached the owner, false with the core's own reply in *out,
 * the reply's tail in reply_bytes.
 */
bool
reaches(edge_lane_t *d, const msg_t *m, erx_file_carry_t *carry, uint32_t *entry, erx_file_reply_t *out)
{
	static uint8_t copy[ERX_FILE_COPY_MAX];
	uint32_t e = entry_free(d);

	lane_put(d, m, e);
	*entry = e;
	if (lane_stepped(d->label, e, carry) == LANE_CARRY)
		return (true);
	CHECK(erx_file_lane_reply(d->client, e, &d->rec[e], reply_bytes, copy, out) == ERX_FILE_LANE_REPLIED,
	    "the core neither handed on nor answered op %u", msg_op(m));
	return (false);
}

/* Sends m from d, which the core must answer itself: its status, its reply in *out. */
int32_t
at_core(edge_lane_t *d, const msg_t *m, erx_file_reply_t *out)
{
	erx_file_carry_t c;
	uint32_t e;

	CHECK(!reaches(d, m, &c, &e, out), "op %u reached the owner", c.op);
	return (out->status);
}

/* Sends m from d, which must reach the owner: its carry, the owner answering it ENOENT. */
erx_file_carry_t
at_owner(edge_lane_t *d, const msg_t *m)
{
	erx_file_carry_t c;
	erx_file_reply_t out;
	served_t done;
	uint32_t e;

	CHECK(reaches(d, m, &c, &e, &out), "op %u answered at the core, status %d", msg_op(m), out.status);
	CHECK(answer_status(&c, ENOENT, &done), "the owner's answer was dropped");
	(void)client_status(d, e, &out);
	return (c);
}

msg_t
read_msg(uint64_t open, uint64_t offset, uint32_t count)
{
	msg_t m = on_open(ERX_FILE_OP_READ, open);

	memcpy(m.head + OFF(read, offset), &offset, 8);
	memcpy(m.head + OFF(read, count), &count, 4);
	return (m);
}

/* The names of the tree the modes below fill: the root's "d", "f" and "g", and nothing in "d". */
const erx_file_fill_name_t root_names[3] = {
	{ .bytes = (const uint8_t *)"d", .len = 1, .type = ERX_P9_QTDIR, .path = 12 },
	{ .bytes = (const uint8_t *)"f", .len = 1, .path = 11 },
	{ .bytes = (const uint8_t *)"g", .len = 1, .path = 13 }
};

/*
 * The owner answers a getattr that reaches it, filling the root, complete,
 * "f" of 5,000 bytes with its first page, readable, "g", whose fill names no
 * access, and "d", complete and empty.
 */
void
tree_filled(edge_lane_t *a, uint64_t g)
{
	erx_file_fill_t f[4];
	erx_file_offer_t of = { .nfills = 4, .fills = f };
	erx_file_carry_t c;
	erx_file_reply_t out;
	uint32_t e;

	CHECK(reaches(a, M(getattr_msg(GRANT(g, "f"))), &c, &e, &out), "a getattr answered before any fill");
	f[0] = dir_fill(ROOT_TOP, 0, 3);
	f[0].names = root_names;
	f[1] = file_fill(11, 5000, 0, 1);
	f[2] = file_fill(13, 100, 0, 0);
	f[2].access = ERX_FILE_FILL_NONE;
	f[3] = dir_fill(12, 0, 0);
	CHECK(offer_reply(&c, ENOENT, NULL, &of).ok, "the reply with its fills was not answered");
	for (uint32_t i = 0; i < 4; i++)
		fill_taken(&f[i]);
	(void)client_status(a, e, &out);
	fills_free(&of);
}

/*
 * The path whose row a reply's report empties: a reply published while that
 * row still holds values fails.  UINT64_MAX watches none.
 */
uint64_t watched = UINT64_MAX;

/* The lane's publish, which the "reportfirst" and "model" builds call from erx_file_lane_answer before it publishes. */
void
driver_published(void)
{
	node_row_t *nr;

	if (watched == UINT64_MAX)
		return;
	nr = row_of(owner_of(core->owner[0].id), watched);
	CHECK(nr == NULL || !nr->filled, "a reply was published before its report was applied");
}

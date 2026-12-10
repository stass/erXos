/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The serving core's host driver (file_serve_driver.h), its modes of
 * a reply's fills and reports: a fill checked whole, the reserve a reply meets, the rows fills make and
 * reports empty, and a refill.
 */

#include <errno.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

#include "file_serve_driver.h"

/*
 * "A fill is checked whole before it is taken" and "An owner word comes back
 * once" for the places a reply hands in: a rename_open's new word and four
 * fills, one well formed within the share, one past the share, one whose
 * names repeat a name, one with a page at the index its size ends at.  With
 * the reserve empty the step answers short for the first fill's cells alone,
 * every place none; given that page, every place is answered once and the
 * edge's copies less its frees are the one word the core keeps.
 */
void
fills(void)
{
	static edge_lane_t a;
	uint32_t o, e;
	uint64_t g, gw, op, wold, dropped;
	int32_t s;
	erx_file_carry_t c;
	erx_file_reply_t out;
	erx_file_effects_t fx;
	erx_file_given_t word;
	erx_file_fill_t f[4];
	erx_file_fill_name_t repeated[12];
	erx_file_offer_t of = { .nfills = 4, .fills = f };
	msg_t m;

	names_made();
	o = owner_shaped(SHAPE(64 * 1024, 0));
	lane_up(&a, 1);
	g = grant_new(o, 1, ERX_FILE_RW, ROOT_TOP, gw = give());
	op = open_now(&a, GRANT(g, "dir", "y"), ERX_FILE_ACCESS_NONE, &s);
	m = rename_open_msg(op, GRANT(g, "dir"), "z");
	CHECK(send_record(&a, &m, &c, &e) == 0, "a rename_open did not reach the owner");
	wold = c.word[1];
	word = (erx_file_given_t){ .word = call_word() };
	f[0] = dir_fill(10, 0, 3);
	f[1] = file_fill(11, 40 * 4096, 0, 40);
	f[2] = dir_fill(12, 100, 12);
	memcpy(repeated, &fill_names[100], sizeof(repeated));
	repeated[6] = fill_names[105];
	f[2].names = repeated;
	f[3] = file_fill(13, 10 * 4096, 0, 11);
	dropped = erx_file_dropped(core);
	fx = offer_reply(&c, 0, &word, &of);
	CHECK(!fx.ok && fx.lack == 1 && fx.spare.first == NULL && erx_file_dropped(core) == dropped,
	    "a reserve short of the first fill's cell page answered ok %d lack %u", fx.ok, fx.lack);
	places_unanswered(&of, &word);
	edge_reserve_give(core, fx.lack);
	fx = offer_reply(&c, 0, &word, &of);
	CHECK(fx.ok && fx.lack == 0 && fx.ring != 0, "the reply given its page was not answered");
	CHECK(word.back.kind == ERX_FILE_BACK_FREE && word.back.word == wold,
	    "the rename_open's place did not answer the word it displaced, free");
	place_answered(&word);
	fill_taken(&f[0]);
	fills_not_taken_from(&of, 1);
	/*
	 * The call handed in 56 words and let 55 go, one of them the open's old
	 * word: the rows keep the grant's, the new one and the first fill's open.
	 */
	CHECK(call_words == 56 && call_let_go == 55, "the edge copied %llu words and let %llu go",
	    (unsigned long long)call_words, (unsigned long long)call_let_go);
	for (uint64_t w = 1; w < words_next; w++)
		CHECK((ledger[w] == WORD_HELD) == (w == gw || w == word.word || w == f[0].open.word), "word %llu held %u",
		    (unsigned long long)w, ledger[w]);
	(void)client_status(&a, e, &out);
	fills_free(&of);
	printf("ok fills\n");
}

/*
 * The short half of "A reply's fills meet the reserve": with the reserve
 * empty, a reply that fills a directory of 2,000 names and a file of 40 pages
 * answers short with the pages their cells need and changes nothing, the
 * record still in flight; given them it is answered, and the pages past the
 * keep go back, zeroed, at the step's end.  A fill larger than the share asks
 * for no pages; ten fills of half the share each ask for two fills' cells.
 */
void
meets(void)
{
	static edge_lane_t a;
	const uint64_t share = 1024 * 1024;
	uint32_t o, e;
	uint64_t g, dropped;
	erx_file_carry_t c;
	erx_file_reply_t out;
	erx_file_effects_t fx;
	erx_file_fill_t f[10];
	erx_file_offer_t of = { .nfills = 2, .fills = f };
	msg_t m;

	names_made();
	fill_opens = false;
	o = owner_shaped(SHAPE(share, 0));
	lane_up(&a, 1);
	g = grant_new(o, 1, ERX_FILE_RW, ROOT_TOP, give());
	m = getattr_msg(GRANT(g, "f"));
	CHECK(send_record(&a, &m, &c, &e) == 0, "a getattr did not reach the owner");
	f[0] = dir_fill(20, 0, 2000);
	f[1] = file_fill(21, 40 * 4096, 0, 40);
	dropped = erx_file_dropped(core);
	fx = offer_reply(&c, ENOENT, NULL, &of);
	CHECK(!fx.ok && fx.lack == 204 && erx_file_dropped(core) == dropped,
	    "2,040 cells asked for %u pages, not 204", fx.lack);
	places_unanswered(&of, NULL);
	edge_reserve_give(core, fx.lack);
	fx = offer_reply(&c, ENOENT, NULL, &of);
	CHECK(fx.ok && fx.lack == 0, "the reply given its pages was not answered");
	CHECK(edge_spare_back(fx.spare) == 204 - ERX_FILE_KEEP && core->reserve.count == ERX_FILE_KEEP,
	    "the pages past the keep did not go back at the step's end");
	fills_not_taken(&of);
	fills_free(&of);
	(void)client_status(&a, e, &out);

	/* A fill larger than the share asks for no pages. */
	CHECK(send_record(&a, &m, &c, &e) == 0, "a getattr did not reach the owner");
	of.nfills = 1;
	f[0] = file_fill(22, 300 * 4096, 0, 300);
	fx = offer_reply(&c, ENOENT, NULL, &of);
	CHECK(fx.ok && fx.lack == 0, "a fill past the share asked for %u pages", fx.lack);
	fills_not_taken(&of);
	fills_free(&of);
	(void)client_status(&a, e, &out);

	/* Ten fills of half the share each: two fit, 232 cells, 24 pages, six past the keep's 18. */
	CHECK(send_record(&a, &m, &c, &e) == 0, "a getattr did not reach the owner");
	of.nfills = 10;
	for (uint32_t i = 0; i < 10; i++)
		f[i] = file_fill(30 + i, 116 * 4096, 0, 116);
	fx = offer_reply(&c, ENOENT, NULL, &of);
	CHECK(!fx.ok && fx.lack == 24 - ERX_FILE_KEEP, "ten half-share fills lacked %u pages, not two fills' 6", fx.lack);
	places_unanswered(&of, NULL);
	edge_reserve_give(core, fx.lack);
	fx = offer_reply(&c, ENOENT, NULL, &of);
	CHECK(fx.ok && fx.lack == 0 && edge_spare_back(fx.spare) == 6, "the reply given its pages was not answered");
	fills_not_taken(&of);
	fills_free(&of);
	(void)client_status(&a, e, &out);
	CHECK(call_words == call_let_go, "an offer's word did not come back");
	edge_spare_back(erx_file_reserve_end(&core->reserve));
	printf("ok meets\n");
}

/*
 * "A fill is checked whole" (its taken case), "A reply's fills meet the
 * reserve" whole, "Dropped pages leave by their owner's list" and "An owner
 * word comes back once" for pages: fills are taken into rows, names and
 * pages, each charged to the share; a fill whose attributes name another
 * path, or a fill of a row the owner holds that carries a new open, is not
 * taken; a report empties the rows it names before the reply is published,
 * a row with a core open on it emptied and kept; each dropped page counts in
 * the share until erx_file_next hands its word back free, once; and at the
 * owner's end every page left goes the same way before its slot is reused.
 */
void
installs(void)
{
	static edge_lane_t a;
	const uint64_t price = 100, row = ERX_FILE_FILL_CELL + price, page = ERX_FILE_FILL_CELL + ERX_FILE_FILL_PAGE;
	uint32_t ow, e, nring;
	uint64_t g, charged, ring[1];
	erx_file_carry_t c;
	erx_file_reply_t out;
	erx_file_effects_t fx;
	erx_file_fill_t f[6];
	erx_file_offer_t of = { .nfills = 6, .fills = f };
	uint64_t reported_paths[1];
	owner_t *o;
	node_row_t *nr;

	names_made();
	ow = owner_shaped(SHAPE(64 * 1024, price));
	o = owner_of(ow);
	lane_up(&a, 1);
	g = grant_new(ow, 1, ERX_FILE_RW, ROOT_TOP, give());
	edge_reserve_give(core, 4);

	handed(&a, g, &c, &e);
	f[0] = dir_fill(10, 0, 3);
	f[1] = file_fill(11, 2 * 4096, 0, 2);
	f[2] = file_fill(12, 4096, 0, 1);
	f[2].attr.qid.e2 = 13;
	f[3] = dir_fill(14, 0, 1);
	f[3].access = ERX_FILE_FILL_READ;
	/* A name of 256 bytes, and a directory with a page. */
	f[4] = dir_fill(15, 0, 1);
	f[4].names = &(erx_file_fill_name_t){ .bytes = (const uint8_t *)name_text, .len = ERX_FILE_FILL_NAME_MAX + 1 };
	f[5] = file_fill(16, 4096, 0, 1);
	f[5].attr.mode = ERX_P9_S_IFDIR | 0755;
	f[5].access = ERX_FILE_FILL_NONE;
	fx = offer_reply(&c, ENOENT, NULL, &of);
	CHECK(fx.ok, "the reply with its fills was not answered");
	fill_taken(&f[0]);
	fill_taken(&f[1]);
	fills_not_taken_from(&of, 2);
	CHECK(o->charged == 2 * row + 3 * ERX_FILE_FILL_CELL + 2 * page, "the fills charged %llu",
	    (unsigned long long)o->charged);
	CHECK((nr = row_of(o, 10)) != NULL && nr->filled && nr->complete && nr->names != NULL && nr->pages == NULL,
	    "the directory's row does not hold its names");
	CHECK((nr = row_of(o, 11)) != NULL && nr->filled && nr->pages != NULL && o->pages_head != NULL,
	    "the file's row does not hold its pages");
	CHECK(row_of(o, 12) == NULL && row_of(o, 13) == NULL && row_of(o, 14) == NULL && row_of(o, 15) == NULL &&
	    row_of(o, 16) == NULL, "a fill not well formed made a row");
	(void)client_status(&a, e, &out);
	fills_free(&of);

	/* A fill of a node the owner holds with a new open is not taken, the row's values kept. */
	handed(&a, g, &c, &e);
	of.nfills = 1;
	f[0] = file_fill(11, 4096, 0, 1);
	fx = offer_reply(&c, ENOENT, NULL, &of);
	fills_not_taken(&of);
	CHECK(row_of(o, 11)->pages != NULL && row_of(o, 11)->attr.size == 2 * 4096, "a refused fill changed its row");
	(void)client_status(&a, e, &out);
	fills_free(&of);

	/*
	 * The report names both rows; the directory's has a core open on it and is
	 * emptied and kept, the file's ends and its two pages are dropped, the
	 * share still counting them.
	 */
	erx_file_node_hold(core, NAME((uint32_t)(row_of(o, 10) - core->node)), NODE_CORE_OPEN);
	handed(&a, g, &c, &e);
	of.nfills = 0;
	of.report = (erx_file_report_t){ .npaths = 2, .paths = (const uint64_t[]){ 10, 11 } };
	charged = o->charged;
	fx = offer_reply(&c, ENOENT, NULL, &of);
	CHECK(fx.ok && fx.port, "the reply with its report was not answered");
	CHECK((nr = row_of(o, 10)) != NULL && !nr->filled && nr->names == NULL, "a reported row kept its names");
	CHECK(row_of(o, 11) == NULL && o->pages_head == NULL && o->drop_head != NULL, "a reported file kept its pages");
	CHECK(o->charged == charged - 3 * ERX_FILE_FILL_CELL, "the report let charges go early: %llu of %llu",
	    (unsigned long long)o->charged, (unsigned long long)charged);
	(void)client_status(&a, e, &out);
	for (uint32_t i = 0; i < 2; i++) {
		charged = o->charged;
		CHECK(take_next(&c) && c.back.kind == ERX_FILE_BACK_FREE && c.owner == ow,
		    "a dropped page's word was not handed back free");
		CHECK(o->charged == charged - page, "a dropped page's charge did not leave with its word");
		owner_takes(&c);
	}
	CHECK(o->drop_head == NULL, "the dropped list is not empty");
	drain();
	CHECK(o->charged == row, "the ended row's charge stayed: %llu", (unsigned long long)o->charged);
	erx_file_node_let(core, NAME((uint32_t)(row_of(o, 10) - core->node)), NODE_CORE_OPEN);

	/* A whole report, then the owner's end with pages filled: every page word comes back once. */
	fill_opens = true;
	handed(&a, g, &c, &e);
	of.nfills = 1;
	of.report = (erx_file_report_t){ .whole = true };
	f[0] = file_fill(20, 3 * 4096, 0, 3);
	fx = offer_reply(&c, ENOENT, NULL, &of);
	CHECK(fx.ok && row_of(o, 20) == NULL && row_of(o, 10) == NULL, "a whole report left a row live");
	fill_taken(&f[0]);
	(void)client_status(&a, e, &out);
	fills_free(&of);
	drain();
	handed(&a, g, &c, &e);
	of.report = (erx_file_report_t){ .npaths = 1, .paths = reported_paths };
	reported_paths[0] = 99;
	f[0] = file_fill(21, 2 * 4096, 0, 2);
	fx = offer_reply(&c, ENOENT, NULL, &of);
	fill_taken(&f[0]);
	fills_free(&of);
	CHECK(owner_end(ow, ring, &nring, &port), "the owner's end refused");
	CHECK(o->drop_head != NULL && !o->live, "the ended owner's pages were not dropped");
	drain();
	CHECK(o->drop_head == NULL && o->cells.pages == NULL, "the ended owner's cells were kept");
	words_let_go();
	holds_nothing();
	edge_spare_back(erx_file_reserve_end(&core->reserve));
	printf("ok installs\n");
}

/*
 * A refill lets its row's old values go before it is reckoned: a held
 * directory whose names fill its owner's share takes a refill of as many
 * others at once, since names leave with no word to wait for, and the charge
 * is the share again, never past it.
 */
void
refill(void)
{
	static edge_lane_t a;
	const uint64_t share = ERX_FILE_FILL_CELL + 4 * ERX_FILE_FILL_CELL;
	uint32_t o, e;
	uint64_t g, other, held;
	erx_file_carry_t c;
	erx_file_reply_t out;
	erx_file_fill_t f[1];
	erx_file_offer_t of = { .nfills = 1, .fills = f };

	names_made();
	o = owner_shaped(SHAPE(share, 0));
	lane_up(&a, 1);
	g = grant_new(o, 1, ERX_FILE_RW, 20, give());
	other = grant_new(o, 1, ERX_FILE_RW, ROOT_TOP, give());
	CHECK(reaches(&a, M(getattr_msg(GRANT(g, "x"))), &c, &e, &out), "a walk in an empty root");
	f[0] = dir_fill(20, 0, 4);
	CHECK(offer_given(&c, &of).ok, "the fill's reply was not answered");
	fill_taken(&f[0]);
	(void)client_status(&a, e, &out);
	CHECK(row_of(owner_of(o), 20)->complete && owner_of(o)->charged == share, "the directory does not fill the share");
	CHECK(at_core(&a, M(open_msg(GRANT(g, NULL), ERX_FILE_ACCESS_NONE, 0)), &out) == 0, "a held directory");
	held = open_of(&out);

	/* The refill, on a record of the owner's other grant, which says nothing of the directory. */
	CHECK(reaches(&a, M(getattr_msg(GRANT(other, "f"))), &c, &e, &out), "a getattr in the other grant");
	fill_opens = false;
	f[0] = dir_fill(20, 4, 4);
	fill_opens = true;
	CHECK(offer_given(&c, &of).ok, "the refill's reply was not answered");
	fill_taken(&f[0]);
	(void)client_status(&a, e, &out);
	CHECK(row_of(owner_of(o), 20)->complete && owner_of(o)->charged == share && owner_charge_holds(core, owner_of(o)),
	    "a held directory's refill was refused for the names it replaces");
	CHECK(at_core(&a, M(getattr_msg(GRANT(g, "n00000"))), &out) == ENOENT, "a name the refill replaced is still known");

	CHECK(at_core(&a, M(on_open(ERX_FILE_OP_CLOSE, held)), &out) == 0, "the held directory's close");
	printf("ok refill\n");
}

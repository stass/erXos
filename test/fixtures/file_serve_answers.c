/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The serving core's host driver (file_serve_driver.h), its modes of the
 * records the core answers itself from resident rows, and the order of a
 * report and its reply.
 */

#include <errno.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

#include "file_serve_driver.h"

/*
 * The serving core answers from resident node rows ("The serving core holds
 * only its owner's states", the core's part, and "A core open rests on its
 * row's open", over a stand-in owner): getattr through complete names, a
 * first name they lack ENOENT, a read of resident pages and one past them at
 * the owner on the row's open, a core open for reading and one with no
 * access through no name, every open that writes, or names an access its
 * row's fill does not, at the owner; a report empties the row, so its next
 * getattr and read go to the owner while its core open keeps it, and the
 * core open's close ends at the core, its row's open closed after.  The
 * owner's charge is its recount, through a refill.
 */
void
answers(void)
{
	static edge_lane_t a;
	uint32_t ow, e;
	uint64_t g, open, none, rowword;
	erx_file_reply_t out;
	erx_file_carry_t c;
	erx_file_fill_t f[1];
	erx_file_offer_t of = { .nfills = 1, .fills = f };
	erx_file_getattr_reply_t attr;
	owner_t *o;

	memset(fill_page, 0x5a, sizeof(fill_page));
	ow = owner_shaped(SHAPE(64 * 1024, 100));
	o = owner_of(ow);
	lane_up(&a, 1);
	g = grant_new(ow, 1, ERX_FILE_RW, ROOT_TOP, give());
	edge_reserve_give(core, 4);
	tree_filled(&a, g);
	CHECK(owner_charge_holds(core, o), "the fills' charge is not its recount");

	/* getattr and its lookups from resident rows. */
	CHECK(at_core(&a, M(getattr_msg(GRANT(g, "f"))), &out) == 0, "a resident getattr failed");
	memcpy(&attr, out.head, sizeof(attr) - sizeof(attr.dev));
	CHECK(attr.attr.size == 5000 && attr.attr.qid.e2 == 11, "the getattr answered another node's attributes");
	CHECK(at_core(&a, M(getattr_msg(GRANT(g, NULL))), &out) == 0, "the root's getattr failed");
	CHECK(at_core(&a, M(getattr_msg(GRANT(g, "x"))), &out) == ENOENT, "a name complete names lack");
	(void)at_owner(&a, M(getattr_msg(GRANT(g, "d", "x"))));

	/* A core open for reading, and its reads. */
	CHECK(at_core(&a, M(open_msg(GRANT(g, "f"), ERX_FILE_ACCESS_READ, 0)), &out) == 0, "a core open");
	open = open_of(&out);
	rowword = row_of(o, 11)->row.word;
	CHECK(at_core(&a, M(read_msg(open, 10, 16)), &out) == 0 && out.tail.span[0].len == 16 &&
	    reply_bytes[out.tail.span[0].at] == 0x5a,
	    "a resident read");
	CHECK(at_core(&a, M(read_msg(open, 6000, 16)), &out) == 0 && out.tail.span[0].len == 0,
	    "a read past the size");
	c = at_owner(&a, M(read_msg(open, 4000, 200)));
	CHECK(c.nwords == 2 && c.word[1] == rowword, "a read past the resident pages went without its row's open");

	/* Every other open is the owner's. */
	(void)at_owner(&a, M(open_msg(GRANT(g, "f"), ERX_FILE_ACCESS_WRITE, 0)));
	(void)at_owner(&a, M(open_msg(GRANT(g, "f"), ERX_FILE_ACCESS_RDWR, 0)));
	(void)at_owner(&a, M(open_msg(GRANT(g, "f"), ERX_FILE_ACCESS_READ, ERX_FILE_OPEN_TRUNC)));
	(void)at_owner(&a, M(open_msg(GRANT(g, "x"), ERX_FILE_ACCESS_WRITE, ERX_FILE_OPEN_CREATE)));
	(void)at_owner(&a, M(open_msg(GRANT(g, "g"), ERX_FILE_ACCESS_READ, 0)));
	(void)at_owner(&a, M(open_msg(GRANT(g, "f"), ERX_FILE_ACCESS_NONE, 0)));
	(void)at_owner(&a, M(open_msg(GRANT(g, "f"), ERX_FILE_ACCESS_READ, ERX_FILE_OPEN_DIRECTORY)));
	CHECK(at_core(&a, M(open_msg(GRANT(g, NULL), ERX_FILE_ACCESS_NONE, 0)), &out) == 0, "a held root");
	none = open_of(&out);
	CHECK(at_core(&a, M(getattr_msg(AT(none, "f"))), &out) == 0, "a getattr from a core open");

	/* A refill of the file without an open: its new values replace the old, charged as recounted. */
	CHECK(reaches(&a, M(getattr_msg(GRANT(g, "d", "y"))), &c, &e, &out), "a walk past an empty name");
	fill_opens = false;
	f[0] = file_fill(11, 9000, 1, 2);
	CHECK(offer_reply(&c, ENOENT, NULL, &of).ok, "the refill's reply was not answered");
	fill_taken(&f[0]);
	(void)client_status(&a, e, &out);
	fills_free(&of);
	fill_opens = true;
	CHECK(row_of(o, 11)->attr.size == 9000 && owner_charge_holds(core, o), "the refill's charge is not its recount");
	drain();
	CHECK(owner_charge_holds(core, o), "the refill's dropped pages left the charge apart from its recount");

	/* A refill naming no access narrows what the core opens, though the row's open still reads. */
	CHECK(reaches(&a, M(getattr_msg(GRANT(g, "d", "w"))), &c, &e, &out), "a walk past an empty name");
	fill_opens = false;
	f[0] = file_fill(11, 9000, 1, 0);
	f[0].access = ERX_FILE_FILL_NONE;
	CHECK(offer_reply(&c, ENOENT, NULL, &of).ok, "the narrowing refill's reply was not answered");
	fill_taken(&f[0]);
	(void)client_status(&a, e, &out);
	fills_free(&of);
	fill_opens = true;
	drain();
	(void)at_owner(&a, M(open_msg(GRANT(g, "f"), ERX_FILE_ACCESS_READ, 0)));

	/* A report empties the row; its core open keeps it, and its records go to the owner. */
	CHECK(reaches(&a, M(getattr_msg(GRANT(g, "d", "z"))), &c, &e, &out), "a walk past an empty name");
	of.nfills = 0;
	of.report = (erx_file_report_t){ .npaths = 1, .paths = (const uint64_t[]){ 11 } };
	CHECK(offer_reply(&c, ENOENT, NULL, &of).ok, "the report's reply was not answered");
	(void)client_status(&a, e, &out);
	CHECK(row_of(o, 11) != NULL && !row_of(o, 11)->filled, "the reported row was not emptied and kept");
	/* Its dropped page goes back first. */
	drain();
	(void)at_owner(&a, M(getattr_msg(GRANT(g, "f"))));
	c = at_owner(&a, M(read_msg(open, 10, 16)));
	CHECK(c.word[1] == rowword, "a read on the emptied row went without its row's open");
	drain();
	CHECK(at_core(&a, M(on_open(ERX_FILE_OP_CLOSE, open)), &out) == 0, "a core open's close");
	CHECK(row_of(o, 11) == NULL, "the emptied row outlived its last core open");
	drain();
	CHECK(at_core(&a, M(on_open(ERX_FILE_OP_CLOSE, none)), &out) == 0, "the held root's close");
	CHECK(owner_charge_holds(core, o), "the charge is not its recount");
	printf("ok answers\n");
}

/*
 * FAT fills no names: an owner whose shape says its tree fills none has a
 * complete directory's fill refused and its attributes alone taken, so every
 * lookup reaches it, while a getattr and an open with no access of the root
 * itself are answered at the core.
 */
void
nonames(void)
{
	static edge_lane_t a;
	uint32_t ow, e;
	uint64_t g;
	erx_file_reply_t out;
	erx_file_carry_t c;
	erx_file_fill_t f[2];
	erx_file_offer_t of = { .nfills = 2, .fills = f };

	ow = owner_shaped(&(erx_file_owner_shape_t){ .share = 64 * 1024, .names = false });
	lane_up(&a, 1);
	g = grant_new(ow, 1, ERX_FILE_RW, ROOT_TOP, give());
	edge_reserve_give(core, 2);
	CHECK(reaches(&a, M(getattr_msg(GRANT(g, NULL))), &c, &e, &out), "a getattr answered before a fill");
	f[0] = dir_fill(12, 0, 0);
	f[0].complete = false;
	f[1] = dir_fill(ROOT_TOP, 0, 3);
	f[1].names = root_names;
	CHECK(offer_reply(&c, ENOENT, NULL, &of).ok, "the reply was not answered");
	fill_taken(&f[0]);
	fills_not_taken_from(&of, 1);
	(void)client_status(&a, e, &out);
	CHECK(reaches(&a, M(getattr_msg(GRANT(g, NULL))), &c, &e, &out), "the root's fill was taken");
	f[0] = dir_fill(ROOT_TOP, 0, 0);
	f[0].complete = false;
	of.nfills = 1;
	CHECK(offer_reply(&c, ENOENT, NULL, &of).ok, "the reply was not answered");
	fill_taken(&f[0]);
	(void)client_status(&a, e, &out);
	CHECK(at_core(&a, M(getattr_msg(GRANT(g, NULL))), &out) == 0, "the root's attributes");
	(void)at_owner(&a, M(getattr_msg(GRANT(g, "x"))));
	CHECK(at_core(&a, M(open_msg(GRANT(g, NULL), ERX_FILE_ACCESS_NONE, 0)), &out) == 0, "a held root");
	printf("ok nonames\n");
}

/* "The serving core holds only its owner's states": the change report is applied before the reply leaves. */
void
reportfirst(void)
{
	static edge_lane_t a;
	uint32_t ow, e;
	uint64_t g;
	erx_file_reply_t out;
	erx_file_carry_t c;
	erx_file_offer_t of = { .report = { .npaths = 1, .paths = (const uint64_t[]){ 11 } } };

	ow = owner_shaped(SHAPE(64 * 1024, 0));
	lane_up(&a, 1);
	g = grant_new(ow, 1, ERX_FILE_RW, ROOT_TOP, give());
	edge_reserve_give(core, 4);
	tree_filled(&a, g);
	CHECK(reaches(&a, M(getattr_msg(GRANT(g, "d", "x"))), &c, &e, &out), "a walk past an empty name");
	watched = 11;
	CHECK(offer_reply(&c, ENOENT, NULL, &of).ok, "the report's reply was not answered");
	watched = UINT64_MAX;
	(void)client_status(&a, e, &out);
	drain();
	(void)at_owner(&a, M(getattr_msg(GRANT(g, "f"))));
	printf("ok reportfirst\n");
}

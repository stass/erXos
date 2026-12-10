/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The C half of test/host/erx_file_reserve_test.rb: the file core's two
 * shared modules, liberx/erx_file_reserve.c and liberx/erx_avl.c, driven
 * directly, and the row "One reserve for /tmp and the owners" of
 * docs/design-file-requests.md, "Tests".  Each mode checks what it runs,
 * prints "<mode> ok" when everything held and stops at the first thing
 * that did not, naming it.
 *
 * "reserve": the keep, give, take, covers and spare, a cell set's count of
 * the pages it must cut, its cells, its end, and a reserve that runs out.
 * "avl": random inserts and deletes, each followed by a check of the
 * links, every balance against the heights and the ordered walk; and
 * erx_name_cmp's order.  "shared": /tmp's tree fills its cap with
 * directories, a bare cell set standing in for an owner fills its share
 * with names and pages, both end, and the tree then fills its cap again.
 */

#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "erx/file_reserve.h"
#include "erx/tmp_tree.h"
#include "erx_avl.h"

static void
die(const char *why)
{
	printf("failed: %s\n", why);
	exit(1);
}

static void
expect(bool holds, const char *why)
{
	if (!holds)
		die(why);
}

/* Pages from the domain, and back to it: counted, each filled so that a
 * page that comes back unzeroed shows. */
static uint64_t domain_given, domain_returned;

static void *
domain_page(void)
{
	void *page = aligned_alloc(ERX_FILE_RESERVE_PAGE, ERX_FILE_RESERVE_PAGE);

	if (page == NULL)
		die("out of memory");
	memset(page, 0xa5, ERX_FILE_RESERVE_PAGE);
	domain_given++;
	return page;
}

static void
give(erx_file_reserve_t *r, uint64_t n)
{
	while (n-- > 0)
		erx_file_reserve_give(r, domain_page());
}

/* Every spare page back to the domain, each wholly zero; how many. */
static uint64_t
spare_back(erx_file_spare_t spare)
{
	static const uint8_t zero[ERX_FILE_RESERVE_PAGE];
	void *page;
	uint64_t n = 0;

	while ((page = erx_file_reserve_next(&spare)) != NULL) {
		expect(memcmp(page, zero, sizeof(zero)) == 0,
		    "a spare page still holds what it held");
		free(page);
		n++;
	}
	domain_returned += n;
	return n;
}

/* ------------------------------------------------------------------------
 * reserve
 * --------------------------------------------------------------------- */

static void
reserve_mode(void)
{
	erx_file_reserve_t r;
	erx_cells_t c;
	uint8_t *cells[21];
	uint32_t lack = 0;
	void *page;
	size_t i, j;

	erx_file_reserve_init(&r, 2);
	expect(erx_file_reserve_covers(&r, 0, &lack), "an empty reserve covers no page");
	expect(!erx_file_reserve_covers(&r, 3, &lack) && lack == 3,
	    "an empty reserve lacks every page asked for");
	expect(!erx_file_reserve_covers(&r, UINT64_MAX, &lack) && lack == UINT32_MAX,
	    "a lack past 32 bits is clamped");
	expect(erx_file_reserve_take(&r) == NULL && r.count == 0, "an empty reserve refuses a take");
	expect(!erx_cells_init(&c, 0) && !erx_cells_init(&c, 24) &&
	    !erx_cells_init(&c, ERX_FILE_RESERVE_PAGE - ERX_CELLS_HEAD + 16),
	    "a cell size that is no multiple of 16 or fits no page is refused");
	give(&r, 5);
	expect(r.count == 5 && erx_file_reserve_covers(&r, 5, &lack), "five pages given");
	expect(!erx_file_reserve_covers(&r, 7, &lack) && lack == 2, "two short of seven");
	page = erx_file_reserve_take(&r);
	expect(r.count == 4, "a take counts");
	erx_file_reserve_give(&r, page);
	expect(spare_back(erx_file_reserve_spare(&r)) == 3 && r.count == 2, "the spare is every page past the keep");
	expect(erx_file_reserve_spare(&r).first == NULL, "nothing past the keep, no spare");

	/* A cell set of the tree's charged size: ten cells to a page. */
	expect(erx_cells_init(&c, ERX_TMP_CELL), "a cell of the tree's size fits");
	expect(erx_cells_take(&c, &(erx_file_reserve_t){ .keep = 0 }) == NULL && c.nfree == 0 && c.pages == NULL,
	    "a set over an empty reserve refuses a take");
	expect(erx_cells_pages(&c, 0) == 0 && erx_cells_pages(&c, 1) == 1 &&
	    erx_cells_pages(&c, 10) == 1 && erx_cells_pages(&c, 11) == 2,
	    "a set with no cell cuts a page for every ten");
	give(&r, 1);
	for (i = 0; i < 11; i++) {
		cells[i] = erx_cells_take(&c, &r);
		memset(cells[i], (int)i, ERX_TMP_CELL);
		expect((uintptr_t)cells[i] % 16 == 0, "a cell is aligned for any record");
		expect((uintptr_t)cells[i] % ERX_FILE_RESERVE_PAGE >= ERX_CELLS_HEAD &&
		    (uintptr_t)cells[i] % ERX_FILE_RESERVE_PAGE + ERX_TMP_CELL <=
		    ERX_FILE_RESERVE_PAGE, "a cell lies inside its page, past the head");
		for (j = 0; j < i; j++)
			expect(cells[j] != cells[i], "a cell is handed out twice");
	}
	expect(r.count == 1 && c.nfree == 9, "eleven cells cut two pages");
	expect(erx_cells_pages(&c, 9) == 0 && erx_cells_pages(&c, 10) == 1,
	    "the free cells count before a page is cut");
	for (i = 0; i < 11; i++)
		erx_cells_free(&c, cells[i]);
	expect(c.nfree == 20 && erx_cells_pages(&c, 20) == 0, "freed cells are taken again");
	for (i = 0; i < 21; i++)
		cells[i] = erx_cells_take(&c, &r);
	expect(r.count == 0 && c.nfree == 9, "a freed cell is taken before a page is cut");

	/* Running out: an empty reserve covers nothing more. */
	expect(!erx_file_reserve_covers(&r, erx_cells_pages(&c, 10), &lack) && lack == 1,
	    "an empty reserve lacks the page the next cell needs");
	erx_cells_end(&c, &r);
	expect(r.count == 3 && c.nfree == 0 && c.free == NULL && c.pages == NULL,
	    "an end gives back every page cut");
	expect(c.size == ERX_TMP_CELL && erx_cells_pages(&c, 1) == 1,
	    "an ended set keeps its size");
	expect(spare_back(erx_file_reserve_end(&r)) == 3 && r.count == 0, "at its end, every page is spare");
	expect(domain_given == domain_returned, "every page went back to the domain");
	puts("reserve ok");
}

/* ------------------------------------------------------------------------
 * avl
 * --------------------------------------------------------------------- */

#define AVL_KEYS	1500
#define AVL_STEPS	30000

struct keyed {
	erx_avl_t	link;
	uint64_t	key;
	bool		in;
};

static struct keyed keyed[AVL_KEYS];

static uint64_t
next_random(uint64_t *state)
{
	*state ^= *state << 13;
	*state ^= *state >> 7;
	*state ^= *state << 17;
	return *state;
}

/* The height of a subtree whose links and balances must agree. */
static int
height(const erx_avl_t *n)
{
	int l, r;

	if (n == NULL)
		return 0;
	expect(n->left == NULL || n->left->parent == n, "a left child's parent link is wrong");
	expect(n->right == NULL || n->right->parent == n, "a right child's parent link is wrong");
	l = height(n->left);
	r = height(n->right);
	expect(n->balance == r - l, "a balance is not its heights' difference");
	expect(n->balance >= -1 && n->balance <= 1, "a link is out of balance");
	return 1 + (l > r ? l : r);
}

static void
avl_check(const erx_avl_t *root, uint64_t count)
{
	const erx_avl_t *a;
	uint64_t seen = 0, last = 0;

	expect(root == NULL || root->parent == NULL, "the root has a parent");
	height(root);
	for (a = erx_avl_first(root); a != NULL; a = erx_avl_next(a)) {
		uint64_t key = ERX_CONTAINER(a, struct keyed, link)->key;

		expect(seen == 0 || key > last, "the walk's keys do not rise");
		last = key;
		seen++;
	}
	expect(seen == count, "the walk does not visit every link once");
}

static void
avl_insert(erx_avl_t **root, struct keyed *k)
{
	erx_avl_t **slot = root, *parent = NULL;

	while (*slot != NULL) {
		parent = *slot;
		slot = k->key < ERX_CONTAINER(parent, struct keyed, link)->key ?
		    &parent->left : &parent->right;
	}
	erx_avl_link(root, parent, slot, &k->link);
}

static void
name_order(void)
{
	static const struct { const char *a, *b; int sign; } names[] = {
		{ "a", "b", -1 }, { "b", "a", 1 }, { "ab", "a", 1 }, { "a", "ab", -1 },
		{ "abc", "abc", 0 }, { "", "", 0 }, { "", "a", -1 }, { "\xff", "\x01", 1 },
	};
	size_t i;
	int c;

	for (i = 0; i < sizeof(names) / sizeof(names[0]); i++) {
		c = erx_name_cmp((const uint8_t *)names[i].a, strlen(names[i].a),
		    (const uint8_t *)names[i].b, strlen(names[i].b));
		expect((c > 0) - (c < 0) == names[i].sign, "names are out of order");
	}
}

static void
avl_mode(void)
{
	erx_avl_t *root = NULL;
	uint64_t state = 0x9e3779b97f4a7c15u, count = 0;
	struct keyed *k;
	size_t i;

	for (i = 0; i < AVL_KEYS; i++)
		keyed[i].key = i * 7 + 3;
	/* Rising keys first, the shape that unbalances a plain tree most. */
	for (i = 0; i < AVL_KEYS / 2; i++, count++) {
		keyed[i].in = true;
		avl_insert(&root, &keyed[i]);
	}
	avl_check(root, count);
	for (i = 0; i < AVL_STEPS; i++) {
		k = &keyed[next_random(&state) % AVL_KEYS];
		if (k->in) {
			erx_avl_unlink(&root, &k->link);
			count--;
		} else {
			avl_insert(&root, k);
			count++;
		}
		k->in = !k->in;
		avl_check(root, count);
	}
	for (i = 0; i < AVL_KEYS; i++)
		if (keyed[i].in) {
			erx_avl_unlink(&root, &keyed[i].link);
			avl_check(root, --count);
		}
	expect(root == NULL, "a tree emptied of every link has a root");
	name_order();
	puts("avl ok");
}

/* ------------------------------------------------------------------------
 * shared: "One reserve for /tmp and the owners"
 * --------------------------------------------------------------------- */

#define SHARED_CAP	(256u << 10)
#define OWNER_NAMES	25
#define OWNER_PAGES	5

/* Directories made in the tree's root until its cap refuses; the domain
 * pages the fill took. */
static uint64_t
tree_fill(erx_tmp_tree_t *t, erx_file_reserve_t *r, uint64_t *stamp)
{
	uint64_t before = domain_given;
	erx_tmp_request_t q;
	erx_tmp_reply_t reply;
	char name[16];
	uint32_t lack;
	int made;

	for (made = 0; ; made++) {
		snprintf(name, sizeof(name), "d%04d", made);
		q = (erx_tmp_request_t){ .op = ERX_TMP_MAKE, .u.make = { .dir = 1,
		    .name = { (const uint8_t *)name, strlen(name) },
		    .what = ERX_TMP_MAKE_DIRECTORY, .mode = 0755 } };
		(*stamp)++;
		while (erx_tmp_step(t, r, &q, *stamp, 1, &reply, &lack) == ERX_TMP_SHORT)
			give(r, lack);
		if (reply.error != 0)
			break;
	}
	expect(made > 100, "the tree's cap held too few directories");
	return domain_given - before;
}

static void
shared_mode(void)
{
	erx_file_reserve_t r;
	erx_cells_t owner;
	erx_tmp_tree_t *t;
	uint8_t *names[OWNER_NAMES], *pages[OWNER_PAGES];
	void *tree_page = aligned_alloc(ERX_TMP_PAGE, ERX_TMP_PAGE);
	uint64_t stamp = 1, first, second, idle;
	uint32_t lack;
	size_t i;

	if (tree_page == NULL)
		die("out of memory");
	erx_file_reserve_init(&r, ERX_TMP_KEEP);
	t = erx_tmp_tree_new(tree_page, SHARED_CAP, 1, 1);
	first = tree_fill(t, &r, &stamp);

	/* The owner's share: cells holding names, and whole pages of data. */
	expect(erx_cells_init(&owner, ERX_TMP_CELL), "an owner's cell fits");
	if (!erx_file_reserve_covers(&r, erx_cells_pages(&owner, OWNER_NAMES) + OWNER_PAGES,
	    &lack))
		give(&r, lack);
	for (i = 0; i < OWNER_NAMES; i++) {
		names[i] = erx_cells_take(&owner, &r);
		memset(names[i], 'n', ERX_TMP_CELL);
	}
	for (i = 0; i < OWNER_PAGES; i++) {
		pages[i] = erx_file_reserve_take(&r);
		memset(pages[i], 'p', ERX_FILE_RESERVE_PAGE);
	}

	/* Both end: every page either cut is back in the reserve. */
	for (i = 0; i < OWNER_PAGES; i++)
		erx_file_reserve_give(&r, pages[i]);
	for (i = 0; i < OWNER_NAMES; i++)
		erx_cells_free(&owner, names[i]);
	erx_cells_end(&owner, &r);
	erx_tmp_tree_end(t, &r);
	expect(domain_given - domain_returned == r.count,
	    "a page is held by neither holder nor the reserve");

	/* One spare, zeroed, leaves the keep. */
	spare_back(erx_file_reserve_spare(&r));
	idle = domain_given - domain_returned;
	expect(idle == ERX_TMP_KEEP && r.count == ERX_TMP_KEEP,
	    "the core holds other than the keep in idle pages");

	/* The tree fills its cap again, taking from the domain only what the
	 * keep does not hold. */
	t = erx_tmp_tree_new(tree_page, SHARED_CAP, 1, 1);
	stamp = 1;
	second = tree_fill(t, &r, &stamp);
	expect(second + ERX_TMP_KEEP == first,
	    "the second fill took other than the first less the keep");
	erx_tmp_tree_end(t, &r);
	spare_back(erx_file_reserve_end(&r));
	expect(r.count == 0 && domain_given == domain_returned,
	    "every page went back to the domain");
	free(tree_page);
	puts("shared ok");
}

int
main(int argc, char **argv)
{
	if (argc == 2 && strcmp(argv[1], "reserve") == 0)
		reserve_mode();
	else if (argc == 2 && strcmp(argv[1], "avl") == 0)
		avl_mode();
	else if (argc == 2 && strcmp(argv[1], "shared") == 0)
		shared_mode();
	else
		die("usage: file_reserve_driver reserve|avl|shared");
	return 0;
}

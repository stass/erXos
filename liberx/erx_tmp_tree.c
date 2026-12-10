/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * /tmp's tree (include/erx/tmp_tree.h; docs/design-tmp.md, "Data model"),
 * the C form of erlang/apps/erx_files/src/erx_ramfs_core.erl, which stays
 * in the tree as its oracle and gives every rule here its order.
 *
 * Nodes are found by inode number, a directory's entries by name and by
 * the sequence number each took when it was made, and a file's chunks by
 * index, each through one balanced tree (an AVL tree with parent links,
 * walked by loops, never by recursion).  Every operation runs its checks
 * and computes its charge first, then the pages it needs, and only then
 * changes the tree, so a refusal and a short answer leave it as it was.
 *
 * Memory: a file's chunk and a link's text take one page each from the
 * reserve; nodes, entries and chunk records are cells of a size class,
 * cut from reserve pages when a class has no free cell.  A cell freed
 * goes back to its class, a page freed to the reserve.  The charges the
 * cap bounds are the oracle's, not this memory: see "Charges" there.
 */

#include <errno.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <string.h>
#include <strings.h>

#include "erx/tmp_tree.h"

#define MODE_BITS	07777u
#define ROOT_MODE	01777u
#define LINK_MODE	0777u
#define OWNER_READ	0400u
#define OWNER_WRITE	0200u
#define OWNER_SEARCH	0100u

#define CONTAINER(p, type, member) \
	((type *)(void *)((char *)(p) - offsetof(type, member)))

/* An AVL tree's link; balance is the right height less the left. */
struct avl {
	struct avl	*left, *right, *parent;
	int		 balance;
};

struct chunk {
	struct avl	 link;
	uint64_t	 index;
	uint8_t		*page;
};

struct node;

struct entry {
	struct avl	 by_name;
	struct avl	 by_seq;
	uint64_t	 seq;
	struct node	*node;
	uint8_t		 len;
	uint8_t		 name[];	/* as long as the entry's class allows */
};

struct node {
	struct avl	 by_ino;
	uint64_t	 ino, version;
	int64_t		 size, atime, mtime, ctime;
	uint32_t	 links;
	uint64_t	 opens;
	uint16_t	 mode;
	uint8_t		 kind;		/* enum erx_tmp_kind */
	bool		 walked;	/* a fid of the tree's grant names it */
	union {
		struct {
			struct avl	*chunks;
			uint64_t	 count;
		} file;
		struct {
			struct node	*parent;	/* NULL once its name is gone */
			struct avl	*names, *order;
			uint64_t	 next_seq, count;
		} dir;
		struct {
			uint8_t		*text;
		} link;
	} u;
};

/* A size class of cells: its free cells and how many fit a page. */
struct cells {
	void		*free;
	uint64_t	 nfree;
	uint32_t	 size, per_page;
};

/* A page cut into cells starts with this link; its cells follow. */
#define CELL_PAGE_HEAD	16u
#define ROUND16(n)	(((n) + 15u) & ~(size_t)15u)
#define ENTRY_SIZE(name_max) ROUND16(offsetof(struct entry, name) + (name_max))
/* The longest name a short entry holds: it is then 128 bytes. */
#define ENTRY_SHORT_NAME 47u
/* The longest text a text cell holds; a longer one takes a page. */
#define TEXT_CELL_MAX	1024u

/*
 * The size classes.  Entries and link texts come in classes by length, so
 * the memory a name or a text takes stays within a few times its charge
 * (the counting test "memory per charge" bounds it).
 */
enum cell_class {
	CELL_NODE,
	CELL_CHUNK,
	CELL_ENTRY_SHORT,
	CELL_ENTRY_LONG,
	CELL_TEXT_64,
	CELL_TEXT_256,
	CELL_TEXT_1024,
	CELL_CLASSES
};

struct erx_tmp_tree {
	struct avl	*nodes;
	uint64_t	 node_count;
	struct node	 root;
	uint64_t	 held, cap;
	void		*reserve;	/* free pages, linked through their first word */
	uint32_t	 reserved, keep;
	void		*cell_pages;	/* pages cut into cells, linked the same way */
	struct cells	 cells[CELL_CLASSES];
	erx_tmp_counts_t counts;
};

_Static_assert(sizeof(struct erx_tmp_tree) <= ERX_TMP_PAGE, "the tree fits its page");
_Static_assert(ENTRY_SIZE(ENTRY_SHORT_NAME) == 128, "a short entry is 128 bytes");
_Static_assert(ENTRY_SIZE(ERX_TMP_NAME_MAX) <= ERX_TMP_PAGE - CELL_PAGE_HEAD, "an entry fits a page");

static const size_t cell_sizes[CELL_CLASSES] = {
	[CELL_NODE] = ROUND16(sizeof(struct node)),
	[CELL_CHUNK] = ROUND16(sizeof(struct chunk)),
	[CELL_ENTRY_SHORT] = ENTRY_SIZE(ENTRY_SHORT_NAME),
	[CELL_ENTRY_LONG] = ENTRY_SIZE(ERX_TMP_NAME_MAX),
	[CELL_TEXT_64] = 64, [CELL_TEXT_256] = 256, [CELL_TEXT_1024] = TEXT_CELL_MAX,
};

/*
 * What a step will take, counted before it changes anything: whole pages
 * (chunks, a link's text) and cells of each class.
 */
struct demand {
	uint64_t	pages;
	uint64_t	cells[CELL_CLASSES];
};

/* A step's answer before the dispatcher: a reply, a refusal or short. */
#define SHORT	(-1)

static void	avl_link(struct avl **, struct avl *, struct avl **, struct avl *);
static void	avl_unlink(struct avl **, struct avl *);
static struct avl *avl_first(const struct avl *);
static struct avl *avl_next(const struct avl *);

/* ------------------------------------------------------------------------
 * Balanced trees
 * --------------------------------------------------------------------- */

/* Puts new in old's place under old's parent, or at the root. */
static void
avl_replace(struct avl **root, struct avl *old, struct avl *new)
{
	struct avl *p = old->parent;

	if (p == NULL)
		*root = new;
	else if (p->left == old)
		p->left = new;
	else
		p->right = new;
	if (new != NULL)
		new->parent = p;
}

static void
avl_rotate_left(struct avl **root, struct avl *x)
{
	struct avl *y = x->right;

	x->right = y->left;
	if (y->left != NULL)
		y->left->parent = x;
	avl_replace(root, x, y);
	y->left = x;
	x->parent = y;
}

static void
avl_rotate_right(struct avl **root, struct avl *x)
{
	struct avl *y = x->left;

	x->left = y->right;
	if (y->right != NULL)
		y->right->parent = x;
	avl_replace(root, x, y);
	y->right = x;
	x->parent = y;
}

/*
 * Rebalances x, whose balance is 2 or -2, by one or two rotations;
 * answers whether its subtree came out lower than it was.
 */
static bool
avl_rebalance(struct avl **root, struct avl *x)
{
	struct avl *y, *z;

	if (x->balance == 2) {
		y = x->right;
		if (y->balance >= 0) {
			avl_rotate_left(root, x);
			if (y->balance == 0) {
				x->balance = 1;
				y->balance = -1;
				return false;
			}
			x->balance = 0;
			y->balance = 0;
			return true;
		}
		z = y->left;
		avl_rotate_right(root, y);
		avl_rotate_left(root, x);
		x->balance = z->balance == 1 ? -1 : 0;
		y->balance = z->balance == -1 ? 1 : 0;
		z->balance = 0;
		return true;
	}
	y = x->left;
	if (y->balance <= 0) {
		avl_rotate_right(root, x);
		if (y->balance == 0) {
			x->balance = -1;
			y->balance = 1;
			return false;
		}
		x->balance = 0;
		y->balance = 0;
		return true;
	}
	z = y->right;
	avl_rotate_left(root, y);
	avl_rotate_right(root, x);
	x->balance = z->balance == -1 ? 1 : 0;
	y->balance = z->balance == 1 ? -1 : 0;
	z->balance = 0;
	return true;
}

/* Attaches n at slot, a NULL child pointer of parent (or the root). */
static void
avl_link(struct avl **root, struct avl *parent, struct avl **slot,
    struct avl *n)
{
	struct avl *child = n, *p;

	n->left = n->right = NULL;
	n->parent = parent;
	n->balance = 0;
	*slot = n;
	for (p = parent; p != NULL; child = p, p = p->parent) {
		p->balance += child == p->left ? -1 : 1;
		if (p->balance == 0)
			return;
		if (p->balance == 2 || p->balance == -2) {
			avl_rebalance(root, p);
			return;
		}
	}
}

static void
avl_unlink(struct avl **root, struct avl *n)
{
	struct avl *parent, *s, *child, *up;
	bool left, up_left;

	if (n->left == NULL || n->right == NULL) {
		child = n->left != NULL ? n->left : n->right;
		parent = n->parent;
		left = parent != NULL && parent->left == n;
		avl_replace(root, n, child);
	} else {
		/* n's successor s, which has no left child, takes n's place. */
		for (s = n->right; s->left != NULL; s = s->left)
			;
		if (s->parent == n) {
			parent = s;
			left = false;
		} else {
			parent = s->parent;
			left = true;
			parent->left = s->right;
			if (s->right != NULL)
				s->right->parent = parent;
			s->right = n->right;
			n->right->parent = s;
		}
		s->left = n->left;
		n->left->parent = s;
		s->balance = n->balance;
		avl_replace(root, n, s);
	}
	/* The side that lost height climbs until a subtree keeps its own. */
	while (parent != NULL) {
		up = parent->parent;
		up_left = up != NULL && up->left == parent;
		parent->balance += left ? 1 : -1;
		if (parent->balance == 1 || parent->balance == -1)
			return;
		if (parent->balance != 0 && !avl_rebalance(root, parent))
			return;
		parent = up;
		left = up_left;
	}
}

/* The first link in order; like strchr, it hands back what it was
 * given without its const. */
static struct avl *
avl_first(const struct avl *n)
{
	if (n != NULL)
		while (n->left != NULL)
			n = n->left;
	return (struct avl *)(uintptr_t)n;
}

static struct avl *
avl_next(const struct avl *n)
{
	const struct avl *p;

	if (n->right != NULL)
		return avl_first(n->right);
	for (p = n->parent; p != NULL && n == p->right; n = p, p = p->parent)
		;
	return (struct avl *)(uintptr_t)p;
}

/* ------------------------------------------------------------------------
 * Pages and cells
 * --------------------------------------------------------------------- */

static void
page_push(void **list, void *page)
{
	*(void **)page = *list;
	*list = page;
}

static void *
page_pop(void **list)
{
	void *page = *list;

	*list = *(void **)page;
	return page;
}

static void
cells_init(struct cells *c, size_t size)
{
	c->free = NULL;
	c->nfree = 0;
	c->size = (uint32_t)size;
	c->per_page = (uint32_t)((ERX_TMP_PAGE - CELL_PAGE_HEAD) / size);
}

/* The pages a class must cut to hand out n cells. */
static uint64_t
cells_pages(const struct cells *c, uint64_t n)
{
	return n <= c->nfree ? 0 : (n - c->nfree + c->per_page - 1) / c->per_page;
}

/* A page from the reserve, which the step's demand made sure holds it. */
static void *
take_page(erx_tmp_tree_t *t)
{
	t->reserved--;
	return page_pop(&t->reserve);
}

static void
free_page(erx_tmp_tree_t *t, void *page)
{
	page_push(&t->reserve, page);
	t->reserved++;
}

static void *
cell_take(erx_tmp_tree_t *t, struct cells *c)
{
	uint8_t *page;
	uint32_t i;

	if (c->nfree == 0) {
		page = take_page(t);
		page_push(&t->cell_pages, page);
		for (i = 0; i < c->per_page; i++)
			page_push(&c->free, page + CELL_PAGE_HEAD + (size_t)i * c->size);
		c->nfree = c->per_page;
	}
	c->nfree--;
	return page_pop(&c->free);
}

static void
cell_free(struct cells *c, void *cell)
{
	page_push(&c->free, cell);
	c->nfree++;
}

static enum cell_class
entry_class(size_t len)
{
	return len <= ENTRY_SHORT_NAME ? CELL_ENTRY_SHORT : CELL_ENTRY_LONG;
}

/* A link text's class, or CELL_CLASSES for a text that takes a page. */
static enum cell_class
text_class(size_t len)
{
	if (len <= 64)
		return CELL_TEXT_64;
	if (len <= 256)
		return CELL_TEXT_256;
	return len <= TEXT_CELL_MAX ? CELL_TEXT_1024 : CELL_CLASSES;
}

static uint8_t *
text_take(erx_tmp_tree_t *t, size_t len)
{
	enum cell_class c = text_class(len);

	return c == CELL_CLASSES ? take_page(t) : cell_take(t, &t->cells[c]);
}

static void
text_free(erx_tmp_tree_t *t, uint8_t *text, size_t len)
{
	enum cell_class c = text_class(len);

	if (c == CELL_CLASSES)
		free_page(t, text);
	else
		cell_free(&t->cells[c], text);
}

/* The one change of the charges: add less sub. */
static void
charge(erx_tmp_tree_t *t, uint64_t add, uint64_t sub)
{
	t->held = t->held - sub + add;
}

/* Whether the reserve covers d; if not, *lack is what it lacks. */
static bool
covered(const erx_tmp_tree_t *t, const struct demand *d, uint32_t *lack)
{
	uint64_t need = d->pages;
	int c;

	for (c = 0; c < CELL_CLASSES; c++)
		need += cells_pages(&t->cells[c], d->cells[c]);

	if (need <= t->reserved)
		return true;
	*lack = need - t->reserved > UINT32_MAX ? UINT32_MAX :
	    (uint32_t)(need - t->reserved);
	return false;
}

/* ------------------------------------------------------------------------
 * Nodes, entries and chunks
 * --------------------------------------------------------------------- */

static struct node *
node_find(const erx_tmp_tree_t *t, uint64_t ino)
{
	struct avl *a = t->nodes;
	struct node *n;

	while (a != NULL) {
		n = CONTAINER(a, struct node, by_ino);
		if (ino == n->ino)
			return n;
		a = ino < n->ino ? a->left : a->right;
	}
	return NULL;
}

static void
node_insert(erx_tmp_tree_t *t, struct node *n)
{
	struct avl **slot = &t->nodes, *parent = NULL;

	while (*slot != NULL) {
		parent = *slot;
		slot = n->ino < CONTAINER(parent, struct node, by_ino)->ino ?
		    &parent->left : &parent->right;
	}
	avl_link(&t->nodes, parent, slot, &n->by_ino);
	t->node_count++;
}

static int
name_cmp(const uint8_t *a, size_t alen, const uint8_t *b, size_t blen)
{
	int c = memcmp(a, b, alen < blen ? alen : blen);

	if (c != 0)
		return c;
	return alen < blen ? -1 : alen > blen;
}

static struct entry *
entry_find(const struct node *d, erx_tmp_bytes_t name)
{
	struct avl *a = d->u.dir.names;
	struct entry *e;
	int c;

	while (a != NULL) {
		e = CONTAINER(a, struct entry, by_name);
		c = name_cmp(name.p, name.len, e->name, e->len);
		if (c == 0)
			return e;
		a = c < 0 ? a->left : a->right;
	}
	return NULL;
}

/* Adds e, whose name is set, to d under d's next sequence number. */
static void
entry_insert(struct node *d, struct entry *e)
{
	struct avl **slot = &d->u.dir.names, *parent = NULL;
	struct entry *at;

	while (*slot != NULL) {
		parent = *slot;
		at = CONTAINER(parent, struct entry, by_name);
		slot = name_cmp(e->name, e->len, at->name, at->len) < 0 ?
		    &parent->left : &parent->right;
	}
	avl_link(&d->u.dir.names, parent, slot, &e->by_name);
	/* Sequence numbers only grow, so each new one is the rightmost. */
	e->seq = d->u.dir.next_seq++;
	parent = NULL;
	for (slot = &d->u.dir.order; *slot != NULL; slot = &parent->right)
		parent = *slot;
	avl_link(&d->u.dir.order, parent, slot, &e->by_seq);
	d->u.dir.count++;
}

static void
entry_remove(struct node *d, struct entry *e)
{
	avl_unlink(&d->u.dir.names, &e->by_name);
	avl_unlink(&d->u.dir.order, &e->by_seq);
	d->u.dir.count--;
}

/* The first entry of d whose sequence number is past seq. */
static struct entry *
entry_after(const struct node *d, uint64_t seq)
{
	struct avl *a = d->u.dir.order, *best = NULL;

	while (a != NULL) {
		if (CONTAINER(a, struct entry, by_seq)->seq > seq) {
			best = a;
			a = a->left;
		} else {
			a = a->right;
		}
	}
	return best == NULL ? NULL : CONTAINER(best, struct entry, by_seq);
}

static struct chunk *
chunk_find(const struct node *f, uint64_t index)
{
	struct avl *a = f->u.file.chunks;
	struct chunk *c;

	while (a != NULL) {
		c = CONTAINER(a, struct chunk, link);
		if (index == c->index)
			return c;
		a = index < c->index ? a->left : a->right;
	}
	return NULL;
}

/* The first chunk of f at or past index. */
static struct chunk *
chunk_from(const struct node *f, uint64_t index)
{
	struct avl *a = f->u.file.chunks, *best = NULL;

	while (a != NULL) {
		if (CONTAINER(a, struct chunk, link)->index >= index) {
			best = a;
			a = a->left;
		} else {
			a = a->right;
		}
	}
	return best == NULL ? NULL : CONTAINER(best, struct chunk, link);
}

/* Chunk index of f, made zeroed from the reserve if it is a hole. */
static struct chunk *
chunk_get(erx_tmp_tree_t *t, struct node *f, uint64_t index)
{
	struct avl **slot = &f->u.file.chunks, *parent = NULL;
	struct chunk *c;

	while (*slot != NULL) {
		parent = *slot;
		c = CONTAINER(parent, struct chunk, link);
		if (index == c->index)
			return c;
		slot = index < c->index ? &parent->left : &parent->right;
	}
	c = cell_take(t, &t->cells[CELL_CHUNK]);
	c->index = index;
	c->page = take_page(t);
	bzero(c->page, ERX_TMP_PAGE);
	avl_link(&f->u.file.chunks, parent, slot, &c->link);
	f->u.file.count++;
	charge(t, ERX_TMP_PAGE, 0);
	return c;
}

static void
chunk_free(erx_tmp_tree_t *t, struct node *f, struct chunk *c)
{
	avl_unlink(&f->u.file.chunks, &c->link);
	f->u.file.count--;
	charge(t, 0, ERX_TMP_PAGE);
	free_page(t, c->page);
	cell_free(&t->cells[CELL_CHUNK], c);
}

/* ------------------------------------------------------------------------
 * Charges
 * --------------------------------------------------------------------- */

static uint64_t
entry_charge(size_t len)
{
	return ERX_TMP_ENTRY_CHARGE + len;
}

/* A node's own charge: the node, its chunks and its link text. */
static uint64_t
node_charge(const struct node *n)
{
	switch (n->kind) {
	case ERX_TMP_FILE:
		return ERX_TMP_NODE_CHARGE + n->u.file.count * ERX_TMP_PAGE;
	case ERX_TMP_SYMLINK:
		return ERX_TMP_NODE_CHARGE + (uint64_t)n->size;
	default:
		return ERX_TMP_NODE_CHARGE;
	}
}

/* Whether a charge change of add less sub fits under the cap. */
static bool
fits(const erx_tmp_tree_t *t, uint64_t add, uint64_t sub)
{
	return add <= sub || add - sub <= t->cap - t->held;
}

/* What removing one name of n frees: a directory loses every link with
 * its one name. */
static uint64_t
freed_by_unnaming(const struct node *n)
{
	uint32_t links = n->kind == ERX_TMP_DIRECTORY ? 0 : n->links - 1;

	return links == 0 && n->opens == 0 && !n->walked ? node_charge(n) : 0;
}

/* ------------------------------------------------------------------------
 * Building
 * --------------------------------------------------------------------- */

/* Frees n with its charge when no name, open or fid keeps it. */
static void
release(erx_tmp_tree_t *t, struct node *n)
{
	struct avl *a, *next;

	if (n->links != 0 || n->opens != 0 || n->walked)
		return;
	/* Each chunk returns its own charge as it is freed. */
	if (n->kind == ERX_TMP_FILE) {
		for (a = avl_first(n->u.file.chunks); a != NULL; a = next) {
			next = avl_next(a);
			chunk_free(t, n, CONTAINER(a, struct chunk, link));
		}
	}
	charge(t, 0, node_charge(n));
	if (n->kind == ERX_TMP_SYMLINK)
		text_free(t, n->u.link.text, (size_t)n->size);
	avl_unlink(&t->nodes, &n->by_ino);
	t->node_count--;
	cell_free(&t->cells[CELL_NODE], n);
}

static void
changed(struct node *d, uint64_t stamp, int64_t now)
{
	d->mtime = d->ctime = now;
	d->version = stamp;
}

/*
 * A file's new size: chunks past it are freed and the tail of the last
 * one zeroed, or the file extends with a hole.  It only ever frees.
 */
static void
resize(erx_tmp_tree_t *t, struct node *f, int64_t size, uint64_t stamp,
    int64_t now)
{
	uint64_t below = ((uint64_t)size + ERX_TMP_PAGE - 1) / ERX_TMP_PAGE;
	uint32_t keep = (uint32_t)((uint64_t)size % ERX_TMP_PAGE);
	struct chunk *c, *next;

	if (size < f->size) {
		for (c = chunk_from(f, below); c != NULL; c = next) {
			struct avl *a = avl_next(&c->link);

			next = a == NULL ? NULL : CONTAINER(a, struct chunk, link);
			chunk_free(t, f, c);
		}
	}
	if (keep != 0 && (c = chunk_find(f, (uint64_t)size / ERX_TMP_PAGE)) != NULL)
		bzero(c->page + keep, ERX_TMP_PAGE - keep);
	if (size != f->size)
		f->version = stamp;
	f->size = size;
	f->mtime = f->ctime = now;
}

/* An open's effects: the node is held, and a file truncated if asked. */
static void
opened(erx_tmp_tree_t *t, struct node *n, unsigned int options,
    uint64_t stamp, int64_t now)
{
	n->opens++;
	if ((options & ERX_TMP_O_TRUNC) != 0 && n->kind == ERX_TMP_FILE)
		resize(t, n, 0, stamp, now);
}

/* Lowers the links of n, which lost its name in dir. */
static void
drop_name(erx_tmp_tree_t *t, struct node *n, struct node *dir, int64_t now)
{
	if (n->kind == ERX_TMP_DIRECTORY) {
		dir->links--;
		n->u.dir.parent = NULL;
		n->links = 0;
	} else {
		n->links--;
	}
	n->ctime = now;
	release(t, n);
}

/* ------------------------------------------------------------------------
 * Checks on requests, each answering 0 or the refusal's errno
 * --------------------------------------------------------------------- */

static int
valid_name(erx_tmp_bytes_t name)
{
	if (name.len == 0)
		return ENOENT;
	if (name.len > ERX_TMP_NAME_MAX)
		return ENAMETOOLONG;
	if (name.p[0] == '.' && (name.len == 1 || (name.len == 2 && name.p[1] == '.')))
		return EINVAL;
	if (memchr(name.p, '/', name.len) != NULL || memchr(name.p, '\0', name.len) != NULL)
		return EINVAL;
	return 0;
}

static int
valid_link_text(erx_tmp_bytes_t text)
{
	if (text.len == 0)
		return ENOENT;
	if (text.len > ERX_TMP_LINK_MAX)
		return ENAMETOOLONG;
	return memchr(text.p, '\0', text.len) != NULL ? EINVAL : 0;
}

static int
open_flags(enum erx_tmp_access access, unsigned int options)
{
	if (access != ERX_TMP_READ && access != ERX_TMP_WRITE &&
	    access != ERX_TMP_READ_WRITE)
		return EINVAL;
	return (options & ~ERX_TMP_O_ALL) != 0 ? EINVAL : 0;
}

static int
permitted(const struct node *n, unsigned int bits)
{
	return (n->mode & bits) == bits ? 0 : EACCES;
}

static int
searchable(const struct node *d)
{
	return (d->mode & OWNER_SEARCH) != 0 ? 0 : EACCES;
}

/* Adding or removing a name in d: a search of it and its w bit. */
static int
changeable(const struct node *d)
{
	return searchable(d) != 0 ? EACCES : permitted(d, OWNER_WRITE);
}

/* A directory whose name is gone finds nothing and takes no new name. */
static bool
removed(const struct node *n)
{
	return n->kind == ERX_TMP_DIRECTORY && n->u.dir.parent == NULL;
}

static int
directory(const erx_tmp_tree_t *t, uint64_t ino, struct node **d)
{
	*d = node_find(t, ino);
	if (*d == NULL)
		return ENOENT;
	return (*d)->kind == ERX_TMP_DIRECTORY ? 0 : ENOTDIR;
}

/* Linux's do_open order: EISDIR and ENOTDIR before the permission. */
static int
openable(const struct node *n, enum erx_tmp_access access, unsigned int options)
{
	unsigned int bits;
	bool trunc = (options & ERX_TMP_O_TRUNC) != 0;

	if (n->kind == ERX_TMP_SYMLINK)
		return ELOOP;
	if (n->kind == ERX_TMP_DIRECTORY)
		return access == ERX_TMP_READ && !trunc ?
		    permitted(n, OWNER_READ) : EISDIR;
	if ((options & ERX_TMP_O_DIRECTORY) != 0)
		return ENOTDIR;
	bits = (access & ERX_TMP_READ ? OWNER_READ : 0) |
	    (access & ERX_TMP_WRITE ? OWNER_WRITE : 0) |
	    (trunc ? OWNER_WRITE : 0);
	return permitted(n, bits);
}

/* A handle's node, if the handle was opened for need (0: for any access). */
static int
opened_for(const erx_tmp_tree_t *t, erx_tmp_handle_t h, unsigned int need,
    struct node **n)
{
	bool open = h.access == ERX_TMP_READ || h.access == ERX_TMP_WRITE ||
	    h.access == ERX_TMP_READ_WRITE;
	bool allows = open && ((unsigned int)h.access & need) == need;

	*n = allows ? node_find(t, h.ino) : NULL;
	return *n == NULL ? EBADF : 0;
}

static int
is_file(const struct node *n)
{
	if (n->kind == ERX_TMP_FILE)
		return 0;
	return n->kind == ERX_TMP_DIRECTORY ? EISDIR : EINVAL;
}

/* Whether ancestor is ino or above it, by a loop up the parents that
 * takes at most one step per node. */
static bool
ancestor(const erx_tmp_tree_t *t, const struct node *ancestor, const struct node *n)
{
	uint64_t fuel;

	for (fuel = t->node_count; n != ancestor; fuel--) {
		if (fuel == 0)
			return true;
		if (n->kind != ERX_TMP_DIRECTORY || n == &t->root ||
		    n->u.dir.parent == NULL)
			return false;
		n = n->u.dir.parent;
	}
	return true;
}

static erx_tmp_qid_t
qid(const struct node *n)
{
	return (erx_tmp_qid_t){ .kind = (enum erx_tmp_kind)n->kind,
	    .version = n->version, .ino = n->ino };
}

/* ------------------------------------------------------------------------
 * Operations: each answers 0, an errno or SHORT, in the oracle's order
 * --------------------------------------------------------------------- */

static int
op_walk(erx_tmp_tree_t *t, uint64_t dir, erx_tmp_bytes_t name, erx_tmp_reply_t *r)
{
	struct node *d;
	struct entry *e;
	int error;

	if ((error = valid_name(name)) != 0 || (error = directory(t, dir, &d)) != 0 ||
	    (error = searchable(d)) != 0)
		return error;
	if (removed(d) || (e = entry_find(d, name)) == NULL)
		return ENOENT;
	e->node->walked = true;
	r->ino = e->node->ino;
	r->qid = qid(e->node);
	return 0;
}

static int
op_open(erx_tmp_tree_t *t, uint64_t ino, enum erx_tmp_access access,
    unsigned int options, uint64_t stamp, int64_t now, erx_tmp_reply_t *r)
{
	struct node *n;
	int error;

	if ((error = open_flags(access, options)) != 0)
		return error;
	if ((n = node_find(t, ino)) == NULL || removed(n))
		return ENOENT;
	if ((error = openable(n, access, options)) != 0)
		return error;
	opened(t, n, options, stamp, now);
	r->handle = (erx_tmp_handle_t){ .ino = ino, .access = access,
	    .append = (options & ERX_TMP_O_APPEND) != 0 };
	return 0;
}

/* lcreate without O_EXCL opens the regular file the name already names. */
static int
make_existing(erx_tmp_tree_t *t, struct node *n, const erx_tmp_request_t *q,
    uint64_t stamp, int64_t now, erx_tmp_reply_t *r)
{
	int error;

	if (q->u.make.what != ERX_TMP_MAKE_FILE || (q->u.make.options & ERX_TMP_O_EXCL) != 0)
		return EEXIST;
	if (n->kind == ERX_TMP_SYMLINK)
		return ELOOP;
	if (n->kind == ERX_TMP_DIRECTORY)
		return EISDIR;
	if ((error = openable(n, q->u.make.access, q->u.make.options)) != 0)
		return error;
	opened(t, n, q->u.make.options, stamp, now);
	r->ino = n->ino;
	r->qid = qid(n);
	r->handle = (erx_tmp_handle_t){ .ino = n->ino, .access = q->u.make.access,
	    .append = (q->u.make.options & ERX_TMP_O_APPEND) != 0 };
	return 0;
}

/* The charge of the node a make adds: none for a link to an existing one. */
static uint64_t
node_charge_of(const erx_tmp_request_t *q)
{
	switch (q->u.make.what) {
	case ERX_TMP_MAKE_LINK:
		return 0;
	case ERX_TMP_MAKE_SYMLINK:
		return ERX_TMP_NODE_CHARGE + q->u.make.text.len;
	default:
		return ERX_TMP_NODE_CHARGE;
	}
}
static int
make_new(erx_tmp_tree_t *t, struct node *d, const erx_tmp_request_t *q,
    uint64_t stamp, int64_t now, erx_tmp_reply_t *r, uint32_t *lack)
{
	enum erx_tmp_make what = q->u.make.what;
	struct node *n, *target = NULL;
	struct entry *e;
	struct demand need = { 0 };
	uint64_t cost;
	int error;

	if (removed(d))
		return ENOENT;
	if ((error = changeable(d)) != 0)
		return error;
	if (what == ERX_TMP_MAKE_LINK) {
		target = node_find(t, q->u.make.target);
		if (target->kind == ERX_TMP_DIRECTORY)
			return EPERM;
		if (target->links == 0)
			return ENOENT;
	} else if (node_find(t, stamp) != NULL) {
		/* The counter never repeats a stamp; refuse rather than overwrite. */
		return EIO;
	}
	cost = entry_charge(q->u.make.name.len) + node_charge_of(q);
	if (!fits(t, cost, 0))
		return ENOSPC;
	need.cells[entry_class(q->u.make.name.len)] = 1;
	need.cells[CELL_NODE] = what == ERX_TMP_MAKE_LINK ? 0 : 1;
	if (what == ERX_TMP_MAKE_SYMLINK && text_class(q->u.make.text.len) == CELL_CLASSES)
		need.pages = 1;
	else if (what == ERX_TMP_MAKE_SYMLINK)
		need.cells[text_class(q->u.make.text.len)]++;
	if (!covered(t, &need, lack))
		return SHORT;

	if (what == ERX_TMP_MAKE_LINK) {
		n = target;
		n->links++;
		n->ctime = now;
	} else {
		n = cell_take(t, &t->cells[CELL_NODE]);
		bzero(n, sizeof(*n));
		n->ino = n->version = stamp;
		n->atime = n->mtime = n->ctime = now;
		n->mode = (uint16_t)(q->u.make.mode & MODE_BITS);
		switch (what) {
		case ERX_TMP_MAKE_FILE:
			n->kind = ERX_TMP_FILE;
			n->links = n->opens = 1;
			break;
		case ERX_TMP_MAKE_DIRECTORY:
			n->kind = ERX_TMP_DIRECTORY;
			n->links = 2;
			n->u.dir.parent = d;
			n->u.dir.next_seq = 1;
			d->links++;
			break;
		default:
			n->kind = ERX_TMP_SYMLINK;
			n->mode = LINK_MODE;
			n->links = 1;
			n->size = (int64_t)q->u.make.text.len;
			n->u.link.text = text_take(t, q->u.make.text.len);
			bcopy(q->u.make.text.p, n->u.link.text, q->u.make.text.len);
			break;
		}
		node_insert(t, n);
	}
	e = cell_take(t, &t->cells[entry_class(q->u.make.name.len)]);
	e->node = n;
	e->len = (uint8_t)q->u.make.name.len;
	bcopy(q->u.make.name.p, e->name, e->len);
	entry_insert(d, e);
	changed(d, stamp, now);
	charge(t, cost, 0);
	r->ino = n->ino;
	r->qid = qid(n);
	if (what == ERX_TMP_MAKE_FILE)
		r->handle = (erx_tmp_handle_t){ .ino = n->ino, .access = q->u.make.access,
		    .append = (q->u.make.options & ERX_TMP_O_APPEND) != 0 };
	return 0;
}

static int
op_make(erx_tmp_tree_t *t, const erx_tmp_request_t *q, uint64_t stamp,
    int64_t now, erx_tmp_reply_t *r, uint32_t *lack)
{
	struct node *d;
	struct entry *e;
	int error = 0;

	/* What a make carries is checked before the directory, as Linux
	 * checks a link's text when it copies it in. */
	switch (q->u.make.what) {
	case ERX_TMP_MAKE_DEVICE:
		return EPERM;
	case ERX_TMP_MAKE_FILE:
		if ((error = open_flags(q->u.make.access, q->u.make.options)) == 0 &&
		    (q->u.make.options & ERX_TMP_O_DIRECTORY) != 0)
			error = EINVAL;
		break;
	case ERX_TMP_MAKE_DIRECTORY:
		break;
	case ERX_TMP_MAKE_SYMLINK:
		error = valid_link_text(q->u.make.text);
		break;
	case ERX_TMP_MAKE_LINK:
		error = node_find(t, q->u.make.target) == NULL ? ENOENT : 0;
		break;
	default:
		error = EINVAL;
		break;
	}
	if (error != 0 || (error = valid_name(q->u.make.name)) != 0 ||
	    (error = directory(t, q->u.make.dir, &d)) != 0 ||
	    (error = searchable(d)) != 0)
		return error;
	if ((e = entry_find(d, q->u.make.name)) != NULL)
		return make_existing(t, e->node, q, stamp, now, r);
	return make_new(t, d, q, stamp, now, r, lack);
}

static int
op_read(erx_tmp_tree_t *t, const erx_tmp_request_t *q, erx_tmp_reply_t *r)
{
	struct node *n;
	struct chunk *c;
	uint64_t at, end, index, lo, hi;
	uint8_t *to;
	int error;

	if ((error = opened_for(t, q->u.read.handle, ERX_TMP_READ, &n)) != 0 ||
	    (error = is_file(n)) != 0)
		return error;
	if (q->u.read.offset < 0 || q->u.read.count < 0)
		return EINVAL;
	at = (uint64_t)q->u.read.offset;
	end = at + ((uint64_t)q->u.read.count < ERX_TMP_READ_MAX ?
	    (uint64_t)q->u.read.count : ERX_TMP_READ_MAX);
	if (end > (uint64_t)n->size)
		end = (uint64_t)n->size;
	r->count = end > at ? end - at : 0;
	for (; at < end; at += hi - lo) {
		index = at / ERX_TMP_PAGE;
		lo = at % ERX_TMP_PAGE;
		hi = end - index * ERX_TMP_PAGE < ERX_TMP_PAGE ?
		    end - index * ERX_TMP_PAGE : ERX_TMP_PAGE;
		to = q->u.read.out + (at - (uint64_t)q->u.read.offset);
		if ((c = chunk_find(n, index)) != NULL)
			bcopy(c->page + lo, to, hi - lo);
		else
			bzero(to, hi - lo);
	}
	t->counts.bytes_copied += r->count;
	return 0;
}

/*
 * Linux's limits: an offset at or past tmpfs's largest file is EFBIG, and
 * a write that would cross it is cut short there.  A write of no bytes
 * changes nothing.  Only chunks that do not exist cost anything.
 */
static int
op_write(erx_tmp_tree_t *t, const erx_tmp_request_t *q, uint64_t stamp,
    int64_t now, erx_tmp_reply_t *r, uint32_t *lack)
{
	struct node *n;
	struct demand need = { 0 };
	uint64_t at, len, end, index, lo, hi, done;
	int error;

	if ((error = opened_for(t, q->u.write.handle, ERX_TMP_WRITE, &n)) != 0 ||
	    (error = is_file(n)) != 0)
		return error;
	if (q->u.write.offset < 0 || q->u.write.data.len > ERX_TMP_WRITE_MAX)
		return EINVAL;
	at = q->u.write.handle.append ? (uint64_t)n->size : (uint64_t)q->u.write.offset;
	r->at = at;
	if (q->u.write.data.len == 0)
		return 0;
	if (at >= (uint64_t)ERX_TMP_SIZE_MAX)
		return EFBIG;
	len = q->u.write.data.len;
	if (len > (uint64_t)ERX_TMP_SIZE_MAX - at)
		len = (uint64_t)ERX_TMP_SIZE_MAX - at;
	end = at + len;
	for (index = at / ERX_TMP_PAGE; index <= (end - 1) / ERX_TMP_PAGE; index++)
		if (chunk_find(n, index) == NULL)
			need.pages++;
	need.cells[CELL_CHUNK] = need.pages;
	if (!fits(t, need.pages * ERX_TMP_PAGE, 0))
		return ENOSPC;
	if (!covered(t, &need, lack))
		return SHORT;
	for (done = 0; done < len; done += hi - lo) {
		index = (at + done) / ERX_TMP_PAGE;
		lo = (at + done) % ERX_TMP_PAGE;
		hi = end - index * ERX_TMP_PAGE < ERX_TMP_PAGE ?
		    end - index * ERX_TMP_PAGE : ERX_TMP_PAGE;
		bcopy(q->u.write.data.p + done, chunk_get(t, n, index)->page + lo, hi - lo);
	}
	if ((int64_t)end > n->size)
		n->size = (int64_t)end;
	n->mtime = n->ctime = now;
	n->version = stamp;
	t->counts.bytes_copied += len;
	r->count = len;
	return 0;
}

static int
op_readdir(erx_tmp_tree_t *t, const erx_tmp_request_t *q, erx_tmp_reply_t *r)
{
	struct node *d;
	struct entry *e;
	struct avl *a;
	int error;

	if ((error = opened_for(t, q->u.readdir.handle, ERX_TMP_READ, &d)) != 0)
		return error;
	if (d->kind != ERX_TMP_DIRECTORY)
		return ENOTDIR;
	if (q->u.readdir.offset < 0 || q->u.readdir.max < 1)
		return EINVAL;
	r->count = 0;
	e = entry_after(d, (uint64_t)q->u.readdir.offset);
	while (e != NULL && r->count < (uint64_t)q->u.readdir.max) {
		q->u.readdir.out[r->count++] = (erx_tmp_dirent_t){ .qid = qid(e->node),
		    .seq = e->seq, .name = { e->name, e->len } };
		a = avl_next(&e->by_seq);
		e = a == NULL ? NULL : CONTAINER(a, struct entry, by_seq);
	}
	return 0;
}

/*
 * A size change through a handle needs it opened for writing, as
 * ftruncate does; through the node alone, the file's w bit, as truncate
 * does.  An owner or group but 0, the domain's one user, is EPERM.
 */
static int
op_setattr(erx_tmp_tree_t *t, const erx_tmp_request_t *q, uint64_t stamp,
    int64_t now)
{
	const erx_tmp_changes_t *c = &q->u.setattr.changes;
	struct node *n;
	int error;

	if (q->u.setattr.via_handle) {
		if ((error = opened_for(t, q->u.setattr.handle, 0, &n)) != 0)
			return error;
	} else if ((n = node_find(t, q->u.setattr.ino)) == NULL) {
		return ENOENT;
	}
	if ((c->set & ~0xffu) != 0 ||
	    ((c->set & ERX_TMP_SET_ATIME_NOW) != 0 && (c->set & ERX_TMP_SET_ATIME) == 0) ||
	    ((c->set & ERX_TMP_SET_MTIME_NOW) != 0 && (c->set & ERX_TMP_SET_MTIME) == 0))
		return EINVAL;
	if (((c->set & ERX_TMP_SET_UID) != 0 && c->uid != 0) ||
	    ((c->set & ERX_TMP_SET_GID) != 0 && c->gid != 0))
		return EPERM;
	if ((c->set & ERX_TMP_SET_SIZE) != 0) {
		if (c->size < 0)
			return EINVAL;
		if (n->kind != ERX_TMP_FILE)
			return n->kind == ERX_TMP_DIRECTORY ? EISDIR : EINVAL;
		if (q->u.setattr.via_handle && q->u.setattr.handle.access == ERX_TMP_READ)
			return EINVAL;
		if (!q->u.setattr.via_handle && (n->mode & OWNER_WRITE) == 0)
			return EACCES;
		resize(t, n, c->size, stamp, now);
	}
	if ((c->set & ERX_TMP_SET_MODE) != 0)
		n->mode = (uint16_t)(c->mode & MODE_BITS);
	if ((c->set & ERX_TMP_SET_ATIME) != 0)
		n->atime = (c->set & ERX_TMP_SET_ATIME_NOW) != 0 ? now : c->atime;
	if ((c->set & ERX_TMP_SET_MTIME) != 0)
		n->mtime = (c->set & ERX_TMP_SET_MTIME_NOW) != 0 ? now : c->mtime;
	n->ctime = now;
	return 0;
}

static int
op_unlink(erx_tmp_tree_t *t, const erx_tmp_request_t *q, uint64_t stamp,
    int64_t now)
{
	enum erx_tmp_unlink kind = q->u.unlink.kind;
	struct node *d, *victim;
	struct entry *e;
	int error;

	if (kind != ERX_TMP_UNLINK_FILE && kind != ERX_TMP_UNLINK_DIRECTORY &&
	    kind != ERX_TMP_UNLINK_NODE)
		return EINVAL;
	if ((error = valid_name(q->u.unlink.name)) != 0 ||
	    (error = directory(t, q->u.unlink.dir, &d)) != 0 ||
	    (error = searchable(d)) != 0)
		return error;
	/* The name is removed only while it still names the node given. */
	if ((e = entry_find(d, q->u.unlink.name)) == NULL ||
	    (kind == ERX_TMP_UNLINK_NODE && e->node->ino != q->u.unlink.ino))
		return ENOENT;
	if ((error = changeable(d)) != 0)
		return error;
	victim = e->node;
	if (kind == ERX_TMP_UNLINK_DIRECTORY && victim->kind != ERX_TMP_DIRECTORY)
		return ENOTDIR;
	if (kind == ERX_TMP_UNLINK_FILE && victim->kind == ERX_TMP_DIRECTORY)
		return EISDIR;
	if (victim->kind == ERX_TMP_DIRECTORY && victim->u.dir.count > 0)
		return ENOTEMPTY;
	entry_remove(d, e);
	charge(t, 0, entry_charge(e->len));
	cell_free(&t->cells[entry_class(e->len)], e);
	changed(d, stamp, now);
	drop_name(t, victim, d, now);
	return 0;
}

/*
 * Linux's order: the parents, the source, a directory moved below itself
 * (EINVAL), a target that holds the source (ENOTEMPTY), the same node
 * under both names (nothing to do, before any permission), then the
 * permissions and kinds of what is removed and added, the moved
 * directory's own w, and last a non-empty target directory (ENOTEMPTY).
 * The moved name's entry is reused, so a rename takes no memory.
 */
static int
op_rename(erx_tmp_tree_t *t, const erx_tmp_request_t *q, uint64_t stamp,
    int64_t now, uint32_t *lack)
{
	erx_tmp_bytes_t name = q->u.rename.name, new_name = q->u.rename.new_name;
	struct node *d, *nd, *moved, *replaced;
	struct entry *e, *target, *moving;
	struct demand need = { 0 };
	uint64_t freed;
	int error;

	if ((error = valid_name(name)) != 0 || (error = valid_name(new_name)) != 0 ||
	    (error = directory(t, q->u.rename.dir, &d)) != 0 ||
	    (error = searchable(d)) != 0 ||
	    (error = directory(t, q->u.rename.new_dir, &nd)) != 0 ||
	    (error = searchable(nd)) != 0)
		return error;
	if ((e = entry_find(d, name)) == NULL)
		return ENOENT;
	moved = e->node;
	if (moved->kind == ERX_TMP_DIRECTORY && ancestor(t, moved, nd))
		return EINVAL;
	target = entry_find(nd, new_name);
	replaced = target == NULL ? NULL : target->node;
	if (replaced != NULL && replaced->kind == ERX_TMP_DIRECTORY && ancestor(t, replaced, d))
		return ENOTEMPTY;
	if (replaced == moved)
		return 0;
	if ((error = changeable(d)) != 0)
		return error;
	if (replaced == NULL && removed(nd))
		return ENOENT;
	if ((error = changeable(nd)) != 0)
		return error;
	if (replaced != NULL && moved->kind == ERX_TMP_DIRECTORY &&
	    replaced->kind != ERX_TMP_DIRECTORY)
		return ENOTDIR;
	if (replaced != NULL && moved->kind != ERX_TMP_DIRECTORY &&
	    replaced->kind == ERX_TMP_DIRECTORY)
		return EISDIR;
	if (moved->kind == ERX_TMP_DIRECTORY && d != nd &&
	    (error = permitted(moved, OWNER_WRITE)) != 0)
		return error;
	if (replaced != NULL && replaced->kind == ERX_TMP_DIRECTORY &&
	    replaced->u.dir.count > 0)
		return ENOTEMPTY;
	freed = replaced == NULL ? 0 : entry_charge(new_name.len) + freed_by_unnaming(replaced);
	if (!fits(t, entry_charge(new_name.len), entry_charge(name.len) + freed))
		return ENOSPC;
	/* The moved entry is reused when the new name fits its class. */
	need.cells[entry_class(new_name.len)] = entry_class(new_name.len) != entry_class(name.len);
	if (!covered(t, &need, lack))
		return SHORT;

	/* Both names leave first, so the name that arrives meets no old entry. */
	entry_remove(d, e);
	charge(t, 0, entry_charge(e->len));
	if (replaced != NULL) {
		entry_remove(nd, target);
		charge(t, 0, entry_charge(target->len));
		cell_free(&t->cells[entry_class(target->len)], target);
		drop_name(t, replaced, nd, now);
	}
	if (entry_class(new_name.len) != entry_class(e->len)) {
		moving = cell_take(t, &t->cells[entry_class(new_name.len)]);
		moving->node = e->node;
		cell_free(&t->cells[entry_class(e->len)], e);
		e = moving;
	}
	e->len = (uint8_t)new_name.len;
	bcopy(new_name.p, e->name, e->len);
	entry_insert(nd, e);
	charge(t, entry_charge(e->len), 0);
	if (moved->kind == ERX_TMP_DIRECTORY && d != nd) {
		d->links--;
		nd->links++;
		moved->u.dir.parent = nd;
	}
	moved->ctime = now;
	changed(d, stamp, now);
	changed(nd, stamp, now);
	return 0;
}

static void
statfs_of(const erx_tmp_tree_t *t, erx_tmp_statfs_t *s)
{
	uint64_t free = t->cap > t->held ? t->cap - t->held : 0;

	s->bsize = ERX_TMP_PAGE;
	s->blocks = t->cap / ERX_TMP_PAGE;
	s->bfree = s->bavail = free / ERX_TMP_PAGE;
	s->ffree = free / ERX_TMP_NODE_CHARGE;
	s->files = t->node_count + s->ffree;
	s->namelen = ERX_TMP_NAME_MAX;
}

static void
attr_of(const struct node *n, erx_tmp_attr_t *a)
{
	*a = (erx_tmp_attr_t){ .kind = (enum erx_tmp_kind)n->kind, .mode = n->mode,
	    .nlink = n->links, .size = n->size,
	    .blocks = n->kind == ERX_TMP_FILE ? n->u.file.count * (ERX_TMP_PAGE / 512) : 0,
	    .atime = n->atime, .mtime = n->mtime, .ctime = n->ctime, .ino = n->ino,
	    .data_version = n->version };
}

static int
decide(erx_tmp_tree_t *t, const erx_tmp_request_t *q, uint64_t stamp,
    int64_t now, erx_tmp_reply_t *r, uint32_t *lack)
{
	struct node *n;

	switch (q->op) {
	case ERX_TMP_WALK:
		return op_walk(t, q->u.walk.dir, q->u.walk.name, r);
	case ERX_TMP_FORGET:
		if ((n = node_find(t, q->u.node.ino)) != NULL && n->walked) {
			n->walked = false;
			release(t, n);
		}
		return 0;
	case ERX_TMP_GETATTR:
		if ((n = node_find(t, q->u.node.ino)) == NULL)
			return ENOENT;
		attr_of(n, &r->attr);
		return 0;
	case ERX_TMP_OPEN:
		return op_open(t, q->u.open.ino, q->u.open.access, q->u.open.options,
		    stamp, now, r);
	case ERX_TMP_HOLD:
		/* An open with no access: no permission check, no truncation. */
		if ((n = node_find(t, q->u.node.ino)) == NULL)
			return ENOENT;
		opened(t, n, 0, stamp, now);
		r->handle = (erx_tmp_handle_t){ .ino = n->ino, .access = ERX_TMP_NONE };
		return 0;
	case ERX_TMP_MAKE:
		return op_make(t, q, stamp, now, r, lack);
	case ERX_TMP_READ_OP:
		return op_read(t, q, r);
	case ERX_TMP_WRITE_OP:
		return op_write(t, q, stamp, now, r, lack);
	case ERX_TMP_READDIR:
		return op_readdir(t, q, r);
	case ERX_TMP_READLINK:
		if ((n = node_find(t, q->u.node.ino)) == NULL)
			return ENOENT;
		if (n->kind != ERX_TMP_SYMLINK)
			return EINVAL;
		r->text = (erx_tmp_bytes_t){ n->u.link.text, (size_t)n->size };
		return 0;
	case ERX_TMP_SETATTR:
		return op_setattr(t, q, stamp, now);
	case ERX_TMP_UNLINK:
		return op_unlink(t, q, stamp, now);
	case ERX_TMP_RENAME:
		return op_rename(t, q, stamp, now, lack);
	case ERX_TMP_FSYNC:
		return 0;
	case ERX_TMP_CLUNK:
		/* A clunk of a node already gone, or not open, changes nothing. */
		if ((n = node_find(t, q->u.clunk.handle.ino)) != NULL && n->opens > 0) {
			n->opens--;
			release(t, n);
		}
		return 0;
	case ERX_TMP_STATFS:
		statfs_of(t, &r->statfs);
		return 0;
	}
	return EINVAL;
}

/* ------------------------------------------------------------------------
 * The interface
 * --------------------------------------------------------------------- */

erx_tmp_tree_t *
erx_tmp_tree_new(void *page, uint64_t cap, uint32_t keep, uint64_t stamp,
    int64_t now)
{
	erx_tmp_tree_t *t = page;
	int c;

	bzero(t, sizeof(*t));
	t->cap = cap;
	t->keep = keep;
	for (c = 0; c < CELL_CLASSES; c++)
		cells_init(&t->cells[c], cell_sizes[c]);
	t->root = (struct node){ .ino = stamp, .version = stamp, .atime = now,
	    .mtime = now, .ctime = now, .links = 2, .mode = ROOT_MODE,
	    .kind = ERX_TMP_DIRECTORY,
	    .u.dir = { .parent = &t->root, .next_seq = 1 } };
	node_insert(t, &t->root);
	return t;
}

enum erx_tmp_answer
erx_tmp_step(erx_tmp_tree_t *t, const erx_tmp_request_t *q, uint64_t stamp,
    int64_t now, erx_tmp_reply_t *r, uint32_t *pages)
{
	int error;

	bzero(r, sizeof(*r));
	t->counts.steps++;
	/* A stamp names a node: the counter starts at 1. */
	error = stamp == 0 ? EINVAL : decide(t, q, stamp, now, r, pages);
	if (error == SHORT) {
		t->counts.shorts++;
		return ERX_TMP_SHORT;
	}
	r->error = error;
	return ERX_TMP_REPLY;
}

void
erx_tmp_tree_give(erx_tmp_tree_t *t, void *page)
{
	free_page(t, page);
	t->counts.pages_given++;
}

void *
erx_tmp_tree_take(erx_tmp_tree_t *t)
{
	void *page;

	if (t->reserved <= t->keep)
		return NULL;
	/* A page leaves with nothing of the files it held. */
	page = take_page(t);
	bzero(page, ERX_TMP_PAGE);
	t->counts.pages_taken++;
	return page;
}

void
erx_tmp_tree_end(erx_tmp_tree_t *t)
{
	struct avl *a, *k;
	struct node *n;
	int c;

	for (a = avl_first(t->nodes); a != NULL; a = avl_next(a)) {
		n = CONTAINER(a, struct node, by_ino);
		if (n->kind == ERX_TMP_FILE)
			for (k = avl_first(n->u.file.chunks); k != NULL; k = avl_next(k))
				free_page(t, CONTAINER(k, struct chunk, link)->page);
		else if (n->kind == ERX_TMP_SYMLINK)
			text_free(t, n->u.link.text, (size_t)n->size);
	}
	while (t->cell_pages != NULL)
		free_page(t, page_pop(&t->cell_pages));
	/* Nothing of the tree is left to reach: no node, no cell, no charge. */
	for (c = 0; c < CELL_CLASSES; c++)
		cells_init(&t->cells[c], cell_sizes[c]);
	t->nodes = NULL;
	t->node_count = 0;
	t->held = 0;
	t->keep = 0;
}

uint64_t
erx_tmp_tree_held(const erx_tmp_tree_t *t)
{
	return t->held;
}

uint64_t
erx_tmp_tree_root(const erx_tmp_tree_t *t)
{
	return t->root.ino;
}

erx_tmp_counts_t
erx_tmp_tree_counts(const erx_tmp_tree_t *t)
{
	return t->counts;
}

/* ------------------------------------------------------------------------
 * check: tests only
 * --------------------------------------------------------------------- */

/* An index's links agree, its keys rise, and its depth is an AVL tree's. */
static const char *
check_index(const struct avl *root, uint64_t count, int (*cmp)(const struct avl *,
    const struct avl *))
{
	const struct avl *a, *prev = NULL, *up;
	uint64_t seen = 0, depth, bits, v;

	/* An AVL tree of n links is at most 1.45 log2(n + 2) deep. */
	for (bits = 0, v = count + 2; v != 0; v >>= 1)
		bits++;
	if (root != NULL && root->parent != NULL)
		return "an index's root has a parent";
	for (a = avl_first(root); a != NULL; a = avl_next(a)) {
		if ((a->left != NULL && a->left->parent != a) ||
		    (a->right != NULL && a->right->parent != a))
			return "an index's parent link is wrong";
		if (a->balance < -1 || a->balance > 1)
			return "an index is out of balance";
		if (prev != NULL && cmp(prev, a) >= 0)
			return "an index's keys do not rise";
		for (depth = 0, up = a; up != NULL; up = up->parent)
			depth++;
		if (depth > bits * 3 / 2 + 1)
			return "an index is deeper than an AVL tree can be";
		prev = a;
		seen++;
	}
	return seen == count ? NULL : "an index's count is wrong";
}

static int
cmp_ino(const struct avl *a, const struct avl *b)
{
	uint64_t x = CONTAINER(a, struct node, by_ino)->ino;
	uint64_t y = CONTAINER(b, struct node, by_ino)->ino;

	return x < y ? -1 : x > y;
}

static int
cmp_name(const struct avl *a, const struct avl *b)
{
	const struct entry *x = CONTAINER(a, struct entry, by_name);
	const struct entry *y = CONTAINER(b, struct entry, by_name);

	return name_cmp(x->name, x->len, y->name, y->len);
}

static int
cmp_seq(const struct avl *a, const struct avl *b)
{
	uint64_t x = CONTAINER(a, struct entry, by_seq)->seq;
	uint64_t y = CONTAINER(b, struct entry, by_seq)->seq;

	return x < y ? -1 : x > y;
}

static int
cmp_chunk(const struct avl *a, const struct avl *b)
{
	uint64_t x = CONTAINER(a, struct chunk, link)->index;
	uint64_t y = CONTAINER(b, struct chunk, link)->index;

	return x < y ? -1 : x > y;
}

/* The entries naming n, and for a directory 2 plus its subdirectories. */
static uint64_t
links_of(const erx_tmp_tree_t *t, const struct node *n)
{
	const struct avl *a, *b;
	const struct node *d;
	const struct entry *e;
	uint64_t names = 0, subdirs = 0;

	for (a = avl_first(t->nodes); a != NULL; a = avl_next(a)) {
		d = CONTAINER(a, struct node, by_ino);
		if (d->kind != ERX_TMP_DIRECTORY)
			continue;
		for (b = avl_first(d->u.dir.names); b != NULL; b = avl_next(b)) {
			e = CONTAINER(b, struct entry, by_name);
			names += e->node == n;
			subdirs += d == n && e->node->kind == ERX_TMP_DIRECTORY;
		}
	}
	if (n->kind != ERX_TMP_DIRECTORY)
		return names;
	return n == &t->root || names > 0 ? 2 + subdirs : 0;
}

static const char *
check_node(const erx_tmp_tree_t *t, const struct node *n, uint64_t *charges)
{
	const struct avl *a;
	const struct chunk *c;
	const struct entry *e;
	const char *problem;
	uint64_t i, seq = 0;

	if (n->links != links_of(t, n))
		return "a node's links differ from the entries naming it";
	if (n->links == 0 && n->opens == 0 && !n->walked)
		return "a node nothing keeps is in the tree";
	if (n != &t->root)
		*charges += node_charge(n);
	switch (n->kind) {
	case ERX_TMP_FILE:
		if ((problem = check_index(n->u.file.chunks, n->u.file.count, cmp_chunk)) != NULL)
			return problem;
		for (a = avl_first(n->u.file.chunks); a != NULL; a = avl_next(a)) {
			c = CONTAINER(a, struct chunk, link);
			if (c->index * ERX_TMP_PAGE >= (uint64_t)n->size)
				return "a chunk lies past its file's size";
			for (i = (uint64_t)n->size - c->index * ERX_TMP_PAGE; i < ERX_TMP_PAGE; i++)
				if (c->page[i] != 0)
					return "a byte past a file's size is not zero";
		}
		return NULL;
	case ERX_TMP_DIRECTORY:
		if ((problem = check_index(n->u.dir.names, n->u.dir.count, cmp_name)) != NULL ||
		    (problem = check_index(n->u.dir.order, n->u.dir.count, cmp_seq)) != NULL)
			return problem;
		if (n->links == 0 && n->u.dir.count != 0)
			return "a directory with no name holds entries";
		if (n->links == 0 && n->u.dir.parent != NULL)
			return "a directory with no name has a parent";
		for (a = avl_first(n->u.dir.order); a != NULL; a = avl_next(a)) {
			e = CONTAINER(a, struct entry, by_seq);
			if (valid_name((erx_tmp_bytes_t){ e->name, e->len }) != 0)
				return "an entry's name is not a plain name";
			if (node_find(t, e->node->ino) != e->node)
				return "an entry names a node not in the tree";
			*charges += entry_charge(e->len);
			seq = e->seq;
		}
		if (seq >= n->u.dir.next_seq)
			return "an entry's sequence number is not below the next";
		if (n->links != 0 && !ancestor(t, &t->root, n))
			return "a named directory's parents do not reach the root";
		return NULL;
	case ERX_TMP_SYMLINK:
		return n->size >= 1 && (uint64_t)n->size <= ERX_TMP_LINK_MAX ? NULL :
		    "a link's text has no valid length";
	}
	return "a node has no kind";
}

const char *
erx_tmp_tree_check(const erx_tmp_tree_t *t)
{
	const struct avl *a;
	const char *problem;
	uint64_t charges = 0;

	if (node_find(t, t->root.ino) != &t->root || t->root.u.dir.parent != &t->root)
		return "the root is not its own parent in the tree";
	if ((problem = check_index(t->nodes, t->node_count, cmp_ino)) != NULL)
		return problem;
	for (a = avl_first(t->nodes); a != NULL; a = avl_next(a))
		if ((problem = check_node(t, CONTAINER(a, struct node, by_ino), &charges)) != NULL)
			return problem;
	if (charges != t->held)
		return "held differs from the charges of what the tree holds";
	return t->held <= t->cap ? NULL : "held passes the cap";
}

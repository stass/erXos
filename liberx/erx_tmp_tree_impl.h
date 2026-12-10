/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

#ifndef ERX_TMP_TREE_IMPL_H
#define ERX_TMP_TREE_IMPL_H

/*
 * /tmp's tree's records (liberx/erx_tmp_tree.c), for the tree and its
 * differential driver (test/fixtures/tmp_tree_driver.c), which prints the
 * tree from them to compare with the oracle's, lowers keep to empty the
 * reserve and counts the pages in use for the memory row.  Everyone else
 * takes a tree as the incomplete type erx/tmp_tree.h declares.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "erx/tmp_tree.h"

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
	uint8_t		 name[];	/* inline, up to ERX_TMP_NAME_MAX, in its cell */
};

struct node {
	struct avl	 by_ino;
	uint64_t	 ino, version;
	int64_t		 size, atime, mtime, ctime;
	uint32_t	 links;
	uint64_t	 opens;		/* the open records that name it */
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
			uint8_t		*text;	/* a cell, or a page past ERX_TMP_CELL */
		} link;
	} u;
};

/* An open record, under its handle: the node, the access and whether it appends. */
struct open {
	struct avl	 link;
	uint64_t	 handle;
	struct node	*node;
	uint8_t		 access;	/* enum erx_tmp_access; ERX_TMP_NONE: a hold */
	bool		 append;
};

/* Cells of one size cut from pages: the free ones and how many fit a page. */
struct cells {
	void		*free;
	uint64_t	 nfree;
	uint32_t	 size, per_page;
};

struct erx_tmp_tree {
	struct avl	*nodes;
	uint64_t	 node_count;
	struct avl	*handles;	/* the open records, by handle */
	struct node	 root;
	uint64_t	 held, cap;
	void		*reserve;	/* free pages, linked through their first word */
	uint32_t	 reserved, keep;
	void		*cell_pages;	/* pages cut into cells, linked the same way */
	struct cells	 cells;		/* nodes, entries, short link texts: charged */
	struct cells	 index;		/* chunk and open records: not charged */
	erx_tmp_counts_t counts;
};

/* The first link in order; like strchr, it hands back what it was
 * given without its const. */
static inline struct avl *
avl_first(const struct avl *n)
{
	if (n != NULL)
		while (n->left != NULL)
			n = n->left;
	return (struct avl *)(uintptr_t)n;
}

static inline struct avl *
avl_next(const struct avl *n)
{
	const struct avl *p;

	if (n->right != NULL)
		return avl_first(n->right);
	for (p = n->parent; p != NULL && n == p->right; n = p, p = p->parent)
		;
	return (struct avl *)(uintptr_t)p;
}

#endif

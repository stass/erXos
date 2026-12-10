/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

#ifndef ERX_TMP_TREE_IMPL_H
#define ERX_TMP_TREE_IMPL_H

/*
 * /tmp's tree's records (liberx/erx_tmp_tree.c), for the tree and its
 * differential driver (test/fixtures/tmp_tree_driver.c), which prints the
 * tree from them to compare with the oracle's.  Everyone else takes a
 * tree as the incomplete type erx/tmp_tree.h declares.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "erx/file_reserve.h"
#include "erx/tmp_tree.h"
#include "erx_avl.h"

struct chunk {
	erx_avl_t	 link;
	uint64_t	 index;
	uint8_t		*page;
};

struct node;

struct entry {
	erx_avl_t	 by_name;
	erx_avl_t	 by_seq;
	uint64_t	 seq;
	struct node	*node;
	uint8_t		 len;
	uint8_t		 name[];	/* inline, up to ERX_TMP_NAME_MAX, in its cell */
};

struct node {
	erx_avl_t	 by_ino;
	uint64_t	 ino, version;
	int64_t		 size, atime, mtime, ctime;
	uint32_t	 links;
	uint64_t	 opens;		/* the open records that name it */
	uint16_t	 mode;
	uint8_t		 kind;		/* enum erx_tmp_kind */
	bool		 walked;	/* a fid of the tree's grant names it */
	union {
		struct {
			erx_avl_t	*chunks;
			uint64_t	 count;
		} file;
		struct {
			struct node	*parent;	/* NULL once its name is gone */
			erx_avl_t	*names, *order;
			uint64_t	 next_seq, count;
		} dir;
		struct {
			uint8_t		*text;	/* a cell, or a page past ERX_TMP_CELL */
		} link;
	} u;
};

/* An open record, under its handle: the node, the access and whether it appends. */
struct open {
	erx_avl_t	 link;
	uint64_t	 handle;
	struct node	*node;
	uint8_t		 access;	/* enum erx_tmp_access; ERX_TMP_NONE: a hold */
	bool		 append;
};

struct erx_tmp_tree {
	erx_avl_t	*nodes;
	uint64_t	 node_count;
	erx_avl_t	*handles;	/* the open records, by handle */
	struct node	 root;
	uint64_t	 held, cap;
	erx_cells_t	 cells;		/* nodes, entries, short link texts: charged */
	erx_cells_t	 index;		/* chunk and open records: not charged */
	erx_tmp_counts_t counts;
};

#endif

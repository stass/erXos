/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

#ifndef ERX_AVL_H
#define ERX_AVL_H

/*
 * An AVL tree with parent links, walked by loops, never by recursion
 * (liberx/erx_avl.c; docs/design-file-requests.md, "Pages, cells and
 * ordered lookups are one module each"), and erx_name_cmp, the one order
 * of names as bytes.
 *
 * The module holds no state and knows no key.  A link lives inside its
 * holder's record and ERX_CONTAINER finds the record from it; the root
 * is the holder's.  To insert, the holder descends by its own key to a
 * NULL child pointer, the slot, and hands erx_avl_link the slot and its
 * parent; erx_avl_link and erx_avl_unlink then keep the tree balanced, so
 * every lookup by its key is logarithmic in the tree's size.
 */

#include <stddef.h>
#include <stdint.h>

#define ERX_CONTAINER(p, type, member) \
	((type *)(void *)((char *)(p) - offsetof(type, member)))

/* A link; balance is the right subtree's height less the left's. */
typedef struct erx_avl {
	struct erx_avl	*left, *right, *parent;
	int		 balance;
} erx_avl_t;

/* Attaches n at slot, a NULL child pointer of parent, or the root itself
 * when parent is NULL. */
void		 erx_avl_link(erx_avl_t **root, erx_avl_t *parent,
		    erx_avl_t **slot, erx_avl_t *n);
void		 erx_avl_unlink(erx_avl_t **root, erx_avl_t *n);

/* The first link in order under n, and the one after n; NULL past the
 * last.  Like strchr, each hands back what it was given without its
 * const. */
erx_avl_t	*erx_avl_first(const erx_avl_t *n);
erx_avl_t	*erx_avl_next(const erx_avl_t *n);

/* Names as bytes in memcmp order, the shorter first on a common prefix:
 * below zero, zero or above zero. */
int		 erx_name_cmp(const uint8_t *a, size_t alen, const uint8_t *b,
		    size_t blen);

#endif /* ERX_AVL_H */

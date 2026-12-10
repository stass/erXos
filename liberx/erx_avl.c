/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The AVL tree and the order of names (liberx/erx_avl.h).  Insertion
 * climbs from the new link until a subtree keeps its height, removal
 * from the removed link's place until one does; each rebalances once or
 * twice on the way, and neither recurses.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <string.h>

#include "erx_avl.h"

/* Puts new in old's place under old's parent, or at the root. */
static void
replace(erx_avl_t **root, erx_avl_t *old, erx_avl_t *new)
{
	erx_avl_t *p = old->parent;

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
rotate_left(erx_avl_t **root, erx_avl_t *x)
{
	erx_avl_t *y = x->right;

	x->right = y->left;
	if (y->left != NULL)
		y->left->parent = x;
	replace(root, x, y);
	y->left = x;
	x->parent = y;
}

static void
rotate_right(erx_avl_t **root, erx_avl_t *x)
{
	erx_avl_t *y = x->left;

	x->left = y->right;
	if (y->right != NULL)
		y->right->parent = x;
	replace(root, x, y);
	y->right = x;
	x->parent = y;
}

/*
 * Rebalances x, whose balance is 2 or -2, by one or two rotations;
 * answers whether its subtree came out lower than it was.
 */
static bool
rebalance(erx_avl_t **root, erx_avl_t *x)
{
	erx_avl_t *y, *z;

	if (x->balance == 2) {
		y = x->right;
		if (y->balance >= 0) {
			rotate_left(root, x);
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
		rotate_right(root, y);
		rotate_left(root, x);
		x->balance = z->balance == 1 ? -1 : 0;
		y->balance = z->balance == -1 ? 1 : 0;
		z->balance = 0;
		return true;
	}
	y = x->left;
	if (y->balance <= 0) {
		rotate_right(root, x);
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
	rotate_left(root, y);
	rotate_right(root, x);
	x->balance = z->balance == -1 ? 1 : 0;
	y->balance = z->balance == 1 ? -1 : 0;
	z->balance = 0;
	return true;
}

void
erx_avl_link(erx_avl_t **root, erx_avl_t *parent, erx_avl_t **slot,
    erx_avl_t *n)
{
	erx_avl_t *child = n, *p;

	n->left = n->right = NULL;
	n->parent = parent;
	n->balance = 0;
	*slot = n;
	for (p = parent; p != NULL; child = p, p = p->parent) {
		p->balance += child == p->left ? -1 : 1;
		if (p->balance == 0)
			return;
		if (p->balance == 2 || p->balance == -2) {
			rebalance(root, p);
			return;
		}
	}
}

void
erx_avl_unlink(erx_avl_t **root, erx_avl_t *n)
{
	erx_avl_t *parent, *s, *child, *up;
	bool left, up_left;

	if (n->left == NULL || n->right == NULL) {
		child = n->left != NULL ? n->left : n->right;
		parent = n->parent;
		left = parent != NULL && parent->left == n;
		replace(root, n, child);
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
		replace(root, n, s);
	}
	/* The side that lost height climbs until a subtree keeps its own. */
	while (parent != NULL) {
		up = parent->parent;
		up_left = up != NULL && up->left == parent;
		parent->balance += left ? 1 : -1;
		if (parent->balance == 1 || parent->balance == -1)
			return;
		if (parent->balance != 0 && !rebalance(root, parent))
			return;
		parent = up;
		left = up_left;
	}
}

erx_avl_t *
erx_avl_first(const erx_avl_t *n)
{
	if (n != NULL)
		while (n->left != NULL)
			n = n->left;
	return (erx_avl_t *)(uintptr_t)n;
}

erx_avl_t *
erx_avl_next(const erx_avl_t *n)
{
	const erx_avl_t *p;

	if (n->right != NULL)
		return erx_avl_first(n->right);
	for (p = n->parent; p != NULL && n == p->right; n = p, p = p->parent)
		;
	return (erx_avl_t *)(uintptr_t)p;
}

int
erx_name_cmp(const uint8_t *a, size_t alen, const uint8_t *b, size_t blen)
{
	int c = memcmp(a, b, alen < blen ? alen : blen);

	if (c != 0)
		return c;
	return alen < blen ? -1 : alen > blen;
}

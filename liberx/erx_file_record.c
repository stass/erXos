/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The decoder and writer of a file record's binary form
 * (docs/design-file-requests.md#the-records-binary-form), over the table
 * tools/lib/erx/abi_emit_record_c.rb generates from abi/protocols/file.txt.
 *
 * A record is a head and the bytes its sizes cover in a slot another party
 * may write while the decoder runs. The decoder reads each byte once: it
 * copies the head into the record and checks only the copy (the head pass);
 * it sums the varying fields' sizes with checked arithmetic and holds the
 * sum to the slot before it reads a byte of the tail; then it copies each
 * field a reader interprets, a text with a rule over its bytes or a list,
 * into the record's buffer and checks the copy (the tail pass). A field no
 * reader interprets, a write's bytes or an attribute's value, it does not
 * read at all. Every head byte that holds no value in the record's form,
 * padding, the room a smaller case leaves and a member of the other form, must
 * be zero, so a record has one encoding.
 *
 * The decoder keeps no state between calls: everything it reads and decides
 * is in its arguments and the record it fills.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <string.h>

#include <erx/file_record.h>
#include <erx/utf8.h>

#define	NODE(i)	(&erx_file_nodes[(i)])

/* One decode: its form, the record it fills and which head bytes hold a value. */
typedef struct walk {
	erx_file_form_t		 form;
	erx_file_record_t	*r;
	const uint8_t		*head;
	uint8_t			 covered[ERX_FILE_HEAD_MAX];
	bool			 named;
} walk_t;

static bool	head_node(walk_t *, const erx_file_node_t *);
static bool	packed(const erx_file_node_t *, const uint8_t *, uint32_t, uint32_t *);

static bool
in_form(erx_file_form_t form, uint8_t mark)
{
	return (mark == ERX_FILE_BOTH || mark == form);
}

/* The little-endian integer of width bytes at offset of the head's copy. */
static uint64_t
take(walk_t *w, uint16_t offset, uint8_t width)
{
	uint64_t v = 0;

	for (uint8_t i = 0; i < width; i++) {
		v |= (uint64_t)w->head[offset + i] << (8 * i);
		w->covered[offset + i] = 1;
	}
	return (v);
}

static const erx_file_node_t *
child_numbered(const erx_file_node_t *n, uint64_t number)
{
	for (uint16_t i = 0; i < n->count; i++)
		if (NODE(n->first + i)->number == number)
			return (NODE(n->first + i));
	return (NULL);
}

static bool
add_span(walk_t *w, const erx_file_node_t *n, uint64_t len)
{
	erx_file_record_t *r = w->r;
	uint32_t tail;

	if (len > (n->kind == ERX_FILE_NODE_TEXT ? n->value : n->bytes))
		return (false);
	if (__builtin_add_overflow(r->tail, (uint32_t)len, &tail))
		return (false);
	r->span[r->nspans++] = (erx_file_span_t){ .node = n, .at = r->tail, .len = (uint32_t)len,
	    .copy = ERX_FILE_NOT_COPIED };
	r->tail = tail;
	return (true);
}

static bool
integer(walk_t *w, const erx_file_node_t *n, uint64_t v)
{
	for (uint16_t i = 0; i < n->count; i++) {
		const erx_file_node_t *named = NODE(n->first + i);

		if (named->value == v) {
			w->named = true;
			return (in_form(w->form, named->mark));
		}
	}
	return (!(n->rules & ERX_FILE_RULE_BOUNDED) || v <= n->value);
}

/* A tuple that holds a named value holds it alone: its other members are 0. */
static bool
tuple(walk_t *w, const erx_file_node_t *n)
{
	bool outer = w->named;
	uint16_t named = 0, nonzero = 0;

	for (uint16_t i = 0; i < n->count; i++) {
		const erx_file_node_t *m = NODE(n->first + i);

		w->named = false;
		if (!head_node(w, m))
			return (false);
		if (w->named)
			named++;
		else if (m->kind == ERX_FILE_NODE_INT && take(w, m->offset, m->width) != 0)
			nonzero++;
	}
	w->named = outer;
	return (named == 0 || (named == 1 && nonzero == 0));
}

static bool
head_nodes(walk_t *w, uint16_t first, uint16_t count)
{
	for (uint16_t i = 0; i < count; i++)
		if (in_form(w->form, NODE(first + i)->mark) && !head_node(w, NODE(first + i)))
			return (false);
	return (true);
}

static bool
head_node(walk_t *w, const erx_file_node_t *n)
{
	const erx_file_node_t *c;
	uint64_t v;

	switch (n->kind) {
	case ERX_FILE_NODE_INT:
		return (integer(w, n, take(w, n->offset, n->width)));
	case ERX_FILE_NODE_BOOL:
		return (take(w, n->offset, 1) <= 1);
	case ERX_FILE_NODE_ATOMS:
		c = child_numbered(n, take(w, n->offset, 1));
		return (c != NULL && in_form(w->form, c->mark));
	case ERX_FILE_NODE_FLAGS:
		return ((take(w, n->offset, n->width) & ~n->value) == 0);
	case ERX_FILE_NODE_UNION:
		c = child_numbered(n, take(w, n->offset, 1));
		return (c != NULL && in_form(w->form, c->mark) && head_nodes(w, c->first, c->count));
	case ERX_FILE_NODE_TUPLE:
		return (tuple(w, n));
	case ERX_FILE_NODE_MAP:
		v = (n->rules & ERX_FILE_RULE_MASK) ? take(w, n->offset, 4) : 0;
		for (uint16_t i = 0; i < n->count; i++) {
			c = NODE(n->first + i);
			if (c->number == ERX_FILE_REQUIRED) {
				if (!head_node(w, c))
					return (false);
			} else if (v & (UINT64_C(1) << c->number)) {
				v &= ~(UINT64_C(1) << c->number);
				if (!head_node(w, c))
					return (false);
			}
		}
		return (v == 0);
	case ERX_FILE_NODE_TEXT:
	case ERX_FILE_NODE_LIST:
		return (add_span(w, n, take(w, n->offset, 4)));
	default:
		return (false);
	}
}

/* A text's bytes against its kind's rules: NUL, '/', empty, ".", ".." and UTF-8. */
static bool
text_valid(uint16_t rules, const uint8_t *b, uint32_t len)
{
	if ((rules & ERX_FILE_RULE_EMPTY) && len == 0)
		return (false);
	if ((rules & ERX_FILE_RULE_DOT) && len == 1 && b[0] == '.')
		return (false);
	if ((rules & ERX_FILE_RULE_DOTDOT) && len == 2 && b[0] == '.' && b[1] == '.')
		return (false);
	if ((rules & ERX_FILE_RULE_NUL) && memchr(b, '\0', len) != NULL)
		return (false);
	if ((rules & ERX_FILE_RULE_SLASH) && memchr(b, '/', len) != NULL)
		return (false);
	return (!(rules & ERX_FILE_RULE_UTF8) || erx_utf8_text_valid((const char *)b, len));
}

/* One packed member at *at of b's len bytes, each length read once and checked. */
static bool
packed(const erx_file_node_t *n, const uint8_t *b, uint32_t len, uint32_t *at)
{
	uint32_t size;

	switch (n->kind) {
	case ERX_FILE_NODE_PINT:
		if (len - *at < n->width)
			return (false);
		*at += n->width;
		return (true);
	case ERX_FILE_NODE_PTEXT:
		if (len - *at < 2)
			return (false);
		size = (uint32_t)b[*at] | (uint32_t)b[*at + 1] << 8;
		*at += 2;
		if (size > len - *at || size > n->value || !text_valid(n->rules, b + *at, size))
			return (false);
		*at += size;
		return (true);
	case ERX_FILE_NODE_PTUPLE:
		for (uint16_t i = 0; i < n->count; i++)
			if (!packed(NODE(n->first + i), b, len, at))
				return (false);
		return (true);
	default:
		return (false);
	}
}

/* A list's copied bytes: its elements fill them exactly, at most its bound. */
static bool
list_valid(const erx_file_node_t *n, const uint8_t *b, uint32_t len)
{
	uint32_t at = 0;

	for (uint64_t count = 0; at < len; count++)
		if (count == n->value || !packed(NODE(n->first), b, len, &at))
			return (false);
	return (true);
}

static bool
interpreted(const erx_file_node_t *n)
{
	return (n->kind == ERX_FILE_NODE_LIST || n->rules != 0);
}

/* Copies each interpreted field from the slot once and checks the copy. */
static bool
tail_pass(erx_file_record_t *r, const uint8_t *slot)
{
	for (uint16_t i = 0; i < r->nspans; i++) {
		erx_file_span_t *s = &r->span[i];
		uint8_t *copy = r->copy + r->copied;

		if (!interpreted(s->node))
			continue;
		memcpy(copy, slot + s->at, s->len);
		s->copy = r->copied;
		r->copied += s->len;
		if (s->node->kind == ERX_FILE_NODE_LIST ? !list_valid(s->node, copy, s->len) :
		    !text_valid(s->node->rules, copy, s->len))
			return (false);
	}
	return (true);
}

/*
 * Decodes a record of form from its head, head_len bytes, and the slot of
 * slot_len bytes its tail lies in. True when r holds it; false refuses it
 * (EINVAL), with r's contents meaningless.
 */
bool
erx_file_record_decode(erx_file_form_t form, const void *head, size_t head_len, const void *slot, size_t slot_len,
    erx_file_record_t *r)
{
	walk_t w = { .form = form, .r = r, .head = (const uint8_t *)r->head };
	uint16_t number;

	if (head_len < 4 || head_len > ERX_FILE_HEAD_MAX)
		return (false);
	memcpy(r->head, head, head_len);
	number = (uint16_t)take(&w, 0, 2);
	if (number == 0 || number > ERX_FILE_OP_MAX || take(&w, 2, 2) != ERX_FILE_RECORD_VERSION)
		return (false);
	r->op = &erx_file_ops[number];
	if (r->op->number != number || r->op->size != head_len || !in_form(form, r->op->mark))
		return (false);
	r->tail = 0;
	r->nspans = 0;
	r->copied = 0;
	if (!head_nodes(&w, r->op->fields, r->op->nfields))
		return (false);
	for (size_t i = 0; i < head_len; i++)
		if (!w.covered[i] && w.head[i] != 0)
			return (false);
	return (r->tail <= slot_len && tail_pass(r, slot));
}

/*
 * Writes a decoded record back: its head to head_out, exactly its
 * operation's size, and its tail to slot_out, slot_len bytes, from the
 * record's copies and, for the fields it did not copy, from slot, the slot
 * it was decoded from. False when the tail does not fit.
 */
bool
erx_file_record_write(const erx_file_record_t *r, const void *slot, void *head_out, void *slot_out, size_t slot_len)
{
	if (r->tail > slot_len)
		return (false);
	memcpy(head_out, r->head, r->op->size);
	for (uint16_t i = 0; i < r->nspans; i++) {
		const erx_file_span_t *s = &r->span[i];

		memcpy((uint8_t *)slot_out + s->at, s->copy == ERX_FILE_NOT_COPIED ?
		    (const uint8_t *)slot + s->at : r->copy + s->copy, s->len);
	}
	return (true);
}

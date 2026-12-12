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
 * sum to the slot before it reads a byte of the tail, or, for a reply in a
 * whole slot, which every reply's tail fits, holds each copied field to the
 * copy room before it reads it; then it copies each
 * field a reader interprets, a text with a rule over its bytes or a list,
 * into the record's buffer and checks the copy (the tail pass). A field no
 * reader interprets, a write's bytes or an attribute's value, it does not
 * read at all: erx_file_tail_write copies it once from the slot to where it
 * goes. Every read of a slot, the tail pass's and erx_file_tail_write's, is
 * slot_copy's, through erx_shm_copy, so a party that rewrites the slot
 * meanwhile changes only what is copied. Every head byte that holds no value in the record's form,
 * padding, the room a smaller case leaves and a member of the other form, must
 * be zero, so a record has one encoding.
 *
 * A reply is decoded the same way, against the decoded record it answers:
 * its status word selects its body, an ok reply's fields (each answered
 * "when" its boolean request field is true), an errno, held or a stopped
 * walk, and the reply is then held to the record by its operation's check
 * lines, its qids' count and, for a stopped walk, the stops
 * erx_file_walked_stops allows, which the Erlang grammar's walked check is
 * generated from too.
 *
 * The decoder keeps no state between calls: everything it reads and decides
 * is in its arguments and the record or reply it fills. The table's bounds,
 * ERX_FILE_SPANS_MAX, ERX_FILE_COPY_MAX and a record's ERX_FILE_RECORD_COPY_MAX,
 * come from the same copied rule bit it reads, and it refuses a span or a copy past them all the same.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <string.h>

#include <erx/abi.h>
#include <erx/file_record.h>
#include <erx/shm.h>
#include <erx/utf8.h>

#include "erx_file_record_passes.h"

#define	NODE(i)	(&erx_file_nodes[(i)])
#define	HEAD_ROOM	(ERX_FILE_HEAD_MAX > ERX_FILE_REPLY_HEAD_MAX ? ERX_FILE_HEAD_MAX : ERX_FILE_REPLY_HEAD_MAX)

/* One decode: its form, the head's copy and the tail it fills, and which head bytes hold a value. */
typedef struct walk {
	erx_file_form_t		 form;
	const uint8_t		*head;
	erx_file_tail_t		*tail;
	uint8_t			 covered[HEAD_ROOM];
	bool			 named;
} walk_t;

static bool	head_node(walk_t *, const erx_file_node_t *);
static bool	packed(const erx_file_node_t *, const uint8_t *, uint32_t, uint32_t *);

static bool
in_form(erx_file_form_t form, uint8_t mark)
{
	return (mark == ERX_FILE_BOTH || mark == form);
}

/* The little-endian integer of width bytes at b, a head's copy. */
static uint64_t
load(const uint8_t *b, uint8_t width)
{
	uint64_t v = 0;

	for (uint8_t i = 0; i < width; i++)
		v |= (uint64_t)b[i] << (8 * i);
	return (v);
}

/* The integer at offset of the head's copy, its bytes marked as holding a value. */
static uint64_t
take(walk_t *w, uint16_t offset, uint8_t width)
{
	memset(w->covered + offset, 1, width);
	return (load(w->head + offset, width));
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
	erx_file_tail_t *t = w->tail;
	uint32_t end;

	if (len > n->bytes || t->nspans == ERX_FILE_SPANS_MAX)
		return (false);
	if (__builtin_add_overflow(t->len, (uint32_t)len, &end))
		return (false);
	t->span[t->nspans++] = (erx_file_span_t){ .node = n, .at = t->len, .len = (uint32_t)len,
	    .copy = ERX_FILE_NOT_COPIED };
	t->len = end;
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
		if (len - *at < n->width ||
		    ((n->rules & ERX_FILE_RULE_BOUNDED) && load(b + *at, n->width) > n->value))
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

/* A list's copied bytes: its elements fill them exactly, at most its bound; *count of them. */
static bool
list_valid(const erx_file_node_t *n, const uint8_t *b, uint32_t len, uint32_t *count)
{
	uint32_t at = 0;

	for (*count = 0; at < len; (*count)++)
		if (*count == n->value || !packed(NODE(n->first), b, len, &at))
			return (false);
	return (true);
}

/*
 * The one read of a slot: len bytes at offset at, which a span of a tail held
 * to the slot names, into dst. A slot is 8-byte aligned and is read in whole
 * aligned words, as erx_shm_copy reads, so its words up to the one holding
 * the tail's last byte must be readable. The area is taken as 2^32 bytes,
 * past any tail's 32-bit length, so an offset is never wrapped.
 */
static void
slot_copy(void *dst, const void *slot, uint32_t at, uint32_t len)
{
	erx_shm_copy((const _Atomic uint64_t *)slot, UINT64_C(1) << 32, at, dst, len);
}

/*
 * Copies each field the copied rule marks from the slot once, at most max
 * bytes in all, and checks the copy.
 */
static bool
tail_pass(erx_file_tail_t *t, const void *slot, uint32_t max)
{
	for (uint16_t i = 0; i < t->nspans; i++) {
		erx_file_span_t *s = &t->span[i];
		uint8_t *copy = t->copy + t->copied;

		if (!(s->node->rules & ERX_FILE_RULE_COPIED))
			continue;
		if (s->len > max - t->copied)
			return (false);
		slot_copy(copy, slot, s->at, s->len);
		s->copy = t->copied;
		t->copied += s->len;
		if (s->node->kind == ERX_FILE_NODE_LIST ? !list_valid(s->node, copy, s->len, &s->count) :
		    !text_valid(s->node->rules, copy, s->len))
			return (false);
	}
	return (true);
}

/* Every byte of a head's size bytes that holds no value is zero, so a head has one encoding. */
static bool
uncovered_zero(const walk_t *w, size_t size)
{
	for (size_t i = 0; i < size; i++)
		if (!w->covered[i] && w->head[i] != 0)
			return (false);
	return (true);
}

/*
 * The head pass of erx_file_record_decode: decodes a record of form from
 * its head, head_len bytes, into r, whose tail's len is then the bytes the
 * head's sizes cover and whose copies go to copy. A reader that copies the
 * head out of shared memory itself, the record lane's, then passes the slot
 * in place to erx_file_record_tail_decode. False refuses it (EINVAL), with
 * r's contents meaningless.
 */
bool
erx_file_record_head_decode(erx_file_form_t form, const void *head, size_t head_len, uint8_t *copy,
    erx_file_record_t *r)
{
	walk_t w = { .form = form, .head = (const uint8_t *)r->head, .tail = &r->tail };
	uint16_t number;

	if (head_len < 4 || head_len > ERX_FILE_HEAD_MAX)
		return (false);
	memcpy(r->head, head, head_len);
	number = (uint16_t)take(&w, 0, 2);
	if (number == 0 || number > ERX_FILE_OP_MAX || take(&w, 2, 2) != ERX_FILE_RECORD_VERSION)
		return (false);
	r->form = form;
	r->op = &erx_file_ops[number];
	if (r->op->number != number || r->op->size != head_len || !in_form(form, r->op->mark))
		return (false);
	r->tail.len = 0;
	r->tail.nspans = 0;
	r->tail.copied = 0;
	r->tail.copy = copy;
	return (head_nodes(&w, r->op->fields, r->op->nfields) && uncovered_zero(&w, head_len));
}

/* The tail pass: holds r's tail to the slot of slot_len bytes and copies and checks what it interprets. */
bool
erx_file_record_tail_decode(erx_file_record_t *r, const void *slot, size_t slot_len)
{
	return (r->tail.len <= slot_len && tail_pass(&r->tail, slot, ERX_FILE_RECORD_COPY_MAX));
}

/*
 * Decodes a record of form from its head, head_len bytes, and the slot of
 * slot_len bytes its tail lies in, copying the fields it interprets into copy,
 * ERX_FILE_RECORD_COPY_MAX bytes, which r's tail then points at. The slot is 8-byte
 * aligned and readable in whole words (slot_copy), and another party may
 * write it meanwhile. True when r holds it; false refuses it (EINVAL), with
 * r's contents meaningless.
 */
bool
erx_file_record_decode(erx_file_form_t form, const void *head, size_t head_len, const void *slot, size_t slot_len,
    uint8_t *copy, erx_file_record_t *r)
{
	return (erx_file_record_head_decode(form, head, head_len, copy, r) && erx_file_record_tail_decode(r, slot, slot_len));
}

/*
 * Writes a decoded tail to slot_out, slot_len bytes, from its copies and,
 * for the fields it did not copy, from slot, the slot it was decoded from,
 * whose bytes this reads once, through slot_copy. False, with nothing
 * written, when it does not fit.
 */
bool
erx_file_tail_write(const erx_file_tail_t *t, const void *slot, void *slot_out, size_t slot_len)
{
	if (t->len > slot_len)
		return (false);
	for (uint16_t i = 0; i < t->nspans; i++) {
		const erx_file_span_t *s = &t->span[i];

		if (s->copy == ERX_FILE_NOT_COPIED)
			slot_copy((uint8_t *)slot_out + s->at, slot, s->at, s->len);
		else
			memcpy((uint8_t *)slot_out + s->at, t->copy + s->copy, s->len);
	}
	return (true);
}

/*
 * Writes a decoded record back: its head to head_out, exactly its
 * operation's size, and its tail as erx_file_tail_write does. False when
 * the tail does not fit.
 */
bool
erx_file_record_write(const erx_file_record_t *r, const void *slot, void *head_out, void *slot_out, size_t slot_len)
{
	if (r->tail.len > slot_len)
		return (false);
	memcpy(head_out, r->head, r->op->size);
	return (erx_file_tail_write(&r->tail, slot, slot_out, slot_len));
}

static bool
errno_known(int64_t number)
{
	for (size_t i = 0; i < ERX_FILE_ERRNOS; i++)
		if (erx_file_errnos[i].number == number)
			return (true);
	return (false);
}

/*
 * The span node n's bytes hold in t. Every text or list a decode walked has
 * one, and a check line's fields are walked whenever it is read: the reply's
 * is answered, and the request's is in both forms (abi_emit_record_c.rb).
 */
static const erx_file_span_t *
span_of(const erx_file_tail_t *t, const erx_file_node_t *n)
{
	for (uint16_t i = 0; i < t->nspans; i++)
		if (t->span[i].node == n)
			return (&t->span[i]);
	return (NULL);
}

/* What a check line measures of member n: its value in head, or its span's bytes or elements. */
static uint64_t
measure(const void *head, const erx_file_tail_t *t, const erx_file_node_t *n, uint8_t how)
{
	switch (how) {
	case ERX_FILE_MEASURE_VALUE:
		return (load((const uint8_t *)head + n->offset, n->width));
	case ERX_FILE_MEASURE_LENGTH:
		return (span_of(t, n)->count);
	default:
		/* A text's bytes, or a packed list's, which are its bytes in the tail. */
		return (span_of(t, n)->len);
	}
}

/* Whether reply member m is answered: always, or when its boolean request field is true. */
static bool
answered(const erx_file_record_t *r, const erx_file_node_t *m)
{
	return (m->when == 0 || ((const uint8_t *)r->head)[NODE(r->op->fields + m->when - 1)->offset] == 1);
}

/* The case of r's place field number index, counting its place fields from 0, or NULL. */
static const erx_file_node_t *
place_case(const erx_file_record_t *r, uint64_t index)
{
	uint64_t place = 0;

	for (uint16_t i = 0; i < r->op->nfields; i++) {
		const erx_file_node_t *n = NODE(r->op->fields + i), *c;

		if (!(n->rules & ERX_FILE_RULE_PLACE) || place++ != index)
			continue;
		c = child_numbered(n, ((const uint8_t *)r->head)[n->offset]);
		return (c != NULL && c->mark != ERX_FILE_CALLER ? c : NULL);
	}
	return (NULL);
}

static uint32_t
names_of(const erx_file_record_t *r, const erx_file_node_t *place)
{
	return (span_of(&r->tail, NODE(place->first + ERX_FILE_PLACE_NAMES))->count);
}

/* The head of a reply by its status, walked into w: an ok reply's fields, an errno, held or a stopped walk. */
static bool
reply_head(walk_t *w, const erx_file_record_t *r, int32_t status)
{
	const erx_file_op_t *op = r->op;
	uint64_t field, met;

	if (status > 0)
		return (errno_known(status));
	switch (status) {
	case 0:
		if (op->cancels)
			return (false);
		for (uint16_t i = 0; i < op->nreply; i++) {
			const erx_file_node_t *m = NODE(op->reply + i);

			if (in_form(w->form, m->mark) && answered(r, m) && !head_node(w, m))
				return (false);
		}
		return (true);
	case ERX_FILE_STATUS_HELD:
		return (w->form == ERX_FILE_OWNER && op->holds);
	case ERX_FILE_STATUS_WALKED:
		field = take(w, ERX_FILE_WALKED_FIELD, 1);
		(void)take(w, ERX_FILE_WALKED_COUNT, 1);
		met = take(w, ERX_FILE_WALKED_MET, 4);
		return (w->form == ERX_FILE_OWNER && place_case(r, field) != NULL &&
		    (met == 0 || errno_known((int32_t)met)) && head_node(w, NODE(ERX_FILE_WALKED_QIDS_NODE)));
	default:
		return (false);
	}
}

/* An ok reply held to its record: each check line, and its qids' count. */
static bool
answers(const erx_file_record_t *r, const erx_file_reply_t *out)
{
	erx_file_form_t form = r->form;
	const erx_file_op_t *op = r->op;
	const erx_file_node_t *place = form == ERX_FILE_OWNER ? place_case(r, 0) : NULL;

	for (uint16_t i = 0; i < op->nchecks; i++) {
		const erx_file_check_t *c = &erx_file_checks[op->checks + i];
		const erx_file_node_t *reply = NODE(c->reply), *request = NODE(c->request);

		if (!in_form(form, reply->mark) || !answered(r, reply))
			continue;
		if (measure(r->head, &r->tail, request, c->request_measure) <
		    measure(out->head, &out->tail, reply, c->reply_measure))
			return (false);
	}
	for (uint16_t i = 0; i < op->nreply; i++) {
		const erx_file_node_t *m = NODE(op->reply + i);
		uint32_t qids, names;

		if (!(m->rules & ERX_FILE_RULE_QIDS) || !in_form(form, m->mark) || !answered(r, m))
			continue;
		qids = span_of(&out->tail, m)->count;
		if (form == ERX_FILE_CALLER && qids != 1)
			return (false);
		names = place != NULL ? names_of(r, place) : 0;
		if (place != NULL && qids != (names > 1 ? names : 1))
			return (false);
	}
	return (true);
}

/* A stopped walk held to its record: short of the place's names, at a stop erx_file_walked_stops allows. */
static bool
stopped(const erx_file_record_t *r, const erx_file_reply_t *out)
{
	const uint8_t *h = (const uint8_t *)out->head;
	const erx_file_node_t *place = place_case(r, h[ERX_FILE_WALKED_FIELD]);
	uint32_t count = h[ERX_FILE_WALKED_COUNT], names = names_of(r, place);
	uint32_t qids = span_of(&out->tail, NODE(ERX_FILE_WALKED_QIDS_NODE))->count;
	uint8_t link = ((const uint8_t *)r->head)[NODE(place->first + ERX_FILE_PLACE_LINK)->offset];
	bool at_link = load(h + ERX_FILE_WALKED_MET, 4) == 0;

	if (count >= names)
		return (false);
	for (size_t i = 0; i < ERX_FILE_WALKED_STOPS; i++) {
		const erx_file_walked_stop_t *stop = &erx_file_walked_stops[i];

		if (stop->link == at_link && count >= stop->min_count && qids == count + stop->qids_extra &&
		    (!stop->last_follows || link == ERX_FILE_LINK_FOLLOW || count + 1 < names))
			return (true);
	}
	return (false);
}

/* The bytes of r's reply head with status: the ok reply's, a stopped walk's, or the status word alone. */
size_t
erx_file_reply_head_size(const erx_file_record_t *r, int32_t status)
{
	if (status == 0)
		return (r->op->reply_size);
	return (status == ERX_FILE_STATUS_WALKED ? ERX_FILE_WALKED_SIZE : ERX_FILE_STATUS_BYTES);
}

/*
 * Decodes the reply to r, in the form r was decoded in, from its
 * head, which lies in head_len bytes that may run past it (a cell), and the
 * slot of slot_len bytes its tail lies in, copying as erx_file_record_decode
 * does into copy. True when out holds it, its head
 * out->size bytes; false refuses it (EIO), with out's contents meaningless.
 * held is taken for a record that may be held; that the record is on a work
 * entry, where alone held answers, is its carrier's to check, as the pool a
 * tag names is.
 */
bool
erx_file_reply_decode(const erx_file_record_t *r, const void *head, size_t head_len, const void *slot,
    size_t slot_len, uint8_t *copy, erx_file_reply_t *out)
{
	return (erx_file_reply_head_decode(r, head, head_len, copy, out) && out->tail.len <= slot_len &&
	    erx_file_reply_tail_decode(r, out, slot));
}

/* The head pass of erx_file_reply_decode, as erx_file_record_head_decode is of a record's. */
bool
erx_file_reply_head_decode(const erx_file_record_t *r, const void *head, size_t head_len, uint8_t *copy,
    erx_file_reply_t *out)
{
	walk_t w = { .form = r->form, .head = (const uint8_t *)out->head, .tail = &out->tail };
	size_t size;

	if (head_len < ERX_FILE_STATUS_BYTES)
		return (false);
	memcpy(out->head, head, head_len < sizeof(out->head) ? head_len : sizeof(out->head));
	out->status = (int32_t)take(&w, 0, 4);
	size = erx_file_reply_head_size(r, out->status);
	if (size > head_len)
		return (false);
	/* The room past the head is no part of it: what a cell held before. */
	memset((uint8_t *)out->head + size, 0, sizeof(out->head) - size);
	out->size = (uint16_t)size;
	out->tail.len = 0;
	out->tail.nspans = 0;
	out->tail.copied = 0;
	out->tail.copy = copy;
	return (reply_head(&w, r, out->status) && uncovered_zero(&w, size));
}

/*
 * The tail pass of a reply, then the checks that hold it to r.  It reads the
 * reply's tail in a whole slot without a bound of its own: the tail pass
 * holds its copied fields to the copy room before it reads them, and its
 * uncopied fields are within their bounds, so what it reads, and what an
 * accepted reply's tail takes, is at most ERX_FILE_REPLY_TAIL_MAX bytes.
 */
_Static_assert(ERX_FILE_REPLY_TAIL_MAX <= ERX_PROG_DATA_SLOT_BYTES, "every reply's tail fits a slot");

bool
erx_file_reply_tail_decode(const erx_file_record_t *r, erx_file_reply_t *out, const void *slot)
{
	return (tail_pass(&out->tail, slot, ERX_FILE_COPY_MAX) &&
	    (out->status != 0 || answers(r, out)) &&
	    (out->status != ERX_FILE_STATUS_WALKED || stopped(r, out)));
}

/*
 * Whether r changes anything, by its operation's "changes" lines of
 * abi/protocols/file.txt, the lines erx_file_grammar:writes/1 is generated
 * from.  r is a decoded record, so every field a line tests is in its head.
 */
bool
erx_file_record_writes(const erx_file_record_t *r)
{
	for (uint16_t i = 0; i < r->op->nchanges; i++) {
		const erx_file_change_t *c = &erx_file_changes[r->op->changes + i];
		uint64_t v = load((const uint8_t *)r->head + c->offset, c->width);

		if (c->test == ERX_FILE_CHANGE_ALWAYS || (c->test == ERX_FILE_CHANGE_ANY && (v & c->mask) != 0) ||
		    (c->test == ERX_FILE_CHANGE_IS && v < 64 && (c->mask >> v & 1) != 0))
			return (true);
	}
	return (false);
}

/*
 * The places of r, an owner's record, into p in the record's order: an open
 * field names an open, and a place field the start of its walk, a grant or
 * an open, with its names.  Answers how many.
 */
uint32_t
erx_file_record_places(const erx_file_record_t *r, erx_file_place_t p[ERX_FILE_PLACES_MAX])
{
	const uint8_t *head = (const uint8_t *)r->head;
	uint32_t n = 0, place = 0;

	for (uint16_t i = 0; i < r->op->nfields; i++) {
		const erx_file_node_t *f = NODE(r->op->fields + i), *c;

		if (f->rules & ERX_FILE_RULE_OPEN) {
			p[n++] = (erx_file_place_t){ .kind = ERX_FILE_PLACE_OPEN, .number = load(head + f->offset, f->width) };
		} else if (f->rules & ERX_FILE_RULE_PLACE) {
			const erx_file_node_t *start, *link;
			const erx_file_span_t *names;

			c = place_case(r, place++);
			start = NODE(c->first);
			link = NODE(c->first + ERX_FILE_PLACE_LINK);
			names = span_of(&r->tail, NODE(c->first + ERX_FILE_PLACE_NAMES));
			p[n++] = (erx_file_place_t){ .kind = c->number, .number = load(head + start->offset, start->width),
			    .names = names->count, .at = names->copy,
			    .link = (uint8_t)load(head + link->offset, link->width) };
		}
	}
	return (n);
}

/* Writes open, the number the core gave, into out's open field, a reply to r that answers one. */
void
erx_file_reply_set_open(const erx_file_record_t *r, erx_file_reply_t *out, uint64_t open)
{
	for (uint16_t i = 0; i < r->op->nreply; i++) {
		const erx_file_node_t *m = NODE(r->op->reply + i);

		if (!(m->rules & ERX_FILE_RULE_OPEN) || !answered(r, m))
			continue;
		for (uint8_t b = 0; b < m->width; b++)
			((uint8_t *)out->head)[m->offset + b] = (uint8_t)(open >> (8 * b));
	}
}

/* The qid of a packed tuple of three integers at b: type, version and path. */
static erx_file_qid_t
qid_at(const erx_file_node_t *tuple, const uint8_t *b)
{
	const erx_file_node_t *type = NODE(tuple->first), *version = type + 1, *path = type + 2;

	return ((erx_file_qid_t){ .type = (uint8_t)load(b, type->width), .version = (uint32_t)load(b + type->width,
	    version->width), .path = load(b + type->width + version->width, path->width) });
}

/*
 * The qid of what an ok reply to r made: the last of its qids, or its one
 * qid.  False when it answers none, as a reply of no qids does.
 */
bool
erx_file_reply_qid(const erx_file_record_t *r, const erx_file_reply_t *out, erx_file_qid_t *q)
{
	for (uint16_t i = 0; i < r->op->nreply; i++) {
		const erx_file_node_t *m = NODE(r->op->reply + i);
		const erx_file_span_t *s;

		if (m->rules & ERX_FILE_RULE_QID) {
			const uint8_t *head = (const uint8_t *)out->head;
			const erx_file_node_t *type = NODE(m->first);

			*q = (erx_file_qid_t){ .type = (uint8_t)load(head + type->offset, type->width),
			    .version = (uint32_t)load(head + type[1].offset, type[1].width),
			    .path = load(head + type[2].offset, type[2].width) };
			return (true);
		}
		if (!(m->rules & ERX_FILE_RULE_QIDS) || (s = span_of(&out->tail, m)) == NULL || s->count == 0)
			continue;
		*q = qid_at(NODE(m->first), out->tail.copy + s->copy + (size_t)(s->count - 1) * (s->len / s->count));
		return (true);
	}
	return (false);
}

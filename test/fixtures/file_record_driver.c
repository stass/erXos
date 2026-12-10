/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The C decoder of the file record (liberx/erx_file_record.c) against
 * erx_file_record and erx_file_grammar (test/host/erx_file_record_c_test.rb).
 * Run as "driver records", each line of standard input is "FORM HEX", a
 * record's bytes; each line of output is "error", or the decoded record as
 * Erlang's ~w prints it with its tag the atom tag and each map as
 * {map, Pairs} in key order, after the record written back from the decoded
 * one has been compared with the bytes. Run as "driver replies", each line
 * is "FORM RECORD REPLY", a record and a reply to it in hex; each line of
 * output is "error", or the decoded reply as ~w prints it. A record's or a
 * reply's bytes are its head and exactly the tail its sizes cover, as a
 * binary carries it; the decoder is handed the tail in a slot of its own
 * that ends where the bytes end.
 */

#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include <erx/file_record.h>

#define	LINE_MAX_BYTES	(2 * 140000)

/* A slot buffer for n bytes: at least one byte, rounded up to whole words, as the decoder reads a slot. */
#define	WORDS(n)	((size_t)(n) == 0 ? 8 : ((size_t)(n) + 7) & ~(size_t)7)

static erx_file_record_t record;
/* The bytes the decoder copies out of a record's and a reply's tails. */
static uint8_t record_copy[ERX_FILE_COPY_MAX], reply_copy[ERX_FILE_COPY_MAX];
static uint8_t bytes[LINE_MAX_BYTES / 2];
static uint8_t back_head[ERX_FILE_HEAD_MAX];
static uint8_t back_tail[sizeof(bytes)];

/* What the printer reads: the decoded record and the slot it came from. */
typedef struct print {
	const uint8_t		*head;
	const erx_file_tail_t	*tail;
	const uint8_t		*slot;
	uint16_t		 span;
} print_t;

static void	node(print_t *, const erx_file_node_t *);

static uint64_t
le(const uint8_t *b, unsigned width)
{
	uint64_t v = 0;

	for (unsigned i = 0; i < width; i++)
		v |= (uint64_t)b[i] << (8 * i);
	return (v);
}

static const erx_file_node_t *
child(const erx_file_node_t *n, uint16_t i)
{
	return (&erx_file_nodes[n->first + i]);
}

static void
binary(const uint8_t *b, uint32_t len)
{
	printf("<<");
	for (uint32_t i = 0; i < len; i++)
		printf("%s%u", i == 0 ? "" : ",", b[i]);
	printf(">>");
}

static uint32_t
packed(const erx_file_node_t *n, const uint8_t *b)
{
	uint32_t len, at = 0;

	switch (n->kind) {
	case ERX_FILE_NODE_PINT:
		printf("%llu", (unsigned long long)le(b, n->width));
		return (n->width);
	case ERX_FILE_NODE_PTEXT:
		len = (uint32_t)le(b, 2);
		binary(b + 2, len);
		return (2 + len);
	default:
		printf("{");
		for (uint16_t i = 0; i < n->count; i++) {
			printf("%s", i == 0 ? "" : ",");
			at += packed(child(n, i), b + at);
		}
		printf("}");
		return (at);
	}
}

static void
members(print_t *p, const erx_file_node_t *n, bool comma)
{
	for (uint16_t i = 0; i < n->count; i++) {
		printf("%s", comma || i > 0 ? "," : "");
		node(p, child(n, i));
	}
}

static int
by_name(const void *a, const void *b)
{
	return (strcmp((*(const erx_file_node_t *const *)a)->name, (*(const erx_file_node_t *const *)b)->name));
}

static void
node(print_t *p, const erx_file_node_t *n)
{
	const uint8_t *h = p->head;
	const erx_file_node_t *sorted[32];
	const erx_file_span_t *s;
	uint64_t v, mask;
	uint16_t held = 0;
	bool first = true;

	switch (n->kind) {
	case ERX_FILE_NODE_INT:
		v = le(h + n->offset, n->width);
		for (uint16_t i = 0; i < n->count; i++)
			if (child(n, i)->value == v) {
				printf("%s", child(n, i)->name);
				return;
			}
		if (n->rules & ERX_FILE_RULE_SIGNED)
			printf("%lld", (long long)(int64_t)v);
		else
			printf("%llu", (unsigned long long)v);
		return;
	case ERX_FILE_NODE_BOOL:
		printf("%s", h[n->offset] ? "true" : "false");
		return;
	case ERX_FILE_NODE_FLAGS:
		v = le(h + n->offset, n->width);
		printf("[");
		for (uint16_t i = 0; i < n->count; i++)
			if (v & child(n, i)->value) {
				printf("%s%s", first ? "" : ",", child(n, i)->name);
				first = false;
			}
		printf("]");
		return;
	case ERX_FILE_NODE_ATOMS:
	case ERX_FILE_NODE_UNION:
		for (uint16_t i = 0; i < n->count; i++) {
			const erx_file_node_t *c = child(n, i);

			if (c->number != h[n->offset])
				continue;
			if (c->count == 0) {
				printf("%s", c->name);
				return;
			}
			printf("{%s", c->name);
			members(p, c, true);
			printf("}");
		}
		return;
	case ERX_FILE_NODE_TUPLE:
		printf("{");
		members(p, n, false);
		printf("}");
		return;
	case ERX_FILE_NODE_MAP:
		mask = (n->rules & ERX_FILE_RULE_MASK) ? le(h + n->offset, 4) : 0;
		for (uint16_t i = 0; i < n->count; i++)
			if (child(n, i)->number == ERX_FILE_REQUIRED || (mask & (UINT64_C(1) << child(n, i)->number)))
				sorted[held++] = child(n, i);
		/* The tail's spans lie in field order; print in Erlang's key order after. */
		{
			char out[32][1024];

			for (uint16_t i = 0; i < held; i++) {
				FILE *saved = stdout;
				FILE *f = fmemopen(out[i], sizeof(out[i]), "w");

				stdout = f;
				node(p, sorted[i]);
				fclose(f);
				stdout = saved;
			}
			const char *texts[32];
			const erx_file_node_t *keys[32];

			for (uint16_t i = 0; i < held; i++) {
				keys[i] = sorted[i];
				texts[i] = out[i];
			}
			for (uint16_t i = 1; i < held; i++)
				for (uint16_t j = i; j > 0 && by_name(&keys[j - 1], &keys[j]) > 0; j--) {
					const erx_file_node_t *k = keys[j];
					const char *t = texts[j];

					keys[j] = keys[j - 1];
					texts[j] = texts[j - 1];
					keys[j - 1] = k;
					texts[j - 1] = t;
				}
			printf("{map,[");
			for (uint16_t i = 0; i < held; i++)
				printf("%s{%s,%s}", i == 0 ? "" : ",", keys[i]->name, texts[i]);
			printf("]}");
		}
		return;
	case ERX_FILE_NODE_TEXT:
	case ERX_FILE_NODE_LIST:
		s = &p->tail->span[p->span++];
		{
			const uint8_t *b = s->copy == ERX_FILE_NOT_COPIED ? p->slot + s->at : p->tail->copy + s->copy;

			if (n->kind == ERX_FILE_NODE_TEXT) {
				binary(b, s->len);
				return;
			}
			printf("[");
			for (uint32_t at = 0; at < s->len;) {
				printf("%s", at == 0 ? "" : ",");
				at += packed(child(n, 0), b + at);
			}
			printf("]");
		}
		return;
	}
}

static bool
form_member(erx_file_form_t form, const erx_file_node_t *n)
{
	return (n->mark == ERX_FILE_BOTH || n->mark == form);
}

static void
print_record(erx_file_form_t form, const erx_file_record_t *r, const uint8_t *slot)
{
	print_t p = { .head = (const uint8_t *)r->head, .tail = &r->tail, .slot = slot };

	printf("{%s,tag", r->op->name);
	for (uint16_t i = 0; i < r->op->nfields; i++) {
		const erx_file_node_t *n = &erx_file_nodes[r->op->fields + i];

		if (!form_member(form, n))
			continue;
		printf(",");
		node(&p, n);
	}
	printf("}\n");
}

/* The bytes of the hex word at *cursor into out; its length, or -1. */
static long
hex_word(char **cursor, uint8_t *out, size_t room)
{
	char *hex = *cursor;
	size_t len = 0;

	for (; hex[0] != '\n' && hex[0] != '\0' && hex[0] != ' '; hex += 2) {
		unsigned byte;

		if (len == room || sscanf(hex, "%2x", &byte) != 1)
			return (-1);
		out[len++] = (uint8_t)byte;
	}
	*cursor = hex[0] == ' ' ? hex + 1 : hex;
	return ((long)len);
}

/* The record a reply answers: its head's size from its operation, the rest its tail. */
static bool
decode_record(erx_file_form_t form, const uint8_t *b, size_t len, uint8_t **slot)
{
	uint16_t number = len >= 2 ? (uint16_t)le(b, 2) : 0;
	size_t head_len = number >= 1 && number <= ERX_FILE_OP_MAX && erx_file_ops[number].number == number ?
	    erx_file_ops[number].size : 8;

	if (head_len > len)
		return (false);
	/* The slot ends at the word that holds the bytes' end, as the decoder reads a slot in whole words, so a read past it is a sanitizer report. */
	*slot = malloc(WORDS(len - head_len));
	if (*slot == NULL)
		abort();
	memcpy(*slot, b + head_len, len - head_len);
	return (erx_file_record_decode(form, b, head_len, *slot, len - head_len, record_copy, &record) &&
	    record.tail.len == len - head_len);
}

static bool
answered(const erx_file_node_t *n)
{
	const uint8_t *h = (const uint8_t *)record.head;

	return (n->when == 0 || h[erx_file_nodes[record.op->fields + n->when - 1].offset] == 1);
}

static const char *
errno_name(int32_t number)
{
	for (unsigned i = 0; i < ERX_FILE_ERRNOS; i++)
		if (erx_file_errnos[i].number == number)
			return (erx_file_errnos[i].name);
	return ("?");
}

/* The reply as Erlang's ~w prints it. */
static void
print_reply(erx_file_form_t form, const erx_file_reply_t *reply, const uint8_t *slot)
{
	print_t p = { .head = (const uint8_t *)reply->head, .tail = &reply->tail, .slot = slot };
	const erx_file_op_t *op = record.op;
	int32_t met;
	unsigned place = 0;

	if (reply->status > 0) {
		printf("{error,%s}\n", errno_name(reply->status));
	} else if (reply->status == ERX_FILE_STATUS_HELD) {
		printf("held\n");
	} else if (reply->status == ERX_FILE_STATUS_WALKED) {
		printf("{walked,");
		for (uint16_t i = 0; i < op->nfields; i++) {
			const erx_file_node_t *n = &erx_file_nodes[op->fields + i];

			if ((n->rules & ERX_FILE_RULE_PLACE) && place++ == p.head[ERX_FILE_WALKED_FIELD])
				printf("%s", n->name);
		}
		met = (int32_t)le(p.head + ERX_FILE_WALKED_MET, 4);
		printf(",%u,%s,", p.head[ERX_FILE_WALKED_COUNT], met == 0 ? "link" : errno_name(met));
		node(&p, &erx_file_nodes[ERX_FILE_WALKED_QIDS_NODE]);
		printf("}\n");
	} else {
		bool any = false;

		for (uint16_t i = 0; i < op->nreply; i++) {
			const erx_file_node_t *n = &erx_file_nodes[op->reply + i];

			if (!form_member(form, n) || !answered(n))
				continue;
			printf("%s", any ? "," : "{ok,");
			node(&p, n);
			any = true;
		}
		printf("%s\n", any ? "}" : "ok");
	}
}

static int
replies(void)
{
	static char line[LINE_MAX_BYTES + 16];
	static uint8_t reply_bytes[sizeof(bytes)];
	static erx_file_reply_t reply;
	char form_word[8];

	while (fgets(line, sizeof(line), stdin) != NULL) {
		char *cursor = strchr(line, ' ');
		erx_file_form_t form;
		uint8_t *slot = NULL, *reply_slot = NULL;
		long len, reply_len;
		size_t head_len;

		if (cursor == NULL || sscanf(line, "%7s", form_word) != 1)
			return (2);
		form = strcmp(form_word, "caller") == 0 ? ERX_FILE_CALLER : ERX_FILE_OWNER;
		cursor++;
		len = hex_word(&cursor, bytes, sizeof(bytes));
		reply_len = hex_word(&cursor, reply_bytes, sizeof(reply_bytes));
		if (len < 0 || reply_len < 0)
			return (2);
		if (!decode_record(form, bytes, (size_t)len, &slot)) {
			printf("norecord\n");
			free(slot);
			continue;
		}
		head_len = reply_len >= 4 ? erx_file_reply_head_size(&record, (int32_t)le(reply_bytes, 4)) : 8;
		if (head_len > (size_t)reply_len) {
			printf("error\n");
			free(slot);
			continue;
		}
		reply_slot = malloc(WORDS((size_t)reply_len - head_len));
		if (reply_slot == NULL)
			abort();
		memcpy(reply_slot, reply_bytes + head_len, (size_t)reply_len - head_len);
		if (!erx_file_reply_decode(&record, reply_bytes, head_len, reply_slot, (size_t)reply_len - head_len,
		    reply_copy, &reply) || reply.size != head_len || reply.tail.len != (size_t)reply_len - head_len)
			printf("error\n");
		else
			print_reply(form, &reply, reply_slot);
		free(slot);
		free(reply_slot);
	}
	return (0);
}

static int
records(void)
{
	static char line[LINE_MAX_BYTES + 16];
	char form_word[8];

	while (fgets(line, sizeof(line), stdin) != NULL) {
		char *hex = strchr(line, ' ');
		size_t len = 0;
		erx_file_form_t form;
		size_t head_len;
		uint16_t number;
		uint8_t *slot;

		if (hex == NULL || sscanf(line, "%7s", form_word) != 1)
			return (2);
		form = strcmp(form_word, "caller") == 0 ? ERX_FILE_CALLER : ERX_FILE_OWNER;
		for (hex++; hex[0] != '\n' && hex[0] != '\0' && hex[0] != ' '; hex += 2) {
			unsigned byte;

			if (sscanf(hex, "%2x", &byte) != 1)
				return (2);
			bytes[len++] = (uint8_t)byte;
		}
		number = len >= 2 ? (uint16_t)le(bytes, 2) : 0;
		head_len = number >= 1 && number <= ERX_FILE_OP_MAX && erx_file_ops[number].number == number ?
		    erx_file_ops[number].size : 8;
		if (head_len > len) {
			printf("error\n");
			continue;
		}
		/* The slot ends at the word that holds the bytes' end, as the decoder reads a slot in whole words, so a read past it is a sanitizer report. */
		slot = malloc(WORDS(len - head_len));
		if (slot == NULL)
			return (2);
		memcpy(slot, bytes + head_len, len - head_len);
		if (!erx_file_record_decode(form, bytes, head_len, slot, len - head_len, record_copy, &record) ||
		    record.tail.len != len - head_len)
			printf("error\n");
		else if (!erx_file_record_write(&record, slot, back_head, back_tail, sizeof(back_tail)) ||
		    memcmp(back_head, bytes, head_len) != 0 || memcmp(back_tail, slot, record.tail.len) != 0)
			printf("mismatch\n");
		else
			print_record(form, &record, slot);
		free(slot);
	}
	return (0);
}

int
main(int argc, char **argv)
{
	if (argc == 2 && strcmp(argv[1], "records") == 0)
		return (records());
	if (argc == 2 && strcmp(argv[1], "replies") == 0)
		return (replies());
	return (2);
}

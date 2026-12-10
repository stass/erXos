/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

#ifndef FILE_SERVE_MSGS_H
#define FILE_SERVE_MSGS_H

/*
 * Owner-form records as a client domain's core sends them, for the serving
 * core's host driver (test/fixtures/file_serve_driver.c) and its fuzz
 * target (tools/fuzz/file_serve_fuzz.c): a head laid out by the generated
 * head types and a tail of the varying fields in the record's order.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <string.h>

#include <erx/file_record.h>

/* A record's head and tail as the driver builds them. */
typedef struct msg {
	_Alignas(8) uint8_t	head[ERX_FILE_HEAD_MAX];
	uint8_t			tail[1024];
	size_t			len;
} msg_t;

typedef struct place {
	uint8_t		kind;
	uint64_t	number;
	const char	*names[2];
} place_t;

static inline void
text(msg_t *m, const char *s)
{
	memcpy(m->tail + m->len, s, strlen(s));
	m->len += strlen(s);
}

/* The operation m's head names. */
static inline uint16_t
msg_op(const msg_t *m)
{
	uint16_t op;

	memcpy(&op, m->head, 2);
	return (op);
}

/* A place's union in the head at off, its names packed into the tail. */
static inline void
put_place(msg_t *m, size_t off, place_t p)
{
	size_t start = m->len;
	uint32_t bytes;

	for (int i = 0; i < 2 && p.names[i] != NULL; i++) {
		uint16_t n = (uint16_t)strlen(p.names[i]);

		memcpy(m->tail + m->len, &n, 2);
		m->len += 2;
		text(m, p.names[i]);
	}
	bytes = (uint32_t)(m->len - start);
	m->head[off] = p.kind;
	memcpy(m->head + off + 8, &p.number, 8);
	memcpy(m->head + off + 16, &bytes, 4);
	m->head[off + 20] = ERX_FILE_LINK_FOLLOW;
}

static inline msg_t
head_of(uint16_t op)
{
	msg_t m;
	uint16_t version = ERX_FILE_RECORD_VERSION;

	memset(&m, 0, sizeof(m));
	memcpy(m.head, &op, 2);
	memcpy(m.head + 2, &version, 2);
	return (m);
}

#define	OFF(op, field)	offsetof(erx_file_##op##_head_t, field)

static inline msg_t
open_msg(place_t p, uint8_t access, uint32_t flags)
{
	msg_t m = head_of(ERX_FILE_OP_OPEN);

	put_place(&m, OFF(open, place), p);
	m.head[OFF(open, access)] = access;
	memcpy(m.head + OFF(open, flags), &flags, 4);
	return (m);
}

/* A record of one open field: close, remove, read with count. */
static inline msg_t
on_open(uint16_t op, uint64_t open)
{
	msg_t m = head_of(op);

	memcpy(m.head + 8, &open, 8);
	if (op == ERX_FILE_OP_READ) {
		uint32_t count = 16;

		memcpy(m.head + OFF(read, count), &count, 4);
	}
	return (m);
}

/* A write on open of len bytes, each fill, its data the whole tail. */
static inline msg_t
write_msg(uint64_t open, uint8_t fill, uint32_t len)
{
	msg_t m = head_of(ERX_FILE_OP_WRITE);

	memcpy(m.head + OFF(write, open), &open, 8);
	memcpy(m.head + OFF(write, data), &len, 4);
	memset(m.tail, fill, len);
	m.len = len;
	return (m);
}

static inline msg_t
getattr_msg(place_t p)
{
	msg_t m = head_of(ERX_FILE_OP_GETATTR);

	put_place(&m, OFF(getattr, place), p);
	return (m);
}

static inline msg_t
mkdir_msg(place_t p, const char *name, bool hold)
{
	msg_t m = head_of(ERX_FILE_OP_MKDIR);
	uint32_t n = (uint32_t)strlen(name), mode = 0755;

	put_place(&m, OFF(mkdir, place), p);
	memcpy(m.head + OFF(mkdir, name), &n, 4);
	text(&m, name);
	memcpy(m.head + OFF(mkdir, mode), &mode, 4);
	m.head[OFF(mkdir, hold)] = hold;
	return (m);
}

static inline msg_t
rename_msg(place_t p, const char *name, place_t to, const char *to_name)
{
	msg_t m = head_of(ERX_FILE_OP_RENAME);
	uint32_t n = (uint32_t)strlen(name), tn = (uint32_t)strlen(to_name);

	put_place(&m, OFF(rename, place), p);
	memcpy(m.head + OFF(rename, name), &n, 4);
	text(&m, name);
	put_place(&m, OFF(rename, to), to);
	memcpy(m.head + OFF(rename, to_name), &tn, 4);
	text(&m, to_name);
	return (m);
}

static inline msg_t
link_msg(place_t p, place_t to, const char *name)
{
	msg_t m = head_of(ERX_FILE_OP_LINK);
	uint32_t n = (uint32_t)strlen(name);

	put_place(&m, OFF(link, place), p);
	put_place(&m, OFF(link, to), to);
	memcpy(m.head + OFF(link, name), &n, 4);
	text(&m, name);
	return (m);
}

static inline msg_t
rename_open_msg(uint64_t open, place_t to, const char *to_name)
{
	msg_t m = head_of(ERX_FILE_OP_RENAME_OPEN);
	uint32_t tn = (uint32_t)strlen(to_name);

	memcpy(m.head + OFF(rename_open, open), &open, 8);
	put_place(&m, OFF(rename_open, to), to);
	memcpy(m.head + OFF(rename_open, to_name), &tn, 4);
	text(&m, to_name);
	return (m);
}

#define	GRANT(n, ...)	((place_t){ .kind = ERX_FILE_PLACE_GRANT, .number = (n), .names = { __VA_ARGS__ } })
#define	AT(n, ...)	((place_t){ .kind = ERX_FILE_PLACE_OPEN, .number = (n), .names = { __VA_ARGS__ } })

#endif /* !FILE_SERVE_MSGS_H */

/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

#include <errno.h>
#include <stdbool.h>
#include <stdint.h>
#include <string.h>

#include "erx/abi.h"
#include "liberx/program/dirent.h"

/* A packed entry's qid path, offset, type and name length within it; the name follows at ERX_P9_DIRENT_FIXED. */
#define PACKED_PATH	5
#define PACKED_OFFSET	13
#define PACKED_TYPE	21
#define PACKED_LENGTH	22

/* A record's d_ino, d_off, d_reclen and d_type within it; the name follows at ERX_PROG_DIRENT_NAME. */
#define RECORD_INO	0
#define RECORD_OFF	8
#define RECORD_RECLEN	16
#define RECORD_TYPE	18

static uint64_t
le(const uint8_t *p, size_t n)
{
	uint64_t v = 0;

	while (n-- > 0)
		v = v << 8 | p[n];
	return (v);
}

uint32_t
erx_prog_dirent_count(size_t len)
{
	const size_t count = len / 9 * 8 + len % 9 * 8 / 9;
	const size_t least = ERX_P9_DIRENT_FIXED + ERX_NAME_MAX;

	if (count < least)
		return (0);
	return (count < ERX_PROG_DATA_SLOT_BYTES ? (uint32_t)count : ERX_PROG_DATA_SLOT_BYTES);
}

/* Whether name, of len bytes, is a name a directory may hold: 1 to NAME_MAX bytes, no NUL and no '/'. */
static bool
name_valid(const uint8_t *name, size_t len)
{
	return (len >= 1 && len <= ERX_NAME_MAX && memchr(name, '\0', len) == NULL &&
	    memchr(name, '/', len) == NULL);
}

ssize_t
erx_prog_dirents(const uint8_t *in, size_t in_len, void *out, size_t out_len)
{
	uint8_t *const records = out;
	size_t at = 0, written = 0;

	while (at < in_len) {
		const uint8_t *const e = in + at;
		uint64_t ino, off;
		uint16_t reclen;
		size_t len, rec;

		if (in_len - at < ERX_P9_DIRENT_FIXED)
			return (-EIO);
		len = (size_t)le(e + PACKED_LENGTH, 2);
		if (len > in_len - at - ERX_P9_DIRENT_FIXED || !name_valid(e + ERX_P9_DIRENT_FIXED, len))
			return (-EIO);
		off = le(e + PACKED_OFFSET, 8);
		if (off > INT64_MAX)
			return (-EIO);
		rec = (ERX_PROG_DIRENT_NAME + len + 1 + 7) & ~(size_t)7;
		if (rec > out_len - written)
			return (-EIO);
		ino = le(e + PACKED_PATH, 8);
		reclen = (uint16_t)rec;
		memset(records + written, 0, rec);
		memcpy(records + written + RECORD_INO, &ino, sizeof(ino));
		memcpy(records + written + RECORD_OFF, &off, sizeof(off));
		memcpy(records + written + RECORD_RECLEN, &reclen, sizeof(reclen));
		records[written + RECORD_TYPE] = e[PACKED_TYPE];
		memcpy(records + written + ERX_PROG_DIRENT_NAME, e + ERX_P9_DIRENT_FIXED, len);
		at += ERX_P9_DIRENT_FIXED + len;
		written += rec;
	}
	return ((ssize_t)written);
}

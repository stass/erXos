/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * liberx's conversion of a listing page (liberx/program/dirent.c) over
 * hostile pages.  An input is two bytes, the output buffer's length in
 * bytes, little-endian, then the page.  Every record written must lie in the
 * buffer, be a multiple of 8 bytes, hold a NUL-terminated name of 1 to
 * NAME_MAX bytes with no '/' and an offset of at most OFF_MAX, and the
 * records must sum to the count answered; the sanitizers catch a read
 * outside the page.
 */

#include <stddef.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#include "liberx/program/dirent.h"

int LLVMFuzzerTestOneInput(const uint8_t *, size_t);

int
LLVMFuzzerTestOneInput(const uint8_t *data, size_t size)
{
	uint8_t *page, *out;
	size_t out_len, at;
	ssize_t written;

	if (size < 2)
		return (0);
	out_len = (size_t)data[0] | (size_t)data[1] << 8;
	/* Each in a buffer of exactly its size, so a byte past either is the sanitizer's. */
	page = malloc(size - 2);
	out = malloc(out_len);
	if (page == NULL || out == NULL)
		abort();
	memcpy(page, data + 2, size - 2);
	written = erx_prog_dirents(page, size - 2, out, out_len);
	if (written > (ssize_t)out_len)
		abort();
	for (at = 0; written > 0 && at < (size_t)written;) {
		uint16_t reclen;
		int64_t off;
		size_t name;

		memcpy(&off, out + at + 8, 8);
		memcpy(&reclen, out + at + 16, 2);
		if (reclen % 8 != 0 || reclen <= ERX_PROG_DIRENT_NAME || reclen > (size_t)written - at || off < 0)
			abort();
		name = strnlen((const char *)out + at + ERX_PROG_DIRENT_NAME, reclen - ERX_PROG_DIRENT_NAME);
		if (name == 0 || name == reclen - ERX_PROG_DIRENT_NAME || name > 255 ||
		    memchr(out + at + ERX_PROG_DIRENT_NAME, '/', name) != NULL)
			abort();
		at += reclen;
	}
	if (written > 0 && at != (size_t)written)
		abort();
	free(page);
	free(out);
	return (0);
}

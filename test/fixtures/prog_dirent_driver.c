/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * test/host/prog_dirent_test.rb's driver of liberx/program/dirent.c: argv[1]
 * is the output buffer's length, argv[2] the page in hex.  Prints the count
 * erx_prog_dirents answers, then each record as "ino off reclen type name";
 * an argv[2] of "count" prints erx_prog_dirent_count of the length instead.
 */

#include <inttypes.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "liberx/program/dirent.h"

int
main(int argc, char **argv)
{
	uint8_t page[65536], *out;
	size_t out_len, len = 0, at;
	unsigned int byte;
	ssize_t written;

	if (argc != 3)
		return (2);
	out_len = strtoul(argv[1], NULL, 10);
	while (argv[2][2 * len] != '\0' && sscanf(argv[2] + 2 * len, "%2x", &byte) == 1)
		page[len++] = (uint8_t)byte;
	if ((out = malloc(out_len + 1)) == NULL)
		return (2);
	if (strcmp(argv[2], "count") == 0) {
		printf("%" PRIu32 "\n", erx_prog_dirent_count(out_len));
		free(out);
		return (0);
	}
	written = erx_prog_dirents(page, len, out, out_len);
	printf("%zd\n", written);
	for (at = 0; written > 0 && at < (size_t)written;) {
		uint64_t ino;
		int64_t off;
		uint16_t reclen;

		memcpy(&ino, out + at, 8);
		memcpy(&off, out + at + 8, 8);
		memcpy(&reclen, out + at + 16, 2);
		printf("%" PRIu64 " %" PRId64 " %u %u %s\n", ino, off, reclen, out[at + 18],
		    (const char *)out + at + ERX_PROG_DIRENT_NAME);
		at += reclen;
	}
	free(out);
	return (0);
}

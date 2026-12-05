/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * A directory listing's conversion (docs/design-programs.md, "Listing a
 * directory"): the handler's page of 9P2000.L's packed entries, untrusted,
 * into the records getdents64 answers, musl's struct dirent, whose layout is
 * Linux's linux_dirent64: d_ino, d_off, d_reclen, d_type and the name with
 * its NUL, each record a multiple of 8 bytes.  Pure, so it builds for the
 * host, where its tests and fuzz target run.
 */

#ifndef LIBERX_PROGRAM_DIRENT_H
#define LIBERX_PROGRAM_DIRENT_H

#include <stddef.h>
#include <stdint.h>
#include <sys/types.h>

/* The bytes of a record before its name: d_ino, d_off, d_reclen and d_type. */
#define ERX_PROG_DIRENT_NAME	19

/*
 * The Count a getdents64 of len bytes asks the handler for: eight ninths of
 * len, since a record takes at most 3 bytes more than the packed entry of at
 * least 24 bytes it comes from, so every entry of the page fits, and at most
 * a data slot; or 0 when that is below one packed entry of a 255-byte name,
 * which the handler refuses.
 */
uint32_t	erx_prog_dirent_count(size_t len);

/*
 * Converts the in_len bytes of packed entries at in into records at out, of
 * out_len bytes: the bytes written, or -EIO for a page that is not whole
 * entries, an entry whose name is empty, longer than NAME_MAX or holds a NUL
 * or a '/', an offset past OFF_MAX, or records that do not fit.
 */
ssize_t		erx_prog_dirents(const uint8_t *in, size_t in_len, void *out, size_t out_len);

#endif /* !LIBERX_PROGRAM_DIRENT_H */

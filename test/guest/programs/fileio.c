/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The programs suite's program that writes a file and reads it back through
 * its handler (tools/lib/erx/programs.rb; liberx/program/file.h): musl's
 * open, write, read and close reach liberx's file client through the
 * descriptor seam, each a request on the program's channel, and the bytes
 * move through the data area.  argv[1] names the file, which the program's
 * namespace must let it create.  It writes a short text, then a block of
 * three data slots and a part, so the write and the read back each go in
 * parts; reads both back in order through a second open, finds the end of
 * the file, checks that a dup shares the open's offset, and that musl's
 * fdopen "a" fails with EINVAL on an open whose O_APPEND it cannot set, since
 * an open fixes a file's O_APPEND, but takes an open made with it.  Last it
 * reads the file as a game reads its data file: fstat for the size and the
 * type, lseek to the end and back, a read at a seek's offset, a pread in
 * two parts that leaves the offset, and a pread at the end that reads
 * nothing; fstat reports a data slot's bytes as the file's st_blksize.
 * With two arguments, FROM and TO, it instead copies COPY_BYTES of FROM
 * to TO through stdio in parts of COPY_PART, as a program that reads and
 * writes a file in small parts does: musl's streams buffer st_blksize
 * bytes, so each request moves a whole slot.  It ends with 0, or with a
 * code of its own for the first step that does not agree.
 */

#include <errno.h>
#include <fcntl.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

int	main(int, char **);

static const char text[] = "hello, file\n";

/* The file is the text without its NUL, then the block. */
#define TEXT_LEN	(sizeof(text) - 1)
/* A data slot's bytes: a read of more goes in parts, counted from its start. */
#define SLOT	65536
/* Three slots and a part of one. */
#define BLOCK	(3 * SLOT + 1000)
/* The stdio copy's length, twelve slots, which with its source fits the
 * session's 2 MiB /tmp, and the part each fread and fwrite moves. */
#define COPY_BYTES	(12 * SLOT)
#define COPY_PART	4096
/* Where in the block the last read and the pread start; both stay within it. */
#define READ_AT		70000
#define PREAD_AT	120000
_Static_assert(READ_AT + 1000 <= BLOCK && PREAD_AT + SLOT + 3 <= BLOCK,
    "the reads stay within the block");

static uint8_t block[BLOCK];
static uint8_t back[BLOCK];

/* The byte at offset of the block: never the same for neighbours within a slot. */
static uint8_t
pattern(size_t offset)
{
	return ((uint8_t)(offset * 7 + offset / 251));
}

/* Reads exactly len bytes into buf, as many reads as it takes: whether all came. */
static int
read_all(int fd, uint8_t *buf, size_t len)
{
	size_t total = 0;

	while (total < len) {
		const ssize_t got = read(fd, buf + total, len - total);

		if (got <= 0)
			return (0);
		total += (size_t)got;
	}
	return (1);
}

/* Copies COPY_BYTES of from to to in parts of COPY_PART through stdio: 0, or its code. */
static int
stdio_copy(const char *from, const char *to)
{
	FILE *in = fopen(from, "r"), *out = fopen(to, "w");
	int status = 0;

	if (in == NULL || out == NULL)
		status = 30;
	for (size_t at = 0; status == 0 && at < COPY_BYTES; at += COPY_PART) {
		if (fread(back, 1, COPY_PART, in) != COPY_PART)
			status = 31;
		else if (fwrite(back, 1, COPY_PART, out) != COPY_PART)
			status = 32;
	}
	if (in != NULL && fclose(in) != 0 && status == 0)
		status = 33;
	if (out != NULL && fclose(out) != 0 && status == 0)
		status = 34;
	return (status);
}

int
main(int argc, char **argv)
{
	char small[sizeof(text)];
	struct stat st;
	FILE *stream;
	const off_t size = (off_t)(TEXT_LEN + BLOCK);
	int fd, copy;

	if (argc == 3)
		return (stdio_copy(argv[1], argv[2]));
	if (argc != 2)
		return (1);
	for (size_t at = 0; at < BLOCK; at++)
		block[at] = pattern(at);

	fd = open(argv[1], O_WRONLY | O_CREAT | O_TRUNC, 0644);
	if (fd < 0)
		return (2);
	if (write(fd, text, sizeof(text) - 1) != (ssize_t)(sizeof(text) - 1))
		return (3);
	if (write(fd, block, BLOCK) != BLOCK)
		return (4);
	if (close(fd) != 0)
		return (5);

	fd = open(argv[1], O_RDONLY);
	if (fd < 0)
		return (6);
	memset(small, 0, sizeof(small));
	if (read(fd, small, sizeof(text) - 1) != (ssize_t)(sizeof(text) - 1) || memcmp(small, text, sizeof(text) - 1) != 0)
		return (7);
	/* A dup names the same open, so it reads on from the same offset. */
	copy = dup(fd);
	if (copy < 0)
		return (8);
	if (!read_all(copy, back, BLOCK) || memcmp(back, block, BLOCK) != 0)
		return (9);
	if (read(fd, small, 1) != 0)
		return (10);
	if (close(copy) != 0 || close(fd) != 0)
		return (11);
	/* Both closed: the descriptor is gone. */
	if (read(fd, small, 1) != -1 || errno != EBADF)
		return (12);

	if (open(argv[1], O_WRONLY | O_CREAT | O_EXCL, 0644) != -1 || errno != EEXIST)
		return (13);

	/* The stream would write at the open's offset, not at the end: refused, and fd stays. */
	fd = open(argv[1], O_WRONLY);
	if (fd < 0)
		return (14);
	if (fdopen(fd, "a") != NULL || errno != EINVAL)
		return (15);
	if (close(fd) != 0)
		return (16);
	fd = open(argv[1], O_WRONLY | O_APPEND);
	if (fd < 0)
		return (17);
	stream = fdopen(fd, "a");
	if (stream == NULL || fclose(stream) != 0)
		return (18);

	/* The file whole, as a game reads its data file. */
	fd = open(argv[1], O_RDONLY);
	if (fd < 0)
		return (19);
	if (fstat(fd, &st) != 0 || !S_ISREG(st.st_mode) || st.st_size != size)
		return (20);
	if (st.st_blksize != SLOT)
		return (28);
	if (lseek(fd, 0, SEEK_END) != size)
		return (21);
	if (lseek(fd, (off_t)(TEXT_LEN + READ_AT), SEEK_SET) != (off_t)(TEXT_LEN + READ_AT))
		return (22);
	if (!read_all(fd, back, 1000) || memcmp(back, block + READ_AT, 1000) != 0)
		return (23);
	/* Two parts, a whole slot and 3 bytes. */
	if (pread(fd, back, SLOT + 3, (off_t)(TEXT_LEN + PREAD_AT)) != SLOT + 3 ||
	    memcmp(back, block + PREAD_AT, SLOT + 3) != 0)
		return (24);
	/* The pread left the offset where the read put it. */
	if (lseek(fd, 0, SEEK_CUR) != (off_t)(TEXT_LEN + READ_AT + 1000))
		return (25);
	if (pread(fd, back, 4, size) != 0)
		return (26);
	if (close(fd) != 0)
		return (27);
	return (0);
}

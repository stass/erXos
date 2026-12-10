/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The programs suite's program that maps a file (tools/lib/erx/programs.rb;
 * docs/design-programs.md, "Shared libraries and mappings of files").
 * argv[1] names a directory the program's namespace lets it create a file in.
 * It writes a time zone file
 * there, a TZif file of one type, "ERX" an hour east of UTC, and has musl read
 * it as TZ: musl reads a zone through __map_file, which maps it privately,
 * so tzset gives the file's zone, where a file musl cannot map gives UTC;
 * the zone is east of UTC and has no footer, so musl reads its offset from
 * the type, signed.  First the program maps the file as __map_file does,
 * so a refused map shows as its own code, 100 or 150 plus the errno.
 * It then maps the file itself: a private read-only map holds the bytes the
 * file had at the map after the file changes, a private read-write map takes
 * stores the file never sees, MAP_SHARED of the file is ENODEV, and
 * PROT_EXEC, in an mmap of the file, which is no executable, or in an
 * mprotect of its copy, is ENOTSUP.  It ends with 0, or with a code of its
 * own for the first step that does not agree.
 */

#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

int	main(int, char **);

/*
 * A version 2 TZif file of one type and no transitions: its version 1 header
 * and data, then the version 2 header and data musl reads.  The type is an
 * offset of 3600 seconds, no daylight saving, abbreviation "ERX".
 */
#define ZONE_HEADER(v)	'T', 'Z', 'i', 'f', (v), 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, \
	0, 0, 0, 0,  0, 0, 0, 0,  0, 0, 0, 0,  0, 0, 0, 0,  0, 0, 0, 1,  0, 0, 0, 4
#define ZONE_DATA	0, 0, 0x0e, 0x10, 0, 0, 'E', 'R', 'X', 0

static const uint8_t zone[] = { ZONE_HEADER('2'), ZONE_DATA, ZONE_HEADER('2'), ZONE_DATA };

/* Writes the zone file at path: 0, or -1. */
static int
zone_write(const char *path)
{
	const int fd = open(path, O_WRONLY | O_CREAT | O_TRUNC, 0644);
	ssize_t wrote;

	if (fd < 0)
		return (-1);
	wrote = write(fd, zone, sizeof(zone));
	return (close(fd) == 0 && wrote == (ssize_t)sizeof(zone) ? 0 : -1);
}

/* Whether mmap of fd with prot and flags fails with the errno expected. */
static int
map_refused(int fd, int prot, int flags, int expected)
{
	errno = 0;
	return (mmap(NULL, sizeof(zone), prot, flags, fd, 0) == MAP_FAILED && errno == expected);
}

int
main(int argc, char **argv)
{
	char path[256];
	uint8_t back[sizeof(zone)];
	uint8_t *ro, *rw;
	int fd;

	if (argc != 2 || snprintf(path, sizeof(path), "%s/zone", argv[1]) >= (int)sizeof(path))
		return (1);
	if (zone_write(path) != 0)
		return (2);
	/* As __map_file maps: 100 plus the open's errno, 150 plus the map's. */
	{
		struct stat st;
		void *map;
		const int zfd = open(path, O_RDONLY | O_CLOEXEC | O_NONBLOCK);

		if (zfd < 0)
			return (100 + errno);
		if (fstat(zfd, &st) != 0 || st.st_size != (off_t)sizeof(zone))
			return (13);
		if ((map = mmap(NULL, (size_t)st.st_size, PROT_READ, MAP_PRIVATE, zfd, 0)) == MAP_FAILED)
			return (150 + errno);
		if (memcmp(map, zone, sizeof(zone)) != 0 || munmap(map, sizeof(zone)) != 0 || close(zfd) != 0)
			return (14);
	}
	/* musl's time zone, read through __map_file. */
	if (setenv("TZ", path, 1) != 0)
		return (3);
	tzset();
	if (strcmp(tzname[0], "ERX") != 0 || timezone != -3600)
		return (strcmp(tzname[0], "UTC") == 0 ? 4 : 15);
	if ((fd = open(path, O_RDWR)) < 0)
		return (5);
	/* A private map holds the file as of the map. */
	ro = mmap(NULL, sizeof(zone), PROT_READ, MAP_PRIVATE, fd, 0);
	rw = mmap(NULL, sizeof(zone), PROT_READ | PROT_WRITE, MAP_PRIVATE, fd, 0);
	if (ro == MAP_FAILED || rw == MAP_FAILED || memcmp(ro, zone, sizeof(zone)) != 0 ||
	    memcmp(rw, zone, sizeof(zone)) != 0)
		return (6);
	if (pwrite(fd, "XXXX", 4, 0) != 4 || memcmp(ro, zone, sizeof(zone)) != 0)
		return (7);
	memcpy(rw + 4, "YY", 2);
	if (pread(fd, back, sizeof(back), 0) != (ssize_t)sizeof(back) || memcmp(back, "XXXX", 4) != 0 ||
	    memcmp(back + 4, zone + 4, sizeof(zone) - 4) != 0)
		return (8);
	/* MAP_SHARED of a file is ENODEV, whatever its protection. */
	if (!map_refused(fd, PROT_READ, MAP_SHARED, ENODEV) ||
	    !map_refused(fd, PROT_READ | PROT_WRITE, MAP_SHARED, ENODEV))
		return (9);
	/* PROT_EXEC of a file that is no executable, and of its copy, is ENOTSUP. */
	if (!map_refused(fd, PROT_READ | PROT_EXEC, MAP_PRIVATE, ENOTSUP))
		return (10);
	errno = 0;
	if (mprotect(ro, sizeof(zone), PROT_READ | PROT_EXEC) != -1 || errno != ENOTSUP)
		return (11);
	if (munmap(ro, sizeof(zone)) != 0 || munmap(rw, sizeof(zone)) != 0 || close(fd) != 0)
		return (12);
	return (0);
}

/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The programs suite's program of directory listings (tools/lib/erx/programs.rb;
 * docs/design-programs.md, "Listing a directory"): musl's opendir, readdir,
 * telldir, seekdir and rewinddir page through getdents64 and lseek, each
 * page one readdir request at the description's position.  argv[1] names a
 * directory holding the files a and b, the directory sub and the mount point
 * m of the program's table, which hides the server's m; argv[2] names a
 * directory of the empty root whose one name below it is argv[3].  Step 1
 * lists argv[1]: a, b and sub once each, of their kinds, and m once, a
 * directory at an offset of 2^62 or more whose d_ino, the inode a stat of the
 * mount point gives, is not 0; step 2 seeks back to the second
 * entry's position and reads it again; step 3 lists it again after
 * rewinddir, the same count; step 4 opens argv[2], whose entries (step 5)
 * are all directories, the names leading to the mount points below it, the
 * session's /dev among them, and (step 6) hold argv[3] once.  Step 7 lists
 * argv[4], a directory of the release, which holds the regular file argv[5]
 * once, and step 8 lists it again: every entry's d_ino is its own and not 0,
 * and argv[5]'s is the st_ino a stat of it gives.  Step 9, between steps 3
 * and 4, opens argv[1]'s a and stats its sub from argv[1]'s open, as openat
 * and fstatat do.  Run with argv[1] alone, a directory of /tmp holding a, b
 * and sub and no mount point below it, it takes steps 1 to 3 and 9 without
 * m, step 11, a stat of "../../bin" from its open, the release's /bin,
 * which the core resends to its handler with the open as its base, a
 * directory (step 12), step 13, a stat of "../.." from its open, the
 * empty root, which the core resends too, a directory, and step 10, an
 * fchdir to it and a stat of b from there: the session's file core answers
 * every call but those of steps 11 and 13, so its handler takes two
 * requests.  It ends
 * with 0, or with the number of the first step that does not agree.
 */

#define _DEFAULT_SOURCE

#include <sys/stat.h>

#include <dirent.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdint.h>
#include <string.h>
#include <unistd.h>

int main(int, char **);

/* Whether a path from dir's open reaches its file a, whose one byte is "a", and its directory sub. */
static int
paths_from(DIR *dir)
{
	struct stat st;
	char byte;
	int fd;

	if ((fd = openat(dirfd(dir), "a", O_RDONLY)) < 0)
		return (0);
	if (read(fd, &byte, 1) != 1 || byte != 'a') {
		(void)close(fd);
		return (0);
	}
	(void)close(fd);
	return (fstatat(dirfd(dir), "sub", &st, 0) == 0 && S_ISDIR(st.st_mode));
}

/*
 * Whether the directory path lists every entry with a d_ino of its own, not 0,
 * and name with the st_ino a stat of it gives; a listing of more than
 * INODES_MAX entries does not agree.
 */
static int
inodes_agree(const char *path, const char *name)
{
	enum { INODES_MAX = 1024 };
	static ino_t seen[INODES_MAX];
	char file[256];
	struct stat st;
	struct dirent *e;
	int count = 0, distinct = 1, named = 0;
	DIR *dir;

	if (snprintf(file, sizeof(file), "%s/%s", path, name) >= (int)sizeof(file) ||
	    stat(file, &st) != 0 || (dir = opendir(path)) == NULL)
		return (0);
	while (distinct && (e = readdir(dir)) != NULL) {
		distinct = count < INODES_MAX && e->d_ino != 0;
		for (int i = 0; distinct && i < count; i++)
			distinct = seen[i] != e->d_ino;
		if (distinct)
			seen[count++] = e->d_ino;
		if (strcmp(e->d_name, name) == 0)
			named = e->d_ino == st.st_ino;
	}
	(void)closedir(dir);
	return (distinct && named);
}

/* The entries of dir from its position on, each name's count added to seen[] by its index in names[]. */
static int
listed(DIR *dir, const char *const *names, const unsigned char *types, int *seen, int count, int *mount_offset_ok)
{
	struct dirent *e;
	int entries = 0, i;

	while ((e = readdir(dir)) != NULL) {
		entries++;
		for (i = 0; i < count; i++) {
			if (strcmp(e->d_name, names[i]) != 0)
				continue;
			if (e->d_type == types[i])
				seen[i]++;
			if (mount_offset_ok != NULL && strcmp(names[i], "m") == 0)
				*mount_offset_ok = (uint64_t)e->d_off >= (UINT64_C(1) << 62) && e->d_ino != 0;
		}
	}
	return (entries);
}

int
main(int argc, char **argv)
{
	static const char *const names[] = { "a", "b", "sub", "m" };
	static const unsigned char types[] = { DT_REG, DT_REG, DT_DIR, DT_DIR };
	int seen[4] = { 0 }, root_seen[1] = { 0 }, release_seen[1] = { 0 }, mount_ok = 0, entries, again, i;
	const char *root_names[1], *release_names[1];
	static const unsigned char root_types[] = { DT_DIR };
	static const unsigned char release_types[] = { DT_REG };
	struct dirent *e;
	struct stat st;
	char second[256];
	long at;
	DIR *dir;

	if ((argc != 6 && argc != 2) || (dir = opendir(argv[1])) == NULL)
		return (1);
	entries = listed(dir, names, types, seen, 4, &mount_ok);
	for (i = 0; i < 4; i++) {
		if (seen[i] != (argc == 6 || i < 3 ? 1 : 0))
			return (1);
	}
	if (argc == 6 && !mount_ok)
		return (1);
	rewinddir(dir);
	if (readdir(dir) == NULL || (at = telldir(dir)) < 0 || (e = readdir(dir)) == NULL)
		return (2);
	(void)snprintf(second, sizeof(second), "%s", e->d_name);
	(void)readdir(dir);
	seekdir(dir, at);
	if ((e = readdir(dir)) == NULL || strcmp(e->d_name, second) != 0)
		return (2);
	rewinddir(dir);
	memset(seen, 0, sizeof(seen));
	again = listed(dir, names, types, seen, 4, NULL);
	if (again != entries)
		return (3);
	if (!paths_from(dir))
		return (9);
	if (argc == 2 && fstatat(dirfd(dir), "../../bin", &st, 0) != 0)
		return (11);
	if (argc == 2 && !S_ISDIR(st.st_mode))
		return (12);
	if (argc == 2 && (fstatat(dirfd(dir), "../..", &st, 0) != 0 || !S_ISDIR(st.st_mode)))
		return (13);
	if (argc == 2)
		return (fchdir(dirfd(dir)) == 0 && stat("b", &st) == 0 && S_ISREG(st.st_mode) ? 0 : 10);
	(void)closedir(dir);
	root_names[0] = argv[3];
	if ((dir = opendir(argv[2])) == NULL)
		return (4);
	while ((e = readdir(dir)) != NULL) {
		if (e->d_type != DT_DIR)
			return (5);
	}
	rewinddir(dir);
	if (listed(dir, root_names, root_types, root_seen, 1, NULL) < 1 || root_seen[0] != 1)
		return (6);
	(void)closedir(dir);
	release_names[0] = argv[5];
	if ((dir = opendir(argv[4])) == NULL ||
	    listed(dir, release_names, release_types, release_seen, 1, NULL) < 1 || release_seen[0] != 1)
		return (7);
	(void)closedir(dir);
	if (!inodes_agree(argv[4], argv[5]))
		return (8);
	return (0);
}

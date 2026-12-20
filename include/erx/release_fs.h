/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

#ifndef ERX_RELEASE_FS_H
#define ERX_RELEASE_FS_H

#include <stdatomic.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "erx/abi.h"
#include "erx/release.h"

/*
 * The release file system's pure core (design-runtime.md, Files): a view of a
 * sorted list of paths, each a file or an empty directory. `d` is a directory
 * exactly when it is an empty directory's path or some path starts `d/`, and
 * the top always is. The table must be sorted by bytes and hold no path that
 * is a prefix of another at a `/`, which erx_pack_open has checked of the
 * index it is built from, so an empty directory has nothing under it.
 */

typedef struct erx_release_fs_file {
	const uint8_t	*path;		/* with no leading `/` */
	size_t		 length;
	uint64_t	 size;
	uint64_t	 offset;	/* from the release's first byte */
	bool		 directory;	/* an empty directory: size 0 */
	bool		 program;	/* a program entry, which runs: mode 0555 */
} erx_release_fs_file_t;

/*
 * The most entries a table holds: every inode erx_release_fs_inode answers
 * fits st_ino's 32 bits in prim_file's file information.
 */
#define ERX_RELEASE_FS_FILES_MAX	(UINT32_MAX / (ERX_NS_NAMES_MAX + 1))

/*
 * A runtime's table, and beside it a flag per file, set once the file has
 * passed erx_release_check (design-runtime.md, Files). Every reader of the
 * release's bytes in the runtime reads the same flags: prim_file's NIF and
 * the session's file core, which never checks a file itself but answers a
 * step that meets an unchecked one short, for its file thread to check. A
 * flag only ever goes from clear to set and guards no data, since the bytes
 * never change, so two first opens racing hash twice and nothing worse.
 */
typedef struct erx_release_fs {
	const erx_release_fs_file_t *files;
	uint32_t	 count;
	atomic_uchar	*checked;
} erx_release_fs_t;

/* Whether file, an index below count, has passed its check; and its flag set once it has. */
static inline bool
erx_release_fs_checked(const erx_release_fs_t *fs, uint32_t file)
{
	return (atomic_load_explicit(&fs->checked[file], memory_order_relaxed) != 0);
}

static inline void
erx_release_fs_check_passed(const erx_release_fs_t *fs, uint32_t file)
{
	atomic_store_explicit(&fs->checked[file], 1, memory_order_relaxed);
}

/*
 * A file's or a directory's attributes, the one source of them for every
 * reader (prim_file's NIF, the session's file core): mode with its type's
 * bits, S_IFREG | 0444 for a file, 0555 for a program entry, S_IFDIR | 0555
 * for a directory; a file's size, 0 for a directory; and inode, as
 * erx_release_fs_inode answered it. An archive records no owner, group or
 * time, and every entry has one link.
 */
typedef struct erx_release_fs_attr {
	uint32_t	 mode;
	uint32_t	 inode;
	uint64_t	 size;
} erx_release_fs_attr_t;

/* The attributes of file, an entry of a table, or of a directory, NULL, whose inode is inode. */
erx_release_fs_attr_t erx_release_fs_attr(const erx_release_fs_file_t *, uint32_t inode);

typedef enum erx_release_fs_kind {
	ERX_RELEASE_FS_FILE,
	ERX_RELEASE_FS_DIRECTORY,
	ERX_RELEASE_FS_MISSING,
	ERX_RELEASE_FS_NOT_DIRECTORY	/* a file used as a directory */
} erx_release_fs_kind_t;

/*
 * A name list as the release's NIFs take it (design-files.md, Erlang clients):
 * the names joined by `/`, with no leading `/` and no NUL, the top being the
 * empty list. Any process can hand the NIFs any list, so each name passes
 * erx_release_fs_add_name before the core below sees the list.
 */
typedef struct erx_release_fs_names {
	uint32_t	 count;
	size_t		 length;
	uint8_t		 bytes[ERX_PATH_MAX];
} erx_release_fs_names_t;

/*
 * Where a table is read from: entry answers as erx_release_entry does, the
 * index-th entry or ERX_ERANGE past the last, and resize and dispose allocate as
 * realloc and free do (realloc and free in ERTS's start).
 */
typedef struct erx_release_fs_source {
	int	(*entry)(uint64_t, erx_release_entry_t *);
	void	*(*resize)(void *, size_t);
	void	(*dispose)(void *);
} erx_release_fs_source_t;

/*
 * Builds the table from the source's entries, reading each entry once
 * (design-runtime.md, Files). Unlike the rest of this core it performs the
 * source's effects, a call of entry per entry and the allocations. The files
 * go into one array and their paths into another, each doubled as it fills,
 * and every file points into the paths once the last entry is read. The table
 * stays allocated for the caller's life. Returns 0, ERX_ENOMEM when an array
 * cannot grow, ERX_ELIMIT past ERX_RELEASE_FS_FILES_MAX entries, or the
 * source's own refusal of an entry, which is never taken for the table's
 * end; on a failure everything is disposed of and *fs is unchanged.
 */
int		erx_release_fs_build(erx_release_fs_t *,
		    const erx_release_fs_source_t *);
/*
 * Adds a name to the list, or refuses it and leaves the list as it was: the
 * ERX_NS_NAMES_MAX + 1st name, a name that is not 1 to ERX_NAME_MAX bytes of
 * UTF-8, `.` or `..`, or holds `/` or NUL, and a name the list's ERX_PATH_MAX
 * bytes cannot hold, which no place's names fill.
 */
bool		erx_release_fs_add_name(erx_release_fs_names_t *, const uint8_t *,
		    size_t);
/*
 * Walks the names from the top, as erx_path's walk callback answers
 * (design-files.md, Resolving a path): returns how many leading names are
 * directories, and sets *stop to the kind of the name after them, FILE or
 * MISSING, or to DIRECTORY when every name is one.
 */
uint32_t	erx_release_fs_walk(const erx_release_fs_t *,
		    const erx_release_fs_names_t *, erx_release_fs_kind_t *);
/*
 * names joined as a name list holds them; *file is set for
 * ERX_RELEASE_FS_FILE, and only a file's entry is one: an empty
 * directory's is ERX_RELEASE_FS_DIRECTORY. For a directory *file is the
 * first entry at or below it, whose path begins with the directory's
 * names, so a listing finds those names in the table; 0 for the root,
 * whose names are empty.
 */
erx_release_fs_kind_t erx_release_fs_lookup(const erx_release_fs_t *,
	    const uint8_t *, size_t, uint32_t *);
/*
 * The inode of `names`, a file or a directory lookup has found
 * (design-runtime.md, Files): from the first entry at or below it, its own
 * for a file or an empty directory, and its depth, the number of its names,
 * as first * (ERX_NS_NAMES_MAX + 1) + depth + 1. Two paths with the same first
 * entry both lead to that entry's path, so their depths differ: every file
 * and directory has an inode of its own, never 0, the same for every build
 * of the same index.
 */
uint32_t	erx_release_fs_inode(const erx_release_fs_t *, const uint8_t *,
	    size_t);
/*
 * Whether path, length bytes of any value, is exactly the path of a program
 * entry, compared byte for byte with nothing resolved: `.`, `..`, a doubled or
 * trailing `/` and a leading `/` match nothing. On a match *index is the
 * entry's index, the release's own as erx_release_entry and erx_image_map
 * number it, since the build reads entry i into file i. It reads only the
 * table, so a program's start finds its image with no request
 * (design-programs.md, "The cost of a program").
 */
bool		erx_release_fs_program(const erx_release_fs_t *, const uint8_t *,
		    size_t, uint32_t *);
/* Where a listing of the directory `names` starts. */
uint32_t	erx_release_fs_list_start(const erx_release_fs_t *, const uint8_t *,
	    size_t);
/*
 * The directory's next name, each once, in the index's order; false at the end.
 * The cursor starts from erx_release_fs_list_start, each call repeats the same
 * names, and the name returned points into the table.
 */
bool		erx_release_fs_list_next(const erx_release_fs_t *, const uint8_t *,
	    size_t, uint32_t *, const uint8_t **, size_t *);

#endif /* ERX_RELEASE_FS_H */

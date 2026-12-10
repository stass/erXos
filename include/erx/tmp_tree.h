/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

#ifndef ERX_TMP_TREE_H
#define ERX_TMP_TREE_H

/*
 * /tmp's tree in C (docs/design-file-requests.md, "Trees"; the data model,
 * charges and work per step of docs/design-tmp.md): a memory tree the
 * file core holds, with erlang/apps/erx_files/src/erx_ramfs_core.erl, the
 * same tree in Erlang, as its oracle.  erx_tmp_step takes one request,
 * decides it whole and answers it, or answers short and changes nothing.
 *
 * The tree makes no kernel call, reads no global state and allocates
 * nothing: its memory is pages of the core's one reserve
 * (include/erx/file_reserve.h), which the caller passes to every step.  A
 * step that needs more pages than the reserve holds answers
 * ERX_TMP_SHORT with the count; its caller gives the reserve that many
 * pages outside the lock and runs the step again.  Its memory is laid
 * out as docs/design-tmp.md, "The tree's memory", gives: a file's chunk
 * and a link text longer than ERX_TMP_CELL are a page each, charged
 * ERX_TMP_PAGE; a node, a directory entry and a shorter link text are a
 * cell each, charged ERX_TMP_CELL; chunk and open records are index
 * cells, charged nothing.  The cells come from the tree's own two cell
 * sets.  Whole pages a step frees go back to the reserve, and what lies
 * past its keep is the caller's to take out with erx_file_reserve_spare.
 *
 * An open's handle is the stamp of the step that made it and names one
 * open record, so a handle is answered once: after its clunk a read or a
 * write through it answers EBADF and a second clunk changes nothing.
 *
 * Every argument is untrusted: names, link texts, offsets, counts, modes
 * and the inode numbers and handles a request names are checked as the
 * oracle checks them, and a refused request changes nothing.  Errors are
 * <errno.h> values, the ones the oracle's file:posix() atoms name.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "erx/file_reserve.h"

/* The size of a page of the reserve, and of a file's chunk. */
#define ERX_TMP_PAGE		ERX_FILE_RESERVE_PAGE
/* Linux's NAME_MAX, PATH_MAX less its NUL, and tmpfs's largest file. */
#define ERX_TMP_NAME_MAX	255u
#define ERX_TMP_LINK_MAX	4095u
#define ERX_TMP_SIZE_MAX	INT64_MAX
/* The most one read returns, and one write takes: the protocol's bound.
 * A longer read is cut there; a longer write is EINVAL. */
#define ERX_TMP_READ_MAX	65536u
#define ERX_TMP_WRITE_MAX	65536u

/*
 * The cell a node, a directory entry or a link text of up to this many
 * bytes takes, and its charge (docs/design-tmp.md, "Charges").
 */
#define ERX_TMP_CELL		384u
/* The keep of a reserve that serves the tree: the most one step takes,
 * the 17 chunks of a 64 KiB write that starts inside a page and one page
 * of their index cells (docs/design-file-requests.md, "The file core"). */
#define ERX_TMP_KEEP		18u

typedef struct erx_tmp_tree erx_tmp_tree_t;

enum erx_tmp_kind {
	ERX_TMP_FILE = 1,
	ERX_TMP_DIRECTORY,
	ERX_TMP_SYMLINK
};

/* A handle's access; a hold's handle has none. */
enum erx_tmp_access {
	ERX_TMP_NONE = 0,
	ERX_TMP_READ = 1,
	ERX_TMP_WRITE = 2,
	ERX_TMP_READ_WRITE = 3
};

/* An open's options. */
#define ERX_TMP_O_TRUNC		0x1u
#define ERX_TMP_O_APPEND	0x2u
#define ERX_TMP_O_EXCL		0x4u
#define ERX_TMP_O_DIRECTORY	0x8u
#define ERX_TMP_O_ALL		0xfu

typedef struct erx_tmp_bytes {
	const uint8_t	*p;
	size_t		 len;
} erx_tmp_bytes_t;

typedef struct erx_tmp_qid {
	enum erx_tmp_kind kind;
	uint64_t	version;
	uint64_t	ino;
} erx_tmp_qid_t;

/* What open, hold and a file's make answer, and what read, write,
 * readdir, setattr and clunk name: the stamp of the step that made the
 * open, a type of its own so no inode number passes for one. */
typedef struct erx_tmp_handle {
	uint64_t	stamp;
} erx_tmp_handle_t;

typedef struct erx_tmp_attr {
	enum erx_tmp_kind kind;
	uint32_t	mode;
	uint32_t	nlink;
	int64_t		size;
	uint64_t	blocks;		/* 512-byte blocks of the chunks */
	int64_t		atime, mtime, ctime;
	uint64_t	ino;
	uint64_t	data_version;
} erx_tmp_attr_t;

typedef struct erx_tmp_dirent {
	erx_tmp_qid_t	qid;
	uint64_t	seq;		/* the cookie the next page starts after */
	erx_tmp_bytes_t	name;		/* the tree's own bytes, until the next step */
} erx_tmp_dirent_t;

typedef struct erx_tmp_statfs {
	uint64_t	bsize, blocks, bfree, bavail, files, ffree, namelen;
} erx_tmp_statfs_t;

/* The fields a setattr changes; a time set to now takes the step's time,
 * and its _NOW bit without its field's is EINVAL. */
/* The user and group of every node, the domain's one user: a change to any other is EPERM. */
#define ERX_TMP_OWNER		0

#define ERX_TMP_SET_MODE	0x01u
#define ERX_TMP_SET_UID		0x02u
#define ERX_TMP_SET_GID		0x04u
#define ERX_TMP_SET_SIZE	0x08u
#define ERX_TMP_SET_ATIME	0x10u
#define ERX_TMP_SET_ATIME_NOW	0x20u
#define ERX_TMP_SET_MTIME	0x40u
#define ERX_TMP_SET_MTIME_NOW	0x80u

typedef struct erx_tmp_changes {
	unsigned int	set;
	uint32_t	mode;
	int64_t		uid, gid, size;
	int64_t		atime, mtime;
} erx_tmp_changes_t;

enum erx_tmp_op {
	ERX_TMP_WALK,
	ERX_TMP_FORGET,
	ERX_TMP_GETATTR,
	ERX_TMP_OPEN,
	ERX_TMP_HOLD,
	ERX_TMP_MAKE,
	ERX_TMP_READ_OP,
	ERX_TMP_WRITE_OP,
	ERX_TMP_READDIR,
	ERX_TMP_READLINK,
	ERX_TMP_SETATTR,
	ERX_TMP_UNLINK,
	ERX_TMP_RENAME,
	ERX_TMP_FSYNC,
	ERX_TMP_CLUNK,
	ERX_TMP_STATFS,
	/* A walk that sets no walked mark: the file core looks a record's names
	 * up in the step that runs it, so it holds nothing by walk
	 * (docs/design-file-requests.md, "Trees"). */
	ERX_TMP_LOOKUP
};

enum erx_tmp_make {
	ERX_TMP_MAKE_FILE,
	ERX_TMP_MAKE_DIRECTORY,
	ERX_TMP_MAKE_SYMLINK,
	ERX_TMP_MAKE_LINK,
	ERX_TMP_MAKE_DEVICE		/* refused: the tree keeps none */
};

/* What an unlink removes: a file or link, a directory, or the name only
 * while it still names the node given. */
enum erx_tmp_unlink {
	ERX_TMP_UNLINK_FILE,
	ERX_TMP_UNLINK_DIRECTORY,
	ERX_TMP_UNLINK_NODE
};

/*
 * One request.  Every node is named by its inode number; a request naming
 * a node that is gone answers ENOENT, or EBADF through a handle.
 */
typedef struct erx_tmp_request {
	enum erx_tmp_op	op;
	union {
		struct { uint64_t dir; erx_tmp_bytes_t name; } walk;	/* walk, lookup */
		struct { uint64_t ino; } node;	/* forget, getattr, hold, readlink */
		struct {
			uint64_t ino;
			enum erx_tmp_access access;
			unsigned int options;
		} open;
		struct {
			uint64_t dir;
			erx_tmp_bytes_t name;
			enum erx_tmp_make what;
			uint32_t mode;			/* file, directory */
			enum erx_tmp_access access;	/* file */
			unsigned int options;		/* file */
			erx_tmp_bytes_t text;		/* symlink */
			uint64_t target;		/* link */
		} make;
		struct {
			erx_tmp_handle_t handle;
			int64_t offset, count;
			uint8_t *out;	/* room for min(count, ERX_TMP_READ_MAX) */
		} read;
		struct {
			erx_tmp_handle_t handle;
			int64_t offset;
			erx_tmp_bytes_t data;
		} write;
		struct {
			erx_tmp_handle_t handle;
			int64_t offset, max;
			erx_tmp_dirent_t *out;	/* room for max */
		} readdir;
		struct {
			bool via_handle;
			erx_tmp_handle_t handle;
			uint64_t ino;
			erx_tmp_changes_t changes;
		} setattr;
		struct {
			uint64_t dir;
			erx_tmp_bytes_t name;
			enum erx_tmp_unlink kind;
			uint64_t ino;			/* ERX_TMP_UNLINK_NODE */
		} unlink;
		struct {
			uint64_t dir;
			erx_tmp_bytes_t name;
			uint64_t new_dir;
			erx_tmp_bytes_t new_name;
		} rename;
		struct { erx_tmp_handle_t handle; } clunk;	/* clunk, fsync */
	} u;
} erx_tmp_request_t;

/*
 * A reply: error is 0 or the refusal's errno; the other fields are those
 * the operation answers.  read's bytes are in the request's out, count of
 * them; readdir's entries likewise, count of them; readlink's text is the
 * tree's own bytes, until the next step.
 */
typedef struct erx_tmp_reply {
	int		error;
	uint64_t	ino;
	erx_tmp_qid_t	qid;
	erx_tmp_handle_t handle;
	erx_tmp_attr_t	attr;
	uint64_t	count;
	uint64_t	at;
	erx_tmp_bytes_t	text;
	erx_tmp_statfs_t statfs;
} erx_tmp_reply_t;

enum erx_tmp_answer {
	ERX_TMP_REPLY,		/* the request is answered in the reply */
	ERX_TMP_SHORT		/* the reserve lacks pages; nothing changed */
};

/* What the tree has done, for the counting tests of
 * docs/design-file-requests.md, "Counting tests". */
typedef struct erx_tmp_counts {
	uint64_t	steps;
	uint64_t	shorts;
	uint64_t	bytes_copied;	/* file bytes copied in by writes, out by reads */
} erx_tmp_counts_t;

/*
 * An empty tree in page, one page of ERX_TMP_PAGE bytes the caller keeps
 * until the tree ends: its root takes stamp as its inode number, under a
 * cap of cap bytes of charges.
 */
erx_tmp_tree_t	*erx_tmp_tree_new(void *page, uint64_t cap, uint64_t stamp,
		    int64_t now);

/*
 * One request decided whole, with stamp a fresh value of the domain's file
 * version counter, never 0 (EINVAL), and now the time in nanoseconds,
 * taking its pages from reserve and giving back the pages it frees.
 * On ERX_TMP_SHORT, *pages is the count the reserve lacks.
 */
enum erx_tmp_answer erx_tmp_step(erx_tmp_tree_t *, erx_file_reserve_t *reserve,
		    const erx_tmp_request_t *, uint64_t stamp, int64_t now,
		    erx_tmp_reply_t *, uint32_t *pages);

/*
 * Ends the tree: every page it holds, cell pages included, goes back to
 * reserve, and the tree's own page is the caller's again.
 */
void		 erx_tmp_tree_end(erx_tmp_tree_t *, erx_file_reserve_t *reserve);

uint64_t	 erx_tmp_tree_held(const erx_tmp_tree_t *);
uint64_t	 erx_tmp_tree_root(const erx_tmp_tree_t *);
erx_tmp_counts_t erx_tmp_tree_counts(const erx_tmp_tree_t *);

/*
 * Recomputes the tree's invariants (docs/design-tmp.md, T2-T4) and the
 * shape of its indexes: NULL, or the first violation found.  It grows
 * with the tree, so it runs in tests only.
 */
const char	*erx_tmp_tree_check(const erx_tmp_tree_t *);

#endif /* ERX_TMP_TREE_H */

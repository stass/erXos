/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

#ifndef ERX_RESOLVE_H
#define ERX_RESOLVE_H

/*
 * The one path resolver (docs/design-file-requests.md, "One resolver"),
 * with the contract of docs/design-files.md, "Resolving a path": a pure
 * state machine over a namespace table, a working directory and a path.
 * Each call returns the next action: a run of names to walk on an entry,
 * a link to read, or where the path led.  The caller performs a walk or a
 * link read and hands its reply to erx_resolve_walked or erx_resolve_read,
 * which return the next action.  A target or a parent is also a walk the
 * caller sends with its operation; when that walk stopped short, or ended
 * on a link the operation follows, the caller hands its reply to
 * erx_resolve_walked and the resolution goes on from there.
 *
 * The resolver reads no state but its arguments and the resolution it is
 * handed, and allocates nothing.  The table and the working directory are
 * trusted: their writer checks each as a place (at most ERX_NS_NAMES_MAX
 * plain names joining within ERX_PATH_MAX).  The path, each link's text and
 * each walk's reply are untrusted and checked as they are read.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "erx/abi.h"

typedef struct erx_ns_names erx_ns_names_t;
typedef struct erx_ns_entry erx_ns_entry_t;
typedef struct erx_ns_table erx_ns_table_t;
typedef struct erx_resolve erx_resolve_t;
typedef struct erx_resolve_action erx_resolve_action_t;
typedef struct erx_resolve_reply erx_resolve_reply_t;

/*
 * Plain names joined by single '/', with no '/' before the first or after
 * the last; no names at all is the empty text.  A plain name is 1 to
 * ERX_NAME_MAX bytes of UTF-8 without '/' or NUL, and not "." or "..".
 */
struct erx_ns_names {
	const char	*text;
	size_t		 len;
};

/*
 * A namespace entry as the resolver reads it: its mount point, the names
 * in its provider where it starts, and its nofollow mark, under which no
 * link in it is followed (docs/design-files.md, "Symbolic links").
 */
struct erx_ns_entry {
	erx_ns_names_t	point;
	erx_ns_names_t	root;
	bool		nofollow;
};

/* A namespace table: a value replaced whole at a mount, bind or unmount. */
struct erx_ns_table {
	const erx_ns_entry_t	*entries;
	size_t			 count;
};

/* What the operation does with its last name: FreeBSD's nameiop. */
enum erx_resolve_op {
	ERX_RESOLVE_LOOKUP,
	ERX_RESOLVE_CREATE,
	ERX_RESOLVE_DELETE,
	ERX_RESOLVE_RENAME
};

/*
 * FreeBSD's FOLLOW, and WILLBEDIR: a missing last name written with a
 * trailing '/' may be made, as a directory.
 */
#define ERX_RESOLVE_FOLLOW	0x1u
#define ERX_RESOLVE_WILLBEDIR	0x2u

/* The kind of each name a walk passed. */
enum erx_resolve_kind {
	ERX_RESOLVE_DIRECTORY,
	ERX_RESOLVE_LINK,
	ERX_RESOLVE_OTHER
};

/*
 * A walk's reply: the kind of each name it passed, in order, up to and
 * including the first that is not a directory, and how it ended: 0, or the
 * errno it stopped with.  For a parent, a link at the last name is
 * reported as one more kind, ERX_RESOLVE_LINK, after the directory's.
 */
struct erx_resolve_reply {
	const uint8_t	*kinds;
	size_t		 count;
	int		 end;
};

enum erx_resolve_step {
	ERX_RESOLVE_WALK,	/* walk root, then names; reply erx_resolve_walked */
	ERX_RESOLVE_READ_LINK,	/* read the link root, then names; reply erx_resolve_read */
	ERX_RESOLVE_TARGET,	/* the operation's target: root, then names */
	ERX_RESOLVE_PARENT,	/* the directory root, then names; the operation's name last */
	ERX_RESOLVE_TOP,	/* the top of the entry */
	ERX_RESOLVE_EMPTY_ROOT,	/* a directory of the empty root: names, from "/" */
	ERX_RESOLVE_NOWHERE,	/* no entry places the name: enoent, in the whole namespace */
	ERX_RESOLVE_ERROR	/* the resolution's errno */
};

/*
 * The next action.  Names point into the table or into the resolution, and
 * stay valid until the resolution's next call.
 */
struct erx_resolve_action {
	enum erx_resolve_step	 step;
	size_t			 entry;		/* index in the table */
	erx_ns_names_t		 root;
	erx_ns_names_t		 names;
	erx_ns_names_t		 last;
	int			 error;
};

/*
 * A resolution in progress.  Its fields are the resolver's own; a caller
 * only allocates it and hands it back.
 */
struct erx_resolve {
	const erx_ns_table_t	*table;
	enum erx_resolve_op	 op;
	unsigned int		 flags;
	bool			 slash;		/* FreeBSD's TRAILINGSLASH */
	unsigned int		 links;		/* links followed so far */
	unsigned int		 awaits;	/* the reply the resolution waits for */
	size_t			 entry;		/* the entry of that reply's walk */
	size_t			 point;		/* the place's names up to its point */
	/* The place: n names joined in place_text, the i-th at place_at[i]. */
	size_t			 place_n;
	uint16_t		 place_at[ERX_NS_NAMES_MAX + 1];
	char			 place_text[ERX_PATH_MAX];
	/* The names still to read, joined, at the end of rest_text. */
	size_t			 rest_at;
	char			 rest_text[ERX_PATH_MAX];
};

/*
 * Starts resolving path, len bytes, for op with flags, over table and, for
 * a relative path, from the working directory cwd.
 */
void	erx_resolve_start(erx_resolve_t *, const erx_ns_table_t *,
	    erx_ns_names_t cwd, const char *path, size_t len,
	    enum erx_resolve_op, unsigned int flags, erx_resolve_action_t *);
/* Goes on from the reply of a WALK, or of a TARGET's or PARENT's walk. */
void	erx_resolve_walked(erx_resolve_t *, const erx_resolve_reply_t *,
	    erx_resolve_action_t *);
/*
 * Whether the walk sent with a TARGET's operation reached its target: every
 * name a directory up to the last, which is no link the resolution
 * follows.  A walk that did not goes back to erx_resolve_walked.  Not for
 * a PARENT's walk, whose reply holds no kind for a last name that is no
 * link.
 */
bool	erx_resolve_reached(const erx_resolve_t *, const erx_resolve_reply_t *);
/*
 * The namespace place the resolution has reached, as names; once
 * erx_resolve_reached answers true, the target's.  Valid until the
 * resolution's next call.
 */
erx_ns_names_t	erx_resolve_place(const erx_resolve_t *);
/* Goes on from a READ_LINK: error 0 and the link's text, or its errno. */
void	erx_resolve_read(erx_resolve_t *, int error, const char *text,
	    size_t len, erx_resolve_action_t *);

/* The most links one resolution follows, FreeBSD's MAXSYMLINKS. */
#define ERX_RESOLVE_LINKS_MAX	32u

#endif /* ERX_RESOLVE_H */

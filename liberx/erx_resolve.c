/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The one path resolver (docs/design-file-requests.md, "One resolver";
 * the contract is docs/design-files.md, "Resolving a path"), resolving as
 * FreeBSD's namei and vfs_lookup do.  erx_path, the same contract in
 * Erlang, is the oracle the host test replays every case against.
 *
 * A resolution keeps its place: the namespace path of the directory it has
 * reached, as names joined in place_text.  The names still to read are
 * joined at the end of rest_text, so a link's text goes in before them by
 * writing downwards; both buffers are ERX_PATH_MAX bytes because every
 * text the resolver accepts fits that with its NUL.  ".." removes the
 * place's last name, nothing at "/", and "." leaves the place as it is, so
 * neither reaches a provider.  The other names gather into runs, each ended
 * by a "." or "..", or by the last name, and a run joins the place: the
 * entry whose mount point is the longest prefix of the place is walked
 * from its top, its root's names first, so every walk retraces the place.
 *
 * Every step consumes a name, or follows one of at most
 * ERX_RESOLVE_LINKS_MAX links, so a resolution's work is bounded by its
 * path and its links' texts; the steps run in a loop, never by recursion.
 * Every refusal goes out through fail(), and a name no entry places
 * through nowhere().
 */

#include <errno.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <string.h>

#include "erx/abi.h"
#include "erx/resolve.h"
#include "erx/utf8.h"

_Static_assert(ERX_PATH_MAX + 1 <= UINT16_MAX,
    "a place's name offsets fit place_at");

/* The reply a resolution waits for. */
enum awaits {
	AWAITS_NOTHING,
	AWAITS_WALK,		/* a run's walk */
	AWAITS_LINK,		/* a link's text */
	AWAITS_OPERATION	/* the walk sent with a target or a parent */
};

typedef struct placed placed_t;
typedef struct landing landing_t;

/* Where a namespace path lies: on an entry, below its point's names. */
enum lies {
	LIES_ON,
	LIES_EMPTY_ROOT,
	LIES_NOWHERE
};

struct placed {
	enum lies	lies;
	size_t		entry;
	size_t		point;		/* the path's names up to the point */
};

/* Where a walk of an entry's root and then the place's names ended. */
enum landed {
	LANDED_ALL,		/* every name a directory, ending 0 */
	LANDED_LINK,		/* a link at the name `at` below the point */
	LANDED_OTHER,		/* something else at `at` */
	LANDED_STOPPED,		/* the walk failed with `error` before `at` */
	LANDED_ERROR		/* the resolution answers `error` */
};

struct landing {
	enum landed	landed;
	size_t		at;
	int		error;
};

static size_t	count_names(erx_ns_names_t);
static bool	dot(erx_resolve_t *, erx_resolve_action_t *);
static void	fail(erx_resolve_t *, erx_resolve_action_t *, int);
static void	follow(erx_resolve_t *, size_t, erx_resolve_action_t *);
static landing_t land(const erx_resolve_t *, const erx_resolve_reply_t *);
static void	last(erx_resolve_t *, erx_resolve_action_t *);
static void	next(erx_resolve_t *, erx_resolve_action_t *);
static void	nowhere(erx_resolve_t *, erx_resolve_action_t *);
static void	parent(erx_resolve_t *, placed_t, erx_resolve_action_t *);
static size_t	place_len(const erx_resolve_t *, size_t);
static erx_ns_names_t place_names(const erx_resolve_t *, size_t, size_t);
static placed_t place_of(const erx_resolve_t *, size_t);
static bool	place_push(erx_resolve_t *, const char *, size_t);
static bool	reached(const erx_resolve_t *, landing_t);
static void	read_text(erx_resolve_t *, const char *, size_t,
		    erx_resolve_action_t *);
static size_t	rest_dots(const erx_resolve_t *);
static bool	rest_empty(const erx_resolve_t *);
static bool	rest_prepend(erx_resolve_t *, const char *, size_t);
static void	resumed(erx_resolve_t *, const erx_resolve_reply_t *,
		    erx_resolve_action_t *);
static void	target(erx_resolve_t *, erx_resolve_action_t *);
static void	top(erx_resolve_t *, placed_t, erx_resolve_action_t *);
static void	walked(erx_resolve_t *, const erx_resolve_reply_t *,
		    erx_resolve_action_t *);

void
erx_resolve_start(erx_resolve_t *r, const erx_ns_table_t *table,
    erx_ns_names_t cwd, const char *path, size_t len, enum erx_resolve_op op,
    unsigned int flags, erx_resolve_action_t *out)
{
	size_t at, end;

	r->table = table;
	r->op = op;
	r->flags = flags;
	r->slash = false;
	r->links = 0;
	r->awaits = AWAITS_NOTHING;
	r->place_n = 0;
	r->place_at[0] = 0;
	r->rest_at = sizeof(r->rest_text);
	for (at = 0; at < cwd.len; at = end + 1) {
		for (end = at; end < cwd.len && cwd.text[end] != '/'; end++)
			;
		if (!place_push(r, cwd.text + at, end - at)) {
			fail(r, out, ENAMETOOLONG);
			return;
		}
	}
	read_text(r, path, len, out);
}

void
erx_resolve_walked(erx_resolve_t *r, const erx_resolve_reply_t *reply,
    erx_resolve_action_t *out)
{
	enum awaits awaits = r->awaits;

	/*
	 * Each reply is taken once: a reply function ends the wait before
	 * it acts, so only an action that asks for a reply (WALK,
	 * READ_LINK, TARGET, PARENT) sets one, and any other reply answers
	 * einval.
	 */
	r->awaits = AWAITS_NOTHING;
	switch (awaits) {
	case AWAITS_WALK:
		walked(r, reply, out);
		break;
	case AWAITS_OPERATION:
		resumed(r, reply, out);
		break;
	default:
		fail(r, out, EINVAL);
		break;
	}
}

void
erx_resolve_read(erx_resolve_t *r, int error, const char *text, size_t len,
    erx_resolve_action_t *out)
{
	enum awaits awaits = r->awaits;

	r->awaits = AWAITS_NOTHING;
	if (awaits != AWAITS_LINK) {
		fail(r, out, EINVAL);
		return;
	}
	if (error != 0) {
		fail(r, out, error > 0 ? error : EIO);
		return;
	}
	/* The text is read from the link's directory. */
	r->links++;
	r->place_n--;
	read_text(r, text, len, out);
}

/*
 * The end of a resolution whose name no entry places: enoent to a caller
 * whose table is the whole namespace, and to one that holds only part of
 * it, a name another resolver's table may place.
 */
static void
nowhere(erx_resolve_t *r, erx_resolve_action_t *out)
{
	r->awaits = AWAITS_NOTHING;
	*out = (erx_resolve_action_t){ .step = ERX_RESOLVE_NOWHERE };
}

/* The one way a resolution ends in an errno. */
static void
fail(erx_resolve_t *r, erx_resolve_action_t *out, int error)
{
	r->awaits = AWAITS_NOTHING;
	*out = (erx_resolve_action_t){ .step = ERX_RESOLVE_ERROR,
	    .error = error };
}

/*
 * Reads a path or a link's text before the names still to read, from "/"
 * when it is absolute and from the place otherwise.  A text is refused as
 * FreeBSD's namei refuses one: empty, too long to fit ERX_PATH_MAX with
 * the names after it and its NUL, or, rather than being cut short, not
 * UTF-8 or holding a NUL.  A text ending in "/" with no names after it
 * sets TRAILINGSLASH, which nothing clears.
 */
static void
read_text(erx_resolve_t *r, const char *text, size_t len,
    erx_resolve_action_t *out)
{
	/* erx_path's text_size(Rest, 1): "/" and each name, and the NUL. */
	size_t after = rest_empty(r) ? 1 :
	    sizeof(r->rest_text) - r->rest_at + 2;
	size_t end;

	if (len == 0) {
		fail(r, out, ENOENT);
		return;
	}
	if (after > ERX_PATH_MAX || len > ERX_PATH_MAX - after) {
		fail(r, out, ENAMETOOLONG);
		return;
	}
	if (!erx_utf8_text_valid(text, len)) {
		fail(r, out, EINVAL);
		return;
	}
	if (rest_empty(r) && text[len - 1] == '/')
		r->slash = true;
	if (text[0] == '/')
		r->place_n = 0;

	/* Its names go in before the rest, the last first. */
	for (end = len; end > 0;) {
		size_t at = end;

		while (at > 0 && text[at - 1] != '/')
			at--;
		if (at < end && !rest_prepend(r, text + at, end - at)) {
			fail(r, out, ENAMETOOLONG);
			return;
		}
		end = at > 0 ? at - 1 : 0;
	}
	next(r, out);
}

/*
 * Reads the names still to read from the place.  Names that run out with
 * no last name, from "/" or from a last link to "/", are FreeBSD's
 * degenerate name: the target "/" for a lookup, and eisdir for an
 * operation that changes it.
 */
static void
next(erx_resolve_t *r, erx_resolve_action_t *out)
{
	placed_t placed;
	size_t base;

	if (rest_empty(r)) {
		if (r->op == ERX_RESOLVE_LOOKUP)
			target(r, out);
		else
			fail(r, out, EISDIR);
		return;
	}
	for (;;) {
		/*
		 * A run: the plain names up to the next "." or "..", or to
		 * the last name, joined to the place.  A name over
		 * ERX_NAME_MAX, more than ERX_NS_NAMES_MAX names, or a text
		 * that would not fit ERX_PATH_MAX answers enametoolong.
		 */
		base = r->place_n;
		while (!rest_empty(r) && rest_dots(r) == 0) {
			size_t at = r->rest_at, end = at;

			while (end < sizeof(r->rest_text) &&
			    r->rest_text[end] != '/')
				end++;
			r->rest_at = end < sizeof(r->rest_text) ? end + 1 : end;
			if (!place_push(r, r->rest_text + at, end - at)) {
				fail(r, out, ENAMETOOLONG);
				return;
			}
		}
		if (r->place_n == base) {
			if (dot(r, out))
				return;
			continue;
		}

		/* A last name is the operation's, unless "/" follows it. */
		if (rest_empty(r) && !r->slash) {
			last(r, out);
			return;
		}

		/*
		 * Every name of the run must be a directory.  In the empty
		 * root the run joins the place without a walk, and a last
		 * name no entry holds is the operation's to answer there.
		 */
		placed = place_of(r, r->place_n);
		if (placed.lies == LIES_ON) {
			erx_ns_names_t root =
			    r->table->entries[placed.entry].root;

			if (root.len > 0 || placed.point < r->place_n) {
				r->awaits = AWAITS_WALK;
				r->entry = placed.entry;
				r->point = placed.point;
				*out = (erx_resolve_action_t){
				    .step = ERX_RESOLVE_WALK,
				    .entry = placed.entry, .root = root,
				    .names = place_names(r, placed.point,
					r->place_n) };
				return;
			}
		} else if (placed.lies == LIES_NOWHERE) {
			if (rest_empty(r))
				last(r, out);
			else
				nowhere(r, out);
			return;
		}

		/* The run passed: a "." or ".." acts on the place next. */
		if (rest_empty(r)) {
			last(r, out);
			return;
		}
	}
}

/*
 * Takes a "." or ".." from the names to read.  A last one names its
 * directory: the target of a lookup and the top of a create; rmdir(2)
 * and rename(2) refuse it.  True when that ended the step.
 */
static bool
dot(erx_resolve_t *r, erx_resolve_action_t *out)
{
	size_t dots = rest_dots(r);

	r->rest_at += dots;
	if (r->rest_at < sizeof(r->rest_text))
		r->rest_at++;
	if (dots == 2 && r->place_n > 0)
		r->place_n--;
	if (!rest_empty(r))
		return (false);
	switch (r->op) {
	case ERX_RESOLVE_LOOKUP:
		target(r, out);
		break;
	case ERX_RESOLVE_CREATE:
		top(r, place_of(r, r->place_n), out);
		break;
	default:
		fail(r, out, EINVAL);
		break;
	}
	return (true);
}

/*
 * A plain last name, the place's last, by the operation: the target of a
 * lookup; the top when the name is an entry's mount point; and otherwise
 * the parent, its directory.  When that directory is the empty root,
 * read-only, a create of a name it holds answers as for any existing
 * directory, the empty root's own or an entry's top, and anything else
 * answers erofs, as FreeBSD answers on a read-only mount: vfs_cache_lookup
 * refuses DELETE and RENAME before it looks the name up, and a missing
 * name's CREATE fails its write check, ahead of the trailing "/" check.
 */
static void
last(erx_resolve_t *r, erx_resolve_action_t *out)
{
	placed_t dir, path;
	bool top_of_entry;

	if (r->op == ERX_RESOLVE_LOOKUP) {
		target(r, out);
		return;
	}
	dir = place_of(r, r->place_n - 1);
	path = place_of(r, r->place_n);
	top_of_entry = path.lies == LIES_ON && path.point == r->place_n;
	if (dir.lies == LIES_EMPTY_ROOT) {
		if (r->op == ERX_RESOLVE_CREATE &&
		    (path.lies == LIES_EMPTY_ROOT || top_of_entry))
			top(r, path, out);
		else
			fail(r, out, EROFS);
	} else if (top_of_entry) {
		top(r, path, out);
	} else {
		parent(r, dir, out);
	}
}

/*
 * The place as the operation's target: on an entry, a walk of its root
 * and the names below its point; in the empty root, that directory; and
 * otherwise missing.
 */
static void
target(erx_resolve_t *r, erx_resolve_action_t *out)
{
	placed_t placed = place_of(r, r->place_n);

	switch (placed.lies) {
	case LIES_ON:
		r->awaits = AWAITS_OPERATION;
		r->entry = placed.entry;
		r->point = placed.point;
		*out = (erx_resolve_action_t){ .step = ERX_RESOLVE_TARGET,
		    .entry = placed.entry,
		    .root = r->table->entries[placed.entry].root,
		    .names = place_names(r, placed.point, r->place_n) };
		break;
	case LIES_EMPTY_ROOT:
		*out = (erx_resolve_action_t){ .step = ERX_RESOLVE_EMPTY_ROOT,
		    .names = place_names(r, 0, r->place_n) };
		break;
	case LIES_NOWHERE:
		nowhere(r, out);
		break;
	}
}

/*
 * The place, placed, as a directory no request to a parent can name: an
 * entry's top, the empty root's directory, or missing.
 */
static void
top(erx_resolve_t *r, placed_t placed, erx_resolve_action_t *out)
{
	if (placed.lies == LIES_ON)
		*out = (erx_resolve_action_t){ .step = ERX_RESOLVE_TOP,
		    .entry = placed.entry };
	else
		target(r, out);
}

/* The place's directory, placed as dir; its last name is the operation's. */
static void
parent(erx_resolve_t *r, placed_t dir, erx_resolve_action_t *out)
{
	if (dir.lies != LIES_ON) {
		nowhere(r, out);
		return;
	}
	r->awaits = AWAITS_OPERATION;
	r->entry = dir.entry;
	r->point = dir.point;
	*out = (erx_resolve_action_t){ .step = ERX_RESOLVE_PARENT,
	    .entry = dir.entry, .root = r->table->entries[dir.entry].root,
	    .names = place_names(r, dir.point, r->place_n - 1),
	    .last = place_names(r, r->place_n - 1, r->place_n) };
}

/*
 * Goes on from a run's walk: once every name has joined the place the
 * resolution goes on with the rest; a link among them is followed, its
 * text before the names after it; a name that is anything else answers
 * enotdir.  A last name followed by "/" that the walk did not find is
 * missing, and may be made only as a directory: the operation's parent
 * follows under WILLBEDIR, as vfs_lookup has it.
 */
static void
walked(erx_resolve_t *r, const erx_resolve_reply_t *reply,
    erx_resolve_action_t *out)
{
	landing_t landing = land(r, reply);
	bool missing;

	switch (landing.landed) {
	case LANDED_ALL:
		if (rest_empty(r))
			last(r, out);
		else
			next(r, out);
		break;
	case LANDED_LINK:
		follow(r, landing.at, out);
		break;
	case LANDED_OTHER:
		fail(r, out, ENOTDIR);
		break;
	case LANDED_STOPPED:
		missing = landing.error == ENOENT &&
		    r->point + landing.at + 1 == r->place_n && rest_empty(r);
		if (missing && (r->flags & ERX_RESOLVE_WILLBEDIR) != 0 &&
		    (r->op == ERX_RESOLVE_CREATE || r->op == ERX_RESOLVE_RENAME))
			parent(r, place_of(r, r->place_n - 1), out);
		else
			fail(r, out, landing.error);
		break;
	case LANDED_ERROR:
		fail(r, out, landing.error);
		break;
	}
}

/*
 * Goes on from the walk sent with a target's or a parent's operation,
 * which the caller hands back only when it stopped short or ended on a
 * link the operation follows: one before the last name, or at it under
 * FOLLOW.  A name before the last that is not a directory answers
 * enotdir, and any other reply, whose walk passed and whose operation
 * ended the action, answers eio.
 */
static void
resumed(erx_resolve_t *r, const erx_resolve_reply_t *reply,
    erx_resolve_action_t *out)
{
	landing_t landing = land(r, reply);

	if (reached(r, landing))
		fail(r, out, EIO);
	else if (landing.landed == LANDED_LINK)
		follow(r, landing.at, out);
	else if (landing.landed == LANDED_OTHER)
		fail(r, out, ENOTDIR);
	else
		fail(r, out, landing.error);
}

bool
erx_resolve_reached(const erx_resolve_t *r, const erx_resolve_reply_t *reply)
{
	return (r->awaits == AWAITS_OPERATION && reached(r, land(r, reply)));
}

erx_ns_names_t
erx_resolve_place(const erx_resolve_t *r)
{
	return (place_names(r, 0, r->place_n));
}

/*
 * Whether an operation's walk, landed, reached its target: whole, or at
 * the last name, which is no link the resolution follows.
 */
static bool
reached(const erx_resolve_t *r, landing_t landing)
{
	bool at_last = r->point + landing.at + 1 == r->place_n;

	return (landing.landed == LANDED_ALL ||
	    (landing.landed == LANDED_OTHER && at_last) ||
	    (landing.landed == LANDED_LINK && at_last &&
	    (r->flags & ERX_RESOLVE_FOLLOW) == 0));
}

/*
 * Follows the link at the name `at` below the point: the names after it
 * go back before the rest, and the link is read.  No link of an entry
 * marked nofollow is followed: eacces, as vfs_lookup answers on a
 * nosymfollow mount, whatever the count of links followed so far.  When
 * the names to read after the link leave no room for a text of one byte
 * (read_text's bound), no text could be accepted, and the link is not
 * read: enametoolong.
 */
static void
follow(erx_resolve_t *r, size_t at, erx_resolve_action_t *out)
{
	size_t link = r->point + at;
	erx_ns_names_t after = place_names(r, link + 1, r->place_n);
	size_t rest_len = sizeof(r->rest_text) - r->rest_at;
	size_t names_len = after.len + rest_len +
	    (after.len > 0 && rest_len > 0 ? 1 : 0);

	if (r->table->entries[r->entry].nofollow) {
		fail(r, out, EACCES);
		return;
	}
	if (r->links == ERX_RESOLVE_LINKS_MAX) {
		fail(r, out, ELOOP);
		return;
	}
	if ((names_len > 0 && 1 + names_len + 2 > ERX_PATH_MAX) ||
	    (after.len > 0 && !rest_prepend(r, after.text, after.len))) {
		fail(r, out, ENAMETOOLONG);
		return;
	}
	r->place_n = link + 1;
	r->awaits = AWAITS_LINK;
	*out = (erx_resolve_action_t){ .step = ERX_RESOLVE_READ_LINK,
	    .entry = r->entry, .root = r->table->entries[r->entry].root,
	    .names = place_names(r, r->point, r->place_n) };
}

/*
 * Where the walk of the awaited entry's root names and then the place's
 * names below its point ended, read from its reply.  Every root name must
 * be a directory: a walk that stopped among them answers its error, and
 * one that is not answers enoent, since it has no place in the namespace.
 * A reply that does not fit its request answers eio, as a reply that
 * exceeds its request fails the client's checks: more kinds than names, a
 * kind other than a directory before the last, a short reply ending 0, or
 * a whole one ending in an error.
 */
static landing_t
land(const erx_resolve_t *r, const erx_resolve_reply_t *reply)
{
	const landing_t eio = { .landed = LANDED_ERROR, .error = EIO };
	size_t root_n = count_names(r->table->entries[r->entry].root);
	size_t names = root_n + (r->place_n - r->point);
	size_t i;

	if (reply->end < 0)
		return (eio);
	for (i = 0; i < names; i++) {
		uint8_t kind;

		if (i == reply->count) {
			if (reply->end == 0)
				return (eio);
			if (i < root_n)
				return ((landing_t){ .landed = LANDED_ERROR,
				    .error = reply->end });
			return ((landing_t){ .landed = LANDED_STOPPED,
			    .at = i - root_n, .error = reply->end });
		}
		kind = reply->kinds[i];
		if (kind == ERX_RESOLVE_DIRECTORY)
			continue;
		if ((kind != ERX_RESOLVE_LINK && kind != ERX_RESOLVE_OTHER) ||
		    i + 1 != reply->count)
			return (eio);
		if (i < root_n)
			return ((landing_t){ .landed = LANDED_ERROR,
			    .error = ENOENT });
		return ((landing_t){ .landed = kind == ERX_RESOLVE_LINK ?
		    LANDED_LINK : LANDED_OTHER, .at = i - root_n });
	}
	if (reply->count != names || reply->end != 0)
		return (eio);
	return ((landing_t){ .landed = LANDED_ALL });
}

static size_t
count_names(erx_ns_names_t names)
{
	size_t count = names.len == 0 ? 0 : 1;

	for (size_t i = 0; i < names.len; i++)
		count += names.text[i] == '/';
	return (count);
}

/*
 * Where the place's first n names lie: on the entry whose mount point is
 * their longest prefix, comparing whole names, the first such entry of
 * the table; in the empty root when they are "/" or a directory above a
 * mount point that no entry holds; and nowhere otherwise.
 */
static placed_t
place_of(const erx_resolve_t *r, size_t n)
{
	size_t len = place_len(r, n);
	placed_t placed = { .lies = LIES_NOWHERE };
	bool above = n == 0;

	for (size_t e = 0; e < r->table->count; e++) {
		erx_ns_names_t point = r->table->entries[e].point;
		size_t names;

		if (point.len > len) {
			above = above || (memcmp(point.text, r->place_text,
			    len) == 0 && point.text[len] == '/');
			continue;
		}
		if (point.len > 0 && (memcmp(point.text, r->place_text,
		    point.len) != 0 || (point.len < len &&
		    r->place_text[point.len] != '/')))
			continue;
		names = count_names(point);
		if (placed.lies != LIES_ON || names > placed.point)
			placed = (placed_t){ .lies = LIES_ON, .entry = e,
			    .point = names };
	}
	if (placed.lies != LIES_ON && above)
		placed.lies = LIES_EMPTY_ROOT;
	return (placed);
}

/*
 * The bytes of the place's first n names, joined: place_at[n] is where
 * the next name would start, one past the '/' before it.
 */
static size_t
place_len(const erx_resolve_t *r, size_t n)
{
	return (n == 0 ? 0 : r->place_at[n] - 1u);
}

/* The place's names from index from up to, not including, index to. */
static erx_ns_names_t
place_names(const erx_resolve_t *r, size_t from, size_t to)
{
	if (from == to)
		return ((erx_ns_names_t){ .text = r->place_text, .len = 0 });
	return ((erx_ns_names_t){ .text = r->place_text + r->place_at[from],
	    .len = place_len(r, to) - r->place_at[from] });
}

/*
 * Joins a name to the place, when it is at most ERX_NAME_MAX bytes, the
 * place holds fewer than ERX_NS_NAMES_MAX names, and "/" and each name,
 * with a NUL, still fit ERX_PATH_MAX: the bounds a working directory is
 * held to.
 */
static bool
place_push(erx_resolve_t *r, const char *name, size_t len)
{
	size_t start = r->place_at[r->place_n];

	if (len > ERX_NAME_MAX || r->place_n == ERX_NS_NAMES_MAX ||
	    start + len + 2 > ERX_PATH_MAX)
		return (false);
	if (r->place_n > 0)
		r->place_text[start - 1] = '/';
	memcpy(r->place_text + start, name, len);
	r->place_n++;
	r->place_at[r->place_n] = (uint16_t)(start + len + 1);
	return (true);
}

static bool
rest_empty(const erx_resolve_t *r)
{
	return (r->rest_at == sizeof(r->rest_text));
}

/* 1 or 2 when the next name to read is "." or "..", and 0 otherwise. */
static size_t
rest_dots(const erx_resolve_t *r)
{
	size_t left = sizeof(r->rest_text) - r->rest_at;
	const char *name = r->rest_text + r->rest_at;

	if (left >= 1 && name[0] == '.' && (left == 1 || name[1] == '/'))
		return (1);
	if (left >= 2 && name[0] == '.' && name[1] == '.' &&
	    (left == 2 || name[2] == '/'))
		return (2);
	return (0);
}

/* Puts names, joined, before the names still to read. */
static bool
rest_prepend(erx_resolve_t *r, const char *names, size_t len)
{
	size_t gap = rest_empty(r) ? 0 : 1;

	if (r->rest_at < gap || len > r->rest_at - gap)
		return (false);
	if (!rest_empty(r))
		r->rest_text[--r->rest_at] = '/';
	r->rest_at -= len;
	memmove(r->rest_text + r->rest_at, names, len);
	return (true);
}

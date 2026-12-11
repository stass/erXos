/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The path resolver (liberx/erx_resolve.c) over hostile paths, link texts
 * and walk replies.  The input's first byte picks a table, a working
 * directory, an operation and its flags; the next two give the path's
 * length, and the path follows.  Every byte after it answers the
 * resolver's requests in turn: a walk's reply is a count byte, that many
 * kind bytes and an end byte, and a link's reply a length byte and that
 * many bytes of text, or its errno; when the input runs out each link
 * reads as a link to itself and each walk as a link at its last name, so
 * a resolution that kept following links would never end.
 *
 * Checked on every action: each name the resolver hands out is plain (1
 * to ERX_NAME_MAX bytes of UTF-8, no '/' or NUL, not "." or ".."); the
 * entry is one of the table's; the walk stays within a place's bounds;
 * at most ERX_RESOLVE_LINKS_MAX links are read; and a resolution makes a
 * bounded number of requests.  A loop is reported, then aborted.
 */

#include <errno.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "erx/abi.h"
#include "erx/resolve.h"
#include "erx/utf8.h"

int LLVMFuzzerTestOneInput(const uint8_t *, size_t);

/*
 * The requests one resolution may make: each link read is at most two
 * requests, a walk of each run and the operation's, and a run takes at
 * least one name of a text of at most ERX_PATH_MAX bytes.
 */
#define REQUESTS_MAX	((ERX_RESOLVE_LINKS_MAX + 1) * (ERX_PATH_MAX + 4))

static const erx_ns_entry_t entries[] = {
	{ .point = { "", 0 }, .root = { "", 0 } },
	{ .point = { "a/b", 3 }, .root = { "r", 1 }, .nofollow = true },
	{ .point = { "a", 1 }, .root = { "", 0 } },
	{ .point = { "x/y", 3 }, .root = { "s/t", 3 } },
};
static const erx_ns_table_t tables[] = {
	{ .entries = entries, .count = 4 },
	{ .entries = entries + 1, .count = 3 },	/* narrowed: no "/" */
};
static const erx_ns_names_t cwds[] = { { "", 0 }, { "a/b/c", 5 } };
static const int errnos[] = { 0, ENOENT, ENOTDIR, EIO, EACCES, -1 };
static const char self_link[] = "l";
static uint8_t kinds[600];
static erx_resolve_t resolution;

static void
loop(const char *why)
{
	fprintf(stderr, "resolve_fuzz: loop: %s\n", why);
	abort();
}

static void
check_names(erx_ns_names_t names, size_t *count)
{
	size_t at = 0;

	while (at < names.len) {
		size_t end = at;

		while (end < names.len && names.text[end] != '/')
			end++;
		if (end == at || end - at > ERX_NAME_MAX ||
		    (end - at == 1 && names.text[at] == '.') ||
		    (end - at == 2 && names.text[at] == '.' && names.text[at + 1] == '.') ||
		    !erx_utf8_text_valid(names.text + at, end - at))
			abort();
		(*count)++;
		at = end + 1;
	}
}

static void
check_action(const erx_resolve_action_t *action, const erx_ns_table_t *table)
{
	size_t count = 0;

	switch (action->step) {
	case ERX_RESOLVE_PARENT:
		check_names(action->last, &count);
		if (count != 1)
			abort();
		/* FALLTHROUGH */
	case ERX_RESOLVE_WALK:
	case ERX_RESOLVE_READ_LINK:
	case ERX_RESOLVE_TARGET:
	case ERX_RESOLVE_TOP:
		if (action->entry >= table->count)
			abort();
		check_names(action->names, &count);
		if (count > ERX_NS_NAMES_MAX + 1)
			abort();
		break;
	case ERX_RESOLVE_EMPTY_ROOT:
		check_names(action->names, &count);
		break;
	case ERX_RESOLVE_NOWHERE:
		break;
	case ERX_RESOLVE_ERROR:
		if (action->error <= 0)
			abort();
		break;
	}
}

static uint8_t
take(const uint8_t **data, size_t *size)
{
	uint8_t byte = 0;

	if (*size > 0) {
		byte = **data;
		(*data)++;
		(*size)--;
	}
	return (byte);
}

int
LLVMFuzzerTestOneInput(const uint8_t *data, size_t size)
{
	erx_resolve_action_t action;
	erx_resolve_reply_t reply;
	const erx_ns_table_t *table;
	size_t path_len, links = 0, requests = 0;
	uint8_t pick;

	if (size < 3)
		return (0);
	pick = take(&data, &size);
	path_len = take(&data, &size);
	path_len |= (size_t)take(&data, &size) << 8;
	if (path_len > size)
		path_len = size;
	table = &tables[pick & 1];
	erx_resolve_start(&resolution, table, cwds[(pick >> 1) & 1],
	    (const char *)data, path_len, (enum erx_resolve_op)((pick >> 2) & 3),
	    (pick >> 4) & 3, &action);
	data += path_len;
	size -= path_len;
	for (;;) {
		check_action(&action, table);
		if (++requests > REQUESTS_MAX)
			loop("too many requests");
		if (action.step == ERX_RESOLVE_READ_LINK) {
			if (++links > ERX_RESOLVE_LINKS_MAX)
				loop("too many links read");
			if (size == 0) {
				erx_resolve_read(&resolution, 0, self_link, 1, &action);
			} else {
				uint8_t len = take(&data, &size);
				int error = errnos[len % 6];

				if (len < 6 && error != 0) {
					erx_resolve_read(&resolution, error, NULL, 0, &action);
					continue;
				}
				if (len > size)
					len = (uint8_t)size;
				erx_resolve_read(&resolution, 0, (const char *)data, len, &action);
				data += len;
				size -= len;
			}
		} else if (action.step == ERX_RESOLVE_WALK ||
		    action.step == ERX_RESOLVE_TARGET ||
		    action.step == ERX_RESOLVE_PARENT) {
			bool reached;

			if (size == 0) {
				size_t count = 0;

				check_names(action.root, &count);
				check_names(action.names, &count);
				count += action.step == ERX_RESOLVE_PARENT;
				memset(kinds, ERX_RESOLVE_DIRECTORY, sizeof(kinds));
				if (count == 0 || count > sizeof(kinds))
					break;
				kinds[count - 1] = ERX_RESOLVE_LINK;
				reply = (erx_resolve_reply_t){ kinds, count, 0 };
			} else {
				uint8_t count = take(&data, &size);

				if (action.step != ERX_RESOLVE_WALK && count == 0xff)
					break;
				for (size_t i = 0; i < count; i++)
					kinds[i] = take(&data, &size) % 4;
				reply = (erx_resolve_reply_t){ kinds, count,
				    errnos[take(&data, &size) % 6] };
			}
			reached = erx_resolve_reached(&resolution, &reply);
			erx_resolve_walked(&resolution, &reply, &action);
			/* A walk that reached its target is one the operation ended: handed back, eio. */
			if (reached && (action.step != ERX_RESOLVE_ERROR || action.error != EIO))
				abort();
		} else {
			break;
		}
	}

	/* A resolution that ended takes no reply: einval, nothing else. */
	if (action.step == ERX_RESOLVE_TOP ||
	    action.step == ERX_RESOLVE_EMPTY_ROOT ||
	    action.step == ERX_RESOLVE_NOWHERE ||
	    action.step == ERX_RESOLVE_ERROR) {
		erx_resolve_read(&resolution, 0, self_link, 1, &action);
		if (action.step != ERX_RESOLVE_ERROR || action.error != EINVAL)
			abort();
		reply = (erx_resolve_reply_t){ kinds, 0, 0 };
		erx_resolve_walked(&resolution, &reply, &action);
		if (action.step != ERX_RESOLVE_ERROR || action.error != EINVAL)
			abort();
	}
	return (0);
}

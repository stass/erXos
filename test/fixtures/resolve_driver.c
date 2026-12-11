/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * Replays test/erlang/erx_resolve_diff.erl's cases through the C resolver
 * (liberx/erx_resolve.c).  Each case on standard input is a table, a
 * working directory, a path and an operation, then the replies erx_path
 * was given, in order; the driver starts the resolution and answers each
 * request with the next reply, and prints every request and action in the
 * lines erx_resolve_diff writes for erx_path's, for the test to compare.
 * After a target or a parent the next line is a reply to resume it with,
 * or "end".  A reply of the wrong kind, or one missing, is printed as
 * "script" and ends the case: the C resolver asked for something erx_path
 * did not.
 */

#include <errno.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "erx/resolve.h"

#define ENTRIES_MAX	16
#define LINE_MAX_BYTES	(4 * ERX_PATH_MAX + 64)
#define KINDS_MAX	(2 * ERX_NS_NAMES_MAX + 2)

static const struct {
	const char	*name;
	int		 value;
} errnos[] = {
	{ "eacces", EACCES }, { "einval", EINVAL }, { "eio", EIO },
	{ "eisdir", EISDIR }, { "eloop", ELOOP },
	{ "enametoolong", ENAMETOOLONG }, { "enoent", ENOENT },
	{ "enotdir", ENOTDIR }, { "erofs", EROFS },
};

static char	line[LINE_MAX_BYTES];
static char	texts[2 * ENTRIES_MAX + 1][ERX_PATH_MAX];
static char	link_text[2 * ERX_PATH_MAX];
static char	path[2 * ERX_PATH_MAX];
static uint8_t	kinds[KINDS_MAX];
static erx_resolve_t resolution;

static void
die(const char *why)
{
	fprintf(stderr, "resolve_driver: %s: %s", why, line);
	exit(2);
}

static bool
next_line(void)
{
	size_t len;

	if (fgets(line, sizeof(line), stdin) == NULL)
		return (false);
	len = strlen(line);
	if (len == 0 || line[len - 1] != '\n')
		die("line too long");
	line[len - 1] = '\0';
	return (true);
}

static int
errno_of(const char *name)
{
	for (size_t i = 0; i < sizeof(errnos) / sizeof(errnos[0]); i++)
		if (strcmp(errnos[i].name, name) == 0)
			return (errnos[i].value);
	die("unknown errno");
	return (0);
}

static const char *
errno_name(int value)
{
	for (size_t i = 0; i < sizeof(errnos) / sizeof(errnos[0]); i++)
		if (errnos[i].value == value)
			return (errnos[i].name);
	return ("unknown");
}

/* Decodes the hex word, "-" for none, into out; its byte count. */
static size_t
unhex(const char *word, char *out, size_t room)
{
	size_t len = strlen(word);
	unsigned int byte;

	if (strcmp(word, "-") == 0)
		return (0);
	if (len % 2 != 0 || len / 2 > room)
		die("bad hex");
	for (size_t i = 0; i < len / 2; i++) {
		if (sscanf(word + 2 * i, "%2x", &byte) != 1)
			die("bad hex");
		out[i] = (char)byte;
	}
	return (len / 2);
}

static void
print_names(erx_ns_names_t names)
{
	size_t at = 0;

	while (at < names.len) {
		putchar(' ');
		for (; at < names.len && names.text[at] != '/'; at++)
			printf("%02x", (unsigned char)names.text[at]);
		at++;
	}
}

/* Prints the action; true when the resolution waits for a reply. */
static bool
print_action(const erx_resolve_action_t *action)
{
	switch (action->step) {
	case ERX_RESOLVE_WALK:
		printf("walk %zu", action->entry);
		break;
	case ERX_RESOLVE_READ_LINK:
		printf("link %zu", action->entry);
		break;
	case ERX_RESOLVE_TARGET:
		printf("target %zu", action->entry);
		break;
	case ERX_RESOLVE_PARENT:
		printf("parent %zu", action->entry);
		break;
	case ERX_RESOLVE_TOP:
		printf("top %zu\n", action->entry);
		return (false);
	case ERX_RESOLVE_EMPTY_ROOT:
		printf("empty_root");
		print_names(action->names);
		printf("\n");
		return (false);
	case ERX_RESOLVE_NOWHERE:
		/* erx_path's table is the whole namespace: its enoent. */
		printf("error enoent\n");
		return (false);
	case ERX_RESOLVE_ERROR:
		printf("error %s\n", errno_name(action->error));
		return (false);
	}
	print_names(action->root);
	print_names(action->names);
	if (action->step == ERX_RESOLVE_PARENT) {
		printf(" |");
		print_names(action->last);
	}
	printf("\n");
	return (true);
}

/* Reads "reply KINDS END" into reply: 1, or 0 at "end", -1 at another line. */
static int
read_reply(erx_resolve_reply_t *reply)
{
	char letters[KINDS_MAX + 1], end[32];

	if (!next_line())
		die("missing end");
	if (strcmp(line, "end") == 0)
		return (0);
	if (sscanf(line, "reply %512s %31s", letters, end) != 2)
		return (-1);
	reply->count = 0;
	for (const char *c = letters; *c != '\0' && strcmp(letters, "-") != 0; c++) {
		if (reply->count == KINDS_MAX)
			die("too many kinds");
		kinds[reply->count++] = *c == 'd' ? ERX_RESOLVE_DIRECTORY :
		    *c == 'l' ? ERX_RESOLVE_LINK : ERX_RESOLVE_OTHER;
	}
	reply->kinds = kinds;
	reply->end = strcmp(end, "ok") == 0 ? 0 : errno_of(end);
	return (1);
}

static void
run_case(void)
{
	static char word[2][LINE_MAX_BYTES];
	erx_ns_entry_t entries[ENTRIES_MAX];
	erx_ns_table_t table = { .entries = entries, .count = 0 };
	erx_ns_names_t cwd = { .text = texts[2 * ENTRIES_MAX], .len = 0 };
	erx_resolve_action_t action;
	erx_resolve_reply_t reply;
	char op[16];
	size_t path_len = 0;
	int nofollow, follow, willbedir;

	for (;;) {
		if (!next_line())
			die("case cut short");
		if (sscanf(line, "entry %16383s %16383s %d", word[0], word[1], &nofollow) == 3) {
			if (table.count == ENTRIES_MAX)
				die("too many entries");
			entries[table.count].point.text = texts[2 * table.count];
			entries[table.count].point.len = unhex(word[0], texts[2 * table.count], ERX_PATH_MAX);
			entries[table.count].root.text = texts[2 * table.count + 1];
			entries[table.count].root.len = unhex(word[1], texts[2 * table.count + 1], ERX_PATH_MAX);
			entries[table.count].nofollow = nofollow != 0;
			table.count++;
		} else if (sscanf(line, "cwd %16383s", word[0]) == 1) {
			cwd.len = unhex(word[0], texts[2 * ENTRIES_MAX], ERX_PATH_MAX);
		} else if (sscanf(line, "path %16383s", word[0]) == 1) {
			path_len = unhex(word[0], path, sizeof(path));
		} else if (sscanf(line, "op %15s %d %d", op, &follow, &willbedir) == 3) {
			break;
		} else {
			die("bad case line");
		}
	}
	erx_resolve_start(&resolution, &table, cwd, path, path_len,
	    strcmp(op, "lookup") == 0 ? ERX_RESOLVE_LOOKUP :
	    strcmp(op, "create") == 0 ? ERX_RESOLVE_CREATE :
	    strcmp(op, "delete") == 0 ? ERX_RESOLVE_DELETE : ERX_RESOLVE_RENAME,
	    (follow ? ERX_RESOLVE_FOLLOW : 0u) | (willbedir ? ERX_RESOLVE_WILLBEDIR : 0u),
	    &action);
	while (print_action(&action)) {
		int got;

		if (action.step == ERX_RESOLVE_READ_LINK) {
			if (!next_line())
				die("missing end");
			if (strcmp(line, "end") == 0) {
				printf("script\nend\n");
				return;
			} else if (sscanf(line, "link ok %16383s", word[0]) == 1) {
				size_t len = unhex(word[0], link_text, sizeof(link_text));

				erx_resolve_read(&resolution, 0, link_text, len, &action);
			} else if (sscanf(line, "link err %31s", word[0]) == 1) {
				erx_resolve_read(&resolution, errno_of(word[0]), NULL, 0, &action);
			} else {
				printf("script\n");
				break;
			}
		} else if ((got = read_reply(&reply)) == 1) {
			erx_resolve_walked(&resolution, &reply, &action);
		} else if (got == 0) {
			printf(action.step == ERX_RESOLVE_WALK ? "script\nend\n" : "end\n");
			return;
		} else {
			printf("script\n");
			break;
		}
	}
	while (next_line() && strcmp(line, "end") != 0)
		;
	printf("end\n");
}

int
main(void)
{
	while (next_line()) {
		if (strncmp(line, "case ", 5) != 0)
			die("expected a case");
		printf("%s\n", line);
		run_case();
	}
	return (0);
}

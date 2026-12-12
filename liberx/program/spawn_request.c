/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * A spawn's request and its answer (spawn_request.h).  The value is written
 * as abi/protocols/prog.txt's spawn case spells it, the start's keys in
 * the order Erlang sorts them, and every list in its grammar's order.
 */

#include <errno.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#include <erx/abi.h>
#include <erx/etf.h>
#include <erx/profile.h>
#include <erx/prog_profile.h>

#include "liberx/program/file.h"
#include "liberx/program/pipe.h"
#include "liberx/program/spawn_request.h"

/* An open's value at its longest encoding: a core open's, its index and generation each the largest u32. */
static const erx_spawn_open_t open_longest = { .way = ERX_PROG_FILE_CORE, .number = UINT64_MAX };

static bool
sig_has(const erx_prog_sigset_t *set, int signo)
{
	return ((set->bits[(signo - 1) / 64] >> ((signo - 1) % 64)) & 1);
}

/* A NULL-terminated array of strings as a list of binaries. */
static void
put_strings(erx_etf_writer_t *w, char *const *strings)
{
	uint32_t count = 0;

	while (strings[count] != NULL)
		count++;
	if (count > 0)
		erx_etf_put_list(w, count);
	for (uint32_t at = 0; at < count; at++)
		erx_etf_put_binary(w, strings[at], strlen(strings[at]));
	erx_etf_put_nil(w);
}

static int
name_order(const void *a, const void *b)
{
	return (strcmp(*(const char *const *)a, *(const char *const *)b));
}

/*
 * A set of signals as the list of their protocol names, ascending as the
 * grammar orders atoms, by their bytes: "sigalrm" before "sigpipe",
 * whatever their numbers.  The plan holds only signals a program names.
 */
static void
put_signals(erx_etf_writer_t *w, const erx_prog_sigset_t *set)
{
	const char *names[ERX_SIGRTMAX];
	size_t count = 0;

	for (int signo = 1; signo <= ERX_SIGRTMAX; signo++)
		if (sig_has(set, signo))
			names[count++] = erx_profile_named_name(&erx_prog_profile, ERX_PROG_KIND_SIGNAL, signo);
	qsort(names, count, sizeof(names[0]), name_order);
	if (count > 0)
		erx_etf_put_list(w, (uint32_t)count);
	for (size_t at = 0; at < count; at++)
		erx_etf_put_atom(w, names[at], strlen(names[at]));
	erx_etf_put_nil(w);
}

/* {Pipe, End}: the end obj, a pipe's, names to the handler. */
static void
put_pipe_end(erx_etf_writer_t *w, erx_prog_obj_t *obj)
{
	const erx_pipe_end_t *end = erx_pipe_end_of(obj);

	erx_etf_put_tuple(w, 2);
	erx_etf_put_integer(w, end->pipe);
	erx_etf_put_integer(w, end->end);
}

static void
put_open(erx_etf_writer_t *w, uint16_t open)
{
	erx_etf_put_tuple(w, 2);
	erx_etf_put_atom(w, "open", strlen("open"));
	erx_etf_put_integer(w, open);
}

/*
 * An open's spawn_descriptor by its way: {open, Open} for an open of the handler's,
 * {core, Index, Generation} for a core open, the child's start sharing it from
 * this image's (docs/design-programs.md#the-startup-message).
 */
static void
put_way(erx_etf_writer_t *w, erx_prog_file_way_t way, uint64_t open)
{
	switch (way) {
	case ERX_PROG_FILE_HANDLER:
		put_open(w, (uint16_t)open);
		return;
	case ERX_PROG_FILE_CORE:
		erx_etf_put_tuple(w, 3);
		erx_etf_put_atom(w, "core", strlen("core"));
		erx_etf_put_integer(w, (int64_t)(uint32_t)open);
		erx_etf_put_integer(w, (int64_t)(open >> 32));
		return;
	}
}

static void
put_file(erx_etf_writer_t *w, const erx_prog_file_t *file)
{
	put_way(w, file->way, file->open);
}

static void
put_spawn_open(erx_etf_writer_t *w, const erx_spawn_open_t *open)
{
	put_way(w, open->way, open->number);
}

/*
 * A held object's spawn_descriptor.  None of the starter's kinds is left
 * out but a mem range, which exec_close took out of the plan, so a new kind
 * makes the compiler ask what it is to the handler.
 */
static void
put_held(erx_etf_writer_t *w, erx_prog_obj_t *obj)
{
	switch (obj->kind) {
	case ERX_PROG_OBJ_NULL:
	case ERX_PROG_OBJ_MEM:
		erx_etf_put_atom(w, "null", strlen("null"));
		return;
	case ERX_PROG_OBJ_PIPE:
		erx_etf_put_tuple(w, 2);
		erx_etf_put_atom(w, "pipe", strlen("pipe"));
		put_pipe_end(w, obj);
		return;
	case ERX_PROG_OBJ_FILE:
		put_file(w, erx_prog_file_of(obj));
		return;
	}
}

/* The start's fds: {Fd, Descriptor} for each descriptor the child has, by number. */
static void
put_fds(erx_etf_writer_t *w, const erx_spawn_plan_t *plan, const erx_spawn_opens_t *opens)
{
	uint32_t count = 0;

	for (size_t fd = 0; fd < ERX_PROG_FDS_MAX; fd++)
		count += plan->fds[fd].kind != ERX_SPAWN_FD_NONE;
	if (count > 0)
		erx_etf_put_list(w, count);
	for (size_t fd = 0; fd < ERX_PROG_FDS_MAX; fd++) {
		const erx_spawn_fd_t *slot = &plan->fds[fd];

		if (slot->kind == ERX_SPAWN_FD_NONE)
			continue;
		erx_etf_put_tuple(w, 2);
		erx_etf_put_integer(w, (int64_t)fd);
		switch (slot->kind) {
		case ERX_SPAWN_FD_NONE:
			break;
		case ERX_SPAWN_FD_HELD:
			put_held(w, slot->held);
			break;
		case ERX_SPAWN_FD_OPEN:
			put_spawn_open(w, opens != NULL ? &opens->at[fd] : &open_longest);
			break;
		case ERX_SPAWN_FD_DUP:
			erx_etf_put_tuple(w, 2);
			erx_etf_put_atom(w, "dup", strlen("dup"));
			erx_etf_put_integer(w, slot->dup);
			break;
		}
	}
	erx_etf_put_nil(w);
}

int
erx_spawn_request_encode(const erx_spawn_plan_t *plan, const erx_spawn_opens_t *opens,
    uint8_t value[ERX_PROG_REQUEST_VALUE_MAX], size_t *len)
{
	erx_etf_writer_t w;

	erx_etf_writer_init(&w, value, ERX_PROG_REQUEST_VALUE_MAX);
	erx_etf_put_tuple(&w, 3);
	erx_etf_put_atom(&w, "spawn", strlen("spawn"));
	erx_etf_put_binary(&w, plan->path, strlen(plan->path));
	erx_etf_put_map(&w, 7);
	erx_etf_put_atom(&w, "argv", strlen("argv"));
	put_strings(&w, plan->argv);
	erx_etf_put_atom(&w, "cwd", strlen("cwd"));
	erx_etf_put_binary(&w, plan->cwd, strlen(plan->cwd));
	erx_etf_put_atom(&w, "env", strlen("env"));
	put_strings(&w, plan->envp);
	erx_etf_put_atom(&w, "fds", strlen("fds"));
	put_fds(&w, plan, opens);
	erx_etf_put_atom(&w, "sigignore", strlen("sigignore"));
	put_signals(&w, &plan->sigignore);
	erx_etf_put_atom(&w, "sigmask", strlen("sigmask"));
	put_signals(&w, &plan->sigmask);
	erx_etf_put_atom(&w, "umask", strlen("umask"));
	erx_etf_put_integer(&w, plan->umask);
	return (erx_etf_writer_done(&w, len) ? 0 : E2BIG);
}

/* What erx_spawn_opens_make's walk carries from one open to the next. */
typedef struct opens_walk {
	const erx_spawn_plan_t	 *plan;
	const erx_spawn_opener_t *opener;
	erx_spawn_opens_t	 *opens;
} opens_walk_t;

/* The child's descriptor the open of action is, or ERX_PROG_FDS_MAX when none is: its lowest, the others dups of it. */
static size_t
open_fd(const erx_spawn_plan_t *plan, const erx_spawn_action_t *action)
{
	size_t fd = 0;

	while (fd < ERX_PROG_FDS_MAX &&
	    !(plan->fds[fd].kind == ERX_SPAWN_FD_OPEN && plan->fds[fd].open == action))
		fd++;
	return (fd);
}

static int
open_one(const erx_spawn_action_t *action, const char *path, void *arg)
{
	const opens_walk_t *walk = arg;
	const size_t fd = open_fd(walk->plan, action);
	erx_spawn_open_t open;
	int error;

	error = walk->opener->open(walk->opener->arg, path, action->oflag, action->mode,
	    walk->plan->umask, &open);
	if (error != 0)
		return (error);
	if (fd == ERX_PROG_FDS_MAX) {
		walk->opener->close(walk->opener->arg, open);
		return (0);
	}
	walk->opens->at[fd] = open;
	walk->opens->made[fd] = true;
	return (0);
}

int
erx_spawn_opens_make(const erx_spawn_request_t *req, const erx_spawn_starter_t *starter,
    const erx_spawn_plan_t *plan, const erx_spawn_opener_t *opener, erx_spawn_opens_t *opens)
{
	const opens_walk_t walk = { .plan = plan, .opener = opener, .opens = opens };
	int error;

	memset(opens->made, 0, sizeof(opens->made));
	if ((error = erx_spawn_plan_opens(req, starter, open_one, (void *)&walk)) != 0)
		erx_spawn_opens_close(opener, opens);
	return (error);
}

void
erx_spawn_opens_close(const erx_spawn_opener_t *opener, erx_spawn_opens_t *opens)
{
	for (size_t fd = 0; fd < ERX_PROG_FDS_MAX; fd++)
		if (opens->made[fd]) {
			opener->close(opener->arg, opens->at[fd]);
			opens->made[fd] = false;
		}
}

int
erx_spawn_request_answer(const erx_prog_spawn_reply_t *reply, pid_t *pid)
{
	switch (reply->which) {
	case ERX_PROG_SPAWN_REPLY_OK:
		*pid = (pid_t)reply->u.ok.process_id;
		return (0);
	case ERX_PROG_SPAWN_REPLY_ERROR:
		return (reply->u.error.errnum);
	}
	return (EIO);
}

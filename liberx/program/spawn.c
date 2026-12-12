/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The effects around the spawn planner (spawn.h): what the program holds
 * goes in, the plan comes out, the starter makes the plan's opens, and the
 * request goes to the handler in a closed wait (spawn_request.h).  The
 * child enters the child table when the event executor reads the reply,
 * in channel order, before any report about it (wait.h).
 */

#include <errno.h>
#include <signal.h>
#include <stdint.h>

#include <erx/abi.h>

#include "liberx/program/channel.h"
#include "liberx/program/fd.h"
#include "liberx/program/file.h"
#include "liberx/program/pages.h"
#include "liberx/program/program.h"
#include "liberx/program/signal.h"
#include "liberx/program/spawn.h"
#include "liberx/program/spawn_plan.h"
#include "liberx/program/spawn_request.h"

/* What a spawn works in: the table's snapshot, the plan, its opens and its request, a run of pages of its own. */
typedef struct spawn_work {
	erx_prog_slot_t		table[ERX_PROG_FDS_MAX];
	erx_spawn_plan_t	plan;
	erx_spawn_opens_t	opens;
	uint8_t			value[ERX_PROG_REQUEST_VALUE_MAX];
	char			cwd[ERX_PROG_PATH_MAX + 1];	/* the starter's, as getcwd answers it */
} spawn_work_t;

static erx_prog_sigset_t
ignored_signals(void)
{
	erx_prog_sigset_t set = { { 0, 0 } };
	struct sigaction now;

	for (int signo = 1; signo <= ERX_SIGRTMAX; signo++)
		if (erx_sig_valid(signo) && erx_prog_sigaction(signo, NULL, &now) == 0 && now.sa_handler == SIG_IGN)
			set.bits[(signo - 1) / 64] |= UINT64_C(1) << ((signo - 1) % 64);
	return (set);
}

static int
opener_open(void *arg, const char *path, int oflag, mode_t mode, uint16_t umask, erx_spawn_open_t *open)
{
	(void)arg;
	return (-erx_prog_file_open_bare(path, oflag, mode, umask, &open->way, &open->number));
}

/* A close's error leaves the open to its side, which lets go of it with the program. */
static void
opener_close(void *arg, erx_spawn_open_t open)
{
	(void)arg;
	(void)erx_prog_file_let_go(open.way, open.number);
}

static const erx_spawn_opener_t opener = { .open = opener_open, .close = opener_close };

static void
reply_copy(const erx_prog_reply_t *reply, void *arg)
{
	*(erx_prog_spawn_reply_t *)arg = reply->u.spawn;
}

/*
 * Steps 1 and 2 past the plan: the opens, then {spawn, Path, Start} and
 * its reply in a closed wait.  The request is sized first, with each open
 * at its longest and nothing written, so a spawn too big for a frame fails
 * with E2BIG before an open touches a file; then it is encoded once.
 */
static int
send_spawn(const erx_spawn_request_t *req, const erx_spawn_starter_t *starter, spawn_work_t *work,
    pid_t *pid)
{
	erx_prog_spawn_reply_t reply;
	size_t len;
	int error;

	if ((error = erx_spawn_request_encode(&work->plan, NULL, NULL, &len)) != 0 ||
	    (error = erx_spawn_opens_make(req, starter, &work->plan, &opener, &work->opens)) != 0)
		return (error);
	error = erx_spawn_request_encode(&work->plan, &work->opens, work->value, &len);
	if (error == 0 && erx_prog_channel_request(ERX_PROG_REQUEST_SPAWN, work->value, len, reply_copy,
	    &reply) != ERX_OK)
		error = EIO;
	erx_spawn_opens_close(&opener, &work->opens);
	return (error != 0 ? error : erx_spawn_request_answer(&reply, pid));
}

int
erx_prog_spawn(pid_t *pid, const erx_spawn_request_t *req)
{
	spawn_work_t *work = erx_prog_pages_take(sizeof(*work));
	const erx_prog_self_t *self = erx_prog_self();
	erx_spawn_starter_t starter;
	int error;

	if (work == NULL)
		return (ENOMEM);
	erx_prog_fd_snapshot(work->table);
	(void)erx_prog_file_getcwd(work->cwd, sizeof(work->cwd));
	starter = (erx_spawn_starter_t){ .table = work->table, .ignored = ignored_signals(),
	    .umask = self->umask, .cwd = work->cwd };
	error = erx_spawn_plan(req, &starter, &work->plan);
	if (error == 0)
		error = send_spawn(req, &starter, work, pid);
	for (int fd = 0; fd < (int)ERX_PROG_FDS_MAX; fd++)
		if (work->table[fd].obj != NULL)
			erx_prog_obj_put(work->table[fd].obj);
	erx_prog_pages_give(work, sizeof(*work));
	return (error);
}

/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

#ifndef LIBERX_PROGRAM_SPAWN_REQUEST_H
#define LIBERX_PROGRAM_SPAWN_REQUEST_H

/*
 * A spawn's request and its answer (docs/design-programs.md, "Starting a
 * program", step 2): the opens a plan's addopens ask for, the value of
 * {spawn, Path, Start} the plan and those opens make, and what the
 * handler's reply means to posix_spawn.  The opens are made through an
 * opener the caller hands in, so the order of the steps and their undoing
 * are decided here and tested on the host; spawn.c gives the opener its
 * requests to the handler.
 *
 * A request is one frame, which the channel streams through the outbound
 * lane when it passes the ring, so a spawn whose value passes
 * ERX_PROG_REQUEST_VALUE_MAX fails with E2BIG, though the planner's count
 * of argv and env (ERX_SPAWN_ARG_COST) keeps every plan within it.  Whether
 * one fits depends on its plan alone: the check sizes every open at its
 * longest, before any open is made, and the request the opens then make
 * is never longer.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <sys/types.h>

#include <erx/abi.h>
#include <erx/prog_profile.h>

#include "liberx/program/channel.h"
#include "liberx/program/spawn_plan.h"

/* An open a spawn's starter made for its child: a handler's 16-bit number, or a core open's. */
typedef struct erx_spawn_open {
	erx_prog_file_way_t	way;
	uint64_t		number;
} erx_spawn_open_t;

/* The opens a spawn's starter holds for its child: the open each ERX_SPAWN_FD_OPEN descriptor names, once made. */
typedef struct erx_spawn_opens {
	erx_spawn_open_t at[ERX_PROG_FDS_MAX];
	bool		made[ERX_PROG_FDS_MAX];
} erx_spawn_opens_t;

/* How the starter opens and lets go of a file for its child. */
typedef struct erx_spawn_opener {
	/*
	 * Opens path, absolute, with oflag and mode under umask, as open(2)
	 * does: 0 and the open in *open, or an errno.
	 */
	int	(*open)(void *arg, const char *path, int oflag, mode_t mode, uint16_t umask,
		    erx_spawn_open_t *open);
	/* Lets go of an open that open made. */
	void	(*close)(void *arg, erx_spawn_open_t open);
	void	*arg;
} erx_spawn_opener_t;

/*
 * The value the spawn plan asks for, {spawn, Path, Start}, into value:
 * 0 and its length in *len, or E2BIG when it passes
 * ERX_PROG_REQUEST_VALUE_MAX; a core open goes as {core, Index,
 * Generation}, which the child's start shares from this image's.  opens names the open of each
 * ERX_SPAWN_FD_OPEN descriptor; NULL counts each at its longest encoding,
 * which no open's value passes.  A NULL value only sizes: nothing is
 * written, and *len is the length the value would take.
 */
int	erx_spawn_request_encode(const erx_spawn_plan_t *plan, const erx_spawn_opens_t *opens,
	    uint8_t value[ERX_PROG_REQUEST_VALUE_MAX], size_t *len);

/*
 * Makes the opens of the spawn req asked of starter and planned into plan,
 * in the order the addopens apply, through opener, into *opens: 0, or the
 * first open's errno, with every open made before it let go of again.  An
 * open no descriptor of the child names, a later action having closed or
 * replaced it, is let go of as soon as it is made, since only its effects
 * on the file count.
 */
int	erx_spawn_opens_make(const erx_spawn_request_t *req, const erx_spawn_starter_t *starter,
	    const erx_spawn_plan_t *plan, const erx_spawn_opener_t *opener, erx_spawn_opens_t *opens);

/*
 * Lets go of every open in *opens.  The child's handler gives the child
 * opens of its own before the spawn is answered, so the starter lets go of
 * its own once the reply is in, whatever it says.
 */
void	erx_spawn_opens_close(const erx_spawn_opener_t *opener, erx_spawn_opens_t *opens);

/* What a spawn's reply means: 0 and the child's pid in *pid, or the handler's errno. */
int	erx_spawn_request_answer(const erx_prog_spawn_reply_t *reply, pid_t *pid);

#endif /* !LIBERX_PROGRAM_SPAWN_REQUEST_H */

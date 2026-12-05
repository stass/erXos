/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

#ifndef LIBERX_PROGRAM_CHILD_H
#define LIBERX_PROGRAM_CHILD_H

/*
 * A program's child table (docs/design-programs.md, "The event executor"
 * and "The program protocol"): each child not yet waited for, with its
 * latest state and that state's count of state changes, which wait4 and
 * waitid read.  A pure state machine over one value, built and tested on
 * the host; wait.h keeps the program's one table under its lock.
 *
 * An entry is free, or a child that runs, has ended, or has ended and is
 * reaped by liberx itself (Automatic reaping).  The event executor feeds
 * it in channel order, where the spawn's {ok, Pid} precedes every report
 * about the child (docs/design-programs.md, "Starting a program", step 9):
 *  - a start adds a running child unless the pid is there;
 *  - an exit moves a running child to ended or reaping, once: an end is
 *    final, so a reap in flight keeps its entry until its reply.
 * A wait sees running and ended children; a reaping child is the event
 * executor's until its {waited} is answered, and no wait sees it, so a
 * wait with every child reaped fails with ECHILD as POSIX requires.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include <erx/abi.h>

typedef enum erx_prog_child_state {
	ERX_PROG_CHILD_FREE = 0,	/* no child: the entry's other fields mean nothing */
	ERX_PROG_CHILD_RUNS,		/* started, and no end reported */
	ERX_PROG_CHILD_ENDED,		/* ended, and not yet waited for */
	ERX_PROG_CHILD_REAPING		/* ended, and liberx reaps it itself */
} erx_prog_child_state_t;

typedef struct erx_prog_child {
	erx_prog_child_state_t	state;
	uint32_t		pid;
	uint32_t		count;	/* the state's count of state changes, 0 for the start */
	int			status;	/* once ended: the status as <sys/wait.h>'s macros read it */
} erx_prog_child_t;

typedef struct erx_prog_children {
	erx_prog_child_t	at[ERX_PROG_CHILDREN_MAX];
} erx_prog_children_t;

/* What a wait finds among the children it asks for. */
typedef enum erx_prog_wait_verdict {
	ERX_PROG_WAIT_TAKE,	/* an ended child: its state is the wait's */
	ERX_PROG_WAIT_SLEEP,	/* none ended, and one still runs: wait for a report */
	ERX_PROG_WAIT_NONE	/* no child asked for: ECHILD */
} erx_prog_wait_verdict_t;

/* The status wait4 returns for a child that exited with code, or was ended by signal signo. */
int	erx_prog_child_exited(uint8_t code);
int	erx_prog_child_signaled(int signo);

/*
 * The spawn's {ok, Pid}: adds pid as running unless the table holds it.
 * False, changing nothing, when the table is full.
 */
bool	erx_prog_children_start(erx_prog_children_t *c, uint32_t pid);

/*
 * An {exit, Count, Pid, Status} report: running child pid ended with
 * status, reaped by liberx when reap.  False, changing nothing, for a pid
 * the table holds no running child of, which a session that keeps the
 * protocol never reports.
 */
bool	erx_prog_children_end(erx_prog_children_t *c, uint32_t pid, uint32_t count, int status,
	    bool reap);

/*
 * Which of the children pid asks for (0: any) a wait takes: the first
 * ended one, at *at, when exited (the wait asks for ends); otherwise SLEEP
 * while one runs or ended, or NONE.  A reaping child is never asked for.
 */
erx_prog_wait_verdict_t	erx_prog_children_wait(const erx_prog_children_t *c, uint32_t pid,
	    bool exited, size_t *at);

/* The first reaping child at or after from, or ERX_PROG_CHILDREN_MAX for none. */
size_t	erx_prog_children_reaping(const erx_prog_children_t *c, size_t from);

/* Frees entry at: a wait took its end, or its reap was answered. */
void	erx_prog_children_drop(erx_prog_children_t *c, size_t at);

#endif /* !LIBERX_PROGRAM_CHILD_H */

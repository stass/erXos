/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

#ifndef LIBERX_PROGRAM_WAIT_H
#define LIBERX_PROGRAM_WAIT_H

/*
 * A program's children as its wait sees them (docs/design-programs.md,
 * "The program protocol", "A program's end" and "The event executor"):
 * the program's one child table (child.h) under its lock, fed by the
 * spawn's reply and the handler's exit reports.  A wait that takes a
 * child's end sends {waited, Pid, N} once it has taken it, so the handler
 * lets go of the child; a waitid with WNOWAIT leaves the end in the table
 * and sends nothing.  When SIGCHLD is ignored or its action has
 * SA_NOCLDWAIT, an ended child is reaped by liberx itself: the event
 * executor sends its {waited} from its own slot, one at a time, and never
 * waits for room or for the reply.
 *
 * A wait sleeps on its thread's wake word while a child it asks for runs,
 * and the executor wakes it after each exit it records.
 */

#include <signal.h>
#include <stdbool.h>
#include <stdint.h>
#include <sys/resource.h>
#include <sys/types.h>

#include "erx/prog_profile.h"

/*
 * The channel's frame read, the executor's: the spawn's {ok, Pid}, read in
 * channel order, makes pid a child before the reply reaches its spawner.
 * False when the table is full, which a handler within prog_children_max
 * never makes.
 */
bool	erx_prog_child_started(uint32_t pid);

/*
 * The executor's: applies an {exit, N, Pid, Status} report, reaped when
 * SIGCHLD is ignored or has SA_NOCLDWAIT, and wakes the waits.  False,
 * changing nothing, for a pid that is no running child, and the frame is
 * refused.
 */
bool	erx_prog_child_report(const erx_prog_report_t *report);

/*
 * The executor's, whenever it finds the inbound lane empty: lets go of the reap its slot's reply answered, and sends the
 * next reap owed when the slot is free and the lane has room.
 */
void	erx_prog_child_reap_flush(void);

/*
 * wait4: 0 or the pid of the child whose end is taken, its status in
 * *status when given and *usage zeroed when given; 0 under WNOHANG while
 * the children asked for run.  pid -1 and 0 ask for any child, since every
 * child is in the program's process group; pid below -1 asks for the
 * children of that process group, every child for the program's own group
 * and none for another.  -EINVAL for an option outside WNOHANG,
 * WUNTRACED and WCONTINUED; -ECHILD for no child asked for.
 */
long	erx_prog_wait4(pid_t pid, int *status, int options, struct rusage *usage);

/*
 * waitid: 0, with *info filled for the child whose end is taken, or zeroed
 * under WNOHANG while the children asked for run.  P_ALL, P_PID and
 * P_PGID, whose id 0 is the program's own group.  -EINVAL for another
 * idtype, for options without WEXITED, WSTOPPED or WCONTINUED or with one
 * outside them, WNOHANG and WNOWAIT, and for a NULL info; -ECHILD for no
 * child asked for.
 */
long	erx_prog_waitid(int idtype, id_t id, siginfo_t *info, int options);

#endif /* !LIBERX_PROGRAM_WAIT_H */

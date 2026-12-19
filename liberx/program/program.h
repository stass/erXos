/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

#ifndef LIBERX_PROGRAM_PROGRAM_H
#define LIBERX_PROGRAM_PROGRAM_H

/*
 * A program's start-up in liberx's program layer (docs/design-programs.md,
 * "The channel" and "Starting a program", step 9).  The backend's task
 * entry hands erx_prog_enter the first thread's argument registers, then
 * has musl's start call liberx_program_main, which maps the channel's two
 * sides, starts the event executor and waits.  The executor copies the
 * startup message out of the inbound lane as it is published, ringing the
 * session's doorbell as it frees room, and checks it whole
 * (erx_prog_startup_plan), then sets up the descriptor table it gives
 * (fd.h).  A refused message, or a descriptor that cannot be set up, stops
 * the program's space with ERX_PROG_STATUS_REFUSED before main and without
 * a line; an accepted one wakes the first thread, which maps the data area, copies argv, env
 * and cwd into NUL-terminated strings and calls main.  Every later frame
 * is a report (inbound.h), which the executor reads and applies, and one
 * it refuses stops the program the same way.
 *
 * The layer makes its memory page by page from the program's budget
 * (erx_vm_reserve and erx_vm_commit) and calls neither musl's malloc nor
 * its stdio.
 */

#include <stdatomic.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include <erx/abi.h>

#include "liberx/exec/range.h"
#include "liberx/program/startup.h"

/*
 * What liberx keeps of the program's start: the values of the
 * ERX_ARCH_START_ARGS argument registers its first thread starts with, by
 * program_arg index (exec's is 0 unless erx_exec loaded the program), and, once
 * main is called, the startup message's process ids, user id, signal state and
 * data area; its working directory is the file client's (file.h).  umask is
 * the program's current file mode creation mask: the startup message's, then
 * the last that erx_prog_umask, its one writer, set.  rings counts the
 * deliveries the executor took that carried the channel's fixed label,
 * ERX_PROG_CHANNEL_LABEL; strays counts those that carried neither it nor
 * a pipe end's label.
 */
typedef struct erx_prog_self {
	uint64_t		 regs[ERX_ARCH_START_ARGS];
	uint32_t		 pid;
	uint32_t		 ppid;
	uint32_t		 pgid;
	bool			 spawn;
	_Atomic uint16_t	 umask;
	uint32_t		 uid;		/* the session principal's number: every user and group id */
	erx_prog_sigset_t	 sigmask;
	erx_prog_sigset_t	 sigignore;
	void			*data_area;	/* the area's mapping: its cells, then its slots (erx/file_core.h) */
	size_t			 data_bytes;	/* the mapping's bytes */
	uint32_t		 data_slots;	/* its slots, 1 to ERX_PROG_DATA_SLOTS_MAX */
	erx_cap_t		 file_gate;	/* the image's file gate, which it may only call */
	_Atomic uint64_t	 rings;
	_Atomic uint64_t	 strays;
} erx_prog_self_t;

/*
 * Stores the first thread's registers; the backend's task entry calls it
 * once, first, before musl's start. When program_arg's exec is not 0, it
 * releases the loader's window (liberx/exec/release.h) before it returns,
 * so no constructor runs while the loader or its record is mapped, and
 * stops the program with ERX_PROG_STATUS_RELEASE
 * when the release is refused.
 */
void	erx_prog_enter(const uint64_t regs[ERX_ARCH_START_ARGS]);
/* The program's own image, in whole pages, from its link's symbols (image.c). */
erx_exec_range_t erx_prog_image(void);
/* What musl's start calls: the start-up above, then main's return. */
int	liberx_program_main(int argc, char **argv, char **envp);
/* The program's start, as main sees it; rings and strays move while the executor runs, umask as umask(2) sets it. */
const erx_prog_self_t *erx_prog_self(void);
/*
 * umask(2): makes mask's permission bits the program's file mode creation
 * mask, the one its opens, mkdir and spawns read, and answers the mask it
 * replaces.
 */
uint16_t erx_prog_umask(uint32_t mask);

#endif /* !LIBERX_PROGRAM_PROGRAM_H */

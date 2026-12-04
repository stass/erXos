/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

#ifndef ERX_FIASCO_LAUNCHER_H
#define ERX_FIASCO_LAUNCHER_H

#include <stdint.h>

#include "erx/cdefs.h"
#include "erx/pack.h"
#include "liberx/backend/fiasco/thread_offsets.h"

/* The archive's entry at this path, or ERX_EINVAL. */
int	erx_fiasco_launcher_find(const erx_pack_view_t *view, const char *path, uint32_t *entry) ERX_WARN_UNUSED_RESULT;

/*
 * Makes a task from the archive's entry and starts its first thread, with argument
 * in the program's first register. On a refusal nothing of the task remains.
 */
int	erx_fiasco_launch(uint32_t entry, uint32_t flags, uint64_t argument, uint64_t *task) ERX_WARN_UNUSED_RESULT;

/*
 * erx_fiasco_launch in two steps, so the root can build in the task between them: make
 * the task with its image, which gives the image's entry as pc, then start its first
 * thread at pc. A refusal of either leaves nothing of the task.
 */
int	erx_fiasco_launch_make(uint32_t entry, uint32_t flags, uint64_t *task, uint64_t *pc) ERX_WARN_UNUSED_RESULT;
int	erx_fiasco_launch_start(uint64_t task, uint64_t pc, uint64_t argument) ERX_WARN_UNUSED_RESULT;

/*
 * Writes the starting registers erx_thread_create reads into the calling thread's
 * public UTCB: pc, and args in the argument registers erx_task_main receives,
 * everything else 0. erx_fiasco_launch_start does this, with its argument first and
 * the rest 0, before its create.
 */
void	erx_fiasco_launch_set_registers(uint64_t pc, const uint64_t args[static ERX_FIASCO_START_ARGS]);

/*
 * Waits for the task to end, by a stop or a fault, and takes its status. Its pages
 * are back in the pool, its index is free and the handle task is closed, from the
 * return, with every space below it deleted too.
 */
int	erx_fiasco_task_join(uint64_t task, int64_t *status) ERX_WARN_UNUSED_RESULT;

/*
 * The same, up to deadline on erx_fiasco_clock_ns's clock. At the deadline it is
 * ERX_ETIMEDOUT with the task as it was, and it can be stopped and joined again.
 */
int	erx_fiasco_task_join_until(uint64_t task, uint64_t deadline, int64_t *status) ERX_WARN_UNUSED_RESULT;

#endif /* ERX_FIASCO_LAUNCHER_H */

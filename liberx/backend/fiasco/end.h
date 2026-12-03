/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

#ifndef ERX_FIASCO_END_H
#define ERX_FIASCO_END_H

#include <stdbool.h>

#include "erx/core/crash.h"
#include "erx/watchdog.h"
#include "liberx/backend/fiasco/end_how.h"

/*
 * The end path (docs/design-fiasco.md, "The end path"): the first caller wins
 * and the rest sleep. With a fault, the root's, it first prints the crash frame; the
 * cause decides how the machine ends (erx_fiasco_end_how). Takes no lock.
 */
_Noreturn void	erx_fiasco_end(erx_fiasco_end_cause_t cause, const erx_fault_t *fault);
/*
 * A refusal's end: line is a NUL-terminated line of the root's own, of fixed text and numbers the
 * kernel answered, ending in a newline. On
 * the service thread, which owns the log, it follows the records the log still holds, so the
 * console shows them in the order written; on any other thread the ring is skipped, as at
 * every end off the service thread (end.c).
 */
_Noreturn void	erx_fiasco_end_refused(const char *line);
/* A refused boot's end, the same with the line "erx: root task refused the boot: REASON". */
_Noreturn void	erx_fiasco_end_boot_refused(const char *reason);
/* The same for a missed pet, on the watchdog's own thread. */
_Noreturn void	erx_fiasco_end_watchdog(const erx_watchdog_end_t *end);
/* Whether an end has been taken, after which the board's watchdog is written no more (erx_fiasco_pm_wdt_step). */
bool	erx_fiasco_end_taken(void);
/* A task's fault: its crash frame on the console, with the machine going on. Only the service calls it. */
void	erx_fiasco_task_crash_write(const erx_fault_t *fault);

#endif /* ERX_FIASCO_END_H */

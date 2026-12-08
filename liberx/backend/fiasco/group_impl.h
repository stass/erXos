/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

#ifndef ERX_FIASCO_GROUP_IMPL_H
#define ERX_FIASCO_GROUP_IMPL_H

#include <stdbool.h>
#include <stdint.h>

#include "erx/cdefs.h"
#include "liberx/backend/fiasco/group.h"

/*
 * What group.c gives only the modules that own records (docs/design-fiasco.md, "What a
 * body can reach"): the group and IRQ records' operations on a task's or a record's index,
 * for the owners of records. No body file includes it.
 */

/*
 * Before a thread's kernel objects: the record of the admitted group a thread created in
 * task joins, or ERX_FIASCO_GROUP_NONE for an absent one (ERX_CAP_NULL). A group homed
 * in another task, or a homeless one while task is another group's home, is ERX_ENOTSUP;
 * a homeless one whose bound objects and task's thread binds do not fit one label page
 * together is ERX_ELIMIT, so the join that makes its binds never runs out of entries.
 * caller is the calling task, whose home group ERX_CAP_SELF names.
 */
int	erx_fiasco_group_admit(uint32_t caller, uint32_t task, const erx_fiasco_arg_group_t *group, uint32_t *record);
/*
 * The group record a present group argument names, from its record accessor's answer:
 * an entry's record, or for ERX_CAP_SELF, which reaches the caller's home group through
 * no entry, that home group, which admission found there (a caller with none is refused
 * ERX_EINVAL before the body). The root service serves one request at a time, so the
 * home admission read is the one this reads.
 */
uint32_t	erx_fiasco_group_named(uint32_t caller, const uint32_t *record);
/* Once the thread exists: makes task the home of what admit gave. */
void	erx_fiasco_group_join(uint32_t task, uint32_t record);
/*
 * Whether the record's home task has any thread; always so for the root. Such a group
 * outlives its handles and refuses its destroy, and goes with its home.
 */
bool	erx_fiasco_group_home_has_threads(uint32_t record);
/* The release of a record that ends: its binds go, and its home, if any, is a home no more. */
void	erx_fiasco_group_free(uint32_t record);
/*
 * The one placement of an IRQ capability in a holder (docs/design-fiasco.md, "Handles"),
 * which every create, duplicate and pass of an IRQ entry ends in: the record's object goes
 * to the IRQ slot of the new entry, handle, in task's object space, with Fiasco's read right
 * alone, when the entry's rights hold ERX_HR_TRIGGER or ERX_HR_ACK, and nothing goes there
 * otherwise. ERX_ENOMEM when Fiasco does not map it.
 */
int	erx_fiasco_irq_place(uint32_t task, uint32_t record, uint64_t handle, uint32_t rights) ERX_WARN_UNUSED_RESULT;
/* Empties the IRQ slot of task's entry numbered entry (a handle's number), at its close. */
void	erx_fiasco_irq_unplace(uint32_t task, uint32_t entry);
/* What an IRQ record's end gives back: its bind goes, then its kernel object. */
void	erx_fiasco_irq_free(uint32_t record);
/*
 * Whether the objects bound into the homeless group record and those bound to threads of
 * task fit task's label page together, as the group's join needs.
 */
bool	erx_fiasco_irq_group_fits(uint32_t record, uint32_t task);
/* Makes every waiting bind to the group record once its home and the home's dispatcher both exist. */
void	erx_fiasco_irq_group_ready(uint32_t record);
/* A group's end: every bind to it goes, so its objects stay, unbound. */
void	erx_fiasco_irq_group_end(uint32_t record);
/*
 * Before a thread's kernel object goes, at its reaping, and at the first step of its task's
 * stop: every bind to the thread, or to any thread of the task, goes, so its objects stay,
 * unbound, and no object bound to the thread keeps its kernel object referenced.
 */
void	erx_fiasco_irq_thread_gone(uint32_t task, uint32_t index);
void	erx_fiasco_irq_task_gone(uint32_t task);
/* Whether an IRQ object is bound to the thread, which no dispatcher may be (group.c). */
bool	erx_fiasco_irq_thread_bound(uint32_t task, uint32_t index);

#endif /* ERX_FIASCO_GROUP_IMPL_H */

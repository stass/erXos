/*
 * Copyright (c) 2026, Stanislav Sedov <stas@deglitch.com>
 * SPDX-License-Identifier: BSD-2-Clause
 */

#ifndef ERX_FIASCO_FAULT_GATE_IMPL_H
#define ERX_FIASCO_FAULT_GATE_IMPL_H

#include <stdbool.h>
#include <stdint.h>

#include "erx/cdefs.h"
#include "erx/core/crash.h"
#include "liberx/backend/fiasco/fault_gate.h"

/*
 * What fault_gate.c gives only the modules that own records (docs/design-fiasco.md, "What a
 * body can reach"): the gate table's operations on a task's or a record's index, for the
 * owners of records. No body file includes it.
 */

/*
 * What a space create's admitted fault argument names: a gate is its record's index plus
 * one, but ERX_ETYPE for one whose index the gate table cannot name; an absent argument
 * is no gate, 0 in *gate. Only the launcher's test create's row admits ERX_CAP_NULL, so
 * only a test task's fault writes a crash frame (docs/design-fiasco.md, "The kernel's
 * lines"); every other create's admission refuses it as any handle that names no gate.
 */
int	erx_fiasco_gate_named(const erx_fiasco_arg_gate_t *fault, uint32_t *gate) ERX_WARN_UNUSED_RESULT;

/* A new space's part: the gate erx_fiasco_gate_named gave, and its label. ERX_ENOMEM when the pool cannot hold it. */
int	erx_fiasco_gate_space_open(uint32_t task, uint32_t gate, uint64_t label) ERX_WARN_UNUSED_RESULT;
/* A fault entry for each thread index up to index, before that thread exists. ERX_ENOMEM when the pool cannot hold it. */
int	erx_fiasco_gate_thread_room(uint32_t task, uint32_t index) ERX_WARN_UNUSED_RESULT;
/* A thread's deletion: the gates bound to it are left unbound, their queues kept. */
void	erx_fiasco_gate_thread_gone(uint32_t task, uint32_t index);
/* Every thread of the task deleted: as above for each. Its records stay queued until its deletion. */
void	erx_fiasco_gate_task_gone(uint32_t task);
/* The exit record, posted once every thread of the space is deleted; stopper is the stopping task. */
void	erx_fiasco_gate_exit(uint32_t task, uint32_t stopper, int64_t status);
/*
 * The space's deletion, at its join or a failed create: its fault and exit records
 * are withdrawn if no one has taken them, and its fault entries freed.
 */
void	erx_fiasco_gate_space_close(uint32_t task);
/* A task's fault: true when its space has a fault gate, gone or not, and the record went there or was counted. */
bool	erx_fiasco_gate_fault(uint32_t task, const erx_fault_t *fault);
/* The gate record's end: its queue is dropped and every space naming it is left with none. */
void	erx_fiasco_gate_free(uint32_t index);

/*
 * A gate's pass (docs/design-fiasco.md, "Message gates"), checked before the new entry is
 * added: ERX_ENOTSUP for a gate no thread is bound to, one a space names as its fault gate,
 * or a pass from a task whose band can run above the base.
 */
int	erx_fiasco_gate_passes(uint32_t task, uint32_t index) ERX_WARN_UNUSED_RESULT;
/* The one placement of gate index's capability, at the slot of task's entry handle, when rights hold CALL. */
int	erx_fiasco_gate_place(uint32_t task, uint32_t index, uint64_t handle, uint32_t rights) ERX_WARN_UNUSED_RESULT;
/* Empties the gate slot of task's entry numbered entry (a handle's number), at its close. */
void	erx_fiasco_gate_unplace(uint32_t task, uint32_t entry);

#endif /* ERX_FIASCO_FAULT_GATE_IMPL_H */
